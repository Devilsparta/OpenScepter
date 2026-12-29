import AppKit
import SwiftUI
import Testing
@testable import OpenScepter
@testable import OpenScepterCore

@Suite("v1.6.2 completion reminders")
struct V164CompletionPopupTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private func session(_ status: AgentSessionStatus, _ seconds: Double = 0,
                         id: String = "s", platform: AgentPlatform = .codex) -> AgentSessionItem {
        AgentSessionItem(sessionId: id, platform: platform, title: "Session",
                         lastModified: start + seconds, status: status, windowPID: 42)
    }

    private func poll(_ tracker: inout AgentSessionCompletionTracker, _ items: [AgentSessionItem],
                      waiting: Bool = true) -> [AgentCompletionNotice] {
        tracker.ingest(sessions: items, includeWaitingForInput: waiting, now: start) { _, _ in "ok" }
    }

    @Test func baselineAndTransitions() {
        var tracker = AgentSessionCompletionTracker()
        let initial = tracker.ingest(sessions: [session(.completed, -5), session(.waitingForInput, id: "b"),
                                                session(.running, id: "c")],
                                     includeWaitingForInput: true, now: start) { _, _ in
            Issue.record("Historical previews must not be read")
            return ""
        }
        #expect(initial.isEmpty)
        #expect(tracker.hasBaseline && tracker.baselineDate == start)
        #expect(poll(&tracker, []).isEmpty)
        let next = poll(&tracker, [session(.completed, -5), session(.completed, 2, id: "b"),
                                   session(.completed, id: "c")])
        #expect(next.map(\.id) == ["codex:b:completed:1800000002", "codex:c:completed:1800000000"])
        #expect(next.allSatisfy { $0.kind == .completed && $0.detectedAt == start && !$0.isTestNotice })
    }

    @Test func waitingTransitionsAndPreference() {
        var tracker = AgentSessionCompletionTracker()
        _ = poll(&tracker, [session(.running), session(.running, id: "b")])
        #expect(poll(&tracker, [session(.waitingForInput)]).first?.kind == .waitingForInput)
        #expect(poll(&tracker, [session(.waitingForInput, id: "b")], waiting: false).isEmpty)
        #expect(poll(&tracker, [session(.waitingForInput, id: "b")]).isEmpty)
        #expect(poll(&tracker, [session(.waitingForInput, 1.4)]).isEmpty)
        #expect(poll(&tracker, [session(.waitingForInput, 3)]).count == 1)
        #expect(poll(&tracker, [session(.completed, 3)]).isEmpty)
        _ = poll(&tracker, [session(.waitingForInput, 4)])
        #expect(poll(&tracker, [session(.completed, 6)]).count == 1)
    }

    @Test func fastTurnsAndStrictDeduplication() {
        var tracker = AgentSessionCompletionTracker()
        _ = poll(&tracker, [session(.completed)])
        #expect(poll(&tracker, [session(.completed, 1.5)]).isEmpty)
        _ = poll(&tracker, [session(.running, 1.5)])
        #expect(poll(&tracker, [session(.completed, 1.5)]).count == 1)
        #expect(poll(&tracker, [session(.completed, 1.5)]).isEmpty)
        _ = poll(&tracker, [session(.running, 1.6)])
        let duplicates = tracker.ingest(sessions: [session(.completed, 1.9)], includeWaitingForInput: true) { _, _ in
            Issue.record("Duplicate must not resolve a preview")
            return ""
        }
        #expect(duplicates.isEmpty)
        #expect(poll(&tracker, [session(.completed, 3)]).isEmpty)
        #expect(poll(&tracker, [session(.completed, 5)]).isEmpty)
    }

    @Test func newSessionWindowsAndPlatformIdentity() {
        var tracker = AgentSessionCompletionTracker()
        _ = poll(&tracker, [session(.idle, -50), session(.interrupted, -50, id: "b")])
        let found = poll(&tracker, [session(.completed, -2), session(.completed, -1, id: "b"),
                                    session(.completed, -1, platform: .antigravity),
                                    session(.completed, -1.1, id: "old"),
                                    session(.waitingForInput, -5.1, id: "older"),
                                    session(.waitingForInput, -5, id: "fresh")])
        #expect(found.map(\.session.id) == ["codex:fresh"])
    }

    @Test func boundedHistory() {
        var tracker = AgentSessionCompletionTracker()
        _ = poll(&tracker, (0...500).map { session(.running, id: String($0)) })
        let notices = poll(&tracker, (0...500).map { session(.completed, id: String($0)) })
        #expect(tracker.emittedNoticeIDs.count == 500)
        #expect(!tracker.emittedNoticeIDs.contains(notices[0].id))
        #expect(tracker.emittedNoticeIDs.contains(notices[500].id))
    }

    private func gate(_ platform: AgentPlatform = .codex, enabled: Bool = true, suppress: Bool = true,
                      switcher: Bool = false, hud: Bool = false, test: Bool = false,
                      bundle: String? = nil, name: String? = nil, pid: pid_t? = nil) -> CompletionPopupGate.Decision {
        CompletionPopupGate.decision(
            notice: AgentCompletionNotice(session: session(.completed, platform: platform), kind: .completed,
                                          preview: "ok", isTestNotice: test),
            enabled: enabled, suppressWhenHostFrontmost: suppress, isSwitcherVisible: switcher,
            isVoiceHUDActive: hud, frontmostBundleID: bundle, frontmostAppName: name, frontmostPID: pid
        )
    }

    @Test func gatePrecedenceAndDeferral() {
        #expect(gate() == .showNow)
        #expect(gate(enabled: false, switcher: true) == .suppress)
        #expect(gate(switcher: true, pid: 42) == .deferUntilClear)
        #expect(gate(hud: true) == .deferUntilClear)
        #expect(gate(enabled: false, switcher: true, hud: true, test: true, pid: 42) == .showNow)
        #expect(gate(pid: 42) == .suppress)
        #expect(gate(suppress: false, name: "Codex", pid: 42) == .showNow)
        #expect(gate(.claudeCode, name: "Claude Helper") == .showNow)
    }

    @Test func hostNamesAndBundles() {
        for (platform, name, bundle) in [
            (AgentPlatform.antigravity, "Antigravity IDE", "com.google.antigravity"),
            (.codex, "Codex Beta", "com.openai.codex"),
            (.claudeCode, "CLAUDE", "com.anthropic.claudefordesktop"),
            (.cursor, "Cursor Nightly", "com.todesktop.230313mzl4w4u92")
        ] {
            #expect(gate(platform, name: name, pid: 99) == .suppress)
            #expect(gate(platform, bundle: bundle.uppercased()) == .suppress)
            #expect(gate(platform, suppress: false, bundle: bundle) == .showNow)
        }
    }

    // Only synthetic fixtures in a disposable project. Exercise discovery's actual URL mapping.
    private func excerpt(_ lines: [String], _ kind: AgentCompletionNotice.Kind, claude: Bool = false) throws -> String {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("project")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let transcript = dir.appendingPathComponent(claude ? "s.jsonl" : "rollout-date-s.jsonl")
        let header = claude ? #"{"type":"user","message":{"content":"Title"}}"#
                            : #"{"type":"session_meta","payload":{"id":"s"}}"#
        let data = Data(([header] + lines).joined(separator: "\n").utf8)
        try data.write(to: transcript)
        let items: [AgentSessionItem]
        if claude {
            items = AgentSessionDiscovery.discoverClaudeCodeSessions(projectsDir: root.path, sessionsDir: root.path)
        } else {
            let index = root.appendingPathComponent("index.jsonl")
            try Data(#"{"id":"s","thread_name":"Title","updated_at":"2001-01-01T00:00:00Z"}"#.utf8).write(to: index)
            items = AgentSessionDiscovery.discoverCodexSessions(indexPath: index.path, sessionsDir: dir.path, globalStateDBPath: "", includeDesktopSidebar: false)
        }
        let item = try #require(items.first)
        let result = AgentResponsePreview.resolve(item, kind)
        let original = try Data(contentsOf: transcript)
        #expect(original == data)
        #expect(item.lastModified > Date(timeIntervalSince1970: 1_000_000_000))
        return result
    }

    @Test func codexVisibleAssistantMessages() throws {
        let event = #"{"type":"event_msg","payload":{"type":"agent_message","message":"  Task\n done  "}}"#
        let message = #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Latest"},{"type":"reasoning","text":"hidden"},{"type":"text","text":" answer "}]}}"#
        let user = #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"text","text":"ignore"}]}}"#
        #expect(try excerpt([event, message, user, "{broken"], .completed) == "Latest answer")
        #expect(try excerpt([message, event], .completed) == "Task done")
        #expect(try excerpt([event, String(repeating: "x", count: 262_145)], .completed)
                == "本轮执行已完成，点击卡片即可回到该会话。")
        #expect(try excerpt([String(repeating: "x", count: 262_145), event], .completed) == "Task done")
    }

    @Test func codexPendingQuestionsOnly() throws {
        let first = #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"a","arguments":"{\"questions\":[{\"header\":\"Title\",\"question\":\"Continue?\"}]}"}}"#
        let next = #"{"type":"response_item","payload":{"type":"custom_tool_call","name":"request_user_input_async","call_id":"b","input":{"questions":[{"title":"Which file?"}]}}}"#
        let reply = #"{"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"b","output":"hidden"}}"#
        let end = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
        #expect(try excerpt([first, next], .waitingForInput) == "Which file?")
        #expect(try excerpt([first, next, reply], .waitingForInput) == "Continue?")
        #expect(try excerpt([first, end], .waitingForInput) == "当前需要你的输入或确认，点击卡片即可回到该会话。")
    }

    @Test func claudeMainChainTextAndTools() throws {
        let assistant = #"{"type":"assistant","message":{"content":[{"type":"text","text":"Earlier"},{"type":"text","text":"Done\u0000\t now"},{"type":"thinking","text":"hidden"},{"type":"text","text":" "}]}}"#
        let side = #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"text","text":"side"}]}}"#
        let tool = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t","name":"AskUserQuestion","input":{"questions":[{"question":"Publish?"}]}}]}}"#
        let bash = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"x","name":"Bash","input":{"command":"private"}}]}}"#
        let reply = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"x","content":"hidden"}]}}"#
        #expect(try excerpt([assistant, side], .completed, claude: true) == "Done now")
        #expect(try excerpt([tool, bash], .waitingForInput, claude: true) == "Bash")
        #expect(try excerpt([tool, bash, reply], .waitingForInput, claude: true) == "Publish?")
    }

    @Test func graphemesAndFallback() {
        let family = "👨‍👩‍👧‍👧"
        let session = AgentSessionItem(sessionId: "x", platform: .antigravity, title: "",
                                       preview: "\n" + String(repeating: family, count: 165))
        let result = AgentResponsePreview.resolve(session, .completed)
        #expect(result == String(repeating: family, count: 159) + "…")
        #expect(AgentResponsePreview.resolve(self.session(.completed), .completed) == "本轮执行已完成，点击卡片即可回到该会话。")
    }

    @Test func legacyConfigAndRoundTrip() throws {
        let old = Data(#"{"isEnabled":false,"holdThresholdMs":362,"reverseNormalWheelDirection":false}"#.utf8)
        var cfg = try JSONDecoder().decode(AppConfig.self, from: old)
        #expect(!cfg.isEnabled && !cfg.reverseNormalWheelDirection && cfg.holdThresholdMs == 362)
        #expect(cfg.completionPopupEnabled && cfg.completionPopupIncludeWaitingForInput)
        #expect(cfg.completionPopupSuppressWhenHostFrontmost && cfg.completionPopupSoundEnabled)
        #expect(cfg.completionPopupDurationSeconds == 8)
        cfg.completionPopupEnabled = false
        cfg.completionPopupIncludeWaitingForInput = false
        cfg.completionPopupSuppressWhenHostFrontmost = false
        cfg.completionPopupSoundEnabled = false
        for seconds in [5, 8, 12, 0, -1, 200] {
            cfg.completionPopupDurationSeconds = seconds
            let reloaded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(cfg))
            #expect(reloaded.completionPopupDurationSeconds == (AppConfig.completionPopupDurations.contains(seconds) ? seconds : 8))
            #expect(!reloaded.completionPopupEnabled && !reloaded.completionPopupIncludeWaitingForInput)
            #expect(!reloaded.completionPopupSuppressWhenHostFrontmost && !reloaded.completionPopupSoundEnabled)
        }
    }

    @Test func dynamicBadge() {
        #expect(AppVersionInfo.badge(from: nil) == "v1.6.3")
        #expect(AppVersionInfo.badge(from: ["CFBundleShortVersionString": "2.7", "CFBundleVersion": "89"]) == "v2.7")
    }
}

