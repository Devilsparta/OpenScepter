import Foundation

public enum MouthpieceMode: Equatable, Sendable {
    case modify(sourceText: String)
    case generate
}

public enum MouthpieceExecutionPlan: Equatable, Sendable {
    case applySkillToSource(skill: VoiceSkill, sourceText: String)
    case modifySourceWithSkill(skill: VoiceSkill, sourceText: String, instruction: String)
    case applySkillToSpeech(skill: VoiceSkill, transcript: String)
    case freeformMouthpiece(sourceText: String?, instruction: String)
    case dismissSilently

    public static func resolve(sourceText: String?, instruction: String, selectedSkill: VoiceSkill?) -> Self {
        let source = sourceText.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let instruction = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !instruction.isEmpty else {
            guard let selectedSkill, let source else { return .dismissSilently }
            return .applySkillToSource(skill: selectedSkill, sourceText: source)
        }
        guard let selectedSkill else { return .freeformMouthpiece(sourceText: source, instruction: instruction) }
        guard let source else { return .applySkillToSpeech(skill: selectedSkill, transcript: instruction) }
        return .modifySourceWithSkill(skill: selectedSkill, sourceText: source, instruction: instruction)
    }

    public func fallback(rawInstruction: String) -> CloudRewriteFallback {
        switch self {
        case .applySkillToSpeech, .freeformMouthpiece(nil, _): return .insert(rawInstruction)
        case .applySkillToSource, .modifySourceWithSkill, .freeformMouthpiece, .dismissSilently: return .preserve
        }
    }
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
        public let enableThinking: Bool?
        public let maxTokens: Int?

        enum CodingKeys: String, CodingKey {
            case model
            case messages
            case stream
            case temperature
            case thinking
            case enableThinking = "enable_thinking"
            case maxTokens = "max_tokens"
        }

