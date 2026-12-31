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
                                     "qwen4-max", alternatives: ["qwen4-35b-a3b", "qwen3.8-max", "qwen3.8-flash", "deepseek-v4.1-flash"])
    public static let ark = Self("火山方舟", "https://ark.cn-beijing.volces.com/api/v3", "doubao-seed-1-6-flash")
    public static let zhipu = Self("智谱", "https://open.bigmodel.cn/api/paas/v4", "glm-4.5-flash")
    public static let deepSeek = Self("DeepSeek", "https://api.deepseek.com", "deepseek-flash")
    public static let custom = Self("自定义", "", "")
    public static let all = [deepSeek, alibaba, ark, zhipu, custom]
}

extension ConfigStore {
    public func setLLMAPIKey(_ value: String, backup: Bool) {
        credentials.storeLLMAPIKey(value, forBaseURL: backup ? config.backupLLMBaseURL : config.llmBaseURL)
        if backup {
            credentials.backupLLMAPIKey = value
            if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { config.backupLLMEnabled = true }
        } else {
            credentials.llmAPIKey = value
        }
    }

    public func selectLLMPreset(_ preset: LLMProviderPreset, backup: Bool) {
        changeLLMEndpoint(preset.baseURL, backup: backup, preset: preset)
    }

    public func editLLMBaseURL(_ value: String, backup: Bool) {
        changeLLMEndpoint(value, backup: backup, preset: nil)
    }

    private func changeLLMEndpoint(_ value: String, backup: Bool, preset: LLMProviderPreset?) {
        let previous = backup ? config.backupLLMBaseURL : config.llmBaseURL
        guard previous != value || preset != nil else { return }
        if preset != nil || (!CredentialsConfig.normalizedBaseURLKey(previous).isEmpty &&
                             MouthpieceRequestBuilder.normalizeChatCompletionsURL(previous) != nil) {
            let current = backup ? credentials.backupLLMAPIKey : credentials.llmAPIKey
            credentials.storeLLMAPIKey(current, forBaseURL: previous)
        }
        if backup {
            config.backupLLMBaseURL = value
            if let preset {
                config.backupLLMModel = preset.model
                config.backupLLMDisableThinking = preset.disableThinking
            }
        } else {
            config.llmBaseURL = value
            if let preset {
                config.llmModel = preset.model
                config.llmDisableThinking = preset.disableThinking
            }
        }
        setLLMAPIKey(credentials.storedLLMAPIKey(forBaseURL: value) ?? "", backup: backup)
    }

    public func disableBackupLLM() {
        credentials.storeLLMAPIKey(credentials.backupLLMAPIKey, forBaseURL: config.backupLLMBaseURL)
        config.backupLLMEnabled = false
        credentials.backupLLMAPIKey = ""
    }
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
