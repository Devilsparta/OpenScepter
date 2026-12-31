import CoreGraphics
import Foundation

public enum ASRProviderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case localQwenASR = "local_qwen_asr"
    case dashscopeQwen = "dashscope_qwen"
    case volcengine = "volcengine"
    case appleNative = "apple_native"

    public var id: String { rawValue }

    public var shortName: String {
        switch self {
        case .localQwenASR: return "本地 Qwen3"
        case .dashscopeQwen: return "百炼 Qwen3"
        case .volcengine: return "豆包2.0"
        case .appleNative: return "原生识别"
        }
    }

    public var displayName: String {
        switch self {
        case .localQwenASR: return "本地 Qwen3-ASR"
        case .dashscopeQwen: return "阿里百炼 · Qwen3-ASR-Flash 实时流式"
        case .volcengine:
            return "火山引擎 · 豆包流式语音 2.0"
        case .appleNative:
            return "macOS 原生语音识别（免 Key 兜底）"
        }
    }
}

public enum VolcengineResourcePreset: String, CaseIterable, Identifiable, Sendable {
    case seedASR = "volc.seedasr.sauc.duration"
    case bigASR = "volc.bigasr.sauc.duration"
    case custom = "custom"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .seedASR:
            return "豆包 2.0（volc.seedasr.sauc.duration）"
        case .bigASR:
            return "豆包大模型（volc.bigasr.sauc.duration）"
        case .custom:
            return "自定义 Resource ID"
        }
    }
}

public struct MouthpiecePrompts: Codable, Equatable, Sendable {
    public var modifySystemPrompt: String
    public var generateSystemPrompt: String

    public init(
        modifySystemPrompt: String = MouthpiecePrompts.defaultModifySystemPrompt,
        generateSystemPrompt: String = MouthpiecePrompts.defaultGenerateSystemPrompt
    ) {
        self.modifySystemPrompt = modifySystemPrompt
        self.generateSystemPrompt = generateSystemPrompt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.modifySystemPrompt = try c.decodeIfPresent(String.self, forKey: .modifySystemPrompt) ?? Self.defaultModifySystemPrompt
        self.generateSystemPrompt = try c.decodeIfPresent(String.self, forKey: .generateSystemPrompt) ?? Self.defaultGenerateSystemPrompt
    }

    // Frozen v1.4.6 text. Changes here would break recognition of saved defaults.
    public static let legacyV146ModifySystemPrompt = """
    你是 OpenScepter 智能嘴替编辑器。用户选中或提供了一段原文 <source_text>，并给出了口述修改指令 <voice_instruction>。
    你必须严格遵守以下规则：
    1. 外科手术式精准修改：仅按 <voice_instruction> 修改要求改动的部分；未被指令提及的内容、英文代码标识符、函数名、变量名、文件路径、URL、数字与原有排版格式必须原样保留。
    2. 参考 <app_context> 保持符合当前应用场景的语气与格式，并优先采用 <custom_vocabulary> 中的专有名词拼写。
    3. 严禁输出任何寒暄、确认、解释语（例如“好的”、“修改如下”、“以下是结果”等）。
    4. 除非原文明确要求或原本就是代码块，严禁在外层额外包裹 Markdown 代码块（如 ```）。
    5. 只输出最终可直接替换粘贴上屏的纯结果文本。
    """

    public static let defaultModifySystemPrompt = """
    你是 OpenScepter 智能嘴替编辑器。用户选中或提供了一段原文 <source_text>，并给出了口述修改指令 <voice_instruction>。
    你必须严格遵守以下规则：
    1. 根据 <voice_instruction> 判断修改范围，输出修改后的完整原文。
       - 局部点名修改时，执行外科手术式精准修改，只改点名的部分，未提及的内容和排版原样保留。
       - 整句或整段的语序、倒装、通顺度或润色指令（如“修一下语序”“理顺一下”“把倒装顺一下”）允许重组指定范围内的句子。主动理顺口语倒装与句式杂糅，把句末悬空的追补语（如“我担心。”“算是。”“我觉得。”）移回对应的句首或句中，使表达自然通顺。保留原意和全部事项，严格保留所有英文代码标识符、函数名、变量名、文件路径、URL、数字与原有排版格式。
    2. 参考 <app_context> 保持符合当前应用场景的语气与格式，并优先采用 <custom_vocabulary> 中的专有名词拼写。
    3. 严禁输出任何寒暄、确认、解释语（例如“好的”、“修改如下”、“以下是结果”等）。
    4. 除非原文明确要求或原本就是代码块，严禁在外层额外包裹 Markdown 代码块（如 ```）。
    5. 只输出最终可直接替换粘贴上屏的纯结果文本。
    """

    public static let defaultGenerateSystemPrompt = """
    你是 OpenScepter 智能嘴替撰稿引擎。当前输入框为空，用户给出了一段口述想法或指令 <voice_instruction>。
    你必须严格遵守以下规则：
    1. 根据 <app_context> 自动适配文风与结构：
       - 在编程工具、IDE 或 AI 助手中，将口语碎碎念整理为结构清晰、意图明确、可直接提交的高质量 Prompt 或技术描述；
       - 在即时通讯、邮件或办公软件中，整理为自然得体、逻辑通顺、简洁清晰的回复或正文；
       - 在文档或笔记软件中，整理为条理分明的书面内容。
    2. 优先采用 <custom_vocabulary> 中的专有名词、产品名和术语拼写。
    3. 严禁输出任何寒暄、前缀或解释说明（例如“好的”、“已为您整理如下”）。
    4. 严禁在外层包裹多余的 Markdown 代码块。
    5. 只输出可直接粘贴上屏的最终纯文本。
    """
}

public struct CustomKeyShortcut: Codable, Equatable, Sendable {
    public var keyCode: UInt16
    public var command: Bool
    public var option: Bool
    public var control: Bool
    public var shift: Bool

    public init(
        keyCode: UInt16,
        command: Bool = false,
        option: Bool = false,
        control: Bool = false,
        shift: Bool = false
    ) {
        self.keyCode = keyCode
        self.command = command
        self.option = option
        self.control = control
        self.shift = shift
    }

    public var keycapBadges: [String] {
        var badges: [String] = []
        if control { badges.append("⌃") }
        if option { badges.append("⌥") }
        if shift { badges.append("⇧") }
        if command { badges.append("⌘") }
        badges.append(KeyCodeNames.keycapLabel(for: keyCode))
        return badges
    }

    public var cgEventFlags: CGEventFlags {
        var flags: CGEventFlags = []
        if command { flags.insert(.maskCommand) }
        if option { flags.insert(.maskAlternate) }
        if control { flags.insert(.maskControl) }
        if shift { flags.insert(.maskShift) }
        return flags
    }

    public var displayString: String {
        keycapBadges.joined()
    }

    /// Exact match check against a `CGEvent` keyCode and modifier flags (Command / Option / Control / Shift).
    public func matches(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        guard self.keyCode == keyCode else { return false }
        return flags.contains(.maskCommand) == self.command
            && flags.contains(.maskAlternate) == self.option
            && flags.contains(.maskControl) == self.control
            && flags.contains(.maskShift) == self.shift
    }

