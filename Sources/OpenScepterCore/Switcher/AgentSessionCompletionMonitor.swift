import Foundation

public struct AgentCompletionNotice: Identifiable, Equatable, Sendable {
    public enum Kind: String, Codable, Equatable, Sendable {
        case completed, waitingForInput, directApproval
    }

    public let id: String
    public let session: AgentSessionItem
    public let kind: Kind
    public let title: String
    public let preview: String
    public let detectedAt: Date
    public let isTestNotice: Bool

    public var isNativeQuestion: Bool { id.hasPrefix("native:question:") }

    public var attribution: String {
        let app = session.platform.displayName
        let title = AgentHookRequest.sanitize(session.title)
        return kind == .directApproval && !title.isEmpty && title != app ? "· \(app) · \(title)" : "· \(app)"
    }

    public var isCLIPermission: Bool {
        kind == .directApproval && !isTestNotice && !id.hasPrefix("native:") && session.platform.supportsPermissionRequest
    }

    public static func isTerminal(_ bundle: String?) -> Bool {
        guard let bundle else { return false }
        return ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
                "com.github.wez.wezterm", "net.kovidgoyal.kitty", "org.alacritty"].contains(bundle)
    }

    static func key(_ session: AgentSessionItem, _ kind: Kind) -> String {
        "\(session.id):\(kind.rawValue):\(Int(session.lastModified.timeIntervalSince1970))"
    }

    public init(session: AgentSessionItem, kind: Kind, preview: String,
                detectedAt: Date = Date(), isTestNotice: Bool = false, requestID: String? = nil, tool: String? = nil) {
        id = requestID ?? Self.key(session, kind)
        self.session = session
        self.kind = kind
        title = id.hasPrefix("native:question:") ? "等待回答" : kind == .directApproval ? "\(tool ?? "工具") 请求权限" : (session.title.isEmpty ? session.platform.displayName : session.title)
        self.preview = kind == .directApproval ? AgentHookRequest.sanitize(preview) : preview
        self.detectedAt = detectedAt
        self.isTestNotice = isTestNotice
    }
}

/// Only visible text and explicitly named questions may become excerpts.
/// Never render arbitrary tool arguments, results, reasoning, or raw JSON.
public enum AgentResponsePreview {
    private typealias Record = [String: Any]
    private typealias Tail = AgentSessionLifecycleEvaluator.TranscriptTail

    public static func resolve(_ session: AgentSessionItem, _ kind: AgentCompletionNotice.Kind) -> String {
        let excerpt: String?
        switch session.platform {
        case .antigravity:
            excerpt = clean(session.preview)
        case .codex, .claudeCode:
            excerpt = session.transcriptURL.flatMap { Tail(url: $0) }.flatMap {
                session.platform == .codex ? codex($0, kind) : claude($0, kind)
            }
        case .cursor:
            excerpt = nil
        }
        return excerpt ?? (kind == .completed
            ? "本轮执行已完成，点击卡片即可回到该会话。"
            : "当前需要你的输入或确认，点击卡片即可回到该会话。")
    }

    private static func clean(_ text: String?) -> String? {
        guard let text else { return nil }
        // Preserve format scalars such as ZWJ inside composed emoji.
        let filtered = text.unicodeScalars.filter {
            $0.properties.generalCategory != .control || $0.properties.isWhitespace
        }
        let line = String(filtered).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > 160 ? String(line.prefix(159)).trimmingCharacters(in: .whitespaces) + "…" : line
    }

    private static func question(_ value: Any?) -> String? {
        let fields: Record?
        if let json = value as? String {
            fields = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Record
        } else {
            fields = value as? Record
        }
        guard let fields else { return nil }
        let questions = fields["questions"] as? [Record] ?? []
        for entry in questions + [fields] {
            for key in ["question", "prompt", "title"] {
                if let text = clean(entry[key] as? String) { return text }
            }
        }
        return nil
    }

