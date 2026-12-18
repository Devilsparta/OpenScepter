import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v0.9.0 Vocabulary Memory & Voice Skills")
struct V090MemoryAndSkillsTests {
    // MARK: - 1. VocabularyMemoryMiner Local Deterministic Extraction & Guardrails

    @Test("VocabularyMemoryMiner extracts Melos CI => Melos CLI with Melos CLI hotword from ASCII word-boundary diff")
    func extractASCIIProperNounPhraseCorrection() throws {
        let record = HistoryRecord(
            kind: .mouthpiece,
            appName: "Antigravity",
            sourceText: "这台机器上还没有装 Melos CI 的环境，帮我检查一下",
            voiceInstruction: "把 Melos CI 改成 Melos CLI",
            resultText: "这台机器上还没有装 Melos CLI 的环境，帮我检查一下"
        )

        let candidate = try #require(VocabularyMemoryMiner.extractLocalCandidate(from: record))
        #expect(candidate.kind == .replacement)
        #expect(candidate.source == "Melos CI")
        #expect(candidate.target == "Melos CLI")
        #expect(candidate.alsoAddHotword == true)
        #expect(candidate.vocabularyEntriesToInsert == ["Melos CI=>Melos CLI", "Melos CLI"])
    }

    @Test("VocabularyMemoryMiner auto-expands single-char Chinese homophone edit to phrase and never emits 毒=>读")
    func extractSingleCharChineseHomophoneExpandsContextSafely() throws {
        let record = HistoryRecord(
            kind: .mouthpiece,
            appName: "D-Chat",
            sourceText: "刚发你的文档，那个你有毒吗？",
            voiceInstruction: "毒改成读",
            resultText: "刚发你的文档，那个你有读吗？"
        )

        let candidate = try #require(VocabularyMemoryMiner.extractLocalCandidate(from: record))
        #expect(candidate.kind == .replacement)
        #expect(candidate.source == "你有毒吗")
        #expect(candidate.target == "你有读吗")
        #expect(candidate.source != "毒")
        #expect((candidate.source?.count ?? 0) >= 2)
        #expect(candidate.vocabularyEntriesToInsert == ["你有毒吗=>你有读吗"])
    }

    @Test("VocabularyMemoryMiner rejects full-sentence rewrites and translations")
    func filterOutLongSentenceRewrites() {
        let translationRecord = HistoryRecord(
            kind: .mouthpiece,
            appName: "Mail",
            sourceText: "今天下午三点半的架构评审会因为我临时有事可能需要推迟半个小时，请大家提前知悉。",
            voiceInstruction: "翻译成专业英文",
            resultText: "Due to an unexpected conflict, today's 3:30 PM architecture review meeting will be postponed by 30 minutes. Thank you for your understanding."
        )
        #expect(VocabularyMemoryMiner.extractLocalCandidate(from: translationRecord) == nil)

        let fullRewriteRecord = HistoryRecord(
            kind: .mouthpiece,
            appName: "D-Chat",
            sourceText: "那个接口写得实在太烂了根本没法联调，让他赶紧重写一下不要耽误上线进度",
            voiceInstruction: "改得礼貌专业一点",
            resultText: "您好，当前接口在联调阶段存在几处字段与文档不一致的问题，烦请协助尽快对齐修复，以免影响整体上线节奏，感谢支持。"
        )
        #expect(VocabularyMemoryMiner.extractLocalCandidate(from: fullRewriteRecord) == nil)

        // Dictation records must also be ignored
        let dictationRecord = HistoryRecord(
            kind: .dictation,
            appName: "Notes",
            sourceText: "测试原文",
            resultText: "测试结果"
        )
        #expect(VocabularyMemoryMiner.extractLocalCandidate(from: dictationRecord) == nil)
    }