extension AppKitIntegrationTests {
    @Suite("Completion toast presentation")
    @MainActor
    struct CompletionToastTests {
        private func notice(_ id: Int, test: Bool = false, preview: String = "任务已完成。") -> AgentCompletionNotice {
            let item = AgentSessionItem(sessionId: "\(id)", platform: .codex, title: "优化会话切换体验与滚轮定位")
            return AgentCompletionNotice(session: item, kind: .completed, preview: preview, isTestNotice: test)
        }

        @Test func queueNavigationAndActivation() {
            let model = CompletionToastViewModel()
            model.configure(duration: 0)
            var activated: [String] = []
            var firstPresentations = 0
            model.onActivate = { activated.append($0.session.sessionId) }
            model.onChange = { _, first in if first { firstPresentations += 1 } }
            for id in 1...12 { model.enqueue(notice(id)) }
            #expect(model.queue.count == 10)
            #expect(model.current?.session.sessionId == "1")
            model.move(by: -1)
            #expect(model.current?.session.sessionId == "12")
            model.move(by: 1)
            #expect(firstPresentations == 2)
            model.activate()
            #expect(activated == ["1"])
            model.enqueue(notice(13, test: true))
            #expect(model.current?.isTestNotice == true)
            model.activate()
            model.dismiss()
            #expect(activated == ["1"])
            model.clear()
            #expect(model.current == nil && model.queue.isEmpty)
        }