    public static let returnKey = CustomKeyShortcut(keyCode: KeyCodeNames.returnKey)
    public static let optionReturn = CustomKeyShortcut(keyCode: KeyCodeNames.returnKey, option: true)
    public static let optionS = CustomKeyShortcut(keyCode: KeyCodeNames.keyS, option: true)
    public static let optionC = CustomKeyShortcut(keyCode: KeyCodeNames.keyC, option: true)
    public static let optionW = CustomKeyShortcut(keyCode: KeyCodeNames.keyW, option: true)
    public static let deleteKey = CustomKeyShortcut(keyCode: KeyCodeNames.deleteKey)
    public static let commandZ = CustomKeyShortcut(keyCode: KeyCodeNames.keyZ, command: true)
    public static let commandA = CustomKeyShortcut(keyCode: KeyCodeNames.keyA, command: true)
    public static let commandC = CustomKeyShortcut(keyCode: KeyCodeNames.keyC, command: true)
    public static let commandV = CustomKeyShortcut(keyCode: KeyCodeNames.keyV, command: true)
    public static let commandK = CustomKeyShortcut(keyCode: KeyCodeNames.keyK, command: true)
    public static let commandL = CustomKeyShortcut(keyCode: KeyCodeNames.keyL, command: true)

    public static let commonPresets: [(label: String, shortcut: CustomKeyShortcut)] = [
        ("Enter", .returnKey),
        ("⌥Enter", .optionReturn),
        ("Delete", .deleteKey),
        ("⌘Z", .commandZ),
        ("⌘A", .commandA),
        ("⌘C", .commandC),
        ("⌘V", .commandV),
        ("⌘K", .commandK),
        ("⌘L", .commandL)
    ]
}

public enum ScepterBoundAction: Codable, Equatable, Sendable {
    case none
    case voiceDictation
    case mouthpiece
    case aiSessionSwitcher
    case windowSwitcher
    case skillQuickPicker
    case keyboardShortcut(CustomKeyShortcut)

    public var isVoiceOrMouthpiece: Bool {
        self == .voiceDictation || self == .mouthpiece
    }

    public var displayTitle: String {
        switch self {
        case .none:
            return "无动作"
        case .voiceDictation:
            return "语音输入"
        case .mouthpiece:
            return "智能嘴替"
        case .aiSessionSwitcher:
            return "大模型会话切换"
        case .windowSwitcher:
            return "应用窗口切换"
        case .skillQuickPicker:
            return "技能快捷预选"
        case .keyboardShortcut(let shortcut):
            return "自定义快捷键 (\(shortcut.displayString))"
        }
    }

    public var displayName: String { displayTitle }

    public var compactLabel: String {
        switch self {
        case .none: return "未绑定"
        case .voiceDictation: return "语音输入"
        case .mouthpiece: return "智能嘴替"
        case .aiSessionSwitcher: return "大模型会话"
        case .windowSwitcher: return "窗口切换"
        case .skillQuickPicker: return "技能切换"
        case .keyboardShortcut(let shortcut): return shortcut.displayString
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case shortcut
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try c.decode(String.self, forKey: .type)
        switch kind {
        case "none":
            self = .none
        case "voiceDictation":
            self = .voiceDictation
        case "mouthpiece":
            self = .mouthpiece
        case "aiSessionSwitcher":
            self = .aiSessionSwitcher
        case "windowSwitcher":
            self = .windowSwitcher
        case "skillQuickPicker":
            self = .skillQuickPicker
        case "keyboardShortcut":
            let shortcut = try c.decode(CustomKeyShortcut.self, forKey: .shortcut)
            self = .keyboardShortcut(shortcut)
        default:
            self = .none
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .none:
            try c.encode("none", forKey: .type)
        case .voiceDictation:
            try c.encode("voiceDictation", forKey: .type)
        case .mouthpiece:
            try c.encode("mouthpiece", forKey: .type)
        case .aiSessionSwitcher:
            try c.encode("aiSessionSwitcher", forKey: .type)
        case .windowSwitcher:
            try c.encode("windowSwitcher", forKey: .type)
        case .skillQuickPicker:
            try c.encode("skillQuickPicker", forKey: .type)
        case .keyboardShortcut(let shortcut):
            try c.encode("keyboardShortcut", forKey: .type)
            try c.encode(shortcut, forKey: .shortcut)
        }
    }
}

public struct ButtonGestureBindings: Codable, Equatable, Sendable {
    public var single: ScepterBoundAction
    public var double: ScepterBoundAction
    public var longPress: ScepterBoundAction

    public init(
        single: ScepterBoundAction = .none,
        double: ScepterBoundAction = .none,
        longPress: ScepterBoundAction = .none
    ) {
        self.single = single
        self.double = double
        self.longPress = longPress
    }

    public var hasVoiceOrMouthpiece: Bool {
        single.isVoiceOrMouthpiece || double.isVoiceOrMouthpiece || longPress.isVoiceOrMouthpiece
    }

    public var hasBothVoiceAndMouthpiece: Bool {
        let actions = [single, double, longPress]
        return actions.contains(.voiceDictation) && actions.contains(.mouthpiece)
    }

    public var activeCount: Int {
        [single, double, longPress].filter { $0 != .none }.count
    }