    private static func codex(_ tail: Tail, _ kind: AgentCompletionNotice.Kind) -> String? {
        var latest: String?
        var pending: [(id: String, text: String)] = []
        tail.forEachRecord { record in
            guard let payload = record["payload"] as? Record, let type = payload["type"] as? String else { return }
            switch record["type"] as? String {
            case "event_msg":
                switch type {
                case "task_started", "user_message":
                    latest = nil
                    pending.removeAll()
                case "turn_aborted", "task_complete":
                    pending.removeAll()
                case "agent_message" where kind == .completed:
                    latest = clean(payload["message"] as? String) ?? latest
                default: break
                }
            case "response_item":
                let id = payload["call_id"] as? String ?? ""
                switch type {
                case "message" where kind == .completed:
                    guard payload["role"] as? String == "assistant",
                          let parts = payload["content"] as? [Record] else { return }
                    let text = parts.compactMap { part -> String? in
                        guard let type = part["type"] as? String, type == "output_text" || type == "text" else { return nil }
                        return part["text"] as? String
                    }.joined(separator: " ")
                    latest = clean(text) ?? latest
                case "function_call", "custom_tool_call":
                    guard kind == .waitingForInput, !id.isEmpty, let name = payload["name"] as? String,
                          name == "request_user_input" || name == "request_user_input_async",
                          let text = question(payload["arguments"] ?? payload["input"]) else { return }
                    pending.append((id, text))
                case "function_call_output", "custom_tool_call_output":
                    pending.removeAll { $0.id == id }
                default: break
                }
            default: break
            }
        }
        return kind == .completed ? latest : pending.last?.text
    }

    private static func claude(_ tail: Tail, _ kind: AgentCompletionNotice.Kind) -> String? {
        var latest: String?
        var pending: [(id: String?, text: String)] = []
        tail.forEachRecord { record in
            guard record["isSidechain"] as? Bool != true, record["isMeta"] as? Bool != true,
                  let message = record["message"] as? Record else { return }
            let blocks = message["content"] as? [Record] ?? []
            switch (record["type"] ?? message["role"]) as? String {
            case "user":
                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                if results.isEmpty {
                    latest = nil
                    pending.removeAll()
                }
                for result in results {
                    if let id = result["tool_use_id"] as? String { pending.removeAll { $0.id == id } }
                }
            case "assistant":
                for block in blocks {
                    switch block["type"] as? String {
                    case "text" where kind == .completed:
                        latest = clean(block["text"] as? String) ?? latest
                    case "tool_use" where kind == .waitingForInput:
                        let name = clean(block["name"] as? String)
                        if let prompt = question(block["input"]) ?? name {
                            pending.append((block["id"] as? String, prompt))
                        }
                    default: break
                    }
                }
            default: break
            }
        }
        return kind == .completed ? latest : pending.last?.text
    }
}

public struct AgentSessionCompletionTracker: Sendable {
    public private(set) var hasBaseline = false
    public private(set) var baselineDate: Date?
    private var previousStates: [String: (status: AgentSessionStatus, lastModified: Date)] = [:]
    private(set) var emittedNoticeIDs = Set<String>()
    private var emissionOrder: [String] = []

    public init() {}

    public mutating func ingest(
        sessions: [AgentSessionItem], includeWaitingForInput: Bool, now: Date = Date(),
        previewResolver: (AgentSessionItem, AgentCompletionNotice.Kind) -> String
    ) -> [AgentCompletionNotice] {
        var notices: [AgentCompletionNotice] = []
        for session in sessions {
            let previous = previousStates.updateValue((session.status, session.lastModified), forKey: session.id)
            guard let baselineDate else { continue }
            let modified = session.lastModified
            let advanced = previous.map { modified.timeIntervalSince($0.lastModified) >= 1.5 } ?? true
            let kind: AgentCompletionNotice.Kind
            switch session.status {
            case .completed:
                guard previous?.status == .running || (previous?.status == .waitingForInput && advanced) else { continue }
                kind = .completed
            case .waitingForInput where includeWaitingForInput:
                if let previous {
                    guard previous.status != .waitingForInput || advanced else { continue }
                } else if modified < baselineDate - 5 {
                    continue
                }
                kind = .waitingForInput
            default: continue
            }

            let id = AgentCompletionNotice.key(session, kind)
            guard emittedNoticeIDs.insert(id).inserted else { continue }
            emissionOrder.append(id)
            if emissionOrder.count > 500 { emittedNoticeIDs.remove(emissionOrder.removeFirst()) }
            notices.append(AgentCompletionNotice(session: session, kind: kind,
                                                 preview: previewResolver(session, kind), detectedAt: now))
        }
        if !hasBaseline {
            baselineDate = now
            hasBaseline = true
        }
        return notices
    }
}

/// Merge hook and polling edges without losing the first completion of a resumed turn.
public struct CompletionDeduplicator {
    private var recent: [String: Date] = [:]
    public init() {}

    public mutating func accept(_ notice: AgentCompletionNotice) -> Bool {
        guard !notice.isTestNotice, notice.kind == .completed else { return true }
        recent = recent.filter { notice.detectedAt.timeIntervalSince($0.value) < 8 }
        guard recent[notice.session.id] == nil else { return false }
        recent[notice.session.id] = notice.detectedAt
        return true
    }
}

