import Foundation
import Testing
@testable import OpenScepterCore

@Suite("v1.6.0 Local VAD, Qwen ASR & compatibility")
struct V160VoiceDetectionAndQwenASRTests {
    private func tone(_ ms: Int, frequency: Double = 540, amplitude: Double = 5000) -> Data {
        let samples = (0..<(16 * ms)).map { i -> Int16 in
            let phase = Double(i) * 2 * .pi * frequency / 16000
            return Int16(amplitude * (sin(phase) + 0.25 * sin(2 * phase)))
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    @Test("Short impacts, steady fan hum and silence stay outside the gate")
    func noise() {
        for sensitivity in VADSensitivity.allCases {
            let gate = VoiceActivityGate(sensitivity: sensitivity)
            for delay in [0, 5, 10, 18] {
                let tap = Data(count: 32 * delay) + tone(44, amplitude: 23000) + Data(count: 3200)
                #expect(gate.process(tap).isEmpty)
            }
            #expect(gate.process(tone(2200, frequency: 90)).isEmpty)
            #expect(gate.process(Data(count: 64_000)).isEmpty)
            #expect(gate.finish().isEmpty)
            #expect(!gate.hasDetectedSpeech)
        }
    }

    @Test("Recover 360 ms of pre-roll, hold 1.8 s, close and reopen without duplicating samples")
    func roll() {
        let gate = VoiceActivityGate()
        let before = tone(600, frequency: 80, amplitude: 100)
        let speech = tone(100)
        #expect(gate.process(before).isEmpty)
        #expect(gate.process(speech.prefix(777)).isEmpty)
        #expect(gate.process(speech.dropFirst(777)) == Data(before.suffix(360 * 32)) + speech)
        #expect(gate.hasDetectedSpeech && gate.isOpen)
        #expect(gate.process(Data(count: 1800 * 32)).count == 1800 * 32)
        #expect(!gate.isOpen)
        #expect(gate.process(Data(count: 3200)).isEmpty)
        #expect(gate.process(speech + Data([1, 2])) == Data(count: 3200) + speech)
        #expect(gate.finish() == Data([1, 2]))
    }

    private actor Spy: ASRProvider {
        var calls = [String]()
        var received = Data()
        func startSession(onPartial: @escaping @Sendable (String) -> Void,
                          onError: @escaping @Sendable (Error) -> Void) async throws { calls.append("start") }
        func sendAudioFrame(_ pcmData: Data) async throws { received.append(pcmData) }
        func finishSession() async throws -> String { calls.append("finish"); return "识别" }
        func cancelSession() async { calls.append("cancel") }
    }

    @Test("A silent gesture never authenticates, uploads audio or requests a transcript")
    func noSubmission() async throws {
        let spy = Spy()
        for voiced in [false, true] {
            let asr = VoiceGatedASR(engine: spy, sensitivity: .balanced)
            try await asr.startSession(onPartial: { _ in }, onError: { _ in })
            let pcm = Data(count: 3200) + tone(voiced ? 200 : 20) + Data([1, 2])
            try await asr.sendAudioFrame(pcm)
            let result = try await asr.finishSession()
            #expect(result == (voiced ? "识别" : ""))
            #expect(await spy.calls == (voiced ? ["start", "finish"] : []))
            #expect(await spy.received == (voiced ? pcm : Data()))
        }
    }

    private func json(_ text: String) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test("DashScope regional URL, authentication, session configuration and PCM")
    func configuration() throws {
        let cfg = DashScopeConfiguration(endpoint: DashScopeConfiguration.singapore, apiKey: " abc ", language: "zh")
        let request = try cfg.request()
        #expect(request.url?.absoluteString == "wss://dashscope-intl.aliyuncs.com/api-ws/v1/realtime?model=qwen3-asr-flash-realtime")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
        #expect(request.value(forHTTPHeaderField: "OpenAI-Beta") == "realtime=v1")
        let update = try json(cfg.update())
        #expect(update["type"] as? String == "session.update")
        let session = try #require(update["session"] as? [String: Any])
        #expect(session["sample_rate"] as? Int == 16000)
        #expect(session["input_audio_format"] as? String == "pcm")
        #expect((session["input_audio_transcription"] as? [String: String])?["language"] == "zh")
        let vad = try #require(session["turn_detection"] as? [String: Any])
        #expect(vad["type"] as? String == "server_vad")
        #expect(vad["threshold"] as? Double == 0.45)
        #expect(vad["silence_duration_ms"] as? Int == 1400)
        let append = try json(DashScopeConfiguration.append(Data([1, 2, 3])))
        #expect(append["audio"] as? String == "AQID")
        #expect(throws: SpeechEngineError.self) { try DashScopeConfiguration(apiKey: " ").request() }
    }

    @Test("Draft revisions, stash, multi-turn completion, duplicates and errors")
    func events() throws {
        var state = DashScopeTranscript()
        func event(_ name: String, _ item: String, _ fields: String) throws -> String? {
            let json = #"{"type":"conversation.item.input_audio_transcription.\#(name)","item_id":"\#(item)",\#(fields)}"#
            return try state.receive(Data(json.utf8))
        }
        let partial = try event("text", "a", #""text":"我","stash":"在""#)
        #expect(partial == "我在")
        _ = try event("completed", "a", #""transcript":"我在家。""#)
        _ = try event("completed", "a", #""transcript":"我在家。""#)
        let second = try event("text", "b", #""text":"你","stash":"呢""#)
        #expect(second == "我在家。你呢")
        _ = try event("completed", "b", #""transcript":"你呢？""#)
        #expect(state.text == "我在家。你呢？")
        do {
            try state.receive(Data(#"{"type":"error","error":{"code":"Denied","message":"bad key"}}"#.utf8))
            Issue.record("Expected a service error")
        } catch {
            #expect(error.localizedDescription.contains("Denied · bad key"))
        }
    }

    private final class MockSocket: DashScopeSocket, @unchecked Sendable {
        let response: URLResponse? = nil
        let closeCode = URLSessionWebSocketTask.CloseCode.normalClosure
        private let lock = NSLock()
        private var replies = [String]()
        private let closeAfterFinal: Bool
        init(closeAfterFinal: Bool = false) { self.closeAfterFinal = closeAfterFinal }
        private var sent = [String]()
        var types: [String] { lock.withLock { sent } }
        func resume() {}
        func cancel(with code: URLSessionWebSocketTask.CloseCode, reason: Data?) {}
        func send(_ message: URLSessionWebSocketTask.Message) async throws {
            guard case .string(let value) = message,
                  let json = try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any],
                  let type = json["type"] as? String else { throw CancellationError() }
            lock.withLock {
                sent.append(type)
                switch type {
                case "session.update": replies.append(#"{"type":"session.updated"}"#)
                case "input_audio_buffer.append":
                    let audio = json["audio"] as? String ?? ""
                    #expect(Data(base64Encoded: audio) == Data(count: 3200))
                case "session.finish":
                    if closeAfterFinal {
                        replies.append(#"{"type":"conversation.item.input_audio_transcription.completed","transcript":"终稿"}"#)
                        replies.append("close")
                    } else {
                        replies.append(#"{"type":"session.finished"}"#)
                    }
                default: Issue.record("Unexpected event \(type)")
                }
            }
        }
        func receive() async throws -> URLSessionWebSocketTask.Message {
            while true {
                if let next = lock.withLock({ replies.isEmpty ? nil : replies.removeFirst() }) {
                    if next == "close" { throw URLError(.networkConnectionLost) }
                    return .string(next)
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    @Test("Cloud connection test waits for session.finished and never manually commits server VAD")
    func connection() async throws {
        let socket = MockSocket()
        let engine = DashScopeRealtimeASR(configuration: .init(apiKey: "mock")) { _ in socket }
        _ = try await engine.testConnection()
        #expect(socket.types == ["session.update", "input_audio_buffer.append", "input_audio_buffer.append", "session.finish"])
    }

    @Test("Keep the last completed transcript if the socket closes normally before session.finished")
    func finalOnClose() async throws {
        let socket = MockSocket(closeAfterFinal: true)
        let engine = DashScopeRealtimeASR(configuration: .init(apiKey: "mock")) { _ in socket }
        try await engine.startSession(onPartial: { _ in }, onError: { _ in Issue.record("Unexpected error") })
        try await engine.sendAudioFrame(Data(count: 3200))
        let final = try await engine.finishSession()
        #expect(final == "终稿")
    }

    @Test("Worker JSON-RPC is newline-delimited and carries raw little-endian PCM")
    func rpc() throws {
        let packet = try LocalQwenRuntimeManager.request(id: "a", pcm: Data([1, 2]))
        #expect(packet.last == 10)
        let data = try json(String(decoding: packet, as: UTF8.self))
        #expect(data["jsonrpc"] as? String == "2.0")
        #expect(data["id"] as? String == "a")
        #expect(data["method"] as? String == "transcribe")
        #expect((data["params"] as? [String: String])?["pcm"] == "AQI=")
        let warm = try LocalQwenRuntimeManager.request(id: "b", pcm: nil)
        #expect(try json(String(decoding: warm, as: UTF8.self))["method"] as? String == "warm")
    }

    @Test("OpenAI transcription endpoint receives multipart 16 kHz mono PCM WAV")
    func multipart() throws {
        var cfg = AppConfig()
        cfg.localQwenMode = .endpoint
        cfg.localQwenEndpoint = "http://127.0.0.1:8000/v1"
        let pcm = Data([42, 0, 12, 0])
        let wav = LocalQwenASR.wav(pcm)
        #expect(wav.count == 48)
        #expect(wav.prefix(4) == Data("RIFF".utf8))
        #expect(wav[4] == 40)
        #expect(Array(wav[20..<28]) == [1, 0, 1, 0, 128, 62, 0, 0])
        #expect(wav[34] == 16)
        #expect(wav[40] == 4)
        #expect(wav.suffix(4) == pcm)
        let request = try LocalQwenASR.multipartRequest(configuration: .init(config: cfg, apiKey: "test"),
                                                       pcm: pcm, boundary: "boundary")
        #expect(request.url?.path == "/v1/audio/transcriptions")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=boundary")
        let body = try #require(request.httpBody)
        #expect(body.range(of: wav) != nil)
        #expect(body.range(of: Data("name=\"model\"\r\n\r\nwhisper-1\r\n".utf8)) != nil)
        #expect(body.range(of: Data("name=\"file\"; filename=\"speech.wav\"".utf8)) != nil)
        #expect(body.suffix(16) == Data("\r\n--boundary--\r\n".utf8))
    }

    @Test("Legacy config, four engine choices, credentials permissions and pause windows")
    func persistence() throws {
        let old = try JSONDecoder().decode(AppConfig.self, from: Data(#"{"asrProvider":"apple_native"}"#.utf8))
        #expect(old.asrProvider == .appleNative)
        #expect(old.vadGateEnabled && old.vadSensitivity == .balanced)
        #expect(old.dashscopeModel == "qwen3-asr-flash-realtime")
        #expect(old.localQwenMode == .managed && old.localQwenSource == .mirror)
        let auth = try JSONDecoder().decode(CredentialsConfig.self, from: Data(#"{"llmAPIKey":"previous"}"#.utf8))
        #expect(auth.llmAPIKey == "previous" && auth.dashscopeAPIKey.isEmpty)
        let defaults = VolcengineFullClientPayload.RequestSection()
        #expect(defaults.endWindowSize == 1600 && defaults.forceToSpeechTime == 1000)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = ConfigStore(baseDirectory: dir, whisPromptSupportDirectory: dir)
        store.credentials = .init(volcengineAppKey: "app", volcengineAccessKey: "access", dashscopeAPIKey: "secret-test")
        store.config.vadSensitivity = .strict
        store.config.vadGateEnabled = false
        store.config.localQwenModel = .large
        store.config.dashscopeEndpoint = DashScopeConfiguration.singapore
        for provider in ASRProviderType.allCases {
            store.config.preferAppleNativeASR = provider == .appleNative
            store.config.asrProvider = provider
            try store.save()
            let loaded = ConfigStore(baseDirectory: dir, whisPromptSupportDirectory: dir)
            #expect(loaded.config.asrProvider == provider)
            #expect(!loaded.config.vadGateEnabled && loaded.config.vadSensitivity == .strict)
            #expect(loaded.config.localQwenModel == .large)
            #expect(loaded.config.dashscopeEndpoint == DashScopeConfiguration.singapore)
            #expect(loaded.credentials.dashscopeAPIKey == "secret-test")
        }
        let attrs = try FileManager.default.attributesOfItem(atPath: store.credentialsFileURL.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let publicConfig = try String(contentsOf: store.configFileURL, encoding: .utf8)
        #expect(!publicConfig.contains("secret-test"))
    }
}
