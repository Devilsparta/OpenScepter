import CoreGraphics
import Foundation
import Testing
@testable import OpenScepter
@testable import OpenScepterCore

@Suite("v1.5.0 adaptive keyboard and receiver profiles")
struct V150AdaptiveFirstClassDualModeTests {
    @MainActor @Test func telemetryCanBeReleasedWithPendingDisconnect() {
        weak var released: DeviceTelemetryMonitor?
        do {
            let monitor = DeviceTelemetryMonitor()
            released = monitor
            monitor.stop()
        }
        #expect(released == nil)
    }

    private final class MeterCapture: PreviewCapture {
        var uid: String?
        var report: ((Float) -> Void)?
        var stops = 0

        func startLevelPreview(_ device: AudioInputDevice, level: @escaping (Float) -> Void) {
            uid = device.uid
            report = level
        }

        func stop(flushRemaining: Bool) {
            #expect(!flushRemaining)
            stops += 1
            uid = nil
        }
    }

    @MainActor @Test func previewUsesSelectedInputAndRejectsLateSamplesAfterStop() async throws {
        let capture = MeterCapture()
        let device = AudioInputDevice(id: 1, uid: "external", name: "USB", isDefault: false, isWhisPrompt: false)
        let meter = MicrophoneLevelPreviewer(capture: capture)
        #expect(!meter.isRunning && capture.uid == nil)
        meter.start(device: device)
        #expect(capture.uid == "external")
        capture.report?(1.5)
        for _ in 0..<100 where meter.level == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(meter.level == 1)
        let delayed = capture.report
        meter.stop()
        meter.stop()
        #expect(!meter.isRunning && meter.level == 0)
        #expect(capture.stops == 1)
        let short = MicrophoneLevelPreviewer(capture: capture, duration: .milliseconds(20))
        short.start(device: device)
        for _ in 0..<100 where short.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        delayed?(0.8)
        await Task.yield()
        #expect(!short.isRunning && capture.uid == nil)
        #expect(meter.level == 0 && short.level == 0)
        #expect(capture.stops == 2)
    }

    @Test(arguments: [false, true], [false, true])
    func defaultsDependOnConnectionAndManualOverride(connected: Bool, manual: Bool) {
        var config = AppConfig()
        #expect(!config.standaloneKeyboardMode)
        #expect(config.triggerKeyCode == 64)
        #expect(config.keyboardTriggerKeyCode == 61)
        #expect(config.aiSessionSwitcherShortcut == nil)
        #expect(config.skillQuickPickerShortcut == nil)
        #expect(config.windowSwitcherShortcut == nil)
        config.standaloneKeyboardMode = manual
        let keyboard = !connected || manual
        #expect(config.isKeyboardFirstMode(isHardwareConnected: connected) == keyboard)
        #expect(config.effectiveTriggerKeyCode(isHardwareConnected: connected) == (keyboard ? 61 : 64))
        #expect(config.effectiveAISessionSwitcherShortcut(isHardwareConnected: connected) == (keyboard ? .optionS : nil))
        #expect(config.effectiveSkillQuickPickerShortcut(isHardwareConnected: connected) == (keyboard ? .optionC : nil))
        #expect(config.shouldReverseNormalWheel(isHardwareConnected: connected) == !keyboard)
        #expect(config.shouldReverseNormalWheel == !manual)
        config.isEnabled = false
        #expect(!config.shouldReverseNormalWheel(isHardwareConnected: connected))
    }

