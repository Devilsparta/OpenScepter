import Foundation
import SQLite3
import Testing
@testable import OpenScepterCore

@Suite("Antigravity discovery reliability", .serialized)
struct V162AntigravityDiscoveryReliabilityTests {
    private let fm = FileManager.default
    private let schema = """
        CREATE TABLE conversation_summaries (
            conversation_id TEXT PRIMARY KEY, title TEXT DEFAULT '', preview TEXT DEFAULT '',
            last_modified_time INTEGER, workspace_uris TEXT DEFAULT '', status TEXT DEFAULT '',
            parent_conversation_id TEXT DEFAULT '', nesting_depth INTEGER DEFAULT 0,
            not_fully_idle INTEGER DEFAULT 0, killed INTEGER DEFAULT 0
        );
        INSERT INTO conversation_summaries (conversation_id, title, last_modified_time)
        VALUES ('a', 'First', 1), ('b', 'Second', 2);
        """

    private func withFixture(_ test: (String) throws -> Void) throws {
        let directory = fm.temporaryDirectory.appendingPathComponent("AGY #?% \(UUID().uuidString)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        defer {
            AgentSessionDiscovery.resetAntigravityCache()
            try? fm.removeItem(at: directory)
        }
        try test(directory.appendingPathComponent("summaries.db").path)
    }

    private func execute(_ path: String, _ sql: String, whileOpen: () throws -> Void = {}) throws {
        var db: OpaquePointer?
        try #require(sqlite3_open(path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        try whileOpen()
    }

    private func discover(_ path: String) -> [AgentSessionItem] {
        AgentSessionDiscovery.discoverAntigravitySessions(dbPath: path, includeDesktopSidebar: false)
    }

    @Test("Checkpointed WAL without sidecars fails raw prepare with 14 and recovers without creating files")
    func checkpointedWAL() throws {
        try withFixture { path in
            try execute(path, "PRAGMA journal_mode=WAL; " + schema + "PRAGMA wal_checkpoint(TRUNCATE);")
            for suffix in ["-wal", "-shm"] where fm.fileExists(atPath: path + suffix) {
                try fm.removeItem(atPath: path + suffix)
            }
            let original = try Data(contentsOf: URL(fileURLWithPath: path))
            var db: OpaquePointer?
            try #require(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK)
            defer { sqlite3_close(db) }
            var statement: OpaquePointer?
            let rc = sqlite3_prepare_v2(db, "SELECT * FROM conversation_summaries", -1, &statement, nil)
            sqlite3_finalize(statement)
            #expect(rc == SQLITE_CANTOPEN)
            #expect(discover(path).map(\.sessionId) == ["b", "a"])
            #expect(!fm.fileExists(atPath: path + "-shm"))
            #expect(!fm.fileExists(atPath: path + "-wal"))
            #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == original)
        }
    }

    @Test("Private WAL recovery includes committed, uncheckpointed rows without recreating the source index")
    func uncheckpointedWAL() throws {
        try withFixture { path in
            let writer = path + ".writer"
            let sql = "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; " + schema + """
                PRAGMA wal_checkpoint(TRUNCATE);
                INSERT INTO conversation_summaries (conversation_id, title, last_modified_time)
                VALUES ('wal-only', 'New', 3);
                """
            // Freeze a separate fixture while the writer is open, before close can checkpoint it.
            try execute(writer, sql) {
                for suffix in ["", "-wal", "-shm"] {
                    try fm.copyItem(atPath: writer + suffix, toPath: path + suffix)
                }
            }
            try fm.removeItem(atPath: path + "-shm")
            let dbURL = URL(fileURLWithPath: path)
            let walURL = URL(fileURLWithPath: path + "-wal")
            let original = try Data(contentsOf: dbURL)
            let wal = try Data(contentsOf: walURL)
            try #require(!wal.isEmpty)
            #expect(discover(path).map(\.sessionId) == ["wal-only", "b", "a"])
            #expect(!fm.fileExists(atPath: path + "-shm"))
            #expect(try Data(contentsOf: dbURL) == original)
            #expect(try Data(contentsOf: walURL) == wal)
        }
    }

    @Test("Reading a WAL database with both sidecars preserves the existing shared-memory index")
    func existingWALIndex() throws {
        try withFixture { path in
            try execute(path, "PRAGMA journal_mode=WAL; " + schema)
            let index = URL(fileURLWithPath: path + "-shm")
            let original = try Data(contentsOf: index)
            #expect(discover(path).map(\.sessionId) == ["b", "a"])
            #expect(try Data(contentsOf: index) == original)
        }
    }

