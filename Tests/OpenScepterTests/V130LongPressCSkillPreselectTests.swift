import CoreGraphics
import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v1.3.0 Long-Press C Skill Pre-Selection Capsule")
struct V130LongPressCSkillPreselectTests {
    private static let sampleSkills: [VoiceSkill] = [
        VoiceSkill(
            id: "workmsg",
            presetID: "workmsg",
            name: "职场即时消息",
            iconName: "bubble.left.and.bubble.right",
            systemPrompt: "职场整理",
            isEnabled: false,
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "translate",
            presetID: "translate",
            name: "口述直译英文",
            iconName: "globe",
            systemPrompt: "直译英文",
            isEnabled: false,
            bypassShortUtterances: false,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "aiprompt",
            presetID: "aiprompt",
            name: "AI 提示词整理",
            iconName: "sparkles",
            systemPrompt: "提示词",
            isEnabled: false,
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        )
    ]

    // MARK: - 1. AppConfig Default & Migration

    @Test("Default AppConfig binds buttonC.longPress to .skillQuickPicker, migrates legacy v1.2.x JSON, and respects user overrides afterwards")
    func defaultBindingMigrationAndUserOverrideRespect() throws {
        // 1. Fresh default config
        let fresh = AppConfig()
        #expect(fresh.bindings(for: .buttonC) == ButtonGestureBindings(
            single: .keyboardShortcut(.deleteKey),
            double: .keyboardShortcut(.commandZ),
            longPress: .skillQuickPicker
        ))
        #expect(fresh.didMigrateButtonCLongPressSkillPicker == true)
        #expect(ScepterBoundAction.skillQuickPicker.isVoiceOrMouthpiece == false)
        #expect(ScepterBoundAction.skillQuickPicker.displayName == "技能快捷预选")
        #expect(ScepterBoundAction.skillQuickPicker.compactLabel == "技能切换")

        // Round-trip encode/decode of .skillQuickPicker
        let actionData = try JSONEncoder().encode(ScepterBoundAction.skillQuickPicker)
        let actionString = String(data: actionData, encoding: .utf8) ?? ""
        #expect(actionString.contains("\"skillQuickPicker\""))
        let decodedAction = try JSONDecoder().decode(ScepterBoundAction.self, from: actionData)
        #expect(decodedAction == .skillQuickPicker)

        // 2. Legacy v1.2.x config.json (buttonC.longPress == none, no didMigrateButtonCLongPressSkillPicker key)
        let legacyV12JSON = """
        {
          "buttonBindings": {
            "buttonA": {
              "single": { "type": "mouthpiece" },
              "double": { "type": "keyboardShortcut", "shortcut": { "keyCode": 0, "command": true, "option": false, "control": false, "shift": false } },
              "longPress": { "type": "voiceDictation" }
            },
            "buttonB": {
              "single": { "type": "keyboardShortcut", "shortcut": { "keyCode": 36, "command": false, "option": false, "control": false, "shift": false } },
              "double": { "type": "keyboardShortcut", "shortcut": { "keyCode": 36, "command": false, "option": true, "control": false, "shift": false } },
              "longPress": { "type": "none" }
            },
            "buttonC": {
              "single": { "type": "keyboardShortcut", "shortcut": { "keyCode": 51, "command": false, "option": false, "control": false, "shift": false } },
              "double": { "type": "keyboardShortcut", "shortcut": { "keyCode": 6, "command": true, "option": false, "control": false, "shift": false } },
              "longPress": { "type": "none" }
            },
            "wheel": {
              "single": { "type": "windowSwitcher" },
              "double": { "type": "none" },
              "longPress": { "type": "aiSessionSwitcher" }
            }
          }
        }
        """
        let migrated = try JSONDecoder().decode(AppConfig.self, from: Data(legacyV12JSON.utf8))
        #expect(migrated.bindings(for: .buttonC).longPress == .skillQuickPicker)
        #expect(migrated.bindings(for: .buttonC).single == .keyboardShortcut(.deleteKey))
        #expect(migrated.bindings(for: .buttonC).double == .keyboardShortcut(.commandZ))
        #expect(migrated.didMigrateButtonCLongPressSkillPicker == true)

        // Verify ConfigStore persists the migrated flag back to config.json on load
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterV130Migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        try Data(legacyV12JSON.utf8).write(to: configURL)

        let store = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: tempDir.appendingPathComponent("empty"))
        #expect(store.config.bindings(for: .buttonC).longPress == .skillQuickPicker)
        #expect(store.config.didMigrateButtonCLongPressSkillPicker == true)

        // Persisted JSON on disk now contains didMigrateButtonCLongPressSkillPicker = true
        let persistedText = try String(contentsOf: configURL, encoding: .utf8)
        #expect(persistedText.contains("didMigrateButtonCLongPressSkillPicker"))
        #expect(persistedText.contains("skillQuickPicker"))

        // 3. If user manually sets buttonC.longPress back to .none after migration, reloading MUST preserve .none!
        store.update { cfg in
            var c = cfg.bindings(for: .buttonC)
            c.longPress = .none
            cfg.setBindings(c, for: .buttonC)
        }

        let reloadedStore = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: tempDir.appendingPathComponent("empty"))
        #expect(reloadedStore.config.didMigrateButtonCLongPressSkillPicker == true)
        #expect(reloadedStore.config.bindings(for: .buttonC).longPress == .none)
    }

    // MARK: - 2. ProtocolV2GestureRouter

    @Test("ProtocolV2GestureRouter never arms microphone pre-roll on Button C, emits .openSkillQuickPicker on C .longStart, and keeps 0ms Backspace on C .single")
    func protocolV2RouterSkillQuickPickerRouting() {
        let router = ProtocolV2GestureRouter()
        let bindings = AppConfig().resolvedHardwareBindings()

        // Even if firmware sent a .trigger for Button C, microphone pre-roll MUST NOT arm
        let triggerCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonC, gesture: .trigger, sequence: 1),
            bindings: bindings
        )
        #expect(triggerCmds.isEmpty)
        #expect(router.isPreRollArmed == false)

        // Long-press C -> .openSkillQuickPicker
        let longStartCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonC, gesture: .longStart, sequence: 2),
            bindings: bindings
        )
        #expect(longStartCmds == [.openSkillQuickPicker])
        #expect(router.activeOrigin == .none)

        // Release C -> empty
        let longEndCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonC, gesture: .longEnd, sequence: 3),
            bindings: bindings
        )
        #expect(longEndCmds.isEmpty)

        // Idle single-tap C -> still emits Backspace (keyCode 51) at 0ms
        let singleCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonC, gesture: .single, sequence: 4),
            bindings: bindings
        )
        #expect(singleCmds == [.postShortcut(.deleteKey)])

        // Idle double-tap C -> still emits ⌘Z
        let doubleCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonC, gesture: .double, sequence: 5),
            bindings: bindings
        )
        #expect(doubleCmds == [.postShortcut(.commandZ)])
    }

    // MARK: - 3. Pre-Selection Lifecycle & HotkeyInterceptor

    @Test("Pre-selection jumps to first skill on open, cycles on tap/double-tap, collapses preview on A hold while keeping short-utterance bypass, and intercepts keys only while active")
    func preselectLifecycleAndHotkeyInterceptor() {
        // 1. Pre-selection selector flow: open -> immediately jumps to workmsg (index 1)
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        selector.cycleNext()
        #expect(selector.previewIndex == 1)
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")
        #expect(selector.wasManuallyConfirmed == true)

        // Tap C -> advances to index 2 (translate)
        selector.cycleNext()
        #expect(selector.previewIndex == 2)
        #expect(selector.effectiveSkillForFinish?.id == "translate")

        // Double-tap C (+2 steps) -> wraps index 2 -> 3 (aiprompt) -> 0 (rawDictation)
        selector.cycleNext()
        selector.cycleNext()
        #expect(selector.previewIndex == 0)
        #expect(selector.effectiveSkillForFinish == nil)

        // Tap C once more -> back to index 1 (workmsg)
        selector.cycleNext()
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")

        // Transition into Hold-A dictation: collapsePreviewKeepingSelection() hides marquee but preserves workmsg + short-utterance bypass
        selector.collapsePreviewKeepingSelection()
        #expect(selector.previewIndex == nil)
        #expect(selector.hudPreviewPills() == nil)
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.hudConfirmedSkillLabel == "⚡ 职场即时消息")
        #expect(selector.shouldTriggerRewrite(transcript: "好的收到") == true)

        // 2. HotkeyInterceptor preselect interception & idle passthrough
        let interceptor = HotkeyInterceptor(triggerKeyCode: KeyCodeNames.f17)
        var preselectOpen = false
        var receivedKeys: [(UInt16, Bool)] = [] // (keyCode, hasCmd)

        interceptor.isSkillPreselectActive = { preselectOpen }
        interceptor.onSkillPreselectKey = { keyCode, flags in
            receivedKeys.append((keyCode, flags.contains(.maskCommand)))
            return true
        }

        // Idle: Backspace, ⌘Z, Esc, Return pass through 100% untouched
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: true, isAutorepeat: false, flags: [.maskCommand]) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.escape, isKeyDown: true, isAutorepeat: false, flags: []) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
        #expect(receivedKeys.isEmpty)

        // Active preselect: Backspace(51), ⌘Z, Return(36), Esc(53) are intercepted & swallowed (including matching keyUp)
        preselectOpen = true
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: false, flags: []) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: false, isAutorepeat: false, flags: []) == true)

        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: true, isAutorepeat: false, flags: [.maskCommand]) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: false, isAutorepeat: false, flags: [.maskCommand]) == true)

        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: true, isAutorepeat: false, flags: []) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: false, isAutorepeat: false, flags: []) == true)

        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.escape, isKeyDown: true, isAutorepeat: false, flags: []) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.escape, isKeyDown: false, isAutorepeat: false, flags: []) == true)

        #expect(receivedKeys.count == 4)
        #expect(receivedKeys[0].0 == KeyCodeNames.deleteKey && receivedKeys[0].1 == false)
        #expect(receivedKeys[1].0 == KeyCodeNames.keyZ && receivedKeys[1].1 == true)
        #expect(receivedKeys[2].0 == KeyCodeNames.returnKey && receivedKeys[2].1 == false)
        #expect(receivedKeys[3].0 == KeyCodeNames.escape && receivedKeys[3].1 == false)

        // Closed again: Backspace passes through 100% untouched
        preselectOpen = false
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
    }
}
