import ApplicationServices
import Cocoa
import Foundation

/// Marks synthesized shortcuts and already-reversed scroll events to prevent reprocessing.
public enum OpenScepterEventTag {
    public static let userDataValue: Int64 = 0x4F53_4350 // "OSCP"
}

public enum AccessibilityStatus: Equatable, Sendable {
    case granted
    case denied
}

/// Global macOS HID CGEventTap wrapper driving `HotkeyStateMachine`, single-modifier triggers
/// (e.g. Right Option 61 / Right Command 54) with combo-key anti-conflict guard, global Switcher
/// keyboard shortcuts, shortcut recording, keyboard-channel fallback for F17–F20, and
/// independent scroll-wheel handling for ordinary apps and the switcher.
public final class HotkeyInterceptor: ObservableObject {
    @Published public private(set) var accessibilityStatus: AccessibilityStatus = .denied
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var isRecordingHotkey: Bool = false
    @Published public private(set) var isRecordingShortcut: Bool = false

    public var isEnabled: Bool = true
    public var hardwareKeysEnabled = true
    public var aiSessionSwitcherShortcut: CustomKeyShortcut?
    public var windowSwitcherShortcut: CustomKeyShortcut?
    public var skillQuickPickerShortcut: CustomKeyShortcut?

    public var onAction: ((HotkeyAction) -> Void)?
    public var onOpenAISessionSwitcher: (() -> Void)?
    public var onOpenWindowSwitcher: (() -> Void)?
    public var onOpenSkillQuickPicker: (() -> Void)?

    /// Fires on hardware key down/up for monitored keys (F17/F18/F19/F20 or active trigger key),
    /// enabling real-time 3D press feedback and HID battery wake-up queries.
    public var onHardwareKeyActivity: ((UInt16, Bool) -> Void)?
    /// Optional fallback handler for keyboard-channel F17(64)/F18(79)/F19(80)/F20(90)
    /// when Protocol v2 Vendor HID (`0xFF00`) is NOT connected. Return `true` to consume the key event.
    public var onFallbackHardwareKey: ((ScepterHardwareButton, Bool) -> Bool)?

    /// Thread-safe check reporting whether Protocol v2 Vendor HID (`0xFF00`) is actively connected.
    /// When `true`, keyboard-channel `F17(64)/F18(79)/F19(80)/F20(90)` echoes are consumed silently
    /// (preventing macOS system alert beeps) and NEVER forwarded to `onFallbackHardwareKey`.
    public var isHIDTelemetryActive: (() -> Bool)?

    /// Thread-safe check reporting whether a hardware dictation hold (or pre-roll) is active,
    /// enabling keyboard-channel interception of onboard companion keys (`Backspace 51` = C single,
    /// `⌘Z` = C double, `Return 36 / KeypadEnter 76` = B single, `⌥Return` = B double).
    public var isHardwareDictationChordActive: (() -> Bool)?
    /// Hardware sessions can run while the keyboard state machine is idle.
    public var isMouthpieceActive: (() -> Bool)?

    /// Fires when an onboard companion key (`Backspace`, `⌘Z`, `Return`) is pressed during an active
    /// hardware dictation hold/pre-roll. Return `true` to swallow the event so nothing leaks to the focused input.
    public var onChordCompanionKeyDuringHardwareHold: ((ScepterHardwareButton, ScepterHardwareGesture) -> Bool)?

    /// Thread-safe check reporting whether the floating Skill Pre-Selection Capsule (v1.3.0) is open.
    public var isSkillPreselectActive: (() -> Bool)?

    /// Fires when a control key (`Esc`, `Return`, `Delete`, `⌘Z`, `F18`, `F19`) is pressed while the
    /// Skill Pre-Selection Capsule is active. Return `true` to swallow the event.
    public var onSkillPreselectKey: ((UInt16, CGEventFlags) -> Bool)?

