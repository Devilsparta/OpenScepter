import AppKit
import Testing
@testable import OpenScepterCore

extension AppKitIntegrationTests {
    @Suite("v1.4.2 live mouthpiece capture and DeepSeek Flash")
    struct V142MouthpieceLiveCaptureAndFlashModelTests {
        let app = ForegroundAppInfo(name: "Test", bundleIdentifier: "com.google.antigravity", processIdentifier: 1)
    }
}

extension AppKitIntegrationTests.V142MouthpieceLiveCaptureAndFlashModelTests {
    @Test func migrateOnceAndPersistEvenWhenOtherMigrationsAreComplete() throws {
        #expect(AppConfig().llmModel == "deepseek-flash")
        #expect(AppConfig().didMigrateV142DeepSeekFlashModel)
        #expect(MouthpieceConfiguration(apiKey: "").model == "deepseek-flash")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("config.json")
        let legacy = """
        {"llmBaseURL":"https://API.DeepSeek.com/v1","llmModel":"deepseek-chat",
         "llmPrewarmEnabled":false,"didMigrateV140GlobalAndGentleSkill":true,
         "didMigrateButtonCLongPressSkillPicker":true}
        """
        try Data(legacy.utf8).write(to: file)
        let store = ConfigStore(baseDirectory: dir, whisPromptSupportDirectory: dir)
        #expect(store.config.llmModel == "deepseek-flash")
        #expect(!store.config.llmPrewarmEnabled)
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(saved["llmModel"] as? String == "deepseek-flash")
        #expect(saved["didMigrateV142DeepSeekFlashModel"] as? Bool == true)

        store.config.llmModel = "deepseek-chat"
        try store.save()
        store.load()
        #expect(store.config.llmModel == "deepseek-chat")
    }

