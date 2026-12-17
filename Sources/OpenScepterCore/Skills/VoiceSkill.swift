import Foundation

public struct SkillBoundApp: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var name: String
    public var isEnabled: Bool

    public var id: String { bundleIdentifier.lowercased() }

    public init(
        bundleIdentifier: String,
        name: String,
        isEnabled: Bool = true
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.isEnabled = isEnabled
    }
}

public struct VoiceSkill: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var presetID: String?
    public var name: String
    public var subtitle: String
    public var iconName: String
    public var systemPrompt: String
    public var isEnabled: Bool
    public var boundApps: [SkillBoundApp]
    public var bypassShortUtterances: Bool
    public var minCharacterCountForRewrite: Int
    public var importedFromOfficial: Bool
    public var includeInQuickSwitch: Bool

    public init(
        id: String = UUID().uuidString,
        presetID: String? = nil,
        name: String,
        subtitle: String = "",
        iconName: String = "wand.and.stars",
        systemPrompt: String,
        isEnabled: Bool = false,
        boundApps: [SkillBoundApp] = [],
        bypassShortUtterances: Bool = true,
        minCharacterCountForRewrite: Int = 10,
        importedFromOfficial: Bool = false,
        includeInQuickSwitch: Bool = true
    ) {
        self.id = id
        self.presetID = presetID
        self.name = name
        self.subtitle = subtitle
        self.iconName = iconName
        self.systemPrompt = systemPrompt
        self.isEnabled = isEnabled
        self.boundApps = boundApps
        self.bypassShortUtterances = bypassShortUtterances
        self.minCharacterCountForRewrite = max(2, minCharacterCountForRewrite)
        self.importedFromOfficial = importedFromOfficial
        self.includeInQuickSwitch = includeInQuickSwitch
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.presetID = try c.decodeIfPresent(String.self, forKey: .presetID)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? "自定义技能"
        self.subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle) ?? ""
        self.iconName = try c.decodeIfPresent(String.self, forKey: .iconName) ?? "wand.and.stars"
        self.systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        self.boundApps = try c.decodeIfPresent([SkillBoundApp].self, forKey: .boundApps) ?? []
        let defaultBypass = (self.presetID != "translate")
        self.bypassShortUtterances = try c.decodeIfPresent(Bool.self, forKey: .bypassShortUtterances) ?? defaultBypass
        self.minCharacterCountForRewrite = max(2, try c.decodeIfPresent(Int.self, forKey: .minCharacterCountForRewrite) ?? 10)
        self.importedFromOfficial = try c.decodeIfPresent(Bool.self, forKey: .importedFromOfficial) ?? false
        self.includeInQuickSwitch = try c.decodeIfPresent(Bool.self, forKey: .includeInQuickSwitch) ?? true
    }

    // MARK: - Built-in 7 High-Quality Presets

    public static let defaultPresets: [VoiceSkill] = [
        VoiceSkill(
            id: "workmsg",
            presetID: "workmsg",
            name: "职场即时消息",
            subtitle: "去口癖、转直接对话、严守时间承诺、去情绪化攻击",
            iconName: "bubble.left.and.bubble.right",
            systemPrompt: """
            你是职场即时消息整理器。将用户的口语转写整理为清晰、自然、可直接发送的职场即时消息：
            1. 删去“嗯、啊、那个、就是说”等口头禅与口吃重复，保留真实意图与核心事实。
            2. 若用户以第三人称转述（如“跟他说下午三点评审”），自动转换为直接面对接收者的自然对话语气。
            3. 严守时间节点、数字指标与承诺力度（绝不擅自把“尽量明天给”改成“一定明天给”，也不随意弱化明确承诺）。
            4. 温和去除情绪化、吐槽或攻击性措辞，保留客观事实与明确诉求，做到不卑不亢、专业得体。
            5. 若包含多项独立事项或待办，使用简洁的 1. 2. 编号分点列出；单件事则保持简短自然段，不要画蛇添足加套话。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        ),
        VoiceSkill(
            id: "translate",
            presetID: "translate",
            name: "口述直译英文",
            subtitle: "中译英地道专业直出，原话为英文则润色为母语表达",
            iconName: "globe",
            systemPrompt: """
            你是专业双语口述翻译器。
            1. 若用户口述为中文或中英夹杂，将其自然、地道、准确地直译为专业简洁的英文。
            2. 若用户原话本身已经是英文，则在保留原意和所有专有名词的前提下，润色为更地道、流畅的母语级英文表达。
            3. 保留代码标识符、产品名、技术术语与数字原样，只输出最终译文，不要附带中文解释或双语对照。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: false,
            minCharacterCountForRewrite: 10
        ),
        VoiceSkill(
            id: "aiprompt",
            presetID: "aiprompt",
            name: "AI 提示词整理",
            subtitle: "将口语碎碎念梳理为背景 / 目标 / 约束清晰的 Prompt",
            iconName: "sparkles",
            systemPrompt: """
            你是 AI Prompt 结构化整理器。将用户的口述想法整理为清晰、高信息密度、可直接提交给大模型的 Prompt：
            1. 去除冗余口水话，按逻辑梳理为“背景 / 目标 / 约束条件 / 期望输出”等清晰结构（仅保留口述中真正提到的维度，绝不凭空编造需求）。
            2. 完整保留所有专有名词、产品名、参数与示例细节。
            3. 保持简洁克制、指令明确，直接输出可供发送的最终 Prompt 文本。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        ),
        VoiceSkill(
            id: "aicoding",
            presetID: "aicoding",
            name: "AI 编程指令",
            subtitle: "严格保留技术术语、文件名与标识符，整理为工程修改指令",
            iconName: "terminal",
            systemPrompt: """
            你是 AI 编程工程指令整理器。将开发者的口述需求整理为精准、可直接发给 AI Coding Agent 的工程指令：
            1. 绝对完整保留所有技术术语、文件名、路径、函数名、类名、变量名、命令与错误日志片段，优先使用词库中的准确拼写。
            2. 将零散的口语描述整理为清晰的修改目标、边界条件与验证要求；多项改动用简洁分点列出。
            3. 禁止擅自脑补未提及的技术方案，直接输出精炼可执行的工程指令纯文本。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        ),
        VoiceSkill(
            id: "report",
            presetID: "report",
            name: "汇报与周报",
            subtitle: "提炼结论先行 + 分点进展、风险与下一步计划",
            iconName: "briefcase",
            systemPrompt: """
            你是工作汇报与周报整理器。将用户的口述进展整理为结构清晰、结论先行的书面汇报：
            1. 先用一句简明的话交代核心结论或当前总体状态。
            2. 将具体事项提炼为分点条目（如已完成进展、阻塞/风险、下一步计划），保留所有真实数据与时间节点。
            3. 措辞简洁专业、客观准确，避免官僚套话和虚词，直接输出正文。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        ),
        VoiceSkill(
            id: "email",
            presetID: "email",
            name: "得体邮件",
            subtitle: "整理为结构完整、语气得体的商务 / 工作邮件正文",
            iconName: "envelope",
            systemPrompt: """
            你是商务与工作邮件整理器。将用户的口述内容整理为结构清晰、礼貌得体的邮件正文：
            1. 去除口语冗余与重复，清晰分段呈现背景说明、核心诉求与期望反馈时间。
            2. 严守原话中的时间、数字与事实承诺，不夸大也不遗漏。
            3. 语气自然专业、简洁克制，直接输出可直接粘贴发送的邮件正文。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        ),
        VoiceSkill(
            id: "note",
            presetID: "note",
            name: "结构化笔记",
            subtitle: "提炼核心要点清单与可执行行动项",
            iconName: "note.text",
            systemPrompt: """
            你是结构化笔记整理器。将用户的口述记录提炼为条理清晰、方便回看的笔记：
            1. 删除口癖和重复停顿，保留关键观点、决策结论、事实细节与待办事项。
            2. 使用清晰的分点清单组织内容；若包含明确行动项，单独以简洁清单列出。
            3. 忠于原意、信息无损，直接输出整洁的纯文本笔记。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        )
    ]

    public static func defaultPreset(for presetID: String) -> VoiceSkill? {
        defaultPresets.first { $0.presetID?.caseInsensitiveCompare(presetID) == .orderedSame }
    }

    public static func sampleTestUtterance(for skill: VoiceSkill) -> String {
        switch skill.presetID {
        case "workmsg":
            return "嗯那个你跟他说一下，就是今天下午三点半的评审会我可能会晚到十分钟，还有那个接口文档他写得太乱了让他顺便整理一下再发我"
        case "translate":
            return "麻烦今天下班前把最新的版本部署到测试环境，顺便把回归测试结果同步在群里。"
        case "aiprompt":
            return "我想让你帮我写一个周报总结工具，就是把每天提交的 git log 抓出来然后按模块汇总成三段，语气不要太浮夸，重点突出线上问题修复"
        case "aicoding":
            return "帮我改一下 VocabularyCorrector.swift，把那个大小写归一化的逻辑检查一下，别把 subagent 里面的 agent 误替换了，改完顺便跑一下 swift test"
        case "report":
            return "本周主要完成了语音词库自动记忆和场景技能引擎，单元测试全部通过了，目前有个小风险是测试环境 DeepSeek 限流，下周打算优化一下本地缓存"
        case "email":
            return "您好，关于下周二的方案评审会，我们这边已经把初版架构图和排期表准备好了，烦请您抽空先过目一下，如果有调整建议随时回复我"
        case "note":
            return "刚才开会定了三件事，第一是周五前封版，第二是让客户端同学查一下内存泄漏，第三是下周一上午十点拉齐发布清单"
        default:
            return "嗯那个就是说，今天下午三点半我们需要把 OpenScepter 新版本的核心改动过一遍，然后把文档和测试用例都补齐。"
        }
    }
}
