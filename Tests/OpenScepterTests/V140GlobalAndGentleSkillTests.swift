import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v1.4.0 Global Skill Fallback & Gentle Partner Regular Skill")
struct V140GlobalAndGentleSkillTests {
    // MARK: - 1. 4-Tier SkillMatcher Priority

    @Test("SkillMatcher enforces 4-tier priority: App-bound regular skill > Global Skill fallback > nil, and respects master switch")
    func fourTierSkillMatchingPriority() throws {
        var config = AppConfig()
        #expect(config.skillsGlobalEnabled == true)
        #expect(config.globalSkillEnabled == true)

        // 1. Unbound app (or nil bundle ID) falls back to Global Skill when globalSkillEnabled == true
        let fallback = try #require(SkillMatcher.matchedSkill(for: "com.apple.Notes", in: config))
        #expect(fallback.isGlobalSkill == true)
        #expect(fallback.id == VoiceSkill.globalSkillID)
        #expect(fallback.name == "全局技能")

        let nilBundleFallback = try #require(SkillMatcher.matchedSkill(for: nil, in: config))
        #expect(nilBundleFallback.isGlobalSkill == true)

        // 2. Enabled app-bound regular skill (e.g. D-Chat -> workmsg) takes precedence over Global Skill
        let workIdx = try #require(config.voiceSkills.firstIndex { $0.presetID == "workmsg" })
        config.voiceSkills[workIdx].isEnabled = true
        config.voiceSkills[workIdx].boundApps = [
            SkillBoundApp(bundleIdentifier: "com.dichat.desktop", name: "D-Chat", isEnabled: true)
        ]

        let dchatMatched = try #require(SkillMatcher.matchedSkill(for: "com.dichat.desktop", in: config))
        #expect(dchatMatched.presetID == "workmsg")
        #expect(dchatMatched.isGlobalSkill == false)

        // Other unbound apps still fall back to Global Skill
        let otherAppMatched = try #require(SkillMatcher.matchedSkill(for: "com.google.antigravity", in: config))
        #expect(otherAppMatched.isGlobalSkill == true)

        // 3. Disabling globalSkillEnabled returns nil for unbound apps while keeping app-bound skill working
        config.globalSkillEnabled = false
        #expect(SkillMatcher.matchedSkill(for: "com.google.antigravity", in: config) == nil)
        #expect(SkillMatcher.matchedSkill(for: "com.dichat.desktop", in: config)?.presetID == "workmsg")

        // 4. Turning off master skillsGlobalEnabled disables BOTH app-bound skills and Global Skill
        config.globalSkillEnabled = true
        config.skillsGlobalEnabled = false
        #expect(SkillMatcher.matchedSkill(for: "com.dichat.desktop", in: config) == nil)
        #expect(SkillMatcher.matchedSkill(for: "com.google.antigravity", in: config) == nil)
    }

    // MARK: - 2. Global Skill Smart Short-Utterance Rules