    public mutating func swapVoiceAndMouthpiece() {
        func swapped(_ action: ScepterBoundAction) -> ScepterBoundAction {
            switch action {
            case .voiceDictation: return .mouthpiece
            case .mouthpiece: return .voiceDictation
            default: return action
            }
        }
        single = swapped(single)
        double = swapped(double)
        longPress = swapped(longPress)
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var triggerKeyCode: UInt16
    public var holdThresholdMs: Int
    public var doubleTapAvoidanceEnabled: Bool
    public var doubleTapAvoidanceMs: Int
    /// When `false` (default): Hold = Dictation, Tap = Mouthpiece.
    /// When `true`: Hold = Mouthpiece, Tap = Dictation.
    public var swapHoldAndTapActions: Bool
    /// Enables companion shortcut gestures on non-primary hardware buttons
    /// (Button B: Return / Option+Return; Button C: Backspace / ⌘Z).
    public var enableCompanionButtons: Bool
    /// Controls the front touchpad visual/active toggle shown on the 3D binding stage.
    public var touchpadEnabled: Bool
    /// Per-button full gesture bindings keyed by `"buttonA"`, `"buttonB"`, `"buttonC"`, `"wheel"`.
    public var buttonBindings: [String: ButtonGestureBindings]

    /// Empty string or nil means auto-select ("WhisPrompt Microphone" priority -> system default).
    public var selectedMicrophoneUID: String?
    public var preferredMicrophoneKeyword: String

    // ASR settings
    public var engineLabel: String {
        if asrProvider == .localQwenASR {
            return localQwenMode == .managed ? "本地 Qwen3 " + localQwenModel.label : "自定义 ASR"
        }
        return asrProvider.shortName
    }

    public var asrProvider: ASRProviderType
    public var preferAppleNativeASR: Bool
    public var volcengineEndpoint: String
    public var volcengineResourceId: String
    public var volcengineEnableDDC: Bool
    public var appleSpeechLocale: String
    public var vadGateEnabled: Bool
    public var vadSensitivity: VADSensitivity
    public var dashscopeEndpoint: String
    public var dashscopeModel: String
    public var dashscopeLanguage: String
    public var localQwenModel: LocalQwenModel
    public var localQwenSource: LocalQwenSource
    public var localQwenMode: LocalQwenMode
    public var localQwenEndpoint: String
    public var localQwenEndpointModel: String
    public var localQwenPreview: Bool
    public var customVocabulary: [String]

    public static let defaultBuiltInVocabulary: [String] = [
        "Antigravity", "Playwriter", "Codex", "Claude Code", "Cursor",
        "OpenScepter", "WhisPrompt", "DeepSeek", "切应用", "窗口切换",
        "会话切换", "大模型会话", "流式跳字", "实时跳字", "智能嘴替",
        "MCP", "Skill", "Agent", "Prompt", "GitHub", "Melos"
    ]

    // LLM Mouthpiece settings
    public var llmBaseURL: String
    public var llmModel: String
    public var llmDisableThinking: Bool
    public var llmPrewarmEnabled: Bool
    public var llmTemperature: Double
    public var backupLLMEnabled: Bool
    public var backupLLMBaseURL: String
    public var backupLLMModel: String
    public var backupLLMDisableThinking: Bool
    public var llmPrimaryTimeoutSeconds: Double
    public var prompts: MouthpiecePrompts

    // Focus bridge / Antigravity compatibility
    public var autoSelectAllEnabled: Bool
    public var autoSelectAllBundleIDs: [String]

    // v0.9.0 Vocabulary daily summary & app-bound voice skills
    public var autoDailyVocabSummaryEnabled: Bool
    public var skillsGlobalEnabled: Bool
    public var globalSkillExtraRule: String
    public var voiceSkills: [VoiceSkill]
    public var didImportOfficialSkills: Bool

    // v1.0.0 Standalone keyboard-only mode & global switcher shortcuts
    public var standaloneKeyboardMode: Bool
    public var aiSessionSwitcherShortcut: CustomKeyShortcut?
    public var windowSwitcherShortcut: CustomKeyShortcut?
    public var keyboardTriggerKeyCode: UInt16
    public var skillQuickPickerShortcut: CustomKeyShortcut?
    public var didClearDefaultAISwitcherShortcut: Bool
    public var didClearDefaultSkillPickerShortcut: Bool

    // Editing the keyboard console must not change button A or the receiver's microphone.
    public struct KeyboardInput: Codable, Equatable, Sendable {
        public var microphoneUID: String?
        public var holdThresholdMs: Int
        public var swapHoldAndTapActions: Bool
    }
    public var keyboardInput: KeyboardInput

    public func isKeyboardFirstMode(isHardwareConnected: Bool) -> Bool {
        standaloneKeyboardMode || !isHardwareConnected
    }

    public func effectiveTriggerKeyCode(isHardwareConnected: Bool) -> UInt16 {
        guard isKeyboardFirstMode(isHardwareConnected: isHardwareConnected) else {
            return triggerKeyCode == KeyCodeNames.rightOption ? KeyCodeNames.f17 : triggerKeyCode
        }
        if standaloneKeyboardMode && triggerKeyCode != KeyCodeNames.f17 && keyboardTriggerKeyCode == KeyCodeNames.rightOption {
            return triggerKeyCode
        }
        return keyboardTriggerKeyCode
    }

    public func effectiveAISessionSwitcherShortcut(isHardwareConnected: Bool) -> CustomKeyShortcut? {
        if let aiSessionSwitcherShortcut { return aiSessionSwitcherShortcut }
        return isKeyboardFirstMode(isHardwareConnected: isHardwareConnected) && !didClearDefaultAISwitcherShortcut ? .optionS : nil
    }

    public func effectiveSkillQuickPickerShortcut(isHardwareConnected: Bool) -> CustomKeyShortcut? {
        if let skillQuickPickerShortcut { return skillQuickPickerShortcut }
        return isKeyboardFirstMode(isHardwareConnected: isHardwareConnected) && !didClearDefaultSkillPickerShortcut ? .optionC : nil
    }

    public static let completionPopupDurations = [5, 8, 12, 0]
    public var completionPopupEnabled: Bool
    public var completionPopupIncludeWaitingForInput: Bool
    public var completionPopupSuppressWhenHostFrontmost: Bool
    public var completionPopupDurationSeconds: Int
    public var completionPopupSoundEnabled: Bool
    public var completionPopupHardwareControlEnabled: Bool
    public var completionPopupHapticEnabled: Bool
    public var agentHooksEnabled: Bool
    public var didPresentV163HookUpgradePrompt: Bool
    public var antigravityHookGateMode: AntigravityHookGateMode

    // Ordinary discrete scrolling and the switcher have independent direction preferences.
    public var reverseSwitcherWheelDirection: Bool
    public var reverseNormalWheelDirection: Bool
    public var didMigrateV144NormalWheelNaturalDirection: Bool

    public var shouldReverseNormalWheel: Bool {
        shouldReverseNormalWheel(isHardwareConnected: true)
    }

    public func shouldReverseNormalWheel(isHardwareConnected: Bool) -> Bool {
        isEnabled && !isKeyboardFirstMode(isHardwareConnected: isHardwareConnected) && reverseNormalWheelDirection
    }

    // v1.3.0 One-time migration upgrading buttonC.longPress (.none -> .skillQuickPicker)
    public var didMigrateButtonCLongPressSkillPicker: Bool

    // v1.4.0 Global fallback skill & Gentle Partner preset migration
    public var globalSkillEnabled: Bool
    public var globalSkillSystemPrompt: String
    public var globalSkillBypassShortUtterances: Bool
    public var globalSkillMinCharacterCount: Int
    public var didMigrateV140GlobalAndGentleSkill: Bool
    public var didMigrateV142DeepSeekFlashModel: Bool
    public var didMigrateV147GlobalWordOrderPrompt: Bool

    public init(
        isEnabled: Bool = true,
        triggerKeyCode: UInt16 = 64, // F17
        holdThresholdMs: Int = 240,
        doubleTapAvoidanceEnabled: Bool = true,
        doubleTapAvoidanceMs: Int = 180,
        swapHoldAndTapActions: Bool = false,
        enableCompanionButtons: Bool = true,
        touchpadEnabled: Bool = true,
        buttonBindings: [String: ButtonGestureBindings]? = nil,
        selectedMicrophoneUID: String? = nil,
        preferredMicrophoneKeyword: String = "WhisPrompt",
        asrProvider: ASRProviderType = .volcengine,
        preferAppleNativeASR: Bool = false,
        volcengineEndpoint: String = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
        volcengineResourceId: String = "volc.seedasr.sauc.duration",
        volcengineEnableDDC: Bool = false,
        appleSpeechLocale: String = "zh-CN",
        vadGateEnabled: Bool = true,
        vadSensitivity: VADSensitivity = .balanced,
        dashscopeEndpoint: String = DashScopeConfiguration.beijing,
        dashscopeModel: String = DashScopeConfiguration.defaultModel,
        dashscopeLanguage: String = "",
        localQwenModel: LocalQwenModel = .small,
        localQwenSource: LocalQwenSource = .mirror,
        localQwenMode: LocalQwenMode = .managed,
        localQwenEndpoint: String = "http://127.0.0.1:8000/v1/audio/transcriptions",
        localQwenEndpointModel: String = "whisper-1",
        localQwenPreview: Bool = true,
        customVocabulary: [String] = AppConfig.defaultBuiltInVocabulary,
        llmBaseURL: String = "https://api.deepseek.com",
        llmModel: String = "deepseek-flash",
        llmDisableThinking: Bool = true,
        llmPrewarmEnabled: Bool = true,
        llmTemperature: Double = 0.2,
        backupLLMEnabled: Bool = true,
        backupLLMBaseURL: String = LLMProviderPreset.alibaba.baseURL,
        backupLLMModel: String = LLMProviderPreset.alibaba.model,
        backupLLMDisableThinking: Bool = true,
        llmPrimaryTimeoutSeconds: Double = 6.0,
        prompts: MouthpiecePrompts = MouthpiecePrompts(),
        autoSelectAllEnabled: Bool = true,
        autoSelectAllBundleIDs: [String] = ["com.google.antigravity"],
        autoDailyVocabSummaryEnabled: Bool = true,
        skillsGlobalEnabled: Bool = true,
        globalSkillExtraRule: String = "",
        voiceSkills: [VoiceSkill] = VoiceSkill.defaultPresets,
        didImportOfficialSkills: Bool = false,
        standaloneKeyboardMode: Bool = false,
        aiSessionSwitcherShortcut: CustomKeyShortcut? = nil,
        windowSwitcherShortcut: CustomKeyShortcut? = nil,
        keyboardTriggerKeyCode: UInt16 = KeyCodeNames.rightOption,
        skillQuickPickerShortcut: CustomKeyShortcut? = nil,
        didClearDefaultAISwitcherShortcut: Bool = false,
        didClearDefaultSkillPickerShortcut: Bool = false,
        completionPopupEnabled: Bool = true,
        completionPopupIncludeWaitingForInput: Bool = true,
        completionPopupSuppressWhenHostFrontmost: Bool = true,
        completionPopupDurationSeconds: Int = 8,
        completionPopupSoundEnabled: Bool = true,
        completionPopupHardwareControlEnabled: Bool = true,
        completionPopupHapticEnabled: Bool = true,
        agentHooksEnabled: Bool = false,
        didPresentV163HookUpgradePrompt: Bool = false,
        antigravityHookGateMode: AntigravityHookGateMode = .highRiskOnly,
        reverseSwitcherWheelDirection: Bool = false,
        reverseNormalWheelDirection: Bool = true,
        didMigrateV144NormalWheelNaturalDirection: Bool = true,
        didMigrateButtonCLongPressSkillPicker: Bool = true,
        globalSkillEnabled: Bool = true,
        globalSkillSystemPrompt: String = VoiceSkill.defaultGlobalSkillSystemPrompt,
        globalSkillBypassShortUtterances: Bool = true,
        globalSkillMinCharacterCount: Int = 5,
        didMigrateV140GlobalAndGentleSkill: Bool = true,
        didMigrateV142DeepSeekFlashModel: Bool = true,
        didMigrateV147GlobalWordOrderPrompt: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.triggerKeyCode = triggerKeyCode
        self.holdThresholdMs = holdThresholdMs
        self.doubleTapAvoidanceEnabled = doubleTapAvoidanceEnabled
        self.doubleTapAvoidanceMs = doubleTapAvoidanceMs
        self.swapHoldAndTapActions = swapHoldAndTapActions
        self.enableCompanionButtons = enableCompanionButtons
        self.touchpadEnabled = touchpadEnabled
        self.buttonBindings = buttonBindings ?? Self.migratedButtonBindings(
            triggerKeyCode: triggerKeyCode,
            swapHoldAndTapActions: swapHoldAndTapActions,
            doubleTapAvoidanceEnabled: doubleTapAvoidanceEnabled,
            enableCompanionButtons: enableCompanionButtons
        )
        self.selectedMicrophoneUID = selectedMicrophoneUID
        self.preferredMicrophoneKeyword = preferredMicrophoneKeyword
        self.asrProvider = asrProvider
        self.preferAppleNativeASR = preferAppleNativeASR
        self.volcengineEndpoint = volcengineEndpoint
        self.volcengineResourceId = volcengineResourceId
        self.volcengineEnableDDC = volcengineEnableDDC
        self.appleSpeechLocale = appleSpeechLocale
        self.vadGateEnabled = vadGateEnabled
        self.vadSensitivity = vadSensitivity
        self.dashscopeEndpoint = dashscopeEndpoint
        self.dashscopeModel = dashscopeModel
        self.dashscopeLanguage = dashscopeLanguage
        self.localQwenModel = localQwenModel
        self.localQwenSource = localQwenSource
        self.localQwenMode = localQwenMode
        self.localQwenEndpoint = localQwenEndpoint
        self.localQwenEndpointModel = localQwenEndpointModel
        self.localQwenPreview = localQwenPreview
        self.customVocabulary = customVocabulary
        self.llmBaseURL = llmBaseURL
        self.llmModel = llmModel
        self.llmDisableThinking = llmDisableThinking
        self.llmPrewarmEnabled = llmPrewarmEnabled
        self.llmTemperature = llmTemperature
        self.backupLLMEnabled = backupLLMEnabled
        self.backupLLMBaseURL = backupLLMBaseURL
        self.backupLLMModel = backupLLMModel
        self.backupLLMDisableThinking = backupLLMDisableThinking
        self.llmPrimaryTimeoutSeconds = llmPrimaryTimeoutSeconds
        self.prompts = prompts
        self.autoSelectAllEnabled = autoSelectAllEnabled
        self.autoSelectAllBundleIDs = autoSelectAllBundleIDs
        self.autoDailyVocabSummaryEnabled = autoDailyVocabSummaryEnabled
        self.skillsGlobalEnabled = skillsGlobalEnabled
        self.globalSkillExtraRule = globalSkillExtraRule
        self.voiceSkills = voiceSkills
        self.didImportOfficialSkills = didImportOfficialSkills
        self.standaloneKeyboardMode = standaloneKeyboardMode
        self.aiSessionSwitcherShortcut = aiSessionSwitcherShortcut
        self.windowSwitcherShortcut = windowSwitcherShortcut
        self.keyboardTriggerKeyCode = keyboardTriggerKeyCode
        self.skillQuickPickerShortcut = skillQuickPickerShortcut
        self.didClearDefaultAISwitcherShortcut = didClearDefaultAISwitcherShortcut
        self.didClearDefaultSkillPickerShortcut = didClearDefaultSkillPickerShortcut
        self.keyboardInput = KeyboardInput(microphoneUID: selectedMicrophoneUID, holdThresholdMs: holdThresholdMs,
                                           swapHoldAndTapActions: swapHoldAndTapActions)
        self.completionPopupEnabled = completionPopupEnabled
        self.completionPopupIncludeWaitingForInput = completionPopupIncludeWaitingForInput
        self.completionPopupSuppressWhenHostFrontmost = completionPopupSuppressWhenHostFrontmost
        self.completionPopupDurationSeconds = Self.completionPopupDurations.contains(completionPopupDurationSeconds) ? completionPopupDurationSeconds : 8
        self.completionPopupSoundEnabled = completionPopupSoundEnabled
        self.completionPopupHardwareControlEnabled = completionPopupHardwareControlEnabled
        self.completionPopupHapticEnabled = completionPopupHapticEnabled
        self.agentHooksEnabled = agentHooksEnabled
        self.didPresentV163HookUpgradePrompt = didPresentV163HookUpgradePrompt
        self.antigravityHookGateMode = antigravityHookGateMode
        self.reverseSwitcherWheelDirection = reverseSwitcherWheelDirection
        self.reverseNormalWheelDirection = reverseNormalWheelDirection
        self.didMigrateV144NormalWheelNaturalDirection = didMigrateV144NormalWheelNaturalDirection
        self.didMigrateButtonCLongPressSkillPicker = didMigrateButtonCLongPressSkillPicker
        self.globalSkillEnabled = globalSkillEnabled
        self.globalSkillSystemPrompt = globalSkillSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? VoiceSkill.defaultGlobalSkillSystemPrompt
            : globalSkillSystemPrompt
        self.globalSkillBypassShortUtterances = globalSkillBypassShortUtterances
        self.globalSkillMinCharacterCount = min(30, max(2, globalSkillMinCharacterCount))
        self.didMigrateV140GlobalAndGentleSkill = didMigrateV140GlobalAndGentleSkill
        self.didMigrateV142DeepSeekFlashModel = didMigrateV142DeepSeekFlashModel
        self.didMigrateV147GlobalWordOrderPrompt = didMigrateV147GlobalWordOrderPrompt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppConfig()
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled
        self.triggerKeyCode = try c.decodeIfPresent(UInt16.self, forKey: .triggerKeyCode) ?? d.triggerKeyCode
        self.holdThresholdMs = try c.decodeIfPresent(Int.self, forKey: .holdThresholdMs) ?? d.holdThresholdMs
        self.doubleTapAvoidanceEnabled = try c.decodeIfPresent(Bool.self, forKey: .doubleTapAvoidanceEnabled) ?? d.doubleTapAvoidanceEnabled
        self.doubleTapAvoidanceMs = try c.decodeIfPresent(Int.self, forKey: .doubleTapAvoidanceMs) ?? d.doubleTapAvoidanceMs
        self.swapHoldAndTapActions = try c.decodeIfPresent(Bool.self, forKey: .swapHoldAndTapActions) ?? d.swapHoldAndTapActions
        self.enableCompanionButtons = try c.decodeIfPresent(Bool.self, forKey: .enableCompanionButtons) ?? d.enableCompanionButtons
        self.touchpadEnabled = try c.decodeIfPresent(Bool.self, forKey: .touchpadEnabled) ?? d.touchpadEnabled
        let decodedMigratedButtonCSkillPicker = try c.decodeIfPresent(Bool.self, forKey: .didMigrateButtonCLongPressSkillPicker) ?? false
        if var decodedBindings = try c.decodeIfPresent([String: ButtonGestureBindings].self, forKey: .buttonBindings) {
            let defaults = Self.defaultButtonBindings()
            for (k, v) in defaults where decodedBindings[k] == nil {
                decodedBindings[k] = v
            }
            if !decodedMigratedButtonCSkillPicker,
               var cBindings = decodedBindings["buttonC"],
               cBindings.longPress == .none {
                cBindings.longPress = .skillQuickPicker
                decodedBindings["buttonC"] = cBindings
            }
            self.buttonBindings = decodedBindings
        } else {
            self.buttonBindings = Self.migratedButtonBindings(
                triggerKeyCode: self.triggerKeyCode,
                swapHoldAndTapActions: self.swapHoldAndTapActions,
                doubleTapAvoidanceEnabled: self.doubleTapAvoidanceEnabled,
                enableCompanionButtons: self.enableCompanionButtons
            )
        }
        self.didMigrateButtonCLongPressSkillPicker = true
        self.selectedMicrophoneUID = try c.decodeIfPresent(String.self, forKey: .selectedMicrophoneUID)
        self.preferredMicrophoneKeyword = try c.decodeIfPresent(String.self, forKey: .preferredMicrophoneKeyword) ?? d.preferredMicrophoneKeyword
        self.asrProvider = try c.decodeIfPresent(ASRProviderType.self, forKey: .asrProvider) ?? d.asrProvider
        self.preferAppleNativeASR = try c.decodeIfPresent(Bool.self, forKey: .preferAppleNativeASR) ?? false
        self.volcengineEndpoint = try c.decodeIfPresent(String.self, forKey: .volcengineEndpoint) ?? d.volcengineEndpoint
        self.volcengineResourceId = try c.decodeIfPresent(String.self, forKey: .volcengineResourceId) ?? d.volcengineResourceId
        self.volcengineEnableDDC = try c.decodeIfPresent(Bool.self, forKey: .volcengineEnableDDC) ?? false
        self.appleSpeechLocale = try c.decodeIfPresent(String.self, forKey: .appleSpeechLocale) ?? d.appleSpeechLocale
        self.vadGateEnabled = try c.decodeIfPresent(Bool.self, forKey: .vadGateEnabled) ?? d.vadGateEnabled
        self.vadSensitivity = try c.decodeIfPresent(VADSensitivity.self, forKey: .vadSensitivity) ?? d.vadSensitivity
        self.dashscopeEndpoint = try c.decodeIfPresent(String.self, forKey: .dashscopeEndpoint) ?? d.dashscopeEndpoint
        self.dashscopeModel = try c.decodeIfPresent(String.self, forKey: .dashscopeModel) ?? d.dashscopeModel
        self.dashscopeLanguage = try c.decodeIfPresent(String.self, forKey: .dashscopeLanguage) ?? d.dashscopeLanguage
        self.localQwenModel = try c.decodeIfPresent(LocalQwenModel.self, forKey: .localQwenModel) ?? d.localQwenModel
        self.localQwenSource = try c.decodeIfPresent(LocalQwenSource.self, forKey: .localQwenSource) ?? d.localQwenSource
        self.localQwenMode = try c.decodeIfPresent(LocalQwenMode.self, forKey: .localQwenMode) ?? d.localQwenMode
        self.localQwenEndpoint = try c.decodeIfPresent(String.self, forKey: .localQwenEndpoint) ?? d.localQwenEndpoint
        self.localQwenEndpointModel = try c.decodeIfPresent(String.self, forKey: .localQwenEndpointModel) ?? d.localQwenEndpointModel
        self.localQwenPreview = try c.decodeIfPresent(Bool.self, forKey: .localQwenPreview) ?? d.localQwenPreview
        // Legacy profiles predate skills and used [] to request built-in vocabulary.
        // Modern profiles can intentionally replace the library with an empty one.
        let decodedVocab = try c.decodeIfPresent([String].self, forKey: .customVocabulary) ?? Self.defaultBuiltInVocabulary
        self.customVocabulary = decodedVocab.isEmpty && !c.contains(.voiceSkills) ? Self.defaultBuiltInVocabulary : decodedVocab
        self.llmBaseURL = try c.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? d.llmBaseURL
        self.llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        let migratedFlash = try c.decodeIfPresent(Bool.self, forKey: .didMigrateV142DeepSeekFlashModel) ?? false
        if !migratedFlash, llmBaseURL.lowercased().contains("api.deepseek.com"), llmModel == "deepseek-chat" {
            self.llmModel = "deepseek-flash"
        }
        self.didMigrateV142DeepSeekFlashModel = true
        self.llmDisableThinking = try c.decodeIfPresent(Bool.self, forKey: .llmDisableThinking) ?? d.llmDisableThinking
        self.llmPrewarmEnabled = try c.decodeIfPresent(Bool.self, forKey: .llmPrewarmEnabled) ?? true
        self.llmTemperature = try c.decodeIfPresent(Double.self, forKey: .llmTemperature) ?? d.llmTemperature
        self.backupLLMEnabled = try c.decodeIfPresent(Bool.self, forKey: .backupLLMEnabled) ?? d.backupLLMEnabled
        self.backupLLMBaseURL = try c.decodeIfPresent(String.self, forKey: .backupLLMBaseURL) ?? d.backupLLMBaseURL
        self.backupLLMModel = try c.decodeIfPresent(String.self, forKey: .backupLLMModel) ?? d.backupLLMModel
        self.backupLLMDisableThinking = try c.decodeIfPresent(Bool.self, forKey: .backupLLMDisableThinking) ?? d.backupLLMDisableThinking
        self.llmPrimaryTimeoutSeconds = try c.decodeIfPresent(Double.self, forKey: .llmPrimaryTimeoutSeconds) ?? d.llmPrimaryTimeoutSeconds
        self.prompts = try c.decodeIfPresent(MouthpiecePrompts.self, forKey: .prompts) ?? d.prompts
        self.autoSelectAllEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSelectAllEnabled) ?? d.autoSelectAllEnabled
        self.autoSelectAllBundleIDs = try c.decodeIfPresent([String].self, forKey: .autoSelectAllBundleIDs) ?? d.autoSelectAllBundleIDs
        self.autoDailyVocabSummaryEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDailyVocabSummaryEnabled) ?? d.autoDailyVocabSummaryEnabled
        self.skillsGlobalEnabled = try c.decodeIfPresent(Bool.self, forKey: .skillsGlobalEnabled) ?? d.skillsGlobalEnabled
        self.globalSkillExtraRule = try c.decodeIfPresent(String.self, forKey: .globalSkillExtraRule) ?? d.globalSkillExtraRule
        let decodedMigratedV140 = try c.decodeIfPresent(Bool.self, forKey: .didMigrateV140GlobalAndGentleSkill) ?? false
        var decodedSkills = try c.decodeIfPresent([VoiceSkill].self, forKey: .voiceSkills) ?? []
        if decodedSkills.isEmpty && (!decodedMigratedV140 || !c.contains(.voiceSkills)) {
            decodedSkills = VoiceSkill.defaultPresets
        } else if !decodedMigratedV140,
                  !decodedSkills.contains(where: { $0.presetID == "gentle_partner" || $0.id == "gentle_partner" }),
                  let gentlePreset = VoiceSkill.defaultPreset(for: "gentle_partner") {
            decodedSkills.insert(gentlePreset, at: min(1, decodedSkills.count))
        }
        self.voiceSkills = decodedSkills
        self.didImportOfficialSkills = try c.decodeIfPresent(Bool.self, forKey: .didImportOfficialSkills) ?? false
        self.standaloneKeyboardMode = try c.decodeIfPresent(Bool.self, forKey: .standaloneKeyboardMode) ?? false
        self.aiSessionSwitcherShortcut = try c.decodeIfPresent(CustomKeyShortcut.self, forKey: .aiSessionSwitcherShortcut)
        self.windowSwitcherShortcut = try c.decodeIfPresent(CustomKeyShortcut.self, forKey: .windowSwitcherShortcut)
        let oldKeyboardTrigger = standaloneKeyboardMode && triggerKeyCode != KeyCodeNames.f17
        self.keyboardTriggerKeyCode = try c.decodeIfPresent(UInt16.self, forKey: .keyboardTriggerKeyCode)
            ?? (oldKeyboardTrigger ? triggerKeyCode : KeyCodeNames.rightOption)
        // Before v1.5 a standalone recording replaced the only trigger slot. Move it
        // to the keyboard profile once so plugging in restores button A, even after F5/F6.
        if oldKeyboardTrigger && !c.contains(.keyboardTriggerKeyCode) {
            self.triggerKeyCode = KeyCodeNames.f17
        }
        self.skillQuickPickerShortcut = try c.decodeIfPresent(CustomKeyShortcut.self, forKey: .skillQuickPickerShortcut)
        self.didClearDefaultAISwitcherShortcut = try c.decodeIfPresent(Bool.self, forKey: .didClearDefaultAISwitcherShortcut) ?? false
        self.didClearDefaultSkillPickerShortcut = try c.decodeIfPresent(Bool.self, forKey: .didClearDefaultSkillPickerShortcut) ?? false
        self.keyboardInput = try c.decodeIfPresent(KeyboardInput.self, forKey: .keyboardInput)
            ?? KeyboardInput(microphoneUID: selectedMicrophoneUID, holdThresholdMs: holdThresholdMs,
                             swapHoldAndTapActions: swapHoldAndTapActions)
        self.completionPopupEnabled = try c.decodeIfPresent(Bool.self, forKey: .completionPopupEnabled) ?? d.completionPopupEnabled
        self.completionPopupIncludeWaitingForInput = try c.decodeIfPresent(Bool.self, forKey: .completionPopupIncludeWaitingForInput) ?? d.completionPopupIncludeWaitingForInput
        self.completionPopupSuppressWhenHostFrontmost = try c.decodeIfPresent(Bool.self, forKey: .completionPopupSuppressWhenHostFrontmost) ?? d.completionPopupSuppressWhenHostFrontmost
        self.completionPopupSoundEnabled = try c.decodeIfPresent(Bool.self, forKey: .completionPopupSoundEnabled) ?? d.completionPopupSoundEnabled
        self.completionPopupHardwareControlEnabled = try c.decodeIfPresent(Bool.self, forKey: .completionPopupHardwareControlEnabled) ?? d.completionPopupHardwareControlEnabled
        self.completionPopupHapticEnabled = try c.decodeIfPresent(Bool.self, forKey: .completionPopupHapticEnabled) ?? d.completionPopupHapticEnabled
        self.agentHooksEnabled = try c.decodeIfPresent(Bool.self, forKey: .agentHooksEnabled) ?? d.agentHooksEnabled
        self.didPresentV163HookUpgradePrompt = try c.decodeIfPresent(Bool.self, forKey: .didPresentV163HookUpgradePrompt) ?? d.didPresentV163HookUpgradePrompt
        self.antigravityHookGateMode = try c.decodeIfPresent(AntigravityHookGateMode.self, forKey: .antigravityHookGateMode) ?? d.antigravityHookGateMode
        let seconds = try c.decodeIfPresent(Int.self, forKey: .completionPopupDurationSeconds) ?? d.completionPopupDurationSeconds
        self.completionPopupDurationSeconds = Self.completionPopupDurations.contains(seconds) ? seconds : d.completionPopupDurationSeconds
        self.reverseSwitcherWheelDirection = try c.decodeIfPresent(Bool.self, forKey: .reverseSwitcherWheelDirection) ?? false
        let migratedWheel = try c.decodeIfPresent(Bool.self, forKey: .didMigrateV144NormalWheelNaturalDirection) ?? false
        // A saved preference wins even when it predates the migration marker.
        self.reverseNormalWheelDirection = try c.decodeIfPresent(Bool.self, forKey: .reverseNormalWheelDirection)
            ?? (migratedWheel ? d.reverseNormalWheelDirection : true)
        self.didMigrateV144NormalWheelNaturalDirection = true
        self.globalSkillEnabled = try c.decodeIfPresent(Bool.self, forKey: .globalSkillEnabled) ?? true
        let decodedGlobalPrompt = try c.decodeIfPresent(String.self, forKey: .globalSkillSystemPrompt) ?? ""
        let migratedV147 = try c.decodeIfPresent(Bool.self, forKey: .didMigrateV147GlobalWordOrderPrompt) ?? false
        // Trim only for comparison. Preserve every character of custom prompts.
        let trimmedGlobal = decodedGlobalPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        self.globalSkillSystemPrompt = trimmedGlobal.isEmpty ? VoiceSkill.defaultGlobalSkillSystemPrompt : decodedGlobalPrompt
        if !migratedV147 {
            if trimmedGlobal == VoiceSkill.legacyV140GlobalSkillSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
                self.globalSkillSystemPrompt = VoiceSkill.defaultGlobalSkillSystemPrompt
            }
            if prompts.modifySystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                == MouthpiecePrompts.legacyV146ModifySystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines) {
                self.prompts.modifySystemPrompt = MouthpiecePrompts.defaultModifySystemPrompt
            }
        }
        self.didMigrateV147GlobalWordOrderPrompt = true
        self.globalSkillBypassShortUtterances = try c.decodeIfPresent(Bool.self, forKey: .globalSkillBypassShortUtterances) ?? true
        self.globalSkillMinCharacterCount = min(30, max(2, try c.decodeIfPresent(Int.self, forKey: .globalSkillMinCharacterCount) ?? 5))
        self.didMigrateV140GlobalAndGentleSkill = true
    }

    public static func defaultBindings(for button: ScepterHardwareButton) -> ButtonGestureBindings {
        switch button {
        case .buttonA:
            return ButtonGestureBindings(
                single: .mouthpiece,
                double: .keyboardShortcut(.commandA),
                longPress: .voiceDictation
            )
        case .buttonB:
            return ButtonGestureBindings(
                single: .keyboardShortcut(.returnKey),
                double: .keyboardShortcut(.optionReturn),
                longPress: .none
            )
        case .buttonC:
            return ButtonGestureBindings(
                single: .keyboardShortcut(.deleteKey),
                double: .keyboardShortcut(.commandZ),
                longPress: .skillQuickPicker
            )
        case .wheel:
            return ButtonGestureBindings(
                single: .windowSwitcher,
                double: .none,
                longPress: .aiSessionSwitcher
            )
        }
    }

    public static func defaultButtonBindings() -> [String: ButtonGestureBindings] {
        [
            "buttonA": defaultBindings(for: .buttonA),
            "buttonB": defaultBindings(for: .buttonB),
            "buttonC": defaultBindings(for: .buttonC),
            "wheel": defaultBindings(for: .wheel)
        ]
    }

    /// Generates `buttonBindings` from legacy v0.6.0 top-level toggle fields so existing user configs migrate losslessly.
    public static func migratedButtonBindings(
        triggerKeyCode: UInt16,
        swapHoldAndTapActions: Bool,
        doubleTapAvoidanceEnabled: Bool,
        enableCompanionButtons: Bool
    ) -> [String: ButtonGestureBindings] {
        var result: [String: ButtonGestureBindings] = [
            "buttonA": ButtonGestureBindings(
                single: .none,
                double: doubleTapAvoidanceEnabled ? .keyboardShortcut(.commandA) : .none,
                longPress: .none
            ),
            "buttonB": enableCompanionButtons ? defaultBindings(for: .buttonB) : ButtonGestureBindings(),
            "buttonC": enableCompanionButtons ? defaultBindings(for: .buttonC) : ButtonGestureBindings(),
            "wheel": defaultBindings(for: .wheel)
        ]

        let primaryButton = ScepterHardwareButton.from(triggerKeyCode: triggerKeyCode)
        let primaryKey = primaryButton.configKey
        var primaryBindings = result[primaryKey] ?? ButtonGestureBindings()
        primaryBindings.longPress = swapHoldAndTapActions ? .mouthpiece : .voiceDictation
        primaryBindings.single = swapHoldAndTapActions ? .voiceDictation : .mouthpiece
        if primaryButton == .buttonA {
            primaryBindings.double = doubleTapAvoidanceEnabled ? .keyboardShortcut(.commandA) : .none
        }
        result[primaryKey] = primaryBindings
        return result
    }

    public func bindings(for button: ScepterHardwareButton) -> ButtonGestureBindings {
        buttonBindings[button.configKey] ?? Self.defaultBindings(for: button)
    }

    public mutating func setBindings(_ bindings: ButtonGestureBindings, for button: ScepterHardwareButton) {
        buttonBindings[button.configKey] = bindings
    }

    public func resolvedHardwareBindings() -> [ScepterHardwareButton: ButtonGestureBindings] {
        var map: [ScepterHardwareButton: ButtonGestureBindings] = [:]
        for btn in ScepterHardwareButton.allCases {
            map[btn] = bindings(for: btn)
        }
        return map
    }

    public var totalActiveBindingCount: Int {
        let btnCount = ScepterHardwareButton.allCases.reduce(0) { acc, btn in
            acc + bindings(for: btn).activeCount
        }
        return btnCount + (touchpadEnabled ? 1 : 0)
    }
}

