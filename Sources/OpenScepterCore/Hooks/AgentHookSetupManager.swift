import Foundation

/// Reading status never provisions directories. Only an explicit enable creates entries.
public struct AgentHookSetupManager {
    private typealias Object = [String: Any]
    private enum Edit { case enable, disable, refresh }
    private let home: URL
    private let helper: URL
    private let applications: URL
    private let fm = FileManager.default
    private let tag = "openscepter-hook"

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                helper: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/openscepter-hook"),
                applications: URL = URL(fileURLWithPath: "/Applications")) {
        self.home = home
        self.helper = helper
        self.applications = applications
    }

    public func file(for agent: AgentPlatform) -> URL {
        switch agent {
        case .claudeCode: home.appendingPathComponent(".claude/settings.json")
        case .codex: home.appendingPathComponent(".codex/hooks.json")
        case .cursor: home.appendingPathComponent(".cursor/hooks.json")
        case .antigravity: home.appendingPathComponent(".gemini/config/plugins/openscepter-hook/hooks.json")
        }
    }

    public var detected: Set<AgentPlatform> {
        Set(AgentPlatform.allCases.filter { agent in
            let dir = agent == .antigravity ? ".gemini" : "." + agent.hookName
            if fm.fileExists(atPath: home.appendingPathComponent(dir).path) { return true }
            if agent == .claudeCode {
                let paths = [home.path + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"] +
                    (ProcessInfo.processInfo.environment["PATH"] ?? "").components(separatedBy: ":")
                return paths.contains { fm.isExecutableFile(atPath: $0 + "/claude") }
            }
            let name = agent == .codex ? "ChatGPT" : agent.displayName
            return fm.fileExists(atPath: applications.appendingPathComponent(name + ".app").path)
        })
    }

    private var legacy: URL { home.appendingPathComponent(".gemini/config/hooks.json") }
    private var manifest: URL { file(for: .antigravity).deletingLastPathComponent().appendingPathComponent("plugin.json") }
    private var plugin: Object {
        ["name": "OpenScepter Hook", "description": "OpenScepter 权杖提醒与完成通知（可随时一键卸载还原）。", "version": "1.6.3"]
    }

    public var installed: Set<AgentPlatform> {
        Set(AgentPlatform.allCases.filter { agent in
            guard let root = try? load(file(for: agent)) else { return false }
            if agent == .antigravity, (try? load(legacy))?[tag] != nil { return true }
            guard let events = root[agent == .antigravity ? tag : "hooks"] as? Object else { return false }
            return [agent.approvalEvent, agent.stopEvent].contains { event in
                (events[event] as? [Object] ?? []).contains {
                    owned($0) || ($0["hooks"] as? [Object] ?? []).contains(where: owned)
                }
            }
        })
    }

    public var hasAnyHookInstalled: Bool { !installed.isEmpty }
    public func enableAllDetected() throws { try update(detected, .enable) }
    public func disableAllAndRestore() throws { try update(installed, .disable) }
    public func refreshExistingPaths() throws { try update(installed, .refresh) }

    public func setEnabled(_ enabled: Bool, for agent: AgentPlatform) throws {
        try update([agent], enabled ? .enable : .disable)
    }

    private func owned(_ entry: Object) -> Bool {
        (entry["command"] as? String)?.contains(tag) == true
    }

    private func command(_ agent: AgentPlatform, _ event: String) -> String {
        let quoted = helper.path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(quoted)' \(agent.hookName) \(event)"
    }

    private func read(_ url: URL) throws -> Data? {
        if (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil { throw CocoaError(.fileWriteNoPermission) }
        return fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
    }

    private func load(_ url: URL) throws -> Object {
        guard let bytes = try read(url) else { return [:] }
        guard let root = try JSONSerialization.jsonObject(with: bytes) as? Object else { throw CocoaError(.fileReadCorruptFile) }
        return root
    }

    private func update(_ agents: Set<AgentPlatform>, _ edit: Edit) throws {
        var failure: Error?
        for agent in agents {
            do { try update(agent, edit) } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private func update(_ agent: AgentPlatform, _ edit: Edit) throws {
        let url = file(for: agent)
        let original = try load(url)
        if agent == .antigravity {
            var old = try load(legacy)
            if old.removeValue(forKey: tag) != nil {
                if old.isEmpty { try fm.removeItem(at: legacy) }
                else { try write(try json(old), to: legacy) }
            }
            if edit != .disable {
                let existing = try load(manifest)
                guard existing.isEmpty || existing["name"] as? String == plugin["name"] as? String else {
                    throw CocoaError(.fileWriteFileExists)
                }
                let updated = existing.merging(plugin) { _, new in new }
                if !NSDictionary(dictionary: existing).isEqual(to: updated) {
                    try write(try json(updated), to: manifest)
                }
            }
        }
        var root = original
        var replacements: [String: String] = [:]
        var structuralChange = false
        if agent == .cursor, edit == .enable, root["version"] == nil { root["version"] = 1 }
        let key = agent == .antigravity ? tag : "hooks"
        guard var events = (root[key] ?? Object()) as? Object else { throw CocoaError(.fileReadCorruptFile) }
        for event in [agent.approvalEvent, agent.stopEvent] {
            guard let groups = (events[event] ?? []) as? [Object] else { throw CocoaError(.fileReadCorruptFile) }
            let flat = agent == .cursor || (agent == .antigravity && event == agent.stopEvent)
            let retired = event == agent.approvalEvent && !agent.supportsPermissionRequest
            var found = false
            func changed(_ handler: Object) -> Object? {
                guard owned(handler) else { return handler }
                if edit == .disable || retired { structuralChange = true; return nil }
                found = true
                var result = handler
                let updated = command(agent, event)
                if let old = handler["command"] as? String, old != updated { replacements[old] = updated }
                result["command"] = updated
                return result
            }
            var result = [Object]()
            for group in groups {
                if group["command"] != nil || (flat && group["hooks"] == nil) {
                    if let value = changed(group) { result.append(value) }
                } else {
                    guard let commands = group["hooks"] as? [Object] else { throw CocoaError(.fileReadCorruptFile) }
                    let kept = commands.compactMap(changed)
                    if kept.isEmpty && !commands.isEmpty { continue }
                    var copy = group
                    copy["hooks"] = kept
                    result.append(copy)
                }
            }
            if !retired && !found && (edit == .enable || (edit == .refresh && !agent.supportsPermissionRequest)) {
                structuralChange = true
                var handler: Object = ["command": command(agent, event)]
                if agent != .cursor {
                    handler["type"] = "command"
                    if event == agent.approvalEvent { handler["timeout"] = 600 }
                }
                let entry: Object = flat ? handler : ["hooks": [handler]]
                result.append(entry)
            }
            if !result.isEmpty { events[event] = result }
            else if !groups.isEmpty { events.removeValue(forKey: event) }
        }
        if events.isEmpty { root.removeValue(forKey: key) } else { root[key] = events }
        if agent == .antigravity && edit == .disable {
            if NSDictionary(dictionary: try load(manifest)).isEqual(to: plugin) { try fm.removeItem(at: manifest) }
            if root.isEmpty {
                if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
                // rmdir is atomic and never removes user files or backups.
                _ = rmdir(url.deletingLastPathComponent().path)
                return
            }
        }
        let toml = home.appendingPathComponent(".codex/config.toml")
        var pending: Data?
        if agent == .codex, edit != .refresh,
           edit == .enable || events.values.allSatisfy({ ($0 as? [Any])?.isEmpty == true }) {
            let bytes = try read(toml) ?? Data()
            guard let text = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            let updated = Self.features(text, enable: edit == .enable)
            if updated != text { pending = Data(updated.utf8) }
        }
        let previous = try read(url)
        var changed = false
        if !NSDictionary(dictionary: original).isEqual(to: root) {
            let data: Data
            if edit == .refresh, !structuralChange, let previous {
                data = try updatingPaths(previous, replacements: replacements, expected: root)
            } else if edit == .disable, let backup = try read(url.appendingPathExtension("openscepter.bak")),
                      let saved = try? JSONSerialization.jsonObject(with: backup) as? NSDictionary, saved.isEqual(to: root) {
                // Restore the user's exact formatting only if no other content has changed.
                data = backup
            } else {
                data = try json(root)
            }
            try write(data, to: url)
            changed = true
        }
        if let pending {
            do { try write(pending, to: toml) }
            catch {
                if changed {
                    if let previous { try write(previous, to: url) }
                    else { try fm.removeItem(at: url) }
                }
                throw error
            }
        }
    }

    private func json(_ root: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) + Data([10])
    }

    // For path-only refreshes preserve every other byte
    // and verify the result against the parsed tree before replacing the file.
    private func updatingPaths(_ data: Data, replacements: [String: String], expected: Object) throws -> Data {
        var text = String(decoding: data, as: UTF8.self)
        let regex = try NSRegularExpression(pattern: #""command"\s*:\s*("(?:[^"\\]|\\.)*")"#)
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range(at: 1), in: text),
                  let old = try? JSONDecoder().decode(String.self, from: Data(text[range].utf8)),
                  let value = replacements[old] else { continue }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .withoutEscapingSlashes
            text.replaceSubrange(range, with: String(decoding: try encoder.encode(value), as: UTF8.self))
        }
        let updated = Data(text.utf8)
        guard let object = try JSONSerialization.jsonObject(with: updated) as? NSDictionary,
              object.isEqual(to: expected) else { throw CocoaError(.fileWriteUnknown) }
        return updated
    }

    private func write(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Both configs and backups can contain credentials. Restrict access at creation.
        func save(_ bytes: Data, to target: URL, replace: Bool) throws {
            let tmp = dir.appendingPathComponent(".openscepter-" + UUID().uuidString)
            guard fm.createFile(atPath: tmp.path, contents: nil, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteNoPermission) }
            defer { try? fm.removeItem(at: tmp) }
            let handle = try FileHandle(forWritingTo: tmp)
            try handle.write(contentsOf: bytes)
            try handle.close()
            if replace {
                guard rename(tmp.path, target.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
            } else {
                try fm.moveItem(at: tmp, to: target)
            }
        }
        let backup = url.appendingPathExtension("openscepter.bak")
        if let original = try read(url), !fm.fileExists(atPath: backup.path) {
            try save(original, to: backup, replace: false)
        }
        try save(data, to: url, replace: true)
    }

    // Own only marked lines. Keep comments and spacing, including an explicit pre-existing false.
    static func features(_ text: String, enable: Bool) -> String {
        let nl = text.contains("\r\n") ? "\r\n" : "\n"
        var lines = text.components(separatedBy: nl)
        let header = "[features] # openscepter-hook"
        let flag = "hooks = true # openscepter-hook"
        let marker = " # openscepter-hook:was-false"
        func code(_ s: String) -> String {
            s.prefix { $0 != "#" }.filter { !$0.isWhitespace }
        }
        guard let start = lines.firstIndex(where: { code($0) == "[features]" }) else {
            guard enable else { return text }
            return text + (text.isEmpty || text.hasSuffix(nl) ? "" : nl) + header + nl + flag + nl
        }
        let end = lines.indices.first { $0 > start && code(lines[$0]).hasPrefix("[") } ?? lines.count
        let range = (start + 1)..<end
        if let i = range.first(where: { code(lines[$0]).hasPrefix("hooks=") }) {
            if enable && code(lines[i]) == "hooks=false", let value = lines[i].range(of: "false") {
                lines[i].replaceSubrange(value, with: "true")
                lines[i] += marker
            } else if !enable && lines[i] == flag {
                lines.remove(at: i)
                if lines[start] == header && lines[(start + 1)..<(end - 1)].allSatisfy({ $0.isEmpty }) {
                    lines.remove(at: start)
                }
            } else if !enable && lines[i].hasSuffix(marker), let value = lines[i].range(of: "true") {
                lines[i].removeLast(marker.count)
                lines[i].replaceSubrange(value, with: "false")
            }
        } else if enable {
            lines.insert(flag, at: start + 1)
        }
        return lines.joined(separator: nl)
    }
}
