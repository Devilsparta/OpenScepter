import ApplicationServices
import Cocoa
import Foundation

/// Tag stamped onto synthetic CGEvent instances produced by OpenScepter (e.g., ⌘A / ⌘C / ⌘V)
/// so the global event tap never confuses our own synthetic shortcuts with hardware input.
public enum OpenScepterEventTag {
    public static let userDataValue: Int64 = 0x4F53_4350 // "OSCP"
}

public enum AccessibilityStatus: Equatable, Sendable {
    case granted
    case denied
}

/// Global macOS HID CGEventTap wrapper driving `HotkeyStateMachine`, shortcut recording,
/// keyboard-channel fallback for F17–F20, and zero-overhead scroll-wheel interception
/// while the Switcher overlay is visible.
public final class HotkeyInterceptor: ObservableObject {
    @Published public private(set) var accessibilityStatus: AccessibilityStatus = .denied
    @Published public private(set) var isTapRunning: Bool = false
    @Published public private(set) var isRecordingHotkey: Bool = false
    @Published public private(set) var isRecordingShortcut: Bool = false

    public var isEnabled: Bool = true
    public var onAction: ((HotkeyAction) -> Void)?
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

    /// Switcher overlay hooks: checked with zero allocations on every `.scrollWheel` event.
    public var isSwitcherActive: (() -> Bool)?
    /// Receives vertical scroll wheel delta when the Switcher overlay is visible.
    public var onSwitcherScrollDelta: ((Double, Bool) -> Void)?
    /// Receives keyDown events while Switcher overlay is visible; return `true` to consume.
    public var onSwitcherKeyDown: ((UInt16) -> Bool)?

    public let stateMachine: HotkeyStateMachine

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var keyRecordingCompletion: ((UInt16) -> Void)?
    private var shortcutRecordingCompletion: ((CustomKeyShortcut) -> Void)?

    public init(
        triggerKeyCode: UInt16 = KeyCodeNames.f17,
        holdThresholdMs: Int = 240,
        doubleTapAvoidanceEnabled: Bool = true,
        doubleTapAvoidanceMs: Int = 180,
        swapHoldAndTapActions: Bool = false
    ) {
        self.stateMachine = HotkeyStateMachine(
            triggerKeyCode: triggerKeyCode,
            holdThresholdMs: holdThresholdMs,
            doubleTapAvoidanceEnabled: doubleTapAvoidanceEnabled,
            doubleTapAvoidanceMs: doubleTapAvoidanceMs,
            swapHoldAndTapActions: swapHoldAndTapActions
        )
        self.stateMachine.onAsyncAction = { [weak self] action in
            self?.onAction?(action)
        }
        refreshAccessibilityStatus()
    }

    deinit {
        stop()
    }

