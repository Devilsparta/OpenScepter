import Foundation

/// Independent switcher mode: short-press wheel opens `.windows`, long-press wheel opens `.aiSessions`.
public enum SwitcherMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case windows = "windows"
    case aiSessions = "ai_sessions"

    public var id: String { rawValue }

    public var badgeTitle: String {
        switch self {
        case .windows: return "应用切换"
        case .aiSessions: return "会话切换"
        }
    }

    public var iconName: String {
        switch self {
        case .windows: return "macwindow.on.rectangle"
        case .aiSessions: return "sparkles"
        }
    }
}

/// Which side of the mouse cursor the Arc Wheel Carousel expands toward.
public enum SwitcherExpandSide: Equatable, Sendable {
    case right
    case left
}

@MainActor
public final class SwitcherViewModel: ObservableObject {
    @Published public var isVisible: Bool = false
    @Published public var mode: SwitcherMode = .windows
    @Published public var expandSide: SwitcherExpandSide = .right
    @Published public var sessions: [AgentSessionItem] = []
    @Published public var windows: [DesktopWindowItem] = []
    @Published public var selectedIndex: Int = 0
    @Published public var isLoading: Bool = false
    /// Non-zero briefly (`-1` top edge, `+1` bottom edge) to indicate edge bounce direction.
    @Published public var boundaryBounceDirection: Int = 0

    // v1.2.0 Continuous 120Hz 3D drum physics state (auto-sleeps at 0% idle CPU when settled)
    @Published public private(set) var scrollPosition: Double = 0.0
    @Published public private(set) var scrollVelocity: Double = 0.0
    @Published public private(set) var entranceProgress: Double = 1.0
    @Published public private(set) var boundaryBumpOffset: Double = 0.0

    /// True while the overlay was invoked via wheel `.longStart` and the wheel is still held down.
    @Published public private(set) var openedViaWheelHold: Bool = false
    /// True if the user scrolled the wheel at least once while holding the wheel button down.
    @Published public private(set) var didScrollWhileHoldingWheel: Bool = false

    public var onSelectSession: ((AgentSessionItem) -> Void)?
    public var onSelectWindow: ((DesktopWindowItem) -> Void)?
    public var onDismiss: (() -> Void)?

    public var isPhysicsRunning: Bool {
        physicsTimer != nil
    }

    private var hasUserMovedSelection: Bool = false
    private var bounceResetTask: Task<Void, Never>?
    private var boundaryVelocity: Double = 0.0
    private var lastPhysicsTickTime: CFAbsoluteTime = 0
    nonisolated(unsafe) private var physicsTimer: Timer?

    enum DiscoveredItems: Sendable {
        case windows([DesktopWindowItem])
        case sessions([AgentSessionItem])
    }

    typealias DiscoveryCompletion = @MainActor @Sendable (DiscoveredItems) -> Void
    private let discover: (SwitcherMode, @escaping DiscoveryCompletion) -> Void
    private var reloadGeneration: UInt64 = 0

    public convenience init() {
        self.init { mode, completion in
            DispatchQueue.global(qos: .userInitiated).async {
                let items: DiscoveredItems
                switch mode {
                case .windows:
                    items = .windows(AgentSessionDiscovery.discoverDesktopWindows())
                case .aiSessions:
                    items = .sessions(AgentSessionDiscovery.discoverAllAgentSessions())
                }
                DispatchQueue.main.async { completion(items) }
            }
        }
    }

    init(discover: @escaping (SwitcherMode, @escaping DiscoveryCompletion) -> Void) {
        self.discover = discover
    }

    deinit {
        physicsTimer?.invalidate()
        physicsTimer = nil
    }

    public var currentItemCount: Int {
        switch mode {
        case .windows: return windows.count
        case .aiSessions: return sessions.count
        }
    }

    /// Running sessions precede input requests, then finished sessions. Newest first within each tier.
    nonisolated public static func sortSessions(_ items: [AgentSessionItem]) -> [AgentSessionItem] {
        items.sorted(by: AgentSessionItem.switcherOrder)
    }