    @Test func preserveCustomModelsAndEndpoints() throws {
        for (url, name) in [
            ("https://api.deepseek.com", "deepseek-v4-pro"),
            ("https://api.deepseek.com", "deepseek-chat-custom"),
            ("https://proxy.example.test", "deepseek-chat"),
            ("https://api.deepseek.com", "deepseek-flash")
        ] {
            let config = AppConfig(llmBaseURL: url, llmModel: name, didMigrateV142DeepSeekFlashModel: false)
            let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(config))
            #expect(decoded.llmModel == name)
            #expect(decoded.didMigrateV142DeepSeekFlashModel)
        }
    }

    @Test(arguments: [false, true])
    func singleBCancelsRecordingWithoutReturn(hold: Bool) {
        let router = ProtocolV2GestureRouter()
        let bindings = AppConfig(swapHoldAndTapActions: hold).resolvedHardwareBindings()
        _ = router.handle(event: .init(button: .buttonA, gesture: .trigger, sequence: 1), bindings: bindings)
        _ = router.handle(event: .init(button: .buttonA, gesture: hold ? .longStart : .single, sequence: 2),
                          bindings: bindings)
        #expect(router.activeOrigin == (hold ? .holdMouthpiece : .tapMouthpiece))
        let c = ScepterKeyGestureEvent(button: .buttonC, gesture: .single, sequence: 3)
        #expect(router.consumeMouthpieceCancel(c, menuBarState: .mouthpiece) == nil)
        #expect(router.handle(event: c, bindings: bindings) == [.cycleMouthpieceSkill(steps: 1)])
        let double = ScepterKeyGestureEvent(button: .buttonC, gesture: .double, sequence: 4)
        #expect(router.handle(event: double, bindings: bindings) == [.cycleMouthpieceSkill(steps: 2)])
        for gesture in [ScepterHardwareGesture.trigger, .longStart, .longEnd] {
            let event = ScepterKeyGestureEvent(button: .buttonC, gesture: gesture, sequence: 5)
            #expect(router.handle(event: event, bindings: bindings).isEmpty)
        }
        #expect(router.activeOrigin == (hold ? .holdMouthpiece : .tapMouthpiece))
        let b = ScepterKeyGestureEvent(button: .buttonB, gesture: .single, sequence: 6)
        #expect(router.handle(event: b, bindings: bindings) == [.cancelMouthpiece])
        #expect(router.activeOrigin == .none)
        #expect(router.activeButton == nil)
        #expect(!router.isPreRollArmed)
        #expect(router.preRollButton == nil)
        let release = ScepterKeyGestureEvent(button: .buttonA, gesture: .longEnd, sequence: 4)
        #expect(router.handle(event: release, bindings: bindings).isEmpty)
        #expect(router.handle(event: c, bindings: bindings) == [.postShortcut(.deleteKey)])
    }

    @Test func cancelAlsoHandlesMenuOnlyAndLegacySessions() {
        let router = ProtocolV2GestureRouter()
        let b = ScepterKeyGestureEvent(button: .buttonB, gesture: .single, sequence: 1)
        #expect(router.consumeMouthpieceCancel(b, menuBarState: .mouthpiece) == .cancelMouthpiece)
        #expect(router.consumeMouthpieceCancel(b, menuBarState: .dictation) == nil)
        router.activeOrigin = .tapMouthpiece
        let commands = router.handle(event: b, primaryButton: .buttonA, swapHoldAndTapActions: false,
                                     doubleTapAvoidanceEnabled: true, enableCompanionButtons: true)
        #expect(commands == [.cancelMouthpiece])
        #expect(router.activeOrigin == .none)
    }

    @Test @MainActor func successiveDraftsUseLiveCopyAndCollapseSelection() async {
        #expect(KeyCodeNames.rightArrow == 124)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let original = NSPasteboardItem()
        original.setString("original", forType: .string)
        original.setData(Data([1, 2, 3]), forType: .init("org.example.binary"))
        board.writeObjects([original])
        for draft in ["第一版", "改好的词\n新听写的段落"] {
            var keys: [UInt16] = []
            let context = await FocusTextBridge.captureLiveContext(
                app: app, hasSelection: false, pasteboard: board,
                postKey: { code, flags in
                    keys.append(code)
                    #expect(flags == (code == 124 ? [] : .maskCommand))
                    if code == KeyCodeNames.keyC {
                        board.clearContents()
                        board.setString(draft, forType: .string)
                    }
                    return true
                },
                readSelection: { Issue.record("Unexpected AX fallback"); return "旧草稿" },
                isTargetActive: { true }
            )
            #expect(keys == [KeyCodeNames.keyA, KeyCodeNames.keyC, 124])
            #expect(context.sourceText == draft)
            #expect(context.captureScope == .selectAllCopy)
            #expect(context.captureScope.shouldReplaceWholeFieldOnWriteBack)
            #expect(board.string(forType: .string) == "original")
            #expect(board.data(forType: .init("org.example.binary")) == Data([1, 2, 3]))
        }
    }

    @Test @MainActor func emptyFieldNeverRestoresStaleDraft() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("unrelated clipboard text", forType: .string)
        let count = board.changeCount
        var keys: [UInt16] = []
        let context = await FocusTextBridge.captureLiveContext(
            app: app, hasSelection: false, pasteboard: board,
            postKey: { code, _ in keys.append(code); return true },
            readSelection: { Issue.record("Unexpected AX fallback"); return "上次的草稿" },
            isTargetActive: { true }
        )
        #expect(keys == [KeyCodeNames.keyA, KeyCodeNames.keyC])
        #expect(context.captureScope == .none)
        #expect(context.sourceText == nil)
        let request = MouthpieceContext(appName: app.name, appBundleIdentifier: app.bundleIdentifier,
                                        sourceText: context.sourceText, voiceInstruction: "写一封邮件")
        #expect(request.mode == .generate)
        #expect(!context.captureScope.shouldReplaceWholeFieldOnWriteBack)
        #expect(board.changeCount == count)
    }

    @Test(arguments: [false, true])
    @MainActor func selectionCopiesOnlyAndFallsBackOnTimeout(copySucceeds: Bool) async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        var keys: [UInt16] = []
        let context = await FocusTextBridge.captureLiveContext(
            app: app, hasSelection: true, pasteboard: board,
            postKey: { code, flags in
                keys.append(code)
                #expect(flags == .maskCommand)
                if copySucceeds {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(20))
                        board.clearContents()
                        board.setString("live", forType: .string)
                    }
                }
                return true
            },
            readSelection: { "AX selection" },
            isTargetActive: { true }
        )
        #expect(keys == [KeyCodeNames.keyC])
        #expect(context.sourceText == (copySucceeds ? "live" : "AX selection"))
        #expect(context.captureScope == .selection)
        #expect(!context.captureScope.shouldReplaceWholeFieldOnWriteBack)
        #expect(board.string(forType: .string) == "original")
    }

    @Test @MainActor func cancellationAfterSelectAllCollapsesWithoutCopy() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var keys: [UInt16] = []
        let task = Task { @MainActor in
            await FocusTextBridge.captureLiveContext(
                app: app, hasSelection: false, pasteboard: board,
                postKey: { code, _ in
                    keys.append(code)
                    if code == KeyCodeNames.keyA { withUnsafeCurrentTask { $0?.cancel() } }
                    return true
                },
                readSelection: { nil },
                isTargetActive: { true }
            )
        }
        let result = await task.value
        #expect(result.captureScope == .none)
        #expect(keys == [KeyCodeNames.keyA, KeyCodeNames.rightArrow])
    }

    @Test @MainActor func cancellationDuringDelayedCopyRestoresClipboardAndDiscardsResult() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("original", forType: .string)
        let task = Task { @MainActor in
            await FocusTextBridge.captureLiveContext(
                app: app, hasSelection: true, pasteboard: board,
                postKey: { _, _ in
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(20))
                        board.clearContents()
                        board.setString("late selection", forType: .string)
                    }
                    withUnsafeCurrentTask { $0?.cancel() }
                    return true
                },
                readSelection: { "old selection" },
                isTargetActive: { true }
            )
        }
        let result = await task.value
        #expect(result.captureScope == .none)
        #expect(result.sourceText == nil)
        #expect(board.string(forType: .string) == "original")
    }

    @Test @MainActor func switchingAppsAfterSelectAllDoesNotSendKeysToAnotherApp() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        var keys: [UInt16] = []
        let result = await FocusTextBridge.captureLiveContext(
            app: app, hasSelection: false, pasteboard: board,
            postKey: { code, _ in keys.append(code); return true },
            readSelection: { nil },
            isTargetActive: { keys.isEmpty }
        )
        #expect(keys == [KeyCodeNames.keyA])
        #expect(result.captureScope == .none)
    }
}
