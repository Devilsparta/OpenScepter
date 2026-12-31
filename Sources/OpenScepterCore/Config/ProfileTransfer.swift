import Foundation

public enum ProfileImportMode: String, Equatable, Sendable {
    case merge, replace
}

public struct ProfileImportSummary: Equatable, Sendable {
    public let mode: ProfileImportMode
    public let addedVocabularyCount: Int
    public let totalVocabularyCount: Int
    public let mergedSkillCount: Int
    public let addedCandidateCount: Int
}

/// Explicit allowlist. New machine settings never become portable by default.
public struct PortableConfig: Codable, Equatable, Sendable {
    public let customVocabulary: [String]
    public let voiceSkills: [VoiceSkill]
    public let skillsGlobalEnabled: Bool
    public let globalSkillEnabled: Bool
    public let globalSkillSystemPrompt: String
    public let globalSkillExtraRule: String
    public let globalSkillBypassShortUtterances: Bool
    public let globalSkillMinCharacterCount: Int
    public let prompts: MouthpiecePrompts
    public let llmBaseURL: String
    public let llmModel: String
    public let llmDisableThinking: Bool
    public let llmPrewarmEnabled: Bool
    public let llmTemperature: Double
    public let llmPrimaryTimeoutSeconds: Double
    public let backupLLMEnabled: Bool
    public let backupLLMBaseURL: String
    public let backupLLMModel: String
    public let backupLLMDisableThinking: Bool
    public let autoSelectAllEnabled: Bool
    public let autoSelectAllBundleIDs: [String]
    public let asrProvider: ASRProviderType
    public let appleSpeechLocale: String
    public let volcengineEndpoint: String
    public let volcengineResourceId: String
    public let volcengineEnableDDC: Bool
    public let dashscopeEndpoint: String
    public let dashscopeModel: String
    public let dashscopeLanguage: String
    public let localQwenModel: LocalQwenModel
    public let localQwenMode: LocalQwenMode
    public let localQwenSource: LocalQwenSource
    public let localQwenPreview: Bool
    public let vadGateEnabled: Bool
    public let vadSensitivity: VADSensitivity
    public let autoDailyVocabSummaryEnabled: Bool
    public let completionPopupEnabled: Bool
    public let completionPopupDurationSeconds: Int
    public let completionPopupSoundEnabled: Bool
    public let completionPopupSuppressWhenHostFrontmost: Bool
    public let completionPopupIncludeWaitingForInput: Bool
    public let completionPopupHardwareControlEnabled: Bool
    public let completionPopupHapticEnabled: Bool
    public let reverseNormalWheelDirection: Bool
    public let reverseSwitcherWheelDirection: Bool
    public let holdThresholdMs: Int
    public let swapHoldAndTapActions: Bool
    public let doubleTapAvoidanceEnabled: Bool
    public let doubleTapAvoidanceMs: Int
    public let enableCompanionButtons: Bool
    public let touchpadEnabled: Bool

