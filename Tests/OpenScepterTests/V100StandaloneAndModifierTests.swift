import CoreGraphics
import Foundation
import Testing
@testable import OpenScepterCore

private final class V100FakeScheduler: HotkeyScheduler {
    final class Token: HotkeyTimerToken {
        var cancelled = false
        let action: () -> Void
        let delayMs: Int

        init(delayMs: Int, action: @escaping () -> Void) {
            self.delayMs = delayMs
            self.action = action
        }

        func cancel() {
            cancelled = true
        }
    }

    var scheduled: [Token] = []

    func schedule(afterMilliseconds ms: Int, action: @escaping () -> Void) -> HotkeyTimerToken {
        let token = Token(delayMs: ms, action: action)
        scheduled.append(token)
        return token
    }

    func fireAllPending() {
        let pending = scheduled.filter { !$0.cancelled }
        scheduled.removeAll()
        for token in pending where !token.cancelled {
            token.action()
        }
    }
}

@Suite("OpenScepter v1.0.0 Standalone Mode & Modifier Hotkey")
struct V100StandaloneAndModifierTests {
    // MARK: - 1. AppConfig Standalone Mode & Switcher Shortcuts + v0.9.0 Backward Compatibility

    @Test("AppConfig defaults standalone fields cleanly, round-trips JSON, and stays 100% compatible with v0.9.0 JSON")
    func appConfigStandaloneFieldsAndBackwardCompatibility() throws {
        // Default values keep existing hardware users unchanged
        let defaults = AppConfig()
        #expect(defaults.standaloneKeyboardMode == false)
        #expect(defaults.aiSessionSwitcherShortcut == nil)
        #expect(defaults.windowSwitcherShortcut == nil)

        // Round-trip encode/decode with standalone mode & shortcuts populated
        var configured = AppConfig(
            triggerKeyCode: KeyCodeNames.rightOption,
            standaloneKeyboardMode: true,
            aiSessionSwitcherShortcut: .optionS,
            windowSwitcherShortcut: CustomKeyShortcut(keyCode: KeyCodeNames.tab, option: true, shift: true)
        )
        configured.isEnabled = true

        let encoded = try JSONEncoder().encode(configured)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
        #expect(decoded.standaloneKeyboardMode == true)
        #expect(decoded.triggerKeyCode == KeyCodeNames.rightOption)
        #expect(decoded.aiSessionSwitcherShortcut == .optionS)
        #expect(decoded.windowSwitcherShortcut == CustomKeyShortcut(keyCode: KeyCodeNames.tab, option: true, shift: true))

        // Legacy v0.9.0 JSON lacking the three v1.0.0 keys decodes without error
        let v090JSON = """
        {
          "isEnabled": true,
          "triggerKeyCode": 64,
          "autoDailyVocabSummaryEnabled": true,
          "skillsGlobalEnabled": true,
          "didImportOfficialSkills": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AppConfig.self, from: Data(v090JSON.utf8))
        #expect(decodedLegacy.standaloneKeyboardMode == false)
        #expect(decodedLegacy.aiSessionSwitcherShortcut == nil)
        #expect(decodedLegacy.windowSwitcherShortcut == nil)
        #expect(decodedLegacy.triggerKeyCode == KeyCodeNames.f17)
    }

    // MARK: - 2. Single-Modifier Trigger (Right Option 61) Hold / Tap & Combo Anti-Conflict Guard

    @Test("Right Option (61) alone supports hold dictation and tap mouthpiece, while Right Option + Arrow immediately aborts without recording")
    func singleModifierRightOptionTriggerAndComboGuard() {
        let scheduler = V100FakeScheduler()
        let interceptor = HotkeyInterceptor(
            triggerKeyCode: KeyCodeNames.rightOption,
            holdThresholdMs: 240,
            doubleTapAvoidanceEnabled: true,
            doubleTapAvoidanceMs: 180,
            swapHoldAndTapActions: false,
            scheduler: scheduler
        )

        var actions: [HotkeyAction] = []
        interceptor.onAction = { actions.append($0) }

        // Case A: Hold Right Option (61) >= 240ms -> dictation -> release finishes dictation
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [.maskAlternate])
        #expect(interceptor.isModifierTriggerPressed == true)
        #expect(actions == [.startPreRoll])

        scheduler.fireAllPending()
        #expect(actions == [.startPreRoll, .enterDictation])

        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [])
        #expect(interceptor.isModifierTriggerPressed == false)
        #expect(actions == [.startPreRoll, .enterDictation, .finishDictation])

        // Case B: Short tap Right Option (61) -> mouthpiece -> second tap finishes mouthpiece
        actions.removeAll()
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [.maskAlternate])
        #expect(actions == [.startPreRoll])

        // Release before hold threshold
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [])
        scheduler.fireAllPending()
        #expect(actions == [.startPreRoll, .enterMouthpiece])

        // Second tap ends mouthpiece
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [.maskAlternate])
        #expect(actions == [.startPreRoll, .enterMouthpiece, .finishMouthpiece])
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [])
        #expect(interceptor.stateMachine.state == .idle)

        // Case C: Combo anti-conflict guard — hold Right Option (61) then press Left Arrow (123) to jump words
        actions.removeAll()
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [.maskAlternate])
        #expect(actions == [.startPreRoll])
        #expect(interceptor.stateMachine.state == .pendingHold)

        let arrowConsumed = interceptor.processKeyEvent(
            keyCode: KeyCodeNames.leftArrow,
            isKeyDown: true,
            isAutorepeat: false,
            flags: [.maskAlternate]
        )
        #expect(arrowConsumed == false) // Normal word-jump arrow passes through untouched
        #expect(interceptor.modifierComboAborted == true)
        #expect(interceptor.stateMachine.state == .idle)
        #expect(actions == [.startPreRoll, .cancelActiveSession])

        // Even if pending hold timer would have fired, it was cancelled by reset()
        scheduler.fireAllPending()
        #expect(actions == [.startPreRoll, .cancelActiveSession])

        // Releasing Right Option after combo must NOT start mouthpiece or dictation
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [])
        scheduler.fireAllPending()
        #expect(interceptor.isModifierTriggerPressed == false)
        #expect(interceptor.modifierComboAborted == false)
        #expect(interceptor.stateMachine.state == .idle)
        #expect(actions == [.startPreRoll, .cancelActiveSession])
    }

    // MARK: - 3. Global Switcher Keyboard Shortcuts Exact Matching

    @Test("Global Switcher shortcuts match exact modifier sets and cooperate cleanly with Right Option trigger")
    func globalSwitcherShortcutsExactMatching() {
        let scheduler = V100FakeScheduler()
        let aiShortcut = CustomKeyShortcut.optionS // ⌥ + S
        let winShortcut = CustomKeyShortcut(keyCode: KeyCodeNames.keyK, option: true, shift: true) // ⌥ + ⇧ + K

        let interceptor = HotkeyInterceptor(
            triggerKeyCode: KeyCodeNames.rightOption,
            aiSessionSwitcherShortcut: aiShortcut,
            windowSwitcherShortcut: winShortcut,
            scheduler: scheduler
        )

        var aiOpens = 0
        var winOpens = 0
        var actions: [HotkeyAction] = []
        interceptor.onOpenAISessionSwitcher = { aiOpens += 1 }
        interceptor.onOpenWindowSwitcher = { winOpens += 1 }
        interceptor.onAction = { actions.append($0) }

        // Exact shortcut match helper verification
        #expect(aiShortcut.matches(keyCode: KeyCodeNames.keyS, flags: [.maskAlternate]) == true)
        #expect(aiShortcut.matches(keyCode: KeyCodeNames.keyS, flags: [.maskAlternate, .maskCommand]) == false)
        #expect(aiShortcut.matches(keyCode: KeyCodeNames.keyS, flags: []) == false)
        #expect(aiShortcut.matches(keyCode: KeyCodeNames.keyA, flags: [.maskAlternate]) == false)

        // Pressing Right Option (61) + S aborts voice pre-roll AND opens AI Session Switcher cleanly
        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [.maskAlternate])
        let sConsumed = interceptor.processKeyEvent(
            keyCode: KeyCodeNames.keyS,
            isKeyDown: true,
            isAutorepeat: false,
            flags: [.maskAlternate]
        )
        #expect(sConsumed == true)
        #expect(aiOpens == 1)
        #expect(interceptor.modifierComboAborted == true)
        #expect(actions == [.startPreRoll, .cancelActiveSession])

        interceptor.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: [])
        #expect(interceptor.stateMachine.state == .idle)

        // Extra Command modifier on ⌘⌥S does NOT trigger ⌥S
        let extraModConsumed = interceptor.processKeyEvent(
            keyCode: KeyCodeNames.keyS,
            isKeyDown: true,
            isAutorepeat: false,
            flags: [.maskAlternate, .maskCommand]
        )
        #expect(extraModConsumed == false)
        #expect(aiOpens == 1)

        // Window switcher shortcut ⌥⇧K matches and consumes
        let winConsumed = interceptor.processKeyEvent(
            keyCode: KeyCodeNames.keyK,
            isKeyDown: true,
            isAutorepeat: false,
            flags: [.maskAlternate, .maskShift]
        )
        #expect(winConsumed == true)
        #expect(winOpens == 1)

        // Autorepeat does not re-fire switcher shortcut
        let repeatConsumed = interceptor.processKeyEvent(
            keyCode: KeyCodeNames.keyK,
            isKeyDown: true,
            isAutorepeat: true,
            flags: [.maskAlternate, .maskShift]
        )
        #expect(repeatConsumed == false)
        #expect(winOpens == 1)
    }
}
