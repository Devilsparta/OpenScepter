import ApplicationServices
import Cocoa
import CoreGraphics
import Darwin
import Foundation
import SQLite3
import os

public enum AgentPlatform: String, Codable, CaseIterable, Identifiable, Sendable {
    case antigravity = "antigravity"
    case codex = "codex"
    case claudeCode = "claude_code"
    case cursor = "cursor"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .antigravity: return "Antigravity"
        case .codex: return "Codex"
        case .claudeCode: return "Claude Code"
        case .cursor: return "Cursor"
        }
    }

    public var badgeShortName: String {
        switch self {
        case .antigravity: return "AGY"
        case .codex: return "Codex"
        case .claudeCode: return "Claude"
        case .cursor: return "Cursor"
        }
    }
}

public enum AgentSessionStatus: String, Codable, Equatable, Sendable {
    case running
    case waitingForInput
    case completed
    case interrupted
    case idle

    fileprivate var sortTier: Int {
        switch self {
        case .running: return 0
        case .waitingForInput: return 1
        case .completed, .interrupted, .idle: return 2
        }
    }
}

public struct AntigravityConversationState: Equatable, Sendable {
    public let conversationID: String
    public let parentConversationID: String
    public let nestingDepth: Int
    public let status: String
    public let notFullyIdle: Int
    public let killed: Int
    public let appDataDir: String
    public let hasPendingAskQuestion: Bool

    public var isSubagent: Bool {
        nestingDepth > 0 || !parentConversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var shouldSuppressCompletion: Bool {
        isSubagent || notFullyIdle != 0 || status == "CASCADE_RUN_STATUS_RUNNING" || hasPendingAskQuestion
    }
}

public struct AgentSessionItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let sessionId: String
    public let platform: AgentPlatform
    public let title: String
    public let preview: String
    public let workspaceName: String
    public let workspacePath: String
    public let source: String
    public let isRemote: Bool
    public let remoteHostLabel: String
    public let lastModified: Date
    public let isRunning: Bool
    public let status: AgentSessionStatus
    public let windowPID: pid_t?
    // Keep the discovery match in memory so a notice never needs another directory scan.
    fileprivate(set) var transcriptURL: URL?

    public var isFinished: Bool { status == .completed || status == .interrupted || status == .idle }
    public var isWaitingForInput: Bool { status == .waitingForInput }
    public var hasKnownTimestamp: Bool { lastModified.timeIntervalSince1970 >= 946_684_800 }

    static func switcherOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.status.sortTier != rhs.status.sortTier {
            return lhs.status.sortTier < rhs.status.sortTier
        }
        if !lhs.isFinished && lhs.isRemote != rhs.isRemote {
            return !lhs.isRemote
        }
        if lhs.hasKnownTimestamp != rhs.hasKnownTimestamp {
            return lhs.hasKnownTimestamp
        }
        if lhs.lastModified != rhs.lastModified {
            return lhs.lastModified > rhs.lastModified
        }
        return !lhs.isRemote && rhs.isRemote
    }

    public init(
        sessionId: String,
        platform: AgentPlatform,
        title: String,
        preview: String = "",
        workspaceName: String = "",
        workspacePath: String = "",
        source: String = "",
        lastModified: Date = Date(),
        isRunning: Bool = false,
        status: AgentSessionStatus? = nil,
        windowPID: pid_t? = nil,
        isRemote: Bool = false,
        remoteHostLabel: String = ""
    ) {
        self.id = "\(platform.rawValue):\(sessionId)"
        self.sessionId = sessionId
        self.platform = platform
        self.title = title
        self.preview = preview
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        self.source = source
        self.lastModified = lastModified
        let resolvedStatus = status ?? (isRunning ? .running : .idle)
        self.status = resolvedStatus
        self.isRunning = isRunning || resolvedStatus == .running
        self.windowPID = windowPID
        self.isRemote = isRemote
        self.remoteHostLabel = remoteHostLabel
    }
}

public struct DesktopWindowItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let windowID: CGWindowID
    public let pid: pid_t
    public let appName: String
    public let bundleIdentifier: String
    public let windowTitle: String

    public init(
        windowID: CGWindowID,
        pid: pid_t,
        appName: String,
        bundleIdentifier: String,
        windowTitle: String
    ) {
        self.id = "\(pid):\(windowID)"
        self.windowID = windowID
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
    }
}