public struct ToastHardwareGate {
    public let captures: Bool
    public init(enabled: Bool, visible: Bool, switcher: Bool, voice: Bool, preRoll: Bool) {
        captures = enabled && visible && !switcher && !voice && !preRoll
    }

    public func consumes(_ event: ScepterKeyGestureEvent, binding: ScepterBoundAction) -> Bool {
        captures && event.gesture == .single && (event.button == .wheel || event.button == .buttonC)
            && !binding.isVoiceOrMouthpiece
    }
}

public enum CompletionPopupGate {
    public enum Decision: Equatable, Sendable { case showNow, deferUntilClear, suppress }

    public static func decision(
        notice: AgentCompletionNotice, enabled: Bool, suppressWhenHostFrontmost: Bool,
        isSwitcherVisible: Bool, isVoiceHUDActive: Bool,
        frontmostBundleID: String?, frontmostAppName: String?, frontmostPID: pid_t?
    ) -> Decision {
        if notice.isTestNotice || notice.kind == .directApproval { return .showNow }
        guard enabled else { return .suppress }
        if isSwitcherVisible || isVoiceHUDActive { return .deferUntilClear }
        guard notice.kind == .completed, suppressWhenHostFrontmost else { return .showNow }
        if let pid = notice.session.windowPID, pid == frontmostPID { return .suppress }

        let bundle = frontmostBundleID?.lowercased() ?? ""
        let name = frontmostAppName?.lowercased() ?? ""
        let matches: Bool
        switch notice.session.platform {
        case .antigravity: matches = bundle.contains("antigravity") || name.contains("antigravity")
        case .codex: matches = bundle.contains("openai.codex") || name.contains("codex")
        case .claudeCode: matches = bundle.contains("anthropic.claudefordesktop") || name == "claude"
        case .cursor: matches = bundle.contains("todesktop.230313mzl4w4u92") || name.contains("cursor")
        }
        return matches ? .suppress : .showNow
    }
}

/// Keep the timer registered through the background read, so a concurrent
/// approval, resumed turn, or replacement can invalidate that result too.
@MainActor
public final class CompletionStabilityController {
    public static let delay: Duration = .milliseconds(2500)
    private let sleep: @Sendable (Duration) async throws -> Void
    private var pending: [String: Task<Void, Never>] = [:]

    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    public func cancel(_ id: String) { pending.removeValue(forKey: id)?.cancel() }

    public func cancelAll() {
        pending.values.forEach { $0.cancel() }
        pending.removeAll()
    }

    @discardableResult
    public func observe(_ session: AgentSessionItem) -> Bool {
        guard session.status == .running || session.status == .waitingForInput else { return false }
        cancel(session.id)
        return true
    }

    @discardableResult
    public func submit(
        _ notice: AgentCompletionNotice,
        recheck: @escaping @MainActor (AgentSessionItem) async -> Bool,
        deliver: @escaping @MainActor (AgentCompletionNotice) -> Void
    ) -> Task<Void, Never>? {
        if notice.isTestNotice { deliver(notice); return nil }
        let id = notice.session.id
        cancel(id)
        guard notice.kind == .completed else { deliver(notice); return nil }
        let task = Task { [weak self, sleep] in
            do { try await sleep(Self.delay) } catch { return }
            guard !Task.isCancelled else { return }
            let settled = await recheck(notice.session)
            guard let self, !Task.isCancelled else { return }
            pending[id] = nil
            if settled { deliver(notice) }
        }
        pending[id] = task
        return task
    }

    nonisolated public static func isSettled(_ item: AgentSessionItem) -> Bool {
        let status: AgentSessionStatus?
        switch item.platform {
        case .antigravity:
            return AgentSessionDiscovery.antigravityConversationState(id: item.sessionId)?.shouldSuppressCompletion != true
        case .codex:
            if let url = item.transcriptURL {
                status = AgentSessionLifecycleEvaluator.evaluateCodexRollout(at: url)
            } else {
                status = AgentSessionDiscovery.discoverCodexSessions(limit: 32).first { $0.id == item.id }?.status
            }
        case .claudeCode:
            if let url = item.transcriptURL {
                status = AgentSessionLifecycleEvaluator.evaluateClaudeTranscript(at: url, sessionId: item.sessionId,
                    registryActivity: AgentSessionLifecycleEvaluator.loadClaudeSessionRegistry()[item.sessionId])
            } else {
                status = AgentSessionDiscovery.discoverClaudeCodeSessions(limit: 32).first { $0.id == item.id }?.status
            }
        case .cursor: return true
        }
        return status != .running && status != .waitingForInput
    }
}