    @Test("An exclusive lock exhausts the busy retries before the immutable read")
    func busyDatabase() throws {
        try withFixture { path in
            try execute(path, "PRAGMA journal_mode=DELETE; " + schema + "BEGIN EXCLUSIVE;") {
                let start = ContinuousClock.now
                let rows = discover(path)
                let elapsed = start.duration(to: .now)
                #expect(rows.map(\.sessionId) == ["b", "a"])
                // Allow timer slack while distinguishing three 400 ms waits from just two.
                #expect(elapsed >= .milliseconds(1000))
            }
        }
    }

    @Test("Untitled previews collapse whitespace and truncate at 72 grapheme clusters including the ellipsis")
    func previewTitles() throws {
        try withFixture { path in
            let preview = "hello\n  world\t" + String(repeating: "👩🏽‍💻", count: 64)
            try execute(path, schema + """
                INSERT INTO conversation_summaries (conversation_id, title, preview, last_modified_time)
                VALUES ('long', '', '  \(preview)  ', 3), ('spaces', '', '   ', 4),
                       ('tabs', '  ', '\t\n', 5), ('short', '  ', ' one\n  two ', 6);
                """)
            let rows = discover(path)
            #expect(rows.map(\.sessionId) == ["short", "long", "b", "a"])
            #expect(rows.first?.title == "one two")
            let long = try #require(rows.first { $0.sessionId == "long" })
            #expect(long.preview == preview)
            #expect(long.title == "hello world " + String(repeating: "👩🏽‍💻", count: 59) + "…")
        }
    }

