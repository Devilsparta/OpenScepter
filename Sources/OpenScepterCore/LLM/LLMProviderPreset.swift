import Foundation

public struct LLMProviderPreset: Hashable, Sendable {
    public let name: String
    public let baseURL: String
    public let model: String
    public let recommendedModels: [String]
    public let disableThinking: Bool

    private init(_ name: String, _ baseURL: String, _ model: String, alternatives: [String] = []) {
        self.name = name
        self.baseURL = baseURL
        self.model = model
        recommendedModels = model.isEmpty ? [] : [model] + alternatives
        disableThinking = !baseURL.isEmpty
    }

    public static let alibaba = Self("阿里云百炼", "https://dashscope.aliyuncs.com/compatible-mode/v1",
                                     "qwen-flash", alternatives: ["qwen-turbo", "qwen-plus", "deepseek-v3.2"])
    public static let ark = Self("火山方舟", "https://ark.cn-beijing.volces.com/api/v3", "doubao-seed-1-6-flash")
    public static let zhipu = Self("智谱", "https://open.bigmodel.cn/api/paas/v4", "glm-4.5-flash")
    public static let deepSeek = Self("DeepSeek", "https://api.deepseek.com", "deepseek-flash")
    public static let custom = Self("自定义", "", "")
    public static let all = [deepSeek, alibaba, ark, zhipu, custom]
}

extension MouthpieceConfiguration {
    public init(config: AppConfig, credentials: CredentialsConfig, backup: Bool = false) {
        self.init(baseURL: backup ? config.backupLLMBaseURL : config.llmBaseURL,
                  apiKey: backup ? credentials.backupLLMAPIKey : credentials.llmAPIKey,
                  model: backup ? config.backupLLMModel : config.llmModel,
                  disableThinking: backup ? config.backupLLMDisableThinking : config.llmDisableThinking,
                  temperature: config.llmTemperature, prompts: config.prompts)
    }

    public var isReady: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        MouthpieceRequestBuilder.normalizeChatCompletionsURL(baseURL) != nil
    }
}
