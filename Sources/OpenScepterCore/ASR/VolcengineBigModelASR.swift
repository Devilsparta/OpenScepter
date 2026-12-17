import Foundation

public struct VolcengineASRConfiguration: Equatable, Sendable {
    public let endpoint: String
    public let appKey: String
    public let accessKey: String
    public let resourceId: String
    public let hotwords: [String]
    public let uid: String
    public let enableDDC: Bool

    public init(
        endpoint: String = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
        appKey: String,
        accessKey: String,
        resourceId: String = "volc.seedasr.sauc.duration",
        hotwords: [String] = [],
        uid: String = "openscepter-mac",
        enableDDC: Bool = false
    ) {
        self.endpoint = endpoint
        self.appKey = appKey
        self.accessKey = accessKey
        self.resourceId = resourceId
        self.hotwords = hotwords
        self.uid = uid
        self.enableDDC = enableDDC
    }
}

/// Live WebSocket streaming client for Volcengine Doubao Streaming Speech Large Model 2.0 (V3 SAUC).
public final class VolcengineBigModelASR: ASRProvider {
    private let configuration: VolcengineASRConfiguration
    private let session: URLSession

    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var latestText: String = ""
    private var isCancelled: Bool = false
    private var finalContinuation: CheckedContinuation<String, Error>?
    private var terminalResult: Result<String, Error>?

    public init(
        configuration: VolcengineASRConfiguration,
        session: URLSession = .shared
    ) {
        self.configuration = configuration
        self.session = session
    }

