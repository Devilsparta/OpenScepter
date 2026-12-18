import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v1.2.2 Instant-Apply C Skill Cycling & 1:1 Multi-Tap")
struct V122InstantApplyChordTests {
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
            id: "aiprompt",
            presetID: "aiprompt",
            name: "AI 提示词整理",
            iconName: "sparkles",
            systemPrompt: "提示词",
            isEnabled: false,
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "aicoding",
            presetID: "aicoding",
            name: "AI 编程指令",
            iconName: "terminal",
            systemPrompt: "编程指令",
            isEnabled: false,
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10,
            includeInQuickSwitch: true
        )
    ]

    @Test("Tapping C once immediately applies workmsg on A release (even for 5-char utterances), and cycling back to rawDictation restores raw output")
    func instantApplyOnSingleCAndCycleBackToRaw() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var tracker = ChordedSkillGestureTracker()

        // Tap C once -> workmsg is immediately active without pressing B
        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.00, selector: &selector) == true)
        #expect(selector.previewIndex == 1)
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")
        #expect(selector.hudConfirmedSkillLabel == "⚡ 职场即时消息")
        // 5-char utterance bypasses short-utterance threshold because user manually selected it via C
        #expect(selector.shouldTriggerRewrite(transcript: "确认没问题") == true)

        // Consume trailing .single
        #expect(tracker.handle(button: .buttonC, gesture: .single, now: 1.24, selector: &selector) == false)

        // Cycle through remaining 3 skills + back to index 0 (.rawDictation)
        for step in 0..<4 {
            let t = 2.0 + Double(step) * 0.5
            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: t, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .single, now: t + 0.24, selector: &selector) == false)
        }

        #expect(selector.previewIndex == 0)
        #expect(selector.confirmedOption == .rawDictation)
        #expect(selector.effectiveSkillForFinish == nil)
        #expect(selector.hudConfirmedSkillLabel == "原话直出")
        #expect(selector.shouldTriggerRewrite(transcript: "今天下午三点半开会确认方案") == false)
    }

    @Test("Rapid double-tap C advances strictly 2 steps across all 3 firmware/keyboard delivery patterns")
    func rapidDoubleTapCAllThreePatternsAdvanceStrictlyTwo() {
        // Pattern 1: trigger + trigger + double (HID firmware emits trigger on both presses)
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 10.00, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 10.11, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .double, now: 10.16, selector: &selector) == false)

            #expect(selector.previewIndex == 2)
            #expect(selector.effectiveSkillForFinish?.id == "translate")
        }

        // Pattern 2: trigger + double (firmware suppresses 2nd trigger and merges into .double)
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 10.00, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .double, now: 10.15, selector: &selector) == true)

            #expect(selector.previewIndex == 2)
            #expect(selector.effectiveSkillForFinish?.id == "translate")
        }

        // Pattern 3: bare .double (keyboard fallback onboard double-tap C emits a single ⌘Z)
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            #expect(tracker.handle(button: .buttonC, gesture: .double, now: 10.15, selector: &selector) == true)

            #expect(selector.previewIndex == 2)
            #expect(selector.effectiveSkillForFinish?.id == "translate")
        }
    }

    @Test("Rapid triple-tap C advances strictly 3 steps regardless of double/single arrival order")
    func rapidTripleTapCAdvancesStrictlyThreeSteps() {
        // Order A: trigger + trigger + double + trigger + single
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.00, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.12, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .double, now: 1.18, selector: &selector) == false)
            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.24, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .single, now: 1.48, selector: &selector) == false)

            #expect(selector.previewIndex == 3)
            #expect(selector.effectiveSkillForFinish?.id == "aiprompt")
        }

        // Order B: trigger + trigger + trigger + double + single (overlapping 3rd trigger before double arrives)
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.00, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.12, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.24, selector: &selector) == true)
            #expect(tracker.handle(button: .buttonC, gesture: .double, now: 1.26, selector: &selector) == false)
            #expect(tracker.handle(button: .buttonC, gesture: .single, now: 1.50, selector: &selector) == false)

            #expect(selector.previewIndex == 3)
            #expect(selector.effectiveSkillForFinish?.id == "aiprompt")
        }
    }

    @Test("Button B collapses preview strip while keeping highlighted skill locked, or quick-picks first skill when closed on rawDictation")
    func buttonBCollapsesPreviewOrQuickPicksFirstSkill() {
        // Case 1: Preview strip is open on index 2 (translate) -> Button B collapses strip and keeps translate locked
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            _ = tracker.handle(button: .buttonC, gesture: .trigger, now: 1.00, selector: &selector)
            _ = tracker.handle(button: .buttonC, gesture: .trigger, now: 1.12, selector: &selector)
            _ = tracker.handle(button: .buttonC, gesture: .double, now: 1.16, selector: &selector)
            #expect(selector.previewIndex == 2)
            #expect(selector.effectiveSkillForFinish?.id == "translate")

            #expect(tracker.handle(button: .buttonB, gesture: .trigger, now: 1.50, selector: &selector) == true)
            #expect(selector.previewIndex == nil)
            #expect(selector.wasManuallyConfirmed == true)
            #expect(selector.effectiveSkillForFinish?.id == "translate")
            #expect(selector.hudPreviewPills() == nil)

            // Trailing .single is an idempotent no-op
            #expect(tracker.handle(button: .buttonB, gesture: .single, now: 1.74, selector: &selector) == false)
            #expect(selector.previewIndex == nil)
            #expect(selector.effectiveSkillForFinish?.id == "translate")
        }

        // Case 2: Preview strip is closed on .rawDictation -> Button B quick-picks first skill (workmsg)
        do {
            var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
            var tracker = ChordedSkillGestureTracker()

            #expect(selector.previewIndex == nil)
            #expect(selector.confirmedOption == .rawDictation)

            #expect(tracker.handle(button: .buttonB, gesture: .trigger, now: 2.00, selector: &selector) == true)
            #expect(selector.previewIndex == nil)
            #expect(selector.wasManuallyConfirmed == true)
            #expect(selector.effectiveSkillForFinish?.id == "workmsg")
        }
    }
}
