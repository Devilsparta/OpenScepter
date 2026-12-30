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
        #expect(AppVersionInfo.displayBadge == "v1.6.4")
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
            #expect(model.focusedActionIndex == 0)
            model.wheel(3)
            model.wheel(1)
            #expect(model.focusedActionIndex == 2)
            model.wheel(-3)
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
        var deltas = [Int64]()
        interceptor.onToastWheelDelta = { deltas.append($0) }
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
        #expect(deltas == [3])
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

extension HardwareApprovalTests {
    @Test func wheelPacingAndReversal() {
        var gate = ToastWheelStepGate()
        #expect(gate.acceptHIDStep(3, now: 0) == 1)
        #expect(gate.acceptHIDStep(1, now: 0.179) == 0)
        #expect(gate.acceptHIDStep(1, now: 0.18) == 1)
        #expect(gate.acceptHIDStep(-1, now: 0.181) == -1)
        #expect(gate.acceptCGWheelDelta(-3, now: 0.34) == 0)
        #expect(gate.acceptCGWheelDelta(-3, now: 0.342) == 1)
        #expect(gate.acceptCGWheelDelta(-1, now: 0.45) == 0)
        #expect(gate.acceptCGWheelDelta(1, now: 0.451) == -1)
        gate.reset()
        #expect(gate.acceptCGWheelDelta(5, now: 0.452) == -1)
        #expect(gate.acceptCGWheelDelta(0, now: 1) == 0)
        #expect(gate.acceptHIDStep(0, now: 1) == 0)
    }

    @Test func frontmostDoesNotSuppressQuestions() {
        func gate(_ kind: AgentCompletionNotice.Kind, voice: Bool = false, switcher: Bool = false) -> CompletionPopupGate.Decision {
            CompletionPopupGate.decision(notice: card(kind), enabled: true, suppressWhenHostFrontmost: true,
                isSwitcherVisible: switcher, isVoiceHUDActive: voice, frontmostBundleID: "com.openai.codex",
                frontmostAppName: "Codex", frontmostPID: nil)
        }
        #expect(gate(.completed) == .suppress)
        #expect(gate(.waitingForInput) == .showNow)
        #expect(gate(.waitingForInput, voice: true) == .deferUntilClear)
        #expect(gate(.waitingForInput, switcher: true) == .deferUntilClear)
        #expect(!card(.directApproval, "native:123").isCLIPermission)
        #expect(!card(.waitingForInput).isCLIPermission)
        #expect(card(.directApproval, "native:question:1").isNativeQuestion)
    }

    @Test func nativePairLocalityAndPreference() throws {
        typealias Monitor = NativeAgentPromptMonitor
        typealias Node = Monitor.Node
        let rect = CGRect(x: 80, y: 50, width: 440, height: 200)
        var tree = [
            Node(role: "AXWindow"), Node(role: "AXSection", parent: 0, frame: rect),
            Node(role: "AXStaticText", parent: 1, label: "Review sk-secret"),
            Node(role: "AXToolbar", parent: 1, frame: rect),
            Node(role: "AXGenericElement", parent: 3, frame: rect),
            Node(role: "AXButton", parent: 3, label: "Always allow", enabled: true),
            Node(role: "AXButton", parent: 4, label: "Allow (Enter)", enabled: true),
            Node(role: "AXButton", parent: 3, label: "Reject (Esc)", enabled: true)
        ]
        for label in ["Run ⌘⏎", "Allow (Enter)", "允许执行", "执行", "允许一次", "Allow once", "运行命令"] {
            tree[6].label = label
            let results = Monitor.pairs(in: tree)
            #expect(results.count == 1)
            let pair = try #require(results.first)
            #expect(pair.approve == 6 && pair.deny == 7 && !pair.question)
            #expect(pair.container == 1 && AgentHookRequest.sanitize(pair.text) == "Review •••")
        }
        tree[5].enabled = false
        tree[6].label = "提交"
        tree[7].label = "跳过"
        #expect(Monitor.pairs(in: tree).first?.question == true)
        tree[6].enabled = false
        #expect(Monitor.pairs(in: tree).first?.actionable == false)
        tree[6].enabled = true
        tree[7].enabled = false
        #expect(Monitor.pairs(in: tree).isEmpty)
        tree[7].enabled = true
        tree[7].parent = 0
        #expect(Monitor.pairs(in: tree).isEmpty)
        tree[7].parent = 3
        tree[3].frame.size.height = 521
        #expect(Monitor.pairs(in: tree).isEmpty)
    }

