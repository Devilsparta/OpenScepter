import Foundation
import os

public enum LLMRouteKind: String, Codable, Equatable, Sendable {
    case primary, backup, fallbackRaw = "fallback_raw"
}

public struct LLMExecutionMetadata: Equatable, Sendable {
    public let route: LLMRouteKind
    public let host: String
    public let model: String
    /// Total elapsed time, including any failed primary attempt.
    public let latencyMs: Int
    public let failoverReason: String?
    public let circuitState: String

    fileprivate var logFields: String {
        "route=\(route.rawValue) host=\(host) model=\(model) latencyMs=\(latencyMs) breaker=\(circuitState)"
    }
}

private extension LLMCircuitBreaker.State {
    var logValue: String {
        switch self {
        case .closed: return "closed"
        case .open: return "open"
        case .halfOpen: return "half_open"
        }
    }
}

/// Shared across turns and rewrite modes. A ticket prevents late results from
/// previous settings or a previous circuit cycle from changing the new state.
public final class LLMCircuitBreaker: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case closed, open(until: Date), halfOpen
    }

    private let lock = NSLock()
    private let now: @Sendable () -> Date
    private var identity: (String, String, String)?
    private var generation = 0
    private var failures = 0
    private var phase = State.closed

    public init(now: @escaping @Sendable () -> Date = { Date() }) { self.now = now }

    public var state: State { lock.withLock { phase } }
    public var consecutiveFailures: Int { lock.withLock { failures } }

    public func configure(_ primary: MouthpieceConfiguration) {
        lock.withLock {
            let key = (primary.baseURL, primary.model, primary.apiKey)
            if let identity, identity == key { return }
            identity = key
            close()
        }
    }

    public func reset() { lock.withLock { close() } }

    func resetIfCurrent(_ primary: MouthpieceConfiguration) {
        lock.withLock {
            guard let identity, identity == (primary.baseURL, primary.model, primary.apiKey) else { return }
            close()
        }
    }

    private func close() {
        generation &+= 1
        failures = 0
        phase = .closed
    }

    fileprivate var skipPrimary: Bool {
        lock.withLock {
            switch phase {
            case .closed: return false
            case .open(let until): return now() < until
            case .halfOpen: return true
            }
        }
    }

    struct Ticket {
        let generation: Int
        let isProbe: Bool
    }

    static let cooldown: TimeInterval = 300

    func acquire() -> Ticket? {
        lock.withLock {
            switch phase {
            case .closed: break
            case .open(let until) where now() >= until: phase = .halfOpen
            default: return nil
            }
            return Ticket(generation: generation, isProbe: phase == .halfOpen)
        }
    }

    /// Snapshot under the same lock so late completions cannot report spurious transitions.
    @discardableResult
    func finish(_ ticket: Ticket, success: Bool?) -> (state: State, failures: Int)? {
        lock.withLock {
            guard ticket.generation == generation else { return nil }
            guard let success else {
                if phase == .halfOpen { phase = .open(until: now()) }
                return nil
            }
            if success {
                failures = 0
                phase = .closed
            } else {
                failures += 1
                if failures >= 2 {
                    phase = .open(until: now().addingTimeInterval(Self.cooldown))
                    generation &+= 1
                }
            }
            return (phase, failures)
        }
    }
}

public struct DualCloudLLMRouter: Sendable {
    public static let singleTimeout: TimeInterval = 12
    public let primary: MouthpieceConfiguration
    public let backup: MouthpieceConfiguration?
    public let primaryTimeout: TimeInterval
    let breaker: LLMCircuitBreaker
    private static let logger = Logger(subsystem: "com.openscepter.app", category: "DualCloudLLM")
    private let logSink: (@Sendable (String) -> Void)?

    public init(config: AppConfig, credentials: CredentialsConfig, breaker: LLMCircuitBreaker = LLMCircuitBreaker()) {
        self.init(
            primary: .init(config: config, credentials: credentials),
            backup: config.backupLLMEnabled ? .init(config: config, credentials: credentials, backup: true) : nil,
            primaryTimeout: config.llmPrimaryTimeoutSeconds, breaker: breaker
        )
    }

    public init(primary: MouthpieceConfiguration, backup: MouthpieceConfiguration? = nil,
                primaryTimeout: TimeInterval = 6, breaker: LLMCircuitBreaker = LLMCircuitBreaker(),
                logSink: (@Sendable (String) -> Void)? = nil) {
        self.logSink = logSink
        self.primary = primary
        self.backup = backup?.isReady == true ? backup : nil
        self.primaryTimeout = self.backup == nil ? Self.singleTimeout :
            (primaryTimeout.isFinite ? min(30, max(2, primaryTimeout)) : 6)
        self.breaker = breaker
        breaker.configure(primary)
    }