    public init(config: AppConfig) {
        customVocabulary = config.customVocabulary
        voiceSkills = config.voiceSkills
        skillsGlobalEnabled = config.skillsGlobalEnabled
        globalSkillEnabled = config.globalSkillEnabled
        globalSkillSystemPrompt = config.globalSkillSystemPrompt
        globalSkillExtraRule = config.globalSkillExtraRule
        globalSkillBypassShortUtterances = config.globalSkillBypassShortUtterances
        globalSkillMinCharacterCount = config.globalSkillMinCharacterCount
        prompts = config.prompts
        llmBaseURL = config.llmBaseURL
        llmModel = config.llmModel
        llmDisableThinking = config.llmDisableThinking
        llmPrewarmEnabled = config.llmPrewarmEnabled
        llmTemperature = config.llmTemperature
        llmPrimaryTimeoutSeconds = config.llmPrimaryTimeoutSeconds
        backupLLMEnabled = config.backupLLMEnabled
        backupLLMBaseURL = config.backupLLMBaseURL
        backupLLMModel = config.backupLLMModel
        backupLLMDisableThinking = config.backupLLMDisableThinking
        autoSelectAllEnabled = config.autoSelectAllEnabled
        autoSelectAllBundleIDs = config.autoSelectAllBundleIDs
        asrProvider = config.asrProvider
        appleSpeechLocale = config.appleSpeechLocale
        volcengineEndpoint = config.volcengineEndpoint
        volcengineResourceId = config.volcengineResourceId
        volcengineEnableDDC = config.volcengineEnableDDC
        dashscopeEndpoint = config.dashscopeEndpoint
        dashscopeModel = config.dashscopeModel
        dashscopeLanguage = config.dashscopeLanguage
        localQwenModel = config.localQwenModel
        localQwenMode = config.localQwenMode
        localQwenSource = config.localQwenSource
        localQwenPreview = config.localQwenPreview
        vadGateEnabled = config.vadGateEnabled
        vadSensitivity = config.vadSensitivity
        autoDailyVocabSummaryEnabled = config.autoDailyVocabSummaryEnabled
        completionPopupEnabled = config.completionPopupEnabled
        completionPopupDurationSeconds = config.completionPopupDurationSeconds
        completionPopupSoundEnabled = config.completionPopupSoundEnabled
        completionPopupSuppressWhenHostFrontmost = config.completionPopupSuppressWhenHostFrontmost
        completionPopupIncludeWaitingForInput = config.completionPopupIncludeWaitingForInput
        completionPopupHardwareControlEnabled = config.completionPopupHardwareControlEnabled
        completionPopupHapticEnabled = config.completionPopupHapticEnabled
        reverseNormalWheelDirection = config.reverseNormalWheelDirection
        reverseSwitcherWheelDirection = config.reverseSwitcherWheelDirection
        holdThresholdMs = config.holdThresholdMs
        swapHoldAndTapActions = config.swapHoldAndTapActions
        doubleTapAvoidanceEnabled = config.doubleTapAvoidanceEnabled
        doubleTapAvoidanceMs = config.doubleTapAvoidanceMs
        enableCompanionButtons = config.enableCompanionButtons
        touchpadEnabled = config.touchpadEnabled
    }

    fileprivate func applySettings(to config: inout AppConfig) {
        config.skillsGlobalEnabled = skillsGlobalEnabled
        config.globalSkillEnabled = globalSkillEnabled
        config.globalSkillSystemPrompt = globalSkillSystemPrompt
        config.globalSkillExtraRule = globalSkillExtraRule
        config.globalSkillBypassShortUtterances = globalSkillBypassShortUtterances
        config.globalSkillMinCharacterCount = globalSkillMinCharacterCount
        config.prompts = prompts
        config.llmBaseURL = llmBaseURL
        config.llmModel = llmModel
        config.llmDisableThinking = llmDisableThinking
        config.llmPrewarmEnabled = llmPrewarmEnabled
        config.llmTemperature = llmTemperature
        config.llmPrimaryTimeoutSeconds = llmPrimaryTimeoutSeconds
        config.backupLLMEnabled = backupLLMEnabled
        config.backupLLMBaseURL = backupLLMBaseURL
        config.backupLLMModel = backupLLMModel
        config.backupLLMDisableThinking = backupLLMDisableThinking
        config.autoSelectAllEnabled = autoSelectAllEnabled
        config.asrProvider = asrProvider
        config.preferAppleNativeASR = asrProvider == .appleNative
        config.appleSpeechLocale = appleSpeechLocale
        config.volcengineEndpoint = volcengineEndpoint
        config.volcengineResourceId = volcengineResourceId
        config.volcengineEnableDDC = volcengineEnableDDC
        config.dashscopeEndpoint = dashscopeEndpoint
        config.dashscopeModel = dashscopeModel
        config.dashscopeLanguage = dashscopeLanguage
        config.localQwenModel = localQwenModel
        config.localQwenMode = localQwenMode
        config.localQwenSource = localQwenSource
        config.localQwenPreview = localQwenPreview
        config.vadGateEnabled = vadGateEnabled
        config.vadSensitivity = vadSensitivity
        config.autoDailyVocabSummaryEnabled = autoDailyVocabSummaryEnabled
        config.completionPopupEnabled = completionPopupEnabled
        config.completionPopupDurationSeconds = completionPopupDurationSeconds
        config.completionPopupSoundEnabled = completionPopupSoundEnabled
        config.completionPopupSuppressWhenHostFrontmost = completionPopupSuppressWhenHostFrontmost
        config.completionPopupIncludeWaitingForInput = completionPopupIncludeWaitingForInput
        config.completionPopupHardwareControlEnabled = completionPopupHardwareControlEnabled
        config.completionPopupHapticEnabled = completionPopupHapticEnabled
        config.reverseNormalWheelDirection = reverseNormalWheelDirection
        config.reverseSwitcherWheelDirection = reverseSwitcherWheelDirection
        config.holdThresholdMs = holdThresholdMs
        config.swapHoldAndTapActions = swapHoldAndTapActions
        config.doubleTapAvoidanceEnabled = doubleTapAvoidanceEnabled
        config.doubleTapAvoidanceMs = doubleTapAvoidanceMs
        config.enableCompanionButtons = enableCompanionButtons
        config.touchpadEnabled = touchpadEnabled
    }
}

