import Foundation
import Testing
@testable import OpenScepter
@testable import OpenScepterCore

@Suite("Mouthpiece skills")
struct MouthpieceSkillTests {
    typealias Plan = MouthpieceExecutionPlan
    private let skill = VoiceSkill(name: "简洁", systemPrompt: "精简文字")
    private let other = VoiceSkill(name: "温和", systemPrompt: "温和礼貌")

    @Test func cycleAndCarryOver() {
        var picker = DictationSkillSelector(voiceSkills: [skill, other])
        picker.cycleNext()
        var recording = DictationSkillSelector.mouthpiece(voiceSkills: [], preselected: picker)
        #expect(recording.options == picker.options)
        #expect(recording.previewIndex == nil)
        #expect(recording.effectiveSkillForFinish == skill)
        #expect(recording.wasManuallyConfirmed)
        recording.cycleNext(steps: 2)
        #expect(recording.effectiveSkillForFinish == nil)
        recording.cycleNext(steps: 2)
        #expect(recording.effectiveSkillForFinish == other)
        recording.cycleNext()
        #expect(recording.effectiveSkillForFinish == nil)
        recording.cycleNext()
        #expect(recording.effectiveSkillForFinish == skill)
        let global = VoiceSkill.makeGlobalSkill(from: AppConfig())
        var fresh = DictationSkillSelector.mouthpiece(voiceSkills: [skill], matched: global)
        #expect(fresh.effectiveSkillForFinish == nil)
        fresh.cycleNext()
        #expect(fresh.effectiveSkillForFinish == global)
    }

    @Test func tapCycleConfirm() {
        let router = ProtocolV2GestureRouter()
        let bindings = AppConfig().resolvedHardwareBindings()
        var selector = DictationSkillSelector.mouthpiece(voiceSkills: [skill, other])
        func press(_ button: ScepterHardwareButton, _ gesture: ScepterHardwareGesture) -> [ProtocolV2GestureCommand] {
            router.handle(event: .init(button: button, gesture: gesture, sequence: 0), bindings: bindings)
        }
        #expect(press(.buttonA, .single) == [.startTapMouthpiece(includePreRoll: false)])
        for event in [ScepterHardwareGesture.trigger, .single, .trigger, .double, .single] {
            for command in press(.buttonC, event) {
                guard case .cycleMouthpieceSkill(let steps) = command else {
                    Issue.record("Unexpected shortcut")
                    continue
                }
                selector.cycleNext(steps: steps)
            }
        }
        #expect(selector.effectiveSkillForFinish == skill)
        #expect(press(.buttonA, .single) == [.finishMouthpiece])
    }

    @Test func optionCDoesNotFinishOrCancelRightOptionSession() {
        let tap = HotkeyInterceptor(triggerKeyCode: KeyCodeNames.rightOption,
                                    doubleTapAvoidanceEnabled: false, skillQuickPickerShortcut: .optionC)
        var actions: [HotkeyAction] = []
        var cycles = 0
        tap.onAction = { actions.append($0) }
        tap.onOpenSkillQuickPicker = { cycles += 1 }
        tap.isMouthpieceActive = { actions.last == .enterMouthpiece }
        func option(_ down: Bool) {
            tap.processFlagsChanged(keyCode: KeyCodeNames.rightOption, flags: down ? .maskAlternate : [])
        }
        option(true)
        option(false)
        for _ in 0..<2 {
            option(true)
            #expect(tap.processKeyEvent(keyCode: KeyCodeNames.keyC, isKeyDown: true, isAutorepeat: false, flags: .maskAlternate))
            tap.processKeyEvent(keyCode: KeyCodeNames.keyC, isKeyDown: false, isAutorepeat: false, flags: .maskAlternate)
            option(false)
            #expect(tap.stateMachine.state == .mouthpieceRecording)
        }
        #expect(cycles == 2)
        option(true)
        option(false)
        #expect(actions == [.startPreRoll, .enterMouthpiece, .finishMouthpiece])
        #expect(tap.stateMachine.state == .idle)
    }

    @Test func escapeCancelsHardwareMouthpieceWithIdleKeyboard() {
        let tap = HotkeyInterceptor()
        var actions: [HotkeyAction] = []
        tap.onAction = { actions.append($0) }
        tap.isMouthpieceActive = { true }
        #expect(tap.processKeyEvent(keyCode: KeyCodeNames.escape, isKeyDown: true, isAutorepeat: false, flags: []))
        #expect(actions == [.cancelActiveSession])
    }