    public var activeEndpoint: MouthpieceConfiguration {
        if let backup, breaker.skipPrimary || !primary.isReady { return backup }
        return primary
    }

    static func eligible(_ error: Error) -> Bool {
        switch error {
        case let url as URLError: return url.code != .cancelled
        case MouthpieceError.httpError(let code, _):
            return [401, 403, 429].contains(code) || (500...599).contains(code)
        case MouthpieceError.emptyResponse: return true
        default: return false
        }
    }

    public static func sanitizedReason(for error: Error) -> String {
        switch error {
        case let url as URLError: return url.code == .timedOut ? "timeout" : "network_error"
        case MouthpieceError.httpError(let code, _): return "http_\(code)"
        case MouthpieceError.emptyResponse: return "empty_response"
        case MouthpieceError.missingAPIKey: return "missing_api_key"
        case MouthpieceError.invalidBaseURL: return "invalid_base_url"
        default: return "unknown_error"
        }
    }

    static func validatedReason(_ code: String) -> String {
        switch code {
        case "timeout", "network_error", "empty_response", "missing_api_key", "invalid_base_url",
             "circuit_open", "primary_unconfigured": return code
        default:
            if code.hasPrefix("http_"), let status = Int(code.dropFirst(5)), (100...599).contains(status) {
                return "http_\(status)"
            }
            return "unknown_error"
        }
    }

