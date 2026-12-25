import Foundation

public enum LocalQwenModel: String, Codable, CaseIterable, Sendable {
    case small = "mlx-community/Qwen3-ASR-0.6B-8bit"
    case large = "mlx-community/Qwen3-ASR-1.7B-8bit"

    public var label: String { self == .small ? "0.6B" : "1.7B" }
}

public enum LocalQwenSource: String, Codable, Sendable { case mirror, official }
public enum LocalQwenMode: String, Codable, Sendable { case managed, endpoint }

public struct LocalQwenConfiguration: Sendable {
    public let mode: LocalQwenMode
    public let model: LocalQwenModel
    public let preview: Bool
    public let endpoint: String
    public let endpointModel: String
    public let apiKey: String

    public init(config: AppConfig, apiKey: String = "") {
        mode = config.localQwenMode
        model = config.localQwenModel
        preview = config.localQwenPreview
        endpoint = config.localQwenEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        endpointModel = config.localQwenEndpointModel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public actor LocalQwenASR: ASREngine {
    private let config: LocalQwenConfiguration
    private let runtime: LocalQwenRuntimeManager
    private let session: URLSession
    private var audio = Data()
    private var partial: (@Sendable (String) -> Void)?
    private var previewTask: Task<Void, Never>?
    private var previewSize = 0
    private var previewText: String?
    private var active = false

    public init(configuration: LocalQwenConfiguration, runtime: LocalQwenRuntimeManager = .shared,
                session: URLSession = .shared) {
        config = configuration
        self.runtime = runtime
        self.session = session
    }

    public func startSession(onPartial: @escaping @Sendable (String) -> Void,
                             onError: @escaping @Sendable (Error) -> Void) async throws {
        audio = Data()
        previewSize = 0
        previewText = nil
        active = true
        partial = onPartial
        if config.mode == .managed {
            if await MainActor.run(body: { runtime.installing }) {
                throw SpeechEngineError("正在安装本地引擎，请等安装完成后再试。")
            }
            try await runtime.warm(config.model)
        }
    }

    public func sendAudioFrame(_ pcmData: Data) async throws {
        guard active else { throw CancellationError() }
        audio.append(pcmData)
        // At most one preview in flight. Long recordings get one full pass at release.
        guard config.mode == .managed, config.preview, previewTask == nil,
              audio.count <= 32_000 * 30, audio.count - previewSize >= 38_400 else { return }
        previewSize = audio.count
        previewText = nil
        let snapshot = audio
        previewTask = Task {
            let value = try? await runtime.preview(snapshot, model: config.model)
            guard !Task.isCancelled else { return }
            previewTask = nil
            if active, let value, !value.isEmpty {
                previewText = value
                partial?(value)
            }
        }
    }

    public func finishSession() async throws -> String {
        guard active, !audio.isEmpty else { return "" }
        if audio.count > previewSize {
            previewTask?.cancel()
        } else if audio.count == previewSize {
            await previewTask?.value
        }
        let data = audio
        active = false
        previewTask = nil
        audio = Data()
        partial = nil
        try Task.checkCancellation()
        switch config.mode {
        case .managed:
            if data.count == previewSize, let previewText { return previewText }
            return try await runtime.transcribe(data, model: config.model)
        case .endpoint:
            let request = try Self.multipartRequest(configuration: config, pcm: data)
            let (body, response) = try await session.data(for: request)
            let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  let text = json?["text"] as? String else {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                let message = (json?["error"] as? [String: Any])?["message"] as? String
                throw SpeechEngineError("ASR HTTP \(status) · \(message ?? "请检查服务地址、模型和密钥。")")
            }
            return text
        }
    }

    public func cancelSession() async {
        active = false
        previewTask?.cancel()
        previewTask = nil
        partial = nil
        audio = Data()
    }

    public func testConnection() async throws -> ASRConnectionTestResult {
        let start = Date()
        try await startSession(onPartial: { _ in }, onError: { _ in })
        try await sendAudioFrame(Data(count: 6400))
        _ = try await finishSession()
        let label = config.mode == .managed ? "MLX \(config.model.label)" : "自定义 ASR"
        return .init(successMessage: "\(label) 测试通过", latencyMs: Int(-start.timeIntervalSinceNow * 1000))
    }

    public static func wav(_ pcm: Data) -> Data {
        var data = Data("RIFF".utf8)
        func put<T: FixedWidthInteger>(_ number: T) {
            withUnsafeBytes(of: number.littleEndian) { data.append(contentsOf: $0) }
        }
        put(UInt32(pcm.count + 36))
        data.append(Data("WAVEfmt ".utf8))
        put(UInt32(16))
        put(UInt16(1))
        put(UInt16(1))
        put(UInt32(16000))
        put(UInt32(32000))
        put(UInt16(2))
        put(UInt16(16))
        data.append(Data("data".utf8))
        put(UInt32(pcm.count))
        data.append(pcm)
        return data
    }

    public static func multipartRequest(configuration: LocalQwenConfiguration, pcm: Data,
                                        boundary: String = UUID().uuidString) throws -> URLRequest {
        guard var url = URL(string: configuration.endpoint), url.host != nil,
              ["https", "http"].contains(url.scheme), !configuration.endpointModel.isEmpty else {
            throw SpeechEngineError("请填写有效的 HTTP(S) 转写地址与服务模型名。")
        }
        if url.path.isEmpty || url.path == "/" { url.appendPathComponent("v1/audio/transcriptions") }
        else if url.lastPathComponent == "v1" { url.appendPathComponent("audio/transcriptions") }
        var request = URLRequest(url: url, timeoutInterval: 90)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !configuration.apiKey.isEmpty {
            request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        }
        var body = Data()
        func line(_ text: String) { body.append(Data((text + "\r\n").utf8)) }
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"model\"")
        line("")
        line(configuration.endpointModel)
        line("--\(boundary)")
        line("Content-Disposition: form-data; name=\"file\"; filename=\"speech.wav\"")
        line("Content-Type: audio/wav")
        line("")
        body.append(wav(pcm))
        line("")
        line("--\(boundary)--")
        request.httpBody = body
        return request
    }
}
