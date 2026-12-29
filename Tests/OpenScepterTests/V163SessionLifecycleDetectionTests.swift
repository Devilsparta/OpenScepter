import Darwin
import Foundation
import SQLite3
import Testing
@testable import OpenScepterCore

@Suite("Read-only agent session lifecycle")
struct V163SessionLifecycleDetectionTests {
    private typealias Evaluator = AgentSessionLifecycleEvaluator
    private let fm = FileManager.default
    private let started = #"{"type":"event_msg","payload":{"type":"task_started"}}"#
    private let completed = #"{"type":"event_msg","payload":{"type":"task_complete"}}"#
    private let aborted = #"{"type":"event_msg","payload":{"type":"turn_aborted"}}"#
    private let request = #"{"type":"response_item","payload":{"type":"function_call","name":"request_user_input","call_id":"a"}}"#
    private let answer = #"{"type":"response_item","payload":{"type":"function_call_output","call_id":"a"}}"#
    private let user = #"{"type":"user","message":{"content":"Hello"}}"#
    private let endTurn = #"{"type":"assistant","message":{"stop_reason":"end_turn"}}"#
    private let tool = #"{"type":"assistant","message":{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"t"}]}}"#
    private let text = #"{"message":{"role":"assistant","content":[{"type":"text","text":"Done"}]}}"#

    private func withDirectory(_ body: (URL) throws -> Void) throws {
        let root = fm.temporaryDirectory.appendingPathComponent("Lifecycle-\(UUID())")
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        try body(root)
    }

    @discardableResult
    private func write(_ lines: [String], to url: URL) throws -> URL {
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(lines.joined(separator: "\n").utf8).write(to: url)
        return url
    }

    @Test func legacyFlagsAndExplicitStatus() {
        let idle = AgentSessionItem(sessionId: "i", platform: .cursor, title: "")
        let active = AgentSessionItem(sessionId: "a", platform: .codex, title: "", isRunning: true)
        let running = AgentSessionItem(sessionId: "r", platform: .codex, title: "", status: .running)
        let waiting = AgentSessionItem(sessionId: "w", platform: .codex, title: "", status: .waitingForInput)
        let done = AgentSessionItem(sessionId: "d", platform: .codex, title: "", isRunning: false, status: .completed)
        let stopped = AgentSessionItem(sessionId: "s", platform: .codex, title: "", status: .interrupted)
        #expect(idle.status == .idle && idle.isFinished)
        #expect(active.status == .running && !active.isFinished)
        #expect(running.isRunning && !running.isFinished)
        #expect(waiting.isWaitingForInput && !waiting.isRunning && !waiting.isFinished)
        #expect(done.status == .completed && !done.isRunning && done.isFinished)
        #expect(stopped.isFinished && !stopped.isWaitingForInput)
    }

