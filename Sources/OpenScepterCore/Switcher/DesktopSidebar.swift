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

    private struct Node {
        let role: String
        let frame: CGRect?
        let url: String
        let labels: [String]
        let identifier: String
        let children: [AXUIElement]

        init?(_ element: AXUIElement) {
            AXUIElementSetMessagingTimeout(element, 0.015)
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, attributes, [], &raw) == .success,
                  let values = raw as? [Any], values.count == 9 else { return nil }
            role = values[0] as? String ?? ""
            var point = CGPoint.zero
            var size = CGSize.zero
            if CFGetTypeID(values[1] as CFTypeRef) == AXValueGetTypeID(),
               CFGetTypeID(values[2] as CFTypeRef) == AXValueGetTypeID(),
               AXValueGetValue(values[1] as! AXValue, .cgPoint, &point),
               AXValueGetValue(values[2] as! AXValue, .cgSize, &size), size.width > 0 && size.height > 0 {
                frame = CGRect(origin: point, size: size)
            } else { frame = nil }
            url = (values[3] as? URL)?.absoluteString ?? (values[3] as? String) ?? ""
            labels = values[4...6].compactMap { ($0 as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            identifier = values[7] as? String ?? ""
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

    static func scan(_ platform: AgentPlatform, known: [AgentSessionItem] = []) -> [AgentSessionDiscovery.SidebarRow] {
        let bundle = platform == .codex ? "com.openai.codex" : "com.google.antigravity"
        guard AXIsProcessTrusted(), let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
            .first(where: { !$0.isTerminated }) else { return [] }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.015)
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &raw) == .success,
              let windows = raw as? [AXUIElement] else { return [] }
        let byTitle = Dictionary(known.map { ($0.title, $0.sessionId) }, uniquingKeysWith: { _, _ in "" })
        var rows: [AgentSessionDiscovery.SidebarRow] = []
        let deadline = ContinuousClock.now + .milliseconds(180)
        var visited = 0
        for window in windows.prefix(3) {
            guard let root = Node(window), let frame = root.frame else { continue }
            let column = CGRect(x: frame.minX, y: frame.minY, width: min(460, frame.width * 0.48), height: frame.height)
            func visit(_ node: Node, depth: Int, row: Int?) {
                guard depth <= maxDepth, visited < maxNodes, ContinuousClock.now < deadline else { return }
                if let box = node.frame, !column.intersects(box) { return }
                if ["AXDialog", "AXSheet", "AXTextArea", "AXTextField", "AXMenuBar"].contains(node.role) { return }
                var index = row
                if row == nil, let box = node.frame, column.contains(CGPoint(x: box.minX + 1, y: box.midY)) {
                    var link = node.role == "AXLink" ? node.url : ""
                    if platform == .codex && link.isEmpty && ["AXRow", "AXButton", "AXLink", "AXGroup", "AXStaticText"].contains(node.role) {
                        if let range = node.identifier.range(of: "[a-fA-F0-9]{8}(-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", options: .regularExpression) {
                            link = "/threads/" + node.identifier[range]
                        } else if let title = node.labels.first, let id = byTitle[title], !id.isEmpty {
                            link = "/threads/" + id
                        }
                    }
                    if !link.isEmpty, AgentSessionDiscovery.sidebarID(link, platform: platform) != nil {
                        index = rows.count
                        rows.append(.init(urlString: link))
                    }
                }
                if let index {
                    collectRowContent(role: node.role, labels: node.labels, into: &rows[index])
                }
                for child in node.children.prefix(160) {
                    guard visited < maxNodes, ContinuousClock.now < deadline else { break }
                    visited += 1
                    if let next = Node(child) { visit(next, depth: depth + 1, row: index) }
                }
            }
            visit(root, depth: 0, row: nil)
        }
        return rows
    }
}
