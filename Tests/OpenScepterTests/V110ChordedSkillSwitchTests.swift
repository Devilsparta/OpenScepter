import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v1.1.0 Chorded Skill Switching")
struct V110ChordedSkillSwitchTests {
    private static let sampleSkills: [VoiceSkill] = [
        VoiceSkill(
            id: "workmsg",
            presetID: "workmsg",
            name: "职场即时消息",
            iconName: "bubble.left.and.bubble.right",
            systemPrompt: "职场整理",
            isEnabled: false,
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "translate",
            presetID: "translate",
            name: "口述直译英文",
            iconName: "globe",
            systemPrompt: "直译英文",
            isEnabled: false,
            bypassShortUtterances: false,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "excluded",
            presetID: nil,
            name: "隐藏技能",
            iconName: "wand.and.stars",
            systemPrompt: "隐藏",
            isEnabled: false,
            includeInQuickSwitch: false
        )
    ]

    @Test("First C tap jumps directly to first skill and applies immediately, wraps around to rawDictation, and B collapses preview strip")
    func cycleAndInstantApply() {
        var selector = DictationSkillSelector(
            voiceSkills: Self.sampleSkills,
            initialMatchedSkill: nil
        )

        // Ring contains [.rawDictation, workmsg, translate] (excludes includeInQuickSwitch == false)
        #expect(selector.options.count == 3)
        #expect(selector.options[0] == .rawDictation)
        #expect(selector.confirmedOption == .rawDictation)
        #expect(selector.previewIndex == nil)
        #expect(selector.wasManuallyConfirmed == false)
        #expect(selector.hudPreviewPills() == nil)

        // First tap C -> jumps immediately to index 1 (workmsg) and applies right away (v1.2.2 instant-apply)
        selector.cycleNext()
        #expect(selector.previewIndex == 1)
        #expect(selector.confirmedOption == .skill(Self.sampleSkills[0]))
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")
        #expect(selector.wasManuallyConfirmed == true)

        let pills = selector.hudPreviewPills()
        #expect(pills?.count == 3)
        #expect(pills?[1].isPreviewHighlighted == true)
        #expect(pills?[1].isCurrentlyConfirmed == true)

        // Second tap C -> index 2 (translate) applied immediately
        selector.cycleNext()
        #expect(selector.previewIndex == 2)
        #expect(selector.effectiveSkillForFinish?.id == "translate")

        // Third tap C -> wraps around to index 0 (.rawDictation) applied immediately
        selector.cycleNext()
        #expect(selector.previewIndex == 0)
        #expect(selector.confirmedOption == .rawDictation)
        #expect(selector.effectiveSkillForFinish == nil)

        // Fourth tap C -> back to index 1 (workmsg), then Button B collapses preview strip while keeping workmsg locked
        selector.cycleNext()
        #expect(selector.previewIndex == 1)
        selector.confirmPreviewSelection()
        #expect(selector.previewIndex == nil)
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.confirmedOption == .skill(Self.sampleSkills[0]))
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")
        #expect(selector.hudConfirmedSkillLabel == "⚡ 职场即时消息")
    }

    @Test("App auto-matched skill can be manually overridden back to rawDictation via C + B")
    func overrideAutoMatchedSkillBackToRawDictation() {
        let workSkill = Self.sampleSkills[0]
        var selector = DictationSkillSelector(
            voiceSkills: Self.sampleSkills,
            initialMatchedSkill: workSkill
        )

        #expect(selector.confirmedOption == .skill(workSkill))
        #expect(selector.wasManuallyConfirmed == false)

        // Auto-matched skill still obeys short-utterance bypass (< 10 chars)
        #expect(selector.shouldTriggerRewrite(transcript: "确认没问题") == false)
        #expect(selector.shouldTriggerRewrite(transcript: "今天下午三点半的评审会我可能会晚到十分钟") == true)

        // Cycle: currently at index 1 (workmsg) -> 1st tap C goes to index 2 (translate) -> 2nd tap C wraps to index 0 (.rawDictation)
        selector.cycleNext()
        #expect(selector.previewIndex == 2)
        selector.cycleNext()
        #expect(selector.previewIndex == 0)

        // Confirm .rawDictation
        selector.confirmPreviewSelection()
        #expect(selector.confirmedOption == .rawDictation)
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.effectiveSkillForFinish == nil)
        #expect(selector.shouldTriggerRewrite(transcript: "今天下午三点半的评审会我可能会晚到十分钟") == false)
        #expect(selector.hudConfirmedSkillLabel == "原话直出")
    }

    @Test("Manually confirmed skill bypasses short-utterance threshold even for 5-char utterances")
    func manuallyConfirmedSkillSkipsShortUtteranceBypass() {
        var selector = DictationSkillSelector(
            voiceSkills: Self.sampleSkills,
            initialMatchedSkill: nil
        )

        // Direct confirm without prior C tap picks options[1] (workmsg, which has bypassShortUtterances == true & minChars == 10)
        selector.confirmPreviewSelection()
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")

        // 5-char utterance MUST still run through the manually selected skill!
        #expect(selector.shouldTriggerRewrite(transcript: "确认没问题") == true)
        #expect(selector.shouldTriggerRewrite(transcript: "   ") == false)
    }

    @Test("Fallback includes all skills when includeInQuickSwitch is disabled on every skill, and legacy VoiceSkill JSON defaults includeInQuickSwitch to true")
    func fallbackRingAndLegacyJSONCompatibility() throws {
        let allDisabled = Self.sampleSkills.map { skill -> VoiceSkill in
            var copy = skill
            copy.includeInQuickSwitch = false
            return copy
        }
        let selector = DictationSkillSelector(voiceSkills: allDisabled, initialMatchedSkill: nil)
        // Fallback keeps rawDictation + all 3 skills so C key is never stuck
        #expect(selector.options.count == 4)

        // Legacy v0.9.0 / v1.0.0 VoiceSkill JSON without includeInQuickSwitch key
        let legacySkillJSON = """
        {
          "id": "workmsg",
          "presetID": "workmsg",
          "name": "职场即时消息",
          "subtitle": "去口癖",
          "iconName": "bubble.left.and.bubble.right",
          "systemPrompt": "整理职场消息",
          "isEnabled": false,
          "boundApps": [],
          "bypassShortUtterances": true,
          "minCharacterCountForRewrite": 10
        }
        """
        let decoded = try JSONDecoder().decode(VoiceSkill.self, from: Data(legacySkillJSON.utf8))
        #expect(decoded.includeInQuickSwitch == true)
        #expect(decoded.isEnabled == false)
    }
}