        public init(
            model: String,
            messages: [ChatMessage],
            stream: Bool,
            temperature: Double,
            thinking: ThinkingOption?,
            enableThinking: Bool? = nil,
            maxTokens: Int? = nil
        ) {
            self.model = model
            self.messages = messages
            self.stream = stream
            self.temperature = temperature
            self.thinking = thinking
            self.enableThinking = enableThinking
            self.maxTokens = maxTokens
        }
    }

    public enum ThinkingDisableStyle: Equatable, Sendable {
        case none, enableThinkingFalse, thinkingDisabledObject
    }

    public static func thinkingDisableStyle(baseURL: String, model: String, disableThinking: Bool) -> ThinkingDisableStyle {
        guard disableThinking else { return .none }
        let host = normalizeChatCompletionsURL(baseURL)?.host?.lowercased() ?? ""
        if host.hasPrefix("dashscope.") ||
            ["dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com", "dashscope-us.aliyuncs.com"].contains(where: host.contains) {
            return .enableThinkingFalse
        }
        if model.lowercased().hasPrefix("deepseek") ||
            ["deepseek.com", "volces.com", "volcengine.com", "bigmodel.cn"].contains(where: host.contains) {
            return .thinkingDisabledObject
        }
        return .none
    }

    public static func normalizeChatCompletionsURL(_ baseURL: String) -> URL? {
        guard var url = URLComponents(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 443) else { return nil }
        var path = url.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/chat/completions") {
            if path.range(of: "/v[0-9]+$", options: .regularExpression) == nil { path += "/v1" }
            path += "/chat/completions"
        }
        url.percentEncodedPath = path
        return url.url
    }

    static func body(configuration: MouthpieceConfiguration, messages: [ChatMessage],
                     stream: Bool, temperature: Double, maxTokens: Int? = nil) -> ChatCompletionBody {
        let style = thinkingDisableStyle(baseURL: configuration.baseURL, model: configuration.model,
                                         disableThinking: configuration.disableThinking)
        return ChatCompletionBody(model: configuration.model, messages: messages, stream: stream,
                                  temperature: temperature, thinking: style == .thinkingDisabledObject ? .init() : nil,
                                  enableThinking: style == .enableThinkingFalse ? false : nil, maxTokens: maxTokens)
    }

    /// Keep split opening tags and unfinished reasoning out of streaming previews.
    static func visibleContent(_ content: String, streaming: Bool = false) -> String {
        guard content.contains("<") else { return content }
        var text = content.replacingOccurrences(of: "(?is)<think>.*?(?:</think>|$)", with: "", options: .regularExpression)
        if streaming, let start = text.lastIndex(of: "<"), "<think>".hasPrefix(text[start...].lowercased()) {
            text.removeSubrange(start...)
        }
        return text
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

    public static func fusedModifyPrompt(skill: VoiceSkill, globalExtraRule: String, baseModifyPrompt: String) -> String {
        let extra = globalExtraRule.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            baseModifyPrompt,
            "所选技能的角色、语气与格式要求：\n\(skill.systemPrompt)",
            extra.isEmpty ? "" : "全局附加规则：\n\(extra)",
            """
            将上述技能和全局规则用于 <source_text> 的改写，同时执行 <voice_instruction> 中的补充修改要求。
            如技能提到口述原话，指的是 <source_text>。不要把补充指令写入正文。
            优先采用 <custom_vocabulary> 中的术语拼写，只输出修改后的完整纯文本，不要解释或添加前缀。
            """
        ].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    public static func buildRequestBody(
        configuration: MouthpieceConfiguration,
        context: MouthpieceContext,
        skill: VoiceSkill? = nil,
        globalExtraRule: String = "",
        stream: Bool = true
    ) -> ChatCompletionBody {
        let systemPrompt: String
        switch context.mode {
        case .modify:
            let base = configuration.prompts.modifySystemPrompt
            systemPrompt = skill.map { fusedModifyPrompt(skill: $0, globalExtraRule: globalExtraRule, baseModifyPrompt: base) } ?? base
        case .generate:
            systemPrompt = configuration.prompts.generateSystemPrompt
        }

        let userPrompt = buildUserMessage(context: context)
        return body(configuration: configuration, messages: [
            ChatMessage(role: "system", content: systemPrompt),
            ChatMessage(role: "user", content: userPrompt)
        ], stream: stream, temperature: configuration.temperature)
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

public final class MouthpieceService: Sendable {
    private let router: DualCloudLLMRouter
    private let session: URLSession

    public convenience init(configuration: MouthpieceConfiguration, session: URLSession = LLMConnectionPool.sharedSession) {
        self.init(router: DualCloudLLMRouter(primary: configuration), session: session)
    }

    public init(router: DualCloudLLMRouter, session: URLSession = LLMConnectionPool.sharedSession) {
        self.router = router
        self.session = session
    }

    /// Explicit skills always run, including for a single word. A silent dismissal never opens a request.
    public func execute(
        _ plan: MouthpieceExecutionPlan, appName: String, bundleID: String,
        customVocabulary: [String], globalExtraRule: String,
        onExecutionMetadata: (@Sendable (LLMExecutionMetadata) -> Void)? = nil,
        onAccumulatedText: @escaping @Sendable (String) async -> Void
    ) async throws -> String? {
        func context(_ source: String?, _ instruction: String) -> MouthpieceContext {
            MouthpieceContext(appName: appName, appBundleIdentifier: bundleID, customVocabulary: customVocabulary,
                              sourceText: source, voiceInstruction: instruction)
        }
        switch plan {
        case .dismissSilently:
            return nil
        case .applySkillToSource(let skill, let text), .applySkillToSpeech(let skill, let text):
            return try await SkillRewriteService(router: router, session: session).streamApply(
                skill: skill, transcript: text, appName: appName, bundleID: bundleID,
                customVocabulary: customVocabulary, globalExtraRule: globalExtraRule,
                onExecutionMetadata: onExecutionMetadata, onAccumulatedText: onAccumulatedText
            )
        case .modifySourceWithSkill(let skill, let source, let instruction):
            let requestContext = context(source, instruction)
            return try await stream(onExecutionMetadata: onExecutionMetadata, onAccumulatedText: onAccumulatedText) { config in
                MouthpieceRequestBuilder.buildRequestBody(configuration: config, context: requestContext,
                                                           skill: skill, globalExtraRule: globalExtraRule)
            }
        case .freeformMouthpiece(let source, let instruction):
            return try await streamRewrite(context: context(source, instruction),
                                           onExecutionMetadata: onExecutionMetadata, onAccumulatedText: onAccumulatedText)
        }
    }

    public func streamRewrite(
        context: MouthpieceContext,
        onExecutionMetadata: (@Sendable (LLMExecutionMetadata) -> Void)? = nil,
        onAccumulatedText: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        try await stream(onExecutionMetadata: onExecutionMetadata, onAccumulatedText: onAccumulatedText) { config in
            MouthpieceRequestBuilder.buildRequestBody(configuration: config, context: context)
        }
    }

    private func request(_ config: MouthpieceConfiguration, timeout: TimeInterval,
                         body: MouthpieceRequestBuilder.ChatCompletionBody) throws -> URLRequest {
        let key = config.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw MouthpieceError.missingAPIKey }
        guard let url = MouthpieceRequestBuilder.normalizeChatCompletionsURL(config.baseURL) else {
            throw MouthpieceError.invalidBaseURL(config.baseURL)
        }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.httpBody = try MouthpieceRequestBuilder.encodeRequestBody(body)
        return request
    }

    func stream(onExecutionMetadata: (@Sendable (LLMExecutionMetadata) -> Void)? = nil,
                onAccumulatedText: @escaping @Sendable (String) async -> Void,
                build: @escaping @Sendable (MouthpieceConfiguration) -> MouthpieceRequestBuilder.ChatCompletionBody
    ) async throws -> String {
        try await router.route(reset: { await onAccumulatedText("") }, onExecutionMetadata: onExecutionMetadata) { [self] config, timeout in
            let request = try request(config, timeout: timeout, body: build(config))
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw MouthpieceError.emptyResponse }
            guard (200..<300).contains(http.statusCode) else {
                throw MouthpieceError.httpError(statusCode: http.statusCode,
                    message: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
            }

            LLMConnectionPrewarmer.shared.recordActiveTraffic(for: config.baseURL)
            return try await withTaskCancellationHandler {
                var accumulated = ""
                for try await line in bytes.lines {
                    try Task.checkCancellation()
                    let parsed = MouthpieceRequestBuilder.parseSSEContentDelta(line: line)
                    if parsed.isDone { break }
                    if let delta = parsed.delta {
                        accumulated += delta
                        await onAccumulatedText(MouthpieceRequestBuilder.visibleContent(accumulated, streaming: true))
                    }
                }
                let text = MouthpieceRequestBuilder.visibleContent(accumulated).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw MouthpieceError.emptyResponse }
                return text
            } onCancel: {
                bytes.task.cancel()
            }
        }
    }

    /// Always test only the selected endpoint, even while the circuit is open.
    public func testConnection() async throws -> LLMConnectionTestResult {
        let result = try await DualCloudLLMRouter.withDeadline(router.primaryTimeout) { [self] in
            let config = router.primary
            let start = CFAbsoluteTimeGetCurrent()
            let body = MouthpieceRequestBuilder.body(configuration: config,
                messages: [.init(role: "user", content: "Reply with OK only.")],
                stream: false, temperature: 0, maxTokens: 12)
            let request = try request(config, timeout: router.primaryTimeout, body: body)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw MouthpieceError.emptyResponse }
            guard (200..<300).contains(http.statusCode) else {
                let detail = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
                throw MouthpieceError.httpError(statusCode: http.statusCode, message: String(detail.prefix(300)))
            }
            guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = root["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let content = message["content"] as? String else { throw MouthpieceError.emptyResponse }
            let preview = MouthpieceRequestBuilder.visibleContent(content).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !preview.isEmpty else { throw MouthpieceError.emptyResponse }
            return LLMConnectionTestResult(model: config.model, preview: preview,
                                            latencyMs: Int((CFAbsoluteTimeGetCurrent() - start) * 1000))
        }
        router.breaker.resetIfCurrent(router.primary)
        return result
    }
}