public struct OpenScepterProfilePackage: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let exportedAt: Date
    public let appVersion: String
    public let config: PortableConfig
    public let vocabCandidates: [VocabularyCandidate]

    public init(config: PortableConfig, appVersion: String, vocabCandidates: [VocabularyCandidate] = []) {
        schemaVersion = 1
        exportedAt = Date()
        self.appVersion = appVersion
        self.config = config
        self.vocabCandidates = vocabCandidates.filter { $0.status == .pending }.map { candidate in
            // A mined example can contain the original dictation.
            var copy = candidate
            copy.sampleInstruction = nil
            return copy
        }
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        guard schemaVersion == 1 else { throw ProfileTransferError.unsupportedVersion(schemaVersion) }
        exportedAt = try values.decode(Date.self, forKey: .exportedAt)
        appVersion = try values.decode(String.self, forKey: .appVersion)
        config = try values.decode(PortableConfig.self, forKey: .config)
        vocabCandidates = try values.decodeIfPresent([VocabularyCandidate].self, forKey: .vocabCandidates) ?? []
    }
}

private enum ProfileTransferError: LocalizedError {
    case invalidFile, unsupportedVersion(Int), sensitiveData

    var errorDescription: String? {
        switch self {
        case .invalidFile: return "配置文件格式错误或内容不完整，请选择有效的 OpenScepter 配置文件。"
        case .unsupportedVersion(let version): return "不支持配置文件版本 \(version)，当前仅支持版本 1。"
        case .sensitiveData: return "配置中可能包含密钥，请检查服务地址和自定义内容后重试。"
        }
    }
}

public enum ProfileTransferService {
    public static func exportData(config: AppConfig, candidates: [VocabularyCandidate], appVersion: String) throws -> Data {
        let package = OpenScepterProfilePackage(config: PortableConfig(config: config), appVersion: appVersion,
                                               vocabCandidates: candidates)
        try validateEndpoints(package.config)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(package)
        // Also reject literal credential field names pasted into free-form text.
        let reserved = ["llmAPIKeysByBaseURL", "llmAPIKey", "backupLLMAPIKey", "dashscopeAPIKey", "volcengineAppKey",
                        "volcengineAccessKey", "localASRKey"]
        guard !reserved.contains(where: { data.range(of: Data($0.utf8)) != nil }) else {
            throw ProfileTransferError.sensitiveData
        }
        return data
    }