    @Test func codexFreshnessAndTerminalStates() throws {
        try withDirectory { root in
            let url = try write([started], to: root.appendingPathComponent("file"))
            let stamp = Date(timeIntervalSince1970: 1_700_000_000)
            try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: url.path)
            #expect(Evaluator.evaluateCodexRollout(at: url, now: stamp + 180) == .running)
            #expect(Evaluator.evaluateCodexRollout(at: url, now: stamp + 181) == .idle)
            try write([started, request, completed, answer], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url, now: .distantFuture) == .completed)
            try write([started, request, aborted, answer], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url, now: .distantFuture) == .interrupted)
            let prompt = #"{"type":"event_msg","payload":{"type":"user_message"}}"#
            try write([aborted, prompt], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .running)
        }
    }

    @Test func codexConcurrentRequestsAndResolution() throws {
        try withDirectory { root in
            let second = #"{"type":"response_item","payload":{"type":"custom_tool_call","name":"request_user_input_async","call_id":"b"}}"#
            let other = #"{"type":"response_item","payload":{"type":"function_call","name":"read","call_id":"c"}}"#
            let reply = #"{"type":"response_item","payload":{"type":"custom_tool_call_output","call_id":"b"}}"#
            let url = try write([started, request], to: root.appendingPathComponent("rollout"))
            #expect(Evaluator.evaluateCodexRollout(at: url, now: Date() + 300) == .waitingForInput)
            #expect(Evaluator.evaluateCodexRollout(at: url, now: Date() + 1801) == .idle)
            try write([request, second, other, answer, answer], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .waitingForInput)
            try write([request, second, answer, reply], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .running)
            try write([request, answer, completed], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .completed)
            try write([request, started, other], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .running)
        }
    }

    @Test func tailsAreBoundedAndToleratePartialLines() throws {
        try withDirectory { root in
            let padding = String(repeating: "界", count: 110_000)
            let url = try write([completed, endTurn, padding, "{}"], to: root.appendingPathComponent("large"))
            #expect(Evaluator.evaluateCodexRollout(at: url) == .idle)
            #expect(Evaluator.evaluateClaudeTranscript(at: url) == .idle)
            try write([padding, started, "bad JSON", completed, endTurn, #"{"type":"#], to: url)
            let original = try Data(contentsOf: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .completed)
            #expect(Evaluator.evaluateClaudeTranscript(at: url) == .completed)
            #expect(try Data(contentsOf: url) == original)

            // The exact start of the byte window looks like valid JSON inside a torn line.
            let suffix = completed + "\n"
            try write(["partial" + suffix + String(repeating: " ", count: 256 * 1024 - suffix.utf8.count)], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .idle)
        }
    }

    @Test func missingFilesAndMetadataAreIdle() throws {
        try withDirectory { root in
            let url = root.appendingPathComponent("missing")
            #expect(Evaluator.evaluateCodexRollout(at: url) == .idle)
            #expect(Evaluator.evaluateClaudeTranscript(at: url) == .idle)
            #expect(!fm.fileExists(atPath: url.path))
            try write(["{}", #"{"type":"session_meta"}"#, answer, "{invalid"], to: url)
            #expect(Evaluator.evaluateCodexRollout(at: url) == .idle)
            #expect(Evaluator.evaluateClaudeTranscript(at: url) == .idle)
        }
    }

    @Test func claudeCompletionSurvivesMetadataAndSidechains() throws {
        try withDirectory { root in
            let metadata = ["system", "bridge-session", "last-prompt", "custom-title", "ai-title", "mode",
                            "attachment", "atis-latch", "summary", "file-history-snapshot", "progress"]
                .map { #"{"type":"\#($0)","message":{"role":"user","content":"ignored"}}"# }
            let sidechain = #"{"type":"user","isSidechain":true,"message":{"content":"other"}}"#
            let meta = #"{"type":"user","isMeta":true,"message":{"content":"ignored"}}"#
            let url = root.appendingPathComponent("file")
            for reason in ["end_turn", "stop_sequence", "max_tokens"] {
                let close = endTurn.replacingOccurrences(of: "end_turn", with: reason)
                try write([user, tool, close] + metadata + [sidechain, meta], to: url)
                #expect(Evaluator.evaluateClaudeTranscript(at: url) == .completed)
                #expect(Evaluator.evaluateClaudeTranscript(at: url, now: .distantFuture) == .completed)
            }
        }
    }

    @Test func claudeToolsThinkingAndUnclosedText() throws {
        try withDirectory { root in
            let url = root.appendingPathComponent("file")
            let thinking = #"{"type":"assistant","message":{"stop_reason":null,"content":[{"type":"thinking"}]}}"#
            let result = #"{"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t"}]}}"#
            for lines in [[user, tool], [tool, result], [user, thinking], [endTurn, user], [tool, text]] {
                try write(lines, to: url)
                #expect(Evaluator.evaluateClaudeTranscript(at: url) == .running)
                #expect(Evaluator.evaluateClaudeTranscript(at: url, now: Date() + 181) == .idle)
            }
            try write([tool, result, text], to: url)
            #expect(Evaluator.evaluateClaudeTranscript(at: url) == .running)
            #expect(Evaluator.evaluateClaudeTranscript(at: url, now: .distantFuture) == .completed)
        }
    }

    @Test func claudeUserInterruptions() throws {
        try withDirectory { root in
            let url = root.appendingPathComponent("file")
            for marker in [
                #"{"type":"user","message":{"content":"[Request interrupted by user]"}}"#,
                #"{"message":{"role":"user","content":[{"type":"text","text":"[Request interrupted by user for tool use]"}]}}"#
            ] {
                try write([user, tool, marker], to: url)
                #expect(Evaluator.evaluateClaudeTranscript(at: url) == .interrupted)
                #expect(Evaluator.evaluateClaudeTranscript(at: url, now: .distantFuture) == .interrupted)
            }
        }
    }

    @Test func claudeRegistryChecksProcessesAndKeepsNewestLiveRecord() throws {
        try withDirectory { root in
            let url = try write([endTurn], to: root.appendingPathComponent("session.jsonl"))
            func entry(_ path: String, _ id: String, _ pid: Int, _ status: String, _ updated: Int) throws {
                let record = #"{"sessionId":"\#(id)","pid":\#(pid),"status":"\#(status)","statusUpdatedAt":\#(updated)}"#
                try write([record], to: root.appendingPathComponent(path))
            }
            try entry("1.json", "a", 10, "busy", 200)
            try entry("2.json", "b", 11, "waiting", 100)
            try entry("3.json", "a", 12, "idle", 100)
            try entry("4.json", "a", 13, "waiting", 300)
            try entry("nested/5.json", "c", 10, "busy", 100)
            try entry("6.json", "d", 0, "busy", 100)
            try entry("7.json", "e", 10, "shell", 100)
            try entry("8.json", "f", 11, "idle", 100)
            try write(["{bad"], to: root.appendingPathComponent("9.json"))
            let registry = Evaluator.loadClaudeSessionRegistry(sessionsDir: root.path) { $0 != 13 }
            #expect(Set(registry.keys) == ["a", "b", "e", "f"])
            #expect(registry["a"]?.statusUpdatedAt == 200)
            #expect(Evaluator.evaluateClaudeTranscript(at: url, registryActivity: registry["a"], now: .distantFuture) == .running)
            #expect(Evaluator.evaluateClaudeTranscript(at: url, registryActivity: registry["b"]) == .waitingForInput)
            for id in ["e", "f"] {
                #expect(Evaluator.evaluateClaudeTranscript(at: url, registryActivity: registry[id]) == .completed)
            }
            let dead = Evaluator.loadClaudeSessionRegistry(sessionsDir: root.path) { _ in false }
            #expect(dead.isEmpty)
            #expect(Evaluator.evaluateClaudeTranscript(at: url, registryActivity: dead["b"]) == .completed)
            #expect(!Evaluator.defaultPIDAliveCheck(0))
            #expect(Evaluator.defaultPIDAliveCheck(getpid()))
        }
    }

    @Test func codexDiscoveryWithAndWithoutIndexMetadata() throws {
        try withDirectory { root in
            let index = try write([
                #"{"id":"one","thread_name":"First","cwd":"/index","source":"cli","updated_at":"2026-12-21T13:00:00Z"}"#,
                #"{"id":"two","thread_name":"Second","updated_at":"2026-12-20T13:00:00Z"}"#,
                #"{"id":"three","thread_name":"Third","updated_at":"2026-12-19T13:00:00Z"}"#,
                #"{"id":"four","thread_name":"Fourth","updated_at":"2026-12-18T13:00:00Z"}"#
            ], to: root.appendingPathComponent("index.jsonl"))
            let sessions = root.appendingPathComponent("sessions")
            let folder = sessions.appendingPathComponent("2026/12/20")
            let header = #"{"type":"session_meta","payload":{"id":"two","cwd":"/rollout","source":"vscode"}}"#
            try write([header.replacingOccurrences(of: "two", with: "one"), started],
                      to: folder.appendingPathComponent("rollout-date-one.jsonl"))
            try write([header, request], to: folder.appendingPathComponent("rollout-date-two.jsonl"))
            try write([String(repeating: "x", count: 20_000), completed],
                      to: folder.appendingPathComponent("rollout-date-three.jsonl"))
            let rows = AgentSessionDiscovery.discoverCodexSessions(
                indexPath: index.path, sessionsDir: sessions.path, limit: 3, globalStateDBPath: "", includeDesktopSidebar: false
            )
            #expect(rows.map(\.sessionId) == ["one", "two", "three"])
            #expect(rows.map(\.status) == [.running, .waitingForInput, .completed])
            #expect(rows.map(\.isRunning) == [true, false, false])
            #expect(rows.map(\.workspacePath) == ["/index", "/rollout", ""])
            #expect(rows.map(\.source) == ["cli", "vscode", ""])
        }
    }

    @Test func claudeDiscoveryUsesRegistryAndTranscript() throws {
        try withDirectory { root in
            let projects = root.appendingPathComponent("projects")
            let sessions = root.appendingPathComponent("sessions")
            for id in ["busy", "waiting", "done"] {
                let prompt = #"{"type":"user","sessionId":"\#(id)","message":{"content":"Hello"}}"#
                try write([prompt, endTurn], to: projects.appendingPathComponent("project/\(id)-file.jsonl"))
                if id != "done" {
                    let activity = #"{"sessionId":"\#(id)","pid":\#(getpid()),"status":"\#(id)"}"#
                    try write([activity], to: sessions.appendingPathComponent("\(id).json"))
                }
            }
            try write([user, tool], to: projects.appendingPathComponent("project/active.jsonl"))
            let rows = AgentSessionDiscovery.discoverClaudeCodeSessions(
                projectsDir: projects.path, sessionsDir: sessions.path
            ).sorted { $0.sessionId < $1.sessionId }
            #expect(rows.map(\.sessionId) == ["active", "busy", "done", "waiting"])
            #expect(rows.map(\.status) == [.running, .running, .completed, .waitingForInput])
            #expect(rows.map(\.isRunning) == [true, true, false, false])
        }
    }

    @Test func antigravityStatusAndIdleFlag() throws {
        try withDirectory { root in
            let path = root.appendingPathComponent("sessions.db").path
            var db: OpaquePointer?
            try #require(sqlite3_open(path, &db) == SQLITE_OK)
            defer { sqlite3_close(db) }
            let schema = """
                CREATE TABLE conversation_summaries (
                    conversation_id TEXT, title TEXT DEFAULT 'Title', preview TEXT DEFAULT '',
                    last_modified_time INTEGER, workspace_uris TEXT DEFAULT '', status TEXT,
                    not_fully_idle INTEGER, parent_conversation_id TEXT DEFAULT '',
                    nesting_depth INTEGER DEFAULT 0, killed INTEGER DEFAULT 0
                );
                INSERT INTO conversation_summaries (conversation_id, last_modified_time, status, not_fully_idle)
                VALUES ('a', 4, 'CASCADE_RUN_STATUS_RUNNING', 0),
                       ('b', 3, 'CASCADE_RUN_STATUS_IDLE', 1),
                       ('c', 2, 'CASCADE_RUN_STATUS_IDLE', 0),
                       ('d', 1, 'unknown', 0);
                """
            try #require(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
            let rows = AgentSessionDiscovery.discoverAntigravitySessions(dbPath: path, includeDesktopSidebar: false)
            #expect(rows.map(\.status) == [.running, .running, .completed, .idle])
            #expect(rows.map(\.isRunning) == [true, true, false, false])
        }
    }

    @Test func switcherOrdersByStatusThenRecency() {
        func item(_ time: Int, _ status: AgentSessionStatus) -> AgentSessionItem {
            AgentSessionItem(sessionId: String(time), platform: .codex, title: "",
                             lastModified: Date(timeIntervalSince1970: Double(time)), status: status)
        }
        let rows = [item(7, .idle), item(2, .waitingForInput), item(1, .running), item(6, .interrupted),
                    item(4, .waitingForInput), item(5, .completed), item(3, .running)]
        #expect(SwitcherViewModel.sortSessions(rows).map(\.sessionId) == ["3", "1", "4", "2", "7", "6", "5"])
    }
}
