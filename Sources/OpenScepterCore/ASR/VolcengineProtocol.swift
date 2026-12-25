import Foundation

public enum VolcengineASRError: LocalizedError, Equatable {
    case invalidEndpoint(String)
    case missingCredentials
    case malformedFrame(String)
    case serverError(code: UInt32, message: String)
    case connectionClosedUnexpectedly
    case sessionNotStarted

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let url):
            return "无效的火山引擎 WebSocket 地址：\(url)"
        case .missingCredentials:
            return "尚未配置火山引擎 AppID（X-Api-App-Key）或 Access Token（X-Api-Access-Key）。"
        case .malformedFrame(let detail):
            return "火山引擎服务端响应帧解析失败：\(detail)"
        case .serverError(let code, let message):
            return "火山引擎语音服务错误 [\(code)]：\(message)"
        case .connectionClosedUnexpectedly:
            return "与火山引擎语音服务的连接意外断开。"
        case .sessionNotStarted:
            return "语音识别会话尚未启动。"
        }
    }
}

public struct VolcengineFullClientPayload: Codable, Equatable, Sendable {
    public struct UserSection: Codable, Equatable, Sendable {
        public let uid: String
        public init(uid: String = "openscepter-mac") {
            self.uid = uid
        }
    }

    public struct AudioSection: Codable, Equatable, Sendable {
        public let format: String
        public let codec: String
        public let rate: Int
        public let bits: Int
        public let channel: Int

        public init(
            format: String = "pcm",
            codec: String = "raw",
            rate: Int = 16_000,
            bits: Int = 16,
            channel: Int = 1
        ) {
            self.format = format
            self.codec = codec
            self.rate = rate
            self.bits = bits
            self.channel = channel
        }
    }

    public struct CorpusSection: Codable, Equatable, Sendable {
        public let context: String
        public init(context: String) {
            self.context = context
        }
    }

    public struct RequestSection: Codable, Equatable, Sendable {
        public let modelName: String
        public let enableITN: Bool
        public let enablePunc: Bool
        public let enableDDC: Bool
        public let showUtterances: Bool
        public let resultType: String
        public let endWindowSize: Int
        public let forceToSpeechTime: Int
        public let corpus: CorpusSection?

        enum CodingKeys: String, CodingKey {
            case modelName = "model_name"
            case enableITN = "enable_itn"
            case enablePunc = "enable_punc"
            case enableDDC = "enable_ddc"
            case showUtterances = "show_utterances"
            case resultType = "result_type"
            case endWindowSize = "end_window_size"
            case forceToSpeechTime = "force_to_speech_time"
            case corpus
        }

        public init(
            modelName: String = "bigmodel",
            enableITN: Bool = true,
            enablePunc: Bool = true,
            enableDDC: Bool = false,
            showUtterances: Bool = true,
            resultType: String = "full",
            endWindowSize: Int = 1600,
            forceToSpeechTime: Int = 1000,
            corpus: CorpusSection? = nil
        ) {
            self.modelName = modelName
            self.enableITN = enableITN
            self.enablePunc = enablePunc
            self.enableDDC = enableDDC
            self.showUtterances = showUtterances
            self.resultType = resultType
            self.endWindowSize = endWindowSize
            self.forceToSpeechTime = forceToSpeechTime
            self.corpus = corpus
        }
    }

    public let user: UserSection
    public let audio: AudioSection
    public let request: RequestSection

    public init(
        uid: String = "openscepter-mac",
        hotwords: [String] = [],
        enableDDC: Bool = false
    ) {
        let trimmedWords = hotwords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let corpus: CorpusSection?
        if !trimmedWords.isEmpty {
            let entries = trimmedWords.map { ["word": $0] }
            let contextObj: [String: Any] = ["hotwords": entries]
            if let jsonData = try? JSONSerialization.data(withJSONObject: contextObj, options: [.sortedKeys]),
               let jsonString = String(data: jsonData, encoding: .utf8) {
                corpus = CorpusSection(context: jsonString)
            } else {
                corpus = nil
            }
        } else {
            corpus = nil
        }

        self.user = UserSection(uid: uid)
        self.audio = AudioSection()
        self.request = RequestSection(enableDDC: enableDDC, corpus: corpus)
    }
}

public struct VolcengineServerResponse: Equatable, Sendable {
    public let sequence: Int32?
    public let isFinal: Bool
    public let text: String
    public let rawJSON: Data

    public init(sequence: Int32?, isFinal: Bool, text: String, rawJSON: Data) {
        self.sequence = sequence
        self.isFinal = isFinal
        self.text = text
        self.rawJSON = rawJSON
    }
}

public enum VolcengineServerFrame: Equatable, Sendable {
    case fullResponse(VolcengineServerResponse)
    case serverError(code: UInt32, message: String)
    case ignored(msgType: UInt8)
}

/// Pure encoder & decoder for Volcengine Doubao Streaming Speech Large Model 2.0 (V3 SAUC) binary protocol.
public enum VolcengineProtocol {
    /// Full Client Request header:
    /// v1 (0x1), header=1*4B (0x1) -> 0x11
    /// msgType=fullClientRequest (0x1), flags=0x0 -> 0x10
    /// serialization=JSON (0x1), compression=Gzip (0x1) -> 0x11
    /// reserved -> 0x00
    public static let fullClientRequestHeader: [UInt8] = [0x11, 0x10, 0x11, 0x00]

