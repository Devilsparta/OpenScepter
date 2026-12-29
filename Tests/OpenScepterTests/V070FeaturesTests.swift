import Cocoa
import Foundation
import SQLite3
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v0.7.0 Features")
struct V070FeaturesTests {
    // MARK: - 1. 3D Stage ABC Part Mapping & Zero-Crossing Leader Layout

    @Test("3D Stage PART_NAMES maps A=按键1, B=按键2, C=按键3 and left/right annotations match official layout")
    func stagePartMappingAndLeaderLayout() throws {
        // Shared layout spec assertions
        #expect(ScepterStageLayoutSpec.partNames["A"] == "按键1")
        #expect(ScepterStageLayoutSpec.partNames["B"] == "按键2")
        #expect(ScepterStageLayoutSpec.partNames["C"] == "按键3")

        #expect(ScepterStageLayoutSpec.leftSideStageKeys == ["B", "C"])
        #expect(ScepterStageLayoutSpec.rightSideStageKeys == ["A", "Wheel", "Touch"])

        #expect(ScepterStageLayoutSpec.isRightAnnotation(stageKey: "B") == false)
        #expect(ScepterStageLayoutSpec.isRightAnnotation(stageKey: "C") == false)
        #expect(ScepterStageLayoutSpec.isRightAnnotation(stageKey: "A") == true)
        #expect(ScepterStageLayoutSpec.isRightAnnotation(stageKey: "Wheel") == true)
        #expect(ScepterStageLayoutSpec.isRightAnnotation(stageKey: "Touch") == true)

        // Direct source verification against Scepter3DStageView.swift JS engine
        let testFileURL = URL(fileURLWithPath: #filePath)
        let repoRoot = testFileURL
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let stageSwiftURL = repoRoot.appendingPathComponent("Sources/OpenScepter/UI/Components/Scepter3DStageView.swift")
        let stageSource = try String(contentsOf: stageSwiftURL, encoding: .utf8)

        #expect(stageSource.contains("A: '按键1'"))
        #expect(stageSource.contains("B: '按键2'"))
        #expect(stageSource.contains("C: '按键3'"))
        #expect(stageSource.contains("A: [-1, 0, 0]"))
        #expect(stageSource.contains("B: [0, 1, 0]"))
        #expect(stageSource.contains("C: [1, 0, 0]"))
        #expect(stageSource.contains("name: PART_NAMES.A,        ...makeRoundedBox(2.3, 13.4, 89.2, 101.2, -2.7, 2.0"))
        #expect(stageSource.contains("name: PART_NAMES.C,        ...makeRoundedBox(57.3, 59.6, 69.4, 84.2, -2.75, 1.95"))
    }

    // MARK: - 2. Full Button x Gesture Remapping, Migration, Keycaps, & Router

    @Test("AppConfig default buttonBindings round-trip JSON and migrate legacy v0.6.0 configs losslessly")
    func buttonBindingsRoundTripAndLegacyMigration() throws {
        let defaultCfg = AppConfig()
        #expect(defaultCfg.bindings(for: .buttonA) == ButtonGestureBindings(
            single: .mouthpiece,
            double: .keyboardShortcut(.commandA),
            longPress: .voiceDictation
        ))
        #expect(defaultCfg.bindings(for: .buttonB) == ButtonGestureBindings(
            single: .keyboardShortcut(.returnKey),
            double: .keyboardShortcut(.optionReturn),
            longPress: .none
        ))
        #expect(defaultCfg.bindings(for: .buttonC) == ButtonGestureBindings(
            single: .keyboardShortcut(.deleteKey),
            double: .keyboardShortcut(.commandZ),
            longPress: .skillQuickPicker
        ))
        #expect(defaultCfg.bindings(for: .wheel) == ButtonGestureBindings(
            single: .windowSwitcher,
            double: .none,
            longPress: .aiSessionSwitcher
        ))

        // Customize & round-trip JSON
        var customCfg = defaultCfg
        let customShortcut = CustomKeyShortcut(keyCode: KeyCodeNames.keyK, command: true, shift: true)
        customCfg.setBindings(
            ButtonGestureBindings(single: .keyboardShortcut(customShortcut), double: .windowSwitcher, longPress: .mouthpiece),
            for: .buttonC
        )
        let encoded = try JSONEncoder().encode(customCfg)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
        #expect(decoded.bindings(for: .buttonC).single == .keyboardShortcut(customShortcut))
        #expect(decoded.bindings(for: .buttonC).double == .windowSwitcher)
        #expect(decoded.bindings(for: .buttonC).longPress == .mouthpiece)

        // Legacy v0.6.0 JSON without `buttonBindings` migrates swap/companion/doubleTap settings accurately
        let legacyV060JSON = """
        {
          "triggerKeyCode": 64,
          "swapHoldAndTapActions": true,
          "doubleTapAvoidanceEnabled": false,
          "enableCompanionButtons": false
        }
        """
        let migrated = try JSONDecoder().decode(AppConfig.self, from: Data(legacyV060JSON.utf8))
        #expect(migrated.bindings(for: .buttonA).longPress == .mouthpiece)
        #expect(migrated.bindings(for: .buttonA).single == .voiceDictation)
        #expect(migrated.bindings(for: .buttonA).double == .none)
        #expect(migrated.bindings(for: .buttonB) == ButtonGestureBindings())
        #expect(migrated.bindings(for: .buttonC) == ButtonGestureBindings())
        #expect(migrated.bindings(for: .wheel).single == .windowSwitcher)
        #expect(migrated.bindings(for: .wheel).double == .none)
        #expect(migrated.bindings(for: .wheel).longPress == .aiSessionSwitcher)
    }

    @Test("CustomKeyShortcut formats keycap badges and CGEventFlags accurately")
    func customKeyShortcutBadgesAndFlags() {
        let cmdShiftK = CustomKeyShortcut(
            keyCode: KeyCodeNames.keyK,
            command: true,
            option: false,
            control: true,
            shift: true
        )
        #expect(cmdShiftK.keycapBadges == ["⌃", "⇧", "⌘", "K"])
        #expect(cmdShiftK.displayString == "⌃⇧⌘K")
        #expect(cmdShiftK.cgEventFlags.contains(.maskCommand))
        #expect(cmdShiftK.cgEventFlags.contains(.maskControl))
        #expect(cmdShiftK.cgEventFlags.contains(.maskShift))
        #expect(!cmdShiftK.cgEventFlags.contains(.maskAlternate))

        #expect(CustomKeyShortcut.optionReturn.keycapBadges == ["⌥", "Enter"])
        #expect(CustomKeyShortcut.deleteKey.keycapBadges == ["delete"])
        #expect(KeyCodeNames.keycapLabel(for: KeyCodeNames.forwardDelete) == "⌦")
        #expect(KeyCodeNames.name(for: KeyCodeNames.home) == "Home")
        #expect(KeyCodeNames.name(for: KeyCodeNames.pageDown) == "PgDn")
    }

    @Test("ProtocolV2GestureRouter routes custom bindings per button/gesture and never arms pre-roll on pure shortcut keys")
    func customButtonBindingsRoutingAndNoFalsePreRoll() {
        let router = ProtocolV2GestureRouter()
        var bindings = AppConfig().resolvedHardwareBindings()
        // Remap Button B longPress to custom ⌘L, keep Button B pure shortcuts
        bindings[.buttonB] = ButtonGestureBindings(
            single: .keyboardShortcut(.returnKey),
            double: .keyboardShortcut(.optionReturn),
            longPress: .keyboardShortcut(.commandL)
        )
        // Put voice dictation toggle on Button C single tap
        bindings[.buttonC] = ButtonGestureBindings(
            single: .voiceDictation,
            double: .keyboardShortcut(.commandZ),
            longPress: .none
        )

        // 1. Pure shortcut button B `.trigger` must NOT arm microphone pre-roll!
        let bTrig = router.handle(event: ScepterKeyGestureEvent(button: .buttonB, gesture: .trigger, sequence: 1), bindings: bindings)
        #expect(bTrig.isEmpty)
        #expect(router.isPreRollArmed == false)

        let bLong = router.handle(event: ScepterKeyGestureEvent(button: .buttonB, gesture: .longStart, sequence: 2), bindings: bindings)
        #expect(bLong == [.postShortcut(.commandL)])

        // 2. Pure switcher wheel `.trigger` must NOT arm pre-roll; single opens Window switcher, longStart opens AI switcher
        let wTrig = router.handle(event: ScepterKeyGestureEvent(button: .wheel, gesture: .trigger, sequence: 3), bindings: bindings)
        #expect(wTrig.isEmpty)
        let wSingle = router.handle(event: ScepterKeyGestureEvent(button: .wheel, gesture: .single, sequence: 4), bindings: bindings)
        #expect(wSingle == [.openWindowSwitcher])
        let wLong = router.handle(event: ScepterKeyGestureEvent(button: .wheel, gesture: .longStart, sequence: 5), bindings: bindings)
        #expect(wLong == [.openAISessionSwitcher])

        // 3. Button C has voiceDictation on single tap -> `.trigger` DOES arm pre-roll, single toggles start & finish!
        let cTrig = router.handle(event: ScepterKeyGestureEvent(button: .buttonC, gesture: .trigger, sequence: 6), bindings: bindings)
        #expect(cTrig == [.armPreRoll(timeoutSeconds: 2.0)])
        #expect(router.isPreRollArmed == true)

        let cStart = router.handle(event: ScepterKeyGestureEvent(button: .buttonC, gesture: .single, sequence: 7), bindings: bindings)
        #expect(cStart == [.cancelPreRollTimeout, .startTapDictation(includePreRoll: true)])
        #expect(router.activeOrigin == .tapDictation)

        let cEndTrig = router.handle(event: ScepterKeyGestureEvent(button: .buttonC, gesture: .trigger, sequence: 8), bindings: bindings)
        #expect(cEndTrig.isEmpty)
        let cEnd = router.handle(event: ScepterKeyGestureEvent(button: .buttonC, gesture: .single, sequence: 9), bindings: bindings)
        #expect(cEnd == [.finishDictation])
        #expect(router.activeOrigin == .none)
    }

    // MARK: - 3. Streaming HUD Sliding Tail & AX-to-AppKit Coordinate Conversion

    @Test("HUDTextFormatter.slidingTail preserves short text and reveals trailing window for long streams")
    func hudSlidingTailFormatting() {
        let short = "你好 OpenScepter"
        #expect(HUDTextFormatter.slidingTail(short, maxChars: 46) == short)

        let exact = String(repeating: "测", count: 46)
        #expect(HUDTextFormatter.slidingTail(exact, maxChars: 46) == exact)

        let long = "前面是一大段很长的语音识别历史文本内容现在刚刚说出的最新关键词在这里"
        let formatted = HUDTextFormatter.slidingTail(long, maxChars: 13)
        #expect(formatted.hasPrefix("…"))
        #expect(formatted == "…刚刚说出的最新关键词在这里")
        #expect(formatted.count == 14)
    }

    @Test("FocusTextBridge converts AX top-left coordinates to AppKit bottom-left and filters anomalous frames")
    func axToAppKitCoordinateConversionAndHUDPlacement() throws {
        // Primary display 1728x1117; AX box at (300, 900) size 600x80 -> AppKit y = 1117 - 900 - 80 = 137
        let converted = try #require(
            FocusTextBridge.convertAXRectToAppKit(
                axOrigin: CGPoint(x: 300, y: 900),
                axSize: CGSize(width: 600, height: 80),
                primaryScreenMaxY: 1117
            )
        )
        #expect(converted == NSRect(x: 300, y: 137, width: 600, height: 80))

        // Reject anomalous boxes: width < 20, height < 10, height > 600
        #expect(FocusTextBridge.convertAXRectToAppKit(axOrigin: .zero, axSize: CGSize(width: 19, height: 40), primaryScreenMaxY: 1000) == nil)
        #expect(FocusTextBridge.convertAXRectToAppKit(axOrigin: .zero, axSize: CGSize(width: 200, height: 9), primaryScreenMaxY: 1000) == nil)
        #expect(FocusTextBridge.convertAXRectToAppKit(axOrigin: .zero, axSize: CGSize(width: 400, height: 601), primaryScreenMaxY: 1000) == nil)

        // Verify HUD placement 14pt above focused input, flipping below when near top, and Dock fallback when nil
        let visible = NSRect(x: 0, y: 60, width: 1728, height: 1020) // maxY = 1080
        let bleed = HUDAnchorPlacement.BleedInsets(horizontal: 24, top: 16, bottom: 30)
        let panelSize = CGSize(width: 520, height: 106) // cardHeight = 60

        let aboveFrame = HUDAnchorPlacement.computePanelFrame(
            panelSize: panelSize,
            anchorRect: converted, // maxY = 217
            visibleFrame: visible,
            bleed: bleed
        )
        let visibleCardBottom = aboveFrame.minY + bleed.bottom
        #expect(abs(visibleCardBottom - (converted.maxY + 14)) < 0.5)

        // Input near top of screen -> flips 14pt below anchor.minY
        let topInput = NSRect(x: 400, y: 1020, width: 500, height: 45)
        let belowFrame = HUDAnchorPlacement.computePanelFrame(
            panelSize: panelSize,
            anchorRect: topInput,
            visibleFrame: visible,
            bleed: bleed
        )
        let visibleCardTop = belowFrame.maxY - bleed.top
        #expect(abs(visibleCardTop - (topInput.minY - 14)) < 0.5)

        // Fallback when anchorRect is nil -> 72pt above visibleFrame.minY (golden sightline above bottom composer)
        let fallbackFrame = HUDAnchorPlacement.computePanelFrame(
            panelSize: panelSize,
            anchorRect: nil,
            visibleFrame: visible,
            bleed: bleed
        )
        #expect(abs((fallbackFrame.minY + bleed.bottom) - (visible.minY + 72)) < 0.5)
    }

    // MARK: - 4. AI Session Discovery (SQLite Antigravity, Codex JSONL, Claude Code JSONL) & Activator Title Matching

    @Test("AgentSessionDiscovery queries temporary Antigravity SQLite filtering child/killed rows and detecting Running")
    func antigravitySQLiteDiscovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterAGYSQLite-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let dbURL = tempDir.appendingPathComponent("conversation_summaries.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }

        let schemaSQL = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY,
            title TEXT NOT NULL DEFAULT '',
            preview TEXT NOT NULL DEFAULT '',
            last_modified_time TEXT NOT NULL,
            workspace_uris TEXT NOT NULL DEFAULT '',
            status TEXT NOT NULL DEFAULT '',
            parent_conversation_id TEXT NOT NULL DEFAULT '',
            nesting_depth INTEGER NOT NULL DEFAULT 0,
            not_fully_idle INTEGER NOT NULL DEFAULT 0,
            killed INTEGER NOT NULL DEFAULT 0
        );
        INSERT INTO conversation_summaries VALUES
            ('conv-running', 'OpenScepter v0.7.0 升级', '正在执行单测', '2026-12-17 08:00:00.123456+00:00', '["file:///Users/dev/Workspace/OpenScepter"]', 'CASCADE_RUN_STATUS_RUNNING', '', 0, 1, 0),
            ('conv-idle', '修复滚轮切换', '已完成', '2026-12-17 07:30:00+00:00', 'file:///Users/dev/Workspace/DemoApp', 'CASCADE_RUN_STATUS_IDLE', '', 0, 0, 0),
            ('conv-child', 'Subagent Child Task', 'hidden', '2026-12-17 08:05:00+00:00', '', 'CASCADE_RUN_STATUS_RUNNING', 'conv-running', 1, 1, 0),
            ('conv-killed', 'Killed Task', 'hidden', '2026-12-17 08:06:00+00:00', '', 'CASCADE_RUN_STATUS_IDLE', '', 0, 0, 1),
            ('conv-blank', '', '', '2026-12-17 08:08:00+00:00', '', 'CASCADE_RUN_STATUS_IDLE', '', 0, 0, 0),
            ('conv-empty-title', '', '  no   title  ', '2026-12-17 08:07:00+00:00', '', 'CASCADE_RUN_STATUS_IDLE', '', 0, 0, 0);
        """
        #expect(sqlite3_exec(db, schemaSQL, nil, nil, nil) == SQLITE_OK)

        let sessions = AgentSessionDiscovery.discoverAntigravitySessions(dbPath: dbURL.path, limit: 24, includeDesktopSidebar: false)
        try #require(sessions.count == 3)
        #expect(!sessions.contains { $0.sessionId == "conv-blank" })
        #expect(sessions[0].sessionId == "conv-empty-title")
        #expect(sessions[0].title == "no title")

        #expect(sessions[1].sessionId == "conv-running")
        #expect(sessions[1].title == "OpenScepter v0.7.0 升级")
        #expect(sessions[1].isRunning == true)
        #expect(sessions[1].workspaceName == "OpenScepter")

        #expect(sessions[2].sessionId == "conv-idle")
        #expect(sessions[2].isRunning == false)
        #expect(sessions[2].workspaceName == "DemoApp")
    }

    @Test("AgentSessionDiscovery deduplicates Codex session_index.jsonl keeping latest updated_at in descending order")
    func codexSessionIndexDiscovery() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterCodex-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let indexURL = tempDir.appendingPathComponent("session_index.jsonl")
        let jsonl = """
        {"id":"t-1","thread_name":"旧标题","updated_at":"2026-12-16T09:00:00Z"}
        {"id":"t-2","thread_name":"实现滚动切换器","updated_at":"2026-12-17T10:00:00Z"}
        {"id":"t-1","thread_name":"更新后的标题","updated_at":"2026-12-17T11:30:00.500Z"}
        """
        try jsonl.write(to: indexURL, atomically: true, encoding: .utf8)

        let sessions = AgentSessionDiscovery.discoverCodexSessions(indexPath: indexURL.path, limit: 16, globalStateDBPath: "", includeDesktopSidebar: false)
        #expect(sessions.count == 2)
        #expect(sessions[0].sessionId == "t-1")
        #expect(sessions[0].title == "更新后的标题")
        #expect(sessions[1].sessionId == "t-2")
        #expect(sessions[1].title == "实现滚动切换器")
    }

    @Test("AgentSessionDiscovery parses Claude Code jsonl projects and strictly excludes -antigravity-bridge")
    func claudeCodeSessionDiscoveryExcludesAntigravityBridge() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterClaude-\(UUID().uuidString)", isDirectory: true)
        let normalProject = tempDir.appendingPathComponent("-Users-dev-Workspace-MyApp", isDirectory: true)
        let bridgeProject = tempDir.appendingPathComponent("-Users-dev-antigravity-bridge-session", isDirectory: true)
        try FileManager.default.createDirectory(at: normalProject, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: bridgeProject, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let normalFile = normalProject.appendingPathComponent("claude-sess-1.jsonl")
        let normalJSONL = """
        {"type":"user","sessionId":"claude-sess-1","cwd":"/Users/dev/Workspace/MyApp","message":{"role":"user","content":"帮我重构音频采集管线"}}
        {"type":"summary","summary":"重构 16kHz 音频采集管线"}
        """
        try normalJSONL.write(to: normalFile, atomically: true, encoding: .utf8)

        let bridgeFile = bridgeProject.appendingPathComponent("bridge-sess.jsonl")
        let bridgeJSONL = """
        {"type":"user","sessionId":"bridge-1","cwd":"/Users/dev/antigravity-bridge","message":{"role":"user","content":"Should be excluded"}}
        """
        try bridgeJSONL.write(to: bridgeFile, atomically: true, encoding: .utf8)

        let sessions = AgentSessionDiscovery.discoverClaudeCodeSessions(projectsDir: tempDir.path, limit: 12)
        #expect(sessions.count == 1)
        #expect(sessions[0].sessionId == "claude-sess-1")
        #expect(sessions[0].title == "重构 16kHz 音频采集管线")
        #expect(sessions[0].workspaceName == "MyApp")
    }

    @Test("AgentSessionActivator matches exact and ellipsis-truncated sidebar titles")
    func activatorSidebarTitleMatching() {
        let fullTitle = "OpenScepter v0.7.0 滚轮会话切换与改键升级"
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: fullTitle, target: fullTitle) == true)
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: "OpenScepter v0.7.0 滚轮…", target: fullTitle) == true)
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: "OpenScepter v0.7.0...", target: fullTitle) == true)
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: "短标题…", target: fullTitle) == false)
        #expect(AgentSessionActivator.matchesSidebarTitle(candidate: "完全不相关的会话标题", target: fullTitle) == false)
    }
}