    /// Presents the switcher strictly in a single independent mode (`.windows` OR `.aiSessions`).
    /// - In `.windows` mode, when `windows.count > 1`, defaults `selectedIndex` to `1`
    ///   (the previously used app window, enabling instant double short-press Alt+Tab).
    /// - In `.aiSessions` mode, pins `isRunning` sessions to top and defaults `selectedIndex` to `0`.
    public func present(
        mode: SwitcherMode,
        openedViaWheelHold: Bool = false,
        initialWindows: [DesktopWindowItem]? = nil,
        initialSessions: [AgentSessionItem]? = nil,
        animateEntrance: Bool = true
    ) {
        reloadGeneration &+= 1
        self.mode = mode
        self.openedViaWheelHold = openedViaWheelHold
        self.didScrollWhileHoldingWheel = false
        self.hasUserMovedSelection = false
        self.boundaryBounceDirection = 0

        switch mode {
        case .windows:
            if let initialWindows {
                self.windows = initialWindows
                self.selectedIndex = Self.defaultInitialIndex(for: .windows, count: initialWindows.count)
                self.isLoading = false
                self.isVisible = true
            } else {
                self.selectedIndex = Self.defaultInitialIndex(for: .windows, count: self.windows.count)
                self.isVisible = true
                self.reloadData()
            }

        case .aiSessions:
            if let initialSessions {
                self.sessions = Self.sortSessions(initialSessions)
                self.selectedIndex = 0
                self.isLoading = false
                self.isVisible = true
            } else {
                self.selectedIndex = 0
                self.isVisible = true
                self.reloadData()
            }
        }

        self.scrollPosition = Double(self.selectedIndex)
        self.scrollVelocity = 0.0
        self.boundaryBumpOffset = 0.0
        self.boundaryVelocity = 0.0
        self.entranceProgress = animateEntrance ? 0.0 : 1.0

        if animateEntrance {
            ensurePhysicsRunning()
        } else {
            stopPhysicsTimer()
        }
    }

    public static func defaultInitialIndex(for mode: SwitcherMode, count: Int) -> Int {
        switch mode {
        case .windows:
            return count > 1 ? 1 : 0
        case .aiSessions:
            return 0
        }
    }

    public func reloadData() {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        let targetMode = mode
        isLoading = true
        discover(targetMode) { [weak self] items in
            guard let self, self.reloadGeneration == generation, self.mode == targetMode else { return }
            switch items {
            case .windows(let windows): self.windows = windows
            case .sessions(let sessions): self.sessions = sessions
            }
            self.isLoading = false
            if self.hasUserMovedSelection {
                self.clampSelection()
                self.ensurePhysicsRunning()
            } else {
                let initial = Self.defaultInitialIndex(for: targetMode, count: self.currentItemCount)
                self.selectedIndex = initial
                self.scrollPosition = Double(initial)
            }
        }
    }

    public func dismiss() {
        reloadGeneration &+= 1
        isLoading = false
        guard isVisible else { return }
        stopPhysicsTimer()
        isVisible = false
        openedViaWheelHold = false
        didScrollWhileHoldingWheel = false
        hasUserMovedSelection = false
        boundaryBounceDirection = 0
        scrollVelocity = 0.0
        boundaryBumpOffset = 0.0
        boundaryVelocity = 0.0
        bounceResetTask?.cancel()
        bounceResetTask = nil
        onDismiss?()
    }

    /// Moves selection by `delta` (`+1` down, `-1` up) with smooth 3D drum spring tracking and edge bounce impulse.
    /// Marks `didScrollWhileHoldingWheel = true` if the wheel is currently held from `.longStart`.
    public func moveSelection(by delta: Int) {
        guard delta != 0 else { return }
        if openedViaWheelHold {
            didScrollWhileHoldingWheel = true
        }
        hasUserMovedSelection = true

        let count = currentItemCount
        guard count > 0 else {
            selectedIndex = 0
            return
        }

        let target = selectedIndex + delta
        if target < 0 {
            selectedIndex = 0
            triggerBoundaryBounce(direction: -1)
        } else if target >= count {
            selectedIndex = count - 1
            triggerBoundaryBounce(direction: 1)
        } else {
            selectedIndex = target
        }

        ensurePhysicsRunning()
    }

    /// Selects a specific item by index (e.g. click or number shortcut 1...9) and confirms immediately.
    public func selectAndConfirm(index: Int) {
        let count = currentItemCount
        guard index >= 0 && index < count else { return }
        hasUserMovedSelection = true
        selectedIndex = index
        scrollPosition = Double(index)
        confirmSelection()
    }

    /// Handles release of the scroll wheel button (`.longEnd`) when the switcher was opened by `.longStart`:
    /// - If the user scrolled while holding (`didScrollWhileHoldingWheel == true`), confirms selection immediately and closes.
    /// - If the user did NOT scroll while holding, keeps the overlay open so the user can browse and single-press to confirm.
    /// Returns `true` if selection was confirmed and dismissed; `false` if kept open.
    @discardableResult
    public func handleWheelLongEnd() -> Bool {
        guard isVisible, openedViaWheelHold else { return false }
        let shouldAutoConfirm = didScrollWhileHoldingWheel
        openedViaWheelHold = false
        didScrollWhileHoldingWheel = false
        if shouldAutoConfirm {
            confirmSelection()
            return true
        }
        return false
    }

