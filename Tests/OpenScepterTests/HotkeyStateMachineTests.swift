import Testing
@testable import OpenScepterCore

private final class MockHotkeyScheduler: HotkeyScheduler {
    final class ScheduledEntry: HotkeyTimerToken {
        let fireAtMs: Int
        let action: () -> Void
        var isCancelled = false

        init(fireAtMs: Int, action: @escaping () -> Void) {
            self.fireAtMs = fireAtMs
            self.action = action
        }

        func cancel() {
            isCancelled = true
        }
    }

    private(set) var currentTimeMs: Int = 0
    private var entries: [ScheduledEntry] = []

    func schedule(afterMilliseconds ms: Int, action: @escaping () -> Void) -> HotkeyTimerToken {
        let entry = ScheduledEntry(fireAtMs: currentTimeMs + ms, action: action)
        entries.append(entry)
        return entry
    }

    func advance(byMs delta: Int) {
        let target = currentTimeMs + delta
        while true {
            let due = entries
                .filter { !$0.isCancelled && $0.fireAtMs <= target }
                .sorted { $0.fireAtMs < $1.fireAtMs }
            guard let next = due.first else { break }
            currentTimeMs = next.fireAtMs
            next.isCancelled = true
            next.action()
        }
        currentTimeMs = target
    }
}