    /// Defense in depth for saved keys accidentally pasted into a prompt, hotword or URL.
    public static func checkForSavedKeys(in data: Data, credentials: CredentialsConfig) throws {
        let keys = [credentials.llmAPIKey, credentials.backupLLMAPIKey, credentials.dashscopeAPIKey,
                    credentials.volcengineAppKey, credentials.volcengineAccessKey, credentials.localASRKey]
            + credentials.llmAPIKeysByBaseURL.values
        for key in keys {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes]
            let escaped = try encoder.encode(trimmed).dropFirst().dropLast()
            if data.range(of: escaped) != nil { throw ProfileTransferError.sensitiveData }
        }
    }

    private static func validateEndpoints(_ config: PortableConfig) throws {
        for endpoint in [config.llmBaseURL, config.backupLLMBaseURL, config.dashscopeEndpoint, config.volcengineEndpoint] {
            guard let url = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
                  url.user == nil, url.password == nil, url.fragment == nil,
                  !(url.queryItems ?? []).contains(where: { item in
                      ["key", "token", "secret", "auth", "password", "signature"].contains { item.name.lowercased().contains($0) }
                  }) else { throw ProfileTransferError.sensitiveData }
        }
    }

    public static func decodePackage(from data: Data) throws -> OpenScepterProfilePackage {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            let package = try decoder.decode(OpenScepterProfilePackage.self, from: data)
            try validateEndpoints(package.config)
            return package
        } catch let error as ProfileTransferError {
            throw error
        } catch {
            throw ProfileTransferError.invalidFile
        }
    }

    public static func apply(
        package: OpenScepterProfilePackage, mode: ProfileImportMode,
        to config: inout AppConfig, candidates: inout [VocabularyCandidate]
    ) -> ProfileImportSummary {
        let incoming = package.config
        incoming.applySettings(to: &config)
        let localWords = VocabularyCorrector.mergeVocabulary(base: config.customVocabulary, extra: [])
        switch mode {
        case .merge:
            config.customVocabulary = VocabularyCorrector.mergeVocabulary(base: localWords, extra: incoming.customVocabulary)
            config.autoSelectAllBundleIDs = VocabularyCorrector.mergeVocabulary(
                base: config.autoSelectAllBundleIDs, extra: incoming.autoSelectAllBundleIDs
            )
            for skill in incoming.voiceSkills {
                if let index = config.voiceSkills.firstIndex(where: { $0.id == skill.id }) {
                    config.voiceSkills[index] = skill
                } else {
                    config.voiceSkills.append(skill)
                }
            }
        case .replace:
            config.customVocabulary = incoming.customVocabulary
            config.autoSelectAllBundleIDs = incoming.autoSelectAllBundleIDs
            config.voiceSkills = incoming.voiceSkills
        }

        // Keep local review decisions. A merge also retires suggestions covered by newly added words.
        let words = Set(config.customVocabulary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        func covered(_ item: VocabularyCandidate) -> Bool {
            item.vocabularyEntriesToInsert.allSatisfy { words.contains($0.lowercased()) }
        }
        candidates.removeAll { $0.status == .pending && (mode == .replace || covered($0)) }
        var keys = Set(candidates.map(\.dedupKey))
        var ids = Set(candidates.map(\.id))
        let retained = candidates.count
        for candidate in package.vocabCandidates where candidate.status == .pending {
            guard mode == .replace || !covered(candidate),
                  !ids.contains(candidate.id), keys.insert(candidate.dedupKey).inserted else { continue }
            ids.insert(candidate.id)
            candidates.append(candidate)
        }
        return ProfileImportSummary(
            mode: mode,
            addedVocabularyCount: words.subtracting(localWords.map { $0.lowercased() }).count,
            totalVocabularyCount: config.customVocabulary.count,
            mergedSkillCount: Set(incoming.voiceSkills.map(\.id)).count,
            addedCandidateCount: candidates.count - retained
        )
    }

    public static func importProfile(
        _ package: OpenScepterProfilePackage, mode: ProfileImportMode,
        into store: ConfigStore, memory: VocabularyMemoryStore
    ) throws -> ProfileImportSummary {
        let oldConfig = store.config
        var credentials = store.credentials
        credentials.archiveCurrentLLMKeys(config: oldConfig)
        var config = oldConfig
        var candidates = memory.candidates
        let summary = apply(package: package, mode: mode, to: &config, candidates: &candidates)
        let normalized = CredentialsConfig.normalizedBaseURLKey
        if normalized(config.llmBaseURL) != normalized(oldConfig.llmBaseURL) {
            credentials.llmAPIKey = credentials.storedLLMAPIKey(forBaseURL: config.llmBaseURL) ?? ""
        }
        if normalized(config.backupLLMBaseURL) != normalized(oldConfig.backupLLMBaseURL) {
            credentials.backupLLMAPIKey = credentials.storedLLMAPIKey(forBaseURL: config.backupLLMBaseURL) ?? ""
        }
        let oldCandidates = memory.candidates
        if candidates != oldCandidates { try memory.replaceCandidates(candidates) }
        do {
            credentials = try store.writeConfigAndCredentials(config, credentials)
        } catch {
            if candidates != oldCandidates { try memory.replaceCandidates(oldCandidates) }
            throw error
        }
        store.config = config
        store.credentials = credentials
        return summary
    }
}