    /// Switcher overlay hooks: checked with zero allocations on every `.scrollWheel` event.
    public var isSwitcherActive: (() -> Bool)?
    /// Reads the cached preference only when the switcher is closed.
    public var isReverseNormalWheelEnabled: (() -> Bool)?
    /// Receives vertical scroll wheel delta when the Switcher overlay is visible (legacy 2-arg hook).
    public var onSwitcherScrollDelta: ((Double, Bool) -> Void)?
    /// Receives full scroll event metadata `(delta, isContinuous, scrollPhase, momentumPhase)` while Switcher is visible.
    public var onSwitcherScrollEvent: ((Double, Bool, Int64, Int64) -> Void)?
    /// Receives keyDown events while Switcher overlay is visible; return `true` to consume.
    public var onSwitcherKeyDown: ((UInt16) -> Bool)?

    public let stateMachine: HotkeyStateMachine

    public var isToastWheelActive: (() -> Bool)?
    public var onToastWheelDelta: ((Int64) -> Void)?
    var normalWheelSource = WhisPromptWheelSource()
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var keyRecordingCompletion: ((UInt16) -> Void)?
    private var shortcutRecordingCompletion: ((CustomKeyShortcut) -> Void)?

    // Modifier-only trigger state (e.g. Right Option 61 / Right Command 54)
    public private(set) var isModifierTriggerPressed: Bool = false
    public private(set) var modifierComboAborted: Bool = false
    private var pendingMouthpieceConfirm = false

    // KeyCodes consumed on keyDown during hardware chorded skill switching so matching keyUp/autorepeat is also swallowed.
    private var consumedChordKeyCodes: Set<UInt16> = []
    private var consumedPreselectKeyCodes: Set<UInt16> = []

    public init(
        triggerKeyCode: UInt16 = KeyCodeNames.f17,
        holdThresholdMs: Int = 240,
        doubleTapAvoidanceEnabled: Bool = true,
        doubleTapAvoidanceMs: Int = 180,
        swapHoldAndTapActions: Bool = false,
        aiSessionSwitcherShortcut: CustomKeyShortcut? = nil,
        windowSwitcherShortcut: CustomKeyShortcut? = nil,
        skillQuickPickerShortcut: CustomKeyShortcut? = nil,
        scheduler: HotkeyScheduler = DispatchHotkeyScheduler()
    ) {
        self.aiSessionSwitcherShortcut = aiSessionSwitcherShortcut
        self.windowSwitcherShortcut = windowSwitcherShortcut
        self.skillQuickPickerShortcut = skillQuickPickerShortcut
        self.stateMachine = HotkeyStateMachine(
            triggerKeyCode: triggerKeyCode,
            holdThresholdMs: holdThresholdMs,
            doubleTapAvoidanceEnabled: doubleTapAvoidanceEnabled,
            doubleTapAvoidanceMs: doubleTapAvoidanceMs,
            swapHoldAndTapActions: swapHoldAndTapActions,
            scheduler: scheduler
        )
        self.stateMachine.onAsyncAction = { [weak self] action in
            self?.onAction?(action)
        }
        refreshAccessibilityStatus()
    }

    deinit {
        isModifierTriggerPressed = false
        modifierComboAborted = false
        stateMachine.reset()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    @discardableResult
    public func refreshAccessibilityStatus() -> AccessibilityStatus {
        let trusted = AXIsProcessTrusted()
        let status: AccessibilityStatus = trusted ? .granted : .denied
        if DispatchQueue.isMain {
            self.accessibilityStatus = status
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.accessibilityStatus = status
            }
        }
        return status
    }