@Suite("HotkeyStateMachine")
struct HotkeyStateMachineTests {
    @Test("Hold >= 240ms enters Dictation and keyUp finishes")
    func holdEntersDictationAndKeyUpFinishes() {
        let scheduler = MockHotkeyScheduler()
        let sm = HotkeyStateMachine(
            triggerKeyCode: KeyCodeNames.f17,
            holdThresholdMs: 240,
            doubleTapAvoidanceMs: 180,
            scheduler: scheduler
        )
        var asyncActions: [HotkeyAction] = []
        sm.onAsyncAction = { asyncActions.append($0) }

        let downOutcome = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        #expect(downOutcome.consumeEvent == true)
        #expect(downOutcome.actions == [.startPreRoll])
        #expect(sm.state == .pendingHold)

        scheduler.advance(byMs: 239)
        #expect(sm.state == .pendingHold)
        #expect(asyncActions.isEmpty)

        scheduler.advance(byMs: 1)
        #expect(sm.state == .dictationActive)
        #expect(asyncActions == [.enterDictation])

        // Autorepeat while holding is ignored and consumed
        let repeatOutcome = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true, isAutorepeat: true))
        #expect(repeatOutcome.consumeEvent == true)
        #expect(repeatOutcome.actions.isEmpty)
        #expect(sm.state == .dictationActive)

        let upOutcome = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        #expect(upOutcome.consumeEvent == true)
        #expect(upOutcome.actions == [.finishDictation])
        #expect(sm.state == .idle)
    }

    @Test("Short tap without ⌘A enters Mouthpiece and second tap finishes")
    func shortTapWithoutCommandAEntersMouthpieceAndSecondTapFinishes() {
        let scheduler = MockHotkeyScheduler()
        let sm = HotkeyStateMachine(
            triggerKeyCode: KeyCodeNames.f17,
            holdThresholdMs: 240,
            doubleTapAvoidanceMs: 180,
            scheduler: scheduler
        )
        var asyncActions: [HotkeyAction] = []
        sm.onAsyncAction = { asyncActions.append($0) }

        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        scheduler.advance(byMs: 90)
        let upOutcome = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        #expect(upOutcome.consumeEvent == true)
        #expect(upOutcome.actions.isEmpty)
        #expect(sm.state == .waitingDoubleTapAvoidance)

        // Plain 'A' (no Command modifier) must NOT cancel tap
        let plainA = sm.handle(KeyEventInput(keyCode: KeyCodeNames.keyA, isKeyDown: true, hasCommandModifier: false))
        #expect(plainA.consumeEvent == false)
        #expect(plainA.actions.isEmpty)
        #expect(sm.state == .waitingDoubleTapAvoidance)

        scheduler.advance(byMs: 180)
        #expect(sm.state == .mouthpieceRecording)
        #expect(asyncActions == [.enterMouthpiece])

        // Second F17 tap finishes Mouthpiece immediately on keyDown
        let secondDown = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        #expect(secondDown.consumeEvent == true)
        #expect(secondDown.actions == [.finishMouthpiece])
        #expect(sm.state == .idle)

        // Matching keyUp is consumed silently
        let secondUp = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        #expect(secondUp.consumeEvent == true)
        #expect(secondUp.actions.isEmpty)
        #expect(sm.state == .idle)
    }

    @Test("Hardware double-tap ⌘A within 180ms silently cancels Mouthpiece")
    func hardwareDoubleTapCommandASilentlyCancelsMouthpiece() {
        let scheduler = MockHotkeyScheduler()
        let sm = HotkeyStateMachine(
            triggerKeyCode: KeyCodeNames.f17,
            holdThresholdMs: 240,
            doubleTapAvoidanceMs: 180,
            scheduler: scheduler
        )
        var asyncActions: [HotkeyAction] = []
        sm.onAsyncAction = { asyncActions.append($0) }

        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        scheduler.advance(byMs: 60)
        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        #expect(sm.state == .waitingDoubleTapAvoidance)

        scheduler.advance(byMs: 50)
        let cmdA = sm.handle(KeyEventInput(keyCode: KeyCodeNames.keyA, isKeyDown: true, hasCommandModifier: true))
        // Must NOT consume ⌘A so target app executes select-all naturally
        #expect(cmdA.consumeEvent == false)
        #expect(cmdA.actions == [.cancelPreRollSilently])
        #expect(sm.state == .idle)

        scheduler.advance(byMs: 500)
        #expect(asyncActions.isEmpty)
        #expect(sm.state == .idle)
    }

    @Test("Escape cancels active Mouthpiece session")
    func escapeCancelsActiveSession() {
        let scheduler = MockHotkeyScheduler()
        let sm = HotkeyStateMachine(scheduler: scheduler)
        var asyncActions: [HotkeyAction] = []
        sm.onAsyncAction = { asyncActions.append($0) }

        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        scheduler.advance(byMs: 50)
        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        scheduler.advance(byMs: 180)
        #expect(sm.state == .mouthpieceRecording)

        let escOutcome = sm.handle(KeyEventInput(keyCode: KeyCodeNames.escape, isKeyDown: true))
        #expect(escOutcome.consumeEvent == true)
        #expect(escOutcome.actions == [.cancelActiveSession])
        #expect(sm.state == .idle)

        let idleEsc = sm.handle(KeyEventInput(keyCode: KeyCodeNames.escape, isKeyDown: true))
        #expect(idleEsc.consumeEvent == false)
        #expect(idleEsc.actions.isEmpty)
    }

    @Test("Swapping hold and tap actions routes Hold to Mouthpiece and Tap to Dictation")
    func swappedHoldAndTapActions() {
        let scheduler = MockHotkeyScheduler()
        let sm = HotkeyStateMachine(
            triggerKeyCode: KeyCodeNames.f17,
            holdThresholdMs: 240,
            doubleTapAvoidanceEnabled: true,
            doubleTapAvoidanceMs: 180,
            swapHoldAndTapActions: true,
            scheduler: scheduler
        )
        var asyncActions: [HotkeyAction] = []
        sm.onAsyncAction = { asyncActions.append($0) }

        // Hold >= 240ms enters Mouthpiece, release finishes Mouthpiece
        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        scheduler.advance(byMs: 240)
        #expect(asyncActions == [.enterMouthpiece])
        let release = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        #expect(release.actions == [.finishMouthpiece])

        // Short tap -> waits 180ms -> enters Dictation, second tap finishes Dictation
        asyncActions.removeAll()
        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        scheduler.advance(byMs: 80)
        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        scheduler.advance(byMs: 180)
        #expect(asyncActions == [.enterDictation])
        let secondTap = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        #expect(secondTap.actions == [.finishDictation])
    }

    @Test("Disabling double-tap ⌘A avoidance enters tap mode immediately on keyUp")
    func disablingAvoidanceEntersTapModeImmediately() {
        let scheduler = MockHotkeyScheduler()
        let sm = HotkeyStateMachine(
            triggerKeyCode: KeyCodeNames.f17,
            holdThresholdMs: 240,
            doubleTapAvoidanceEnabled: false,
            doubleTapAvoidanceMs: 180,
            scheduler: scheduler
        )

        _ = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: true))
        scheduler.advance(byMs: 70)
        let up = sm.handle(KeyEventInput(keyCode: KeyCodeNames.f17, isKeyDown: false))
        #expect(up.actions == [.enterMouthpiece])
        #expect(sm.state == .mouthpieceRecording)
    }
}
