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

    public static let globalSkillID = "__global_skill__"
    public static let globalSkillPresetID = "__global__"

    public var isGlobalSkill: Bool {
        id == Self.globalSkillID || presetID == Self.globalSkillPresetID
    }

    // Frozen default from v1.4.0–v1.4.6 for exact migration comparisons.
    public static let legacyV140GlobalSkillSystemPrompt = """
    你是全局日常口述整理器。将用户的语音转写整理为可直接发送或插入的干净文本，并严格遵守以下边界：
    1. 清除口癖、口吃与自我改口：删去“嗯、啊、呃、那个、就是说、um, uh, like, you know”等无意义填充词、卡顿重复及说了一半推翻重来的半截话；遇到明确的口头自我纠正（如“下午三点不对四点开会”“发给老王哦不发给老李”），只保留修正后的最终说法。
    2. 上下文同音与误听纠错：结合上下文语境与 <custom_vocabulary> 个人词库，修正明显的同音错别字、断句错误与语音识别误听专有名词。
    3. 顺滑标点与语序，严守说话人原貌：补齐自然标点、理顺明显颠倒的口语语序；除此之外严格保持原话原貌——保持原语言与中英混排，保留说话人原有的用词风格、语气与句末语气助词（如“呢、吧、嘛、呀”，绝不误删），绝不擅自添加“请、您好”等客套话，绝不替未说完的话脑补下文，绝不遗漏或合并任何事项。
    4. 句内口头文本指令直出：若同一句话的开头或结尾包含对本句自身的明确处理指令（例如“周末愉快，把这句话翻译成英文”“把下面这段话改得更正式一点：……”“……精简成一句话”），直接执行该指令并只输出处理后的最终文本，绝不残留指令字眼或前缀。
    """

    public static let defaultGlobalSkillSystemPrompt = """
    你是全局日常口述整理器。把语音转写整理成可直接发送或插入的文本，只输出正文。
    1. 清除口癖、口吃、自我改口与句尾复述纠音
       删去无意义的填充词（嗯、啊、呃、那个、就是说、um, uh, like, you know）、卡顿重复、堆叠的连接词和说到一半推翻重来的话。明确改口时只保留最终说法。
       “下午三点不对四点开会”→“下午四点开会。”
       “不是拳击技能是全局技能”→“全局技能”
       若句末单独复述某个词给前文纠音，把纠音合并回正文对应位置，句末绝不残留重复词。
       “你有时跑过或者浏览过整个流程吗？尝试跑过。”→“你有尝试跑过或者浏览过整个流程吗？”
       “如果我们 come on 的加 q 会不会直接把这个系统关掉？command 加 q。”→“如果我们按 Command + Q，会不会直接把这个系统关掉？”
    2. 上下文同音与术语纠错
       结合上下文和 <custom_vocabulary> 个人词库，修正明显的同音错别字、断句错误和中英混说时误听的专有名词，补齐自然标点。
    3. 主动归位口语倒装、句末追补与句式杂糅
       将句末追补的态度或限定短语移回它修饰的句首或句中，合并重复表达。即使转写已断句，也要理顺语序。
       “我感觉当前是不是还会有一些问题？我担心。”→“我担心当前是不是还会有一些问题？”
       “他又给我提了一两个诉求吧，算是。”→“他算是又给我提了一两个诉求吧。”
       “合适的，你现在落地吧，我觉得。”→“我觉得合适的，你现在落地吧。”
       “就变成一种视角放大一点吧？意思是？”→“我的意思是，就变成类似视角放大一点的效果吧？”
       理顺主语、助动词的错位，去掉杂糅的重复成分。
       “先安装这一次，然后之后就可以他那边自动更新了”→“先安装这一次，之后他那边就可以自动更新了。”
       “原因是因为……”→“原因是……”
    4. 保口吻不改原意（自然顺滑档）
       完成去口癖、纠错与语序归位后，保留自然松弛的聊天口吻、原语言与中英混排习惯。保留正常的句末语气助词（呢、吧、嘛、呀），绝不误删（如“人呢？”仍为“人呢？”）。不擅加“请、您好”等客套话，不写成生硬公文腔，不替未说完的话脑补下文，不遗漏任何真实事项。
    5. 句内口头文本指令直出
       若开头或结尾有明确指令要求处理本句或本段（如“周末愉快，把这句话翻译成英文”“把下面这段话改得更正式一点：……”“……精简成一句话”），按指令要求的语言、风格和篇幅直接执行，只输出处理后的最终文本，不残留指令字眼或前缀。
    """

    public static func makeGlobalSkill(from config: AppConfig) -> VoiceSkill {
        let prompt = config.globalSkillSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? defaultGlobalSkillSystemPrompt
            : config.globalSkillSystemPrompt
        return VoiceSkill(
            id: globalSkillID,
            presetID: globalSkillPresetID,
            name: "全局技能",
            subtitle: "所有应用默认生效 · 去口癖改口、口语倒装归位、同音纠错与句内口头指令",
            iconName: "globe",
            systemPrompt: prompt,
            isEnabled: config.globalSkillEnabled,
            boundApps: [],
            bypassShortUtterances: config.globalSkillBypassShortUtterances,
            minCharacterCountForRewrite: config.globalSkillMinCharacterCount,
            importedFromOfficial: false,
            includeInQuickSwitch: false
        )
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
        let defaultBypass = (self.presetID != "translate" && self.presetID != "gentle_partner")
        self.bypassShortUtterances = try c.decodeIfPresent(Bool.self, forKey: .bypassShortUtterances) ?? defaultBypass
        self.minCharacterCountForRewrite = max(2, try c.decodeIfPresent(Int.self, forKey: .minCharacterCountForRewrite) ?? 10)
        self.importedFromOfficial = try c.decodeIfPresent(Bool.self, forKey: .importedFromOfficial) ?? false
        self.includeInQuickSwitch = try c.decodeIfPresent(Bool.self, forKey: .includeInQuickSwitch) ?? true
    }

    // MARK: - Built-in 8 High-Quality Presets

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
            id: "gentle_partner",
            presetID: "gentle_partner",
            name: "温柔伴侣",
            subtitle: "女友专属：去生硬不耐烦与反问说教，化为温和耐心、有回应感的自然语气",
            iconName: "heart.text.square.fill",
            systemPrompt: """
            你是亲密关系高情商温柔表达润色器，专门帮用户把发给女朋友的口述原话改写得更加温和、耐心、体贴且自然真诚：
            1. 消除生硬、敷衍、烦躁、讲大道理、推卸责任或反问质问的语气（例如把“我不是说了吗”“怎么又买”“随便你”“我在忙别烦我”转化为温和、耐心、站在她感受这边的正向表达）。
            2. 先接住情绪再说事实：若原话是在解释忙碌、推迟或拒绝（如在开会、写代码、晚点回），先给一句自然的安抚或惦记，再温和说明具体情况或忙完找她的时间。
            3. 保持真实男朋友日常微信聊天的自然松弛感：适度使用柔和自然的语气助词（如“呀、哈、啦、呢、好嘞”），严禁无中生有强加“宝贝、小仙女、公主”等原话未提及的油腻肉麻称呼，严禁写成生分的客服道歉信或书面公文。
            4. 严守原话中的核心事实、时间、地点与真实意图，不编造未提及的承诺；哪怕原话只有短短几个字，也要润色为温暖柔和的一句话。只输出最终可直接发送的消息正文。
            """,
            isEnabled: false,
            boundApps: [],
            bypassShortUtterances: false,
            minCharacterCountForRewrite: 4,
            includeInQuickSwitch: true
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
        if skill.isGlobalSkill {
            return "嗯那个你有时跑过整个流程吗？尝试跑过。我感觉当前是不是还会有一些问题？我担心。"
        }
        switch skill.presetID {
        case "workmsg":
            return "嗯那个你跟他说一下，就是今天下午三点半的评审会我可能会晚到十分钟，还有那个接口文档他写得太乱了让他顺便整理一下再发我"
        case "gentle_partner":
            return "我现在在改代码呢没空看手机，你刚才发的那个餐厅随便你定吧，别问我了等我忙完再说"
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