    @discardableResult
    public func refreshAccessibilityStatus() -> AccessibilityStatus {
        let trusted = AXIsProcessTrusted()
        let status: AccessibilityStatus = trusted ? .granted : .denied
        if DispatchQueue.isMain {
            self.accessibilityStatus = status
        } else {
            DispatchQueue.main.async {
                self.accessibilityStatus = status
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
        DispatchQueue.main.async {
            self.accessibilityStatus = status
        }
        return trusted
    }

    public func updateConfiguration(
        triggerKeyCode: UInt16,
        holdThresholdMs: Int,
        doubleTapAvoidanceEnabled: Bool,
        doubleTapAvoidanceMs: Int,
        swapHoldAndTapActions: Bool,
        isEnabled: Bool
    ) {
        self.isEnabled = isEnabled
        stateMachine.triggerKeyCode = triggerKeyCode
        stateMachine.holdThresholdMs = holdThresholdMs
        stateMachine.doubleTapAvoidanceEnabled = doubleTapAvoidanceEnabled
        stateMachine.doubleTapAvoidanceMs = doubleTapAvoidanceMs
        stateMachine.swapHoldAndTapActions = swapHoldAndTapActions
        if !isEnabled {
            stateMachine.reset()
        }
    }

    public func notifySessionEndedExternally() {
        stateMachine.notifySessionEndedExternally()
    }

    /// Starts one-shot key recording in the Settings panel (single virtual keyCode).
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
            (1 << CGEventType.scrollWheel.rawValue)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, userInfo in
                guard let userInfo else {
                    return Unmanaged.passUnretained(event)
                }
                let interceptor = Unmanaged<HotkeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
                return interceptor.handleCGEvent(proxy: proxy, type: type, event: event)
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

    public func stop() {
        stateMachine.reset()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        DispatchQueue.main.async {
            self.isTapRunning = false
        }
    }

    private func handleCGEvent(
        proxy: CGEventTapProxy,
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

        // Fast zero-overhead pass-through for scrollWheel when SwitcherPanel is hidden.
        if type == .scrollWheel {
            guard isSwitcherActive?() == true else {
                return Unmanaged.passUnretained(event)
            }
            let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
            let delta: Double
            if isContinuous {
                delta = event.getDoubleValueField(.scrollWheelEventPointDeltaAxis1)
            } else {
                delta = event.getDoubleValueField(.scrollWheelEventDeltaAxis1)
            }
            onSwitcherScrollDelta?(delta, isContinuous)
            return nil
        }

        guard type == .keyDown || type == .keyUp else {
            return Unmanaged.passUnretained(event)
        }

        // Ignore synthetic events created by OpenScepter itself.
        if event.getIntegerValueField(.eventSourceUserData) == OpenScepterEventTag.userDataValue {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let isAutorepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0

        if !isAutorepeat && (keyCode == stateMachine.triggerKeyCode || keyCode == 64 || keyCode == 79 || keyCode == 80 || keyCode == 90) {
            let isDown = (type == .keyDown)
            onHardwareKeyActivity?(keyCode, isDown)
        }

        // Handle full shortcut recorder (`⌘ / ⌥ / ⌃ / ⇧ + Key`) first.
        if let shortcutCompletion = shortcutRecordingCompletion {
            if type == .keyDown && !isAutorepeat {
                if KeyCodeNames.modifierKeyCodes.contains(keyCode) {
                    return nil
                }
                let flags = event.flags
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
            return nil
        }

        // Handle legacy single-key recorder mode.
        if let completion = keyRecordingCompletion {
            if type == .keyDown && !isAutorepeat {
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
            return nil
        }

        // Handle keyboard navigation while Switcher overlay is visible.
        if isSwitcherActive?() == true {
            if type == .keyDown {
                if onSwitcherKeyDown?(keyCode) == true {
                    return nil
                }
            } else if type == .keyUp {
                let navKeys: Set<UInt16> = [
                    KeyCodeNames.escape, KeyCodeNames.returnKey, KeyCodeNames.keypadEnter,
                    KeyCodeNames.upArrow, KeyCodeNames.downArrow
                ]
                if navKeys.contains(keyCode) {
                    return nil
                }
            }
        }

        guard isEnabled else {
            return Unmanaged.passUnretained(event)
        }

        // When Protocol v2 Vendor HID (0xFF00) is connected, it exclusively drives F17(64)/F18(79)/F19(80)/F20(90).
        // Still consume keyboard-channel echoes to silence macOS alert beeps, and NEVER invoke onFallbackHardwareKey.
        if let button = ScepterHardwareButton.exactFrom(virtualKeyCode: keyCode) {
            if isHIDTelemetryActive?() == true {
                return nil
            }
            if keyCode != stateMachine.triggerKeyCode {
                if !isAutorepeat, let handler = onFallbackHardwareKey, handler(button, type == .keyDown) {
                    return nil
                }
                return nil
            }
        }

        let input = KeyEventInput(
            keyCode: keyCode,
            isKeyDown: type == .keyDown,
            isAutorepeat: isAutorepeat,
            hasCommandModifier: event.flags.contains(.maskCommand)
        )

        let outcome = stateMachine.handle(input)
        for action in outcome.actions {
            onAction?(action)
        }

        return outcome.consumeEvent ? nil : Unmanaged.passUnretained(event)
    }
}

private extension DispatchQueue {
    static var isMain: Bool {
        Thread.isMainThread
    }
}