    @Test("VocabularyMemoryMiner LLM JSON parser strips code fences, filters unsafe single-char rules, and skips existing vocab")
    func parseLLMSummaryResponseEnforcesGuardrails() {
        let fencedJSON = """
        ```json
        {
          "summaryText": "今日高频改词集中在命令行工具缩写与同音短语纠错。",
          "candidates": [
            {"kind": "replacement", "source": "毒", "target": "读", "alsoAddHotword": false, "reason": "单字危险规则应被拦截"},
            {"kind": "replacement", "source": "a", "target": "b", "alsoAddHotword": false, "reason": "单字母危险规则应被拦截"},
            {"kind": "replacement", "source": "Melos CI", "target": "Melos CLI", "alsoAddHotword": true, "reason": "CLI 工具缩写误识"},
            {"kind": "hotword", "source": null, "target": "Antigravity", "alsoAddHotword": true, "reason": "已在词库中应跳过"},
            {"kind": "hotword", "target": "WhisPromptKit", "alsoAddHotword": true, "reason": "新专有名词"}
          ]
        }
        ```
        """

        let parsed = VocabularyMemoryMiner.parseLLMSummaryResponse(
            fencedJSON,
            existingVocabulary: ["Antigravity", "OpenScepter"]
        )
        #expect(parsed.summaryText.contains("命令行工具"))
        #expect(parsed.candidates.count == 2)
        #expect(parsed.candidates[0].source == "Melos CI")
        #expect(parsed.candidates[0].target == "Melos CLI")
        #expect(parsed.candidates[1].kind == .hotword)
        #expect(parsed.candidates[1].target == "WhisPromptKit")
    }

    // MARK: - 2. VocabularyMemoryStore Full Lifecycle (Ingest, Dedup, Approve, Dismiss, Persistence)

    @Test("VocabularyMemoryStore ingests, deduplicates, approves into ConfigStore, respects dismiss, and persists across reloads")
    @MainActor
    func vocabularyMemoryStoreEndToEndLifecycle() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterV090MemStore-\(UUID().uuidString)", isDirectory: true)
        let emptyOfficialDir = tempDir.appendingPathComponent("empty-whisprompt", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configStore = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: emptyOfficialDir)
        let memoryStore = VocabularyMemoryStore(baseDirectory: tempDir)

        let rec1 = HistoryRecord(
            kind: .mouthpiece,
            appName: "Antigravity",
            sourceText: "这里没有装 Melos CI 的工具",
            voiceInstruction: "改成 Melos CLI",
            resultText: "这里没有装 Melos CLI 的工具"
        )
        let rec2 = HistoryRecord(
            kind: .mouthpiece,
            appName: "Antigravity",
            sourceText: "本地也缺 Melos CI 呢",
            voiceInstruction: "改成 Melos CLI",
            resultText: "本地也缺 Melos CLI 呢"
        )
        let rec3 = HistoryRecord(
            kind: .mouthpiece,
            appName: "D-Chat",
            sourceText: "那个你有毒吗？",
            voiceInstruction: "改成读",
            resultText: "那个你有读吗？"
        )

        memoryStore.ingestRecords([rec1, rec2, rec3], existingVocabulary: configStore.config.customVocabulary)
        #expect(memoryStore.pendingCandidates.count == 2)

        let melosCand = try #require(memoryStore.pendingCandidates.first { $0.source == "Melos CI" })
        #expect(melosCand.occurrenceCount == 2)

        let duCand = try #require(memoryStore.pendingCandidates.first { $0.source == "你有毒吗" })
        #expect(duCand.target == "你有读吗")

        // Approve Melos CI => Melos CLI (inserts both replacement rule and Melos CLI hotword)
        memoryStore.approve(melosCand.id, hotwordOnly: false, into: configStore)
        #expect(configStore.config.customVocabulary.contains("Melos CI=>Melos CLI"))
        #expect(configStore.config.customVocabulary.contains("Melos CLI"))

        // Dismiss 你有毒吗 => 你有读吗
        memoryStore.dismiss(duCand.id)
        #expect(memoryStore.pendingCandidates.isEmpty)

        // New occurrence of dismissed candidate must NOT resurrect it to pending
        let rec4 = HistoryRecord(
            kind: .mouthpiece,
            appName: "D-Chat",
            sourceText: "请问那个你有毒吗？",
            voiceInstruction: "改成读",
            resultText: "请问那个你有读吗？"
        )
        memoryStore.ingestRecords([rec4], existingVocabulary: configStore.config.customVocabulary)
        #expect(memoryStore.pendingCandidates.isEmpty)

        // Offline runSummary (no llmAPIKey) generates local summary report without error
        await memoryStore.runSummary(records: [rec1, rec2, rec3, rec4], configStore: configStore, scopeTitle: "今日")
        #expect(memoryStore.latestReport != nil)
        #expect(memoryStore.latestReport?.analyzedCount == 4)
        #expect(memoryStore.isSummarizing == false)

