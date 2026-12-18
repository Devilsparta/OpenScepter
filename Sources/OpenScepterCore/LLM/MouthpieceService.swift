import Foundation

public enum MouthpieceMode: Equatable, Sendable {
    case modify(sourceText: String)
    case generate
}

public struct MouthpieceContext: Equatable, Sendable {
    public let appName: String
    public let appBundleIdentifier: String
    public let customVocabulary: [String]
    public let sourceText: String?
    public let voiceInstruction: String

    public init(
        appName: String,
        appBundleIdentifier: String,
        customVocabulary: [String] = [],
        sourceText: String? = nil,
        voiceInstruction: String
    ) {
        self.appName = appName
        self.appBundleIdentifier = appBundleIdentifier
        self.customVocabulary = customVocabulary
        self.sourceText = sourceText
        self.voiceInstruction = voiceInstruction
    }

    public var mode: MouthpieceMode {
        if let sourceText, !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .modify(sourceText: sourceText)
        }
        return .generate
    }
}

public struct MouthpieceConfiguration: Equatable, Sendable {
    public let baseURL: String
    public let apiKey: String
    public let model: String
    public let disableThinking: Bool
    public let temperature: Double
    public let prompts: MouthpiecePrompts

    public init(
        baseURL: String = "https://api.deepseek.com",
        apiKey: String,
        model: String = "deepseek-flash",
        disableThinking: Bool = true,
        temperature: Double = 0.2,
        prompts: MouthpiecePrompts = MouthpiecePrompts()
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.model = model
        self.disableThinking = disableThinking
        self.temperature = temperature
        self.prompts = prompts
    }
}

public struct LLMConnectionTestResult: Sendable {
    public let model: String
    public let preview: String
    public let latencyMs: Int

    public init(model: String, preview: String, latencyMs: Int) {
        self.model = model
        self.preview = preview
        self.latencyMs = latencyMs
    }
}

public enum MouthpieceError: LocalizedError, Equatable {
    case missingAPIKey
    case invalidBaseURL(String)
    case httpError(statusCode: Int, message: String)
    case emptyResponse

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "尚未配置智能嘴替大模型 API Key，请前往设置页填写。"
        case .invalidBaseURL(let url):
            return "无效的大模型接口地址：\(url)"
        case .httpError(let statusCode, let message):
            return "嘴替模型请求失败（HTTP \(statusCode)）：\(message)"
        case .emptyResponse:
            return "嘴替模型未返回任何有效内容。"
        }
    }
}

/// Pure request construction & SSE delta parsing utilities for DeepSeek / OpenAI Chat Completions.
public enum MouthpieceRequestBuilder {
    public struct ThinkingOption: Codable, Equatable, Sendable {
        public let type: String
        public init(type: String = "disabled") {
            self.type = type
        }
    }

    public struct ChatMessage: Codable, Equatable, Sendable {
        public let role: String
        public let content: String
        public init(role: String, content: String) {
            self.role = role
            self.content = content
        }
    }

    public struct ChatCompletionBody: Codable, Equatable, Sendable {
        public let model: String
        public let messages: [ChatMessage]
        public let stream: Bool
        public let temperature: Double
        public let thinking: ThinkingOption?
        public let maxTokens: Int?

        enum CodingKeys: String, CodingKey {
            case model
            case messages
            case stream
            case temperature
            case thinking
            case maxTokens = "max_tokens"
        }

        public init(
            model: String,
            messages: [ChatMessage],
            stream: Bool,
            temperature: Double,
            thinking: ThinkingOption?,
            maxTokens: Int? = nil
        ) {
            self.model = model
            self.messages = messages
            self.stream = stream
            self.temperature = temperature
            self.thinking = thinking
            self.maxTokens = maxTokens
        }
    }