    @Test("Global Skill bypasses clean ultra-short replies (好的/收到) at 0ms, still triggers on short filler/correction phrases, and honors bypass toggle")
    func globalSkillSmartShortUtteranceRules() {
        var config = AppConfig()
        config.globalSkillEnabled = true
        config.globalSkillBypassShortUtterances = true
        config.globalSkillMinCharacterCount = 5

        let globalSkill = VoiceSkill.makeGlobalSkill(from: config)
        #expect(globalSkill.isGlobalSkill == true)

        // Clean ultra-short replies (< 5 chars, no filler/correction markers) -> 0ms bypass
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "好的") == false)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "收到") == false)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "没问题") == false)

        // Short phrases WITH filler / self-correction / inline command markers -> STILL trigger Global Skill!
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "嗯好的") == true)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "不对四点") == true)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "那个行") == true)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "翻译下") == true)

        // Normal utterances (>= 5 chars) trigger Global Skill
        #expect(SkillMatcher.shouldTriggerRewrite(skill: globalSkill, transcript: "下午三点不对四点开会") == true)

        // Turning off bypassShortUtterances forces even 2-char "好的" through Global Skill
        config.globalSkillBypassShortUtterances = false
        let alwaysOnGlobal = VoiceSkill.makeGlobalSkill(from: config)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: alwaysOnGlobal, transcript: "好的") == true)
    }

    // MARK: - 3. Gentle Partner Regular Skill (#8)

    @Test("Gentle Partner preset exists at index 1 after workmsg, is regular (disabled by default), in C quick switch, and never bypasses short phrases")
    func gentlePartnerRegularSkillPreset() throws {
        #expect(VoiceSkill.defaultPresets.count == 8)
        #expect(VoiceSkill.defaultPresets[0].presetID == "workmsg")
        #expect(VoiceSkill.defaultPresets[1].presetID == "gentle_partner")

        let gentle = try #require(VoiceSkill.defaultPreset(for: "gentle_partner"))
        #expect(gentle.id == "gentle_partner")
        #expect(gentle.name == "温柔伴侣")
        #expect(gentle.isGlobalSkill == false)
        #expect(gentle.isEnabled == false)
        #expect(gentle.bypassShortUtterances == false)
        #expect(gentle.includeInQuickSwitch == true)
        #expect(gentle.systemPrompt.contains("严禁无中生有强加"))

        // Even 4-char terse replies MUST trigger gentle rewriting!
        #expect(SkillMatcher.shouldTriggerRewrite(skill: gentle, transcript: "随便你吧") == true)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: gentle, transcript: "等会再说") == true)
        #expect(SkillMatcher.shouldTriggerRewrite(skill: gentle, transcript: "我不知道") == true)

        // Sample test utterance is populated
        #expect(VoiceSkill.sampleTestUtterance(for: gentle).contains("餐厅"))
    }

    // MARK: - 4. Lossless v1.3.0 -> v1.4.0 Migration & Respecting Subsequent User Edits

    @Test("Upgrading legacy v1.3.0 config injects gentle_partner losslessly without overwriting custom workmsg prompt, enables Global Skill, and respects later user overrides")
    func v130ToV140LosslessMigrationAndUserOverrideRespect() throws {
        // Simulate a v1.3.0 config.json with 7 skills (including user's custom imported workmsg prompt)
        // and NO v1.4.0 keys (`didMigrateV140GlobalAndGentleSkill`, `globalSkillEnabled`, etc.)
        let legacySevenSkills = VoiceSkill.defaultPresets.filter { $0.presetID != "gentle_partner" }.map { skill -> VoiceSkill in
            var copy = skill
            if copy.presetID == "workmsg" {
                copy.isEnabled = true
                copy.importedFromOfficial = true
                copy.systemPrompt = "用户自定义职场规则：3. 帮我去除人身攻击"
                copy.boundApps = [SkillBoundApp(bundleIdentifier: "com.dichat.desktop", name: "D-Chat", isEnabled: true)]
            }
            return copy
        }
        #expect(legacySevenSkills.count == 7)

        let skillsData = try JSONEncoder().encode(legacySevenSkills)
        let skillsJSONArray = try #require(String(data: skillsData, encoding: .utf8))
        let legacyV130JSON = """
        {
          "isEnabled": true,
          "triggerKeyCode": 64,
          "skillsGlobalEnabled": true,
          "didImportOfficialSkills": true,
          "didMigrateButtonCLongPressSkillPicker": true,
          "voiceSkills": \(skillsJSONArray)
        }
        """

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterV140Migration-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        try Data(legacyV130JSON.utf8).write(to: configURL)

        // First load executes one-time v1.4.0 migration and persists to disk
        let store = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: tempDir.appendingPathComponent("empty"))
        #expect(store.config.didMigrateV140GlobalAndGentleSkill == true)
        #expect(store.config.globalSkillEnabled == true)
        #expect(store.config.voiceSkills.count == 8)
        #expect(store.config.voiceSkills[0].presetID == "workmsg")
        #expect(store.config.voiceSkills[1].presetID == "gentle_partner")

        // User's custom workmsg prompt & D-Chat binding MUST be 100% intact!
        let preservedWorkmsg = store.config.voiceSkills[0]
        #expect(preservedWorkmsg.systemPrompt == "用户自定义职场规则：3. 帮我去除人身攻击")
        #expect(preservedWorkmsg.isEnabled == true)
        #expect(preservedWorkmsg.boundApps.first?.bundleIdentifier == "com.dichat.desktop")

        // Now user manually disables Global Skill AND deletes gentle_partner
        store.update { cfg in
            cfg.globalSkillEnabled = false
            cfg.voiceSkills.removeAll { $0.presetID == "gentle_partner" }
        }

        // Reloading from disk MUST strictly respect user's choices (no resurrection!)
        let reloaded = ConfigStore(baseDirectory: tempDir, whisPromptSupportDirectory: tempDir.appendingPathComponent("empty"))
        #expect(reloaded.config.didMigrateV140GlobalAndGentleSkill == true)
        #expect(reloaded.config.globalSkillEnabled == false)
        #expect(reloaded.config.voiceSkills.count == 7)
        #expect(!reloaded.config.voiceSkills.contains { $0.presetID == "gentle_partner" })
    }

    // MARK: - 5. DictationSkillSelector Seamless Synergy with Global Skill & Long-Press C

    @Test("DictationSkillSelector starting on Global Skill jumps to workmsg on 1st C, gentle_partner on 2nd C, and cycles cleanly to rawDictation")
    func selectorSynergyWithGlobalSkillAndLongPressC() {
        let config = AppConfig()
        let globalSkill = VoiceSkill.makeGlobalSkill(from: config)
        var selector = DictationSkillSelector(
            voiceSkills: config.voiceSkills,
            initialMatchedSkill: globalSkill
        )

        // Layout: [0: rawDictation, 1: globalSkill, 2: workmsg, 3: gentle_partner, ...]
        #expect(selector.options.count == 10)
        #expect(selector.options[0] == .rawDictation)
        #expect(selector.options[1].skill?.isGlobalSkill == true)
        #expect(selector.options[2].skill?.presetID == "workmsg")
        #expect(selector.options[3].skill?.presetID == "gentle_partner")
        #expect(selector.confirmedOption.skill?.isGlobalSkill == true)
        #expect(selector.hudConfirmedSkillLabel == "🌐 全局技能")

        // Long-press C opens capsule -> calls cycleNext() once -> lands straight on workmsg (index 2)
        selector.cycleNext()
        #expect(selector.previewIndex == 2)
        #expect(selector.effectiveSkillForFinish?.presetID == "workmsg")
        #expect(selector.hudConfirmedSkillLabel == "⚡ 职场即时消息")

        // Tap C once -> lands straight on gentle_partner (index 3)
        selector.cycleNext()
        #expect(selector.previewIndex == 3)
        #expect(selector.effectiveSkillForFinish?.presetID == "gentle_partner")
        #expect(selector.hudConfirmedSkillLabel == "⚡ 温柔伴侣")

        // Cycle around remaining 6 skills -> wraps cleanly to index 0 (.rawDictation) to force 0ms raw output
        for _ in 0..<7 {
            selector.cycleNext()
        }
        #expect(selector.previewIndex == 0)
        #expect(selector.confirmedOption == .rawDictation)
        #expect(selector.effectiveSkillForFinish == nil)
        #expect(selector.hudConfirmedSkillLabel == "原话直出")
    }
}