    @Test func plansAndCloudFailures() {
        let raw = "  原话 \n"
        let silent = Plan.resolve(sourceText: " 原稿 ", instruction: " \n", selectedSkill: skill)
        #expect(silent == .applySkillToSource(skill: skill, sourceText: " 原稿 "))
        #expect(silent.fallback(rawInstruction: "") == .preserve)
        let modify = Plan.resolve(sourceText: "原稿", instruction: " 补充 ", selectedSkill: skill)
        #expect(modify == .modifySourceWithSkill(skill: skill, sourceText: "原稿", instruction: "补充"))
        #expect(modify.fallback(rawInstruction: raw) == .preserve)
        let speech = Plan.resolve(sourceText: nil, instruction: "原话", selectedSkill: skill)
        #expect(speech == .applySkillToSpeech(skill: skill, transcript: "原话"))
        #expect(speech.fallback(rawInstruction: raw) == .insert(raw))
        for source in ["原稿", nil] {
            let free = Plan.resolve(sourceText: source, instruction: "指令", selectedSkill: nil)
            #expect(free == .freeformMouthpiece(sourceText: source, instruction: "指令"))
            #expect(free.fallback(rawInstruction: raw) == (source == nil ? .insert(raw) : .preserve))
            #expect(Plan.resolve(sourceText: source, instruction: "", selectedSkill: nil) == .dismissSilently)
        }
        #expect(Plan.resolve(sourceText: nil, instruction: "", selectedSkill: skill) == .dismissSilently)
        #expect(Plan.resolve(sourceText: " \n", instruction: "", selectedSkill: skill) == .dismissSilently)
    }

    @Test func fusedPromptKeepsInstructionsSeparateFromSource() throws {
        let config = MouthpieceConfiguration(apiKey: "", prompts: .init(modifySystemPrompt: "基础规则"))
        let context = MouthpieceContext(appName: "编辑", appBundleIdentifier: "test.editor",
                                        customVocabulary: ["术语"], sourceText: "原稿", voiceInstruction: "加一句问候")
        let body = MouthpieceRequestBuilder.buildRequestBody(configuration: config, context: context,
                                                             skill: skill, globalExtraRule: "保留编号")
        #expect(body.messages.map(\.role) == ["system", "user"])
        let system = try #require(body.messages.first?.content)
        for text in ["基础规则", skill.systemPrompt, "保留编号", "<source_text>", "<voice_instruction>", "完整纯文本"] {
            #expect(system.contains(text))
        }
        let user = try #require(body.messages.last?.content)
        for text in ["<app_context>", "test.editor", "<custom_vocabulary>\n术语\n</custom_vocabulary>",
                     "<source_text>\n原稿\n</source_text>", "<voice_instruction>\n加一句问候\n</voice_instruction>"] {
            #expect(user.contains(text))
        }
        #expect(!system.contains("加一句问候"))
        #expect(!user.contains(skill.systemPrompt))
    }

    private final class StubSpeech: ASRProvider {
        let result: Result<String, Error>
        init(_ result: Result<String, Error>) { self.result = result }
        func startSession(onPartial: @escaping @Sendable (String) -> Void,
                          onError: @escaping @Sendable (Error) -> Void) async throws {}
        func sendAudioFrame(_ pcmData: Data) async throws {}
        func finishSession() async throws -> String { try result.get() }
        func cancelSession() async {}
    }

    @Test func noSpeechStillRewritesButRealErrorsPropagate() async throws {
        let gated = VoiceGatedASR(engine: StubSpeech(.failure(URLError(.badURL))), sensitivity: .balanced)
        try await gated.startSession(onPartial: { _ in }, onError: { _ in Issue.record("Unexpected error") })
        try await gated.sendAudioFrame(Data(count: 6400))
        let apple = NSError(domain: "kAFAssistantErrorDomain", code: 1110)
        let providers: [ASRProvider] = [gated, StubSpeech(.success("")), StubSpeech(.failure(apple)),
                                      StubSpeech(.failure(SpeechEngineError("No speech detected")))]
        for provider in providers {
            let instruction = try await MouthpieceSpeech.finish(provider)
            #expect(Plan.resolve(sourceText: "原稿", instruction: instruction, selectedSkill: skill)
                    == .applySkillToSource(skill: skill, sourceText: "原稿"))
        }
        await #expect(throws: URLError.self) {
            try await MouthpieceSpeech.finish(StubSpeech(.failure(URLError(.timedOut))))
        }
        await #expect(throws: CancellationError.self) {
            try await MouthpieceSpeech.finish(StubSpeech(.failure(CancellationError())))
        }
        #expect(!MouthpieceSpeech.isNoSpeech(AppleNativeASRError.permissionDenied))
    }

    @MainActor @Test func skillBadge() {
        #expect(CapsuleHUDView.skillTitle(skill.name) == "⚡ 简洁")
        #expect(CapsuleHUDView.skillTitle("全局技能") == "🌐 全局技能")
        #expect(CapsuleHUDView.skillTitle("🌐 全局技能") == "🌐 全局技能")
        #expect(CapsuleHUDView.skillTitle("⚡ 提炼") == "⚡ 提炼")
    }
}
