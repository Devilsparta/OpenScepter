import Foundation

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

    func acquire() -> Int? {
        lock.withLock {
            switch phase {
            case .closed: break
            case .open(let until) where now() >= until: phase = .halfOpen
            default: return nil
            }
            return generation
        }
    }

    func finish(_ ticket: Int, success: Bool?) {
        lock.withLock {
            guard ticket == generation else { return }
            guard let success else {
                if phase == .halfOpen { phase = .open(until: now()) }
                return
            }
            if success {
                failures = 0
                phase = .closed
            } else {
                failures += 1
                if failures >= 2 {
                    phase = .open(until: now().addingTimeInterval(300))
                    generation &+= 1
                }
            }
        }
    }
}

public struct DualCloudLLMRouter: Sendable {
    public static let singleTimeout: TimeInterval = 12
    public let primary: MouthpieceConfiguration
    public let backup: MouthpieceConfiguration?
    public let primaryTimeout: TimeInterval
    let breaker: LLMCircuitBreaker

    public init(config: AppConfig, credentials: CredentialsConfig, breaker: LLMCircuitBreaker = LLMCircuitBreaker()) {
        self.init(
            primary: .init(config: config, credentials: credentials),
            backup: config.backupLLMEnabled ? .init(config: config, credentials: credentials, backup: true) : nil,
            primaryTimeout: config.llmPrimaryTimeoutSeconds, breaker: breaker
        )
    }

    public init(primary: MouthpieceConfiguration, backup: MouthpieceConfiguration? = nil,
                primaryTimeout: TimeInterval = 6, breaker: LLMCircuitBreaker = LLMCircuitBreaker()) {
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

    func route(reset: @Sendable () async -> Void,
               operation: @escaping @Sendable (MouthpieceConfiguration, TimeInterval) async throws -> String
    ) async throws -> String {
        try Task.checkCancellation()
        guard let backup else {
            let result = try await Self.withDeadline(primaryTimeout) { try await operation(primary, primaryTimeout) }
            breaker.resetIfCurrent(primary)
            return result
        }
        if primary.isReady, let ticket = breaker.acquire() {
            do {
                let result = try await Self.withDeadline(primaryTimeout) { try await operation(primary, primaryTimeout) }
                breaker.finish(ticket, success: true)
                return result
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled
                guard !cancelled, Self.eligible(error) || breaker.state == .halfOpen else {
                    breaker.finish(ticket, success: nil)
                    throw error
                }
                breaker.finish(ticket, success: false)
                await reset()
            }
        }
        return try await Self.withDeadline(Self.singleTimeout) { try await operation(backup, Self.singleTimeout) }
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