    @Test func legacyTriggerMigrationAndExplicitKeyboardProfile() throws {
        func decode(_ json: String) throws -> AppConfig {
            try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        }
        var legacy = try decode(#"{"standaloneKeyboardMode":true,"triggerKeyCode":96,"selectedMicrophoneUID":"desk"}"#)
        #expect(legacy.keyboardTriggerKeyCode == KeyCodeNames.f5)
        #expect(legacy.keyboardInput.microphoneUID == "desk")
        #expect(legacy.effectiveTriggerKeyCode(isHardwareConnected: true) == KeyCodeNames.f5)
        legacy.standaloneKeyboardMode = false
        #expect(legacy.effectiveTriggerKeyCode(isHardwareConnected: true) == KeyCodeNames.f17)
        #expect(legacy.effectiveTriggerKeyCode(isHardwareConnected: false) == KeyCodeNames.f5)
        let manual = AppConfig(triggerKeyCode: KeyCodeNames.rightCommand, standaloneKeyboardMode: true)
        #expect(manual.effectiveTriggerKeyCode(isHardwareConnected: true) == KeyCodeNames.rightCommand)
        let saved = try decode(#"{"standaloneKeyboardMode":true,"triggerKeyCode":96,"keyboardTriggerKeyCode":97}"#)
        #expect(saved.effectiveTriggerKeyCode(isHardwareConnected: false) == KeyCodeNames.f6)
        let oldOption = try decode(#"{"triggerKeyCode":61}"#)
        #expect(oldOption.effectiveTriggerKeyCode(isHardwareConnected: true) == KeyCodeNames.f17)
        #expect(oldOption.effectiveTriggerKeyCode(isHardwareConnected: false) == KeyCodeNames.rightOption)
        let hardware = try decode(#"{"triggerKeyCode":96}"#)
        #expect(hardware.effectiveTriggerKeyCode(isHardwareConnected: true) == KeyCodeNames.f5)
        #expect(hardware.effectiveTriggerKeyCode(isHardwareConnected: false) == KeyCodeNames.rightOption)
    }

    @Test func customAndClearedShortcutsSurviveReconnectAndReload() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(baseDirectory: dir, whisPromptSupportDirectory: dir)
        let hardwareBindings = store.config.buttonBindings
        store.update {
            $0.keyboardTriggerKeyCode = KeyCodeNames.f6
            $0.keyboardInput.microphoneUID = "laptop"
            $0.keyboardInput.holdThresholdMs = 360
            $0.keyboardInput.swapHoldAndTapActions = true
            $0.aiSessionSwitcherShortcut = .commandK
            $0.skillQuickPickerShortcut = .commandL
            $0.windowSwitcherShortcut = .optionW
        }
        let saved = try JSONDecoder().decode(AppConfig.self, from: Data(contentsOf: store.configFileURL))
        for connected in [false, true, false] {
            #expect(saved.effectiveTriggerKeyCode(isHardwareConnected: connected) == (connected ? 64 : 97))
            #expect(saved.effectiveAISessionSwitcherShortcut(isHardwareConnected: connected) == .commandK)
            #expect(saved.effectiveSkillQuickPickerShortcut(isHardwareConnected: connected) == .commandL)
        }
        #expect(saved.windowSwitcherShortcut?.matches(keyCode: 13, flags: .maskAlternate) == true)
        #expect(saved.buttonBindings == hardwareBindings)
        #expect(saved.selectedMicrophoneUID == nil)
        #expect(saved.keyboardInput.microphoneUID == "laptop")
        #expect(saved.keyboardInput.holdThresholdMs == 360 && saved.holdThresholdMs == 240)
        #expect(saved.keyboardInput.swapHoldAndTapActions && !saved.swapHoldAndTapActions)
        store.update {
            $0.aiSessionSwitcherShortcut = nil
            $0.skillQuickPickerShortcut = nil
            $0.didClearDefaultAISwitcherShortcut = true
            $0.didClearDefaultSkillPickerShortcut = true
        }
        let cleared = ConfigStore(baseDirectory: dir, whisPromptSupportDirectory: dir).config
        for connected in [false, true, false] {
            #expect(cleared.effectiveAISessionSwitcherShortcut(isHardwareConnected: connected) == nil)
            #expect(cleared.effectiveSkillQuickPickerShortcut(isHardwareConnected: connected) == nil)
        }
        var restored = cleared
        restored.didClearDefaultSkillPickerShortcut = false
        #expect(restored.effectiveSkillQuickPickerShortcut(isHardwareConnected: false) == .optionC)
        #expect(restored.effectiveAISessionSwitcherShortcut(isHardwareConnected: false) == nil)
    }

    @Test func optionCCancelsPendingHoldBeforeOpeningAndIgnoresRepeats() {
        let tap = HotkeyInterceptor()
        tap.updateConfiguration(triggerKeyCode: KeyCodeNames.rightOption, holdThresholdMs: 240,
                                doubleTapAvoidanceEnabled: false, doubleTapAvoidanceMs: 180,
                                swapHoldAndTapActions: false, isEnabled: true,
                                aiSessionSwitcherShortcut: .optionS, skillQuickPickerShortcut: .optionC)
        var actions: [HotkeyAction] = []
        var opened = 0
        tap.onAction = { actions.append($0) }
        tap.onOpenSkillQuickPicker = {
            #expect(tap.stateMachine.state == .idle)
            #expect(actions.last == .cancelActiveSession)
            opened += 1
        }
        defer { tap.onOpenSkillQuickPicker = nil }
        func pressC(_ flags: CGEventFlags, repeated: Bool = false) -> Bool {
            tap.processKeyEvent(keyCode: KeyCodeNames.keyC, isKeyDown: true, isAutorepeat: repeated, flags: flags)
        }
        for flags: CGEventFlags in [[], .maskCommand, [.maskAlternate, .maskShift], [.maskAlternate, .maskControl]] {
            #expect(!pressC(flags))
        }
        #expect(opened == 0)
        for count in 1...2 {
            tap.processFlagsChanged(keyCode: 61, flags: .maskAlternate)
            #expect(tap.stateMachine.state == .pendingHold)
            #expect(pressC(.maskAlternate))
            #expect(tap.modifierComboAborted)
            _ = pressC(.maskAlternate, repeated: true)
            tap.processKeyEvent(keyCode: 8, isKeyDown: false, isAutorepeat: false, flags: .maskAlternate)
            tap.processFlagsChanged(keyCode: 61, flags: [])
            #expect(opened == count)
            #expect(tap.stateMachine.state == .idle)
            #expect(actions == [.startPreRoll, .cancelActiveSession])
            actions.removeAll()
        }
        tap.isEnabled = false
        #expect(!pressC(.maskAlternate))
        #expect(opened == 2)
    }
}
