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
    case cancelMouthpiece
    case cycleMouthpieceSkill(steps: Int)
    case postDoubleTapSelectAll
    case postCompanionKey(keyCode: UInt16, command: Bool, option: Bool)
    /// v0.7.0 arbitrary keyboard shortcut with full modifier flags (`⌘ / ⌥ / ⌃ / ⇧`).
    case postShortcut(CustomKeyShortcut)
    /// v0.7.0 opens the AI Agent session switcher overlay.
    case openAISessionSwitcher
    /// v0.7.0 opens the desktop application window switcher overlay.
    case openWindowSwitcher
    /// v1.3.0 opens/cycles the floating skill pre-selection capsule.
    case openSkillQuickPicker
}

/// Deterministic state machine for Protocol v2 `Report ID 0x04` physical button gestures.
///
/// Firmware timing invariant:
/// - `t = 0ms`: `.trigger (5)` fires immediately on physical press -> ONLY arms pre-roll + `voice_inhibit(true)` + 2.0s timeout
///   **if and only if** the pressed button has at least one gesture bound to `.voiceDictation` or `.mouthpiece`.
/// - Hold path: `.trigger (5)` -> `.longStart (3)` -> `.longEnd (4)`
/// - Tap toggle path: `.trigger (5)` -> `.single (1)` (starts toggle) ... `.trigger (5)` -> `.single (1)` (finishes toggle)
/// - Double-tap path: `.trigger (5)` -> `.double (2)` (cancels pre-roll silently unless `.double` itself triggers voice/mouthpiece)
public final class ProtocolV2GestureRouter {
    public static let orphanPreRollTimeoutSeconds: TimeInterval = 2.0

    public var activeOrigin: ProtocolV2RecordingOrigin = .none
    public private(set) var activeButton: ScepterHardwareButton? = nil
    public private(set) var isPreRollArmed: Bool = false
    public private(set) var preRollButton: ScepterHardwareButton? = nil

    public init() {}

    public func reset() {
        activeOrigin = .none
        activeButton = nil
        isPreRollArmed = false
        preRollButton = nil
    }

    /// Consume B before shortcut dispatch, including sessions started from the keyboard.
    public func consumeMouthpieceCancel(
        _ event: ScepterKeyGestureEvent,
        menuBarState: MenuBarVisualState = .idle
    ) -> ProtocolV2GestureCommand? {
        guard event.button == .buttonB, event.gesture == .single,
              activeOrigin == .tapMouthpiece || activeOrigin == .holdMouthpiece || menuBarState == .mouthpiece
        else { return nil }
        reset()
        return .cancelMouthpiece
    }

    /// nil passes through to normal bindings. An empty list consumes the event without a shortcut.
    public func consumeMouthpieceControls(
        _ event: ScepterKeyGestureEvent, menuBarState: MenuBarVisualState = .idle
    ) -> [ProtocolV2GestureCommand]? {
        if let cancel = consumeMouthpieceCancel(event, menuBarState: menuBarState) { return [cancel] }
        guard event.button == .buttonC,
              activeOrigin == .tapMouthpiece || activeOrigin == .holdMouthpiece || menuBarState == .mouthpiece
        else { return nil }
        switch event.gesture {
        case .single: return [.cycleMouthpieceSkill(steps: 1)]
        case .double: return [.cycleMouthpieceSkill(steps: 2)]
        case .trigger, .longStart, .longEnd: return []
        }
    }

    /// Immediately promotes an armed dictation pre-roll into active `.holdDictation`
    /// when the user presses a chord companion button (C or B) before the 240-300ms hold threshold expires.
    /// Subsequent trailing `.longStart` from the same `activeButton` remains an idempotent no-op.
    @discardableResult
    public func promotePreRollToHoldDictationIfArmed() -> Bool {
        guard isPreRollArmed else { return false }
        activeButton = preRollButton ?? .buttonA
        activeOrigin = .holdDictation
        isPreRollArmed = false
        preRollButton = nil
        return true
    }

    /// Handles an orphan pre-roll watchdog expiration (2.0s after `.trigger` with no follow-up gesture).
    public func handlePreRollTimeout() -> [ProtocolV2GestureCommand] {
        guard activeOrigin == .none && isPreRollArmed else {
            return []
        }
        isPreRollArmed = false
        preRollButton = nil
        return [.cancelPreRollSilently]
    }

