import AppKit
import SwiftUI
import Testing
@testable import OpenScepter
@testable import OpenScepterCore

@Suite("v1.6.3 hardware approval")
struct HardwareApprovalTests {
    private func card(_ kind: AgentCompletionNotice.Kind, _ id: String = "a") -> AgentCompletionNotice {
        AgentCompletionNotice(session: .init(sessionId: id, platform: .codex, title: id), kind: kind,
                              preview: "git status", requestID: id)
    }

    @Test func cleanBadgeAndMigration() throws {
        #expect(AppVersionInfo.displayBadge == "v1.6.3")
        #expect(AppVersionInfo.badge(from: ["CFBundleShortVersionString": "1.6.3", "CFBundleVersion": "35"]) == "v1.6.3")
        var previous = AppConfig()
        previous.customVocabulary = ["我的词典"]
        previous.completionPopupEnabled = false
        previous.setBindings(.init(single: .voiceDictation), for: .buttonC)
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(previous)) as? [String: Any])
        for key in ["completionPopupHardwareControlEnabled", "completionPopupHapticEnabled", "agentHooksEnabled",
                    "antigravityHookGateMode", "didPresentV163HookUpgradePrompt"] { json[key] = nil }
        let migrated = try JSONDecoder().decode(AppConfig.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(migrated == previous)
        #expect(!migrated.agentHooksEnabled && !migrated.didPresentV163HookUpgradePrompt)
        #expect(migrated.completionPopupHardwareControlEnabled && migrated.completionPopupHapticEnabled)
        #expect(migrated.antigravityHookGateMode == .highRiskOnly)
    }

    @Test @MainActor func pinnedCardsAndResumedSession() {
        var now = 0.0
        let model = CompletionToastViewModel(uptime: { now })
        model.enqueue(card(.completed))
        #expect(model.timed && model.remaining == 8)
        now += 6
        #expect(model.progress == 0.25)
        model.enqueue(card(.waitingForInput, "b"))
        model.wheel(1)
        now += 90
        #expect(!model.timed && model.current?.kind == .waitingForInput)
        model.setHovered(true)
        model.setHovered(false)
        model.reconcileWaiting(["codex:b"])
        #expect(model.current?.kind == .waitingForInput)
        model.reconcileWaiting([])
        #expect(model.current?.kind == .completed && model.remaining == 8)
        model.enqueue(card(.directApproval, "c"))
        now += 90
        #expect(!model.timed && model.current?.kind == .directApproval)
        model.setSuspended(true)
        model.confirm()
        #expect(model.current?.id == "c")
        model.setSuspended(false)
        model.remove(id: "c")
        #expect(model.current?.id == "a")
        model.configure(duration: 0)
        #expect(!model.timed)
    }

    @Test @MainActor func focusConfirmDismissAndCancellation() {
        let model = CompletionToastViewModel()
        var answers: [HookDecision] = []
        var jumps: [String] = []
        model.onDecision = { _, answer in answers.append(answer) }
        model.onActivate = { jumps.append($0.id) }
        for choice in HookDecision.allCases {
            model.enqueue(card(.directApproval))
            #expect(model.focusedActionIndex == 0)
            model.wheel(-1)
            #expect(model.focusedActionIndex == 2)
            model.wheel(1)
            for _ in 0..<choice.rawValue { model.wheel(1) }
            #expect(model.focusedActionIndex == choice.rawValue)
            model.confirm()
            model.confirm()
            #expect(model.current == nil)
        }
        #expect(answers == [.allow, .deny, .jump] && jumps == ["a"])
        model.enqueue(card(.directApproval))
        model.dismiss()
        #expect(answers.last == .jump && jumps.count == 1)
        model.enqueue(card(.directApproval))
        model.enqueue(card(.directApproval, "other"))
        model.remove(id: "other")
        model.remove(id: "a")
        model.confirm()
        #expect(answers.count == 4)
        model.enqueue(card(.waitingForInput))
        model.confirm()
        #expect(jumps.count == 2)
    }

    @Test @MainActor func burstDoesNotEvictLiveApprovals() {
        let model = CompletionToastViewModel()
        var released = [String]()
        model.onDecision = { id, _ in released.append(id) }
        for i in 0...10 { model.enqueue(card(.directApproval, "\(i)")) }
        #expect(released == ["10"])
        #expect(model.current?.id == "0")
        model.clear()
        #expect(Set(released).count == 11)
    }

    @Test func priority() {
        func gate(voice: Bool = false, preRoll: Bool = false, switcher: Bool = false,
                  enabled: Bool = true, visible: Bool = true) -> ToastHardwareGate {
            .init(enabled: enabled, visible: visible, switcher: switcher, voice: voice, preRoll: preRoll)
        }
        let wheel = ScepterKeyGestureEvent(button: .wheel, gesture: .single, sequence: 1)
        for inactive in [gate(voice: true), gate(preRoll: true), gate(switcher: true), gate(enabled: false), gate(visible: false)] {
            #expect(!inactive.captures && !inactive.consumes(wheel, binding: .none))
        }
        #expect(gate().consumes(wheel, binding: .windowSwitcher))
        #expect(gate().consumes(.init(button: .buttonC, gesture: .single, sequence: 2), binding: .none))
        #expect(!gate().consumes(.init(button: .wheel, gesture: .longStart, sequence: 3), binding: .aiSessionSwitcher))
        #expect(!gate().consumes(.init(button: .buttonA, gesture: .single, sequence: 4), binding: .mouthpiece))
        #expect(!gate().consumes(wheel, binding: .voiceDictation))
        #expect(!gate().consumes(wheel, binding: .mouthpiece))
    }

    @Test @MainActor func isolatedWhisPromptWheelAndF20() throws {
        let interceptor = HotkeyInterceptor()
        interceptor.isToastWheelActive = { true }
        interceptor.isHIDTelemetryActive = { true }
        interceptor.normalWheelSource = WhisPromptWheelSource { $0 == 17 }
        let sender = try #require(WhisPromptWheelSource.senderField)
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: 3, wheel2: 0, wheel3: 0))
        event.setIntegerValueField(sender, value: 42) // AM Infinity
        #expect(interceptor.handleCGEvent(type: .scrollWheel, event: event) != nil)
        #expect(event.getIntegerValueField(.scrollWheelEventDeltaAxis1) == 3)
        event.setIntegerValueField(sender, value: 17)
        #expect(interceptor.handleCGEvent(type: .scrollWheel, event: event) == nil)
        for down in [true, false] {
            #expect(interceptor.processKeyEvent(keyCode: KeyCodeNames.f20, isKeyDown: down, isAutorepeat: false, flags: []))
        }
    }

    @Test func hapticProtocolAndCooldown() {
        let make = DeviceTelemetryMonitor.makeV2HapticPulseFrame
        #expect(make(320, 0x1234) == [3, 2, 5, 4, 2, 52, 18, 0, 2, 0, 64, 1, 0, 0, 0, 0, 0, 0, 0])
        #expect(make(0, 0)[10] == 1)
        #expect(Array(make(.max, 0)[10...11]) == [0x88, 0x13])
        #expect(HapticCueKind.completed.duration == 160 && HapticCueKind.test.duration == 220)
        #expect(HapticCueKind.attentionNeeded.duration == 320)
        var gate = HapticGate()
        #expect(gate.permit(.test, at: 0, capturing: true, online: true) == false)
        #expect(gate.permit(.attentionNeeded, at: 0, capturing: false, online: false) == false)
        #expect(gate.permit(.completed, at: 0, capturing: false, online: true) == true)
        #expect(gate.permit(.attentionNeeded, at: 1.49, capturing: false, online: true) == false)
        #expect(gate.permit(.attentionNeeded, at: 1.5, capturing: false, online: true) == true)
        #expect(gate.permit(.completed, at: 5, capturing: true, online: true) == false)
    }

    @Test func pollingAfterStopDoesNotDuplicate() {
        var tracker = CompletionDeduplicator()
        let first = card(.completed)
        #expect(tracker.accept(first) == true)
        #expect(tracker.accept(AgentCompletionNotice(session: first.session, kind: .completed, preview: "",
                                                       detectedAt: first.detectedAt + 2.5)) == false)
        #expect(tracker.accept(card(.waitingForInput)) == true)
        #expect(tracker.accept(card(.completed, "other")) == true)
    }
}