    public static func sanitizedHost(for baseURL: String) -> String {
        guard let url = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host?.lowercased(), !host.isEmpty, host.utf8.count <= 253,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".-:[]".contains($0)) }),
              !host.split(separator: ".").contains(where: { $0.hasPrefix("sk-") }) else { return "unknown" }
        return host
    }

    // Model IDs are user-editable. Exclude free text, URLs, headers and pasted credentials.
    static func sanitizedModel(_ value: String) -> String? {
        let id = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.utf8.count <= 128, !id.contains("//"),
              !id.lowercased().hasPrefix("sk-"), !id.lowercased().contains("authorization:"),
              id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-._/:".contains($0)) })
        else { return nil }
        return id
    }

    private func redactingKeys(_ value: String) -> String {
        for key in [primary.apiKey, backup?.apiKey ?? ""] {
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.caseInsensitiveCompare(key) == .orderedSame ||
                (key.count >= 6 && value.range(of: key, options: .caseInsensitive) != nil) {
                return "unknown"
            }
        }
        return value
    }

    private func log(_ line: String) {
        if let logSink { logSink(line) }
        else { Self.logger.notice("\(line, privacy: .public)") }
    }

    private func metadata(_ route: LLMRouteKind, endpoint: MouthpieceConfiguration?, latencyMs: Int,
                          reason: String?, state: LLMCircuitBreaker.State) -> LLMExecutionMetadata {
        LLMExecutionMetadata(route: route, host: redactingKeys(Self.sanitizedHost(for: endpoint?.baseURL ?? "")),
                             model: redactingKeys(Self.sanitizedModel(endpoint?.model ?? "") ?? "unknown"),
                             latencyMs: latencyMs, failoverReason: reason, circuitState: state.logValue)
    }

    @discardableResult
    public func recordFallbackRaw(reason: String, host: String, model: String, latencyMs: Int) -> LLMExecutionMetadata {
        // Bind public log fields to an actual endpoint, never arbitrary caller-supplied text.
        let base = host.contains("://") ? host : "https://\(host)"
        let safeHost = Self.sanitizedHost(for: base)
        let endpoint = [primary, backup].compactMap { $0 }.first {
            Self.sanitizedHost(for: $0.baseURL) == safeHost && $0.model == model
        }
        let code = Self.validatedReason(reason)
        let result = metadata(.fallbackRaw, endpoint: endpoint,
                              latencyMs: max(0, latencyMs), reason: code, state: breaker.state)
        log("event=exhausted \(result.logFields) reason=\(code)")
        return result
    }

    /// Deliver exactly one terminal observation before returning or rethrowing the original error.
    /// Caller cancellation abandons the turn and does not count as a verbatim fallback.
    func route(reset: @Sendable () async -> Void,
               onExecutionMetadata: (@Sendable (LLMExecutionMetadata) -> Void)? = nil,
               operation: @escaping @Sendable (MouthpieceConfiguration, TimeInterval) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        let start = ContinuousClock.now
        func elapsedMs() -> Int {
            let duration = start.duration(to: .now).components
            return Int(duration.seconds * 1000 + duration.attoseconds / 1_000_000_000_000_000)
        }
        func exhausted(_ error: Error, endpoint: MouthpieceConfiguration) {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            let result = recordFallbackRaw(reason: Self.sanitizedReason(for: error), host: endpoint.baseURL,
                                           model: endpoint.model, latencyMs: elapsedMs())
            onExecutionMetadata?(result)
        }

        func runBackup(_ backup: MouthpieceConfiguration, reason: String) async throws -> String {
            do {
                let text = try await Self.withDeadline(Self.singleTimeout) { try await operation(backup, Self.singleTimeout) }
                let result = metadata(.backup, endpoint: backup, latencyMs: elapsedMs(), reason: reason, state: breaker.state)
                log("event=success \(result.logFields) failoverReason=\(reason)")
                onExecutionMetadata?(result)
                return text
            } catch {
                exhausted(error, endpoint: backup)
                throw error
            }
        }

        // Single-cloud requests always use primary and do not participate in the breaker.
        let ticket = backup != nil && primary.isReady ? breaker.acquire() : nil
        if let backup, ticket == nil {
            let reason = primary.isReady ? "circuit_open" : "primary_unconfigured"
            log("event=bypass route=primary latencyMs=0 reason=\(reason) breaker=\(breaker.state.logValue) next=backup")
            return try await runBackup(backup, reason: reason)
        }

        if ticket?.isProbe == true { log("event=probe route=primary breaker=half_open") }
        do {
            let text = try await Self.withDeadline(primaryTimeout) { try await operation(primary, primaryTimeout) }
            let state: LLMCircuitBreaker.State
            if let ticket {
                let outcome = breaker.finish(ticket, success: true)
                state = outcome?.state ?? breaker.state
                if ticket.isProbe, outcome != nil { log("event=recovery route=primary breaker=closed") }
            } else {
                breaker.resetIfCurrent(primary)
                state = .closed
            }
            let result = metadata(.primary, endpoint: primary, latencyMs: elapsedMs(), reason: nil, state: state)
            log("event=success \(result.logFields)")
            onExecutionMetadata?(result)
            return text
        } catch {
            let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
            guard let ticket, let backup, !cancelled, Self.eligible(error) || ticket.isProbe else {
                if let ticket { breaker.finish(ticket, success: nil) }
                exhausted(error, endpoint: primary)
                throw error
            }
            let reason = Self.sanitizedReason(for: error)
            let outcome = breaker.finish(ticket, success: false)
            let failure = metadata(.primary, endpoint: primary, latencyMs: elapsedMs(), reason: reason,
                                   state: outcome?.state ?? breaker.state)
            let failures = outcome?.failures ?? breaker.consecutiveFailures
            log("event=failover \(failure.logFields) reason=\(reason) consecutiveFailures=\(failures) next=backup")
            if case .open = outcome?.state {
                log("event=circuit_open breaker=open cooldownSeconds=\(Int(LLMCircuitBreaker.cooldown)) consecutiveFailures=\(failures)")
            }
            await reset()
            return try await runBackup(backup, reason: reason)
        }
    }

    /// A task group would wait for a stalled transport to acknowledge cancellation.
    /// Race the first result, cancel both tasks and release the caller immediately.
    static func withDeadline<T: Sendable>(_ seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let (stream, continuation) = AsyncStream<Result<T, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let deadline = ContinuousClock.now + .seconds(seconds)
        let timer = Task {
            try await Task.sleep(until: deadline, clock: .continuous)
            continuation.yield(.failure(URLError(.timedOut)))
        }
        let worker = Task {
            do { continuation.yield(.success(try await operation())) }
            catch { continuation.yield(.failure(error)) }
        }
        defer {
            continuation.finish()
            worker.cancel()
            timer.cancel()
        }
        var iterator = stream.makeAsyncIterator()
        guard let result = await iterator.next(), !Task.isCancelled else { throw CancellationError() }
        return try result.get()
    }
}

public enum CloudRewriteFallback: Equatable, Sendable {
    case insert(String)
    case preserve

    public init(mode: MouthpieceMode, transcript: String) {
        switch mode {
        case .generate: self = .insert(transcript)
        case .modify: self = .preserve
        }
    }

    public var toast: String {
        switch self {
        case .insert: return "云端润色超时，已原样上屏"
        case .preserve: return "云端润色超时，已保留原文"
        }
    }
}
