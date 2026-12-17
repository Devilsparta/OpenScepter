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
    /// Non-zero briefly (`-1` top edge, `+1` bottom edge) to drive rubber-band boundary bounce.
    @Published public var boundaryBounceDirection: Int = 0

    /// True while the overlay was invoked via wheel `.longStart` and the wheel is still held down.
    @Published public private(set) var openedViaWheelHold: Bool = false
    /// True if the user scrolled the wheel at least once while holding the wheel button down.
    @Published public private(set) var didScrollWhileHoldingWheel: Bool = false

    public var onSelectSession: ((AgentSessionItem) -> Void)?
    public var onSelectWindow: ((DesktopWindowItem) -> Void)?
    public var onDismiss: (() -> Void)?

    private var hasUserMovedSelection: Bool = false
    private var bounceResetTask: Task<Void, Never>?

    public init() {}

    public var currentItemCount: Int {
        switch mode {
        case .windows: return windows.count
        case .aiSessions: return sessions.count
        }
    }

    /// Sorts AI agent sessions with `isRunning == true` pinned to the top,
    /// followed by remaining sessions in descending `lastModified` order.
    nonisolated public static func sortSessions(_ items: [AgentSessionItem]) -> [AgentSessionItem] {
        items.sorted { lhs, rhs in
            if lhs.isRunning != rhs.isRunning {
                return lhs.isRunning && !rhs.isRunning
            }
            return lhs.lastModified > rhs.lastModified
        }
    }

    /// Presents the switcher strictly in a single independent mode (`.windows` OR `.aiSessions`).
    /// - In `.windows` mode, when `windows.count > 1`, defaults `selectedIndex` to `1`
    ///   (the previously used app window, enabling instant double short-press Alt+Tab).
    /// - In `.aiSessions` mode, pins `isRunning` sessions to top and defaults `selectedIndex` to `0`.
    public func present(
        mode: SwitcherMode,
        openedViaWheelHold: Bool = false,
        initialWindows: [DesktopWindowItem]? = nil,
        initialSessions: [AgentSessionItem]? = nil
    ) {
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
        let targetMode = self.mode
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            switch targetMode {
            case .windows:
                let foundWindows = AgentSessionDiscovery.discoverDesktopWindows()
                DispatchQueue.main.async {
                    guard let self, self.mode == .windows else { return }
                    self.windows = foundWindows
                    self.isLoading = false
                    if !self.hasUserMovedSelection {
                        self.selectedIndex = Self.defaultInitialIndex(for: .windows, count: foundWindows.count)
                    } else {
                        self.clampSelection()
                    }
                }
            case .aiSessions:
                let foundSessions = Self.sortSessions(AgentSessionDiscovery.discoverAllAgentSessions())
                DispatchQueue.main.async {
                    guard let self, self.mode == .aiSessions else { return }
                    self.sessions = foundSessions
                    self.isLoading = false
                    if !self.hasUserMovedSelection {
                        self.selectedIndex = 0
                    } else {
                        self.clampSelection()
                    }
                }
            }
        }
    }

    public func dismiss() {
        guard isVisible else { return }
        isVisible = false
        openedViaWheelHold = false
        didScrollWhileHoldingWheel = false
        hasUserMovedSelection = false
        boundaryBounceDirection = 0
        bounceResetTask?.cancel()
        bounceResetTask = nil
        onDismiss?()
    }

    /// Moves selection by `delta` (`+1` down, `-1` up) with edge bounce feedback.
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
        bounceResetTask?.cancel()
        bounceResetTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            self?.boundaryBounceDirection = 0
        }
    }
}