    /// Normalizes a user-supplied OpenAI-compatible base URL:
    /// - `https://api.deepseek.com` -> `https://api.deepseek.com/v1/chat/completions`
    /// - `https://api.deepseek.com/v1` -> `https://api.deepseek.com/v1/chat/completions`
    /// - `https://api.deepseek.com/chat/completions` -> unchanged
    /// - `https://api.deepseek.com/v1/chat/completions` -> unchanged
    public static func normalizeChatCompletionsURL(_ baseURL: String) -> URL? {
        var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty, let parsed = URL(string: trimmed),
              parsed.scheme == "https" || parsed.scheme == "http",
              parsed.host != nil else {
            return nil
        }

        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        }
        if trimmed.hasSuffix("/v1") {
            return URL(string: trimmed + "/chat/completions")
        }
        return URL(string: trimmed + "/v1/chat/completions")
    }

    public static func buildUserMessage(context: MouthpieceContext) -> String {
        let vocabList = context.customVocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        let appContextBlock = """
        <app_context>
        App Name: \(context.appName)
        Bundle ID: \(context.appBundleIdentifier)
        </app_context>
        """

        let vocabBlock = """
        <custom_vocabulary>
        \(vocabList.isEmpty ? "(none)" : vocabList)
        </custom_vocabulary>
        """

        switch context.mode {
        case .modify(let sourceText):
            return """
            \(appContextBlock)

            \(vocabBlock)

            <source_text>
            \(sourceText)
            </source_text>

            <voice_instruction>
            \(context.voiceInstruction)
            </voice_instruction>
            """

        case .generate:
            return """
            \(appContextBlock)

            \(vocabBlock)

            <voice_instruction>
            \(context.voiceInstruction)
            </voice_instruction>
            """
        }
    }

    public static func buildRequestBody(
        configuration: MouthpieceConfiguration,
        context: MouthpieceContext,
        stream: Bool = true
    ) -> ChatCompletionBody {
        let systemPrompt: String
        switch context.mode {
        case .modify:
            systemPrompt = configuration.prompts.modifySystemPrompt
        case .generate:
            systemPrompt = configuration.prompts.generateSystemPrompt
        }

        let userPrompt = buildUserMessage(context: context)
        let thinking = configuration.disableThinking ? ThinkingOption(type: "disabled") : nil

        return ChatCompletionBody(
            model: configuration.model,
            messages: [
                ChatMessage(role: "system", content: systemPrompt),
                ChatMessage(role: "user", content: userPrompt)
            ],
            stream: stream,
            temperature: configuration.temperature,
            thinking: thinking
        )
    }

    public static func encodeRequestBody(_ body: ChatCompletionBody) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(body)
    }

    /// Parses a single SSE line (`data: {...}`).
    /// Extracts ONLY `choices[0].delta.content` and strictly ignores `reasoning_content`.
    /// Returns `nil` for comments, empty lines, `[DONE]`, or frames without `content`.
    public static func parseSSEContentDelta(line: String) -> (delta: String?, isDone: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("data:") else {
            return (nil, false)
        }
        let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return (nil, true)
        }
        guard let data = payload.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let firstChoice = choices.first else {
            return (nil, false)
        }

        if let delta = firstChoice["delta"] as? [String: Any],
           let content = delta["content"] as? String,
           !content.isEmpty {
            return (content, false)
        }

        // Fallback for non-streaming single-chunk JSON payload if returned directly.
        if let message = firstChoice["message"] as? [String: Any],
           let content = message["content"] as? String,
           !content.isEmpty {
            return (content, false)
        }

        return (nil, false)
    }
}

/// DeepSeek-Flash (OpenAI Chat Completions compatible) streaming Mouthpiece engine.
public final class MouthpieceService {
    private let configuration: MouthpieceConfiguration
    private let session: URLSession

    public init(
        configuration: MouthpieceConfiguration,
        session: URLSession = LLMConnectionPool.sharedSession
    ) {
        self.configuration = configuration
        self.session = session
    }

    public func streamRewrite(
        context: MouthpieceContext,
        onAccumulatedText: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let apiKey = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw MouthpieceError.missingAPIKey
        }
        guard let endpointURL = MouthpieceRequestBuilder.normalizeChatCompletionsURL(configuration.baseURL) else {
            throw MouthpieceError.invalidBaseURL(configuration.baseURL)
        }

        let body = MouthpieceRequestBuilder.buildRequestBody(
            configuration: configuration,
            context: context,
            stream: true
        )
        let jsonBody = try MouthpieceRequestBuilder.encodeRequestBody(body)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = jsonBody

        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MouthpieceError.emptyResponse
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            var errorText = ""
            for try await line in bytes.lines {
                errorText += line
                if errorText.count > 500 { break }
            }
            throw MouthpieceError.httpError(
                statusCode: httpResponse.statusCode,
                message: errorText.isEmpty ? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode) : errorText
            )
        }

        LLMConnectionPrewarmer.shared.recordActiveTraffic(for: configuration.baseURL)
        var accumulated = ""
        for try await line in bytes.lines {
            try Task.checkCancellation()
            let parsed = MouthpieceRequestBuilder.parseSSEContentDelta(line: line)
            if parsed.isDone {
                break
            }
            if let delta = parsed.delta {
                accumulated += delta
                onAccumulatedText(accumulated)
            }
        }

        let finalResult = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !finalResult.isEmpty else {
            throw MouthpieceError.emptyResponse
        }
        return finalResult
    }

    /// Tests API Key, endpoint URL, and model latency (in milliseconds).
    public func testConnection() async throws -> LLMConnectionTestResult {
        let start = CFAbsoluteTimeGetCurrent()
        let apiKey = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw MouthpieceError.missingAPIKey
        }
        guard let endpointURL = MouthpieceRequestBuilder.normalizeChatCompletionsURL(configuration.baseURL) else {
            throw MouthpieceError.invalidBaseURL(configuration.baseURL)
        }

        let body = MouthpieceRequestBuilder.ChatCompletionBody(
            model: configuration.model,
            messages: [
                .init(role: "user", content: "Reply with OK only.")
            ],
            stream: false,
            temperature: 0.0,
            thinking: configuration.disableThinking ? .init(type: "disabled") : nil,
            maxTokens: 12
        )
        let jsonBody = try MouthpieceRequestBuilder.encodeRequestBody(body)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = jsonBody

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MouthpieceError.emptyResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let errBody = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode)
            throw MouthpieceError.httpError(statusCode: httpResponse.statusCode, message: String(errBody.prefix(300)))
        }

        let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
        var preview = "OK"
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let choices = root["choices"] as? [[String: Any]],
           let first = choices.first,
           let message = first["message"] as? [String: Any],
           let content = message["content"] as? String {
            preview = content.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return LLMConnectionTestResult(
            model: configuration.model,
            preview: preview,
            latencyMs: elapsedMs
        )
    }
}
