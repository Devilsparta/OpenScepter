import CoreGraphics
import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v1.2.1 Chorded A+C/B Skill Switching Fixes")
struct V121ChordedSkillFixTests {
    private static let sampleSkills: [VoiceSkill] = [
        VoiceSkill(
            id: "workmsg",
            presetID: "workmsg",
            name: "职场即时消息",
            iconName: "bubble.left.and.bubble.right",
            systemPrompt: "职场整理",
            isEnabled: false,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "translate",
            presetID: "translate",
            name: "口述直译英文",
            iconName: "globe",
            systemPrompt: "直译英文",
            isEnabled: false,
            includeInQuickSwitch: true
        ),
        VoiceSkill(
            id: "aiprompt",
            presetID: "aiprompt",
            name: "AI 提示词整理",
            iconName: "sparkles",
            systemPrompt: "提示词",
            isEnabled: false,
            includeInQuickSwitch: true
        )
    ]

    // MARK: - 1. ChordedSkillGestureTracker

    @Test("Single tap C fires immediately on 0ms .trigger and ignores trailing 250ms .single")
    func singleTapCImmediateTriggerNoDuplicate() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var tracker = ChordedSkillGestureTracker()

        // 0ms: physical press C (.trigger) immediately advances to index 1 (workmsg)
        let changedOnTrigger = tracker.handle(button: .buttonC, gesture: .trigger, now: 10.00, selector: &selector)
        #expect(changedOnTrigger == true)
        #expect(selector.previewIndex == 1)
        #expect(selector.confirmedOption == .rawDictation)