    /// Prompts macOS to show the Accessibility permission sheet if not yet trusted.
    @discardableResult
    public func requestAccessibilityPermission(prompt: Bool = true) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        let status: AccessibilityStatus = trusted ? .granted : .denied
        DispatchQueue.main.async { [weak self] in
            self?.accessibilityStatus = status
        }
        return trusted
    }

    public func updateConfiguration(
        triggerKeyCode: UInt16,
        holdThresholdMs: Int,
        doubleTapAvoidanceEnabled: Bool,
        doubleTapAvoidanceMs: Int,
        swapHoldAndTapActions: Bool,
        isEnabled: Bool,
        aiSessionSwitcherShortcut: CustomKeyShortcut? = nil,
        windowSwitcherShortcut: CustomKeyShortcut? = nil,
        skillQuickPickerShortcut: CustomKeyShortcut? = nil
    ) {
        let triggerChanged = stateMachine.triggerKeyCode != triggerKeyCode
        self.isEnabled = isEnabled
        self.aiSessionSwitcherShortcut = aiSessionSwitcherShortcut
        self.windowSwitcherShortcut = windowSwitcherShortcut
        self.skillQuickPickerShortcut = skillQuickPickerShortcut
        stateMachine.triggerKeyCode = triggerKeyCode
        stateMachine.holdThresholdMs = holdThresholdMs
        stateMachine.doubleTapAvoidanceEnabled = doubleTapAvoidanceEnabled
        stateMachine.doubleTapAvoidanceMs = doubleTapAvoidanceMs
        stateMachine.swapHoldAndTapActions = swapHoldAndTapActions
        if !isEnabled || triggerChanged {
            resetInputState()
        }
    }

    public func notifySessionEndedExternally() {
        stateMachine.notifySessionEndedExternally()
    }

    /// Starts one-shot key recording in the Settings panel (single virtual keyCode, including modifier keys like Right Option 61).
    public func beginKeyRecording(completion: @escaping (UInt16) -> Void) {
        shortcutRecordingCompletion = nil
        keyRecordingCompletion = completion
        DispatchQueue.main.async {
            self.isRecordingShortcut = false
            self.isRecordingHotkey = true
        }
    }

    /// Starts one-shot shortcut recording supporting arbitrary `⌘ / ⌥ / ⌃ / ⇧` combinations.
    /// Bare modifier keys are ignored; pressing `Esc` with no modifiers cancels recording.
    public func beginShortcutRecording(completion: @escaping (CustomKeyShortcut) -> Void) {
        keyRecordingCompletion = nil
        shortcutRecordingCompletion = completion
        DispatchQueue.main.async {
            self.isRecordingHotkey = false
            self.isRecordingShortcut = true
        }
    }

    public func cancelKeyRecording() {
        keyRecordingCompletion = nil
        shortcutRecordingCompletion = nil
        DispatchQueue.main.async {
            self.isRecordingHotkey = false
            self.isRecordingShortcut = false
        }
    }

    public func cancelShortcutRecording() {
        shortcutRecordingCompletion = nil
        DispatchQueue.main.async {
            self.isRecordingShortcut = false
        }
    }

    /// Attempts to install and enable the global HID event tap.
    /// Returns `true` if the tap is active; returns `false` cleanly without crashing if permissions are missing.
    @discardableResult
    public func start() -> Bool {
        if isTapRunning, let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return true
        }

        let trusted = refreshAccessibilityStatus() == .granted
        guard trusted else {
            isTapRunning = false
            return false
        }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { _, type, event, userInfo in
                guard let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let interceptor = Unmanaged<HotkeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
                return interceptor.handleCGEvent(type: type, event: event)
            },
            userInfo: refcon
        ) else {
            DispatchQueue.main.async {
                self.isTapRunning = false
            }
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        DispatchQueue.main.async {
            self.isTapRunning = true
        }
        return true
    }

    public func resetInputState() {
        isModifierTriggerPressed = false
        modifierComboAborted = false
        pendingMouthpieceConfirm = false
        consumedChordKeyCodes.removeAll()
        consumedPreselectKeyCodes.removeAll()
        stateMachine.reset()
    }

    public func stop() {
        resetInputState()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        DispatchQueue.main.async { [weak self] in
            self?.isTapRunning = false
        }
    }

    // MARK: - Testable Core Event Processing

    /// Processes a `.flagsChanged` event for single-modifier trigger recording and modifier push-to-talk.
    /// Callers MUST always pass the original `.flagsChanged` `CGEvent` through to macOS so system modifier state is never blocked.
    public func processFlagsChanged(keyCode: UInt16, flags: CGEventFlags) {
        // 1. Single-key trigger recording: capture modifier press (e.g. Right Option 61 / Right Command 54 / Fn 63)
        if let completion = keyRecordingCompletion {
            if KeyCodeNames.modifierKeyCodes.contains(keyCode),
               let expectedFlag = KeyCodeNames.modifierFlag(for: keyCode),
               flags.contains(expectedFlag) {
                keyRecordingCompletion = nil
                DispatchQueue.main.async {
                    self.isRecordingHotkey = false
                    completion(keyCode)
                }
            }
            return
        }

        // Ignore bare modifier changes during combination shortcut recording
        if shortcutRecordingCompletion != nil {
            return
        }

        guard isEnabled else { return }

        let triggerCode = stateMachine.triggerKeyCode
        guard KeyCodeNames.modifierKeyCodes.contains(triggerCode),
              let triggerFlag = KeyCodeNames.modifierFlag(for: triggerCode) else {
            return
        }

        // If user pressed ANOTHER modifier key while our modifier trigger is held (e.g. Right Option + Shift),
        // treat as a modifier chord and abort immediately without firing voice dictation/mouthpiece.
        if keyCode != triggerCode {
            if isModifierTriggerPressed && !modifierComboAborted,
               let otherFlag = KeyCodeNames.modifierFlag(for: keyCode),
               flags.contains(otherFlag) {
                abortActiveModifierCombo()
            }
            return
        }

        let isDown = flags.contains(triggerFlag)
        if isDown && !isModifierTriggerPressed {
            // Check whether another modifier is already held before our trigger went down (e.g. ⌘ + Right ⌥)
            let primaryModifierMask: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
            let otherModifiers = flags.intersection(primaryModifierMask).subtracting(triggerFlag)
            if !otherModifiers.isEmpty {
                isModifierTriggerPressed = true
                modifierComboAborted = true
                return
            }

            isModifierTriggerPressed = true
            modifierComboAborted = false
            onHardwareKeyActivity?(keyCode, true)
            // When the trigger is also the picker modifier, wait for key-up to distinguish
            // a second tap (confirm) from a shortcut such as Right Option + C.
            if stateMachine.state == .mouthpieceRecording, !stateMachine.swapHoldAndTapActions,
               skillQuickPickerShortcut?.cgEventFlags.contains(triggerFlag) == true {
                pendingMouthpieceConfirm = true
                return
            }

            let input = KeyEventInput(
                keyCode: keyCode,
                isKeyDown: true,
                isAutorepeat: false,
                hasCommandModifier: flags.contains(.maskCommand)
            )
            let outcome = stateMachine.handle(input)
            for action in outcome.actions {
                onAction?(action)
            }
        } else if !isDown && isModifierTriggerPressed {
            isModifierTriggerPressed = false
            onHardwareKeyActivity?(keyCode, false)

            if pendingMouthpieceConfirm {
                pendingMouthpieceConfirm = false
                if stateMachine.state == .mouthpieceRecording {
                    let press = KeyEventInput(keyCode: keyCode, isKeyDown: true, isAutorepeat: false, hasCommandModifier: false)
                    for action in stateMachine.handle(press).actions { onAction?(action) }
                }
            }
            if modifierComboAborted {
                modifierComboAborted = false
                return
            }

            let input = KeyEventInput(
                keyCode: keyCode,
                isKeyDown: false,
                isAutorepeat: false,
                hasCommandModifier: flags.contains(.maskCommand)
            )
            let outcome = stateMachine.handle(input)
            for action in outcome.actions {
                onAction?(action)
            }
        }
    }

    /// Processes a `.keyDown` or `.keyUp` event. Returns `true` if the event should be consumed (swallowed).
    @discardableResult
    public func processKeyEvent(
        keyCode: UInt16,
        isKeyDown: Bool,
        isAutorepeat: Bool,
        flags: CGEventFlags
    ) -> Bool {
        if !isAutorepeat && (keyCode == stateMachine.triggerKeyCode || keyCode == 64 || keyCode == 79 || keyCode == 80 || keyCode == 90) {
            onHardwareKeyActivity?(keyCode, isKeyDown)
        }

        // 1. Full shortcut recorder (`⌘ / ⌥ / ⌃ / ⇧ + Key`)
        if let shortcutCompletion = shortcutRecordingCompletion {
            if isKeyDown && !isAutorepeat {
                if KeyCodeNames.modifierKeyCodes.contains(keyCode) {
                    return true
                }
                let hasCmd = flags.contains(.maskCommand)
                let hasOpt = flags.contains(.maskAlternate)
                let hasCtrl = flags.contains(.maskControl)
                let hasShift = flags.contains(.maskShift)

                if keyCode == KeyCodeNames.escape && !hasCmd && !hasOpt && !hasCtrl && !hasShift {
                    cancelShortcutRecording()
                } else {
                    let captured = CustomKeyShortcut(
                        keyCode: keyCode,
                        command: hasCmd,
                        option: hasOpt,
                        control: hasCtrl,
                        shift: hasShift
                    )
                    shortcutRecordingCompletion = nil
                    DispatchQueue.main.async {
                        self.isRecordingShortcut = false
                        shortcutCompletion(captured)
                    }
                }
            }
            return true
        }

        // 2. Single-key trigger recorder
        if let completion = keyRecordingCompletion {
            if isKeyDown && !isAutorepeat {
                if keyCode == KeyCodeNames.escape {
                    cancelKeyRecording()
                } else {
                    keyRecordingCompletion = nil
                    DispatchQueue.main.async {
                        self.isRecordingHotkey = false
                        completion(keyCode)
                    }
                }
            }
            return true
        }

        // Discard the HID wheel's F20 echo before global shortcut matching.
        if keyCode == KeyCodeNames.f20, hardwareKeysEnabled, isHIDTelemetryActive?() == true,
           isToastWheelActive?() == true { return true }

        if isEnabled, isKeyDown, isMouthpieceActive?() == true {
            if keyCode == KeyCodeNames.escape {
                guard !isAutorepeat else { return true }
                consumedChordKeyCodes.insert(keyCode)
                stateMachine.reset()
                onAction?(.cancelActiveSession)
                return true
            }
            if skillQuickPickerShortcut?.matches(keyCode: keyCode, flags: flags) == true {
                guard !isAutorepeat else { return true }
                consumedChordKeyCodes.insert(keyCode)
                if pendingMouthpieceConfirm {
                    pendingMouthpieceConfirm = false
                    modifierComboAborted = true
                }
                onOpenSkillQuickPicker?()
                return true
            }
        }

        // 3. Modifier combo anti-conflict guard:
        // If user holds a single-modifier trigger (e.g. Right Option 61) and presses ANY other key
        // (e.g. Right Option + Arrow for word jump, or Right Option + S for Switcher),
        // immediately abort the modifier voice session so normal typing/shortcuts work 100% cleanly.
        if isKeyDown && isModifierTriggerPressed && !modifierComboAborted && keyCode != stateMachine.triggerKeyCode {
            abortActiveModifierCombo()
        }

        // 4. Global Switcher keyboard shortcuts (also toggles/closes when Switcher is already visible)
        if isEnabled && isKeyDown && !isAutorepeat {
            if let aiShortcut = aiSessionSwitcherShortcut, aiShortcut.matches(keyCode: keyCode, flags: flags) {
                onOpenAISessionSwitcher?()
                return true
            }
            if let winShortcut = windowSwitcherShortcut, winShortcut.matches(keyCode: keyCode, flags: flags) {
                onOpenWindowSwitcher?()
                return true
            }
            if skillQuickPickerShortcut?.matches(keyCode: keyCode, flags: flags) == true {
                onOpenSkillQuickPicker?()
                return true
            }
        }

        // 5. Handle keyboard navigation while Switcher overlay is visible.
        if isSwitcherActive?() == true {
            if isKeyDown {
                if onSwitcherKeyDown?(keyCode) == true {
                    return true
                }
            } else {
                let navKeys: Set<UInt16> = [
                    KeyCodeNames.escape, KeyCodeNames.returnKey, KeyCodeNames.keypadEnter,
                    KeyCodeNames.upArrow, KeyCodeNames.downArrow
                ]
                if navKeys.contains(keyCode) {
                    return true
                }
            }
        }

        // Always consume trailing keyUp for any onboard companion key swallowed on keyDown during a chord or preselect.
        if !isKeyDown {
            if consumedChordKeyCodes.remove(keyCode) != nil {
                return true
            }
            if consumedPreselectKeyCodes.remove(keyCode) != nil {
                return true
            }
        }

        guard isEnabled else {
            return false
        }

        // 5.2 v1.3.0 Skill Pre-Selection Capsule keyboard/fallback interception
        if isSkillPreselectActive?() == true {
            if isKeyDown {
                if isAutorepeat && consumedPreselectKeyCodes.contains(keyCode) {
                    return true
                }
                if !isAutorepeat && isSkillPreselectInterceptableKey(keyCode: keyCode, flags: flags) {
                    // When Vendor HID 0xFF00 is connected, swallow F18/F19 keyboard echoes silently to avoid double-trigger.
                    if (keyCode == KeyCodeNames.f18 || keyCode == KeyCodeNames.f19) && isHIDTelemetryActive?() == true {
                        consumedPreselectKeyCodes.insert(keyCode)
                        return true
                    }
                    if onSkillPreselectKey?(keyCode, flags) == true {
                        consumedPreselectKeyCodes.insert(keyCode)
                        return true
                    }
                }
            }
        }

        // 5.5 Hardware dictation chord interception for onboard USB keyboard fallback keys (Report ID 0x01):
        // When the receiver emits onboard keycodes (Backspace 51 / ⌘Z / Return 36 / ⌥Return) while holding
        // hardware Button A (F17 or HID dictation/pre-roll), intercept and route to chorded skill switching.
        let isNonModifierTrigger = !KeyCodeNames.modifierKeyCodes.contains(stateMachine.triggerKeyCode)
        let isLocalF17HoldActive = hardwareKeysEnabled && isNonModifierTrigger
            && ScepterHardwareButton.exactFrom(virtualKeyCode: stateMachine.triggerKeyCode) == .buttonA
            && stateMachine.state != .idle
        let isHardwareChordWindowActive = isLocalF17HoldActive || (isHardwareDictationChordActive?() == true)

        if isHardwareChordWindowActive {
            if isKeyDown {
                if isAutorepeat && consumedChordKeyCodes.contains(keyCode) {
                    return true
                }
                if !isAutorepeat, let mapped = mapOnboardChordCompanionKey(keyCode: keyCode, flags: flags) {
                    if onChordCompanionKeyDuringHardwareHold?(mapped.0, mapped.1) == true {
                        consumedChordKeyCodes.insert(keyCode)
                        return true
                    }
                }
            }
        }

        // 6. Protocol v2 Vendor HID (0xFF00) exclusivity for F17–F20
        if hardwareKeysEnabled, let button = ScepterHardwareButton.exactFrom(virtualKeyCode: keyCode) {
            if isHIDTelemetryActive?() == true {
                return true
            }
            if keyCode != stateMachine.triggerKeyCode {
                if !isAutorepeat, let handler = onFallbackHardwareKey, handler(button, isKeyDown) {
                    return true
                }
                return true
            }
        }

        let input = KeyEventInput(
            keyCode: keyCode,
            isKeyDown: isKeyDown,
            isAutorepeat: isAutorepeat,
            hasCommandModifier: flags.contains(.maskCommand)
        )

        let outcome = stateMachine.handle(input)
        for action in outcome.actions {
            onAction?(action)
        }

        return outcome.consumeEvent
    }

    private func isSkillPreselectInterceptableKey(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        let hasCmd = flags.contains(.maskCommand)
        let hasOpt = flags.contains(.maskAlternate)
        let hasCtrl = flags.contains(.maskControl)
        let hasShift = flags.contains(.maskShift)

        switch keyCode {
        case KeyCodeNames.escape:
            return !hasCmd && !hasOpt && !hasCtrl && !hasShift
        case KeyCodeNames.returnKey, KeyCodeNames.keypadEnter:
            return !hasCmd && !hasCtrl && !hasShift
        case KeyCodeNames.deleteKey:
            return !hasCmd && !hasOpt && !hasCtrl && !hasShift
        case KeyCodeNames.keyZ:
            return hasCmd && !hasOpt && !hasCtrl && !hasShift
        case KeyCodeNames.f18, KeyCodeNames.f19:
            return true
        default:
            return false
        }
    }

    private func mapOnboardChordCompanionKey(
        keyCode: UInt16,
        flags: CGEventFlags
    ) -> (ScepterHardwareButton, ScepterHardwareGesture)? {
        let hasCmd = flags.contains(.maskCommand)
        let hasOpt = flags.contains(.maskAlternate)
        let hasCtrl = flags.contains(.maskControl)
        let hasShift = flags.contains(.maskShift)

        switch keyCode {
        case KeyCodeNames.deleteKey:
            guard !hasCmd && !hasOpt && !hasCtrl && !hasShift else { return nil }
            return (.buttonC, .single)
        case KeyCodeNames.keyZ:
            guard hasCmd && !hasOpt && !hasCtrl && !hasShift else { return nil }
            return (.buttonC, .double)
        case KeyCodeNames.returnKey, KeyCodeNames.keypadEnter:
            guard !hasCmd && !hasCtrl && !hasShift else { return nil }
            return (.buttonB, hasOpt ? .double : .single)
        default:
            return nil
        }
    }

    private func abortActiveModifierCombo() {
        pendingMouthpieceConfirm = false
        modifierComboAborted = true
        let wasActiveOrPending = (stateMachine.state != .idle)
        stateMachine.reset()
        if wasActiveOrPending {
            onAction?(.cancelActiveSession)
        }
    }

    // MARK: - Ordinary discrete scrolling

    private static let acceleratedAxis1 = CGEventField(rawValue: 176)
    private static let rawAxis1 = CGEventField(rawValue: 178)

    /// Mutate the original event in place. Do not repost, quantize, or touch horizontal scrolling.
    @discardableResult
    public static func invertDiscreteScrollWheelEventIfNeeded(_ event: CGEvent) -> Bool {
        guard event.getIntegerValueField(.eventSourceUserData) != OpenScepterEventTag.userDataValue,
              event.type == .scrollWheel,
              event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
              event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0,
              event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0 else { return false }

        // CoreGraphics recalculates finer deltas when setting the line delta.
        // Snapshot every precision first, then restore them in coarse-to-fine order.
        let lines = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
        let fixed = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
        let points = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
        let accelerated = acceleratedAxis1.map { event.getDoubleValueField($0) } ?? 0
        let raw = rawAxis1.map { event.getDoubleValueField($0) } ?? 0
        guard lines != 0 || fixed != 0 || points != 0 || accelerated != 0 || raw != 0 else { return false }

        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: -lines)
        event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: -fixed)
        event.setDoubleValueField(.scrollWheelEventPointDeltaAxis1, value: -points)
        if let acceleratedAxis1, accelerated != 0 {
            event.setDoubleValueField(acceleratedAxis1, value: -accelerated)
        }
        if let rawAxis1, raw != 0 {
            event.setDoubleValueField(rawAxis1, value: -raw)
        }
        event.setIntegerValueField(.eventSourceUserData, value: OpenScepterEventTag.userDataValue)
        return true
    }

    // MARK: - CGEventTap Callback

    func handleCGEvent(
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        // Re-enable automatically if macOS temporarily disabled the tap due to timeout.
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // The switcher must receive the original deltas and apply its own direction exactly once.
        if type == .scrollWheel {
            guard isSwitcherActive?() == true else {
                if isEnabled, isToastWheelActive?() == true,
                   event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
                   event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0,
                   event.getIntegerValueField(.scrollWheelEventScrollPhase) == 0,
                   normalWheelSource.matches(event) {
                    let delta = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                    if delta != 0 {
                        onToastWheelDelta?(delta)
                        return nil
                    }
                }
                if isEnabled, isReverseNormalWheelEnabled?() == true,
                   event.getIntegerValueField(.scrollWheelEventIsContinuous) == 0,
                   normalWheelSource.matches(event) {
                    Self.invertDiscreteScrollWheelEventIfNeeded(event)
                }
                return Unmanaged.passUnretained(event)
            }
            let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let delta: Double
            if isContinuous {
                delta = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            } else {
                delta = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            }
            let scrollPhase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
            let momentumPhase = event.getIntegerValueField(.scrollWheelEventMomentumPhase)
            onSwitcherScrollEvent?(delta, isContinuous, scrollPhase, momentumPhase)
            onSwitcherScrollDelta?(delta, isContinuous)
            return nil
        }

        // Ignore synthetic events created by OpenScepter itself.
        if event.getIntegerValueField(.eventSourceUserData) == OpenScepterEventTag.userDataValue {
            return Unmanaged.passUnretained(event)
        }

        if type == .flagsChanged {
            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            processFlagsChanged(keyCode: keyCode, flags: event.flags)
            // Never swallow flagsChanged so system modifier state remains intact.
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let shouldConsume = processKeyEvent(
            keyCode: keyCode,
            isKeyDown: type == .keyDown,
            isAutorepeat: isAutorepeat,
            flags: event.flags
        )
        return shouldConsume ? nil : Unmanaged.passUnretained(event)
    }
}

private extension DispatchQueue {
    static var isMain: Bool {
        Thread.isMainThread
    }
}
