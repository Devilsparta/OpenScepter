import ApplicationServices
import Cocoa
import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v0.8.0 Experience & Parity")
struct V080ExperienceTests {
    // MARK: - 1. AppConfig Wheel Default, v0.7.0 Migration & Volcengine Auto-Lock

    @Test("AppConfig wheel defaults to single=windowSwitcher, longPress=aiSessionSwitcher, double=none and populates built-in vocabulary")
    func wheelDefaultsAndBuiltInVocabulary() {
        let cfg = AppConfig()
        #expect(cfg.bindings(for: .wheel) == ButtonGestureBindings(
            single: .windowSwitcher,
            double: .none,
            longPress: .aiSessionSwitcher
        ))
        #expect(cfg.preferAppleNativeASR == false)
        #expect(cfg.customVocabulary.contains("Antigravity"))
        #expect(cfg.customVocabulary.contains("Playwriter"))
        #expect(cfg.customVocabulary.contains("OpenScepter"))
        #expect(cfg.customVocabulary.contains("Melos"))
        #expect(cfg.customVocabulary.count == AppConfig.defaultBuiltInVocabulary.count)
    }

    @Test("ConfigStore smoothly migrates v0.7.0 wheel default and auto-activates Volcengine when credentials exist (respecting preferAppleNativeASR)")
    func v070WheelMigrationAndVolcengineAutoActivation() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterV080Config-\(UUID().uuidString)", isDirectory: true)
        let emptyOfficialDir = tempDir.appendingPathComponent("empty-whisprompt", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Seed a legacy v0.7.0 config.json (old wheel default, apple_native provider, empty vocab, no preferAppleNativeASR key)
        //    plus non-empty Volcengine credentials.json.
        let legacyConfigJSON = """
        {
          "asrProvider": "apple_native",
          "customVocabulary": [],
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
              "single": { "type": "aiSessionSwitcher" },
              "double": { "type": "windowSwitcher" },
              "longPress": { "type": "none" }
            }
          }
        }
        """
        let credsJSON = """
        {
          "volcengineAppKey": "test-app-id",
          "volcengineAccessKey": "test-access-token",
          "llmAPIKey": ""
        }
        """
        try legacyConfigJSON.write(to: tempDir.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        try credsJSON.write(to: tempDir.appendingPathComponent("credentials.json"), atomically: true, encoding: .utf8)

        let store = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: emptyOfficialDir)

        // Wheel binding auto-migrated from v0.7.0 default to v0.8.0 default
        #expect(store.config.bindings(for: .wheel) == ButtonGestureBindings(
            single: .windowSwitcher,
            double: .none,
            longPress: .aiSessionSwitcher
        ))
        // Volcengine auto-locked when credentials are non-empty and preferAppleNativeASR == false
        #expect(store.config.asrProvider == .volcengine)
        #expect(store.config.preferAppleNativeASR == false)
        // Empty vocab filled with built-in dev hotwords
        #expect(store.config.customVocabulary.contains("Antigravity"))
        #expect(store.config.customVocabulary.contains("大模型会话"))

        // Verify persisted on disk
        let persistedConfigData = try Data(contentsOf: tempDir.appendingPathComponent("config.json"))
        let persistedDecoded = try JSONDecoder().decode(AppConfig.self, from: persistedConfigData)
        #expect(persistedDecoded.bindings(for: .wheel).single == .windowSwitcher)
        #expect(persistedDecoded.bindings(for: .wheel).longPress == .aiSessionSwitcher)
        #expect(persistedDecoded.asrProvider == .volcengine)

        // 2. When user explicitly opts into macOS Native ASR (`preferAppleNativeASR = true`), respect it on save & reload
        store.config.asrProvider = .appleNative
        store.config.preferAppleNativeASR = true
        try store.save()

        let reloadedNative = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: emptyOfficialDir)
        #expect(reloadedNative.config.preferAppleNativeASR == true)
        #expect(reloadedNative.config.asrProvider == .appleNative)

        // 3. Switching back to Volcengine clears preferAppleNativeASR
        reloadedNative.config.preferAppleNativeASR = false
        reloadedNative.config.asrProvider = .appleNative // stale value
        try reloadedNative.save()
        #expect(reloadedNative.config.asrProvider == .volcengine)
    }

    // MARK: - 2. VocabularyCorrector (Hotwords, Official JSON Import, Custom Rules & Homophones)

    @Test("VocabularyCorrector imports approved active entries from official personal-voice-vocabulary.json and deduplicates")
    func officialPersonalVocabularyImportAndMerge() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterVocabImport-\(UUID().uuidString)", isDirectory: true)
        let profileDir = tempDir.appendingPathComponent("profiles/user-profile-1", isDirectory: true)
        try FileManager.default.createDirectory(at: profileDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let vocabJSON = """
        {
          "approved": [
            "OpenScepter",
            { "term": "SwiftPM", "active": true },
            { "word": "DisabledTerm", "active": false },
            { "target": "Playwriter", "wrong": "play rider" },
            { "canonical": "KimiCode" }
          ]
        }
        """
        let vocabFile = profileDir.appendingPathComponent("personal-voice-vocabulary.json")
        try vocabJSON.write(to: vocabFile, atomically: true, encoding: .utf8)

        let imported = VocabularyCorrector.loadOfficialPersonalVocabulary(from: tempDir)
        #expect(imported.contains("OpenScepter"))
        #expect(imported.contains("SwiftPM"))
        #expect(imported.contains("KimiCode"))
        #expect(imported.contains("play rider=>Playwriter"))
        #expect(!imported.contains("DisabledTerm"))

        // ConfigStore automatically merges official vocabulary on load (read-only)
        let configDir = tempDir.appendingPathComponent("openscepter-cfg", isDirectory: true)
        let store = ConfigStore(baseDirectory: configDir, whisPromptSupportDirectory: tempDir)
        #expect(store.config.customVocabulary.contains("SwiftPM"))
        #expect(store.config.customVocabulary.contains("KimiCode"))
        #expect(store.config.customVocabulary.contains("Antigravity"))
        #expect(!store.config.customVocabulary.contains("DisabledTerm"))

        // Hotword extraction yields clean targets without arrow syntax
        let hotwords = VocabularyCorrector.hotwords(from: ["绘画选择=>会话选择", "play rider->Playwriter", "Antigravity", "antigravity"])
        #expect(hotwords == ["会话选择", "Playwriter", "Antigravity"])
    }

    @Test("VocabularyCorrector applies custom =>/-> rules, built-in homophones, and Latin casing normalization in real time")
    func vocabularyCorrectorRealtimeApplication() {
        let vocab = AppConfig.defaultBuiltInVocabulary + [
            "克劳德=>Claude Code",
            "油管->YouTube"
        ]

        // Homophone fixes
        #expect(VocabularyCorrector.apply(to: "打开大模型绘画进行绘画选择和绘画切换", vocabulary: vocab)
            == "打开大模型会话进行会话选择和会话切换")
        #expect(VocabularyCorrector.apply(to: "帮我切绘画到远端的绘画或者远端绘画", vocabulary: vocab)
            == "帮我切会话到远端的会话或者远端会话")

        // Variant & Latin casing fixes (both surrounded by Chinese and ASCII spaces)
        #expect(VocabularyCorrector.apply(to: "用anti-gravity和play writer测试open scepter", vocabulary: vocab)
            == "用Antigravity和Playwriter测试OpenScepter")
        #expect(VocabularyCorrector.apply(to: "请配置 mcp 和 github 的 prompt", vocabulary: vocab)
            == "请配置 MCP 和 GitHub 的 Prompt")

        // Custom replacement rules (=> and ->)
        #expect(VocabularyCorrector.apply(to: "在克劳德里看油管教程", vocabulary: vocab)
            == "在Claude Code里看YouTube教程")

        // Must NOT corrupt substrings inside longer English words
        #expect(VocabularyCorrector.apply(to: "This is an agentic workflow with subagents", vocabulary: vocab)
            == "This is an agentic workflow with subagents")
    }

    // MARK: - 3. SwitcherViewModel Dual Independent Modes & Hold-Scroll-Release Confirmation

    @Test("SwitcherViewModel .windows mode defaults to index 1 (previous app) and .aiSessions pins running sessions to top")
    @MainActor
    func switcherIndependentModesDefaultSelectionAndSorting() {
        let vm = SwitcherViewModel()

        let win0 = DesktopWindowItem(windowID: 101, pid: 10, appName: "Antigravity", bundleIdentifier: "com.google.antigravity", windowTitle: "OpenScepter")
        let win1 = DesktopWindowItem(windowID: 102, pid: 20, appName: "Chrome", bundleIdentifier: "com.google.Chrome", windowTitle: "GitHub")
        let win2 = DesktopWindowItem(windowID: 103, pid: 30, appName: "Ghostty", bundleIdentifier: "com.mitchellh.ghostty", windowTitle: "zsh")

        var selectedWindow: DesktopWindowItem?
        vm.onSelectWindow = { selectedWindow = $0 }

        // Short-press wheel -> .windows mode defaults to index 1 (MRU previous window)
        vm.present(mode: .windows, openedViaWheelHold: false, initialWindows: [win0, win1, win2])
        #expect(vm.isVisible == true)
        #expect(vm.mode == .windows)
        #expect(vm.selectedIndex == 1)

        // Second short-press confirms immediately -> switches to win1 (Alt+Tab feel)
        vm.confirmSelection()
        #expect(vm.isVisible == false)
        #expect(selectedWindow == win1)

        // Single window falls back to index 0
        vm.present(mode: .windows, openedViaWheelHold: false, initialWindows: [win0])
        #expect(vm.selectedIndex == 0)
        vm.dismiss()

        // Long-press wheel -> .aiSessions mode pins isRunning == true to top, rest descending by lastModified
        let now = Date()
        let idleNewest = AgentSessionItem(sessionId: "s-idle-new", platform: .codex, title: "Idle New", lastModified: now.addingTimeInterval(-10), isRunning: false)
        let runningOlder = AgentSessionItem(sessionId: "s-running", platform: .antigravity, title: "Running AGY", lastModified: now.addingTimeInterval(-300), isRunning: true)
        let idleOldest = AgentSessionItem(sessionId: "s-idle-old", platform: .claudeCode, title: "Idle Old", lastModified: now.addingTimeInterval(-600), isRunning: false)

        vm.present(mode: .aiSessions, openedViaWheelHold: true, initialSessions: [idleOldest, idleNewest, runningOlder])
        #expect(vm.mode == .aiSessions)
        #expect(vm.selectedIndex == 0)
        #expect(vm.sessions.map(\.sessionId) == ["s-running", "s-idle-new", "s-idle-old"])
    }

    @Test("SwitcherViewModel wheel longEnd auto-confirms when scrolled while holding, and stays open when not scrolled")
    @MainActor
    func switcherWheelHoldDualConfirmation() {
        let vm = SwitcherViewModel()
        let now = Date()
        let s0 = AgentSessionItem(sessionId: "s0", platform: .antigravity, title: "Session 0", lastModified: now, isRunning: true)
        let s1 = AgentSessionItem(sessionId: "s1", platform: .codex, title: "Session 1", lastModified: now.addingTimeInterval(-10), isRunning: false)
        let s2 = AgentSessionItem(sessionId: "s2", platform: .claudeCode, title: "Session 2", lastModified: now.addingTimeInterval(-20), isRunning: false)

        var chosen: AgentSessionItem?
        vm.onSelectSession = { chosen = $0 }

        // Case A: Hold wheel -> scroll to s1 -> release (.longEnd) => auto-confirm s1 & dismiss
        vm.present(mode: .aiSessions, openedViaWheelHold: true, initialSessions: [s0, s1, s2])
        #expect(vm.didScrollWhileHoldingWheel == false)
        vm.moveSelection(by: 1)
        #expect(vm.selectedIndex == 1)
        #expect(vm.didScrollWhileHoldingWheel == true)

        let autoConfirmed = vm.handleWheelLongEnd()
        #expect(autoConfirmed == true)
        #expect(vm.isVisible == false)
        #expect(chosen == s1)

        // Case B: Hold wheel -> release (.longEnd) WITHOUT scrolling => stays open for browse + click
        chosen = nil
        vm.present(mode: .aiSessions, openedViaWheelHold: true, initialSessions: [s0, s1, s2])
        let stayedOpenConfirmed = vm.handleWheelLongEnd()
        #expect(stayedOpenConfirmed == false)
        #expect(vm.isVisible == true)
        #expect(chosen == nil)

        // User can now scroll calmly and confirm with single click
        vm.moveSelection(by: 1)
        vm.moveSelection(by: 1)
        #expect(vm.selectedIndex == 2)
        vm.confirmSelection()
        #expect(vm.isVisible == false)
        #expect(chosen == s2)
    }

    // MARK: - 4. FocusTextBridge AXWebArea / Tall Container Filter & Golden Bottom Fallback

    @Test("FocusTextBridge rejects AXWebArea and containers taller than 240pt, falling back to bottom golden sightline (+72pt)")
    func focusTextBridgeRejectsWebAreaAndTallContainers() throws {
        // 1. Compact AXTextArea (height 84 <= 240) -> accepted
        let compactInput = try #require(
            FocusTextBridge.validatedFocusedInputAnchorRect(
                role: kAXTextAreaRole as String,
                axOrigin: CGPoint(x: 320, y: 880),
                axSize: CGSize(width: 640, height: 84),
                primaryScreenMaxY: 1117
            )
        )
        #expect(compactInput == NSRect(x: 320, y: 153, width: 640, height: 84))

        // 2. AXTextField / AXComboBox / AXSearchField at exact 240pt boundary -> accepted
        #expect(
            FocusTextBridge.validatedFocusedInputAnchorRect(
                role: kAXTextFieldRole as String,
                axOrigin: CGPoint(x: 100, y: 400),
                axSize: CGSize(width: 300, height: 240),
                primaryScreenMaxY: 1000
            ) != nil
        )

        // 3. AXWebArea (even when height <= 240) -> strictly rejected (nil)
        #expect(
            FocusTextBridge.validatedFocusedInputAnchorRect(
                role: "AXWebArea",
                axOrigin: CGPoint(x: 0, y: 60),
                axSize: CGSize(width: 1200, height: 120),
                primaryScreenMaxY: 1000
            ) == nil
        )

        // 4. Tall container (height > 240, e.g., 241 or 600) -> strictly rejected (nil)
        #expect(
            FocusTextBridge.validatedFocusedInputAnchorRect(
                role: kAXTextAreaRole as String,
                axOrigin: CGPoint(x: 100, y: 100),
                axSize: CGSize(width: 800, height: 241),
                primaryScreenMaxY: 1000
            ) == nil
        )
        #expect(
            FocusTextBridge.validatedFocusedInputAnchorRect(
                role: kAXTextAreaRole as String,
                axOrigin: CGPoint(x: 100, y: 100),
                axSize: CGSize(width: 800, height: 500),
                primaryScreenMaxY: 1000
            ) == nil
        )

        // 5. Fallback placement places visible card centered horizontally at visibleFrame.minY + 72pt
        let visible = NSRect(x: 0, y: 48, width: 1728, height: 1032)
        let bleed = HUDAnchorPlacement.BleedInsets(horizontal: 24, top: 16, bottom: 30)
        let panelSize = CGSize(width: 536, height: 112)
        let frame = HUDAnchorPlacement.computePanelFrame(
            panelSize: panelSize,
            anchorRect: nil,
            visibleFrame: visible,
            bleed: bleed
        )
        let visibleCardBottom = frame.minY + bleed.bottom
        let visibleCardMidX = (frame.minX + bleed.horizontal) + (panelSize.width - bleed.horizontal * 2) / 2.0
        #expect(abs(visibleCardBottom - (visible.minY + 72)) < 0.5)
        #expect(abs(visibleCardMidX - visible.midX) < 0.5)
    }

    // MARK: - 5. Codex session_meta Enrichment & 8-Char Sidebar Prefix Matching

    @Test("AgentSessionDiscovery enriches Codex sessions with cwd & source from session_meta and matches 8-char sidebar prefixes")
    func codexSessionMetaEnrichmentAndEightCharSidebarMatch() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterCodexMeta-\(UUID().uuidString)", isDirectory: true)
        let sessionsSubDir = tempDir.appendingPathComponent("sessions/2026/12/17", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionsSubDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexURL = tempDir.appendingPathComponent("session_index.jsonl")
        let indexJSONL = """
        {"id":"codex-uuid-1","thread_name":"修复滚轮切换串台","updated_at":"2026-12-17T12:00:00Z"}
        """
        try indexJSONL.write(to: indexURL, atomically: true, encoding: .utf8)

        let rolloutURL = sessionsSubDir.appendingPathComponent("rollout-2026-12-17T12-00-00-codex-uuid-1.jsonl")
        let rolloutJSONL = """
        {"type":"session_meta","payload":{"id":"codex-uuid-1","cwd":"/Users/dev/Workspace/OpenScepter","source":"cli"}}
        {"type":"event_msg","payload":{"text":"hello"}}
        """
        try rolloutJSONL.write(to: rolloutURL, atomically: true, encoding: .utf8)

        let sessions = AgentSessionDiscovery.discoverCodexSessions(
            indexPath: indexURL.path,
            sessionsDir: tempDir.appendingPathComponent("sessions").path,
            limit: 16, globalStateDBPath: "", includeDesktopSidebar: false
        )
        #expect(sessions.count == 1)
        #expect(sessions[0].workspacePath == "/Users/dev/Workspace/OpenScepter")
        #expect(sessions[0].workspaceName == "OpenScepter")
        #expect(sessions[0].source == "cli")

        // 8-character truncated sidebar prefix match
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: "OpenScep…", target: "OpenScepter v0.8.0 升级") == true)
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: "OpenSce…", target: "OpenScepter v0.8.0 升级") == false)
    }

    // MARK: - 6. v0.8.1 Hotfix: Session State Protection & Streaming Homophone Rules

    @Test("v0.8.1 VocabularyCorrector corrects 实时跳资/实时条字/没有条字 and includes 实时跳字 in built-in vocabulary")
    func v081StreamingHomophoneFixes() {
        #expect(AppConfig.defaultBuiltInVocabulary.contains("实时跳字"))
        #expect(
            VocabularyCorrector.apply(to: "测试实时跳资和实时条字为什么没有条字")
                == "测试实时跳字和实时跳字为什么没有跳字"
        )
    }

    @Test("v0.8.1 SessionStateGuard protects active dictation/mouthpiece/processing state from 0.6s polling and validates streaming session UUID")
    func v081SessionStateProtectionAndUUIDCallbackGuard() {
        let activeSessionID = UUID()
        let staleSessionID = UUID()

        // Background 0.6s permission polling (forceExitActiveSession == false) must NEVER clobber active states
        for activeState in [MenuBarVisualState.dictation, .mouthpiece, .processing] {
            let preserved = SessionStateGuard.resolvedIdleMenuBarState(
                current: activeState,
                activeRecordingSessionID: activeSessionID,
                isAccessibilityAuthorized: true,
                isEnabled: true,
                forceExitActiveSession: false
            )
            #expect(preserved == activeState)

            // Even after activeRecordingSessionID becomes nil during `.processing`, 0.6s poll must still keep `.processing`
            let preservedNilID = SessionStateGuard.resolvedIdleMenuBarState(
                current: activeState,
                activeRecordingSessionID: nil,
                isAccessibilityAuthorized: true,
                isEnabled: true,
                forceExitActiveSession: false
            )
            #expect(preservedNilID == activeState)
        }

        // Only explicit forceExitActiveSession == true transitions back to idle / paused / needsPermission
        #expect(
            SessionStateGuard.resolvedIdleMenuBarState(
                current: .dictation,
                activeRecordingSessionID: nil,
                isAccessibilityAuthorized: true,
                isEnabled: true,
                forceExitActiveSession: true
            ) == .idle
        )
        #expect(
            SessionStateGuard.resolvedIdleMenuBarState(
                current: .processing,
                activeRecordingSessionID: nil,
                isAccessibilityAuthorized: true,
                isEnabled: false,
                forceExitActiveSession: true
            ) == .paused
        )
        #expect(
            SessionStateGuard.resolvedIdleMenuBarState(
                current: .mouthpiece,
                activeRecordingSessionID: nil,
                isAccessibilityAuthorized: false,
                isEnabled: true,
                forceExitActiveSession: true
            ) == .needsPermission
        )

        // Streaming partial/error callback gate checks exact session UUID (decoupled from menuBarState)
        #expect(
            SessionStateGuard.shouldAcceptStreamingCallback(
                callbackSessionID: activeSessionID,
                activeRecordingSessionID: activeSessionID
            ) == true
        )
        #expect(
            SessionStateGuard.shouldAcceptStreamingCallback(
                callbackSessionID: staleSessionID,
                activeRecordingSessionID: activeSessionID
            ) == false
        )
        #expect(
            SessionStateGuard.shouldAcceptStreamingCallback(
                callbackSessionID: activeSessionID,
                activeRecordingSessionID: nil
            ) == false
        )
    }
}