/// Real-time read-only discovery engine for AI coding agent sessions
/// (Antigravity SQLite, Codex JSONL, Claude Code JSONL, Cursor windows)
/// and on-screen macOS desktop application windows.
public enum AgentSessionDiscovery {
    public static let defaultAntigravityDBPath: String =
        (NSHomeDirectory() as NSString).appendingPathComponent(".gemini/antigravity/conversation_summaries.db")
    public static let defaultCodexGlobalStateDBPath =
        (NSHomeDirectory() as NSString).appendingPathComponent(".codex/.codex-global-state.sqlite")
    public static let defaultCodexIndexPath: String =
        (NSHomeDirectory() as NSString).appendingPathComponent(".codex/session_index.jsonl")
    public static let defaultCodexSessionsDir: String =
        (NSHomeDirectory() as NSString).appendingPathComponent(".codex/sessions")
    public static let defaultClaudeProjectsDir: String =
        (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects")
    public static let defaultClaudeSessionsDir = AgentSessionLifecycleEvaluator.defaultClaudeSessionsDir
    public static let cursorBundleIdentifier = "com.todesktop.230313mzl4w4u92"
    public static let openScepterBundleIdentifier = "com.openscepter.app"

    // MARK: - 1. Antigravity (Native Read-Only SQLite3)

    enum DatabaseResult<T> {
        case loaded(T)
        case missingDatabase
        case failed(code: Int32, message: String)
    }

    private static let antigravityLogger = Logger(subsystem: "com.openscepter.app", category: "AgentSessionDiscovery")
    private static let antigravityLock = NSLock()
    private static var antigravityCache: [String: [AgentSessionItem]] = [:]

    public static func resetAntigravityCache() {
        antigravityLock.withLock { antigravityCache.removeAll() }
    }

    /// A failed read must not replace the last complete result, including an intentionally empty one.
    public static func discoverAntigravitySessions(
        dbPath: String = defaultAntigravityDBPath,
        limit: Int = 24,
        includeDesktopSidebar: Bool = true,
        now: Date = Date(),
        sidebarScan: (() -> [SidebarRow])? = nil
    ) -> [AgentSessionItem] {
        let local = localAntigravitySessions(dbPath: dbPath, limit: limit)
        guard includeDesktopSidebar else { return local }
        let rows = sidebarScan?() ?? DesktopSidebar.scan(.antigravity, now: now)
        let ids = Set(local.map(\.sessionId))
        let known = Dictionary(local.filter(\.hasKnownTimestamp).map { ($0.sessionId, $0.lastModified) }, uniquingKeysWith: max)
        let extra = sidebarSessions(rows, platform: .antigravity, knownTimestamps: known, now: now)
            .filter { !ids.contains($0.sessionId) }
        guard !extra.isEmpty else { return local }
        // Older local rows, killed sessions and subagents may be outside the displayed page.
        let existing = storedConversations(extra.map(\.sessionId), dbPath: dbPath)
        return local + extra.filter { !existing.contains($0.sessionId) }
    }

    private static func localAntigravitySessions(dbPath: String, limit: Int) -> [AgentSessionItem] {
        let limit = max(1, limit)
        switch readDatabase(dbPath: dbPath, query: { readAntigravityRows($0, dbPath: dbPath, limit: limit) }) {
        case .loaded(let items):
            antigravityLock.withLock { antigravityCache[dbPath] = items }
            return items
        case .missingDatabase:
            antigravityLock.withLock { antigravityCache[dbPath] = nil }
            return []
        case .failed(let code, let message):
            antigravityLogger.warning("Antigravity discovery failed (\(code)): \(message, privacy: .public)")
            let cached = antigravityLock.withLock { antigravityCache[dbPath] ?? [] }
            return Array(cached.prefix(limit))
        }
    }

    static func readDatabase<T>(dbPath: String, query: (OpaquePointer) -> DatabaseResult<T>) -> DatabaseResult<T> {
        var info = stat()
        if stat(dbPath, &info) != 0 {
            // A permission error must not invalidate the cache.
            if errno == ENOENT { return .missingDatabase }
            return .failed(code: SQLITE_CANTOPEN, message: "live: cannot stat database")
        }

        // READONLY alone can still create or update the WAL index on a writable volume.
        let uri = URL(fileURLWithPath: dbPath).absoluteString + "?mode=ro&"
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        liveRead: for delay in [0.0, 0.025, 0.060] {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            let result = queryDatabase(path: uri + "readonly_shm=1", flags: flags, stage: "live", query: query)
            guard case .failed(let code, _) = result else { return result }
            switch code {
            case SQLITE_BUSY, SQLITE_LOCKED: continue
            case SQLITE_CANTOPEN, SQLITE_READONLY: break liveRead
            default: return result
            }
        }

        // Immutable reads ignore the WAL. Check again after the query in case a writer restarted.
        func walIsEmpty() -> Bool {
            var wal = stat()
            return stat(dbPath + "-wal", &wal) == 0 ? wal.st_size == 0 : errno == ENOENT
        }
        if walIsEmpty() {
            let result = queryDatabase(path: uri + "immutable=1", flags: flags, stage: "immutable", query: query)
            if case .loaded = result, walIsEmpty() { return result }
        }
        return readSnapshot(dbPath: dbPath, query: query)
    }

    private static func readSnapshot<T>(dbPath: String, query: (OpaquePointer) -> DatabaseResult<T>) -> DatabaseResult<T> {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("OpenScepter-\(UUID().uuidString)", isDirectory: true)
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: directory) }
            let copy = directory.appendingPathComponent("sessions.db").path
            for suffix in ["", "-wal", "-shm"] {
                let source = dbPath + suffix
                var info = stat()
                if !suffix.isEmpty, stat(source, &info) != 0, errno == ENOENT { continue }
                let destination = copy + suffix
                try fm.copyItem(atPath: source, toPath: destination)
                // Never let a copied symlink redirect a writable SQLite handle to the original.
                guard try fm.attributesOfItem(atPath: destination)[.type] as? FileAttributeType == .typeRegular else {
                    return .failed(code: SQLITE_CANTOPEN, message: "snapshot: expected a regular file")
                }
            }
            return queryDatabase(
                path: copy, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX, stage: "snapshot", query: query
            )
        } catch {
            return .failed(code: SQLITE_IOERR, message: "snapshot: copy failed (\((error as NSError).code))")
        }
    }

    private static func queryDatabase<T>(path: String, flags: Int32, stage: String,
                                         query: (OpaquePointer) -> DatabaseResult<T>) -> DatabaseResult<T> {
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(path, &db, flags, nil)
        defer { if let db { sqlite3_close(db) } }
        guard openRC == SQLITE_OK, let db else { return .failed(code: openRC, message: "\(stage): open failed") }
        sqlite3_busy_timeout(db, 400)

        return query(db)
    }

    public static func antigravityConversationState(
        id: String, dbPath: String = defaultAntigravityDBPath
    ) -> AntigravityConversationState? {
        let result: DatabaseResult<AntigravityConversationState?> = readDatabase(dbPath: dbPath) { db in
            let hasDirectory = sqlite3_table_column_metadata(db, nil, "conversation_summaries", "app_data_dir",
                                                            nil, nil, nil, nil, nil) == SQLITE_OK
            let sql = """
            SELECT conversation_id, parent_conversation_id, nesting_depth, status, not_fully_idle, killed,
                   \(hasDirectory ? "app_data_dir" : "''")
            FROM conversation_summaries WHERE conversation_id = ? LIMIT 1;
            """
            var stmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else { return .failed(code: rc, message: "prepare") }
            defer { sqlite3_finalize(stmt) }
            let bind = sqlite3_bind_text(stmt, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard bind == SQLITE_OK else { return .failed(code: bind, message: "bind") }
            let step = sqlite3_step(stmt)
            if step == SQLITE_DONE { return .loaded(nil) }
            guard step == SQLITE_ROW else { return .failed(code: step, message: "step") }
            let conversation = readSQLiteText(stmt, column: 0)
            let directory = readSQLiteText(stmt, column: 6)
            return .loaded(AntigravityConversationState(
                conversationID: conversation, parentConversationID: readSQLiteText(stmt, column: 1),
                nestingDepth: Int(sqlite3_column_int(stmt, 2)), status: readSQLiteText(stmt, column: 3),
                notFullyIdle: Int(sqlite3_column_int(stmt, 4)), killed: Int(sqlite3_column_int(stmt, 5)),
                appDataDir: directory, hasPendingAskQuestion: pendingAntigravityQuestion(
                    directory: directory, conversation: conversation, dbPath: dbPath) != nil
            ))
        }
        if case .loaded(let state) = result { return state }
        return nil
    }

    private static func readAntigravityRows(_ db: OpaquePointer, dbPath: String, limit: Int) -> DatabaseResult<[AgentSessionItem]> {
        func failure(_ code: Int32, _ operation: String) -> DatabaseResult<[AgentSessionItem]> {
            .failed(code: code, message: "\(operation): \(String(cString: sqlite3_errstr(code)))")
        }

        // Older databases do not expose app_data_dir.
        let hasDirectory = sqlite3_table_column_metadata(db, nil, "conversation_summaries", "app_data_dir",
                                                        nil, nil, nil, nil, nil) == SQLITE_OK
        let sql = """
        SELECT conversation_id, title, preview, last_modified_time, workspace_uris, status, not_fully_idle, \(hasDirectory ? "app_data_dir" : "''")
        FROM conversation_summaries
        WHERE parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0
          AND (TRIM(title) != '' OR TRIM(preview) != '')
        ORDER BY last_modified_time DESC
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        let prepareRC = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard prepareRC == SQLITE_OK, let stmt else { return failure(prepareRC, "prepare") }
        defer { sqlite3_finalize(stmt) }

        let bindRC = sqlite3_bind_int64(stmt, 1, Int64(limit))
        guard bindRC == SQLITE_OK else { return failure(bindRC, "bind") }

        var items: [AgentSessionItem] = []
        while true {
            let stepRC = sqlite3_step(stmt)
            if stepRC == SQLITE_DONE { return .loaded(items) }
            guard stepRC == SQLITE_ROW else { return failure(stepRC, "step") }

            let convID = readSQLiteText(stmt, column: 0)
            var title = readSQLiteText(stmt, column: 1).trimmingCharacters(in: .whitespacesAndNewlines)
            var preview = readSQLiteText(stmt, column: 2).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !convID.isEmpty, !title.isEmpty || !preview.isEmpty else { continue }
            if title.isEmpty {
                let summary = collapseWhitespace(preview)
                title = summary.count > 72
                    ? String(summary.prefix(71)).trimmingCharacters(in: .whitespaces) + "…"
                    : summary
            }
            var lastModified = readSQLiteDate(stmt, column: 3)
            let workspaceURIs = readSQLiteText(stmt, column: 4)
            let rawStatus = readSQLiteText(stmt, column: 5)
            let notFullyIdle = sqlite3_column_int(stmt, 6)

            let status: AgentSessionStatus
            if notFullyIdle != 0 || rawStatus == "CASCADE_RUN_STATUS_RUNNING" {
                let directory = readSQLiteText(stmt, column: 7)
                if let question = pendingAntigravityQuestion(directory: directory, conversation: convID, dbPath: dbPath) {
                    status = .waitingForInput
                    preview = question.text
                    lastModified = max(lastModified, question.modified)
                } else {
                    status = .running
                }
            } else {
                status = rawStatus == "CASCADE_RUN_STATUS_IDLE" ? .completed : .idle
            }
            let (wsName, wsPath) = parseWorkspaceInfo(from: workspaceURIs)

            items.append(
                AgentSessionItem(
                    sessionId: convID,
                    platform: .antigravity,
                    title: title,
                    preview: preview,
                    workspaceName: wsName,
                    workspacePath: wsPath,
                    lastModified: lastModified,
                    status: status
                )
            )
        }
    }

    static func pendingAntigravityQuestion(
        directory: String, conversation: String, dbPath: String = defaultAntigravityDBPath
    ) -> (text: String, modified: Date)? {
        typealias Record = [String: Any]
        guard !conversation.isEmpty, ![".", ".."].contains(conversation), !conversation.contains("/") else { return nil }
        // The live database location stays authoritative when SQLite reads a temporary snapshot.
        let defaultRoot = URL(fileURLWithPath: dbPath).deletingLastPathComponent()
        let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
        let expanded = (trimmed as NSString).expandingTildeInPath
        let relativeLog = "brain/\(conversation)/.system_generated/logs/transcript.jsonl"
        let url: URL
        if expanded.isEmpty {
            url = defaultRoot.appendingPathComponent(relativeLog)
        } else if expanded.hasPrefix("/") {
            url = URL(fileURLWithPath: expanded).appendingPathComponent(relativeLog)
        } else {
            let candidate = defaultRoot.deletingLastPathComponent().appendingPathComponent(expanded)
                .appendingPathComponent(relativeLog)
            url = FileManager.default.fileExists(atPath: candidate.path)
                ? candidate : defaultRoot.appendingPathComponent(relativeLog)
        }
        guard let tail = AgentSessionLifecycleEvaluator.TranscriptTail(url: url) else { return nil }
        var pending: (index: Int, text: String)?
        var results = 0
        tail.forEachRecord { row in
            switch row["type"] as? String {
            case "USER_INPUT", "ERROR_MESSAGE": pending = nil
            case "GENERIC": results += 1
            case "PLANNER_RESPONSE":
                pending = nil
                results = 0
                guard let tools = row["tool_calls"] as? [Record],
                      let k = tools.firstIndex(where: { $0["name"] as? String == "ask_question" }) else { return }
                let args = tools[k]["args"] as? Record
                var questions = args?["questions"] as? [Record]
                if let encoded = args?["questions"] as? String {
                    questions = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [Record]
                }
                let text = AgentHookRequest.sanitize(questions?.first?["question"] as? String ?? "")
                pending = (k, text.isEmpty ? "当前需要你的输入或确认，点击卡片即可回到该会话。" : text)
            default: break
            }
        }
        guard let pending, results <= pending.index else { return nil }
        return (pending.text, tail.modified)
    }

    // MARK: - 2. Codex (`~/.codex/session_index.jsonl` + `~/.codex/sessions` `session_meta`)

    public struct CodexSessionMeta: Equatable, Sendable {
        public let sessionId: String
        public let cwd: String
        public let source: String

        public init(sessionId: String, cwd: String, source: String) {
            self.sessionId = sessionId
            self.cwd = cwd
            self.source = source
        }
    }

    public static func discoverCodexSessions(
        indexPath: String = defaultCodexIndexPath,
        sessionsDir: String = defaultCodexSessionsDir,
        limit: Int = 16,
        globalStateDBPath: String = defaultCodexGlobalStateDBPath,
        includeDesktopSidebar: Bool = true,
        now: Date = Date(),
        sidebarScan: (() -> [SidebarRow])? = nil
    ) -> [AgentSessionItem] {
        let content = (try? String(contentsOfFile: indexPath, encoding: .utf8)) ?? ""
        let remote = codexRemoteIndex(dbPath: globalStateDBPath)
        var dedupedByID: [String: (item: AgentSessionItem, order: Int)] = [:]
        var lineOrder = 0

        for rawLine in content.split(whereSeparator: \.isNewline) {
            lineOrder += 1
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let id = obj["id"] as? String, !id.isEmpty,
                  let threadName = (obj["thread_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !threadName.isEmpty else {
                continue
            }

            let updatedAtStr = obj["updated_at"] as? String ?? ""
            let updatedAt = max(parseFlexibleDate(updatedAtStr) ?? Date(timeIntervalSince1970: 0), remote.activity["local"]?[id] ?? .distantPast)
            let cwd = (obj["cwd"] as? String) ?? ""
            let source = (obj["source"] as? String) ?? ""
            let wsName = cwd.isEmpty ? "" : (cwd as NSString).lastPathComponent

            let item = AgentSessionItem(
                sessionId: id,
                platform: .codex,
                title: threadName,
                preview: "",
                workspaceName: wsName,
                workspacePath: cwd,
                source: source,
                lastModified: updatedAt
            )

            if let existing = dedupedByID[id] {
                if updatedAt >= existing.item.lastModified {
                    dedupedByID[id] = (item, lineOrder)
                }
            } else {
                dedupedByID[id] = (item, lineOrder)
            }
        }

        for item in remote.sessions where dedupedByID[item.sessionId] == nil {
            lineOrder += 1
            dedupedByID[item.sessionId] = (item, lineOrder)
        }
        let rows = includeDesktopSidebar ? (sidebarScan?() ?? DesktopSidebar.scan(
            .codex, known: dedupedByID.values.map(\.item), now: now
        )) : []
        let known = dedupedByID.compactMapValues { $0.item.hasKnownTimestamp ? $0.item.lastModified : nil }
        let sidebar = sidebarSessions(rows, platform: .codex, knownTimestamps: known, now: now)
        let visible = Set(sidebar.map(\.sessionId))
        let ranked = dedupedByID.values
            .sorted { lhs, rhs in
                if lhs.item.lastModified != rhs.item.lastModified {
                    return lhs.item.lastModified > rhs.item.lastModified
                }
                return lhs.order > rhs.order
            }
            .map(\.item)
        // Bound each source independently. A busy local index must not hide every
        // remote thread (or vice versa). Keep visible rows even beyond either page.
        let pageSize = max(1, limit)
        var localCount = 0
        var remoteCount = 0
        let topItems = ranked.filter { item in
            if item.isRemote { remoteCount += 1 } else { localCount += 1 }
            return (item.isRemote ? remoteCount : localCount) <= pageSize || visible.contains(item.sessionId)
        }

        // One scan supplies both lifecycle files and any missing index metadata.
        let rollouts = codexRollouts(sessionsDir: sessionsDir, targetIDs: Set(topItems.filter { !$0.isRemote }.map(\.sessionId)))
        var items = topItems.map { item in
            guard let rollout = rollouts[item.sessionId] else { return item }
            let cwd = item.workspacePath.isEmpty ? rollout.meta?.cwd ?? "" : item.workspacePath
            let tail = AgentSessionLifecycleEvaluator.TranscriptTail(url: rollout.url)
            var session = AgentSessionItem(
                sessionId: item.sessionId,
                platform: item.platform,
                title: item.title,
                workspaceName: (cwd as NSString).lastPathComponent,
                workspacePath: cwd,
                source: item.source.isEmpty ? rollout.meta?.source ?? "" : item.source,
                // The index timestamp can stay fixed across multiple turns of a thread.
                lastModified: max(tail?.modified ?? item.lastModified, remote.activity["local"]?[item.sessionId] ?? .distantPast),
                status: tail.map { AgentSessionLifecycleEvaluator.evaluateCodexRollout($0) } ?? .idle
            )
            session.transcriptURL = rollout.url
            return session
        }
        for row in sidebar where !remote.children.contains(row.sessionId) {
            guard let index = items.firstIndex(where: { $0.sessionId == row.sessionId }) else {
                items.append(row)
                continue
            }
            let original = items[index]
            var updated = AgentSessionItem(sessionId: original.sessionId, platform: .codex,
                title: row.title.isEmpty ? original.title : row.title, preview: original.preview,
                workspaceName: original.workspaceName, workspacePath: original.workspacePath,
                source: original.source, lastModified: original.lastModified,
                status: row.isRunning && !original.isWaitingForInput ? .running : original.status,
                windowPID: original.windowPID, isRemote: original.isRemote, remoteHostLabel: original.remoteHostLabel)
            updated.transcriptURL = original.transcriptURL
            items[index] = updated
        }
        return items
    }

    public static func loadCodexSessionMetaMap(
        sessionsDir: String = defaultCodexSessionsDir,
        targetIDs: Set<String>
    ) -> [String: CodexSessionMeta] {
        codexRollouts(sessionsDir: sessionsDir, targetIDs: targetIDs).compactMapValues(\.meta)
    }

    private struct CodexRollout {
        let url: URL
        let meta: CodexSessionMeta?
    }

    private static func codexRollouts(
        sessionsDir: String, targetIDs: Set<String>
    ) -> [String: CodexRollout] {
        let root = URL(fileURLWithPath: sessionsDir, isDirectory: true)
        guard !targetIDs.isEmpty, let files = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]
        ) else { return [:] }

        var result: [String: CodexRollout] = [:]
        for case let url as URL in files where url.pathExtension == "jsonl" {
            let stem = url.deletingPathExtension().lastPathComponent
            guard let match = targetIDs.first(where: { stem == $0 || stem.hasSuffix("-" + $0) }),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            // A large session_meta line may exceed the header budget. Its filename still identifies the tail.
            let meta = parseCodexSessionMetaFirstLine(from: url)
            let id = meta?.sessionId ?? match
            guard targetIDs.contains(id) else { continue }
            result[id] = CodexRollout(url: url, meta: meta)
            if result.count == targetIDs.count { break }
        }
        return result
    }

    public static func parseCodexSessionMetaFirstLine(from url: URL) -> CodexSessionMeta? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 16_384),
              let lineData = data.split(separator: 0x0A, maxSplits: 1).first,
              let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
            return nil
        }

        let payload = (obj["payload"] as? [String: Any]) ?? obj
        let sid = (payload["id"] as? String)
            ?? (payload["session_id"] as? String)
            ?? (obj["id"] as? String)
            ?? ""
        guard !sid.isEmpty else { return nil }

        let cwd = ((payload["cwd"] as? String) ?? (obj["cwd"] as? String) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let source = ((payload["source"] as? String)
            ?? (payload["thread_source"] as? String)
            ?? (obj["source"] as? String)
            ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return CodexSessionMeta(sessionId: sid, cwd: cwd, source: source)
    }

    // MARK: - 3. Claude Code (`~/.claude/projects/<slug>/*.jsonl`)

    public static func discoverClaudeCodeSessions(
        projectsDir: String = defaultClaudeProjectsDir,
        sessionsDir: String = defaultClaudeSessionsDir,
        limit: Int = 12
    ) -> [AgentSessionItem] {
        let fm = FileManager.default
        let rootURL = URL(fileURLWithPath: projectsDir, isDirectory: true)
        guard let slugDirs = try? fm.contentsOfDirectory(
            at: rootURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        struct CandidateFile {
            let fileURL: URL
            let slug: String
            let modDate: Date
        }

        var candidates: [CandidateFile] = []
        for dirURL in slugDirs {
            let slug = dirURL.lastPathComponent
            // Strictly exclude Antigravity bridge mirrors to avoid duplicating Antigravity sessions.
            if slug.localizedCaseInsensitiveContains("-antigravity-bridge") {
                continue
            }
            guard (try? dirURL.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                continue
            }
            guard let files = try? fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for fileURL in files where fileURL.pathExtension == "jsonl" {
                let values = try? fileURL.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                let modDate = values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)
                candidates.append(CandidateFile(fileURL: fileURL, slug: slug, modDate: modDate))
            }
        }

        candidates.sort { $0.modDate > $1.modDate }

        var results: [AgentSessionItem] = []
        let registry = AgentSessionLifecycleEvaluator.loadClaudeSessionRegistry(sessionsDir: sessionsDir)
        let scanBudget = max(limit * 3, 24)
        for candidate in candidates.prefix(scanBudget) {
            if results.count >= limit { break }
            if let item = parseClaudeCodeSessionFile(
                candidate.fileURL, slug: candidate.slug, modDate: candidate.modDate, registry: registry
            ) {
                results.append(item)
            }
        }
        return results
    }

    private static func parseClaudeCodeSessionFile(
        _ url: URL, slug: String, modDate: Date, registry: [String: ClaudeRegistryActivity]
    ) -> AgentSessionItem? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        // Read up to first 128KB (sufficient for summary / initial user message without loading huge transcripts).
        guard let data = try? handle.read(upToCount: 131_072) else { return nil }
        let text = String(decoding: data, as: UTF8.self)

        var summaryTitle: String?
        var firstUserMessage: String?
        var extractedCWD: String?
        var extractedSessionID: String?

        for rawLine in text.split(whereSeparator: \.isNewline).prefix(160) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("{"),
                  let lineData = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
                continue
            }

            if extractedSessionID == nil, let sid = obj["sessionId"] as? String, !sid.isEmpty {
                extractedSessionID = sid
            }
            if extractedCWD == nil, let cwd = obj["cwd"] as? String, !cwd.isEmpty {
                extractedCWD = cwd
            }

            let entryType = obj["type"] as? String ?? ""
            if entryType == "summary",
               let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !summary.isEmpty {
                summaryTitle = collapseWhitespace(summary)
            } else if firstUserMessage == nil && entryType == "user" {
                if let msgText = extractClaudeUserMessage(from: obj) {
                    let cleaned = collapseWhitespace(msgText)
                    if !cleaned.isEmpty && !cleaned.hasPrefix("<local-command") && !cleaned.hasPrefix("<command-name>") {
                        firstUserMessage = cleaned
                    }
                }
            }

            if summaryTitle != nil && extractedCWD != nil {
                break
            }
        }

        guard let rawTitle = summaryTitle ?? firstUserMessage, !rawTitle.isEmpty else {
            return nil
        }

        let title = rawTitle.count > 96 ? String(rawTitle.prefix(96)) + "…" : rawTitle
        let sessionId = extractedSessionID ?? url.deletingPathExtension().lastPathComponent
        let workspacePath = extractedCWD ?? decodeClaudeSlugPath(slug)
        let workspaceName = workspacePath.isEmpty
            ? slug
            : (workspacePath as NSString).lastPathComponent

        var session = AgentSessionItem(
            sessionId: sessionId,
            platform: .claudeCode,
            title: title,
            preview: "",
            workspaceName: workspaceName,
            workspacePath: workspacePath,
            lastModified: modDate,
            status: AgentSessionLifecycleEvaluator.evaluateClaudeTranscript(
                at: url, sessionId: sessionId, registryActivity: registry[sessionId]
            )
        )
        session.transcriptURL = url
        return session
    }

    private static func extractClaudeUserMessage(from obj: [String: Any]) -> String? {
        if let message = obj["message"] as? [String: Any] {
            if let str = message["content"] as? String {
                return str
            }
            if let blocks = message["content"] as? [[String: Any]] {
                for block in blocks {
                    if (block["type"] as? String) == "text",
                       let text = block["text"] as? String,
                       !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return text
                    }
                }
            }
        }
        if let content = obj["content"] as? String {
            return content
        }
        return nil
    }

    private static func decodeClaudeSlugPath(_ slug: String) -> String {
        guard slug.hasPrefix("-") else { return slug }
        return "/" + slug.dropFirst().replacingOccurrences(of: "-", with: "/")
    }

    // MARK: - 4. Cursor Active Workspace Windows

    public static func discoverCursorSessions() -> [AgentSessionItem] {
        let cursorApps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == cursorBundleIdentifier
        }
        guard !cursorApps.isEmpty else { return [] }
        let cursorPIDs = Set(cursorApps.map(\.processIdentifier))

        // Polling Cursor must not query unrelated apps for Accessibility window metadata.
        let windows = discoverDesktopWindows(excludingBundleID: nil, excludingPID: -1, includingPIDs: cursorPIDs)

        let now = Date()
        return windows.map { win in
            let title = win.windowTitle.isEmpty ? "Cursor Workspace" : win.windowTitle
            let parts = title.components(separatedBy: " — ")
            let wsName = parts.last?.trimmingCharacters(in: .whitespacesAndNewlines) ?? title
            return AgentSessionItem(
                sessionId: "win-\(win.windowID)",
                platform: .cursor,
                title: title,
                preview: "打开中的 Cursor 窗口",
                workspaceName: wsName,
                workspacePath: "",
                lastModified: now,
                status: .idle,
                windowPID: win.pid
            )
        }
    }

    // MARK: - 5. Combined Agent Sessions

    public static func discoverAllAgentSessions(
        antigravityDBPath: String = defaultAntigravityDBPath,
        codexIndexPath: String = defaultCodexIndexPath,
        claudeProjectsDir: String = defaultClaudeProjectsDir
    ) -> [AgentSessionItem] {
        var combined: [AgentSessionItem] = []
        combined.append(contentsOf: discoverAntigravitySessions(dbPath: antigravityDBPath, limit: 24))
        combined.append(contentsOf: discoverCodexSessions(indexPath: codexIndexPath, limit: 16))
        combined.append(contentsOf: discoverClaudeCodeSessions(projectsDir: claudeProjectsDir, limit: 12))
        combined.append(contentsOf: discoverCursorSessions())

        return combined.sorted(by: AgentSessionItem.switcherOrder)
    }

    // MARK: - 6. Desktop Application Windows

    public static func discoverDesktopWindows(
        excludingBundleID: String? = Bundle.main.bundleIdentifier,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
    ) -> [DesktopWindowItem] {
        discoverDesktopWindows(excludingBundleID: excludingBundleID, excludingPID: excludingPID, includingPIDs: nil)
    }

    private static func discoverDesktopWindows(
        excludingBundleID: String?, excludingPID: pid_t, includingPIDs: Set<pid_t>?
    ) -> [DesktopWindowItem] {
        guard let infoList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        let runningApps = Dictionary(
            uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0) }
        )
        let ignoredOwners: Set<String> = [
            "Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer", "OpenScepter"
        ]

        // Cache AX window metadata per PID when Accessibility is trusted so we can resolve real
        // window titles even without Screen Recording TCC and reject untitled empty auxiliary windows.
        let axTrusted = AXIsProcessTrusted()
        var axWindowCache: [pid_t: [AXWindowDescriptor]] = [:]

        func axWindows(for pid: pid_t) -> [AXWindowDescriptor] {
            if let cached = axWindowCache[pid] {
                return cached
            }
            let fetched = fetchAXWindowDescriptors(for: pid)
            axWindowCache[pid] = fetched
            return fetched
        }

        var results: [DesktopWindowItem] = []
        var seenKeys = Set<String>()

        for info in infoList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }

            let pidNum = (info[kCGWindowOwnerPID as String] as? Int32) ?? 0
            guard pidNum > 0, pidNum != excludingPID else { continue }
            if let includingPIDs, !includingPIDs.contains(pidNum) { continue }

            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }

            var cgBounds = CGRect.zero
            if let boundsDict = info[kCGWindowBounds as String] as? [String: Any] {
                let x = (boundsDict["X"] as? Double) ?? 0
                let y = (boundsDict["Y"] as? Double) ?? 0
                let w = (boundsDict["Width"] as? Double) ?? 0
                let h = (boundsDict["Height"] as? Double) ?? 0
                guard w >= 140, h >= 140 else { continue }
                cgBounds = CGRect(x: x, y: y, width: w, height: h)
            } else {
                continue
            }

            let app = runningApps[pidNum]
            let bundleID = app?.bundleIdentifier ?? ""
            if bundleID == openScepterBundleIdentifier {
                continue
            }
            if let excludingBundleID, !excludingBundleID.isEmpty, bundleID == excludingBundleID {
                continue
            }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? app?.localizedName ?? ""
            guard !ownerName.isEmpty, !ignoredOwners.contains(ownerName) else { continue }
            if app?.activationPolicy == .prohibited { continue }

            let rawTitle = ((info[kCGWindowName as String] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let windowNum = CGWindowID((info[kCGWindowNumber as String] as? UInt32) ?? 0)

            var resolvedTitle = rawTitle
            var isAuxiliaryUntitled = false

            if resolvedTitle.isEmpty && axTrusted {
                let descriptors = axWindows(for: pidNum)
                if let matchedAX = matchAXWindow(cgWindowID: windowNum, cgBounds: cgBounds, candidates: descriptors) {
                    if !matchedAX.title.isEmpty {
                        resolvedTitle = matchedAX.title
                    } else if matchedAX.subrole != (kAXStandardWindowSubrole as String) {
                        isAuxiliaryUntitled = true
                    }
                } else if !descriptors.isEmpty {
                    // This PID exposes real AX windows, yet this layer-0 CGWindow doesn't correspond to any of them
                    // (typically an invisible helper/auxiliary/overlay surface).
                    isAuxiliaryUntitled = true
                }
            }

            if isAuxiliaryUntitled { continue }
            // Drop untitled windows owned by non-regular (background/accessory) helper processes.
            if resolvedTitle.isEmpty && app?.activationPolicy != .regular {
                continue
            }

            let displayTitle = resolvedTitle.isEmpty ? (app?.localizedName ?? ownerName) : resolvedTitle
            let dedupeKey = "\(pidNum)|\(displayTitle)"
            if seenKeys.contains(dedupeKey) { continue }
            seenKeys.insert(dedupeKey)

            results.append(
                DesktopWindowItem(
                    windowID: windowNum,
                    pid: pidNum,
                    appName: app?.localizedName ?? ownerName,
                    bundleIdentifier: bundleID,
                    windowTitle: displayTitle
                )
            )
        }

        return results
    }

    private struct AXWindowDescriptor {
        let windowID: CGWindowID?
        let title: String
        let subrole: String
        let frame: CGRect
    }

    private static func fetchAXWindowDescriptors(for pid: pid_t) -> [AXWindowDescriptor] {
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            return []
        }

        var descriptors: [AXWindowDescriptor] = []
        for win in axWindows {
            var titleRef: CFTypeRef?
            let title = (AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success
                ? (titleRef as? String) : nil)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            var subroleRef: CFTypeRef?
            let subrole = (AXUIElementCopyAttributeValue(win, kAXSubroleAttribute as CFString, &subroleRef) == .success
                ? (subroleRef as? String) : nil) ?? ""

            var posRef: CFTypeRef?
            var sizeRef: CFTypeRef?
            var point = CGPoint.zero
            var size = CGSize.zero
            if AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
               AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef) == .success,
               let p = posRef, let s = sizeRef {
                // swiftlint:disable force_cast
                _ = AXValueGetValue(p as! AXValue, .cgPoint, &point)
                _ = AXValueGetValue(s as! AXValue, .cgSize, &size)
                // swiftlint:enable force_cast
            }
            guard size.width >= 140, size.height >= 140 else { continue }

            let wid = resolveCGWindowID(for: win)
            descriptors.append(
                AXWindowDescriptor(
                    windowID: wid,
                    title: title,
                    subrole: subrole,
                    frame: CGRect(origin: point, size: size)
                )
            )
        }
        return descriptors
    }

    private static func matchAXWindow(
        cgWindowID: CGWindowID,
        cgBounds: CGRect,
        candidates: [AXWindowDescriptor]
    ) -> AXWindowDescriptor? {
        if cgWindowID != 0, let exactID = candidates.first(where: { $0.windowID == cgWindowID }) {
            return exactID
        }
        return candidates.first { cand in
            abs(cand.frame.origin.x - cgBounds.origin.x) <= 6 &&
            abs(cand.frame.origin.y - cgBounds.origin.y) <= 6 &&
            abs(cand.frame.size.width - cgBounds.size.width) <= 8 &&
            abs(cand.frame.size.height - cgBounds.size.height) <= 8
        }
    }

    /// Dynamically resolves `_AXUIElementGetWindow` via `dlsym` to map an `AXUIElement` window
    /// to its exact `CGWindowID` without linking private symbols directly.
    public static func resolveCGWindowID(for element: AXUIElement) -> CGWindowID? {
        typealias AXGetWindowFunc = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else {
            return nil
        }
        let fn = unsafeBitCast(sym, to: AXGetWindowFunc.self)
        var wid: CGWindowID = 0
        guard fn(element, &wid) == .success, wid != 0 else {
            return nil
        }
        return wid
    }

    // MARK: - Helpers

    static func readSQLiteText(_ stmt: OpaquePointer, column: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, column) else { return "" }
        return String(cString: cStr)
    }

    private static func readSQLiteDate(_ stmt: OpaquePointer, column: Int32) -> Date {
        let colType = sqlite3_column_type(stmt, column)
        if colType == SQLITE_INTEGER || colType == SQLITE_FLOAT {
            let num = sqlite3_column_double(stmt, column)
            if num > 1_000_000_000_000 {
                return Date(timeIntervalSince1970: num / 1000.0)
            }
            return Date(timeIntervalSince1970: num)
        }
        let raw = readSQLiteText(stmt, column: column)
        return parseFlexibleDate(raw) ?? Date(timeIntervalSince1970: 0)
    }

    public static func parseFlexibleDate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Normalize SQLite space-separated timestamp "2026-12-17 07:51:06.629352+00:00" -> ISO8601
        let normalized: String
        if trimmed.count >= 19, trimmed[trimmed.index(trimmed.startIndex, offsetBy: 10)] == " " {
            var chars = Array(trimmed)
            chars[10] = "T"
            normalized = String(chars)
        } else {
            normalized = trimmed
        }

        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: normalized) { return d }

        let isoPlain = ISO8601DateFormatter()
        isoPlain.formatOptions = [.withInternetDateTime]
        if let d = isoPlain.date(from: normalized) { return d }

        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        for fmt in [
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSSXXXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSSXXXXX",
            "yyyy-MM-dd'T'HH:mm:ssXXXXX",
            "yyyy-MM-dd'T'HH:mm:ss.SSSSSS",
            "yyyy-MM-dd'T'HH:mm:ss"
        ] {
            df.dateFormat = fmt
            if let d = df.date(from: normalized) { return d }
        }
        return nil
    }

    public static func parseWorkspaceInfo(from rawURIs: String) -> (name: String, path: String) {
        let trimmed = rawURIs.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return ("", "") }

        var firstURI: String?
        if trimmed.hasPrefix("["),
           let data = trimmed.data(using: .utf8),
           let arr = try? JSONSerialization.jsonObject(with: data) as? [String] {
            firstURI = arr.first(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        } else {
            firstURI = trimmed
                .components(separatedBy: CharacterSet(charactersIn: "\n,"))
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first(where: { !$0.isEmpty })
        }

        guard let uri = firstURI else { return ("", "") }
        let path: String
        if let url = URL(string: uri), url.isFileURL {
            path = url.path
        } else if uri.hasPrefix("file://") {
            path = String(uri.dropFirst("file://".count)).removingPercentEncoding ?? uri
        } else {
            path = uri
        }
        let name = (path as NSString).lastPathComponent
        return (name, path)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
