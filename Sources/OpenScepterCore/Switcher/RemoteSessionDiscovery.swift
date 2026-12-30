import Foundation
import SQLite3

extension AgentSessionDiscovery {
    public typealias SidebarRow = (urlString: String, label: String, statusHint: String)

    static func runningHint(_ hint: String) -> Bool {
        ["running", "working", "in progress", "processing", "运行中", "进行中", "处理中", "正在运行"]
            .contains(hint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    static func sidebarID(_ link: String, platform: AgentPlatform) -> String? {
        guard let url = URLComponents(string: link) else { return nil }
        let parts = url.path.split(separator: "/")
        guard let last = parts.last, last != ".", last != ".." else { return nil }
        let id = String(last)
        switch platform {
        case .antigravity:
            guard AgentSessionActivator.matchesAntigravityConversationURL(link, sessionID: id) else { return nil }
        case .codex:
            let route = parts.dropLast().last.map(String.init) ?? url.host ?? ""
            guard ["threads", "thread", "local", "remote", "c", "t"].contains(route)
                    || UUID(uuidString: id) != nil else { return nil }
        default: return nil
        }
        return id
    }

    public static func sidebarSessions(_ rows: [SidebarRow], platform: AgentPlatform) -> [AgentSessionItem] {
        var seen = Set<String>()
        return rows.enumerated().compactMap { index, row in
            let label = row.label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard let id = sidebarID(row.urlString, platform: platform), !label.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let remote = platform == .antigravity || !row.urlString.contains("/local/")
            return AgentSessionItem(sessionId: id, platform: platform, title: label,
                source: remote ? "remote-sidebar" : "desktop-sidebar",
                // Preserve sidebar order without claiming a real modification time.
                lastModified: Date(timeIntervalSince1970: Double(rows.count - index)),
                isRunning: runningHint(row.statusHint),
                isRemote: remote, remoteHostLabel: remote ? "远端" : "")
        }
    }

    static func storedConversations(_ ids: [String], dbPath: String) -> Set<String> {
        let result: DatabaseResult<Set<String>> = readDatabase(dbPath: dbPath) { db in
            var stmt: OpaquePointer?
            let sql = "SELECT 1 FROM conversation_summaries WHERE conversation_id = ? LIMIT 1"
            let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else { return .failed(code: rc, message: "prepare") }
            defer { sqlite3_finalize(stmt) }
            var found = Set<String>()
            for id in ids {
                sqlite3_reset(stmt)
                let bind = sqlite3_bind_text(stmt, 1, id, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                guard bind == SQLITE_OK else { return .failed(code: bind, message: "bind") }
                let step = sqlite3_step(stmt)
                if step == SQLITE_ROW { found.insert(id) }
                else if step != SQLITE_DONE { return .failed(code: step, message: "step") }
            }
            return .loaded(found)
        }
        if case .loaded(let found) = result { return found }
        return []
    }

    struct CodexRemoteIndex {
        var activity: [String: [String: Date]] = [:]
        var sessions: [AgentSessionItem] = []
        var children = Set<String>()
    }

    static func codexRemoteIndex(dbPath: String) -> CodexRemoteIndex {
        let result: DatabaseResult<[(String, String)]> = readDatabase(dbPath: dbPath) { db in
            let sql = """
            SELECT key, value FROM settings WHERE key LIKE 'remote-thread-summaries-v3:%'
            OR key IN ('thread-user-activity-times-v1','remote-projects',
                       'codex-managed-remote-connections','environment-catalog-cache-v2')
            ORDER BY key = 'remote-projects'
            """
            var stmt: OpaquePointer?
            let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
            guard rc == SQLITE_OK, let stmt else { return .failed(code: rc, message: "prepare") }
            defer { sqlite3_finalize(stmt) }
            var rows: [(String, String)] = []
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { return .loaded(rows) }
                guard step == SQLITE_ROW else { return .failed(code: step, message: "step") }
                rows.append((readSQLiteText(stmt, column: 0), readSQLiteText(stmt, column: 1)))
            }
        }
        guard case .loaded(let rows) = result else { return CodexRemoteIndex() }
        typealias Object = [String: Any]
        var index = CodexRemoteIndex()
        var labels = [String: String]()
        var threads: [(String, Object)] = []
        func text(_ raw: Any?) -> String {
            (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        func date(_ value: Any?) -> Date? {
            guard let number = (value as? NSNumber)?.doubleValue ?? Double(text(value)),
                  number.isFinite, number > 0, number < 1e15 else { return nil }
            return Date(timeIntervalSince1970: number > 1_000_000_000_000 ? number / 1000 : number)
        }
        func collect(_ value: Any, key: String = "", depth: Int = 0) {
            guard depth < 6 else { return }
            if let array = value as? [Any] {
                for entry in array { collect(entry, key: key, depth: depth + 1) }
            } else if let object = value as? Object {
                let host = ["hostId", "host_id", "environmentId", "id"].map { text(object[$0]) }.first { !$0.isEmpty } ?? key
                let names = ["hostLabel", "hostName", "displayName", "display_name", "projectName", "label", "name", "title"]
                if let name = names.map({ text(object[$0]) }).first(where: { !$0.isEmpty }), !host.isEmpty {
                    labels[host] = name
                }
                for (field, entry) in object {
                    if entry is Object || entry is [Any] {
                        collect(entry, key: field, depth: depth + 1)
                    } else if depth == 0, let label = entry as? String, !label.isEmpty {
                        labels[field] = label
                    }
                }
            }
        }
        for (key, raw) in rows {
            guard let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) else { continue }
            if key.hasPrefix("remote-thread-summaries-v3:") {
                let host = String(key.dropFirst("remote-thread-summaries-v3:".count))
                for case let row as Object in json as? [Any] ?? [] { threads.append((host, row)) }
            } else if key == "thread-user-activity-times-v1" {
                for (tuple, time) in json as? Object ?? [:] {
                    guard let pair = try? JSONDecoder().decode([String].self, from: Data(tuple.utf8)),
                          pair.count == 2, let activity = date(time) else { continue }
                    index.activity[pair[0], default: [:]][pair[1]] = activity
                }
            } else {
                collect(json)
            }
        }
        var unique = [String: AgentSessionItem]()
        for (fallbackHost, row) in threads {
            let id = text(row["conversationId"])
            guard !id.isEmpty else { continue }
            guard text(row["parentThreadId"]).isEmpty else { index.children.insert(id); continue }
            let host = text(row["hostId"]).isEmpty ? fallbackHost : text(row["hostId"])
            let cwd = text(row["cwd"])
            let title = text(row["title"])
            let timestamp = date(row["updatedAt"]) ?? date(row["createdAt"]) ?? Date(timeIntervalSince1970: 0)
            let modified = max(timestamp, index.activity[host]?[id] ?? .distantPast)
            if let previous = unique[id], previous.lastModified >= modified { continue }
            let shortHost = host.split(separator: ":").last.map(String.init) ?? host
            unique[id] = AgentSessionItem(sessionId: id, platform: .codex, title: title.isEmpty ? "Codex" : title,
                workspaceName: (cwd as NSString).lastPathComponent, workspacePath: cwd, source: "remote:\(host)",
                lastModified: modified, isRemote: true, remoteHostLabel: labels[host] ?? labels[shortHost] ?? "远端")
        }
        index.sessions = unique.values.sorted { $0.sessionId < $1.sessionId }
        return index
    }
}
