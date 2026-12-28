import AppKit
import ApplicationServices

/// The scan is read-only. AX handles never enter a notice or leave this monitor.
public final class NativeAgentPromptMonitor: @unchecked Sendable {
    public struct Snapshot: Sendable {
        public let notices: [AgentCompletionNotice]
        /// Accessibility coordinates (origin at the top left of the primary display).
        public let protectedFrames: [CGRect]

        // Prune suppression only after the corresponding native card leaves the screen.
        public func changes(queued: [AgentCompletionNotice], dismissed: inout Set<String>)
            -> (remove: Set<String>, add: [AgentCompletionNotice]) {
            let visible = Set(notices.map(\.id))
            let mirrored = Set(notices.map(\.session.id))
            dismissed.formIntersection(visible)
            let changed = Set(queued.compactMap { item in
                notices.contains { $0.id == item.id && $0.kind != item.kind } ? item.id : nil
            })
            let remove = queued.filter {
                if $0.id.hasPrefix("native:") { return !visible.contains($0.id) || changed.contains($0.id) }
                return $0.kind == .waitingForInput && !$0.isTestNotice && mirrored.contains($0.session.id)
            }
            let existing = Set(queued.map(\.id)).subtracting(changed)
            let add = notices.filter { !existing.contains($0.id) && !dismissed.contains($0.id) }
            return (Set(remove.map(\.id)), add)
        }
    }

    struct Node {
        let role: String
        var parent: Int? = nil
        var frame: CGRect = .zero
        var label = ""
        var enabled = false
    }

    struct Pair: Equatable {
        let container: Int
        let approve: Int
        let deny: Int
        let question: Bool
        let actionable: Bool
        let text: String
    }

    private struct Target {
        let pid: pid_t
        let window: AXUIElement
        let group: AXUIElement
        let approve: AXUIElement
        let deny: AXUIElement
        let title: String
        let pair: Pair
        let positive: String
        let negative: String
    }

    private let lock = NSLock()
    private var targets = [String: Target]()
    private static let hosts: [String: AgentPlatform] = [
        "com.google.antigravity": .antigravity, "com.openai.codex": .codex, "com.openai.chat": .codex,
        "com.todesktop.230313mzl4w4u92": .cursor, "com.anthropic.claudefordesktop": .claudeCode
    ]
    private static let containers: Set<String> = [
        "AXGroup", "AXGenericElement", "AXSection", "AXToolbar", "AXSplitGroup", "AXLayoutArea", "AXDialog", "AXSheet"
    ]
    private static let positive: Set<String> = [
        "allow", "allow once", "allow for this session", "always allow", "approve", "run", "run command",
        "accept", "execute", "confirm", "trust", "yes", "proceed", "允许", "允许一次", "本次会话允许", "始终允许",
        "允许执行", "批准", "同意", "运行", "运行命令", "执行", "接受", "确认", "继续执行"
    ]
    private static let negative: Set<String> = [
        "deny", "reject", "cancel", "decline", "block", "abort", "skip", "no", "拒绝", "取消", "阻止",
        "中止", "跳过", "不运行", "不允许"
    ]

    public init() {}

