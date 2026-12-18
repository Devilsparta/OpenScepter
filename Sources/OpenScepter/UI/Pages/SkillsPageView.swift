import Cocoa
import OpenScepterCore
import SwiftUI

struct SkillsPageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore

    @State private var selectedSkillID: String?
    @State private var runningApps: [(name: String, bundleID: String)] = []
    @State private var manualBundleIDInput: String = ""
    @State private var importFeedbackMessage: String?

    // Live Skill Playground state
    @State private var playgroundInput: String = ""
    @State private var playgroundOutput: String = ""
    @State private var playgroundLatencyMs: Int?
    @State private var playgroundError: String?
    @State private var isTestingSkill: Bool = false

    private static let quickPresetApps: [(name: String, bundleID: String)] = [
        ("D-Chat", "com.dichat.desktop"),
        ("微信", "com.tencent.xinWeChat"),
        ("飞书", "com.electron.lark"),
        ("Antigravity", "com.google.antigravity"),
        ("邮件", "com.apple.mail")
    ]

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
    }

    private var quickPickerLabel: String {
        guard coordinator.isKeyboardFirstMode else { return "长按 C" }
        return configStore.config.effectiveSkillQuickPickerShortcut(
            isHardwareConnected: coordinator.isWhisPromptHardwareConnected
        )?.displayString ?? "快捷键未设置"
    }

    private var isGlobalSkillSelected: Bool {
        selectedSkillID == nil || selectedSkillID == VoiceSkill.globalSkillID
    }

    private var selectedSkillIndex: Int? {
        guard let id = selectedSkillID, id != VoiceSkill.globalSkillID else {
            return nil
        }
        return configStore.config.voiceSkills.firstIndex { $0.id == id }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerBar
                .padding(.horizontal, 28)
                .padding(.top, 26)

            // Main 2-column Porcelain Layout (Left 250pt list + Right detail & playground)
            HStack(alignment: .top, spacing: 16) {
                leftSkillListColumn
                    .frame(width: 250)

                rightSkillDetailColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 24)
        }
        .onAppear {
            refreshRunningApps()
            ensureInitialSelection()
        }
        .onChange(of: selectedSkillID) { _, _ in
            resetPlaygroundForSelectedSkill()
        }
    }

    // MARK: - Top Header Bar

    private var headerBar: some View {
        HStack(alignment: .top, spacing: 14) {
            PageHeaderView(
                title: "场景技能",
                subtitle: "按目标应用自动触发的场景化语音润色滤镜，支持短句 0ms 免打扰直出与原版技能无缝迁移"
            )

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 6) {
                HStack(spacing: 8) {
                    // Global skills switch pill
                    HStack(spacing: 6) {
                        Text("总开关")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OSTheme.inkSecondary)
                        Toggle("", isOn: $configStore.config.skillsGlobalEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(OSTheme.brandOrange)
                            .onChange(of: configStore.config.skillsGlobalEnabled) { _, _ in
                                coordinator.saveConfiguration()
                            }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.white, in: Capsule())
                    .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))

                    Button("导入原版技能") {
                        reimportOfficialSkills()
                    }
                    .buttonStyle(CoralPillButtonStyle())

                    Button("+ 新建技能") {
                        createCustomSkill()
                    }
                    .buttonStyle(BrandOrangePillButtonStyle())
                }

                if let feedback = importFeedbackMessage {
                    Text(feedback)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .transition(.opacity)
                }
            }
        }
    }

    // MARK: - Left Column: Pinned Global Skill + Regular Skills List (250pt)

    private var leftSkillListColumn: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Text("默认全局兜底")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkMuted)
                        .padding(.horizontal, 8)
                        .padding(.top, 2)

                    globalSkillRowCard

                    Divider()
                        .overlay(OSTheme.cardBorder)
                        .padding(.vertical, 4)

                    Text("普通场景技能（App 绑定 / \(quickPickerLabel)）")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkMuted)
                        .padding(.horizontal, 8)

                    ForEach(configStore.config.voiceSkills.indices, id: \.self) { idx in
                        skillRowCard(index: idx)
                    }
                }
                .padding(2)
            }
        }
    }

    private var globalSkillRowCard: some View {
        let isSelected = isGlobalSkillSelected
        let isEnabled = configStore.config.globalSkillEnabled

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? OSTheme.brandOrange : (isEnabled ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg))
                    .frame(width: 32, height: 32)
                Image(systemName: "globe")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : (isEnabled ? OSTheme.brandOrange : OSTheme.inkSecondary))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("全局技能")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(OSTheme.inkPrimary)
                        .lineLimit(1)

                    Text("默认兜底")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(isEnabled ? OSTheme.statusGreenText : OSTheme.inkMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background((isEnabled ? OSTheme.statusGreenBg : OSTheme.cardSubtleBg), in: Capsule())
                }

                Text(isEnabled ? "所有应用默认生效" : "已关闭默认兜底")
                    .font(.system(size: 11))
                    .foregroundStyle(isEnabled ? OSTheme.inkSecondary : OSTheme.inkMuted)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Toggle("", isOn: $configStore.config.globalSkillEnabled)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(OSTheme.brandOrange)
                .onChange(of: configStore.config.globalSkillEnabled) { _, _ in
                    coordinator.saveConfiguration()
                }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isSelected ? OSTheme.brandOrangeSoftBg.opacity(0.90) : OSTheme.cardSubtleBg.opacity(0.45))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isSelected ? OSTheme.coralButtonBorder : OSTheme.cardBorder.opacity(0.6), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onTapGesture {
            selectedSkillID = VoiceSkill.globalSkillID
        }
    }

    private func skillRowCard(index: Int) -> some View {
        let skill = configStore.config.voiceSkills[index]
        let isSelected = (selectedSkillIndex == index)
        let activeApps = skill.boundApps.filter(\.isEnabled)
        let appSummary: String
        if activeApps.isEmpty {
            appSummary = "未绑定应用"
        } else if activeApps.count == 1 {
            appSummary = activeApps[0].name
        } else {
            appSummary = "\(activeApps[0].name) 等 \(activeApps.count) 个应用"
        }

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected ? OSTheme.brandOrange : (skill.isEnabled ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg))
                    .frame(width: 32, height: 32)
                Image(systemName: skill.iconName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : (skill.isEnabled ? OSTheme.brandOrange : OSTheme.inkSecondary))
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(skill.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                        .lineLimit(1)

                    if skill.importedFromOfficial {
                        Text("已导入原版")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    }
                }

                HStack(spacing: 5) {
                    Text(appSummary)
                        .font(.system(size: 11))
                        .foregroundStyle(activeApps.isEmpty ? OSTheme.inkMuted : OSTheme.inkSecondary)
                        .lineLimit(1)

                    if skill.includeInQuickSwitch {
                        Text("C键快切")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkSecondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(OSTheme.cardSubtleBg, in: Capsule())
                            .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 0.7))
                    }
                }
            }

            Spacer(minLength: 4)

            Toggle("", isOn: Binding(
                get: { configStore.config.voiceSkills[index].isEnabled },
                set: { newVal in
                    configStore.config.voiceSkills[index].isEnabled = newVal
                    coordinator.saveConfiguration()
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.mini)
            .tint(OSTheme.brandOrange)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(isSelected ? OSTheme.brandOrangeSoftBg.opacity(0.85) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(isSelected ? OSTheme.coralButtonBorder : Color.clear, lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .onTapGesture {
            selectedSkillID = skill.id
        }
    }

    // MARK: - Right Column: Global Skill / Selected Skill Editor + Live Playground

    @ViewBuilder
    private var rightSkillDetailColumn: some View {
        if isGlobalSkillSelected {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    globalSkillIdentityCard
                    globalExtraRuleCard
                    globalShortUtteranceCard
                    globalPromptEditorCard
                    liveSkillPlaygroundCard(skill: VoiceSkill.makeGlobalSkill(from: configStore.config))
                }
                .padding(.bottom, 8)
            }
        } else if let idx = selectedSkillIndex, configStore.config.voiceSkills.indices.contains(idx) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    skillIdentityCard(index: idx)
                    boundAppsCard(index: idx)
                    shortUtteranceProtectionCard(index: idx)
                    promptEditorCard(index: idx)
                    liveSkillPlaygroundCard(skill: configStore.config.voiceSkills[idx])
                }
                .padding(.bottom, 8)
            }
        } else {
            PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 36) {
                VStack(spacing: 10) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 28))
                        .foregroundStyle(OSTheme.inkMuted)
                    Text("请选择或新建一个场景技能")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkSecondary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    // MARK: - Global Skill Dedicated 4 Cards

    private var globalSkillIdentityCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(OSTheme.brandOrangeSoftBg)
                            .frame(width: 38, height: 38)
                        Image(systemName: "globe")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrange)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            Text("🌐 全局技能（所有应用默认生效）")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(OSTheme.inkPrimary)
                        }
                        Text("保留聊天口吻，去口癖、整理改口，让口语倒装语序归位，纠正同音误听并执行句内口头指令")
                            .font(.system(size: 12))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 10) {
                        Toggle(configStore.config.globalSkillEnabled ? "已开启" : "已关闭", isOn: $configStore.config.globalSkillEnabled)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OSTheme.inkSecondary)
                            .tint(OSTheme.brandOrange)
                            .onChange(of: configStore.config.globalSkillEnabled) { _, _ in
                                coordinator.saveConfiguration()
                            }

                        Button("恢复默认模板") {
                            configStore.config.globalSkillSystemPrompt = VoiceSkill.defaultGlobalSkillSystemPrompt
                            configStore.config.globalSkillBypassShortUtterances = true
                            configStore.config.globalSkillMinCharacterCount = 5
                            coordinator.saveConfiguration()
                        }
                        .buttonStyle(CoralPillButtonStyle())
                    }
                }

                // 4-tier priority strip
                HStack(spacing: 6) {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("生效优先级：")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkSecondary)
                    Text("\(quickPickerLabel) 临时预选  ›  当前应用专属技能  ›  🌐 全局技能  ›  原话直出")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(OSTheme.warmHintBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(OSTheme.coralButtonBorder.opacity(0.8), lineWidth: 0.9)
                )
            }
        }
    }

    private static let quickGlobalRulePresets: [(label: String, rule: String)] = [
        ("+ 中英文间加空格", "中文与英文单词或数字之间保留一个半角空格。"),
        ("+ 数字统一用阿拉伯数字", "时间、金额、数量等统一优先使用阿拉伯数字表示。"),
        ("+ 去除多余语气词", "精简句中多余的语气助词，使表达更简洁利落。")
    ]

    private var globalExtraRuleCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "slider.horizontal.3")
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("我的全局常驻处理规则")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Text("同时作用于全局技能与全部普通场景技能")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkMuted)
                }

                TextEditor(text: $configStore.config.globalSkillExtraRule)
                    .font(.system(size: 12.5))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 68, maxHeight: 104)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(OSTheme.cardSubtleBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                    )
                    .onChange(of: configStore.config.globalSkillExtraRule) { _, _ in
                        coordinator.saveConfiguration()
                    }

                HStack(spacing: 8) {
                    Text("快捷追加：")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)

                    ForEach(Self.quickGlobalRulePresets, id: \.label) { preset in
                        Button(preset.label) {
                            let existing = configStore.config.globalSkillExtraRule.trimmingCharacters(in: .whitespacesAndNewlines)
                            if existing.contains(preset.rule) { return }
                            configStore.config.globalSkillExtraRule = existing.isEmpty
                                ? preset.rule
                                : existing + "\n" + preset.rule
                            coordinator.saveConfiguration()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 0.8))
                    }
                }
            }
        }
    }

    private var globalShortUtteranceCard: some View {
        let bypassEnabled = configStore.config.globalSkillBypassShortUtterances
        return PorcelainCard(
            background: bypassEnabled ? OSTheme.warmHintBg : .white,
            borderColor: bypassEnabled ? OSTheme.coralButtonBorder.opacity(0.85) : OSTheme.cardBorder,
            padding: 18
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.shield.fill")
                                .foregroundStyle(OSTheme.brandOrange)
                            Text("极短句智能免打扰阈值（0ms）")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                        }
                        Text("极短干净短语（如“好的/收到”）0ms 直出跳过；含口癖/改口词（如“嗯好的”“三点不对四点”）仍会触发整理。关闭此开关则每句话不论长短均走全局技能。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }

                    Spacer()

                    Toggle("", isOn: $configStore.config.globalSkillBypassShortUtterances)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(OSTheme.brandOrange)
                        .onChange(of: configStore.config.globalSkillBypassShortUtterances) { _, _ in
                            coordinator.saveConfiguration()
                        }
                }

                if bypassEnabled {
                    HStack(spacing: 12) {
                        Text("极短直出阈值")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OSTheme.inkSecondary)

                        Slider(
                            value: Binding(
                                get: { Double(min(20, max(2, configStore.config.globalSkillMinCharacterCount))) },
                                set: {
                                    configStore.config.globalSkillMinCharacterCount = Int($0.rounded())
                                    coordinator.saveConfiguration()
                                }
                            ),
                            in: 2...20,
                            step: 1
                        )
                        .tint(OSTheme.brandOrange)

                        Stepper(
                            value: Binding(
                                get: { configStore.config.globalSkillMinCharacterCount },
                                set: {
                                    configStore.config.globalSkillMinCharacterCount = min(20, max(2, $0))
                                    coordinator.saveConfiguration()
                                }
                            ),
                            in: 2...20
                        ) {
                            Text("\(configStore.config.globalSkillMinCharacterCount) 字")
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OSTheme.brandOrangeDeep)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private var globalPromptEditorCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "text.alignleft")
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("全局技能核心 Prompt")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Text("自动保存 · 运行时自动附加防问答护栏、个人热词与常驻规则")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkMuted)
                }

                TextEditor(text: $configStore.config.globalSkillSystemPrompt)
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .frame(minHeight: 150, maxHeight: 200)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(OSTheme.cardSubtleBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                    )
                    .onChange(of: configStore.config.globalSkillSystemPrompt) { _, _ in
                        coordinator.saveConfiguration()
                    }
            }
        }
    }

    // 1. Identity & Status Card
    private func skillIdentityCard(index: Int) -> some View {
        let skill = configStore.config.voiceSkills[index]
        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(OSTheme.brandOrangeSoftBg)
                            .frame(width: 38, height: 38)
                        Image(systemName: skill.iconName)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrange)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            TextField("技能名称", text: Binding(
                                get: { configStore.config.voiceSkills[index].name },
                                set: {
                                    configStore.config.voiceSkills[index].name = $0
                                    coordinator.saveConfiguration()
                                }
                            ))
                            .textFieldStyle(.plain)
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(OSTheme.inkPrimary)

                            if skill.importedFromOfficial {
                                Text("已导入原版自定义规则")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(OSTheme.brandOrangeDeep)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                                    .overlay(Capsule().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 0.8))
                            }
                        }

                        TextField("一句话说明适用场景", text: Binding(
                            get: { configStore.config.voiceSkills[index].subtitle },
                            set: {
                                configStore.config.voiceSkills[index].subtitle = $0
                                coordinator.saveConfiguration()
                            }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(OSTheme.inkSecondary)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 10) {
                        Toggle(skill.isEnabled ? "已启用" : "未启用", isOn: Binding(
                            get: { configStore.config.voiceSkills[index].isEnabled },
                            set: {
                                configStore.config.voiceSkills[index].isEnabled = $0
                                coordinator.saveConfiguration()
                            }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .tint(OSTheme.brandOrange)

                        if let presetID = skill.presetID,
                           let defaultTemplate = VoiceSkill.defaultPreset(for: presetID) {
                            Button("恢复默认模板") {
                                configStore.config.voiceSkills[index].name = defaultTemplate.name
                                configStore.config.voiceSkills[index].subtitle = defaultTemplate.subtitle
                                configStore.config.voiceSkills[index].systemPrompt = defaultTemplate.systemPrompt
                                configStore.config.voiceSkills[index].bypassShortUtterances = defaultTemplate.bypassShortUtterances
                                configStore.config.voiceSkills[index].minCharacterCountForRewrite = defaultTemplate.minCharacterCountForRewrite
                                configStore.config.voiceSkills[index].importedFromOfficial = false
                                coordinator.saveConfiguration()
                            }
                            .buttonStyle(CoralPillButtonStyle())
                        } else {
                            Button("删除技能") {
                                deleteSkill(at: index)
                            }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.08), in: Capsule())
                        }
                    }
                }

                Divider().overlay(OSTheme.cardBorder)

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(OSTheme.brandOrange)
                            Text("加入技能快捷预选（\(quickPickerLabel)）")
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                        }
                        Text(coordinator.isKeyboardFirstMode
                             ? "在「按键绑定」设置预选快捷键。反复按快捷键切换技能，再用 \(coordinator.triggerLabel) 语音直输。"
                             : "长按 C 唤出预选胶囊，单击 C 切换技能，用按键 A 语音直输。平时单击 C 仍为退格。")
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { configStore.config.voiceSkills[index].includeInQuickSwitch },
                        set: {
                            configStore.config.voiceSkills[index].includeInQuickSwitch = $0
                            coordinator.saveConfiguration()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(OSTheme.brandOrange)
                }
            }
        }
    }

    // 2. Per-App Bindings Card
    private func boundAppsCard(index: Int) -> some View {
        let skill = configStore.config.voiceSkills[index]
        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("绑定生效应用（Per-App 精准挂载）")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("仅当前台目标应用命中下方已启用的 Bundle ID 时，语音直输才自动挂载此技能；不影响其他日常编程应用 0ms 极速直输。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    Spacer()
                }

                if skill.boundApps.isEmpty {
                    Text("尚未绑定任何应用，点击下方常用应用或运行中应用即可快速挂载。")
                        .font(.system(size: 12))
                        .foregroundStyle(OSTheme.inkMuted)
                        .padding(.vertical, 2)
                } else {
                    FlowPillWrap(items: skill.boundApps) { boundApp in
                        HStack(spacing: 6) {
                            Button {
                                toggleBoundApp(boundApp.bundleIdentifier, inSkillAt: index)
                            } label: {
                                Circle()
                                    .fill(boundApp.isEnabled ? OSTheme.statusGreenText : OSTheme.inkMuted.opacity(0.45))
                                    .frame(width: 7.5, height: 7.5)
                            }
                            .buttonStyle(.plain)
                            .help(boundApp.isEnabled ? "点击暂时停用该应用绑定" : "点击启用该应用绑定")

                            Text(boundApp.name)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(boundApp.isEnabled ? OSTheme.brandOrangeDeep : OSTheme.inkMuted)

                            Text("(\(boundApp.bundleIdentifier))")
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(OSTheme.inkSecondary)

                            Button {
                                removeBoundApp(boundApp.bundleIdentifier, fromSkillAt: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(OSTheme.brandOrange.opacity(0.75))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            (boundApp.isEnabled ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                boundApp.isEnabled ? OSTheme.coralButtonBorder : OSTheme.cardBorder,
                                lineWidth: 1
                            )
                        )
                    }
                }

                // Quick preset app chips
                HStack(spacing: 6) {
                    Text("常用应用：")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkMuted)
                    ForEach(Self.quickPresetApps, id: \.bundleID) { preset in
                        let alreadyBound = skill.boundApps.contains {
                            $0.bundleIdentifier.caseInsensitiveCompare(preset.bundleID) == .orderedSame
                        }
                        Button {
                            addBoundApp(bundleID: preset.bundleID, name: preset.name, toSkillAt: index)
                        } label: {
                            Text(alreadyBound ? "✓ \(preset.name)" : "+ \(preset.name)")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(alreadyBound ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
                                .padding(.horizontal, 8.5)
                                .padding(.vertical, 3.5)
                                .background(
                                    (alreadyBound ? OSTheme.statusGreenBg : OSTheme.brandOrangeSoftBg),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }

                // Running apps menu + Manual Bundle ID input
                HStack(spacing: 10) {
                    Menu {
                        ForEach(runningApps, id: \.bundleID) { app in
                            Button {
                                addBoundApp(bundleID: app.bundleID, name: app.name, toSkillAt: index)
                            } label: {
                                let exists = skill.boundApps.contains {
                                    $0.bundleIdentifier.caseInsensitiveCompare(app.bundleID) == .orderedSame
                                }
                                Text("\(exists ? "✓ " : "")\(app.name)  (\(app.bundleID))")
                            }
                        }
                        if runningApps.isEmpty {
                            Text("未检测到其他运行中的应用")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "plus.app.fill")
                                .foregroundStyle(OSTheme.brandOrange)
                            Text("从当前运行应用添加")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(OSTheme.cardSubtleBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    PorcelainTextField("或手动输入 Bundle ID，如 com.dichat.desktop", text: $manualBundleIDInput, isMonospaced: true)
                        .onSubmit {
                            addManualBoundApp(toSkillAt: index)
                        }

                    Button("添加") {
                        addManualBoundApp(toSkillAt: index)
                    }
                    .buttonStyle(CoralPillButtonStyle())
                    .disabled(manualBundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // 3. Short-Utterance 0ms Bypass Protection Card
    private func shortUtteranceProtectionCard(index: Int) -> some View {
        let skill = configStore.config.voiceSkills[index]
        return PorcelainCard(
            background: skill.bypassShortUtterances ? OSTheme.warmHintBg : .white,
            borderColor: skill.bypassShortUtterances ? OSTheme.coralButtonBorder.opacity(0.85) : OSTheme.cardBorder,
            padding: 18
        ) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.shield.fill")
                                .foregroundStyle(OSTheme.brandOrange)
                            Text("短句免打扰直出保护（0ms）")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                        }
                        Text("少于 \(skill.minCharacterCountForRewrite) 字的日常短句（如“好的收到”）跳过大模型 0ms 直接上屏，避免过度润色。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }

                    Spacer()

                    Toggle("", isOn: Binding(
                        get: { configStore.config.voiceSkills[index].bypassShortUtterances },
                        set: {
                            configStore.config.voiceSkills[index].bypassShortUtterances = $0
                            coordinator.saveConfiguration()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .tint(OSTheme.brandOrange)
                }

                if skill.bypassShortUtterances {
                    HStack(spacing: 12) {
                        Text("直出阈值字数")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OSTheme.inkSecondary)

                        Slider(
                            value: Binding(
                                get: { Double(configStore.config.voiceSkills[index].minCharacterCountForRewrite) },
                                set: {
                                    configStore.config.voiceSkills[index].minCharacterCountForRewrite = Int($0.rounded())
                                    coordinator.saveConfiguration()
                                }
                            ),
                            in: 5...30,
                            step: 1
                        )
                        .tint(OSTheme.brandOrange)

                        Stepper(
                            value: Binding(
                                get: { configStore.config.voiceSkills[index].minCharacterCountForRewrite },
                                set: {
                                    configStore.config.voiceSkills[index].minCharacterCountForRewrite = min(30, max(5, $0))
                                    coordinator.saveConfiguration()
                                }
                            ),
                            in: 5...30
                        ) {
                            Text("\(skill.minCharacterCountForRewrite) 字")
                                .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                                .foregroundStyle(OSTheme.brandOrangeDeep)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    // 4. System Prompt Editor Card
    private func promptEditorCard(index: Int) -> some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: "text.alignleft")
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("技能指令 Prompt")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Text("自动保存 · 运行时自动附加防问答护栏与个人热词")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkMuted)
                }

                TextEditor(text: Binding(
                    get: { configStore.config.voiceSkills[index].systemPrompt },
                    set: {
                        configStore.config.voiceSkills[index].systemPrompt = $0
                        coordinator.saveConfiguration()
                    }
                ))
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(OSTheme.inkPrimary)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(minHeight: 136, maxHeight: 180)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(OSTheme.cardSubtleBg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                )

                // Optional Global Extra Rule (also surfaces imported official global.rule)
                HStack(spacing: 10) {
                    Text("全局附加规则")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 82, alignment: .leading)
                    PorcelainTextField("可选：对全部技能生效的全局偏好（如“中文与英文之间保留空格”）", text: $configStore.config.globalSkillExtraRule)
                        .onChange(of: configStore.config.globalSkillExtraRule) { _, _ in
                            coordinator.saveConfiguration()
                        }
                }
            }
        }
    }

    // 5. Live Skill Playground Card (shared by Global Skill & regular VoiceSkills)
    private func liveSkillPlaygroundCard(skill: VoiceSkill) -> some View {
        let trimmedInput = playgroundInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let wouldBypassInRealDictation = !trimmedInput.isEmpty
            && !SkillMatcher.shouldTriggerRewrite(skill: skill, transcript: trimmedInput)

        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("内置技能试炼场（Live Skill Playground）")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    if let ms = playgroundLatencyMs {
                        Text("\(ms)ms")
                            .font(.system(size: 11.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(OSTheme.statusGreenText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(OSTheme.statusGreenBg, in: Capsule())
                    }
                }

                HStack(spacing: 10) {
                    PorcelainTextField("输入一句口语原话，实测当前技能润色效果…", text: $playgroundInput)
                        .onSubmit {
                            runSkillPlayground(skill: skill)
                        }

                    Button {
                        runSkillPlayground(skill: skill)
                    } label: {
                        HStack(spacing: 6) {
                            if isTestingSkill {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 11))
                            }
                            Text(isTestingSkill ? "润色中…" : "测试润色效果")
                        }
                    }
                    .buttonStyle(BrandOrangePillButtonStyle())
                    .disabled(isTestingSkill || trimmedInput.isEmpty)
                }

                if wouldBypassInRealDictation {
                    Text("提示：该测试句仅 \(trimmedInput.count) 字（低于阈值 \(skill.minCharacterCountForRewrite) 字），真实语音直输将 0ms 免打扰直出；此处仍可强制测试 Prompt 效果。")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                }

                if let errorMsg = playgroundError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Color.red)
                        Text(errorMsg)
                            .font(.system(size: 12))
                            .foregroundStyle(Color.red)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }

                if !playgroundOutput.isEmpty {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("口述原话（\(trimmedInput.count) 字）")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(OSTheme.inkMuted)
                            Text(trimmedInput)
                                .font(.system(size: 12.5))
                                .foregroundStyle(OSTheme.inkSecondary)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(skill.isGlobalSkill ? "🌐" : "⚡") \(skill.name) 输出（\(playgroundOutput.count) 字）")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(OSTheme.brandOrangeDeep)
                            Text(playgroundOutput)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(OSTheme.inkPrimary)
                                .textSelection(.enabled)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(OSTheme.brandOrangeSoftBg.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    // MARK: - Actions

    private func ensureInitialSelection() {
        if selectedSkillID == nil {
            selectedSkillID = VoiceSkill.globalSkillID
        }
        resetPlaygroundForSelectedSkill()
    }

    private func resetPlaygroundForSelectedSkill() {
        let skill: VoiceSkill
        if isGlobalSkillSelected {
            skill = VoiceSkill.makeGlobalSkill(from: configStore.config)
        } else if let idx = selectedSkillIndex, configStore.config.voiceSkills.indices.contains(idx) {
            skill = configStore.config.voiceSkills[idx]
        } else {
            return
        }
        playgroundInput = VoiceSkill.sampleTestUtterance(for: skill)
        playgroundOutput = ""
        playgroundLatencyMs = nil
        playgroundError = nil
    }

    private func reimportOfficialSkills() {
        let count = configStore.reimportOfficialSkills()
        withAnimation(.easeInOut(duration: 0.2)) {
            if count > 0 {
                importFeedbackMessage = "已无损导入 \(count) 项原版 WhisPrompt 技能配置"
            } else {
                importFeedbackMessage = "未检测到原版 skills.json 或无可用技能条目"
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) {
            withAnimation {
                importFeedbackMessage = nil
            }
        }
    }

    private func createCustomSkill() {
        let newSkill = VoiceSkill(
            name: "自定义技能",
            subtitle: "按目标应用自动触发的自定义语音润色规则",
            iconName: "wand.and.stars",
            systemPrompt: "请将用户的口述原话整理为清晰、简洁、自然得体的书面表达，保留所有专有名词与核心事实。",
            isEnabled: true,
            boundApps: [],
            bypassShortUtterances: true,
            minCharacterCountForRewrite: 10
        )
        configStore.config.voiceSkills.append(newSkill)
        coordinator.saveConfiguration()
        selectedSkillID = newSkill.id
    }

    private func deleteSkill(at index: Int) {
        guard configStore.config.voiceSkills.indices.contains(index) else { return }
        configStore.config.voiceSkills.remove(at: index)
        coordinator.saveConfiguration()
        selectedSkillID = configStore.config.voiceSkills.first?.id ?? VoiceSkill.globalSkillID
    }

    private func addBoundApp(bundleID: String, name: String, toSkillAt index: Int) {
        let cleanID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty, configStore.config.voiceSkills.indices.contains(index) else { return }
        if let existingIdx = configStore.config.voiceSkills[index].boundApps.firstIndex(where: {
            $0.bundleIdentifier.caseInsensitiveCompare(cleanID) == .orderedSame
        }) {
            configStore.config.voiceSkills[index].boundApps[existingIdx].isEnabled = true
        } else {
            configStore.config.voiceSkills[index].boundApps.append(
                SkillBoundApp(bundleIdentifier: cleanID, name: name.isEmpty ? cleanID : name, isEnabled: true)
            )
        }
        coordinator.saveConfiguration()
    }

    private func addManualBoundApp(toSkillAt index: Int) {
        let cleanID = manualBundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanID.isEmpty else { return }
        let matchedName = Self.quickPresetApps.first(where: { $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame })?.name
            ?? runningApps.first(where: { $0.bundleID.caseInsensitiveCompare(cleanID) == .orderedSame })?.name
            ?? cleanID.split(separator: ".").last.map(String.init)
            ?? cleanID
        addBoundApp(bundleID: cleanID, name: matchedName, toSkillAt: index)
        manualBundleIDInput = ""
    }

    private func toggleBoundApp(_ bundleID: String, inSkillAt index: Int) {
        guard configStore.config.voiceSkills.indices.contains(index),
              let appIdx = configStore.config.voiceSkills[index].boundApps.firstIndex(where: {
                  $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame
              }) else { return }
        configStore.config.voiceSkills[index].boundApps[appIdx].isEnabled.toggle()
        coordinator.saveConfiguration()
    }

    private func removeBoundApp(_ bundleID: String, fromSkillAt index: Int) {
        guard configStore.config.voiceSkills.indices.contains(index) else { return }
        configStore.config.voiceSkills[index].boundApps.removeAll {
            $0.bundleIdentifier.caseInsensitiveCompare(bundleID) == .orderedSame
        }
        coordinator.saveConfiguration()
    }

    private func refreshRunningApps() {
        let myBundle = Bundle.main.bundleIdentifier
        let apps = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> (String, String)? in
                guard let bid = app.bundleIdentifier, !bid.isEmpty, bid != myBundle else { return nil }
                return (app.localizedName ?? bid, bid)
            }
        var seen = Set<String>()
        var unique: [(name: String, bundleID: String)] = []
        for item in apps where seen.insert(item.1).inserted {
            unique.append((item.0, item.1))
        }
        unique.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        runningApps = unique
    }

    private func runSkillPlayground(skill: VoiceSkill) {
        let input = playgroundInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }

        coordinator.saveConfiguration()
        isTestingSkill = true
        playgroundError = nil
        playgroundOutput = ""
        playgroundLatencyMs = nil

        let cfg = configStore.config
        let creds = configStore.credentials
        let llmConfig = MouthpieceConfiguration(
            baseURL: cfg.llmBaseURL,
            apiKey: creds.llmAPIKey,
            model: cfg.llmModel,
            disableThinking: cfg.llmDisableThinking,
            temperature: cfg.llmTemperature,
            prompts: cfg.prompts
        )
        let targetApp = skill.boundApps.first(where: \.isEnabled)
        let start = CFAbsoluteTimeGetCurrent()

        Task {
            do {
                let service = SkillRewriteService(configuration: llmConfig)
                let finalResult = try await service.streamApply(
                    skill: skill,
                    transcript: input,
                    appName: targetApp?.name ?? "试炼场",
                    bundleID: targetApp?.bundleIdentifier ?? "com.openscepter.playground",
                    customVocabulary: VocabularyCorrector.hotwords(from: cfg.customVocabulary),
                    globalExtraRule: cfg.globalSkillExtraRule
                ) { partial in
                    Task { @MainActor in
                        self.playgroundOutput = partial
                    }
                }
                let elapsed = Int((CFAbsoluteTimeGetCurrent() - start) * 1000)
                await MainActor.run {
                    self.playgroundOutput = finalResult
                    self.playgroundLatencyMs = elapsed
                    self.isTestingSkill = false
                }
            } catch {
                await MainActor.run {
                    self.playgroundError = error.localizedDescription
                    self.isTestingSkill = false
                }
            }
        }
    }
}
