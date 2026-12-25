import Foundation
import Testing
@testable import OpenScepterCore

@Suite("Volcengine V3 Protocol & Gzip")
struct VolcengineProtocolTests {
    @Test("GzipCodec emits RFC 1952 0x1F 0x8B header and round-trips UTF-8")
    func gzipCodecEmitsRFC1952HeaderAndRoundTrips() throws {
        let original = "你好 OpenScepter！豆包流式语音大模型 2.0 测试文本 1234567890".data(using: .utf8)!
        let compressed = try GzipCodec.compress(original)

        #expect(compressed.count >= 10)
        #expect(compressed[0] == 0x1F)
        #expect(compressed[1] == 0x8B)
        #expect(compressed[2] == 0x08)

        let decompressed = try GzipCodec.decompress(compressed)
        #expect(decompressed == original)
    }

    @Test("Full Client Request binary header, Gzip payload, and hotwords corpus.context")
    func fullClientRequestFrameFormatAndHotwords() throws {
        let frame = try VolcengineProtocol.encodeFullClientRequest(
            uid: "openscepter-mac",
            hotwords: ["OpenScepter", "Antigravity"]
        )

        #expect(frame.count > 8)
        #expect(Array(frame.prefix(4)) == [0x11, 0x10, 0x11, 0x00])

        let declaredLen = (UInt32(frame[4]) << 24)
            | (UInt32(frame[5]) << 16)
            | (UInt32(frame[6]) << 8)
            | UInt32(frame[7])
        let gzipPayload = Data(frame.dropFirst(8))
        #expect(Int(declaredLen) == gzipPayload.count)
        #expect(gzipPayload[0] == 0x1F)
        #expect(gzipPayload[1] == 0x8B)

        let jsonData = try GzipCodec.decompress(gzipPayload)
        let root = try #require(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])

        let user = try #require(root["user"] as? [String: Any])
        #expect(user["uid"] as? String == "openscepter-mac")

        let audio = try #require(root["audio"] as? [String: Any])
        #expect(audio["format"] as? String == "pcm")
        #expect(audio["codec"] as? String == "raw")
        #expect(audio["rate"] as? Int == 16000)
        #expect(audio["bits"] as? Int == 16)
        #expect(audio["channel"] as? Int == 1)

        let req = try #require(root["request"] as? [String: Any])
        #expect(req["model_name"] as? String == "bigmodel")
        #expect(req["enable_itn"] as? Bool == true)
        #expect(req["enable_punc"] as? Bool == true)
        #expect(req["enable_ddc"] as? Bool == false)
        #expect(req["show_utterances"] as? Bool == true)
        #expect(req["result_type"] as? String == "full")
        #expect(req["end_window_size"] as? Int == 1600)
        #expect(req["force_to_speech_time"] as? Int == 1000)

        let corpus = try #require(req["corpus"] as? [String: Any])
        let contextStr = try #require(corpus["context"] as? String)
        #expect(contextStr.contains("OpenScepter"))
        #expect(contextStr.contains("Antigravity"))

        // Explicit enableDDC: true serializes enable_ddc == true
        let ddcOnFrame = try VolcengineProtocol.encodeFullClientRequest(
            uid: "openscepter-mac",
            hotwords: [],
            enableDDC: true
        )
        let ddcOnJSON = try GzipCodec.decompress(Data(ddcOnFrame.dropFirst(8)))
        let ddcOnRoot = try #require(JSONSerialization.jsonObject(with: ddcOnJSON) as? [String: Any])
        let ddcOnReq = try #require(ddcOnRoot["request"] as? [String: Any])
        #expect(ddcOnReq["enable_ddc"] as? Bool == true)

        // Default config & ASR configuration keep enableDDC == false
        #expect(AppConfig().volcengineEnableDDC == false)
        #expect(VolcengineASRConfiguration(appKey: "a", accessKey: "b").enableDDC == false)
    }

    @Test("Audio-only normal chunk and final tail packets")
    func audioChunkAndFinalTailPackets() {
        let pcm = Data(repeating: 0x2A, count: 3200)
        let chunk = VolcengineProtocol.encodeAudioFrame(pcm)
        #expect(Array(chunk.prefix(4)) == [0x11, 0x20, 0x00, 0x00])
        #expect(Array(chunk[4..<8]) == [0x00, 0x00, 0x0C, 0x80])
        #expect(Data(chunk.dropFirst(8)) == pcm)

        let tail = VolcengineProtocol.encodeFinalAudioFrame()
        #expect(Array(tail) == [0x11, 0x22, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
    }