        @Test func hoverPreservesRemainingTime() {
            var now = 1.0
            let model = CompletionToastViewModel(uptime: { now })
            model.enqueue(notice(1))
            now += 2
            model.setHovered(true)
            now += 100
            #expect(model.progress == 0.75)
            model.setHovered(false)
            now += 4
            #expect(model.progress == 0.25)
            model.configure(duration: 0)
            now += 200
            #expect(model.current != nil && model.progress == 0)
            model.dismiss()
        }

        @Test func panelAndCardGeometry() throws {
            _ = NSApplication.shared
            let panel = CompletionToastPanel()
            defer { panel.shutdown() }
            #expect(!panel.canBecomeKey && !panel.canBecomeMain)
            #expect(panel.level == .floating && panel.isFloatingPanel && !panel.hidesOnDeactivate)
            #expect(panel.styleMask.contains(.nonactivatingPanel))
            let model = CompletionToastViewModel()
            model.presented = true
            model.enqueue(notice(1))
            model.enqueue(notice(2))
            let screen = CGRect(x: -1512, y: 72, width: 1512, height: 900)
            for text in ["任务已完成。", String(repeating: "已优化会话列表的加载速度，并补充了滚轮切换的回归测试。", count: 5)] {
                let root = CompletionToastView(model: model, notice: notice(1, preview: text))
                let host = NSHostingView(rootView: root)
                host.sizingOptions = [.intrinsicContentSize]
                let frame = CompletionToastPanel.placement(size: host.fittingSize, visibleFrame: screen)
                let card = frame.insetBy(dx: 22, dy: 22)
                #expect(card.width == 356 && (146...176).contains(card.height))
                #expect(card.maxX == screen.maxX - 20 && card.minY == screen.minY + 16)
                host.frame = CGRect(origin: .zero, size: frame.size)
                host.layoutSubtreeIfNeeded()
                let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                #expect(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.alphaComponent == 1)
            }
        }
    }
}
