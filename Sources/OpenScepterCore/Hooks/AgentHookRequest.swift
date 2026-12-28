import Foundation

public enum AntigravityHookGateMode: String, Codable, Sendable {
    case highRiskOnly, allCommands
}

public enum HookDecision: Int, CaseIterable, Sendable {
    case allow, deny, jump

    public func response(for platform: AgentPlatform) -> String {
        switch platform {
        case .codex, .claudeCode:
            switch self {
            case .allow:
                return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
            case .deny:
                return #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied via OpenScepter"}}}"#
            case .jump: return ""
            }
        case .antigravity:
            switch self {
            case .allow: return #"{"decision":"allow"}"#
            case .deny: return #"{"decision":"deny","reason":"Denied via OpenScepter"}"#
            case .jump: return #"{"decision":"ask"}"#
            }
        case .cursor:
            switch self {
            case .allow: return #"{"permission":"allow"}"#
            case .deny: return #"{"permission":"deny","user_message":"Denied via OpenScepter"}"#
            case .jump: return #"{"permission":"ask"}"#
            }
        }
    }
}

extension AgentPlatform {
    var hookName: String { self == .claudeCode ? "claude" : rawValue }
    var approvalEvent: String {
        switch self {
        case .codex, .claudeCode: "PermissionRequest"
        case .antigravity: "PreToolUse"
        case .cursor: "beforeShellExecution"
        }
    }
    var stopEvent: String { self == .cursor ? "stop" : "Stop" }
}

public struct AgentHookRequest: Sendable {
    public let id = UUID().uuidString
    public let platform: AgentPlatform
    public let sessionID: String
    public let cwd: String
    public let transcriptPath: String?
    public let tool: String
    public let preview: String
    public let isStop: Bool
    public let needsApproval: Bool

    // A convenience filter, never a substitute for the host's own permissions policy.
    private static let risk = try! NSRegularExpression(pattern: [
        #"\b(?:sudo|launchctl|pmset|tccutil|diskutil|dd|mkfs(?:\.\w+)?)(?=\s|$|[;|&])"#,
        #"\bp?kill\s+-(?:9|KILL)\b"#,
        #"\brm\s+(?=[^;&|\n]*-[a-z-]*r)(?=[^;&|\n]*-[a-z-]*f)"#,
        #"\bgit\s+push\b[^;&|\n]*\s(?:--force(?:-with-lease)?|-[a-z]*f)\b"#,
        #"\bgit\s+reset\b[^;&|\n]*--hard\b"#,
        #"\bgit\s+clean\b(?=[^;&|\n]*-[a-z]*f)(?=[^;&|\n]*-[a-z]*d)"#,
        #"\bchmod\s+-(?:R|-recursive)\s+0?777\b"#,
        #"\bchown\s+-(?:R|-recursive)\b"#
    ].joined(separator: "|"), options: .caseInsensitive)

    public static func highRisk(_ command: String) -> Bool {
        risk.firstMatch(in: command, range: NSRange(command.startIndex..., in: command)) != nil
    }

    private static let secrets = [
        #"(?i)\bBearer\s+[^\s"']+"#,
        #"(?i)(?:sk-|ghp_|github_pat_|AKIA|ASIA)[\w./+=-]+"#,
        #"(?i)(?:password|passwd|pwd|secret|token|api[_-]?key)["']?\s*(?:[:=]\s*|\s+)(?:"[^"]*"|'[^']*'|[^\s,;}]+)"#,
        #"://[^/\s]+:[^/\s]+@"#
    ].map { try! NSRegularExpression(pattern: $0) }

    public static func sanitize(_ input: String) -> String {
        let scalars = input.unicodeScalars.filter {
            !$0.properties.isBidiControl && ($0.properties.generalCategory != .control || $0.properties.isWhitespace)
        }
        var text = String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for regex in secrets {
            text = regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "•••")
        }
        return text.count > 160 ? String(text.prefix(159)) + "…" : text
    }

    init?(packet: Data, mode: AntigravityHookGateMode) {
        typealias Object = [String: Any]
        let parts = packet.split(separator: 10, maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3,
              let agent = AgentPlatform.allCases.first(where: { $0.hookName.utf8.elementsEqual(parts[0]) }),
              let event = String(data: parts[1], encoding: .utf8),
              event == agent.approvalEvent || event == agent.stopEvent,
              let body = try? JSONSerialization.jsonObject(with: parts[2]) as? Object else { return nil }
        platform = agent
        isStop = event == agent.stopEvent
        sessionID = (body["session_id"] ?? body["conversationId"] ?? body["conversation_id"] ?? body["sessionId"]) as? String ?? id
        cwd = body["cwd"] as? String ?? (body["workspace_roots"] as? [String])?.first ?? ""
        transcriptPath = (body["transcript_path"] ?? body["transcriptPath"]) as? String
        let call = body["toolCall"] as? Object
        let args = call?["args"] as? Object ?? body["tool_input"] as? Object ?? [:]
        let command = (args["CommandLine"] ?? args["command"] ?? body["command"]) as? String
        let name = (body["tool_name"] ?? call?["name"]) as? String ?? (agent == .cursor ? "Shell" : "工具")
        tool = String(Self.sanitize(name).prefix(40))
        if let command { preview = Self.sanitize(command) }
        else if !args.isEmpty, let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys, .withoutEscapingSlashes]) {
            preview = Self.sanitize(String(decoding: data, as: UTF8.self))
        } else { preview = tool }
        // Missing/unknown command fields must never become an automatic approval.
        needsApproval = !isStop && (agent != .antigravity || mode == .allCommands ||
            command.map { $0.isEmpty || Self.highRisk($0) } ?? true)
    }

    public func notice(matching known: AgentSessionItem?) -> AgentCompletionNotice {
        let workspace = (cwd as NSString).lastPathComponent
        let item = known ?? AgentSessionItem(
            sessionId: sessionID, platform: platform, title: workspace.isEmpty ? platform.displayName : Self.sanitize(workspace),
            workspaceName: workspace, workspacePath: cwd, status: isStop ? .completed : .waitingForInput)
        return AgentCompletionNotice(session: item, kind: isStop ? .completed : .directApproval,
            preview: isStop ? "本轮执行已完成，点击卡片即可回到该会话。" : preview, requestID: id, tool: tool)
    }
}
