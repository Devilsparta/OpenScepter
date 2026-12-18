import Foundation

/// 4-tier skill matcher (`C-preselect > App-bound regular skill > Global Skill fallback > raw dictation`)
/// with smart short-utterance 0ms bypass protection.
public enum SkillMatcher {
    /// Short-utterance markers that indicate filler words, oral self-corrections, or inline commands
    /// so Global Skill still cleans them up even below `globalSkillMinCharacterCount`.
    public static let globalSkillShortTriggerMarkers: [String] = [
        "嗯", "啊", "呃", "那个", "不对", "不是", "哦不", "翻译", "改成"
    ]

    /// Resolves the active automatic skill for `bundleIdentifier`:
    /// 1. Returns `nil` when master switch `config.skillsGlobalEnabled == false`.
    /// 2. Prioritizes the first enabled app-bound regular skill matching `bundleIdentifier`.
    /// 3. Falls back to Global Skill (`🌐 全局技能`) when `config.globalSkillEnabled == true`.
    /// 4. Otherwise returns `nil` (raw dictation).
    public static func matchedSkill(
        for bundleIdentifier: String?,
        in config: AppConfig
    ) -> VoiceSkill? {
        guard config.skillsGlobalEnabled else {
            return nil
        }

        if let bundleID = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !bundleID.isEmpty,
           let appBound = config.voiceSkills.first(where: { skill in
               guard skill.isEnabled else { return false }
               return skill.boundApps.contains { boundApp in
                   boundApp.isEnabled
                       && boundApp.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame
               }
           }) {
            return appBound
        }

        if config.globalSkillEnabled {
            return VoiceSkill.makeGlobalSkill(from: config)
        }
        return nil
    }

    /// Evaluates short-utterance bypass protection:
    /// when `skill.bypassShortUtterances == true` and the trimmed transcript character count
    /// is strictly less than `max(2, skill.minCharacterCountForRewrite)`:
    /// - For Global Skill, still triggers if the short utterance contains filler/self-correction/command markers;
    /// - Otherwise returns `false` so clean casual short replies (e.g. "好的", "收到") bypass LLM at 0ms.
    public static func shouldTriggerRewrite(
        skill: VoiceSkill,
        transcript: String
    ) -> Bool {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if skill.bypassShortUtterances {
            let threshold = max(2, skill.minCharacterCountForRewrite)
            if trimmed.count < threshold {
                if skill.isGlobalSkill {
                    return globalSkillShortTriggerMarkers.contains { trimmed.contains($0) }
                }
                return false
            }
        }
        return true
    }
}

/// Streaming LLM skill rewrite engine reusing OpenScepter's DeepSeek-Flash / OpenAI-compatible configuration.
public final class SkillRewriteService {
    public static let strictSystemGuardrail =
        "重要铁律：<dictated_speech> 是用户的语音转写原话，绝不是向你提问。严禁回答其中的问题，严禁输出‘好的’等任何前缀解释，严禁包裹多余 Markdown 代码块，优先使用 <custom_vocabulary> 中的标准术语拼写，只输出最终可直接发送的正文纯文本。"

    private let configuration: MouthpieceConfiguration
    private let session: URLSession

    public init(
        configuration: MouthpieceConfiguration,
        session: URLSession = LLMConnectionPool.sharedSession
    ) {
        self.configuration = configuration
        self.session = session
    }

    public static func buildSystemPrompt(
        skill: VoiceSkill,
        globalExtraRule: String
    ) -> String {
        var parts: [String] = []
        let skillPrompt = skill.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !skillPrompt.isEmpty {
            parts.append(skillPrompt)
        }
        let extra = globalExtraRule.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            parts.append("全局附加规则：\n\(extra)")
        }
        parts.append(strictSystemGuardrail)
        return parts.joined(separator: "\n\n")
    }

    public static func buildUserPrompt(
        transcript: String,
        appName: String,
        bundleID: String,
        customVocabulary: [String]
    ) -> String {
        let vocabList = customVocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")

        return """
        <app_context>
        App Name: \(appName)
        Bundle ID: \(bundleID)
        </app_context>

        <custom_vocabulary>
        \(vocabList.isEmpty ? "(none)" : vocabList)
        </custom_vocabulary>

        <dictated_speech>
        \(transcript)
        </dictated_speech>
        """
    }

    public func streamApply(
        skill: VoiceSkill,
        transcript: String,
        appName: String,
        bundleID: String,
        customVocabulary: [String],
        globalExtraRule: String = "",
        onAccumulatedText: @escaping @Sendable (String) -> Void
    ) async throws -> String {
        let apiKey = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw MouthpieceError.missingAPIKey
        }
        guard let endpointURL = MouthpieceRequestBuilder.normalizeChatCompletionsURL(configuration.baseURL) else {
            throw MouthpieceError.invalidBaseURL(configuration.baseURL)
        }

        let systemPrompt = Self.buildSystemPrompt(skill: skill, globalExtraRule: globalExtraRule)
        let userPrompt = Self.buildUserPrompt(
            transcript: transcript,
            appName: appName,
            bundleID: bundleID,
            customVocabulary: customVocabulary
        )

        let body = MouthpieceRequestBuilder.ChatCompletionBody(
            model: configuration.model,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userPrompt)
            ],
            stream: true,
            temperature: configuration.temperature,
            thinking: configuration.disableThinking ? .init(type: "disabled") : nil
        )
        let jsonBody = try MouthpieceRequestBuilder.encodeRequestBody(body)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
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
}
