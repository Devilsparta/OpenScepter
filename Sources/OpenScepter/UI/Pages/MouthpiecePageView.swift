import Cocoa
import OpenScepterCore
import SwiftUI

struct MouthpiecePageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore

    @State private var isPromptExpanded = false
    @State private var selectedPromptTab = 0
    @State private var customBundleIDInput = ""
    @State private var runningApps: [(name: String, bundleID: String)] = []

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeaderView(
                    title: "智能嘴替",
                    subtitle: "为听写技能与智能嘴替配置两条云端路径"
                )

                CloudCard(coordinator: coordinator, store: configStore, backup: false)
                CloudCard(coordinator: coordinator, store: configStore, backup: true)
                autoSelectAllWhitelistCard
                promptCustomizationCard
            }
            .padding(28)
        }
        .onAppear {
            refreshRunningApps()
        }
    }

    // MARK: - 2. Auto-Select-All Whitelist Card (Antigravity + Running Apps Picker)

    private var autoSelectAllWhitelistCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("无选区时自动读取全文")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("适用于 Electron、Chromium 和下方添加的应用。复制草稿后收起全选高亮并恢复剪贴板。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: $configStore.config.autoSelectAllEnabled)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(OSTheme.brandOrange)
                        .onChange(of: configStore.config.autoSelectAllEnabled) { _, _ in
                            coordinator.saveConfiguration()
                        }
                }

                // Current whitelist pills
                FlowPillWrap(items: configStore.config.autoSelectAllBundleIDs) { bundleID in
                    HStack(spacing: 6) {
                        Text(displayName(for: bundleID))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                        Text("(\(bundleID))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(OSTheme.inkSecondary)
                        Button {
                            removeBundleID(bundleID)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(OSTheme.brandOrange.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    .overlay(Capsule().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1))
                }

                // One-click add from running macOS apps + manual input
                HStack(spacing: 10) {
                    Menu {
                        ForEach(runningApps, id: \.bundleID) { app in
                            Button {
                                addBundleID(app.bundleID)
                            } label: {
                                let alreadyAdded = configStore.config.autoSelectAllBundleIDs.contains(app.bundleID)
                                Text("\(alreadyAdded ? "✓ " : "")\(app.name)  (\(app.bundleID))")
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

                    PorcelainTextField("或手动输入 Bundle ID，如 com.microsoft.VSCode", text: $customBundleIDInput, isMonospaced: true)

                    Button("添加") {
                        addBundleID(customBundleIDInput)
                        customBundleIDInput = ""
                    }
                    .buttonStyle(CoralPillButtonStyle())
                    .disabled(customBundleIDInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    // MARK: - 3. Collapsible Dual-Mode System Prompt Customization

    private var promptCustomizationCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isPromptExpanded.toggle()
                    }
                } label: {
                    HStack {
                        Image(systemName: "doc.text.magnifyingglass")
                            .foregroundStyle(OSTheme.brandOrange)
                        Text("嘴替双模式 System Prompt 定制")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Spacer()
                        Text(isPromptExpanded ? "收起" : "展开精调")
                            .font(.system(size: 12))
                            .foregroundStyle(OSTheme.inkSecondary)
                        Image(systemName: isPromptExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isPromptExpanded {
                    Divider().overlay(OSTheme.cardBorder)

                    HStack(spacing: 8) {
                        promptModePill(index: 0, title: "有原文修改 Prompt (Modify)")
                        promptModePill(index: 1, title: "空框生成 Prompt (Generate)")
                        Spacer()
                        Button("恢复默认精调模板") {
                            if selectedPromptTab == 0 {
                                configStore.config.prompts.modifySystemPrompt = MouthpiecePrompts.defaultModifySystemPrompt
                            } else {
                                configStore.config.prompts.generateSystemPrompt = MouthpiecePrompts.defaultGenerateSystemPrompt
                            }
                            coordinator.saveConfiguration()
                        }
                        .buttonStyle(CoralPillButtonStyle())
                    }

                    TextEditor(
                        text: selectedPromptTab == 0
                            ? $configStore.config.prompts.modifySystemPrompt
                            : $configStore.config.prompts.generateSystemPrompt
                    )
                    .font(.system(size: 12.5, design: .monospaced))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(height: 170)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(OSTheme.cardSubtleBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                    )
                    .onChange(of: configStore.config.prompts) { _, _ in
                        coordinator.saveConfiguration()
                    }
                }
            }
        }
    }

    private func promptModePill(index: Int, title: String) -> some View {
        let active = selectedPromptTab == index
        return Button(title) {
            selectedPromptTab = index
        }
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: active ? .semibold : .medium))
        .foregroundStyle(active ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule().fill(active ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
        )
        .overlay(
            Capsule().strokeBorder(active ? OSTheme.brandOrange : OSTheme.cardBorder, lineWidth: 1)
        )
    }

    private func displayName(for bundleID: String) -> String {
        if bundleID == "com.google.antigravity" { return "Antigravity" }
        if let app = runningApps.first(where: { $0.bundleID == bundleID }) {
            return app.name
        }
        return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
    }

    private func addBundleID(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !configStore.config.autoSelectAllBundleIDs.contains(trimmed) else { return }
        configStore.config.autoSelectAllBundleIDs.append(trimmed)
        coordinator.saveConfiguration()
    }

    private func removeBundleID(_ id: String) {
        configStore.config.autoSelectAllBundleIDs.removeAll { $0 == id }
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

}

private struct CloudCard: View {
    let coordinator: AppCoordinator
    @ObservedObject var store: ConfigStore
    let backup: Bool
    @State private var testing = false
    @State private var result: (message: String, success: Bool)?
    @State private var savedKeys: [String: String] = [:]

    private var url: Binding<String> { backup ? $store.config.backupLLMBaseURL : $store.config.llmBaseURL }
    private var model: Binding<String> { backup ? $store.config.backupLLMModel : $store.config.llmModel }
    private var key: Binding<String> { backup ? $store.credentials.backupLLMAPIKey : $store.credentials.llmAPIKey }
    private var thinking: Binding<Bool> { backup ? $store.config.backupLLMDisableThinking : $store.config.llmDisableThinking }
    private var backupReady: Bool {
        store.config.backupLLMEnabled && MouthpieceConfiguration(
            config: store.config, credentials: store.credentials, backup: true
        ).isReady
    }
    private var preset: LLMProviderPreset {
        LLMProviderPreset.all.first { $0.baseURL == url.wrappedValue } ?? .custom
    }

    var body: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: backup ? "arrow.triangle.branch" : "sparkles")
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(OSTheme.mouthpieceGradient, in: RoundedRectangle(cornerRadius: 9))
                    Text(backup ? "备用云端 · 热备第二条路" : "主云端")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    if backup {
                        breakerBadge
                        Toggle("启用", isOn: $store.config.backupLLMEnabled)
                            .onChange(of: store.config.backupLLMEnabled) { coordinator.saveConfiguration() }
                    }
                }
                if backup {
                    Text("主云端超时或连接失败时，本轮自动切换。连续失败两次后，接下来 5 分钟直接走备用云端。")
                        .foregroundStyle(OSTheme.inkSecondary)
                }
                FlowPillWrap(items: LLMProviderPreset.all) { item in
                    chip(item == .alibaba && backup ? "阿里云百炼（首选）" : item.name, active: item == preset) {
                        guard item != preset else { return }
                        // Don't send the old provider's credential to a different endpoint.
                        savedKeys[url.wrappedValue] = key.wrappedValue
                        key.wrappedValue = savedKeys[item.baseURL] ?? ""
                        url.wrappedValue = item.baseURL
                        model.wrappedValue = item.model
                        thinking.wrappedValue = item.disableThinking
                        result = nil
                    }
                }
                labeledRow("Base URL") {
                    PorcelainTextField("OpenAI 兼容接口地址", text: url, isMonospaced: true)
                }
                labeledRow("模型名称") {
                    PorcelainTextField("模型 ID", text: model, isMonospaced: true)
                }
                if preset == .alibaba {
                    FlowPillWrap(items: preset.recommendedModels) { name in
                        chip(name, active: name == model.wrappedValue) { model.wrappedValue = name }
                    }
                }
                labeledRow("API Key") { RevealableSecretField("填写独立的 API Key", text: key) }
                if backup && preset == .alibaba && key.wrappedValue.isEmpty && !store.credentials.dashscopeAPIKey.isEmpty {
                    Button("填入已保存的百炼语音 Key") {
                        key.wrappedValue = store.credentials.dashscopeAPIKey
                        coordinator.saveConfiguration()
                    }.buttonStyle(CoralPillButtonStyle())
                }
                Toggle("关闭思考模式（自动适配平台）", isOn: thinking)
                    .onChange(of: thinking.wrappedValue) { coordinator.saveConfiguration() }
                if !backup { primaryOptions }
                Divider().overlay(OSTheme.cardBorder)
                HStack(spacing: 12) {
                    Button(testing ? "正在测速…" : backup ? "测试备用连接" : "测试主云端连接", action: test)
                        .buttonStyle(BrandOrangePillButtonStyle())
                        .disabled(testing)
                    if let result {
                        Text(result.message)
                            .foregroundStyle(result.success ? OSTheme.statusGreenText : Color.red)
                            .lineLimit(3).help(result.message)
                    }
                    Spacer()
                    Button("保存配置") { coordinator.saveConfiguration() }.buttonStyle(CoralPillButtonStyle())
                }
            }
            .toggleStyle(.switch)
            .tint(OSTheme.brandOrange)
            .font(.system(size: 12.5, weight: .medium))
            .onChange(of: MouthpieceConfiguration(config: store.config, credentials: store.credentials, backup: backup)) {
                result = nil
            }
        }
    }

    @ViewBuilder private var primaryOptions: some View {
        labeledRow("主云端超时") {
            Slider(value: $store.config.llmPrimaryTimeoutSeconds, in: 2...30, step: 1)
            Text("\(Int(min(30, max(2, store.config.llmPrimaryTimeoutSeconds)))) 秒").monospacedDigit()
            if !backupReady { Text("当前 12 秒").foregroundStyle(OSTheme.inkSecondary) }
        }
        Text("热备就绪后按设定时间切换（默认 6 秒）。单云端与备用请求均为 12 秒。")
            .foregroundStyle(OSTheme.inkSecondary)
        Toggle("按键时预热当前云端连接（不消耗 Token）", isOn: $store.config.llmPrewarmEnabled)
            .onChange(of: store.config.llmPrewarmEnabled) { coordinator.saveConfiguration() }
        labeledRow("Temperature") {
            Slider(value: $store.config.llmTemperature, in: 0...1, step: 0.05)
            Text(String(format: "%.2f", store.config.llmTemperature)).monospacedDigit()
        }
    }

    private var breakerBadge: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            HStack {
                if !store.config.backupLLMEnabled {
                    Text("未启用")
                } else if !backupReady {
                    Text("待配置")
                } else {
                    switch coordinator.llmBreaker.state {
                    case .closed: Text("热备就绪")
                    case .halfOpen: Text("主云端探测中")
                    case .open(let until):
                        let seconds = Int(ceil(until.timeIntervalSince(timeline.date)))
                        Text(seconds > 0 ? "主云端冷却 \(seconds) 秒" : "待探测主云端")
                        Button("重置") { coordinator.llmBreaker.reset() }.buttonStyle(.link)
                    }
                }
            }
            .font(.caption).foregroundStyle(OSTheme.brandOrangeDeep)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(OSTheme.brandOrangeSoftBg, in: Capsule())
        }
    }

    private func chip(_ text: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(text).font(.system(size: 12, weight: .medium))
                .foregroundStyle(active ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(active ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: Capsule())
                .overlay(Capsule().strokeBorder(active ? OSTheme.coralButtonBorder : OSTheme.cardBorder))
        }.buttonStyle(.plain)
    }

    private func test() {
        coordinator.saveConfiguration()
        testing = true
        result = nil
        let config = MouthpieceConfiguration(config: store.config, credentials: store.credentials, backup: backup)
        let service = backup ? MouthpieceService(configuration: config) : MouthpieceService(router: coordinator.llmRouter)
        Task { @MainActor in
            defer { testing = false }
            do {
                let response = try await service.testConnection()
                guard config == MouthpieceConfiguration(config: store.config, credentials: store.credentials, backup: backup) else { return }
                result = ("\(response.model) · \(response.latencyMs) ms", true)
            } catch {
                result = (error.localizedDescription, false)
            }
        }
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
                .frame(width: 94, alignment: .leading)
            content()
        }
    }
}

/// Simple wrapping layout for pill chips (macOS 14+ Layout protocol).
struct FlowPillWrap<Item: Hashable, Content: View>: View {
    let items: [Item]
    let content: (Item) -> Content

    init(items: [Item], @ViewBuilder content: @escaping (Item) -> Content) {
        self.items = items
        self.content = content
    }

    var body: some View {
        WrappingHStackLayout(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(items, id: \.self) { item in
                content(item)
            }
        }
    }
}

struct WrappingHStackLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 600
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > maxWidth && x > 0 {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX && x > bounds.minX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