    @Test("Only failed reads reuse the same database's last complete result")
    func cacheLifecycle() throws {
        try withFixture { path in
            func corrupt(_ path: String) throws {
                try Data("not a sqlite database".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
            }
            try execute(path, schema)
            let expected = discover(path)
            try #require(expected.count == 2)
            try corrupt(path)
            #expect(discover(path) == expected)
            #expect(AgentSessionDiscovery.discoverAntigravitySessions(dbPath: path, limit: 1, includeDesktopSidebar: false) == [expected[0]])
            try corrupt(path + ".other")
            #expect(discover(path + ".other").isEmpty)

            try fm.removeItem(atPath: path)
            #expect(discover(path).isEmpty)
            try corrupt(path)
            #expect(discover(path).isEmpty)

            try fm.removeItem(atPath: path)
            try execute(path, schema)
            #expect(discover(path) == expected)
            try execute(path, "DELETE FROM conversation_summaries;")
            #expect(discover(path).isEmpty)
            try corrupt(path)
            #expect(discover(path).isEmpty)
        }
    }

    @Test("A step error after the first row discards partial results")
    func incompleteQuery() throws {
        try withFixture { path in
            try execute(path, schema)
            let expected = discover(path)
            try #require(expected.count == 2)
            // The index lets SQLite emit the first row before evaluating the overflowing second row.
            try execute(path, """
                ALTER TABLE conversation_summaries RENAME TO backing;
                CREATE INDEX by_time ON backing(last_modified_time DESC);
                CREATE VIEW conversation_summaries AS
                SELECT conversation_id, title, preview, last_modified_time, workspace_uris, status,
                       parent_conversation_id, nesting_depth, killed,
                       CASE WHEN conversation_id = 'a' THEN abs(-9223372036854775808) ELSE 1 END AS not_fully_idle
                FROM backing;
                """)
            #expect(discover(path) == expected)
            AgentSessionDiscovery.resetAntigravityCache()
            #expect(discover(path).isEmpty)
        }
    }

    @MainActor
    @Test("Late session results cannot overwrite a newer reload, presentation, or dismissal")
    func sessionGenerations() throws {
        var pending: [SwitcherViewModel.DiscoveryCompletion] = []
        let model = SwitcherViewModel { _, completion in pending.append(completion) }
        let fresh = AgentSessionItem(sessionId: "new", platform: .antigravity, title: "New")
        model.present(mode: .aiSessions, animateEntrance: false)
        model.reloadData()
        try #require(pending.count == 2)
        pending[1](.sessions([fresh]))
        pending[0](.sessions([]))
        #expect(model.sessions == [fresh])
        #expect(!model.isLoading)

        model.reloadData()
        model.present(mode: .aiSessions, initialSessions: [fresh], animateEntrance: false)
        try #require(pending.count == 3)
        pending[2](.sessions([]))
        #expect(model.sessions == [fresh])

        model.reloadData()
        model.dismiss()
        try #require(pending.count == 4)
        pending[3](.sessions([]))
        #expect(model.sessions == [fresh])
        #expect(!model.isVisible)
        #expect(!model.isLoading)
    }

    @MainActor
    @Test("An older windows reload cannot stop loading or change selection")
    func windowGenerations() throws {
        var pending: [SwitcherViewModel.DiscoveryCompletion] = []
        let model = SwitcherViewModel { _, completion in pending.append(completion) }
        let windows = [1, 2].map {
            DesktopWindowItem(windowID: UInt32($0), pid: 1, appName: "App", bundleIdentifier: "test", windowTitle: "\($0)")
        }
        model.present(mode: .windows, animateEntrance: false)
        model.reloadData()
        try #require(pending.count == 2)
        pending[0](.windows(windows))
        #expect(model.isLoading)
        #expect(model.windows.isEmpty)
        #expect(model.selectedIndex == 0)
        pending[1](.windows(windows))
        #expect(!model.isLoading)
        #expect(model.windows == windows)
        #expect(model.selectedIndex == 1)
        model.dismiss()
    }
}

extension V162AntigravityDiscoveryReliabilityTests {
    @Test(arguments: ["antigravity", "  antigravity\n", "missing", "  "])
    func relativeAppDataDirectoryUsesOriginalDatabase(directory: String) throws {
        try withFixture { path in
            let gemini = URL(fileURLWithPath: path).deletingLastPathComponent().appendingPathComponent(".gemini")
            let dbRoot = gemini.appendingPathComponent("profile")
            try fm.createDirectory(at: dbRoot, withIntermediateDirectories: true)
            let dbPath = dbRoot.appendingPathComponent("conversation_summaries.db").path
            let usesSibling = directory.contains("antigravity")
            let logRoot = usesSibling ? gemini.appendingPathComponent("antigravity") : dbRoot
            let log = logRoot.appendingPathComponent("brain/a/.system_generated/logs/transcript.jsonl")
            try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            let request = #"{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"ask_question","args":{"questions":[{"question":"Choose a profile?"}]}}]}"#
            try Data(request.utf8).write(to: log)
            try execute(dbPath, schema + """
                ALTER TABLE conversation_summaries ADD COLUMN app_data_dir TEXT DEFAULT '';
                UPDATE conversation_summaries SET app_data_dir='\(directory)', not_fully_idle=1 WHERE conversation_id='a';
                """)
            let session = try #require(discover(dbPath).first { $0.sessionId == "a" })
            #expect(session.status == .waitingForInput)
            #expect(session.preview == "Choose a profile?")
            try Data((request + "\n" + #"{"type":"GENERIC"}"#).utf8).write(to: log)
            #expect(discover(dbPath).first(where: { $0.sessionId == "a" })?.status == .running)
        }
    }

    @Test(arguments: [false, true])
    func passiveQuestionFollowsToolIndex(encoded: Bool) throws {
        try withFixture { path in
            let root = URL(fileURLWithPath: path).deletingLastPathComponent()
            let log = root.appendingPathComponent("brain/a/.system_generated/logs/transcript.jsonl")
            try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            try execute(path, schema + """
                ALTER TABLE conversation_summaries ADD COLUMN app_data_dir TEXT DEFAULT '';
                UPDATE conversation_summaries SET app_data_dir='\(root.path)', not_fully_idle=1 WHERE conversation_id='a';
                """)
            let plain = #"{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"other"},{"name":"ask_question","args":{"questions":[{"question":"Which branch?"}]}}]}"#
            let string = #"{"type":"PLANNER_RESPONSE","tool_calls":[{"name":"other"},{"name":"ask_question","args":{"questions":"[{\"question\":\"Which branch?\"}]"}}]}"#
            let start = (encoded ? string : plain) + "\n" + #"{"type":"GENERIC"}"#
            try Data(start.utf8).write(to: log)
            let session = try #require(discover(path).first(where: { $0.sessionId == "a" }))
            #expect(session.status == .waitingForInput && session.preview == "Which branch?")
            #expect(abs(session.lastModified.timeIntervalSinceNow) < 10)
            for type in ["GENERIC", "USER_INPUT", "ERROR_MESSAGE", "PLANNER_RESPONSE"] {
                try Data((start + "\n" + #"{"type":"\#(type)"}"#).utf8).write(to: log)
                #expect(discover(path).first(where: { $0.sessionId == "a" })?.status == .running)
            }
            try Data(start.utf8).write(to: log)
            try execute(path, "UPDATE conversation_summaries SET not_fully_idle=0, status='CASCADE_RUN_STATUS_IDLE';")
            #expect(discover(path).first(where: { $0.sessionId == "a" })?.status == .completed)
            try execute(path, "UPDATE conversation_summaries SET status='CASCADE_RUN_STATUS_RUNNING' WHERE conversation_id='a';")
            #expect(discover(path).first(where: { $0.sessionId == "a" })?.status == .waitingForInput)
        }
    }
}