    @Test("Decode server response frames with positive and negative sequence")
    func decodeServerResponseWithPositiveAndNegativeSequence() throws {
        let json = #"{"result":{"text":"你好世界"}}"#.data(using: .utf8)!
        let gzipped = try GzipCodec.compress(json)

        var intermediateFrame = Data([0x11, 0x91, 0x11, 0x00])
        var posSeq = Int32(2).bigEndian
        withUnsafeBytes(of: &posSeq) { intermediateFrame.append(contentsOf: $0) }
        var len = UInt32(gzipped.count).bigEndian
        withUnsafeBytes(of: &len) { intermediateFrame.append(contentsOf: $0) }
        intermediateFrame.append(gzipped)

        let decoded1 = try VolcengineProtocol.decodeServerFrame(intermediateFrame)
        guard case .fullResponse(let resp1) = decoded1 else {
            Issue.record("Expected fullResponse")
            return
        }
        #expect(resp1.sequence == 2)
        #expect(resp1.isFinal == false)
        #expect(resp1.text == "你好世界")

        var finalFrame = Data([0x11, 0x91, 0x11, 0x00])
        var negSeq = Int32(-3).bigEndian
        withUnsafeBytes(of: &negSeq) { finalFrame.append(contentsOf: $0) }
        withUnsafeBytes(of: &len) { finalFrame.append(contentsOf: $0) }
        finalFrame.append(gzipped)

        let decoded2 = try VolcengineProtocol.decodeServerFrame(finalFrame)
        guard case .fullResponse(let resp2) = decoded2 else {
            Issue.record("Expected fullResponse")
            return
        }
        #expect(resp2.sequence == -3)
        #expect(resp2.isFinal == true)
        #expect(resp2.text == "你好世界")
    }

    @Test("Decode server response frame without sequence and uncompressed JSON")
    func decodeServerResponseWithoutSequencePlainAndFinalFlag() throws {
        let json = #"{"result":{"text":"最终识别文本"}}"#.data(using: .utf8)!

        var frame = Data([0x11, 0x92, 0x10, 0x00])
        var len = UInt32(json.count).bigEndian
        withUnsafeBytes(of: &len) { frame.append(contentsOf: $0) }
        frame.append(json)

        let decoded = try VolcengineProtocol.decodeServerFrame(frame)
        guard case .fullResponse(let resp) = decoded else {
            Issue.record("Expected fullResponse")
            return
        }
        #expect(resp.sequence == nil)
        #expect(resp.isFinal == true)
        #expect(resp.text == "最终识别文本")
    }

    @Test("Decode server error frame 0x0F")
    func decodeServerErrorFrame() throws {
        let message = "Invalid X-Api-Resource-Id".data(using: .utf8)!
        var frame = Data([0x11, 0xF0, 0x00, 0x00])
        var errCode = UInt32(45000001).bigEndian
        withUnsafeBytes(of: &errCode) { frame.append(contentsOf: $0) }
        var msgLen = UInt32(message.count).bigEndian
        withUnsafeBytes(of: &msgLen) { frame.append(contentsOf: $0) }
        frame.append(message)

        let decoded = try VolcengineProtocol.decodeServerFrame(frame)
        #expect(decoded == .serverError(code: 45000001, message: "Invalid X-Api-Resource-Id"))
    }

    @Test("WebSocket request headers include Volcengine auth fields")
    func webSocketRequestHeaders() throws {
        let cfg = VolcengineASRConfiguration(
            endpoint: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
            appKey: "test-app-id",
            accessKey: "test-access-token",
            resourceId: "volc.seedasr.sauc.duration"
        )
        let req = try VolcengineBigModelASR.makeWebSocketRequest(configuration: cfg, connectId: "conn-123")
        #expect(req.value(forHTTPHeaderField: "X-Api-App-Key") == "test-app-id")
        #expect(req.value(forHTTPHeaderField: "X-Api-Access-Key") == "test-access-token")
        #expect(req.value(forHTTPHeaderField: "X-Api-Resource-Id") == "volc.seedasr.sauc.duration")
        #expect(req.value(forHTTPHeaderField: "X-Api-Connect-Id") == "conn-123")
    }
}
