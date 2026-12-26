import Darwin
import Foundation

/// A registry record whose process was alive when the directory was scanned.
public struct ClaudeRegistryActivity: Equatable, Sendable {
    public let pid: pid_t
    public let status: String
    public let statusUpdatedAt: TimeInterval?

    public init(pid: pid_t, status: String, statusUpdatedAt: TimeInterval? = nil) {
        self.pid = pid
        self.status = status
        self.statusUpdatedAt = statusUpdatedAt
    }
}

/// Infers the latest turn from bounded, read-only snapshots of local agent files.
public enum AgentSessionLifecycleEvaluator {
    typealias Record = [String: Any]

    public static func evaluateCodexRollout(
        at url: URL,
        now: Date = Date(),
        staleRunningThreshold: TimeInterval = 180,
        staleWaitingThreshold: TimeInterval = 1800
    ) -> AgentSessionStatus {
        guard let tail = TranscriptTail(url: url) else { return .idle }
        return evaluateCodexRollout(tail, now: now, staleRunningThreshold: staleRunningThreshold,
                                    staleWaitingThreshold: staleWaitingThreshold)
    }

    static func evaluateCodexRollout(
        _ tail: TranscriptTail, now: Date = Date(),
        staleRunningThreshold: TimeInterval = 180, staleWaitingThreshold: TimeInterval = 1800
    ) -> AgentSessionStatus {
        var status: AgentSessionStatus = .idle
        var pendingInputCallIDs = Set<String>()

        tail.forEachRecord { record in
            guard let payload = record["payload"] as? Record,
                  let type = payload["type"] as? String else { return }
            switch record["type"] as? String {
            case "event_msg":
                switch type {
                case "task_started": status = .running
                case "task_complete": status = .completed
                case "turn_aborted": status = .interrupted
                case "user_message" where status == .completed || status == .interrupted:
                    status = .running
                default: return
                }
                pendingInputCallIDs.removeAll()
            case "response_item":
                let callID = payload["call_id"] as? String ?? ""
                switch type {
                case "function_call", "custom_tool_call":
                    let name = payload["name"] as? String
                    if !callID.isEmpty && (name == "request_user_input" || name == "request_user_input_async") {
                        pendingInputCallIDs.insert(callID)
                    }
                    status = pendingInputCallIDs.isEmpty ? .running : .waitingForInput
                case "function_call_output", "custom_tool_call_output":
                    if pendingInputCallIDs.remove(callID) != nil && pendingInputCallIDs.isEmpty {
                        status = .running
                    }
                default: break
                }
            default: break
            }
        }

        let age = now.timeIntervalSince(tail.modified)
        switch status {
        case .running where age > staleRunningThreshold: return .idle
        case .waitingForInput where age > staleWaitingThreshold: return .idle
        default: return status
        }
    }

    public static let defaultClaudeSessionsDir =
        (NSHomeDirectory() as NSString).appendingPathComponent(".claude/sessions")

    public static func defaultPIDAliveCheck(_ pid: pid_t) -> Bool {
        pid > 0 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    public static func loadClaudeSessionRegistry(
        sessionsDir: String = defaultClaudeSessionsDir,
        pidAliveCheck: (pid_t) -> Bool = defaultPIDAliveCheck
    ) -> [String: ClaudeRegistryActivity] {
        let root = URL(fileURLWithPath: sessionsDir, isDirectory: true)
        guard let entries = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants]
        ) else { return [:] }

        var registry: [String: ClaudeRegistryActivity] = [:]
        let byteLimit = 64 * 1024
        for case let url as URL in entries.prefix(512) where url.pathExtension == "json" {
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= byteLimit,
                  let file = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount: byteLimit),
                  let record = try? JSONSerialization.jsonObject(with: data) as? Record,
                  let id = record["sessionId"] as? String, !id.isEmpty,
                  let status = record["status"] as? String, ["busy", "waiting", "idle", "shell"].contains(status),
                  let pid = record["pid"] as? pid_t, pid > 0, pidAliveCheck(pid) else { continue }