        // Reload from disk verifies persistence
        let reloaded = VocabularyMemoryStore(baseDirectory: tempDir)
        #expect(reloaded.candidates.count == 2)
        #expect(reloaded.candidates.first(where: { $0.source == "Melos CI" })?.status == .approved)
        #expect(reloaded.candidates.first(where: { $0.source == "你有毒吗" })?.status == .dismissed)
        #expect(reloaded.latestReport?.analyzedCount == 4)
        #expect(reloaded.processedRecordIDs.contains(rec1.id))
    }

    // MARK: - 3. OfficialSkillsImporter Lossless Migration

    @Test("OfficialSkillsImporter losslessly imports workmsg custom tone, D-Chat binding, enabled state, custom skill, and global rule")
    func officialSkillsImporterLosslessMigration() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterV090SkillsImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let officialJSON = """
        {
          "document": {
            "version": 3,
            "locale": "zh",
            "global": {
              "enabled": true,
              "rule": "中英文之间自动保留一个空格"
            },
            "skills": [
              {
                "id": "workmsg",
                "preset": "workmsg",
                "name": null,
                "tone": "你是职场消息整理器。\\n1. 删口水话\\n2. 严守时间节点\\n3. 帮我去除人身攻击",
                "icon": "msg",
                "enabled": true,
                "apps": [
                  { "bundleId": "com.dichat.desktop", "name": "D-Chat", "on": true }
                ],
                "webPages": []
              },
              {
                "id": "translate",
                "preset": "translate",
                "name": null,
                "tone": null,
                "icon": "lang",
                "enabled": false,
                "apps": [],
                "webPages": []
              },
              {
                "id": "custom-pr-review",
                "preset": null,
                "name": "PR 评审意见",
                "tone": "把口述评审意见整理为客观友善的 Code Review 建议。",
                "icon": "code",
                "enabled": true,
                "apps": [
                  { "bundleId": "com.google.Chrome", "name": "Chrome", "on": true }
                ],
                "webPages": []
              }
            ]
          }
        }
        """

        let skillsURL = tempDir.appendingPathComponent("skills.json")
        try officialJSON.write(to: skillsURL, atomically: true, encoding: .utf8)

        let imported = try #require(OfficialSkillsImporter.importSkills(from: skillsURL))
        #expect(imported.importedCount == 3)
        #expect(imported.globalRule == "中英文之间自动保留一个空格")

        let workmsg = try #require(imported.skills.first { $0.presetID == "workmsg" })
        #expect(workmsg.isEnabled == true)
        #expect(workmsg.importedFromOfficial == true)
        #expect(workmsg.systemPrompt.contains("3. 帮我去除人身攻击"))
        #expect(workmsg.boundApps.contains(where: { $0.bundleIdentifier == "com.dichat.desktop" && $0.name == "D-Chat" && $0.isEnabled }))

        let customSkill = try #require(imported.skills.first { $0.id == "custom-pr-review" })
        #expect(customSkill.presetID == nil)
        #expect(customSkill.name == "PR 评审意见")
        #expect(customSkill.iconName == "terminal")
        #expect(customSkill.isEnabled == true)
        #expect(customSkill.boundApps.first?.bundleIdentifier == "com.google.Chrome")

        // Verify ConfigStore auto-imports once on load when didImportOfficialSkills == false
        let configDir = tempDir.appendingPathComponent("cfg", isDirectory: true)
        let store = ConfigStore(baseDirectory: configDir, whisPromptSupportDirectory: tempDir)
        #expect(store.config.didImportOfficialSkills == true)
        #expect(store.config.globalSkillExtraRule == "中英文之间自动保留一个空格")
        let storeWorkmsg = try #require(store.config.voiceSkills.first { $0.presetID == "workmsg" })
        #expect(storeWorkmsg.systemPrompt.contains("3. 帮我去除人身攻击"))
        #expect(storeWorkmsg.boundApps.contains(where: { $0.bundleIdentifier == "com.dichat.desktop" }))
    }

    // MARK: - 4. SkillMatcher & Short-Utterance 0ms Bypass Protection

    @Test("SkillMatcher matches by Bundle ID, skips disabled skills, and honors short-utterance bypass rules")
    func skillMatcherAndShortUtteranceBypass() throws {
        var config = AppConfig()
        // Explicitly disable Global Skill fallback here to test pure per-app binding behavior.
        config.globalSkillEnabled = false

        // Default presets (8 built-in regular skills) are all disabled, so nothing triggers out-of-the-box
        #expect(config.voiceSkills.count == 8)
        #expect(config.voiceSkills.allSatisfy { !$0.isEnabled })
        #expect(SkillMatcher.matchedSkill(for: "com.dichat.desktop", in: config) == nil)

        // Enable workmsg for D-Chat and translate for Slack
        let workIdx = try #require(config.voiceSkills.firstIndex { $0.presetID == "workmsg" })
        config.voiceSkills[workIdx].isEnabled = true
        config.voiceSkills[workIdx].boundApps = [
            SkillBoundApp(bundleIdentifier: "com.dichat.desktop", name: "D-Chat", isEnabled: true),
            SkillBoundApp(bundleIdentifier: "com.tencent.xinWeChat", name: "微信", isEnabled: false)
        ]

        let transIdx = try #require(config.voiceSkills.firstIndex { $0.presetID == "translate" })
        config.voiceSkills[transIdx].isEnabled = true
        config.voiceSkills[transIdx].boundApps = [
            SkillBoundApp(bundleIdentifier: "com.tinyspeck.slackmacgap", name: "Slack", isEnabled: true)
        ]

        // Case-insensitive bundle ID match succeeds for enabled app
        let matchedDChat = try #require(SkillMatcher.matchedSkill(for: "COM.DICHAT.DESKTOP", in: config))
        #expect(matchedDChat.presetID == "workmsg")

        // Disabled bound app does NOT trigger
        #expect(SkillMatcher.matchedSkill(for: "com.tencent.xinWeChat", in: config) == nil)

        // Unbound app does NOT trigger
        #expect(SkillMatcher.matchedSkill(for: "com.google.antigravity", in: config) == nil)

        // Global switch disables all skills
        var disabledGlobalConfig = config
        disabledGlobalConfig.skillsGlobalEnabled = false
        #expect(SkillMatcher.matchedSkill(for: "com.dichat.desktop", in: disabledGlobalConfig) == nil)

        // Short-utterance bypass for workmsg (default bypassShortUtterances == true, minCharacterCountForRewrite == 10)
        #expect(matchedDChat.bypassShortUtterances == true)
        #expect(matchedDChat.minCharacterCountForRewrite == 10)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: matchedDChat, transcript: "好的收到") == false)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: matchedDChat, transcript: "  好的收到  ") == false)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: matchedDChat, transcript: "你跟他说下午三点半的评审会我可能会晚到十分钟") == true)

        // Translate preset has bypassShortUtterances == false, so short phrases STILL trigger translation
        let matchedTranslate = try #require(SkillMatcher.matchedSkill(for: "com.tinyspeck.slackmacgap", in: config))
        #expect(matchedTranslate.bypassShortUtterances == false)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: matchedTranslate, transcript: "好的收到") == true)
    }

    @Test("Backward compatibility: legacy AppConfig and HistoryRecord JSON decode cleanly with v0.9.0 defaults")
    func legacyJSONBackwardCompatibility() throws {
        let legacyConfigJSON = """
        {
          "isEnabled": true,
          "triggerKeyCode": 64
        }
        """
        let decodedCfg = try JSONDecoder().decode(AppConfig.self, from: Data(legacyConfigJSON.utf8))
        #expect(decodedCfg.autoDailyVocabSummaryEnabled == true)
        #expect(decodedCfg.skillsGlobalEnabled == true)
        #expect(decodedCfg.globalSkillExtraRule == "")
        #expect(decodedCfg.voiceSkills.count == 8)
        #expect(decodedCfg.didImportOfficialSkills == false)

        let legacyHistoryJSON = """
        [
          {
            "id": "11111111-1111-1111-1111-111111111111",
            "timestamp": "2026-12-17T10:00:00Z",
            "kind": "dictation",
            "appName": "Notes",
            "resultText": "旧版历史记录"
          }
        ]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decodedHistory = try decoder.decode([HistoryRecord].self, from: Data(legacyHistoryJSON.utf8))
        #expect(decodedHistory.count == 1)
        #expect(decodedHistory[0].appliedSkillName == nil)
        #expect(decodedHistory[0].resultText == "旧版历史记录")
    }
}