public struct CredentialsConfig: Codable, Equatable, Sendable {
    public var volcengineAppKey: String
    public var volcengineAccessKey: String
    public var llmAPIKey: String
    public var backupLLMAPIKey: String
    public var llmAPIKeysByBaseURL: [String: String]
    public var dashscopeAPIKey: String
    public var localASRKey: String

    public init(
        volcengineAppKey: String = "",
        volcengineAccessKey: String = "",
        llmAPIKey: String = "",
        backupLLMAPIKey: String = "",
        llmAPIKeysByBaseURL: [String: String] = [:],
        dashscopeAPIKey: String = "",
        localASRKey: String = ""
    ) {
        self.volcengineAppKey = volcengineAppKey
        self.volcengineAccessKey = volcengineAccessKey
        self.llmAPIKey = llmAPIKey
        self.backupLLMAPIKey = backupLLMAPIKey
        self.llmAPIKeysByBaseURL = llmAPIKeysByBaseURL
        self.dashscopeAPIKey = dashscopeAPIKey
        self.localASRKey = localASRKey
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            volcengineAppKey: try values.decodeIfPresent(String.self, forKey: .volcengineAppKey) ?? "",
            volcengineAccessKey: try values.decodeIfPresent(String.self, forKey: .volcengineAccessKey) ?? "",
            llmAPIKey: try values.decodeIfPresent(String.self, forKey: .llmAPIKey) ?? "",
            backupLLMAPIKey: try values.decodeIfPresent(String.self, forKey: .backupLLMAPIKey) ?? "",
            dashscopeAPIKey: try values.decodeIfPresent(String.self, forKey: .dashscopeAPIKey) ?? "",
            localASRKey: try values.decodeIfPresent(String.self, forKey: .localASRKey) ?? ""
        )
        let saved = try values.decodeIfPresent([String: String].self, forKey: .llmAPIKeysByBaseURL) ?? [:]
        for (raw, value) in saved {
            let normalized = Self.normalizedBaseURLKey(raw)
            let key = normalized.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : normalized
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !trimmed.isEmpty else { continue }
            // Prefer a canonical entry if a legacy spelling maps to the same URL.
            if raw == key || llmAPIKeysByBaseURL[key] == nil {
                llmAPIKeysByBaseURL[key] = trimmed
            }
        }
    }

    public static func normalizedBaseURLKey(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URLComponents(string: trimmed),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              (1...65535).contains(url.port ?? 443) else { return "" }
        url.scheme = scheme
        url.host = host.lowercased()
        var path = url.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        url.percentEncodedPath = path
        return url.string ?? ""
    }

    public mutating func storeLLMAPIKey(_ apiKey: String, forBaseURL baseURL: String) {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = Self.normalizedBaseURLKey(baseURL)
        guard !key.isEmpty else { return }
        llmAPIKeysByBaseURL[key] = trimmed
    }

    public func storedLLMAPIKey(forBaseURL baseURL: String) -> String? {
        let key = Self.normalizedBaseURLKey(baseURL)
        guard !key.isEmpty, let value = llmAPIKeysByBaseURL[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    public mutating func archiveCurrentLLMKeys(config: AppConfig) {
        storeLLMAPIKey(llmAPIKey, forBaseURL: config.llmBaseURL)
        storeLLMAPIKey(backupLLMAPIKey, forBaseURL: config.backupLLMBaseURL)
    }
}

/// Manages local persistence for non-sensitive settings (`config.json`)
/// and sensitive API credentials (`credentials.json` with strict `0600` POSIX permissions)
/// under `~/Library/Application Support/OpenScepter/` to avoid repeated Keychain prompts
/// across ad-hoc local builds.
public final class ConfigStore: ObservableObject {
    @Published public var config: AppConfig
    @Published public var credentials: CredentialsConfig

    public let baseDirectory: URL
    public let whisPromptSupportDirectory: URL
    public var configFileURL: URL { baseDirectory.appendingPathComponent("config.json") }
    public var credentialsFileURL: URL { baseDirectory.appendingPathComponent("credentials.json") }

    private let fileManager: FileManager

    public init(
        baseDirectory: URL? = nil,
        whisPromptSupportDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.baseDirectory = appSupport.appendingPathComponent("OpenScepter", isDirectory: true)
        }
        self.whisPromptSupportDirectory = whisPromptSupportDirectory ?? VocabularyCorrector.defaultWhisPromptSupportDirectory

        self.config = AppConfig()
        self.credentials = CredentialsConfig()
        load()
    }

    public func load() {
        let decoder = JSONDecoder()
        var didMigrate = false
        let hadExistingConfigFile = fileManager.fileExists(atPath: configFileURL.path)

        if let data = try? Data(contentsOf: configFileURL),
           var decoded = try? decoder.decode(AppConfig.self, from: data) {
            if let rawJSON = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               ((rawJSON["didMigrateButtonCLongPressSkillPicker"] as? Bool) != true
                   || (rawJSON["didMigrateV140GlobalAndGentleSkill"] as? Bool) != true
                   || (rawJSON["didMigrateV142DeepSeekFlashModel"] as? Bool) != true
                   || (rawJSON["didMigrateV144NormalWheelNaturalDirection"] as? Bool) != true
                   || (rawJSON["didMigrateV147GlobalWordOrderPrompt"] as? Bool) != true
                   || rawJSON["keyboardTriggerKeyCode"] == nil) {
                didMigrate = true
            }
            // Smooth migration from v0.1/v0.2 legacy keyword to match real hardware "WhisPrompt Mic Stream".
            if decoded.preferredMicrophoneKeyword == "WhisPrompt Microphone" {
                decoded.preferredMicrophoneKeyword = "WhisPrompt"
                didMigrate = true
            }
            // Smooth migration from v0.7.0 wheel default (single=aiSessionSwitcher, double=windowSwitcher, longPress=none)
            // to v0.8.0 out-of-box default (single=windowSwitcher, double=none, longPress=aiSessionSwitcher).
            let legacyV070Wheel = ButtonGestureBindings(
                single: .aiSessionSwitcher,
                double: .windowSwitcher,
                longPress: .none
            )
            if decoded.bindings(for: .wheel) == legacyV070Wheel {
                decoded.setBindings(AppConfig.defaultBindings(for: .wheel), for: .wheel)
                didMigrate = true
            }
            self.config = decoded
        }

        if let data = try? Data(contentsOf: credentialsFileURL),
           let decoded = try? decoder.decode(CredentialsConfig.self, from: data) {
            self.credentials = decoded
            credentials.archiveCurrentLLMKeys(config: config)
            if credentials.llmAPIKeysByBaseURL != decoded.llmAPIKeysByBaseURL {
                try? writeCredentials(credentials)
            }
        }

        // Auto-import approved entries from official WhisPrompt personal vocabulary (read-only, deduplicated).
        let officialVocab = VocabularyCorrector.loadOfficialPersonalVocabulary(
            from: whisPromptSupportDirectory,
            fileManager: fileManager
        )
        if !officialVocab.isEmpty {
            let merged = VocabularyCorrector.mergeVocabulary(
                base: self.config.customVocabulary,
                extra: officialVocab
            )
            if merged != self.config.customVocabulary {
                self.config.customVocabulary = merged
                if hadExistingConfigFile {
                    didMigrate = true
                }
            }
        }

        // Auto-import official WhisPrompt skills.json once (read-only, lossless merge).
        if !self.config.didImportOfficialSkills {
            let officialSkillsURL = whisPromptSupportDirectory.appendingPathComponent("skills.json")
            if let imported = OfficialSkillsImporter.importSkills(
                from: officialSkillsURL,
                mergingInto: self.config.voiceSkills,
                existingGlobalRule: self.config.globalSkillExtraRule,
                fileManager: fileManager
            ) {
                self.config.voiceSkills = imported.skills
                if let rule = imported.globalRule,
                   !rule.isEmpty,
                   self.config.globalSkillExtraRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    self.config.globalSkillExtraRule = rule
                }
                self.config.didImportOfficialSkills = true
                if hadExistingConfigFile {
                    didMigrate = true
                }
            }
        }

        // Auto-activate Volcengine Doubao 2.0 when credentials are configured and user has not opted into Apple Native.
        if reconcileASRProviderWithCredentials() && hadExistingConfigFile {
            didMigrate = true
        }

        if didMigrate {
            saveSilently()
        }
    }

    /// Manually re-imports official WhisPrompt `skills.json` (read-only), merging custom prompts,
    /// app bindings, enabled states, and global extra rule, then persists to disk.
    @discardableResult
    public func reimportOfficialSkills(from customURL: URL? = nil) -> Int {
        let targetURL = customURL ?? whisPromptSupportDirectory.appendingPathComponent("skills.json")
        guard let imported = OfficialSkillsImporter.importSkills(
            from: targetURL,
            mergingInto: config.voiceSkills,
            existingGlobalRule: config.globalSkillExtraRule,
            fileManager: fileManager
        ) else {
            return 0
        }
        config.voiceSkills = imported.skills
        if let rule = imported.globalRule,
           !rule.isEmpty,
           config.globalSkillExtraRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            config.globalSkillExtraRule = rule
        }
        config.didImportOfficialSkills = true
        saveSilently()
        return imported.importedCount
    }

    @discardableResult
    public func reconcileASRProviderWithCredentials() -> Bool {
        let hasAppKey = !credentials.volcengineAppKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAccessKey = !credentials.volcengineAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hasAppKey && hasAccessKey && !config.preferAppleNativeASR && config.asrProvider == .appleNative {
            config.asrProvider = .volcengine
            return true
        }
        return false
    }

    public func save() throws {
        _ = reconcileASRProviderWithCredentials()
        let archived = try writeConfigAndCredentials(config, credentials)
        if credentials != archived { credentials = archived }
    }

    // Return the exact credentials to publish only after both writes succeed.
    func writeConfigAndCredentials(_ config: AppConfig, _ credentials: CredentialsConfig) throws -> CredentialsConfig {
        try ensureDirectoryExists()
        var archived = credentials
        archived.archiveCurrentLLMKeys(config: config)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        // A hard link keeps the previous settings available for rollback even on a full disk.
        let previous = baseDirectory.appendingPathComponent(".config.json.rollback.\(UUID().uuidString)")
        let hadConfig = fileManager.fileExists(atPath: configFileURL.path)
        if hadConfig && link(configFileURL.path, previous.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var keepPrevious = false
        defer { if hadConfig && !keepPrevious { try? fileManager.removeItem(at: previous) } }
        try encoder.encode(config).write(to: configFileURL, options: .atomic)
        do {
            try writeCredentials(archived)
            return archived
        } catch {
            if hadConfig {
                keepPrevious = true
                try atomicRename(previous, to: configFileURL)
            } else {
                try fileManager.removeItem(at: configFileURL)
            }
            throw error
        }
    }

    private func writeCredentials(_ value: CredentialsConfig) throws {
        if fileManager.fileExists(atPath: credentialsFileURL.path) {
            // Never overwrite unreadable credentials with defaults after a failed load.
            let data = try Data(contentsOf: credentialsFileURL)
            let existing = try JSONDecoder().decode(CredentialsConfig.self, from: data)
            if existing == value {
                try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credentialsFileURL.path)
                return
            }
        } else if value == CredentialsConfig() {
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try writeRestrictedFile(data: encoder.encode(value), to: credentialsFileURL)
    }

    public func saveSilently() {
        try? save()
    }

    public func update(_ transform: (inout AppConfig) -> Void) {
        var next = config
        transform(&next)
        config = next
        saveSilently()
    }

    private func ensureDirectoryExists() throws {
        if !fileManager.fileExists(atPath: baseDirectory.path) {
            try fileManager.createDirectory(
                at: baseDirectory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: NSNumber(value: Int16(0o700))]
            )
        }
    }

    private func writeRestrictedFile(data: Data, to url: URL) throws {
        // Set permissions before the atomic rename so a failure leaves the old file intact.
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: tempURL) }
        let created = fileManager.createFile(
            atPath: tempURL.path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]
        )
        guard created else {
            throw NSError(
                domain: "com.openscepter.config",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "无法写入凭证文件 \(url.path)"]
            )
        }
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: tempURL.path
        )
        try atomicRename(tempURL, to: url)
    }

    private func atomicRename(_ source: URL, to destination: URL) throws {
        guard rename(source.path, destination.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