        // 250ms: firmware confirms .single — must NOT advance a second time
        let changedOnSingle = tracker.handle(button: .buttonC, gesture: .single, now: 10.25, selector: &selector)
        #expect(changedOnSingle == false)
        #expect(selector.previewIndex == 1)
        #expect(selector.confirmedOption == .rawDictation)
    }

    @Test("Heavy press C (.trigger -> .longStart -> .longEnd) advances strictly 1 skill without being swallowed or double-stepping")
    func heavyPressCAdvancesExactlyOnce() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var tracker = ChordedSkillGestureTracker()

        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 1.00, selector: &selector) == true)
        #expect(selector.previewIndex == 1)

        // Firmware upgrades heavy C press (>240ms) to .longStart -> .longEnd (no .single)
        #expect(tracker.handle(button: .buttonC, gesture: .longStart, now: 1.26, selector: &selector) == false)
        #expect(selector.previewIndex == 1)

        #expect(tracker.handle(button: .buttonC, gesture: .longEnd, now: 1.45, selector: &selector) == false)
        #expect(selector.previewIndex == 1)

        // Even if keyboard/synthetic source sends bare .longStart without .trigger, it still advances 1 step
        var synthSelector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var synthTracker = ChordedSkillGestureTracker()
        #expect(synthTracker.handle(button: .buttonC, gesture: .longStart, now: 2.00, selector: &synthSelector) == true)
        #expect(synthSelector.previewIndex == 1)
    }

    @Test("Tapping C twice to reach translate, then double-tapping C restores snapshot and locks translate (not aiprompt)")
    func doubleTapCRestoresSnapshotAndLocksHighlightedSkill() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var tracker = ChordedSkillGestureTracker()

        // Tap 1: rawDictation -> workmsg (index 1)
        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 10.00, selector: &selector) == true)
        #expect(tracker.handle(button: .buttonC, gesture: .single, now: 10.24, selector: &selector) == false)
        #expect(selector.previewIndex == 1)

        // Tap 2 (after 0.5s): workmsg -> translate (index 2)
        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 10.50, selector: &selector) == true)
        #expect(tracker.handle(button: .buttonC, gesture: .single, now: 10.74, selector: &selector) == false)
        #expect(selector.previewIndex == 2)

        // Wait 0.5s, then rapid double-tap C:
        // 1st trigger @ 11.00 temporarily peeks index 3, 2nd trigger @ 11.11 does NOT advance further,
        // .double @ 11.16 restores snapshot (index 2 = translate) and locks translate!
        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 11.00, selector: &selector) == true)
        #expect(selector.previewIndex == 3)

        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 11.11, selector: &selector) == false)
        #expect(selector.previewIndex == 3)

        #expect(tracker.handle(button: .buttonC, gesture: .double, now: 11.16, selector: &selector) == true)
        #expect(selector.previewIndex == nil)
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.effectiveSkillForFinish?.id == "translate")
    }

    @Test("Direct double-tap C without prior C preview immediately locks first skill (workmsg)")
    func directDoubleTapCLocksFirstSkill() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var tracker = ChordedSkillGestureTracker()

        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 5.00, selector: &selector) == true)
        #expect(tracker.handle(button: .buttonC, gesture: .trigger, now: 5.10, selector: &selector) == false)
        #expect(tracker.handle(button: .buttonC, gesture: .double, now: 5.15, selector: &selector) == true)

        #expect(selector.previewIndex == nil)
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.effectiveSkillForFinish?.id == "workmsg")
    }

    @Test("Button B confirms immediately on 0ms .trigger and remains idempotent across .single / .longStart")
    func buttonBImmediateConfirmIdempotent() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var tracker = ChordedSkillGestureTracker()

        // Highlight index 2 (translate)
        _ = tracker.handle(button: .buttonC, gesture: .trigger, now: 1.00, selector: &selector)
        _ = tracker.handle(button: .buttonC, gesture: .single, now: 1.24, selector: &selector)
        _ = tracker.handle(button: .buttonC, gesture: .trigger, now: 1.50, selector: &selector)
        _ = tracker.handle(button: .buttonC, gesture: .single, now: 1.74, selector: &selector)
        #expect(selector.previewIndex == 2)

        // B .trigger locks translate at 0ms
        #expect(tracker.handle(button: .buttonB, gesture: .trigger, now: 2.00, selector: &selector) == true)
        #expect(selector.previewIndex == nil)
        #expect(selector.wasManuallyConfirmed == true)
        #expect(selector.effectiveSkillForFinish?.id == "translate")

        // Trailing .single or heavy .longStart / .longEnd must be idempotent no-ops
        #expect(tracker.handle(button: .buttonB, gesture: .single, now: 2.24, selector: &selector) == false)
        #expect(selector.effectiveSkillForFinish?.id == "translate")

        // Heavy press B path: .trigger -> .longStart -> .longEnd
        var heavySelector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        var heavyTracker = ChordedSkillGestureTracker()
        _ = heavyTracker.handle(button: .buttonC, gesture: .trigger, now: 3.00, selector: &heavySelector)
        #expect(heavyTracker.handle(button: .buttonB, gesture: .trigger, now: 3.20, selector: &heavySelector) == true)
        #expect(heavySelector.effectiveSkillForFinish?.id == "workmsg")
        #expect(heavyTracker.handle(button: .buttonB, gesture: .longStart, now: 3.45, selector: &heavySelector) == false)
        #expect(heavyTracker.handle(button: .buttonB, gesture: .longEnd, now: 3.60, selector: &heavySelector) == false)
        #expect(heavySelector.effectiveSkillForFinish?.id == "workmsg")
    }

    // MARK: - 2. ProtocolV2GestureRouter Pre-Roll Promotion

    @Test("Pre-Roll early promotion via A+C at 50ms makes trailing 300ms A .longStart idempotent and finishes on A .longEnd")
    func preRollEarlyPromotionIdempotentLongStartAndCleanFinish() {
        let router = ProtocolV2GestureRouter()
        let bindings = AppConfig().resolvedHardwareBindings()

        // 0ms: press A (.trigger) -> arms pre-roll
        let triggerCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 1),
            bindings: bindings
        )
        #expect(triggerCmds == [.armPreRoll(timeoutSeconds: 2.0)])
        #expect(router.isPreRollArmed == true)
        #expect(router.preRollButton == .buttonA)

        // 50ms: chorded C pressed -> promote pre-roll immediately to active .holdDictation
        let promoted = router.promotePreRollToHoldDictationIfArmed()
        #expect(promoted == true)
        #expect(router.isPreRollArmed == false)
        #expect(router.preRollButton == nil)
        #expect(router.activeOrigin == .holdDictation)
        #expect(router.activeButton == .buttonA)

        // 300ms: firmware emits A .longStart -> idempotent empty command list (does NOT interrupt recording)
        let longStartCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .longStart, sequence: 2),
            bindings: bindings
        )
        #expect(longStartCmds.isEmpty)
        #expect(router.activeOrigin == .holdDictation)

        // 1500ms: user releases A (.longEnd) -> cleanly finishes dictation
        let longEndCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .longEnd, sequence: 3),
            bindings: bindings
        )
        #expect(longEndCmds == [.cancelPreRollTimeout, .finishDictation])
        #expect(router.activeOrigin == .none)
        #expect(router.activeButton == nil)
    }

    @Test("Pre-Roll early promotion cleanly finishes dictation even if user releases A before 240ms (.single)")
    func preRollEarlyPromotionFastReleaseFinishesCleanly() {
        let router = ProtocolV2GestureRouter()
        let bindings = AppConfig().resolvedHardwareBindings()

        _ = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 10),
            bindings: bindings
        )
        #expect(router.promotePreRollToHoldDictationIfArmed() == true)

        // User releases A at 150ms -> firmware emits .single instead of .longEnd
        let singleCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .single, sequence: 11),
            bindings: bindings
        )
        #expect(singleCmds == [.cancelPreRollTimeout, .finishDictation])
        #expect(router.activeOrigin == .none)
        #expect(router.activeButton == nil)
    }

    // MARK: - 3. HotkeyInterceptor Keyboard Fallback Channel (Report ID 0x01 Onboard Keycodes)

    @Test("HotkeyInterceptor intercepts Backspace(51), Cmd+Z, and Return(36) during hardware dictation hold, and passes them through when idle")
    func keyboardFallbackChordInterceptionAndIdlePassthrough() {
        let interceptor = HotkeyInterceptor(triggerKeyCode: KeyCodeNames.f17)
        var isChordActive = false
        var capturedChords: [(ScepterHardwareButton, ScepterHardwareGesture)] = []

        interceptor.isHardwareDictationChordActive = { isChordActive }
        interceptor.onChordCompanionKeyDuringHardwareHold = { button, gesture in
            capturedChords.append((button, gesture))
            return true
        }

        // 1. Idle state: Backspace, ⌘Z, Return must pass through 100% untouched
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: false, isAutorepeat: false, flags: []) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: true, isAutorepeat: false, flags: [.maskCommand]) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: false, isAutorepeat: false, flags: [.maskCommand]) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: false, isAutorepeat: false, flags: []) == false)
        #expect(capturedChords.isEmpty)

        // 2. Active hardware dictation / pre-roll: onboard companion keys are swallowed and routed to C/B gestures
        isChordActive = true

        // Backspace (51) -> (.buttonC, .single)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: false, flags: []) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: true, flags: []) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: false, isAutorepeat: false, flags: []) == true)

        // ⌘Z (6 + .maskCommand) -> (.buttonC, .double)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: true, isAutorepeat: false, flags: [.maskCommand]) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: false, isAutorepeat: false, flags: [.maskCommand]) == true)

        // Return (36) -> (.buttonB, .single)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: true, isAutorepeat: false, flags: []) == true)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: false, isAutorepeat: false, flags: []) == true)

        // Normal letter 'z' without Command is NOT intercepted
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.keyZ, isKeyDown: true, isAutorepeat: false, flags: []) == false)

        #expect(capturedChords.count == 3)
        #expect(capturedChords[0].0 == .buttonC && capturedChords[0].1 == .single)
        #expect(capturedChords[1].0 == .buttonC && capturedChords[1].1 == .double)
        #expect(capturedChords[2].0 == .buttonB && capturedChords[2].1 == .single)

        // 3. After chord window ends, normal typing passes through again
        isChordActive = false
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.deleteKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
        #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.returnKey, isKeyDown: true, isAutorepeat: false, flags: []) == false)
    }

    @Test("HUD preview strip defaults to 3 spacious pills centered on highlighted skill")
    func hudPreviewStripDefaultsToThreeSpaciousPills() {
        var selector = DictationSkillSelector(voiceSkills: Self.sampleSkills, initialMatchedSkill: nil)
        selector.cycleNext() // index 1 (workmsg)

        let pills = selector.hudPreviewPills()
        #expect(pills?.count == 3)
        #expect(pills?.contains(where: { $0.isPreviewHighlighted && $0.title == "职场即时消息" }) == true)
    }
}
