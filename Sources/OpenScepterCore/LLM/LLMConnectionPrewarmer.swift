import Foundation

public enum LLMConnectionPool {
    /// Keep probes and streaming POSTs in the same URLSession so URLSession can
    /// reuse TLS connections and multiplex HTTP/2 when the server supports it.
    public static let sharedSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: configuration)
    }()
}

public final class LLMConnectionPrewarmer: @unchecked Sendable {
    public static let shared = LLMConnectionPrewarmer()
    public static let prewarmCooldownSeconds: TimeInterval = 15.0

    private let session: URLSession?
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var lastActivity: [String: TimeInterval] = [:]
    private var inFlight: Set<String> = []

    public convenience init(session: URLSession? = nil) {
        self.init(session: session, now: { ProcessInfo.processInfo.systemUptime })
    }

    init(session: URLSession?, now: @escaping @Sendable () -> TimeInterval) {
        self.session = session
        self.now = now
    }

    private static func origin(for url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        guard (1...65535).contains(port) else { return nil }
        return "\(scheme)://\(host):\(port)"
    }

    public func recordActiveTraffic(for baseURL: String) {
        guard let url = MouthpieceRequestBuilder.normalizeChatCompletionsURL(baseURL),
              let origin = Self.origin(for: url) else { return }
        lock.withLock { lastActivity[origin] = now() }
    }

    /// The key only gates the probe. Never send credentials or inference data.
    @discardableResult
    public func prewarmIfNeeded(baseURL: String, apiKey: String) -> Task<Void, Never>? {
        guard !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let url = MouthpieceRequestBuilder.normalizeChatCompletionsURL(baseURL),
              let origin = Self.origin(for: url) else { return nil }

        let shouldStart = lock.withLock {
            if let last = lastActivity[origin], now() - last < Self.prewarmCooldownSeconds {
                return false
            }
            return inFlight.insert(origin).inserted
        }
        guard shouldStart else { return nil }

        return Task {
            defer { lock.withLock { _ = inFlight.remove(origin) } }
            // Initialize the pool off the recording path, even on the first key press.
            let session = self.session ?? LLMConnectionPool.sharedSession
            var request = URLRequest(url: url, timeoutInterval: 4.0)
            request.httpMethod = "HEAD"
            request.httpBody = nil
            guard let (_, response) = try? await session.data(for: request, delegate: ProbeDelegate()),
                  response is HTTPURLResponse else { return }
            // Even a 401/404/405 means the server answered on this connection.
            lock.withLock { lastActivity[origin] = now() }
        }
    }

    /// A redirect already proves reachability. Do not probe another endpoint.
    private final class ProbeDelegate: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }
    }
}