    public static func makeWebSocketRequest(
        configuration: VolcengineASRConfiguration,
        connectId: String = UUID().uuidString
    ) throws -> URLRequest {
        let trimmedApp = configuration.appKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccess = configuration.accessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedApp.isEmpty, !trimmedAccess.isEmpty else {
            throw VolcengineASRError.missingCredentials
        }
        guard let url = URL(string: configuration.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme == "wss" || url.scheme == "ws" else {
            throw VolcengineASRError.invalidEndpoint(configuration.endpoint)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue(trimmedApp, forHTTPHeaderField: "X-Api-App-Key")
        request.setValue(trimmedAccess, forHTTPHeaderField: "X-Api-Access-Key")
        request.setValue(configuration.resourceId.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(connectId, forHTTPHeaderField: "X-Api-Connect-Id")
        return request
    }

    public func startSession(
        onPartial: @escaping @Sendable (String) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async throws {
        await cancelSession()

        let request = try Self.makeWebSocketRequest(configuration: configuration)
        let fullClientFrame = try VolcengineProtocol.encodeFullClientRequest(
            uid: configuration.uid,
            hotwords: configuration.hotwords,
            enableDDC: configuration.enableDDC
        )

        let task = session.webSocketTask(with: request)
        lock.withLock {
            self.webSocketTask = task
            self.latestText = ""
            self.isCancelled = false
            self.terminalResult = nil
            self.finalContinuation = nil
        }

        task.resume()

        // Send initial Full Client Request packet.
        try await task.send(.data(fullClientFrame))

        // Start continuous receive loop.
        let recvLoop = Task<Void, Never> { [weak self] in
            guard let self else { return }
            await self.runReceiveLoop(task: task, onPartial: onPartial, onError: onError)
        }
        lock.withLock {
            self.receiveTask = recvLoop
        }
    }

    public func sendAudioFrame(_ pcmData: Data) async throws {
        let task: URLSessionWebSocketTask? = lock.withLock { webSocketTask }
        guard let task else {
            throw VolcengineASRError.sessionNotStarted
        }
        guard !pcmData.isEmpty else { return }
        let packet = VolcengineProtocol.encodeAudioFrame(pcmData)
        try await task.send(.data(packet))
    }

    public func finishSession() async throws -> String {
        let task: URLSessionWebSocketTask? = lock.withLock { webSocketTask }
        guard let task else {
            throw VolcengineASRError.sessionNotStarted
        }

        // Send Audio-Only final tail packet (`[0x11, 0x22, 0x00, 0x00]` + 4B `0`).
        let finalFrame = VolcengineProtocol.encodeFinalAudioFrame()
        try? await task.send(.data(finalFrame))

        // Wait for server final frame with a safety timeout so the UI never hangs indefinitely.
        let resultText: String = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { [weak self] in
                guard let self else { return "" }
                return try await self.waitForFinalResult()
            }
            group.addTask { [weak self] in
                try await Task.sleep(nanoseconds: 5_000_000_000)
                return self?.currentLatestText() ?? ""
            }
            let first = try await group.next() ?? ""
            group.cancelAll()
            return first
        }

        cleanupConnection()
        return resultText
    }

    public func cancelSession() async {
        let (continuation, task, recv) = lock.withLock {
            () -> (CheckedContinuation<String, Error>?, URLSessionWebSocketTask?, Task<Void, Never>?) in
            isCancelled = true
            let cont = finalContinuation
            finalContinuation = nil
            let ws = webSocketTask
            webSocketTask = nil
            let loop = receiveTask
            receiveTask = nil
            return (cont, ws, loop)
        }

        recv?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        continuation?.resume(returning: "")
    }

    /// Tests authentication, endpoint reachability, and Resource ID by sending the Full Client
    /// Request followed by 200ms of silence PCM and the final tail packet.
    public func testConnection() async throws -> ASRConnectionTestResult {
        let start = CFAbsoluteTimeGetCurrent()
        let request = try Self.makeWebSocketRequest(configuration: configuration)
        let fullClientFrame = try VolcengineProtocol.encodeFullClientRequest(
            uid: configuration.uid,
            hotwords: []
        )
        let task = session.webSocketTask(with: request)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        // 1. Send Full Client Request
        try await task.send(.data(fullClientFrame))

        // 2. Send 200ms silence PCM (16000Hz * 2B * 0.2s = 6400 bytes)
        let silence200ms = Data(count: 6_400)
        try await task.send(.data(VolcengineProtocol.encodeAudioFrame(silence200ms)))

        // 3. Send Final Tail Packet
        try await task.send(.data(VolcengineProtocol.encodeFinalAudioFrame()))

        // 4. Wait for first server frame (either valid Full Server Response or Server Error)
        while true {
            let message = try await task.receive()
            switch message {
            case .data(let frameData):
                let parsed = try VolcengineProtocol.decodeServerFrame(frameData)
                switch parsed {
                case .fullResponse:
                    let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                    return ASRConnectionTestResult(
                        successMessage: "连接与鉴权成功（Resource ID: \(configuration.resourceId)）",
                        latencyMs: elapsedMs
                    )
                case .serverError(let code, let msg):
                    throw VolcengineASRError.serverError(code: code, message: msg)
                case .ignored:
                    continue
                }
            case .string(let text):
                throw VolcengineASRError.malformedFrame("收到非预期的文本帧：\(text)")
            @unknown default:
                continue
            }
        }
    }

    // MARK: - Internal Helpers

    private func runReceiveLoop(
        task: URLSessionWebSocketTask,
        onPartial: @escaping @Sendable (String) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard case .data(let frameData) = message else { continue }
                let parsed = try VolcengineProtocol.decodeServerFrame(frameData)
                switch parsed {
                case .fullResponse(let response):
                    if !response.text.isEmpty {
                        lock.withLock {
                            latestText = response.text
                        }
                        onPartial(response.text)
                    }
                    if response.isFinal {
                        let finalText = response.text.isEmpty ? currentLatestText() : response.text
                        resolveTerminal(.success(finalText))
                        return
                    }
                case .serverError(let code, let msg):
                    let err = VolcengineASRError.serverError(code: code, message: msg)
                    resolveTerminal(.failure(err))
                    onError(err)
                    return
                case .ignored:
                    continue
                }
            } catch {
                let cancelled = lock.withLock { isCancelled }
                if cancelled || Task.isCancelled {
                    return
                }
                let fallback = currentLatestText()
                if !fallback.isEmpty {
                    resolveTerminal(.success(fallback))
                } else {
                    resolveTerminal(.failure(error))
                    onError(error)
                }
                return
            }
        }
    }

    private func waitForFinalResult() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let existing: Result<String, Error>? = lock.withLock {
                if let result = terminalResult {
                    return result
                }
                finalContinuation = continuation
                return nil
            }
            if let existing {
                continuation.resume(with: existing)
            }
        }
    }

    private func resolveTerminal(_ result: Result<String, Error>) {
        let continuation: CheckedContinuation<String, Error>? = lock.withLock {
            guard terminalResult == nil else {
                return nil
            }
            terminalResult = result
            let cont = finalContinuation
            finalContinuation = nil
            return cont
        }

        continuation?.resume(with: result)
    }

    private func currentLatestText() -> String {
        lock.withLock { latestText }
    }

    private func cleanupConnection() {
        let (task, recv) = lock.withLock { () -> (URLSessionWebSocketTask?, Task<Void, Never>?) in
            let ws = webSocketTask
            webSocketTask = nil
            let loop = receiveTask
            receiveTask = nil
            return (ws, loop)
        }

        recv?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
    }
}