    /// v0.7.0 fully customizable per-button, per-gesture router.
    public func handle(
        event: ScepterKeyGestureEvent,
        bindings: [ScepterHardwareButton: ButtonGestureBindings]
    ) -> [ProtocolV2GestureCommand] {
        if let controls = consumeMouthpieceControls(event) { return controls }
        let buttonBindings = bindings[event.button] ?? ButtonGestureBindings()

        switch event.gesture {
        case .trigger:
            // Pure shortcut / switcher buttons must NEVER wake the microphone or voice_inhibit.
            guard buttonBindings.hasVoiceOrMouthpiece else { return [] }
            guard activeOrigin == .none else { return [] }
            isPreRollArmed = true
            preRollButton = event.button
            return [.armPreRoll(timeoutSeconds: Self.orphanPreRollTimeoutSeconds)]

        case .longStart:
            let hadPreRoll = consumePreRollIfMatching(event.button)
            var commands: [ProtocolV2GestureCommand] = hadPreRoll ? [.cancelPreRollTimeout] : []

            switch activeOrigin {
            case .none:
                commands.append(
                    contentsOf: dispatchIdleAction(
                        buttonBindings.longPress,
                        button: event.button,
                        isHoldGesture: true,
                        hadPreRoll: hadPreRoll
                    )
                )
            case .tapMouthpiece where activeButton == nil || activeButton == event.button:
                activeOrigin = .none
                activeButton = nil
                commands.append(.finishMouthpiece)
            case .tapDictation where activeButton == nil || activeButton == event.button:
                activeOrigin = .none
                activeButton = nil
                commands.append(.finishDictation)
            case .holdDictation where activeButton == event.button:
                // Idempotent no-op when pre-roll was already promoted early by chorded C/B press.
                return []
            case .tapMouthpiece, .tapDictation, .holdDictation, .holdMouthpiece:
                // Allow non-voice actions on other buttons even while idle check doesn't apply;
                // ignore conflicting voice actions while another recording session is active.
                if !buttonBindings.longPress.isVoiceOrMouthpiece {
                    commands.append(
                        contentsOf: dispatchNonVoiceAction(buttonBindings.longPress)
                    )
                }
            }
            return commands

        case .longEnd:
            switch activeOrigin {
            case .holdDictation where activeButton == nil || activeButton == event.button:
                activeOrigin = .none
                activeButton = nil
                isPreRollArmed = false
                preRollButton = nil
                return [.cancelPreRollTimeout, .finishDictation]
            case .holdMouthpiece where activeButton == nil || activeButton == event.button:
                activeOrigin = .none
                activeButton = nil
                isPreRollArmed = false
                preRollButton = nil
                return [.cancelPreRollTimeout, .finishMouthpiece]
            case .none:
                if consumePreRollIfMatching(event.button) {
                    return [.cancelPreRollTimeout, .cancelPreRollSilently]
                }
                return []
            case .holdDictation, .holdMouthpiece, .tapDictation, .tapMouthpiece:
                return []
            }

        case .single:
            let hadPreRoll = consumePreRollIfMatching(event.button)
            var commands: [ProtocolV2GestureCommand] = hadPreRoll ? [.cancelPreRollTimeout] : []

            switch activeOrigin {
            case .tapMouthpiece where activeButton == nil || activeButton == event.button || buttonBindings.single == .mouthpiece:
                activeOrigin = .none
                activeButton = nil
                commands.append(.finishMouthpiece)
            case .tapDictation where activeButton == nil || activeButton == event.button || buttonBindings.single == .voiceDictation:
                activeOrigin = .none
                activeButton = nil
                commands.append(.finishDictation)
            case .none:
                commands.append(
                    contentsOf: dispatchIdleAction(
                        buttonBindings.single,
                        button: event.button,
                        isHoldGesture: false,
                        hadPreRoll: hadPreRoll
                    )
                )
            case .holdDictation where activeButton == event.button:
                // If pre-roll was promoted early via chorded C/B press and the user releases A
                // before the 240ms hold threshold, firmware emits `.single` instead of `.longEnd`;
                // cleanly finish dictation so the session never hangs.
                activeOrigin = .none
                activeButton = nil
                isPreRollArmed = false
                preRollButton = nil
                return [.cancelPreRollTimeout, .finishDictation]
            case .tapMouthpiece, .tapDictation, .holdDictation, .holdMouthpiece:
                if !buttonBindings.single.isVoiceOrMouthpiece {
                    commands.append(contentsOf: dispatchNonVoiceAction(buttonBindings.single))
                }
            }
            return commands

        case .double:
            let hadPreRoll = consumePreRollIfMatching(event.button)
            var commands: [ProtocolV2GestureCommand] = hadPreRoll ? [.cancelPreRollTimeout] : []

            switch activeOrigin {
            case .tapMouthpiece where buttonBindings.double == .mouthpiece:
                activeOrigin = .none
                activeButton = nil
                commands.append(.finishMouthpiece)
            case .tapDictation where buttonBindings.double == .voiceDictation:
                activeOrigin = .none
                activeButton = nil
                commands.append(.finishDictation)
            case .none:
                commands.append(
                    contentsOf: dispatchIdleAction(
                        buttonBindings.double,
                        button: event.button,
                        isHoldGesture: false,
                        hadPreRoll: hadPreRoll
                    )
                )
            case .tapMouthpiece, .tapDictation, .holdDictation, .holdMouthpiece:
                if !buttonBindings.double.isVoiceOrMouthpiece {
                    commands.append(contentsOf: dispatchNonVoiceAction(buttonBindings.double))
                }
            }
            return commands
        }
    }

    private func consumePreRollIfMatching(_ button: ScepterHardwareButton) -> Bool {
        guard isPreRollArmed, preRollButton == nil || preRollButton == button else {
            return false
        }
        isPreRollArmed = false
        preRollButton = nil
        return true
    }

