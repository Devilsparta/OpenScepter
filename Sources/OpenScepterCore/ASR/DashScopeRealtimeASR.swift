import Foundation

public struct SpeechEngineError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public struct DashScopeConfiguration: Sendable {
    public static let beijing = "wss://dashscope.aliyuncs.com/api-ws/v1/realtime"
    public static let singapore = "wss://dashscope-intl.aliyuncs.com/api-ws/v1/realtime"
    public static let defaultModel = "qwen3-asr-flash-realtime"
    public let endpoint: String
    public let model: String
    public let apiKey: String
    public let language: String

    public init(endpoint: String = beijing, model: String = defaultModel, apiKey: String, language: String = "") {
        self.endpoint = endpoint
        self.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.language = language.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func request() throws -> URLRequest {
        guard !apiKey.isEmpty else { throw SpeechEngineError("请填写对应地域的百炼 API Key。") }
        guard var components = URLComponents(string: endpoint), components.scheme == "wss",
              components.host != nil, !model.isEmpty else { throw SpeechEngineError("请检查百炼地址和模型名称。") }
        var query = (components.queryItems ?? []).filter { $0.name != "model" }
        query.append(URLQueryItem(name: "model", value: model))
        components.queryItems = query
        guard let url = components.url else { throw SpeechEngineError("百炼 WebSocket 地址无效。") }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("realtime=v1", forHTTPHeaderField: "OpenAI-Beta")
        return request
    }

    public func update() throws -> String {
        var transcription = ["model": model]
        if !language.isEmpty { transcription["language"] = language }
        let session: [String: Any] = [
            "modalities": ["text"], "input_audio_format": "pcm", "sample_rate": 16000,
            "input_audio_transcription": transcription,
            "turn_detection": ["type": "server_vad", "threshold": 0.45, "silence_duration_ms": 1400]
        ]
        return try Self.event("session.update", ["session": session])
    }

    static func event(_ type: String, _ fields: [String: Any] = [:]) throws -> String {
        var json = fields
        json["event_id"] = "event_\(UUID().uuidString)"
        json["type"] = type
        return String(decoding: try JSONSerialization.data(withJSONObject: json), as: UTF8.self)
    }

    public static func append(_ data: Data) throws -> String {
        try event("input_audio_buffer.append", ["audio": data.base64EncodedString()])
    }
}

/// Each text event replaces the in-progress sentence. Only completed items are permanent.
public struct DashScopeTranscript {
    public private(set) var confirmed = ""
    private var draft = ""
    private var completed = Set<String>()
    public private(set) var ready = false
    public private(set) var finished = false
    public var text: String { confirmed + draft }
    public init() {}

    @discardableResult
    public mutating func receive(_ data: Data) throws -> String? {
        guard let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = fields["type"] as? String else { throw SpeechEngineError("百炼返回了无效事件。") }
        let item = fields["item_id"] as? String
        switch type {
        case "session.updated": ready = true
        case "session.finished": finished = true
        case "conversation.item.input_audio_transcription.text":
            if let item, completed.contains(item) { return nil }
            draft = (fields["text"] as? String ?? "") + (fields["stash"] as? String ?? "")
            return text
        case "conversation.item.input_audio_transcription.completed":
            if let item, !completed.insert(item).inserted { return nil }
            confirmed += fields["transcript"] as? String ?? draft
            draft = ""
            return text
        case "error", "conversation.item.input_audio_transcription.failed":
            let error = fields["error"] as? [String: Any] ?? fields
            let code = error["code"] as? String ?? "ASR"
            let message = error["message"] as? String ?? "请检查密钥、地域和模型权限。"
            throw SpeechEngineError("百炼 \(code) · \(message)")
        default: break
        }
        return nil
    }
}

protocol DashScopeSocket: AnyObject, Sendable {
    var response: URLResponse? { get }
    var closeCode: URLSessionWebSocketTask.CloseCode { get }
    func resume()
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?)
}

extension URLSessionWebSocketTask: DashScopeSocket {}