    public func confirmSelection() {
        switch mode {
        case .windows:
            guard selectedIndex >= 0, selectedIndex < windows.count else {
                dismiss()
                return
            }
            let target = windows[selectedIndex]
            dismiss()
            onSelectWindow?(target)

        case .aiSessions:
            guard selectedIndex >= 0, selectedIndex < sessions.count else {
                dismiss()
                return
            }
            let target = sessions[selectedIndex]
            dismiss()
            onSelectSession?(target)
        }
    }

    // MARK: - 120Hz Continuous Drum Physics Stepper (Zero Idle CPU)

    /// Advances the continuous drum physics simulation by `dt` seconds.
    /// Exposed publicly so unit tests can deterministically step and verify convergence, velocity, and boundary bounce.
    public func stepPhysics(dt: Double) {
        let clampedDt = min(max(dt, 1.0 / 240.0), 0.05)
        let target = Double(selectedIndex)

        // 1. Exponential spring tracking for continuous scrollPosition
        let alpha = 1.0 - exp(-20.0 * clampedDt)
        let prevPos = scrollPosition
        let nextPos = prevPos + (target - prevPos) * alpha

        // 2. Smoothed instantaneous angular velocity for dynamic arc guide sheen
        let rawVel = (nextPos - prevPos) / clampedDt
        let velDecay = exp(-14.0 * clampedDt)
        let nextVel = scrollVelocity * velDecay + rawVel * (1.0 - velDecay)

        // 3. Smooth fan-out entrance progress (0.0 -> 1.0)
        let nextEntrance = entranceProgress + (1.0 - entranceProgress) * (1.0 - exp(-16.0 * clampedDt))

        // 4. Underdamped spring-damper boundary bump (stiffness=320, damping=22, clamped to [-18, 18])
        let stiffness = 320.0
        let damping = 22.0
        let accel = -stiffness * boundaryBumpOffset - damping * boundaryVelocity
        boundaryVelocity += accel * clampedDt
        let nextBump = min(18.0, max(-18.0, boundaryBumpOffset + boundaryVelocity * clampedDt))

        // 5. Auto-sleep gate: snap cleanly to rest and stop timer (0% idle CPU)
        if abs(target - nextPos) < 0.0015
            && abs(nextVel) < 0.01
            && (1.0 - nextEntrance) < 0.002
            && abs(nextBump) < 0.08
            && abs(boundaryVelocity) < 0.5 {
            scrollPosition = target
            scrollVelocity = 0.0
            entranceProgress = 1.0
            boundaryBumpOffset = 0.0
            boundaryVelocity = 0.0
            stopPhysicsTimer()
            return
        }

        scrollPosition = nextPos
        scrollVelocity = nextVel
        entranceProgress = nextEntrance
        boundaryBumpOffset = nextBump
    }

    private func ensurePhysicsRunning() {
        guard isVisible else { return }
        guard physicsTimer == nil else { return }
        lastPhysicsTickTime = CFAbsoluteTimeGetCurrent()
        let timer = Timer(timeInterval: 1.0 / 120.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isVisible else {
                    self?.stopPhysicsTimer()
                    return
                }
                let now = CFAbsoluteTimeGetCurrent()
                let dt = max(1.0 / 240.0, now - self.lastPhysicsTickTime)
                self.lastPhysicsTickTime = now
                self.stepPhysics(dt: dt)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        physicsTimer = timer
    }

    private func stopPhysicsTimer() {
        physicsTimer?.invalidate()
        physicsTimer = nil
    }

    private func clampSelection() {
        let count = currentItemCount
        if count == 0 {
            selectedIndex = 0
        } else {
            selectedIndex = min(max(0, selectedIndex), count - 1)
        }
    }

    private func triggerBoundaryBounce(direction: Int) {
        boundaryBounceDirection = direction
        // Top edge (direction == -1) bumps downward (+240), bottom edge (direction == +1) bumps upward (-240)
        let impulse: Double = (direction < 0) ? 240.0 : -240.0
        boundaryVelocity = min(360.0, max(-360.0, boundaryVelocity + impulse))

        bounceResetTask?.cancel()
        bounceResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            self?.boundaryBounceDirection = 0
        }
    }
}
