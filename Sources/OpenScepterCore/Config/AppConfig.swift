import Foundation

public enum ASRProviderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case volcengine = "volcengine"
    case appleNative = "apple_native"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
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

    public static let defaultModifySystemPrompt = """
    你是 OpenScepter 智能嘴替编辑器。用户选中或提供了一段原文 <source_text>，并给出了口述修改指令 <voice_instruction>。
    你必须严格遵守以下规则：
    1. 外科手术式精准修改：仅按 <voice_instruction> 修改要求改动的部分；未被指令提及的内容、英文代码标识符、函数名、变量名、文件路径、URL、数字与原有排版格式必须原样保留。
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

    /// Empty string or nil means auto-select ("WhisPrompt Microphone" priority -> system default).
    public var selectedMicrophoneUID: String?
    public var preferredMicrophoneKeyword: String

    // ASR settings
    public var asrProvider: ASRProviderType
    public var volcengineEndpoint: String
    public var volcengineResourceId: String
    public var appleSpeechLocale: String
    public var customVocabulary: [String]

    // LLM Mouthpiece settings
    public var llmBaseURL: String
    public var llmModel: String
    public var llmDisableThinking: Bool
    public var llmTemperature: Double
    public var prompts: MouthpiecePrompts

    // Focus bridge / Antigravity compatibility
    public var autoSelectAllEnabled: Bool
    public var autoSelectAllBundleIDs: [String]

    public init(
        isEnabled: Bool = true,
        triggerKeyCode: UInt16 = 64, // F17
        holdThresholdMs: Int = 240,
        doubleTapAvoidanceEnabled: Bool = true,
        doubleTapAvoidanceMs: Int = 180,
        swapHoldAndTapActions: Bool = false,
        enableCompanionButtons: Bool = true,
        touchpadEnabled: Bool = true,
        selectedMicrophoneUID: String? = nil,
        preferredMicrophoneKeyword: String = "WhisPrompt",
        asrProvider: ASRProviderType = .volcengine,
        volcengineEndpoint: String = "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
        volcengineResourceId: String = "volc.seedasr.sauc.duration",
        appleSpeechLocale: String = "zh-CN",
        customVocabulary: [String] = [],
        llmBaseURL: String = "https://api.deepseek.com",
        llmModel: String = "deepseek-chat",
        llmDisableThinking: Bool = true,
        llmTemperature: Double = 0.2,
        prompts: MouthpiecePrompts = MouthpiecePrompts(),
        autoSelectAllEnabled: Bool = true,
        autoSelectAllBundleIDs: [String] = ["com.google.antigravity"]
    ) {
        self.isEnabled = isEnabled
        self.triggerKeyCode = triggerKeyCode
        self.holdThresholdMs = holdThresholdMs
        self.doubleTapAvoidanceEnabled = doubleTapAvoidanceEnabled
        self.doubleTapAvoidanceMs = doubleTapAvoidanceMs
        self.swapHoldAndTapActions = swapHoldAndTapActions
        self.enableCompanionButtons = enableCompanionButtons
        self.touchpadEnabled = touchpadEnabled
        self.selectedMicrophoneUID = selectedMicrophoneUID
        self.preferredMicrophoneKeyword = preferredMicrophoneKeyword
        self.asrProvider = asrProvider
        self.volcengineEndpoint = volcengineEndpoint
        self.volcengineResourceId = volcengineResourceId
        self.appleSpeechLocale = appleSpeechLocale
        self.customVocabulary = customVocabulary
        self.llmBaseURL = llmBaseURL
        self.llmModel = llmModel
        self.llmDisableThinking = llmDisableThinking
        self.llmTemperature = llmTemperature
        self.prompts = prompts
        self.autoSelectAllEnabled = autoSelectAllEnabled
        self.autoSelectAllBundleIDs = autoSelectAllBundleIDs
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
        self.selectedMicrophoneUID = try c.decodeIfPresent(String.self, forKey: .selectedMicrophoneUID)
        self.preferredMicrophoneKeyword = try c.decodeIfPresent(String.self, forKey: .preferredMicrophoneKeyword) ?? d.preferredMicrophoneKeyword
        self.asrProvider = try c.decodeIfPresent(ASRProviderType.self, forKey: .asrProvider) ?? d.asrProvider
        self.volcengineEndpoint = try c.decodeIfPresent(String.self, forKey: .volcengineEndpoint) ?? d.volcengineEndpoint
        self.volcengineResourceId = try c.decodeIfPresent(String.self, forKey: .volcengineResourceId) ?? d.volcengineResourceId
        self.appleSpeechLocale = try c.decodeIfPresent(String.self, forKey: .appleSpeechLocale) ?? d.appleSpeechLocale
        self.customVocabulary = try c.decodeIfPresent([String].self, forKey: .customVocabulary) ?? d.customVocabulary
        self.llmBaseURL = try c.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? d.llmBaseURL
        self.llmModel = try c.decodeIfPresent(String.self, forKey: .llmModel) ?? d.llmModel
        self.llmDisableThinking = try c.decodeIfPresent(Bool.self, forKey: .llmDisableThinking) ?? d.llmDisableThinking
        self.llmTemperature = try c.decodeIfPresent(Double.self, forKey: .llmTemperature) ?? d.llmTemperature
        self.prompts = try c.decodeIfPresent(MouthpiecePrompts.self, forKey: .prompts) ?? d.prompts
        self.autoSelectAllEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoSelectAllEnabled) ?? d.autoSelectAllEnabled
        self.autoSelectAllBundleIDs = try c.decodeIfPresent([String].self, forKey: .autoSelectAllBundleIDs) ?? d.autoSelectAllBundleIDs
    }
}

public struct CredentialsConfig: Codable, Equatable, Sendable {
    public var volcengineAppKey: String
    public var volcengineAccessKey: String
    public var llmAPIKey: String

    public init(
        volcengineAppKey: String = "",
        volcengineAccessKey: String = "",
        llmAPIKey: String = ""
    ) {
        self.volcengineAppKey = volcengineAppKey
        self.volcengineAccessKey = volcengineAccessKey
        self.llmAPIKey = llmAPIKey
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
    public var configFileURL: URL { baseDirectory.appendingPathComponent("config.json") }
    public var credentialsFileURL: URL { baseDirectory.appendingPathComponent("credentials.json") }

    private let fileManager: FileManager

    public init(baseDirectory: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let baseDirectory {
            self.baseDirectory = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.baseDirectory = appSupport.appendingPathComponent("OpenScepter", isDirectory: true)
        }

        self.config = AppConfig()
        self.credentials = CredentialsConfig()
        load()
    }

    public func load() {
        let decoder = JSONDecoder()

        if let data = try? Data(contentsOf: configFileURL),
           var decoded = try? decoder.decode(AppConfig.self, from: data) {
            var didMigrate = false
            // Smooth migration from v0.1/v0.2 legacy keyword to match real hardware "WhisPrompt Mic Stream".
            if decoded.preferredMicrophoneKeyword == "WhisPrompt Microphone" {
                decoded.preferredMicrophoneKeyword = "WhisPrompt"
                didMigrate = true
            }
            // Smooth migration from v0.5 legacy deepseek-flash to DeepSeek-Chat (349ms non-thinking fast mode).
            if decoded.llmBaseURL.localizedCaseInsensitiveContains("deepseek.com")
                && decoded.llmModel.trimmingCharacters(in: .whitespacesAndNewlines) == "deepseek-flash" {
                decoded.llmModel = "deepseek-chat"
                didMigrate = true
            }
            self.config = decoded
            if didMigrate {
                saveSilently()
            }
        }

        if let data = try? Data(contentsOf: credentialsFileURL),
           let decoded = try? decoder.decode(CredentialsConfig.self, from: data) {
            self.credentials = decoded
        }
    }

    public func save() throws {
        try ensureDirectoryExists()

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

        let configData = try encoder.encode(config)
        try configData.write(to: configFileURL, options: [.atomic])

        let credData = try encoder.encode(credentials)
        try writeRestrictedFile(data: credData, to: credentialsFileURL)
    }

    public func saveSilently() {
        try? save()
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
        // Create or atomically replace, then enforce 0600 permissions.
        let tempURL = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).tmp.\(UUID().uuidString)")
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
        if fileManager.fileExists(atPath: url.path) {
            _ = try fileManager.replaceItemAt(url, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: url)
        }
        try fileManager.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: url.path
        )
    }
}
