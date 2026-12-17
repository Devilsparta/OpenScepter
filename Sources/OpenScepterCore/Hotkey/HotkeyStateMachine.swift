import Foundation

/// Abstract timer scheduling interface so `HotkeyStateMachine` can be tested deterministically
/// without wall-clock sleeps.
public protocol HotkeyTimerToken: AnyObject {
    func cancel()
}

public protocol HotkeyScheduler {
    func schedule(afterMilliseconds ms: Int, action: @escaping () -> Void) -> HotkeyTimerToken
}

public final class DispatchHotkeyScheduler: HotkeyScheduler {
    private final class Token: HotkeyTimerToken {
        let item: DispatchWorkItem
        init(_ item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }

    private let queue: DispatchQueue

    public init(queue: DispatchQueue = .main) {
        self.queue = queue
    }

    public func schedule(afterMilliseconds ms: Int, action: @escaping () -> Void) -> HotkeyTimerToken {
        let item = DispatchWorkItem(block: action)
        queue.asyncAfter(deadline: .now() + .milliseconds(max(0, ms)), execute: item)
        return Token(item)
    }
}

public enum HotkeyState: Equatable, Sendable {
    case idle
    /// Trigger key is held down, pre-roll audio active, waiting for holdThresholdMs.
    case pendingHold
    /// Held >= holdThresholdMs: live dictation active until trigger keyUp.
    case dictationActive
    /// Trigger key was released in < holdThresholdMs: waiting doubleTapAvoidanceMs for hardware ⌘A.
    case waitingDoubleTapAvoidance
    /// Mouthpiece mode active: recording voice instruction until second trigger key tap or Esc.
    case mouthpieceRecording
}

public enum HotkeyAction: Equatable, Sendable {
    case startPreRoll
    case cancelPreRollSilently
    case enterDictation
    case finishDictation
    case enterMouthpiece
    case finishMouthpiece
    case cancelActiveSession
}

public struct KeyEventInput: Equatable, Sendable {
    public let keyCode: UInt16
    public let isKeyDown: Bool
    public let isAutorepeat: Bool
    public let hasCommandModifier: Bool

    public init(
        keyCode: UInt16,
        isKeyDown: Bool,
        isAutorepeat: Bool = false,
        hasCommandModifier: Bool = false
    ) {
        self.keyCode = keyCode
        self.isKeyDown = isKeyDown
        self.isAutorepeat = isAutorepeat
        self.hasCommandModifier = hasCommandModifier
    }
}

public struct KeyEventOutcome: Equatable, Sendable {
    public let consumeEvent: Bool
    public let actions: [HotkeyAction]

    public init(consumeEvent: Bool, actions: [HotkeyAction] = []) {
        self.consumeEvent = consumeEvent
        self.actions = actions
    }
}

/// Core finite-state machine for WhisPrompt hardware key interception:
/// - Hold >= `holdThresholdMs` (default 240ms) -> Dictation mode (release to commit)
/// - Tap < `holdThresholdMs` -> waits `doubleTapAvoidanceMs` (default 180ms):
///   - If `⌘A` arrives during window (hardware double-click firmware) -> silently cancel!
///   - Otherwise -> Mouthpiece mode (tap trigger key again to commit, `Esc` to cancel)
public final class HotkeyStateMachine {
    public private(set) var state: HotkeyState = .idle
    public var triggerKeyCode: UInt16
    public var holdThresholdMs: Int
    public var doubleTapAvoidanceEnabled: Bool
    public var doubleTapAvoidanceMs: Int
    /// When `false` (default): Hold -> Dictation, Tap -> Mouthpiece.
    /// When `true`: Hold -> Mouthpiece, Tap -> Dictation.
    public var swapHoldAndTapActions: Bool

    /// Invoked asynchronously when timer-driven transitions fire (`enterDictation`, `enterMouthpiece`).
    public var onAsyncAction: ((HotkeyAction) -> Void)?

    private let scheduler: HotkeyScheduler
    private var holdTimer: HotkeyTimerToken?
    private var avoidanceTimer: HotkeyTimerToken?
    private var suppressNextTriggerKeyUp = false

    public init(
        triggerKeyCode: UInt16 = KeyCodeNames.f17,
        holdThresholdMs: Int = 240,
        doubleTapAvoidanceEnabled: Bool = true,
        doubleTapAvoidanceMs: Int = 180,
        swapHoldAndTapActions: Bool = false,
        scheduler: HotkeyScheduler = DispatchHotkeyScheduler()
    ) {
        self.triggerKeyCode = triggerKeyCode
        self.holdThresholdMs = holdThresholdMs
        self.doubleTapAvoidanceEnabled = doubleTapAvoidanceEnabled
        self.doubleTapAvoidanceMs = doubleTapAvoidanceMs
        self.swapHoldAndTapActions = swapHoldAndTapActions
        self.scheduler = scheduler
    }

    public func reset() {
        cancelTimers()
        suppressNextTriggerKeyUp = false
        state = .idle
    }

    /// Force external state back to idle (e.g., if user cancelled via HUD button or session ended).
    public func notifySessionEndedExternally() {
        cancelTimers()
        suppressNextTriggerKeyUp = false
        state = .idle
    }

    /// Promotes a `.pendingHold` pre-roll immediately into `.dictationActive` (cancelling the pending hold timer)
    /// when a chord companion key (C/B) arrives before `holdThresholdMs` expires.
    @discardableResult
    public func promotePendingHoldToDictationIfArmed() -> Bool {
        guard state == .pendingHold else { return false }
        cancelTimers()
        state = .dictationActive
        return true
    }