    public static func normalizeButtonLabel(_ raw: String) -> String {
        let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "⌘⌥⌃⇧⏎↵⎋"))
        return raw.lowercased().trimmingCharacters(in: trim)
            .replacingOccurrences(of: #"\([^()]{1,32}\)$|（[^（）]{1,32}）$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: trim)
    }

    private static func priority(_ label: String) -> Int {
        switch label {
        case "allow once", "允许一次": 0
        case "allow for this session", "本次会话允许": 2
        case "always allow", "始终允许": 3
        default: 1
        }
    }

    static func pairs(in nodes: [Node]) -> [Pair] {
        var controls = [Int: [Int]]()
        var words = [Int: [String]]()
        var labels = [Int: String]()
        func ancestors(_ index: Int) -> [Int] {
            var result = [Int]()
            var child = index
            while let parent = nodes[child].parent, parent < child, nodes.indices.contains(parent), result.count < 36 {
                let node = nodes[parent]
                guard containers.contains(node.role) else { break }
                if node.frame.height > 520 { break }
                if !node.frame.isEmpty { result.append(parent) }
                child = parent
            }
            return result
        }
        for (index, node) in nodes.enumerated() where !node.label.isEmpty {
            if node.role == "AXButton" {
                let value = normalizeButtonLabel(node.label)
                // Questions may require an option to be selected before Submit is enabled.
                guard node.enabled || ["submit", "提交"].contains(value) else { continue }
                guard positive.contains(value) || negative.contains(value) || ["submit", "提交"].contains(value) else { continue }
                labels[index] = value
                for group in ancestors(index) { controls[group, default: []].append(index) }
            } else if node.role == "AXStaticText" {
                for group in ancestors(index) where (words[group]?.count ?? 0) < 12 {
                    words[group, default: []].append(node.label)
                }
            }
        }
        var results = [Pair]()
        var covered = Set<Int>()
        for index in controls.keys.sorted(by: >) where !covered.contains(index) {
            guard let buttons = controls[index] else { continue }
            let candidates = buttons.filter { positive.contains(labels[$0] ?? "") }
            let allow = candidates.min { priority(labels[$0] ?? "") < priority(labels[$1] ?? "") }
            let submit = buttons.first { ["submit", "提交"].contains(labels[$0] ?? "") }
            guard let yes = allow ?? submit,
                  let no = buttons.first(where: {
                      let text = labels[$0] ?? ""
                      return allow == nil ? ["skip", "跳过"].contains(text) : negative.contains(text)
                  }) else { continue }
            let parents = ancestors(index)
            covered.formUnion(parents)
            // Electron often wraps only the button row. Include its nearest local description.
            let region = ([index] + parents).first { words[$0] != nil && controls[$0] == buttons } ?? index
            let text = words[region]?.joined(separator: " ") ?? nodes[region].label
            results.append(Pair(container: region, approve: yes, deny: no, question: allow == nil,
                                actionable: nodes[yes].enabled, text: text))
        }
        return results
    }

    static func match(platform: AgentPlatform, title: String, sessions: [AgentSessionItem]) -> AgentSessionItem? {
        let candidates = sessions.filter { $0.platform == platform }
        let byTitle = candidates.filter {
            guard !$0.title.isEmpty else { return false }
            if platform == .antigravity {
                return AgentSessionActivator.windowDisplaysAntigravityConversation(windowTitle: title, targetTitle: $0.title)
            }
            return title.localizedCaseInsensitiveContains($0.title)
        }
        if let exact = byTitle.first(where: { $0.title == title }) { return exact }
        if byTitle.count == 1 { return byTitle[0] }
        guard platform != .antigravity else { return nil }
        let workspace = (byTitle.isEmpty ? candidates : byTitle).filter {
            !$0.workspaceName.isEmpty && title.localizedCaseInsensitiveContains($0.workspaceName)
        }
        return workspace.count == 1 ? workspace[0] : nil
    }

    public func clear() { lock.withLock { targets.removeAll() } }

    public func scan(knownSessions: [AgentSessionItem]) -> Snapshot {
        var found = [String: Target]()
        var notices = [AgentCompletionNotice]()
        var frames = [CGRect]()
        if AXIsProcessTrusted(), let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for app in NSWorkspace.shared.runningApplications where !app.isHidden && !app.isTerminated {
                guard !Task.isCancelled, let bundle = app.bundleIdentifier?.lowercased(),
                      let platform = Self.hosts[bundle] else { continue }
                let pid = app.processIdentifier
                let visible = list.compactMap { row -> CGRect? in
                    guard row[kCGWindowOwnerPID as String] as? Int32 == pid,
                          (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                          let rect = row[kCGWindowBounds as String] as? [String: Any] else { return nil }
                    return CGRect(dictionaryRepresentation: rect as CFDictionary)
                }
                guard !visible.isEmpty else { continue }
                let root = AXUIElementCreateApplication(pid)
                for window in Self.children(root, key: kAXWindowsAttribute, limit: 32) {
                    guard let first = Self.read(window, parent: nil),
                          visible.contains(where: { abs($0.minX - first.frame.minX) < 5 && abs($0.minY - first.frame.minY) < 5 })
                    else { continue }
                    let (nodes, handles) = Self.tree(window, first: first)
                    for pair in Self.pairs(in: nodes) {
                        let group = handles[pair.container]
                        let positive = Self.normalizeButtonLabel(nodes[pair.approve].label)
                        let negative = Self.normalizeButtonLabel(nodes[pair.deny].label)
                        var fingerprint = Hasher()
                        fingerprint.combine(CFHash(window))
                        fingerprint.combine(CFHash(group))
                        fingerprint.combine(CFHash(handles[pair.approve]))
                        fingerprint.combine(CFHash(handles[pair.deny]))
                        fingerprint.combine(first.label)
                        fingerprint.combine(pair.text)
                        fingerprint.combine(positive)
                        fingerprint.combine(negative)
                        let prefix = pair.question ? "native:question:" : "native:approval:"
                        let id = "\(prefix)\(pid):\(fingerprint.finalize())"
                        let session = Self.match(platform: platform, title: first.label, sessions: knownSessions)
                            ?? AgentSessionItem(sessionId: id, platform: platform,
                                title: first.label.isEmpty ? platform.displayName : AgentHookRequest.sanitize(first.label),
                                status: .waitingForInput, windowPID: pid)
                        found[id] = Target(pid: pid, window: window, group: group, approve: handles[pair.approve],
                            deny: handles[pair.deny], title: first.label, pair: pair, positive: positive, negative: negative)
                        let scope = Self.priority(positive) > 1 ? "【\(positive)】" : ""
                        let preview = pair.text.isEmpty ? "请查看原应用中的请求，核对后再确认。" : pair.text
                        notices.append(AgentCompletionNotice(session: session,
                            kind: pair.actionable ? .directApproval : .waitingForInput,
                            preview: AgentHookRequest.sanitize(scope + preview), requestID: id, tool: "原生操作"))
                        let region = [pair.approve, pair.deny].reduce(nodes[pair.container].frame) {
                            nodes[$1].frame.isEmpty ? $0 : $0.union(nodes[$1].frame)
                        }
                        frames.append(region)
                    }
                }
            }
        }
        lock.withLock { if !Task.isCancelled { targets = found } }
        return Snapshot(notices: notices, protectedFrames: frames)
    }

    /// Revalidate the exact local pair and text. A stale card cannot press a replacement prompt.
    public func actuate(id: String, approve: Bool) -> Bool {
        guard AXIsProcessTrusted(), let target = lock.withLock({ targets[id] }), target.pair.actionable,
              let window = Self.read(target.window, parent: nil), window.label == target.title,
              let group = Self.read(target.group, parent: nil) else { return false }
        let (nodes, handles) = Self.tree(target.group, first: group)
        guard Self.pairs(in: nodes).contains(where: { pair in
            pair.actionable && pair.text == target.pair.text && pair.question == target.pair.question &&
            CFEqual(handles[pair.approve], target.approve) && CFEqual(handles[pair.deny], target.deny) &&
            Self.normalizeButtonLabel(nodes[pair.approve].label) == target.positive &&
            Self.normalizeButtonLabel(nodes[pair.deny].label) == target.negative
        }) else { return false }
        let button = approve ? target.approve : target.deny
        _ = AXUIElementPerformAction(button, "AXScrollToVisible" as CFString)
        guard let current = Self.read(button, parent: nil), current.enabled,
              Self.normalizeButtonLabel(current.label) == (approve ? target.positive : target.negative),
              lock.withLock({ targets.removeValue(forKey: id) != nil }) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    @MainActor public func focus(id: String) -> Bool {
        guard let target = lock.withLock({ targets[id] }),
              let app = NSRunningApplication(processIdentifier: target.pid) else { return false }
        NSApp.yieldActivation(to: app)
        app.activate(options: [])
        _ = AXUIElementPerformAction(target.window, kAXRaiseAction as CFString)
        return true
    }

    private static func children(_ element: AXUIElement, key: String, limit: Int) -> [AXUIElement] {
        var array: CFArray?
        guard limit > 0, AXUIElementSetMessagingTimeout(element, 0.015) == .success,
              AXUIElementCopyAttributeValues(element, key as CFString, 0, limit, &array) == .success else { return [] }
        return array as? [AXUIElement] ?? []
    }

    private static func tree(_ root: AXUIElement, first: Node) -> ([Node], [AXUIElement]) {
        var nodes = [first]
        var handles = [root]
        var queue: [(AXUIElement, Int, Int)] = children(root, key: kAXChildrenAttribute, limit: 4199)
            .map { ($0, 0, 1) }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.85
        var cursor = 0
        while cursor < queue.count && !Task.isCancelled && ProcessInfo.processInfo.systemUptime < deadline {
            let (element, parent, depth) = queue[cursor]
            cursor += 1
            guard let node = read(element, parent: parent) else { continue }
            let index = nodes.count
            nodes.append(node)
            handles.append(element)
            if depth < 36 && node.role != "AXButton" && node.role != "AXStaticText" {
                queue += children(element, key: kAXChildrenAttribute, limit: 4199 - queue.count)
                    .map { ($0, index, depth + 1) }
            }
        }
        return (nodes, handles)
    }

    private static let attributes = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
                                    kAXEnabledAttribute, "AXHidden", kAXMinimizedAttribute, kAXPositionAttribute,
                                    kAXSizeAttribute, "AXVisible"] as CFArray

    private static func read(_ element: AXUIElement, parent: Int?) -> Node? {
        let keys = attributes
        var data: CFArray?
        guard AXUIElementSetMessagingTimeout(element, 0.015) == .success,
              AXUIElementCopyMultipleAttributeValues(element, keys, [], &data) == .success,
              let fields = data as? [Any], fields.count == 10, let role = fields[0] as? String,
              fields[5] as? Bool != true, fields[6] as? Bool != true, fields[9] as? Bool != false else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        if CFGetTypeID(fields[7] as CFTypeRef) == AXValueGetTypeID(),
           CFGetTypeID(fields[8] as CFTypeRef) == AXValueGetTypeID() {
            _ = AXValueGetValue(fields[7] as! AXValue, .cgPoint, &point)
            _ = AXValueGetValue(fields[8] as! AXValue, .cgSize, &size)
        }
        let needsLabel = parent == nil || role == "AXButton" || role == "AXStaticText" || containers.contains(role)
        let label = needsLabel ? fields[1...3].compactMap { $0 as? String }.first { !$0.isEmpty } ?? "" : ""
        return Node(role: role, parent: parent, frame: CGRect(origin: point, size: size),
                    label: String(label.prefix(1024)), enabled: fields[4] as? Bool == true)
    }
}