    /// Audio-Only Request (non-final, raw PCM uncompressed):
    /// msgType=audioOnlyRequest (0x2), flags=0x0 -> 0x20
    /// serialization=none (0x0), compression=none (0x0) -> 0x00
    public static let audioChunkHeader: [UInt8] = [0x11, 0x20, 0x00, 0x00]

    /// Audio-Only Request (final tail packet):
    /// msgType=audioOnlyRequest (0x2), flags=0x2 (last packet) -> 0x22
    public static let audioFinalHeader: [UInt8] = [0x11, 0x22, 0x00, 0x00]

    public static func encodeFullClientRequest(
        uid: String = "openscepter-mac",
        hotwords: [String] = [],
        enableDDC: Bool = false
    ) throws -> Data {
        let payloadModel = VolcengineFullClientPayload(uid: uid, hotwords: hotwords, enableDDC: enableDDC)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(payloadModel)
        let gzipped = try GzipCodec.compress(jsonData)

        var frame = Data(capacity: 8 + gzipped.count)
        frame.append(contentsOf: fullClientRequestHeader)
        appendBigEndianUInt32(UInt32(gzipped.count), to: &frame)
        frame.append(gzipped)
        return frame
    }

    public static func encodeAudioFrame(_ pcmData: Data) -> Data {
        var frame = Data(capacity: 8 + pcmData.count)
        frame.append(contentsOf: audioChunkHeader)
        appendBigEndianUInt32(UInt32(pcmData.count), to: &frame)
        frame.append(pcmData)
        return frame
    }

    public static func encodeFinalAudioFrame() -> Data {
        var frame = Data(capacity: 8)
        frame.append(contentsOf: audioFinalHeader)
        appendBigEndianUInt32(0, to: &frame)
        return frame
    }

    public static func decodeServerFrame(_ data: Data) throws -> VolcengineServerFrame {
        guard data.count >= 4 else {
            throw VolcengineASRError.malformedFrame("帧长度不足 4 字节（实际 \(data.count) 字节）")
        }

        let b0 = data[data.startIndex]
        let b1 = data[data.startIndex + 1]
        let b2 = data[data.startIndex + 2]

        let headerBytes = Int(b0 & 0x0F) * 4
        guard headerBytes >= 4, data.count >= headerBytes else {
            throw VolcengineASRError.malformedFrame("头部长度非法（headerBytes=\(headerBytes), total=\(data.count)）")
        }

        let msgType = b1 >> 4
        let flags = b1 & 0x0F
        let compress = b2 & 0x0F

        var offset = headerBytes

        switch msgType {
        case 0x09: // Full Server Response
            let hasSequence = (flags & 0x01) != 0
            var sequence: Int32?
            if hasSequence {
                guard data.count >= offset + 4 else {
                    throw VolcengineASRError.malformedFrame("缺少 4 字节 sequence 字段")
                }
                sequence = readBigEndianInt32(from: data, at: offset)
                offset += 4
            }

            let isFinalPackage = ((flags & 0x02) != 0) || (hasSequence && (sequence ?? 0) < 0)

            guard data.count >= offset + 4 else {
                throw VolcengineASRError.malformedFrame("缺少 4 字节 payloadSize 字段")
            }
            let payloadSize = Int(readBigEndianUInt32(from: data, at: offset))
            offset += 4

            guard data.count >= offset + payloadSize else {
                throw VolcengineASRError.malformedFrame("Payload 长度越界（声明 \(payloadSize)，剩余 \(data.count - offset)）")
            }

            let rawPayload = Data(data[(data.startIndex + offset)..<(data.startIndex + offset + payloadSize)])
            let jsonPayload: Data
            if compress == 0x01 {
                jsonPayload = try GzipCodec.decompress(rawPayload)
            } else {
                jsonPayload = rawPayload
            }

            let extractedText = extractResultText(from: jsonPayload)
            return .fullResponse(
                VolcengineServerResponse(
                    sequence: sequence,
                    isFinal: isFinalPackage,
                    text: extractedText,
                    rawJSON: jsonPayload
                )
            )

        case 0x0F: // Server Error Frame
            guard data.count >= offset + 8 else {
                throw VolcengineASRError.malformedFrame("错误帧长度不足，缺少 errorCode / msgSize")
            }
            let errorCode = readBigEndianUInt32(from: data, at: offset)
            offset += 4
            let msgSize = Int(readBigEndianUInt32(from: data, at: offset))
            offset += 4

            let available = max(0, min(msgSize, data.count - offset))
            let msgData = Data(data[(data.startIndex + offset)..<(data.startIndex + offset + available)])
            let message = String(data: msgData, encoding: .utf8) ?? "未知服务端错误"
            return .serverError(code: errorCode, message: message)

        default:
            return .ignored(msgType: msgType)
        }
    }

    private static func extractResultText(from jsonData: Data) -> String {
        guard !jsonData.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return ""
        }
        if let resultObj = root["result"] as? [String: Any],
           let text = resultObj["text"] as? String {
            return text
        }
        if let resultArray = root["result"] as? [[String: Any]],
           let first = resultArray.first,
           let text = first["text"] as? String {
            return text
        }
        return ""
    }

    private static func appendBigEndianUInt32(_ value: UInt32, to data: inout Data) {
        var be = value.bigEndian
        withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
    }

    private static func readBigEndianUInt32(from data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    private static func readBigEndianInt32(from data: Data, at offset: Int) -> Int32 {
        Int32(bitPattern: readBigEndianUInt32(from: data, at: offset))
    }
}