    @discardableResult
    public func handle(_ event: KeyEventInput) -> KeyEventOutcome {
        // Ignore system key-repeat events entirely.
        if event.isAutorepeat {
            let consume = (event.keyCode == triggerKeyCode)
            return KeyEventOutcome(consumeEvent: consume, actions: [])
        }

        // Escape cancels any active recording / pending session.
        if event.keyCode == KeyCodeNames.escape && event.isKeyDown {
            switch state {
            case .pendingHold, .waitingDoubleTapAvoidance:
                cancelTimers()
                state = .idle
                return KeyEventOutcome(consumeEvent: true, actions: [.cancelPreRollSilently])
            case .dictationActive, .mouthpieceRecording:
                cancelTimers()
                state = .idle
                return KeyEventOutcome(consumeEvent: true, actions: [.cancelActiveSession])
            case .idle:
                return KeyEventOutcome(consumeEvent: false, actions: [])
            }
        }

        // Hardware double-click ⌘A avoidance:
        // Never consume ⌘A so the foreground app performs select-all naturally!
        if doubleTapAvoidanceEnabled && event.keyCode == KeyCodeNames.keyA && event.isKeyDown && event.hasCommandModifier {
            if state == .waitingDoubleTapAvoidance || state == .pendingHold {
                cancelTimers()
                state = .idle
                return KeyEventOutcome(consumeEvent: false, actions: [.cancelPreRollSilently])
            }
            return KeyEventOutcome(consumeEvent: false, actions: [])
        }

        // Only handle trigger key beyond this point.
        guard event.keyCode == triggerKeyCode else {
            return KeyEventOutcome(consumeEvent: false, actions: [])
        }

        if event.isKeyDown {
            return handleTriggerKeyDown()
        } else {
            return handleTriggerKeyUp()
        }
    }

    private func handleTriggerKeyDown() -> KeyEventOutcome {
        switch state {
        case .idle:
            cancelTimers()
            suppressNextTriggerKeyUp = false
            state = .pendingHold
            holdTimer = scheduler.schedule(afterMilliseconds: holdThresholdMs) { [weak self] in
                guard let self, self.state == .pendingHold else { return }
                self.holdTimer = nil
                self.state = .dictationActive
                let holdEnterAction: HotkeyAction = self.swapHoldAndTapActions ? .enterMouthpiece : .enterDictation
                self.onAsyncAction?(holdEnterAction)
            }
            return KeyEventOutcome(consumeEvent: true, actions: [.startPreRoll])

        case .mouthpieceRecording:
            // Second tap of trigger key ends tap-activated recording immediately.
            cancelTimers()
            suppressNextTriggerKeyUp = true
            state = .idle
            let tapFinishAction: HotkeyAction = swapHoldAndTapActions ? .finishDictation : .finishMouthpiece
            return KeyEventOutcome(consumeEvent: true, actions: [tapFinishAction])

        case .waitingDoubleTapAvoidance:
            // Rapid second press during avoidance window -> cancel pending tap silently
            // (likely user or hardware double-clicking).
            cancelTimers()
            suppressNextTriggerKeyUp = true
            state = .idle
            return KeyEventOutcome(consumeEvent: true, actions: [.cancelPreRollSilently])

        case .pendingHold, .dictationActive:
            // Duplicate keyDown without keyUp; consume safely.
            return KeyEventOutcome(consumeEvent: true, actions: [])
        }
    }

    private func handleTriggerKeyUp() -> KeyEventOutcome {
        if suppressNextTriggerKeyUp {
            suppressNextTriggerKeyUp = false
            return KeyEventOutcome(consumeEvent: true, actions: [])
        }

        switch state {
        case .pendingHold:
            // Released before holdThresholdMs -> enter 180ms ⌘A avoidance window (or immediately if disabled).
            cancelTimers()
            let tapEnterAction: HotkeyAction = swapHoldAndTapActions ? .enterDictation : .enterMouthpiece
            if doubleTapAvoidanceEnabled && doubleTapAvoidanceMs > 0 {
                state = .waitingDoubleTapAvoidance
                avoidanceTimer = scheduler.schedule(afterMilliseconds: doubleTapAvoidanceMs) { [weak self] in
                    guard let self, self.state == .waitingDoubleTapAvoidance else { return }
                    self.avoidanceTimer = nil
                    self.state = .mouthpieceRecording
                    self.onAsyncAction?(tapEnterAction)
                }
                return KeyEventOutcome(consumeEvent: true, actions: [])
            } else {
                state = .mouthpieceRecording
                return KeyEventOutcome(consumeEvent: true, actions: [tapEnterAction])
            }

        case .dictationActive:
            cancelTimers()
            state = .idle
            let holdFinishAction: HotkeyAction = swapHoldAndTapActions ? .finishMouthpiece : .finishDictation
            return KeyEventOutcome(consumeEvent: true, actions: [holdFinishAction])

        case .idle, .waitingDoubleTapAvoidance, .mouthpieceRecording:
            return KeyEventOutcome(consumeEvent: true, actions: [])
        }
    }

    private func cancelTimers() {
        holdTimer?.cancel()
        holdTimer = nil
        avoidanceTimer?.cancel()
        avoidanceTimer = nil
    }
}
