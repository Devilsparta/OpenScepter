import Cocoa

/// Read only the visible left column. Batch attributes to bound IPC on Electron
/// trees and stop even if an unresponsive application consumes the scan budget.
enum DesktopSidebar {
    private static let maxDepth = 28
    private static let maxNodes = 1400
    private static let attributes = [
        kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXURLAttribute,
        kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXIdentifierAttribute,
        kAXChildrenAttribute
    ] as CFArray

    private struct AXNode {
        let value: Node
        let children: [AXUIElement]

        init?(_ element: AXUIElement) {
            AXUIElementSetMessagingTimeout(element, 0.015)
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &raw) == .success,
                  let values = raw as? [Any], values.count == 9 else { return nil }
            var node = Node(role: values[0] as? String ?? "")
            var point = CGPoint.zero
            var size = CGSize.zero
            if CFGetTypeID(values[1] as CFTypeRef) == AXValueGetTypeID(),
               CFGetTypeID(values[2] as CFTypeRef) == AXValueGetTypeID(),
               AXValueGetValue(values[1] as! AXValue, .cgPoint, &point),
               AXValueGetValue(values[2] as! AXValue, .cgSize, &size), size.width > 0 && size.height > 0 {
                node.frame = CGRect(origin: point, size: size)
            }
            node.url = (values[3] as? URL)?.absoluteString ?? (values[3] as? String) ?? ""
            node.labels = values[4...6].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            node.identifier = values[7] as? String ?? ""
            value = node
            children = values[8] as? [AXUIElement] ?? []
        }
    }

    static func collectRowContent(role: String, labels: [String], into row: inout AgentSessionDiscovery.SidebarRow) {
        if role == "AXProgressIndicator" {
            row.statusHint = "running"
            return
        }
        // Chromium can expose the same content as both a multiline link and separate children.
        for label in labels {
            for line in label.split(whereSeparator: \.isNewline) {
                let token = line.trimmingCharacters(in: .whitespaces)
                guard !token.isEmpty, token != row.urlString, token != row.label, token != row.hostHint else { continue }
                if actions.contains(token.lowercased()) { continue }
                if token.contains("://"), URL(string: token, encodingInvalidCharacters: false)?.scheme != nil { continue }
                if AgentSessionDiscovery.parseSidebarRelativeDate(token) != nil {
                    if row.timeText.isEmpty { row.timeText = token }
                } else if row.label.isEmpty {
                    // "Running" may be the only title, repeated by a child text node.
                    row.label = token
                } else if AgentSessionDiscovery.runningHint(token) {
                    row.statusHint = "running"
                } else if AgentSessionDiscovery.runningHint(row.label), !looksLikeHost(token) {
                    // A status node preceded the actual title.
                    row.statusHint = "running"
                    row.label = token
                } else if row.hostHint.isEmpty {
                    row.hostHint = token
                }
            }
        }
    }

    // Disambiguate a title like "Running" followed by a machine name from a status before a title.
    private static func looksLikeHost(_ token: String) -> Bool {
        (token.contains("-") || token.hasSuffix(".local")) &&
            token.allSatisfy { $0.isLetter || $0.isNumber || "-._…".contains($0) }
    }

    static func shouldPruneAntigravityWebArea(url: String) -> Bool {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host?.lowercased(), !host.isEmpty else { return false }
        return !["127.0.0.1", "localhost", "::1", "[::1]", "antigravity.google.com",
                 "antigravity.static.usercontent.goog"].contains(host)
    }

    // Keep AX references out of the classifier and the cache.
    struct Node {
        let role: String
        var frame: CGRect? = nil
        var url = ""
        var labels: [String] = []
        var identifier = ""
        var children: [Node] = []
    }

    private static let actions: Set<String> = [
        "置顶聊天", "取消置顶聊天", "归档聊天", "pin", "pin chat", "unpin", "unpin chat", "archive", "archive chat"
    ]
    private static let navigation: Set<String> = actions.union([
        "插件", "置顶", "新聊天", "自动化", "设置", "技能", "更多",
        "plugins", "pinned", "new chat", "automations", "settings", "skills", "more"
    ])

    private static func normalized(_ title: String) -> String {
        title.split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping
    }

    private static func syntheticLink(_ title: String) -> String {
        let hash = normalized(title).utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return String(format: "/remote/sidebar-%016llx", hash)
    }

    private struct CodexTitles {
        let byTitle: [String: String]

        init(_ sessions: [AgentSessionItem]) {
            byTitle = Dictionary(sessions.map { (normalized($0.title), $0.sessionId) },
                                 uniquingKeysWith: { $0 == $1 ? $0 : "" })
        }

        // Empty ID denotes an ambiguous title. Don't guess or invent a second identity.
        func match(_ title: String) -> String? {
            if let exact = byTitle[title] { return exact }
            guard title.hasSuffix("…") || title.hasSuffix("...") else { return nil }
            var match: String?
            for (candidate, id) in byTitle where AgentSessionActivator.matchesSidebarTitle(candidate: title, target: candidate) {
                if match != nil { return "" }
                match = id
            }
            return match
        }

        // Resolve after the cache lookup. A missing SQLite summary can return during the grace period.
        func resolve(_ rows: [AgentSessionDiscovery.SidebarRow]) -> [AgentSessionDiscovery.SidebarRow] {
            rows.compactMap { row in
                guard row.urlString.hasPrefix("/remote/sidebar-"), let id = match(row.label) else { return row }
                guard !id.isEmpty else { return nil }
                var matched = row
                matched.urlString = "/threads/" + id
                return matched
            }
        }
    }

    private static func content(of node: Node, link: String) -> (row: AgentSessionDiscovery.SidebarRow, hasAction: Bool) {
        var row = AgentSessionDiscovery.SidebarRow(urlString: link)
        var hasAction = false
        func collect(_ node: Node) {
            collectRowContent(role: node.role, labels: node.labels, into: &row)
            for child in node.children {
                if child.role == "AXButton", child.labels.contains(where: { actions.contains(normalized($0).lowercased()) }) {
                    hasAction = true
                    continue
                }
                collect(child)
            }
        }
        collect(node)
        return (row, hasAction)
    }

    static func extractRows(from window: Node, platform: AgentPlatform, known: [AgentSessionItem] = []) -> [AgentSessionDiscovery.SidebarRow] {
        let titles = CodexTitles(known)
        return titles.resolve(collectRows(from: window, platform: platform, titles: titles))
    }

    private static func collectRows(from window: Node, platform: AgentPlatform, titles: CodexTitles) -> [AgentSessionDiscovery.SidebarRow] {
        guard let frame = window.frame else { return [] }
        let sidebar = column(in: frame)
        var rows: [AgentSessionDiscovery.SidebarRow] = []

        func visit(_ node: Node, inChatHistory: Bool) {
            let history = inChatHistory || (["AXGroup", "AXOutline", "AXList"].contains(node.role)
                && node.labels.contains { ["聊天历史记录", "chat history"].contains(normalized($0).lowercased()) })
            if let box = node.frame, sidebar.contains(CGPoint(x: box.minX + 1, y: box.midY)) {
                var link = node.role == "AXLink" ? node.url : ""
                if platform == .codex, ["AXRow", "AXButton", "AXLink", "AXGroup", "AXStaticText"].contains(node.role) {
                    if node.role == "AXButton", !node.url.isEmpty, AgentSessionDiscovery.sidebarID(node.url, platform: .codex) != nil {
                        link = node.url
                    }
                    if link.isEmpty, !node.identifier.isEmpty,
                       let range = node.identifier.range(of: "[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", options: .regularExpression) {
                        link = "/threads/" + node.identifier[range]
                    }
                    if node.role == "AXButton" {
                        let candidate = content(of: node, link: link)
                        var row = candidate.row
                        row.label = normalized(row.label)
                        guard !row.label.isEmpty, !navigation.contains(row.label.lowercased()) else { return }
                        if link.isEmpty {
                            guard history || candidate.hasAction, box.minX - frame.minX < 48, (150...440).contains(box.width) else { return }
                            row.urlString = syntheticLink(row.label)
                        }
                        rows.append(row)
                        return
                    }
                    if link.isEmpty, let label = node.labels.first,
                       let id = titles.match(normalized(label)), !id.isEmpty {
                        link = "/threads/" + id
                    }
                }
                if !link.isEmpty, AgentSessionDiscovery.sidebarID(link, platform: platform) != nil {
                    rows.append(content(of: node, link: link).row)
                    return
                }
            }
            for child in node.children { visit(child, inChatHistory: history) }
        }
        visit(window, inChatHistory: false)
        return rows
    }

    final class RowCache: @unchecked Sendable {
        typealias Row = AgentSessionDiscovery.SidebarRow
        private let lock = NSLock()
        private var entries: [AgentPlatform: (pid: pid_t, date: Date, rows: [Row])] = [:]

        func reset() {
            lock.withLock { entries.removeAll() }
        }

        func resolve(_ rows: [Row], platform: AgentPlatform, pid: pid_t?, trusted: Bool,
                     complete: Bool, now: Date) -> [Row] {
            lock.withLock {
                guard trusted, let pid else {
                    if !trusted { entries.removeAll() } else { entries[platform] = nil }
                    return []
                }
                if complete && rows.contains(where: { !$0.label.isEmpty }) {
                    entries[platform] = (pid, now, rows)
                    return rows
                }
                // Never renew a snapshot on a miss, even if some rows were visible.
                guard let last = entries[platform], last.pid == pid,
                      (0...15).contains(now.timeIntervalSince(last.date)) else {
                    entries[platform] = nil
                    return rows
                }
                return last.rows
            }
        }
    }

    private static let cache = RowCache()

    private static func column(in frame: CGRect) -> CGRect {
        CGRect(x: frame.minX, y: frame.minY, width: min(460, frame.width * 0.48), height: frame.height)
    }

    static func scan(_ platform: AgentPlatform, known: [AgentSessionItem] = [], now: Date = Date()) -> [AgentSessionDiscovery.SidebarRow] {
        let bundle = platform == .codex ? "com.openai.codex" : "com.google.antigravity"
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first { !$0.isTerminated }
        var rows: [AgentSessionDiscovery.SidebarRow] = []
        let titles = CodexTitles(known)
        var complete = true
        func result() -> [AgentSessionDiscovery.SidebarRow] {
            let pid = app?.isTerminated == false ? app?.processIdentifier : nil
            let snapshot = cache.resolve(rows, platform: platform, pid: pid, trusted: AXIsProcessTrusted(),
                                         complete: complete, now: now)
            return platform == .codex ? titles.resolve(snapshot) : snapshot
        }
        guard AXIsProcessTrusted(), let app else { return result() }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.015)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return result() }
        let deadline = ContinuousClock.now + .milliseconds(180)
        var visited = 0
        func snapshot(_ raw: AXNode, column: CGRect, depth: Int) -> Node? {
            var node = raw.value
            if platform == .antigravity, node.role == "AXWebArea", shouldPruneAntigravityWebArea(url: node.url) {
                return nil
            }
            visited += 1
            if let box = node.frame, !column.intersects(box) { return nil }
            if ["AXDialog", "AXSheet", "AXTextArea", "AXTextField", "AXMenuBar"].contains(node.role) { return nil }
            if raw.children.count > 160 { complete = false }
            for child in raw.children.prefix(160) {
                guard depth < maxDepth, visited < maxNodes, ContinuousClock.now < deadline else {
                    complete = false
                    break
                }
                guard let next = AXNode(child) else { complete = false; continue }
                if let visible = snapshot(next, column: column, depth: depth + 1) { node.children.append(visible) }
            }
            return node
        }
        for window in windows.prefix(3) {
            guard visited < maxNodes, ContinuousClock.now < deadline else { complete = false; break }
            guard let root = AXNode(window), let frame = root.value.frame else { complete = false; continue }
            if let tree = snapshot(root, column: column(in: frame), depth: 0) {
                rows += collectRows(from: tree, platform: platform, titles: titles)
            }
        }
        return result()
    }
}