    @Test func conversationIdentity() {
        typealias A = AgentSessionActivator
        #expect(A.matchesAntigravityConversationURL("https://example.com/c/xyz?x=1", sessionID: "xyz"))
        #expect(A.matchesAntigravityConversationURL("/c/xyz/", sessionID: "xyz"))
        for wrong in ["/c/xyza", "/c/xyz/other", "/foo?url=/c/xyz", "/chat/xyz"] {
            #expect(!A.matchesAntigravityConversationURL(wrong, sessionID: "xyz"))
        }
        let name = "Improve Swift tests"
        let short = "Improve Sw... - Project"
        #expect(A.windowDisplaysAntigravityConversation(windowTitle: short, targetTitle: name))
        #expect(A.windowDisplaysAntigravityConversation(windowTitle: name, targetTitle: name))
        #expect(!A.windowDisplaysAntigravityConversation(windowTitle: "Other - Project", targetTitle: "Project"))
        let a = AgentSessionItem(sessionId: "1", platform: .antigravity, title: name)
        let b = AgentSessionItem(sessionId: "2", platform: .codex, title: "Second", workspaceName: "Project")
        #expect(NativeAgentPromptMonitor.match(platform: .antigravity, title: short, sessions: [b,a]) == a)
        #expect(NativeAgentPromptMonitor.match(platform: .codex, title: "Codex - Project", sessions: [a,b]) == b)
    }

    @Test func unobstructedNativeDialog() throws {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 400, height: 292)
        let base = CompletionToastPanel.placement(size: size, visibleFrame: screen)
        let other = try #require(CompletionToastPanel.placement(size: size, visibleFrame: screen, avoiding: [base]))
        #expect(!other.intersects(base))
        #expect(CompletionToastPanel.placement(size: size, visibleFrame: screen, avoiding: [screen]) == nil)
    }
}

extension HardwareApprovalTests {
    @Test @MainActor func nativeDismissalAndRemoteAnswer() {
        let native = card(.directApproval, "native:approval:1")
        let cli = card(.directApproval, "cli")
        let waiting = AgentCompletionNotice(session: native.session, kind: .waitingForInput, preview: "Question")
        let open = NativeAgentPromptMonitor.Snapshot(notices: [native], protectedFrames: [])
        let closed = NativeAgentPromptMonitor.Snapshot(notices: [], protectedFrames: [])
        var dismissed = Set<String>()
        let changes = open.changes(queued: [cli, waiting], dismissed: &dismissed)
        #expect(changes.add == [native] && changes.remove == [waiting.id])
        let model = CompletionToastViewModel()
        let question = card(.waitingForInput, "native:question:2")
        model.enqueue(question)
        model.reconcileWaiting([])
        #expect(model.current == question)
        let ready = card(.directApproval, question.id)
        let enabled = NativeAgentPromptMonitor.Snapshot(notices: [ready], protectedFrames: [])
        let updated = enabled.changes(queued: model.queue, dismissed: &dismissed)
        #expect(updated.remove == [question.id] && updated.add == [ready])
        model.remove(id: question.id)
        var jumps = 0
        model.onActivate = { _ in jumps += 1 }
        model.onDecision = { id, decision in
            if decision == .jump { dismissed.insert(id) }
        }
        for jump in [true, false] {
            model.enqueue(native)
            if jump { model.choose(.jump) } else { model.dismiss() }
            #expect(model.current == nil && dismissed.contains(native.id))
            #expect(open.changes(queued: [], dismissed: &dismissed).add.isEmpty)
            _ = closed.changes(queued: [], dismissed: &dismissed)
            #expect(dismissed.isEmpty)
        }
        #expect(jumps == 1)
        model.enqueue(native)
        model.enqueue(cli)
        let expired = closed.changes(queued: model.queue, dismissed: &dismissed)
        for id in expired.remove { model.remove(id: id) }
        #expect(model.queue == [cli] && dismissed.isEmpty)
    }
}