    private func dispatchIdleAction(
        _ action: ScepterBoundAction,
        button: ScepterHardwareButton,
        isHoldGesture: Bool,
        hadPreRoll: Bool
    ) -> [ProtocolV2GestureCommand] {
        switch action {
        case .voiceDictation:
            activeButton = button
            if isHoldGesture {
                activeOrigin = .holdDictation
                return [.startHoldDictation(includePreRoll: hadPreRoll)]
            } else {
                activeOrigin = .tapDictation
                return [.startTapDictation(includePreRoll: hadPreRoll)]
            }
        case .mouthpiece:
            activeButton = button
            if isHoldGesture {
                activeOrigin = .holdMouthpiece
                return [.startHoldMouthpiece(includePreRoll: hadPreRoll)]
            } else {
                activeOrigin = .tapMouthpiece
                return [.startTapMouthpiece(includePreRoll: hadPreRoll)]
            }
        case .aiSessionSwitcher:
            return (hadPreRoll ? [.cancelPreRollSilently] : []) + [.openAISessionSwitcher]
        case .windowSwitcher:
            return (hadPreRoll ? [.cancelPreRollSilently] : []) + [.openWindowSwitcher]
        case .skillQuickPicker:
            return (hadPreRoll ? [.cancelPreRollSilently] : []) + [.openSkillQuickPicker]
        case .keyboardShortcut(let shortcut):
            return (hadPreRoll ? [.cancelPreRollSilently] : []) + [.postShortcut(shortcut)]
        case .none:
            return hadPreRoll ? [.cancelPreRollSilently] : []
        }
    }

    private func dispatchNonVoiceAction(_ action: ScepterBoundAction) -> [ProtocolV2GestureCommand] {
        switch action {
        case .aiSessionSwitcher:
            return [.openAISessionSwitcher]
        case .windowSwitcher:
            return [.openWindowSwitcher]
        case .skillQuickPicker:
            return [.openSkillQuickPicker]
        case .keyboardShortcut(let shortcut):
            return [.postShortcut(shortcut)]
        case .none, .voiceDictation, .mouthpiece:
            return []
        }
    }

    /// Legacy v0.6.0 signature preserved for backwards compatibility and regression tests.
    public func handle(
        event: ScepterKeyGestureEvent,
        primaryButton: ScepterHardwareButton,
        swapHoldAndTapActions: Bool,
        doubleTapAvoidanceEnabled: Bool,
        enableCompanionButtons: Bool
    ) -> [ProtocolV2GestureCommand] {
        if let controls = consumeMouthpieceControls(event) { return controls }
        // 1. Primary voice/mouthpiece button routing
        if event.button == primaryButton {
            switch event.gesture {
            case .trigger:
                // Only arm pre-roll when idle; NEVER enter tapMouthpiece or end an active session on .trigger!
                guard activeOrigin == .none else { return [] }
                isPreRollArmed = true
                preRollButton = event.button
                return [.armPreRoll(timeoutSeconds: Self.orphanPreRollTimeoutSeconds)]

            case .longStart:
                var commands: [ProtocolV2GestureCommand] = [.cancelPreRollTimeout]
                isPreRollArmed = false
                preRollButton = nil

                switch activeOrigin {
                case .none:
                    activeButton = event.button
                    if swapHoldAndTapActions {
                        activeOrigin = .holdMouthpiece
                        commands.append(.startHoldMouthpiece(includePreRoll: true))
                    } else {
                        activeOrigin = .holdDictation
                        commands.append(.startHoldDictation(includePreRoll: true))
                    }
                case .tapMouthpiece:
                    activeOrigin = .none
                    activeButton = nil
                    commands.append(.finishMouthpiece)
                case .tapDictation:
                    activeOrigin = .none
                    activeButton = nil
                    commands.append(.finishDictation)
                case .holdDictation, .holdMouthpiece:
                    break
                }
                return commands

            case .longEnd:
                switch activeOrigin {
                case .holdDictation:
                    activeOrigin = .none
                    activeButton = nil
                    isPreRollArmed = false
                    preRollButton = nil
                    return [.cancelPreRollTimeout, .finishDictation]
                case .holdMouthpiece:
                    activeOrigin = .none
                    activeButton = nil
                    isPreRollArmed = false
                    preRollButton = nil
                    return [.cancelPreRollTimeout, .finishMouthpiece]
                case .none:
                    if isPreRollArmed {
                        isPreRollArmed = false
                        preRollButton = nil
                        return [.cancelPreRollTimeout, .cancelPreRollSilently]
                    }
                    return []
                case .tapDictation, .tapMouthpiece:
                    return []
                }

            case .single:
                var commands: [ProtocolV2GestureCommand] = [.cancelPreRollTimeout]
                isPreRollArmed = false
                preRollButton = nil

                switch activeOrigin {
                case .tapMouthpiece:
                    activeOrigin = .none
                    activeButton = nil
                    commands.append(.finishMouthpiece)
                case .tapDictation:
                    activeOrigin = .none
                    activeButton = nil
                    commands.append(.finishDictation)
                case .none:
                    activeButton = event.button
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
                    preRollButton = nil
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
