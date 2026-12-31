import Foundation
import SQLite3
import Testing
@testable import OpenScepterCore

@Suite("Remote desktop sessions and completion stability")
struct RemoteAndStabilityTests {
    typealias Discovery = AgentSessionDiscovery

    private func withDatabase(_ sql: String, test: (String, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("source.db").path
        var db: OpaquePointer?
        try #require(sqlite3_open(path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, "PRAGMA journal_mode=WAL; " + sql, nil, nil, nil) == SQLITE_OK)
        let wal = URL(fileURLWithPath: path + "-wal")
        let original = try Data(contentsOf: wal)
        try test(path, root)
        #expect(try Data(contentsOf: wal) == original)
    }

    private let antigravity = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY, title TEXT DEFAULT 'Local', preview TEXT DEFAULT '',
            last_modified_time INTEGER DEFAULT 1, workspace_uris TEXT DEFAULT '', status TEXT DEFAULT '',
            parent_conversation_id TEXT DEFAULT '', nesting_depth INTEGER DEFAULT 0,
            not_fully_idle INTEGER DEFAULT 0, killed INTEGER DEFAULT 0, app_data_dir TEXT DEFAULT ''
        );
        INSERT INTO conversation_summaries (conversation_id, parent_conversation_id, nesting_depth, status, not_fully_idle)
        VALUES ('parent', '', 0, 'CASCADE_RUN_STATUS_IDLE', 0),
               ('nested', '', 1, '', 0), ('child', 'parent', 0, '', 0),
               ('busy', '', 0, '', 1), ('running', '', 0, 'CASCADE_RUN_STATUS_RUNNING', 0),
               ('question', '', 0, 'CASCADE_RUN_STATUS_IDLE', 0);
        """

    @Test func stopGateReadsSubagentsAndPendingQuestion() throws {
        try withDatabase(antigravity) { path, root in
            let logs = root.appendingPathComponent("brain/question/.system_generated/logs")
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let file = logs.appendingPathComponent("transcript.jsonl")
            let question = #"{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"ask_question"}]}"#
            try Data(question.utf8).write(to: file)
            for id in ["nested", "child", "busy", "running", "question", "parent"] {
                let state = try #require(Discovery.antigravityConversationState(id: id, dbPath: path))
                #expect(state.isSubagent == (id == "nested" || id == "child"))
                #expect(state.hasPendingAskQuestion == (id == "question"))
                #expect(state.shouldSuppressCompletion == (id != "parent"))
            }
            try Data((question + "\n{\"type\":\"GENERIC\"}").utf8).write(to: file)
            #expect(Discovery.antigravityConversationState(id: "question", dbPath: path)?.shouldSuppressCompletion == false)
            #expect(Discovery.antigravityConversationState(id: "' OR 1=1", dbPath: path) == nil)
        }
    }

    @Test func sidebarLocalRowsStayAuthoritative() throws {
        try withDatabase(antigravity) { path, _ in
            let local = Discovery.discoverAntigravitySessions(dbPath: path, includeDesktopSidebar: false) {
                Issue.record("Unexpected AX request")
                return []
            }
            let merged = Discovery.discoverAntigravitySessions(dbPath: path) {
                [.init(urlString: "https://hub.test/c/parent", label: "Changed", statusHint: "Running"),
                 .init(urlString: "/c/nested", label: "Hidden"),
                 .init(urlString: "/c/remote?view=1", label: "  New \n thread ", statusHint: "运行中"),
                 .init(urlString: "/c/remote", label: "Duplicate"),
                 .init(urlString: "/c/idle", label: "running a test"),
                 .init(urlString: "/wrong/invalid", label: "Invalid")]
            }
            #expect(Array(merged.prefix(local.count)) == local)
            #expect(merged.suffix(2).map(\.sessionId) == ["remote", "idle"])
            #expect(merged.count == local.count + 2)
            #expect(merged.suffix(2).allSatisfy { $0.isRemote && $0.remoteHostLabel == "远端" && $0.source == "remote-sidebar" })
            #expect(merged[local.count].title == "New thread")
            #expect(merged.suffix(2).map(\.status) == [.running, .idle])
        }
    }

    @Test func sidebarRelativeDatesMatchWholeTokens() {
        let minute = Date(timeIntervalSince1970: 1_800_000_000)
        let now = minute.addingTimeInterval(37.5)
        for token in ["now", " Just NOW\n", "刚刚"] {
            #expect(Discovery.parseSidebarRelativeDate(token, now: now) == now)
        }
        for token in ["7s", "7SEC", "7secs", "7秒", "7秒前"] {
            #expect(Discovery.parseSidebarRelativeDate(token, now: now) == now.addingTimeInterval(-7))
        }
        let cases: [(TimeInterval, [String])] = [
            (0, ["0m"]), (57 * 60, ["57m"]), (600, ["10min", "10mins", "10分钟", "10分钟前"]),
            (7_200, ["2h", "2hr", "2hrs", "2小时", "2小时前"]), (18_000, [" 5H "]), (64_800, ["18h"]),
            (86_400, ["yesterday", "昨天", "1d", "1day"]), (259_200, ["3days", "3天", "3天前"]),
            (432_000, ["5d"]), (14 * 86_400, ["2w", "2wk", "2wks", "2周", "2周前"]),
            (30 * 86_400, ["1mo", "1mon", "1month", "1months", "1个月", "1个月前"]),
            (365 * 86_400, ["1y", "1yr", "1yrs", "1年", "1年前"]), (600_000, ["10000m"])
        ]
        for (age, tokens) in cases {
            for token in tokens {
                #expect(Discovery.parseSidebarRelativeDate(token, now: now) == minute.addingTimeInterval(-age))
            }
        }
        for token in ["AgentCurtain", "v1.6.4", "5h meeting notes", "fix now", "10001m", "-1d", "1.5h", "m", ""] {
            #expect(Discovery.parseSidebarRelativeDate(token, now: now) == nil)
        }
    }

    @Test func sidebarCollectsLinkAndChildLabels() {
        let title = "AgentCurtain & OpenScepter ..."
        let host = "whitefish-zhanghao-macbook-pro..."
        let tokens = [title, "5h", host]
        let expected = Discovery.SidebarRow(urlString: "/c/demo", label: title, timeText: "5h", hostHint: host)
        for labels in [tokens, [tokens.joined(separator: "\r\n")]] {
            var row = Discovery.SidebarRow(urlString: "/c/demo")
            DesktopSidebar.collectRowContent(role: "AXLink", labels: labels, into: &row)
            #expect(row == expected)
        }
        var children = Discovery.SidebarRow(urlString: "/c/demo")
        DesktopSidebar.collectRowContent(role: "AXLink", labels: ["/c/demo", "5h"], into: &children)
        for token in tokens {
            DesktopSidebar.collectRowContent(role: "AXStaticText", labels: [token], into: &children)
        }
        #expect(children == expected)

        var row = Discovery.SidebarRow(urlString: "/c/demo")
        DesktopSidebar.collectRowContent(role: "AXLink", labels: ["https://hub.test/c/demo", "now\nRunning"], into: &row)
        DesktopSidebar.collectRowContent(role: "AXStaticText", labels: ["5h meeting notes"], into: &row)
        #expect(row == .init(urlString: "/c/demo", label: "5h meeting notes", statusHint: "running", timeText: "now"))
    }

    private let sidebarNow = Date(timeIntervalSince1970: 1_800_000_000)
    private var datedConversations: String {
        antigravity + """
            DELETE FROM conversation_summaries;
            INSERT INTO conversation_summaries (conversation_id, last_modified_time) VALUES
                ('local-now', 1800000000), ('local-57m', 1800000000 - 57 * 60),
                ('local-2h', 1800000000 - 2 * 3600), ('local-5d', 1800000000 - 5 * 86400);
            """
    }

    @Test func antigravityMergesLocalAndRemoteByTime() throws {
        let order = ["local-now", "local-57m", "local-2h", "remote-5h", "remote-18h",
                     "remote-1d", "remote-2d", "local-5d", "remote-5d"]
        try withDatabase(datedConversations) { path, _ in
            let sessions = Discovery.discoverAntigravitySessions(dbPath: path, now: sidebarNow) {
                let times = ["now", "57m", "2h", "5h", "18h", "1d", "2d", "5d", "5d"]
                return zip(order, times).map { id, time in
                    .init(urlString: "/c/" + id, label: id, timeText: time)
                }
            }
            #expect(sessions.allSatisfy { $0.hasKnownTimestamp })
            #expect(SwitcherViewModel.sortSessions(sessions.reversed()).map(\.sessionId) == order)
        }
    }

    @Test func missingTimeInterpolatesBetweenLocalDatabaseRows() throws {
        try withDatabase(datedConversations) { path, _ in
            let sessions = Discovery.discoverAntigravitySessions(dbPath: path, now: sidebarNow) {
                [.init(urlString: "/c/local-2h", label: "Above"),
                 .init(urlString: "/c/remote", label: "Between"),
                 .init(urlString: "/c/local-5d", label: "Below")]
            }
            let remote = try #require(sessions.first { $0.sessionId == "remote" })
            #expect(remote.lastModified == sidebarNow.addingTimeInterval(-(7_200 + 432_000) / 2))
            #expect(SwitcherViewModel.sortSessions(sessions).map(\.sessionId) ==
                    ["local-now", "local-57m", "local-2h", "remote", "local-5d"])
        }
    }

    @Test func sidebarGapsAndEqualBucketsKeepVisualOrderAcrossPolls() {
        let rows: [Discovery.SidebarRow] = [
            .init(urlString: "/c/top", label: "Top"),
            .init(urlString: "/c/start", label: "Start", timeText: "5h"),
            .init(urlString: "/c/a", label: "A"),
            .init(urlString: "/c/b", label: "B", timeText: "unknown"),
            .init(urlString: "/c/z", label: "Z", timeText: "5d"),
            .init(urlString: "/c/y", label: "Y", timeText: "5d"),
            .init(urlString: "/c/x", label: "X", timeText: "5d"),
            .init(urlString: "/c/end", label: "End")
        ]
        let first = Discovery.sidebarSessions(rows, platform: .antigravity, now: sidebarNow)
        let next = Discovery.sidebarSessions(rows, platform: .antigravity, now: sidebarNow.addingTimeInterval(2.5))
        #expect(first == next)
        #expect(first.allSatisfy { $0.hasKnownTimestamp })
        #expect(SwitcherViewModel.sortSessions(first.reversed()).map(\.sessionId) ==
                ["top", "start", "a", "b", "z", "y", "x", "end"])
    }

    @Test func sidebarStatusRequiresAnIndicatorOrSeparateRunningLabel() {
        var idle = Discovery.SidebarRow(urlString: "/c/idle")
        DesktopSidebar.collectRowContent(role: "AXLink", labels: ["Running\n5h"], into: &idle)
        DesktopSidebar.collectRowContent(role: "AXStaticText", labels: ["Running"], into: &idle)
        let host = "whitefish-zhanghao-macbook-pro..."
        DesktopSidebar.collectRowContent(role: "AXStaticText", labels: [host], into: &idle)
        #expect(idle == .init(urlString: "/c/idle", label: "Running", timeText: "5h", hostHint: host))
        var busy = Discovery.SidebarRow(urlString: "/c/busy", label: "Busy")
        DesktopSidebar.collectRowContent(role: "AXProgressIndicator", labels: [], into: &busy)
        var working = Discovery.SidebarRow(urlString: "/c/working", label: "Other")
        DesktopSidebar.collectRowContent(role: "AXStaticText", labels: ["运行中"], into: &working)
        let rows = Discovery.sidebarSessions([idle, busy, working], platform: .antigravity)
        #expect(rows.map(\.status) == [.idle, .running, .running])
    }

    @Test(arguments: [AgentPlatform.antigravity, .codex])
    func sidebarOnlySessionsFollowDatedSessionsInVisualOrder(_ platform: AgentPlatform) {
        let route = platform == .antigravity ? "/c/" : "/threads/"
        let sidebar = Discovery.sidebarSessions([
            .init(urlString: route + "z", label: "Running a test"),
            .init(urlString: route + "a", label: "Second", statusHint: "Idle"),
            .init(urlString: route + "m", label: "Third")
        ], platform: platform)
        #expect(sidebar.allSatisfy { $0.isRemote && !$0.hasKnownTimestamp && $0.status == .idle })
        let local = AgentSessionItem(sessionId: "local", platform: platform, title: "Last week",
            lastModified: Date().addingTimeInterval(-7 * 86_400))
        let sorted = SwitcherViewModel.sortSessions(Array(sidebar.reversed()) + [local])
        #expect(sorted.map(\.sessionId) == ["local", "z", "a", "m"])
    }

    @Test func idleSessionsPreferLocalOnTimestampTies() {
        let date = Date(timeIntervalSince1970: 946_684_800)
        let local = AgentSessionItem(sessionId: "local", platform: .codex, title: "Local", lastModified: date)
        let remote = AgentSessionItem(sessionId: "remote", platform: .codex, title: "Remote", lastModified: date, isRemote: true)
        let unknown = AgentSessionItem(sessionId: "unknown", platform: .codex, title: "Unknown",
            lastModified: Date(timeIntervalSince1970: 0))
        #expect(local.hasKnownTimestamp)
        #expect(!unknown.hasKnownTimestamp)
        #expect(SwitcherViewModel.sortSessions([unknown, remote, local]) == [local, remote, unknown])
    }

    @Test func activeSessionsPreferLocalWithinEachStatusTier() {
        func item(_ id: String, _ status: AgentSessionStatus, remote: Bool) -> AgentSessionItem {
            AgentSessionItem(sessionId: id, platform: .codex, title: id,
                lastModified: Date(timeIntervalSince1970: remote ? 1_800_000_000 : 1_700_000_000),
                status: status, isRemote: remote)
        }
        let rows = [
            item("remote-wait", .waitingForInput, remote: true), item("local-wait", .waitingForInput, remote: false),
            item("remote-run", .running, remote: true), item("local-run", .running, remote: false)
        ]
        let sorted = SwitcherViewModel.sortSessions(rows)
        #expect(sorted.map(\.sessionId) == ["local-run", "remote-run", "local-wait", "remote-wait"])
    }

    private let settings = #"""
        CREATE TABLE settings(scope TEXT, key TEXT, value TEXT);
        INSERT INTO settings (key, value) VALUES
          ('remote-thread-summaries-v3:remote-control:env', '[
              {"conversationId":"one","hostId":"remote-control:env","title":"First","updatedAt":1794231172947,"cwd":"/project/demo"},
              {"conversationId":"two","hostId":"host2","title":"Second","updatedAt":1794231171},
              {"conversationId":"local","hostId":"host2","title":"Duplicate","createdAt":1794231172947},
              {"conversationId":"child","parentThreadId":"one","title":"Hidden"},
              {"conversationId":"three","hostId":"other","updatedAt":"1794231172947","title":"Other"},null
          ]'),
          ('thread-user-activity-times-v1', '{"[\"remote-control:env\",\"one\"]":1794231180000,"[\"local\",\"local\"]":1794231179000,"bad":0}'),
          ('remote-projects', '[{"hostId":"remote-control:env","displayName":"Lab"}]'),
          ('environment-catalog-cache-v2', '{"data":[{"id":"host2","name":"Desktop"}]}'),
          ('codex-managed-remote-connections', 'invalid');
        """#

    @Test func remoteOnlyActivityAndTimestamps() throws {
        try withDatabase(settings) { path, root in
            let rows = Discovery.discoverCodexSessions(indexPath: root.appendingPathComponent("missing").path,
                sessionsDir: root.path, globalStateDBPath: path, includeDesktopSidebar: false) {
                Issue.record("Unexpected AX request")
                return []
            }
            #expect(rows.count == 4)
            #expect(rows.allSatisfy { $0.isRemote })
            let one = try #require(rows.first)
            #expect(one.sessionId == "one")
            #expect(one.lastModified == Date(timeIntervalSince1970: 1794231180))
            #expect(one.source == "remote:remote-control:env")
            #expect(one.remoteHostLabel == "Lab")
            #expect(one.workspaceName == "demo")
            let two = try #require(rows.first { $0.sessionId == "two" })
            #expect(two.lastModified == Date(timeIntervalSince1970: 1794231171))
            #expect(two.remoteHostLabel == "Desktop")
            let other = try #require(rows.first { $0.sessionId == "three" })
            #expect(other.lastModified == Date(timeIntervalSince1970: 1794231172.947))
            #expect(other.remoteHostLabel == "远端")
        }
    }

    @Test func codexSidebarMergePreservesSQLiteRecency() throws {
        try withDatabase(settings) { path, root in
            let index = root.appendingPathComponent("index")
            try Data(#"{"id":"local","thread_name":"Local"}"#.utf8).write(to: index)
            let rows = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path, globalStateDBPath: path) {
                [.init(urlString: "/threads/two", label: "Live second"),
                 .init(urlString: "/threads/one", label: "Live first")]
            }
            let two = try #require(rows.first { $0.sessionId == "two" })
            #expect(two.title == "Live second")
            #expect(two.isRemote && two.hasKnownTimestamp)
            #expect(two.lastModified == Date(timeIntervalSince1970: 1_794_231_171))
            #expect(SwitcherViewModel.sortSessions(rows.reversed()).map(\.sessionId) == ["one", "local", "three", "two"])
        }
    }

    @Test func newerLocalThreadsCannotHideEveryRemoteThread() throws {
        try withDatabase(settings) { path, root in
            let index = root.appendingPathComponent("index")
            try Data(#"{"id":"recent","thread_name":"Newest","updated_at":"2030-01-01T00:00:00Z"}"#.utf8).write(to: index)
            let rows = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path,
                limit: 1, globalStateDBPath: path, includeDesktopSidebar: false)
            #expect(rows.map(\.sessionId) == ["recent", "one"])
            #expect(rows.map(\.isRemote) == [false, true])
        }
    }

    @Test func localDedupeAndCodexSidebar() throws {
        try withDatabase(settings) { path, root in
            let index = root.appendingPathComponent("index")
            try Data(#"{"id":"local","thread_name":"Original"}"#.utf8).write(to: index)
            let rows = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path, globalStateDBPath: path) {
                [.init(urlString: "codex://threads/one", label: "Live title", statusHint: "running"),
                 .init(urlString: "/threads/new", label: "Visible"),
                 .init(urlString: "/threads/new", label: "Duplicate"),
                 .init(urlString: "/threads/child", label: "Hidden"),
                 .init(urlString: "/settings", label: "Settings")]
            }
            #expect(rows.map(\.sessionId) == ["one", "local", "three", "two", "new"])
            let local = try #require(rows.first { $0.sessionId == "local" })
            #expect(!local.isRemote)
            #expect(local.title == "Original")
            #expect(local.lastModified == Date(timeIntervalSince1970: 1794231179))
            #expect(rows.first?.status == .running)
            #expect(rows.first?.title == "Live title")
            #expect(rows.first?.remoteHostLabel == "Lab")
            #expect(rows.last?.isRemote == true)
        }
    }

    @MainActor @Test func cancellationDuringLiveRead() async {
        let controller = CompletionStabilityController { _ in }
        let session = AgentSessionItem(sessionId: "id", platform: .antigravity, title: "demo")
        let notice = AgentCompletionNotice(session: session, kind: .completed, preview: "done")
        let (events, started) = AsyncStream<Void>.makeStream()
        let (gate, release) = AsyncStream<Void>.makeStream()
        let task = controller.submit(notice, recheck: { _ in
            started.yield()
            for await _ in gate {}
            return true
        }, deliver: { _ in Issue.record("A resumed session must not produce a card") })
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        controller.cancel(session.id)
        release.finish()
        await task?.value
    }

    @MainActor @Test func steadyStateDebounce() async {
        let controller = CompletionStabilityController { duration in
            #expect(duration == .milliseconds(2500))
        }
        let session = AgentSessionItem(sessionId: "s", platform: .codex, title: "demo", status: .completed)
        var delivered: [String] = []
        func submit(_ text: String, kind: AgentCompletionNotice.Kind = .completed,
                    test: Bool = false, settled: Bool = true) -> Task<Void, Never>? {
            let notice = AgentCompletionNotice(session: session, kind: kind, preview: text, isTestNotice: test)
            return controller.submit(notice, recheck: { _ in settled }, deliver: { delivered.append($0.preview) })
        }
        let old = submit("old")
        let replacement = submit("replacement")
        #expect(delivered.isEmpty)
        await old?.value
        await replacement?.value
        #expect(delivered == ["replacement"])
        await submit("busy", settled: false)?.value
        for status in [AgentSessionStatus.running, .waitingForInput] {
            let task = submit("stale")
            controller.observe(.init(sessionId: "s", platform: .codex, title: "demo", status: status))
            await task?.value
        }
        for kind in [AgentCompletionNotice.Kind.directApproval, .waitingForInput] {
            let task = submit("stale")
            #expect(submit(kind.rawValue, kind: kind) == nil)
            #expect(delivered.last == kind.rawValue)
            await task?.value
        }
        let pending = submit("disabled")
        #expect(submit("test", test: true) == nil)
        controller.cancelAll()
        await pending?.value
        #expect(delivered == ["replacement", "directApproval", "waitingForInput", "test"])
    }
}

extension RemoteAndStabilityTests {
    typealias Node = DesktopSidebar.Node

    @Test func embeddedWebAreas() {
        for url in [" https://github.com/project ", "https://bailian.console.aliyun.com/",
                    "https://aistudio.google.com/", "http://localhost.example.com", "https://localhost@github.com"] {
            #expect(DesktopSidebar.shouldPruneAntigravityWebArea(url: url))
        }
        for url in ["", " \n", "file:///index.html", "vscode-file://vscode-app/", "about:blank", "data:text/plain,ok",
                    "http://127.0.0.1:1234/c/demo", " http://LOCALHOST ", "http://[::1]:8080/",
                    "https://Antigravity.Google.Com", "https://antigravity.static.usercontent.goog"] {
            #expect(!DesktopSidebar.shouldPruneAntigravityWebArea(url: url))
        }
    }

    @Test(arguments: [AgentPlatform.antigravity, .codex])
    func sidebarCacheExpiryAndInvalidation(_ platform: AgentPlatform) {
        let cache = DesktopSidebar.RowCache()
        let rows = [Discovery.SidebarRow(urlString: "/c/id", label: "Remote")]
        func poll(_ age: Double, _ live: [Discovery.SidebarRow] = [], complete: Bool = true,
                  pid: pid_t? = 1, trusted: Bool = true) -> [Discovery.SidebarRow] {
            cache.resolve(live, platform: platform, pid: pid, trusted: trusted, complete: complete,
                          now: sidebarNow.addingTimeInterval(age))
        }
        #expect(poll(0, rows) == rows)
        #expect(poll(5) == rows)
        #expect(poll(12, [.init(urlString: "/c/partial", label: "Partial")], complete: false) == rows)
        #expect(poll(15) == rows)
        #expect(poll(15.01).isEmpty)
        #expect(poll(16, rows, complete: false) == rows)
        #expect(poll(17).isEmpty)
        for (pid, trusted) in [(nil as pid_t?, true), (1, false), (2, true)] {
            #expect(poll(20, rows) == rows)
            #expect(poll(21, pid: pid, trusted: trusted).isEmpty)
            #expect(poll(22).isEmpty)
        }
        #expect(poll(23, rows) == rows)
        cache.reset()
        #expect(poll(24).isEmpty)
    }

    @Test func cacheIsolatesPlatformsAndTrustLossClearsBoth() {
        let cache = DesktopSidebar.RowCache()
        let codex = [Discovery.SidebarRow(urlString: "/remote/sidebar-a430d84680aabd0b", label: "hello")]
        let antigravity = [Discovery.SidebarRow(urlString: "/c/demo", label: "Demo")]
        func poll(_ platform: AgentPlatform, live: [Discovery.SidebarRow] = [], trusted: Bool = true) -> [Discovery.SidebarRow] {
            cache.resolve(live, platform: platform, pid: platform == .codex ? 1 : 2, trusted: trusted,
                          complete: true, now: sidebarNow)
        }
        #expect(poll(.codex, live: codex) == codex)
        #expect(poll(.antigravity, live: antigravity) == antigravity)
        #expect(poll(.codex) == codex)
        #expect(poll(.antigravity) == antigravity)
        #expect(poll(.codex, live: codex, trusted: false).isEmpty)
        #expect(poll(.antigravity).isEmpty)
        #expect(poll(.codex).isEmpty)
    }

    private func button(_ title: String, x: CGFloat = 12, width: CGFloat = 250, children: [Node] = []) -> Node {
        Node(role: "AXButton", frame: CGRect(x: 800 + x, y: 110, width: width, height: 30),
             labels: [title], children: children)
    }

    private func window(_ children: [Node]) -> Node {
        Node(role: "AXWindow", frame: CGRect(x: 800, y: 60, width: 1100, height: 800), children: children)
    }

    @Test(arguments: ["聊天历史记录", "cHaT HiStoRy"])
    func codexHistoryButtons(_ history: String) {
        let nav = ["插件", "置顶", "新聊天", "自动化", "设置", "技能", "Plugins", "Pinned", "New chat",
                   "Automations", "Settings", "Skills", "更多", "More", "置顶聊天", "取消置顶聊天", "归档聊天",
                   "Pin", "Unpin", "Archive", "Pin chat", "Unpin chat", "Archive chat", " "]
        let buttons = nav.map { button($0) } + [
            button("Too far", x: 48), button("Narrow", width: 149), button("Wide", width: 441),
            button("  hello  ", width: 150, children: [button("置顶聊天"), button("归档聊天"), Node(role: "AXProgressIndicator")]),
            button("Local thread…", width: 440), button("SQLite thread", children: [button("Pin"), button("Archive")]),
            button("Same title"), button("Ambiguous…")
        ]
        let tree = window([
            button("Unrelated"),
            Node(role: "AXGroup", labels: ["Other", history], children: [Node(role: "AXGroup", children: buttons)])
        ])
        let known = ["Local thread name", "SQLite thread", "Same title", "Same title", "Ambiguous one", "Ambiguous two"]
            .enumerated().map { AgentSessionItem(sessionId: "id-\($0.offset)", platform: .codex, title: $0.element, isRemote: $0.offset == 1) }
        let rows = DesktopSidebar.extractRows(from: tree, platform: .codex, known: known)
        #expect(rows.map(\.urlString) == ["/remote/sidebar-a430d84680aabd0b", "/threads/id-0", "/threads/id-1"])
        #expect(rows.map(\.label) == ["hello", "Local thread…", "SQLite thread"])
        #expect(rows.first?.statusHint == "running")
        #expect(rows.allSatisfy { $0.hostHint.isEmpty })
    }

    @Test func codexActionButtonsAndExplicitIDs() {
        let actions = ["置顶聊天", "取消置顶聊天", "归档聊天", "Pin", "Unpin", "Archive", "Pin chat", "Unpin chat", "Archive chat"]
        for action in actions {
            let tree = window([button("hello\n\(action)\n5m", children: [Node(role: "AXGroup", children: [button(action)])])])
            let rows = DesktopSidebar.extractRows(from: tree, platform: .codex)
            #expect(rows == [.init(urlString: "/remote/sidebar-a430d84680aabd0b", label: "hello", timeText: "5m")])
        }
        let uuid = UUID().uuidString
        var explicit = button("Real")
        explicit.identifier = "thread-\(uuid)"
        let rows = DesktopSidebar.extractRows(from: window([explicit]), platform: .codex)
        let item = Discovery.sidebarSessions(rows, platform: .codex).first
        #expect(item.map { AgentSessionActivator.codexDeepLink(for: $0)?.absoluteString } == "codex://threads/\(uuid)")
    }

    @Test func codexHistoryEnrichesSQLiteAndLocalWithoutDuplicates() throws {
        try withDatabase(settings) { path, root in
            let index = root.appendingPathComponent("index")
            try Data(#"{"id":"local","thread_name":"Local project title"}"#.utf8).write(to: index)
            let known = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path,
                                                       globalStateDBPath: path, includeDesktopSidebar: false)
            let tree = window([Node(role: "AXOutline", labels: ["Chat history"], children: [
                button("First", children: [button("Unpin chat"), Node(role: "AXProgressIndicator")]),
                button("Local   project...", children: [button("归档聊天")])
            ])])
            let merged = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path, globalStateDBPath: path) {
                DesktopSidebar.extractRows(from: tree, platform: .codex, known: known)
            }
            #expect(merged.map(\.sessionId) == known.map(\.sessionId))
            let remote = try #require(merged.first { $0.sessionId == "one" })
            #expect(remote.isRemote && remote.isRunning && remote.remoteHostLabel == "Lab")
            let local = try #require(merged.first { $0.sessionId == "local" })
            #expect(!local.isRemote && local.title == "Local project...")
        }
    }

    @Test func codexEmptySummariesInterpolateVisibleRemote() throws {
        try withDatabase("""
            CREATE TABLE settings(scope TEXT, key TEXT, value TEXT);
            INSERT INTO settings (key, value) VALUES ('remote-thread-summaries-v3:env', '[]');
            """) { path, root in
            let index = root.appendingPathComponent("index")
            try Data("""
                {"id":"a","thread_name":"Above","updated_at":"2026-06-01T12:00:00Z"}
                {"id":"b","thread_name":"Below","updated_at":"2026-06-01T10:00:00Z"}
                """.utf8).write(to: index)
            let locals = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path,
                                                        globalStateDBPath: path, includeDesktopSidebar: false)
            let tree = window([Node(role: "AXList", labels: ["Chat history"], children: [
                button("Above", children: [Node(role: "AXProgressIndicator")]), button("hello"), button("Below"),
                button("Timed\n3h")
            ])])
            let merged = Discovery.discoverCodexSessions(indexPath: index.path, sessionsDir: root.path,
                                                        globalStateDBPath: path, now: sidebarNow) {
                DesktopSidebar.extractRows(from: tree, platform: .codex, known: locals)
            }
            #expect(merged.count == 4)
            #expect(merged.first?.isRunning == true && merged.first?.isRemote == false)
            let remote = try #require(merged.first { $0.title == "hello" })
            #expect(remote.sessionId == "sidebar-a430d84680aabd0b")
            #expect(remote.isRemote && remote.source == "remote-sidebar" && remote.remoteHostLabel == "远端")
            #expect(remote.lastModified == locals[0].lastModified.addingTimeInterval(-3600))
            #expect(merged.last?.lastModified == sidebarNow.addingTimeInterval(-10800.003))
            #expect(AgentSessionActivator.codexDeepLink(for: remote) == nil)
        }
    }
}