public actor DashScopeRealtimeASR: ASREngine {
    private let config: DashScopeConfiguration
    private let open: @Sendable (URLRequest) -> DashScopeSocket
    private var socket: DashScopeSocket?
    private var receiver: Task<Void, Never>?
    private var transcript = DashScopeTranscript()
    private var failure: Error?
    private var finishing = false
    private var socketClosedAfterFinal = false

    public init(configuration: DashScopeConfiguration, session: URLSession = .shared) {
        config = configuration
        open = { session.webSocketTask(with: $0) }
    }

    init(configuration: DashScopeConfiguration, open: @escaping @Sendable (URLRequest) -> DashScopeSocket) {
        config = configuration
        self.open = open
    }

    public func startSession(onPartial: @escaping @Sendable (String) -> Void,
                             onError: @escaping @Sendable (Error) -> Void) async throws {
        close()
        failure = nil
        finishing = false
        socketClosedAfterFinal = false
        transcript = DashScopeTranscript()
        let ws = open(try config.request())
        socket = ws
        ws.resume()
        do {
            try await ws.send(.string(config.update()))
            receiver = Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let message = try await ws.receive()
                        guard let self else { break }
                        let data: Data
                        switch message {
                        case .string(let value): data = Data(value.utf8)
                        case .data(let value): data = value
                        @unknown default: continue
                        }
                        if try await self.accept(data, from: ws, onPartial: onPartial) { break }
                    }
                } catch {
                    if !Task.isCancelled, await self?.record(error, from: ws) == true { onError(error) }
                }
            }
            try await wait(for: ws, finishing: false, seconds: 10)
        } catch {
            if socket === ws { close() }
            if let status = (ws.response as? HTTPURLResponse)?.statusCode, status >= 400 {
                throw SpeechEngineError("百炼 HTTP \(status) · 请检查密钥、地域和模型权限。")
            }
            throw error
        }
    }

    private func accept(_ data: Data, from ws: DashScopeSocket,
                        onPartial: @Sendable (String) -> Void) throws -> Bool {
        guard socket === ws else { return true }
        if let value = try transcript.receive(data) { onPartial(value) }
        return transcript.finished
    }

    private func record(_ error: Error, from ws: DashScopeSocket) -> Bool {
        guard socket === ws else { return false }
        // A peer may close normally after the final completed item, before session.finished.
        if finishing, ws.closeCode == .normalClosure, !transcript.confirmed.isEmpty,
           transcript.confirmed == transcript.text, !(error is SpeechEngineError) {
            socketClosedAfterFinal = true
            return false
        }
        failure = error
        return true
    }

    private func wait(for ws: DashScopeSocket, finishing: Bool, seconds: Int) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while socket === ws {
            if let failure { throw failure }
            if finishing ? (transcript.finished || socketClosedAfterFinal) : transcript.ready { return }
            if ContinuousClock.now >= deadline {
                if finishing && !transcript.text.isEmpty { return }
                throw SpeechEngineError("百炼等待\(finishing ? "最终结果" : "连接确认")超时。")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw CancellationError()
    }

    public func sendAudioFrame(_ pcmData: Data) async throws {
        if let failure { throw failure }
        guard let socket else { throw CancellationError() }
        if !pcmData.isEmpty { try await socket.send(.string(DashScopeConfiguration.append(pcmData))) }
    }

    public func finishSession() async throws -> String {
        guard let ws = socket else { throw CancellationError() }
        defer { if socket === ws { close() } }
        if let failure { throw failure }
        finishing = true
        // The server commits VAD turns. Manual input_audio_buffer.commit is forbidden here.
        try await ws.send(.string(DashScopeConfiguration.event("session.finish")))
        try await wait(for: ws, finishing: true, seconds: 6)
        return transcript.text
    }

    private func close() {
        receiver?.cancel()
        receiver = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
    }

    public func cancelSession() async { close() }

    public func testConnection() async throws -> ASRConnectionTestResult {
        let start = Date()
        defer { close() }
        try await startSession(onPartial: { _ in }, onError: { _ in })
        for _ in 0..<2 { try await sendAudioFrame(Data(count: 3200)) }
        _ = try await finishSession()
        guard transcript.finished else { throw SpeechEngineError("百炼未确认会话结束。") }
        return ASRConnectionTestResult(successMessage: "百炼连接正常", latencyMs: Int(-start.timeIntervalSinceNow * 1000))
    }
}