            let updated = record["statusUpdatedAt"] as? TimeInterval
            if let previous = registry[id], (previous.statusUpdatedAt ?? 0) > (updated ?? 0) { continue }
            registry[id] = ClaudeRegistryActivity(pid: pid, status: status, statusUpdatedAt: updated)
        }
        return registry
    }

    private static let claudeMetadata: Set<String> = [
        "system", "bridge-session", "last-prompt", "custom-title", "ai-title", "mode",
        "attachment", "atis-latch", "summary", "file-history-snapshot", "progress"
    ]

    public static func evaluateClaudeTranscript(
        at url: URL,
        sessionId: String? = nil,
        registryActivity: ClaudeRegistryActivity? = nil,
        now: Date = Date(),
        staleRunningThreshold: TimeInterval = 180
    ) -> AgentSessionStatus {
        switch registryActivity?.status {
        case "busy": return .running
        case "waiting": return .waitingForInput
        default: break
        }

        guard let tail = TranscriptTail(url: url) else { return .idle }
        let stale = now.timeIntervalSince(tail.modified) > staleRunningThreshold
        var status: AgentSessionStatus = .idle
        var pendingToolUseIDs = Set<String>()

        tail.forEachRecord { record in
            let type = record["type"] as? String ?? ""
            guard record["isSidechain"] as? Bool != true, !claudeMetadata.contains(type),
                  let message = record["message"] as? Record else { return }
            let role = message["role"] as? String
            let blocks = message["content"] as? [Record] ?? []
            if type == "user" || role == "user" {
                guard record["isMeta"] as? Bool != true else { return }
                if isInterruption(message["content"] as? String) || blocks.contains(where: {
                    $0["type"] as? String == "text" && isInterruption($0["text"] as? String)
                }) {
                    pendingToolUseIDs.removeAll()
                    status = .interrupted
                    return
                }

                let results = blocks.filter { $0["type"] as? String == "tool_result" }
                if results.isEmpty { pendingToolUseIDs.removeAll() }
                for result in results {
                    if let id = result["tool_use_id"] as? String { pendingToolUseIDs.remove(id) }
                }
                status = .running
            } else if type == "assistant" || role == "assistant" {
                let tools = blocks.filter { $0["type"] as? String == "tool_use" }
                for tool in tools {
                    if let id = tool["id"] as? String, !id.isEmpty { pendingToolUseIDs.insert(id) }
                }
                switch message["stop_reason"] as? String {
                case "end_turn", "stop_sequence", "max_tokens":
                    pendingToolUseIDs.removeAll()
                    status = .completed
                case "tool_use":
                    status = .running
                default:
                    // Recent text can still be streaming. Only settled text without open tools
                    // is evidence of completion when the transcript omits a stop reason.
                    let settledText = stale && tools.isEmpty && pendingToolUseIDs.isEmpty && blocks.contains {
                        $0["type"] as? String == "text" &&
                            ($0["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    }
                    status = settledText ? .completed : .running
                }
            }
        }
        return status == .running && stale ? .idle : status
    }

    private static func isInterruption(_ text: String?) -> Bool {
        guard let text else { return false }
        return text.contains("[Request interrupted by user]") ||
            text.contains("[Request interrupted by user for tool use]")
    }

    struct TranscriptTail {
        let modified: Date
        let data: Data

        init?(url: URL) {
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            // Sample size and mtime from the same descriptor, even if the path is replaced.
            var info = stat()
            guard fstat(file.fileDescriptor, &info) == 0, info.st_size > 0 else { return nil }
            modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) +
                Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            let count = min(info.st_size, 256 * 1024)
            let offset = info.st_size - count
            do {
                try file.seek(toOffset: UInt64(offset))
                guard let bytes = try file.read(upToCount: Int(count)) else { return nil }
                if offset > 0 {
                    // A single oversized record has no usable JSON but still has a valid mtime.
                    data = bytes.firstIndex(of: 0x0A).map { bytes.suffix(from: $0 + 1) } ?? Data()
                } else {
                    data = bytes
                }
            } catch {
                return nil
            }
        }

        func forEachRecord(_ visit: (Record) -> Void) {
            // Split bytes before decoding so a torn UTF-8 sequence only affects one line.
            for line in data.split(separator: 0x0A) {
                if let record = try? JSONSerialization.jsonObject(with: line) as? Record {
                    visit(record)
                }
            }
        }
    }
}
