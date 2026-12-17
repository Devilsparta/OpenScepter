import ApplicationServices
import Foundation

public enum ProtocolV2RecordingOrigin: Equatable, Sendable {
    case none
    case holdDictation
    case tapDictation
    case holdMouthpiece
    case tapMouthpiece

    public var isTapSession: Bool {
        self == .tapDictation || self == .tapMouthpiece
    }

    public var isHoldSession: Bool {
        self == .holdDictation || self == .holdMouthpiece
    }
}

public enum ProtocolV2GestureCommand: Equatable, Sendable {
    /// Arms audio pre-roll, sets `voice_inhibit(active: true)`, and starts the 2.0s orphan watchdog timer.
    case armPreRoll(timeoutSeconds: TimeInterval)
    /// Cancels the 2.0s orphan pre-roll watchdog timer without stopping audio.
    case cancelPreRollTimeout
    /// Silently stops pre-roll audio and releases `voice_inhibit(active: false)`.
    case cancelPreRollSilently
    case startHoldDictation(includePreRoll: Bool)
    case startTapDictation(includePreRoll: Bool)
    case finishDictation
    case startHoldMouthpiece(includePreRoll: Bool)
    case startTapMouthpiece(includePreRoll: Bool)
    case finishMouthpiece
    case postDoubleTapSelectAll
    case postCompanionKey(keyCode: UInt16, command: Bool, option: Bool)
}

/// Deterministic state machine for Protocol v2 `Report ID 0x04` physical button gestures.
///
/// Firmware timing invariant:
/// - `t = 0ms`: `.trigger (5)` fires immediately on physical press -> ONLY arms pre-roll + `voice_inhibit(true)` + 2.0s timeout.
/// - Hold path: `.trigger (5)` -> `.longStart (3)` -> `.longEnd (4)`
/// - Tap toggle path: `.trigger (5)` -> `.single (1)` (starts toggle) ... `.trigger (5)` -> `.single (1)` (finishes toggle)
/// - Double-tap path: `.trigger (5)` -> `.double (2)` (cancels pre-roll silently, posts ⌘A on Button A)
public final class ProtocolV2GestureRouter {
    public static let orphanPreRollTimeoutSeconds: TimeInterval = 2.0

    public var activeOrigin: ProtocolV2RecordingOrigin = .none
    public private(set) var isPreRollArmed: Bool = false

    public init() {}

    public func reset() {
        activeOrigin = .none
        isPreRollArmed = false
    }

    /// Handles an orphan pre-roll watchdog expiration (2.0s after `.trigger` with no follow-up gesture).
    public func handlePreRollTimeout() -> [ProtocolV2GestureCommand] {
        guard activeOrigin == .none && isPreRollArmed else {
            return []
        }
        isPreRollArmed = false
        return [.cancelPreRollSilently]
    }

    /// Processes a Protocol v2 `Report ID 0x04` button gesture event and returns the ordered commands to execute.
    public func handle(
        event: ScepterKeyGestureEvent,
        primaryButton: ScepterHardwareButton,
        swapHoldAndTapActions: Bool,
        doubleTapAvoidanceEnabled: Bool,
        enableCompanionButtons: Bool
    ) -> [ProtocolV2GestureCommand] {
        // 1. Primary voice/mouthpiece button routing
        if event.button == primaryButton {
            switch event.gesture {
            case .trigger:
                // Only arm pre-roll when idle; NEVER enter tapMouthpiece or end an active session on .trigger!
                guard activeOrigin == .none else { return [] }
                isPreRollArmed = true
                return [.armPreRoll(timeoutSeconds: Self.orphanPreRollTimeoutSeconds)]

            case .longStart:
                var commands: [ProtocolV2GestureCommand] = [.cancelPreRollTimeout]
                isPreRollArmed = false

                switch activeOrigin {
                case .none:
                    if swapHoldAndTapActions {
                        activeOrigin = .holdMouthpiece
                        commands.append(.startHoldMouthpiece(includePreRoll: true))
                    } else {
                        activeOrigin = .holdDictation
                        commands.append(.startHoldDictation(includePreRoll: true))
                    }
                case .tapMouthpiece:
                    activeOrigin = .none
                    commands.append(.finishMouthpiece)
                case .tapDictation:
                    activeOrigin = .none
                    commands.append(.finishDictation)
                case .holdDictation, .holdMouthpiece:
                    break
                }
                return commands

            case .longEnd:
                switch activeOrigin {
                case .holdDictation:
                    activeOrigin = .none
                    isPreRollArmed = false
                    return [.cancelPreRollTimeout, .finishDictation]
                case .holdMouthpiece:
                    activeOrigin = .none
                    isPreRollArmed = false
                    return [.cancelPreRollTimeout, .finishMouthpiece]
                case .none:
                    if isPreRollArmed {
                        isPreRollArmed = false
                        return [.cancelPreRollTimeout, .cancelPreRollSilently]
                    }
                    return []
                case .tapDictation, .tapMouthpiece:
                    return []
                }

            case .single:
                var commands: [ProtocolV2GestureCommand] = [.cancelPreRollTimeout]
                isPreRollArmed = false

                switch activeOrigin {
                case .tapMouthpiece:
                    activeOrigin = .none
                    commands.append(.finishMouthpiece)
                case .tapDictation:
                    activeOrigin = .none
                    commands.append(.finishDictation)
                case .none:
                    if swapHoldAndTapActions {
                        activeOrigin = .tapDictation
                        commands.append(.startTapDictation(includePreRoll: true))
                    } else {
                        activeOrigin = .tapMouthpiece
                        commands.append(.startTapMouthpiece(includePreRoll: true))
                    }
                case .holdDictation, .holdMouthpiece:
                    break
                }
                return commands

            case .double:
                var commands: [ProtocolV2GestureCommand] = [.cancelPreRollTimeout]
                if isPreRollArmed && activeOrigin == .none {
                    isPreRollArmed = false
                    commands.append(.cancelPreRollSilently)
                }
                if event.button == .buttonA && doubleTapAvoidanceEnabled {
                    commands.append(.postDoubleTapSelectAll)
                }
                return commands
            }
        }

        // 2. Companion shortcut actions on non-primary buttons (Button B / Button C)
        guard enableCompanionButtons else { return [] }
        switch event.button {
        case .buttonB:
            if event.gesture == .single {
                return [.postCompanionKey(keyCode: 36, command: false, option: false)] // Return
            } else if event.gesture == .double {
                return [.postCompanionKey(keyCode: 36, command: false, option: true)] // Option + Return
            }
        case .buttonC:
            if event.gesture == .single {
                return [.postCompanionKey(keyCode: 51, command: false, option: false)] // Delete / Backspace
            } else if event.gesture == .double {
                return [.postCompanionKey(keyCode: 6, command: true, option: false)] // ⌘Z Undo
            }
        case .buttonA, .wheel:
            break
        }
        return []
    }
}
