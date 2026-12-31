import Foundation
import Testing
@testable import OpenScepterCore

@Suite("Portable profiles")
struct ProfileTransferTests {
    private typealias Service = ProfileTransferService
    private let version = "1.6.4"
    private let credentials = CredentialsConfig(
        volcengineAppKey: "fixture-app", volcengineAccessKey: "fixture-access",
        llmAPIKey: "fixture-first", backupLLMAPIKey: "fixture-second",
        dashscopeAPIKey: "fixture-speech", localASRKey: "fixture-asr"
    )

    private func candidate(_ target: String, source: String? = nil,
                           status: VocabularyCandidateStatus = .pending) -> VocabularyCandidate {
        VocabularyCandidate(kind: source == nil ? .hotword : .replacement, source: source, target: target,
                            lastSeenAt: Date(timeIntervalSince1970: 1234), status: status)
    }

    private func package(_ config: AppConfig, _ candidates: [VocabularyCandidate] = []) throws -> OpenScepterProfilePackage {
        try Service.decodePackage(from: Service.exportData(config: config, candidates: candidates, appVersion: version))
    }

    @Test func exportIsAllowlistedAndOmitsDictationSamples() throws {
        var config = AppConfig()
        config.selectedMicrophoneUID = "private-device"
        config.preferredMicrophoneKeyword = "private-mic"
        config.localQwenEndpoint = "https://private-endpoint.test"
        var suggestion = candidate("Swift")
        suggestion.sampleInstruction = "private-dictation"
        let data = try Service.exportData(config: config, candidates: [
            suggestion, candidate("ignored", status: .dismissed), candidate("approved", status: .approved)
        ], appVersion: version)
        try Service.checkForSavedKeys(in: data, credentials: credentials)
        let json = String(decoding: data, as: UTF8.self)
        for forbidden in ["llmAPIKeysByBaseURL", "llmAPIKey", "backupLLMAPIKey", "dashscopeAPIKey", "volcengineAppKey",
                          "volcengineAccessKey", "localASRKey", "credentials", "history.json", "fixture-",
                          "private-", "keyboardInput", "buttonBindings", "selectedMicrophoneUID",
                          "preferredMicrophoneKeyword", "sampleInstruction", "localQwenEndpoint"] {
            #expect(!json.contains(forbidden))
        }
        let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(root.keys) == ["schemaVersion", "exportedAt", "appVersion", "config", "vocabCandidates"])
        let portable = try #require(root["config"] as? [String: Any])
        let fields = """
        customVocabulary voiceSkills skillsGlobalEnabled globalSkillEnabled globalSkillSystemPrompt
        globalSkillExtraRule globalSkillBypassShortUtterances globalSkillMinCharacterCount prompts
        llmBaseURL llmModel llmDisableThinking llmPrewarmEnabled llmTemperature llmPrimaryTimeoutSeconds
        backupLLMEnabled backupLLMBaseURL backupLLMModel backupLLMDisableThinking autoSelectAllEnabled
        autoSelectAllBundleIDs asrProvider appleSpeechLocale volcengineEndpoint volcengineResourceId
        volcengineEnableDDC dashscopeEndpoint dashscopeModel dashscopeLanguage localQwenModel localQwenMode
        localQwenSource localQwenPreview vadGateEnabled vadSensitivity autoDailyVocabSummaryEnabled
        completionPopupEnabled completionPopupDurationSeconds completionPopupSoundEnabled
        completionPopupSuppressWhenHostFrontmost completionPopupIncludeWaitingForInput
        completionPopupHardwareControlEnabled completionPopupHapticEnabled reverseNormalWheelDirection
        reverseSwitcherWheelDirection holdThresholdMs swapHoldAndTapActions doubleTapAvoidanceEnabled
        doubleTapAvoidanceMs enableCompanionButtons touchpadEnabled
        """
        #expect(Set(portable.keys) == Set(fields.split(whereSeparator: \.isWhitespace).map(String.init)))
        let decoded = try Service.decodePackage(from: data)
        #expect(decoded.config == PortableConfig(config: config))
        #expect(decoded.schemaVersion == 1 && decoded.appVersion == version)
        #expect(decoded.vocabCandidates.map(\.id) == [suggestion.id])
        #expect(decoded.vocabCandidates.first?.lastSeenAt == suggestion.lastSeenAt)
        let date = try #require(root["exportedAt"] as? String)
        #expect(ISO8601DateFormatter().date(from: date) == decoded.exportedAt)
    }

    @Test func mergePreservesOrderUpdatesSkillsAndDoesNotResurrectReviewedItems() throws {
        let localOnly = VoiceSkill(id: "local", name: "保留", systemPrompt: "local")
        let old = VoiceSkill(id: "shared", name: "旧", systemPrompt: "old")
        let updated = VoiceSkill(id: "shared", name: "新", systemPrompt: "new", isEnabled: true,
                                 boundApps: [.init(bundleIdentifier: "test.app", name: "Test")])
        let imported = VoiceSkill(id: "extra", name: "新增", systemPrompt: "extra")
        var config = AppConfig(customVocabulary: ["  Swift ", "本机", "swift", ""],
                               autoSelectAllBundleIDs: ["local.app", "Shared.App"], voiceSkills: [old, localOnly])
        config.preferredMicrophoneKeyword = "local"
        config.selectedMicrophoneUID = "uid"
        config.setBindings(.init(single: .voiceDictation), for: .buttonC)
        let bindings = config.buttonBindings
        var source = AppConfig(customVocabulary: ["SWIFT", " 远端 ", "远端", " "],
                               autoSelectAllBundleIDs: ["shared.app ", "extra.app"], voiceSkills: [updated, imported])
        source.globalSkillExtraRule = "rule"
        source.prompts.modifySystemPrompt = "prompt"
        source.llmBaseURL = "https://primary.test"
        source.backupLLMModel = "qwen-plus"
        source.llmPrimaryTimeoutSeconds = 10
        source.reverseSwitcherWheelDirection = true
        let kept = candidate("Existing")
        let reviewed = candidate("ignored", status: .dismissed)
        var candidates = [kept, reviewed, candidate("远端")]
        let newWord = candidate("New")
        let correction = candidate("Swift", source: "swft")
        let incoming = try package(source, [candidate("swift"), candidate("远端"), candidate(" EXISTING "),
                                            candidate("ignored"), newWord, candidate(" new "), correction,
                                            candidate("SWIFT ", source: " SWFT")])
        let result = Service.apply(package: incoming, mode: .merge, to: &config, candidates: &candidates)
        #expect(result == ProfileImportSummary(mode: .merge, addedVocabularyCount: 1, totalVocabularyCount: 3,
                                               mergedSkillCount: 2, addedCandidateCount: 2))
        #expect(config.customVocabulary == ["Swift", "本机", "远端"])
        #expect(config.autoSelectAllBundleIDs == ["local.app", "Shared.App", "extra.app"])
        #expect(config.voiceSkills == [updated, localOnly, imported])
        #expect(config.globalSkillExtraRule == "rule" && config.prompts.modifySystemPrompt == "prompt")
        #expect(config.llmBaseURL == source.llmBaseURL && config.backupLLMModel == "qwen-plus")
        #expect(config.llmPrimaryTimeoutSeconds == 10 && config.reverseSwitcherWheelDirection)
        #expect(config.preferredMicrophoneKeyword == "local" && config.selectedMicrophoneUID == "uid")
        #expect(config.buttonBindings == bindings)
        #expect(candidates == [kept, reviewed, newWord, correction])
        let repeated = Service.apply(package: incoming, mode: .merge, to: &config, candidates: &candidates)
        #expect(repeated.addedVocabularyCount == 0 && repeated.addedCandidateCount == 0)
        #expect(candidates == [kept, reviewed, newWord, correction])
    }

    @Test func replaceCopiesOnlyPortableFields() throws {
        var local = AppConfig(preferredMicrophoneKeyword: "local", customVocabulary: ["old"])
        local.keyboardInput.microphoneUID = "local-input"
        local.triggerKeyCode = 42
        local.setBindings(.init(single: .voiceDictation), for: .buttonC)
        let original = local
        var source = AppConfig(asrProvider: .appleNative, customVocabulary: ["only"], llmTemperature: 0.65,
                               backupLLMEnabled: false, autoSelectAllBundleIDs: ["only.app"],
                               voiceSkills: [.init(name: "唯一", systemPrompt: "rule")])
        source.globalSkillSystemPrompt = "global"
        source.completionPopupDurationSeconds = 12
        source.vadGateEnabled = false
        source.holdThresholdMs = 500
        source.localQwenPreview = false
        let reviewed = candidate("approved", status: .approved)
        var candidates = [candidate("old"), reviewed]
        let new = candidate("new")
        let incoming = try package(source, [new])
        let result = Service.apply(package: incoming, mode: .replace, to: &local, candidates: &candidates)
        #expect(PortableConfig(config: local) == incoming.config)
        #expect(local.preferAppleNativeASR)
        #expect(local.keyboardInput == original.keyboardInput && local.triggerKeyCode == original.triggerKeyCode)
        #expect(local.buttonBindings == original.buttonBindings && local.preferredMicrophoneKeyword == "local")
        #expect(candidates == [reviewed, new])
        #expect(result.mode == .replace && result.totalVocabularyCount == 1 && result.addedCandidateCount == 1)
    }

    @Test(arguments: [ProfileImportMode.merge, .replace])
    func persistedImportLeavesCredentialsAndHistoryUntouched(mode: ProfileImportMode) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        let memory = VocabularyMemoryStore(baseDirectory: root)
        store.config.customVocabulary = ["local"]
        store.credentials = credentials
        try store.save()
        let archived = store.credentials
        let historyURL = root.appendingPathComponent("history.json")
        HistoryStore(baseDirectory: root).append(
            HistoryRecord(kind: .dictation, appName: "Test", resultText: "private-history", llmRoute: "backup",
                          llmModel: "private-history-model", llmLatencyMs: 45, llmFailoverReason: "timeout")
        )
        let history = try Data(contentsOf: historyURL)
        let exported = try Service.exportData(config: store.config, candidates: memory.pendingCandidates, appVersion: version)
        let json = String(decoding: exported, as: UTF8.self)
        for field in ["history.json", "private-history", "resultText", "llmRoute", "llmLatencyMs", "llmFailoverReason"] {
            #expect(!json.contains(field))
        }
        let original = try Data(contentsOf: store.credentialsFileURL) + Data("\n".utf8)
        try original.write(to: store.credentialsFileURL)
        let suggestion = candidate("pending")
        let incoming = try package(AppConfig(customVocabulary: ["remote"]), [suggestion])
        _ = try Service.importProfile(incoming, mode: mode, into: store, memory: memory)
        #expect(store.credentials == archived)
        #expect(try Data(contentsOf: store.credentialsFileURL) == original)
        #expect(try Data(contentsOf: historyURL) == history)
        #expect(VocabularyMemoryStore(baseDirectory: root).pendingCandidates == [suggestion])
        let loaded = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(loaded.config.customVocabulary == (mode == .merge ? ["local", "remote"] : ["remote"]))
        #expect(loaded.credentials == archived)
    }

    @Test(arguments: [ProfileImportMode.merge, .replace])
    func importArchivesBothRoutesAndRestoresOnlyMatchingKeys(mode: ProfileImportMode) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        let memory = VocabularyMemoryStore(baseDirectory: root)
        let old = store.config
        store.credentials = credentials
        var incoming = old
        incoming.llmBaseURL = "https://unknown.test/Primary"
        incoming.backupLLMBaseURL = "https://unknown.test/Backup"
        _ = try Service.importProfile(package(incoming), mode: mode, into: store, memory: memory)
        #expect(store.credentials.llmAPIKey.isEmpty && store.credentials.backupLLMAPIKey.isEmpty)
        #expect(DualCloudLLMRouter(config: store.config, credentials: store.credentials).backup == nil)
        #expect(store.credentials.storedLLMAPIKey(forBaseURL: old.llmBaseURL) == credentials.llmAPIKey)
        #expect(store.credentials.storedLLMAPIKey(forBaseURL: old.backupLLMBaseURL) == credentials.backupLLMAPIKey)
        #expect(store.credentials.storedLLMAPIKey(forBaseURL: incoming.llmBaseURL) == nil)
        #expect(store.credentials.storedLLMAPIKey(forBaseURL: incoming.backupLLMBaseURL) == nil)
        let restarted = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(restarted.credentials == store.credentials)
        #expect(restarted.config.llmBaseURL == incoming.llmBaseURL)
        #expect(restarted.config.backupLLMBaseURL == incoming.backupLLMBaseURL)

        incoming.llmBaseURL = old.backupLLMBaseURL + "///"
        incoming.backupLLMBaseURL = old.llmBaseURL.uppercased()
        _ = try Service.importProfile(package(incoming), mode: mode, into: restarted, memory: memory)
        #expect(restarted.credentials.llmAPIKey == credentials.backupLLMAPIKey)
        #expect(restarted.credentials.backupLLMAPIKey == credentials.llmAPIKey)
        #expect(restarted.credentials.dashscopeAPIKey == credentials.dashscopeAPIKey)
        let restored = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(restored.credentials == restarted.credentials)
        #expect(restored.config.llmBaseURL == incoming.llmBaseURL)
        #expect(restored.config.backupLLMBaseURL == incoming.backupLLMBaseURL)
    }

    @Test func equivalentURLsDoNotReactivateDisabledBackup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        store.credentials = credentials
        store.disableBackupLLM()
        var incoming = store.config
        incoming.backupLLMBaseURL += "///"
        _ = try Service.importProfile(package(incoming), mode: .merge, into: store, memory: VocabularyMemoryStore(baseDirectory: root))
        #expect(store.credentials.backupLLMAPIKey.isEmpty && !store.config.backupLLMEnabled)
        #expect(store.credentials.storedLLMAPIKey(forBaseURL: incoming.backupLLMBaseURL) == credentials.backupLLMAPIKey)
    }

    @Test func failedCredentialPersistenceRollsBackSettingsAndInbox() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        let memory = VocabularyMemoryStore(baseDirectory: root)
        let kept = candidate("keep")
        try memory.replaceCandidates([kept])
        try store.save()
        let original = store.config
        let bytes = try Data(contentsOf: store.configFileURL)
        store.credentials = credentials
        try FileManager.default.createDirectory(at: store.credentialsFileURL, withIntermediateDirectories: true)
        let incoming = try package(AppConfig(llmBaseURL: "https://new.test"), [candidate("new")])
        #expect(throws: (any Error).self) {
            try Service.importProfile(incoming, mode: .replace, into: store, memory: memory)
        }
        #expect(store.config == original && store.credentials == credentials)
        #expect(try Data(contentsOf: store.configFileURL) == bytes)
        #expect(memory.pendingCandidates == [kept])
        #expect(VocabularyMemoryStore(baseDirectory: root).pendingCandidates == [kept])
    }

    @Test func explicitEmptyReplacementSurvivesReload() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        let memory = VocabularyMemoryStore(baseDirectory: root)
        let incoming = try package(AppConfig(customVocabulary: [], voiceSkills: []))
        _ = try Service.importProfile(incoming, mode: .replace, into: store, memory: memory)
        let loaded = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(loaded.config.customVocabulary.isEmpty)
        #expect(loaded.config.voiceSkills.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: loaded.credentialsFileURL.path))
    }

    @Test func failedSettingsWriteRestoresCandidateInbox() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        let memory = VocabularyMemoryStore(baseDirectory: root)
        let original = store.config
        let kept = candidate("keep")
        try memory.replaceCandidates([kept])
        try FileManager.default.createDirectory(at: store.configFileURL, withIntermediateDirectories: true)
        let incoming = try package(AppConfig(customVocabulary: ["remote"]), [candidate("new")])
        #expect(throws: (any Error).self) {
            try Service.importProfile(incoming, mode: .replace, into: store, memory: memory)
        }
        #expect(store.config == original)
        #expect(memory.pendingCandidates == [kept])
        #expect(VocabularyMemoryStore(baseDirectory: root).pendingCandidates == [kept])
    }

    @Test func invalidDataAndUnsupportedSchemasHaveReadableErrors() throws {
        let data = try Service.exportData(config: AppConfig(), candidates: [], appVersion: version)
        var root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        root["vocabCandidates"] = nil
        let legacy = try Service.decodePackage(from: JSONSerialization.data(withJSONObject: root))
        #expect(legacy.vocabCandidates.isEmpty)
        for version in [0, -1, 2, 999] {
            root["schemaVersion"] = version
            do {
                _ = try Service.decodePackage(from: JSONSerialization.data(withJSONObject: root))
                Issue.record("Unsupported schema accepted")
            } catch {
                #expect(error.localizedDescription.contains("不支持配置文件版本"))
            }
        }
        for bad in ["{", "{}", #"{"schemaVersion":1,"config":{}}"#, "null"] {
            do {
                _ = try Service.decodePackage(from: Data(bad.utf8))
                Issue.record("Corrupt profile accepted")
            } catch {
                #expect(error.localizedDescription.contains("配置文件格式错误"))
            }
        }
    }

    @Test func rejectsCredentialsInURLsAndCustomText() throws {
        for endpoint in ["https://example.test/?api_key=example", "https://user@example.test"] {
            #expect(throws: (any Error).self) { try package(AppConfig(llmBaseURL: endpoint)) }
        }
        #expect(throws: (any Error).self) { try package(AppConfig(customVocabulary: ["backupLLMAPIKey"])) }
        var config = AppConfig()
        config.prompts.generateSystemPrompt = "copied \(credentials.dashscopeAPIKey)"
        let data = try Service.exportData(config: config, candidates: [], appVersion: version)
        #expect(throws: (any Error).self) { try Service.checkForSavedKeys(in: data, credentials: credentials) }
    }

    @Test func exportRejectsVaultFieldAndInactiveKeysInFreeText() throws {
        #expect(throws: (any Error).self) { try package(AppConfig(customVocabulary: ["llmAPIKeysByBaseURL"])) }
        var saved = credentials
        saved.storeLLMAPIKey("fixture-archived", forBaseURL: "https://old.test")
        saved.storeLLMAPIKey("fixture-escaped\"/value", forBaseURL: "https://old.test/V2")
        let clean = try Service.exportData(config: AppConfig(), candidates: [], appVersion: version)
        try Service.checkForSavedKeys(in: clean, credentials: saved)
        for value in saved.llmAPIKeysByBaseURL.values {
            let data = try Service.exportData(config: AppConfig(), candidates: [candidate("copied \(value)")], appVersion: version)
            #expect(throws: (any Error).self) { try Service.checkForSavedKeys(in: data, credentials: saved) }
        }
    }
}
