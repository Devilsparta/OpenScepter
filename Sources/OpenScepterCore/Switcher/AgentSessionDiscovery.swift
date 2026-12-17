import Cocoa
import CoreGraphics
import Foundation
import SQLite3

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

public struct AgentSessionItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let sessionId: String
    public let platform: AgentPlatform
    public let title: String
    public let preview: String
    public let workspaceName: String
    public let workspacePath: String
    public let lastModified: Date
    public let isRunning: Bool
    public let windowPID: pid_t?

    public init(
        sessionId: String,
        platform: AgentPlatform,
        title: String,
        preview: String = "",
        workspaceName: String = "",
        workspacePath: String = "",
        lastModified: Date = Date(),
        isRunning: Bool = false,
        windowPID: pid_t? = nil
    ) {
        self.id = "\(platform.rawValue):\(sessionId)"
        self.sessionId = sessionId
        self.platform = platform
        self.title = title
        self.preview = preview
        self.workspaceName = workspaceName
        self.workspacePath = workspacePath
        self.lastModified = lastModified
        self.isRunning = isRunning
        self.windowPID = windowPID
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
    public static let defaultCodexIndexPath: String =
        (NSHomeDirectory() as NSString).appendingPathComponent(".codex/session_index.jsonl")
    public static let defaultClaudeProjectsDir: String =
        (NSHomeDirectory() as NSString).appendingPathComponent(".claude/projects")
    public static let cursorBundleIdentifier = "com.todesktop.230313mzl4w4u92"

    // MARK: - 1. Antigravity (Native Read-Only SQLite3)

    /// Queries `~/.gemini/antigravity/conversation_summaries.db` in strict read-only mode
    /// (`SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX` + `150ms` busy timeout).
    public static func discoverAntigravitySessions(
        dbPath: String = defaultAntigravityDBPath,
        limit: Int = 24
    ) -> [AgentSessionItem] {
        guard FileManager.default.isReadableFile(atPath: dbPath) else {
            return []
        }

        var db: OpaquePointer?
        let openFlags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, openFlags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return []
        }
        defer { sqlite3_close(db) }

        sqlite3_busy_timeout(db, 150)

        let sql = """
        SELECT conversation_id, title, preview, last_modified_time, workspace_uris, status, not_fully_idle
        FROM conversation_summaries
        WHERE parent_conversation_id = '' AND nesting_depth = 0 AND killed = 0 AND title != ''
        ORDER BY last_modified_time DESC
        LIMIT ?;
        """

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_int(stmt, 1, Int32(max(1, limit)))

        var items: [AgentSessionItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let convID = readSQLiteText(stmt, column: 0)
            let title = readSQLiteText(stmt, column: 1).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !convID.isEmpty, !title.isEmpty else { continue }

            let preview = readSQLiteText(stmt, column: 2).trimmingCharacters(in: .whitespacesAndNewlines)
            let lastModified = readSQLiteDate(stmt, column: 3)
            let workspaceURIs = readSQLiteText(stmt, column: 4)
            let status = readSQLiteText(stmt, column: 5)
            let notFullyIdle = sqlite3_column_int(stmt, 6)

            let isRunning = (notFullyIdle != 0) || (status == "CASCADE_RUN_STATUS_RUNNING")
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
                    isRunning: isRunning
                )
            )
        }
        return items
    }

    // MARK: - 2. Codex (`~/.codex/session_index.jsonl`)

    public static func discoverCodexSessions(
        indexPath: String = defaultCodexIndexPath,
        limit: Int = 16
    ) -> [AgentSessionItem] {
        guard let content = try? String(contentsOfFile: indexPath, encoding: .utf8) else {
            return []
        }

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
            let updatedAt = parseFlexibleDate(updatedAtStr) ?? Date(timeIntervalSince1970: 0)
            let cwd = (obj["cwd"] as? String) ?? ""
            let wsName = cwd.isEmpty ? "" : (cwd as NSString).lastPathComponent

            let item = AgentSessionItem(
                sessionId: id,
                platform: .codex,
                title: threadName,
                preview: "",
                workspaceName: wsName,
                workspacePath: cwd,
                lastModified: updatedAt,
                isRunning: false
            )

            if let existing = dedupedByID[id] {
                if updatedAt >= existing.item.lastModified {
                    dedupedByID[id] = (item, lineOrder)
                }
            } else {
                dedupedByID[id] = (item, lineOrder)
            }
        }

        return dedupedByID.values
            .sorted { lhs, rhs in
                if lhs.item.lastModified != rhs.item.lastModified {
                    return lhs.item.lastModified > rhs.item.lastModified
                }
                return lhs.order > rhs.order
            }
            .prefix(max(1, limit))
            .map(\.item)
    }

    // MARK: - 3. Claude Code (`~/.claude/projects/<slug>/*.jsonl`)

    public static func discoverClaudeCodeSessions(
        projectsDir: String = defaultClaudeProjectsDir,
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
        let scanBudget = max(limit * 3, 24)
        for candidate in candidates.prefix(scanBudget) {
            if results.count >= limit { break }
            if let item = parseClaudeCodeSessionFile(candidate.fileURL, slug: candidate.slug, modDate: candidate.modDate) {
                results.append(item)
            }
        }
        return results
    }

    private static func parseClaudeCodeSessionFile(_ url: URL, slug: String, modDate: Date) -> AgentSessionItem? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        // Read up to first 128KB (sufficient for summary / initial user message without loading huge transcripts).
        guard let data = try? handle.read(upToCount: 131_072),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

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

        return AgentSessionItem(
            sessionId: sessionId,
            platform: .claudeCode,
            title: title,
            preview: "",
            workspaceName: workspaceName,
            workspacePath: workspacePath,
            lastModified: modDate,
            isRunning: false
        )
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

        let windows = discoverDesktopWindows(excludingBundleID: nil, excludingPID: -1)
            .filter { cursorPIDs.contains($0.pid) }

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
                isRunning: false,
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

        return combined.sorted { lhs, rhs in
            if lhs.isRunning != rhs.isRunning {
                return lhs.isRunning && !rhs.isRunning
            }
            return lhs.lastModified > rhs.lastModified
        }
    }

    // MARK: - 6. Desktop Application Windows

    public static func discoverDesktopWindows(
        excludingBundleID: String? = Bundle.main.bundleIdentifier,
        excludingPID: pid_t = ProcessInfo.processInfo.processIdentifier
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
        let ignoredOwners: Set<String> = ["Window Server", "Dock", "Control Center", "Notification Center", "SystemUIServer"]

        var results: [DesktopWindowItem] = []
        var seenKeys = Set<String>()

        for info in infoList {
            let layer = (info[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }

            let pidNum = (info[kCGWindowOwnerPID as String] as? Int32) ?? 0
            guard pidNum > 0, pidNum != excludingPID else { continue }

            let alpha = (info[kCGWindowAlpha as String] as? Double) ?? 1.0
            guard alpha > 0.01 else { continue }

            if let boundsDict = info[kCGWindowBounds as String] as? [String: Any] {
                let w = (boundsDict["Width"] as? Double) ?? 0
                let h = (boundsDict["Height"] as? Double) ?? 0
                guard w >= 80, h >= 60 else { continue }
            }

            let app = runningApps[pidNum]
            let bundleID = app?.bundleIdentifier ?? ""
            if let excludingBundleID, !excludingBundleID.isEmpty, bundleID == excludingBundleID {
                continue
            }

            let ownerName = (info[kCGWindowOwnerName as String] as? String) ?? app?.localizedName ?? ""
            guard !ownerName.isEmpty, !ignoredOwners.contains(ownerName) else { continue }
            if app?.activationPolicy == .prohibited { continue }

            let rawTitle = ((info[kCGWindowName as String] as? String) ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let windowNum = CGWindowID((info[kCGWindowNumber as String] as? UInt32) ?? 0)
            let displayTitle = rawTitle.isEmpty ? ownerName : rawTitle

            // Avoid duplicate blank/overlay windows from the same process with identical title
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

    // MARK: - Helpers

    private static func readSQLiteText(_ stmt: OpaquePointer, column: Int32) -> String {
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
