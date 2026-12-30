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

                DualCloudCard(coordinator: coordinator, store: configStore)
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

private struct DualCloudCard: View {
    let coordinator: AppCoordinator
    @ObservedObject var store: ConfigStore

    private enum Route: String, CaseIterable {
        case primary = "主云端"
        case backup = "备用云端"
    }

    @State private var route = Route.primary
    @State private var advanced = false
    @State private var savedKeys: [Route: [String: String]] = [:]
    @State private var testing: Set<Route> = []
    @State private var results: [Route: (message: String, success: Bool)] = [:]

    private func configuration(_ path: Route) -> MouthpieceConfiguration {
        .init(config: store.config, credentials: store.credentials, backup: path == .backup)
    }

    private func ready(_ path: Route) -> Bool {
        (path == .primary || store.config.backupLLMEnabled) && configuration(path).isReady
    }

    private func provider(_ path: Route) -> LLMProviderPreset {
        let base = configuration(path).baseURL
        return LLMProviderPreset.all.first { $0.baseURL == base } ?? .custom
    }

    private var preset: LLMProviderPreset { provider(route) }
    private var model: Binding<String> {
        route == .backup ? $store.config.backupLLMModel : $store.config.llmModel
    }
    private var thinking: Binding<Bool> {
        route == .backup ? $store.config.backupLLMDisableThinking : $store.config.llmDisableThinking
    }
    private var hasBackupKey: Bool {
        !store.credentials.backupLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private var key: Binding<String> {
        if route == .primary { return $store.credentials.llmAPIKey }
        return Binding(get: { store.credentials.backupLLMAPIKey }, set: { value in
            store.credentials.backupLLMAPIKey = value
            if hasBackupKey { store.config.backupLLMEnabled = true }
        })
    }

    // Scope cached keys by both route and exact URL, including hand-edited endpoints.
    private var url: Binding<String> {
        let base = route == .backup ? $store.config.backupLLMBaseURL : $store.config.llmBaseURL
        return Binding(get: { base.wrappedValue }, set: { value in
            let previous = base.wrappedValue
            guard previous != value else { return }
            if !previous.isEmpty { savedKeys[route, default: [:]][previous] = key.wrappedValue }
            key.wrappedValue = ""
            base.wrappedValue = value
            key.wrappedValue = savedKeys[route]?[value] ?? ""
        })
    }

    var body: some View {
        PorcelainCard(padding: 20) {
            VStack(alignment: .leading, spacing: 16) {
                header
                segments
                form.id(route)
                thinkingRow
                advancedOptions
                Divider().overlay(OSTheme.cardBorder)
                footer
            }
        }
        .onChange(of: configuration(.primary)) { results[.primary] = nil }
        .onChange(of: configuration(.backup)) { results[.backup] = nil }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.white)
                .frame(width: 30, height: 30)
                .background(OSTheme.mouthpieceGradient, in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 2) {
                Text("云端润色引擎")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)
                Text("主路优先，超时自动秒切备路，全挂时原样上屏")
                    .font(.system(size: 11.5))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
            Spacer()
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                routeStatus(at: timeline.date)
            }
        }
    }

    @ViewBuilder private func routeStatus(at date: Date) -> some View {
        if !ready(.primary) {
            status(ready(.backup) ? "主路待配置 · 备路接管中" : "主路待配置")
        } else if !ready(.backup) {
            status(hasBackupKey ? "单云端 · 请检查备路配置" : "单云端 · 填备路 Key 自动开启热备")
        } else {
            switch coordinator.llmBreaker.state {
            case .closed:
                status("双路热备就绪", text: OSTheme.statusGreenText,
                       background: OSTheme.statusGreenBg, border: OSTheme.statusGreenBorder)
            case .halfOpen:
                status("主路探测中")
            case .open(let until):
                let seconds = Int(ceil(until.timeIntervalSince(date)))
                status(seconds > 0 ? "主路冷却 \(seconds)s · 备路接管中" : "等待下次主路探测",
                       text: OSTheme.brandOrangeDeep, background: OSTheme.brandOrangeSoftBg,
                       border: OSTheme.coralButtonBorder, reset: true)
            }
        }
    }

    private func status(_ title: String, text: Color = OSTheme.inkSecondary,
                        background: Color = OSTheme.cardSubtleBg, border: Color = OSTheme.cardBorder,
                        reset: Bool = false) -> some View {
        HStack(spacing: 6) {
            Circle().frame(width: 6, height: 6)
            Text(title).monospacedDigit()
            if reset {
                Button("重置") { coordinator.llmBreaker.reset() }
                    .buttonStyle(.plain).fontWeight(.semibold)
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(text)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(background, in: Capsule())
        .overlay(Capsule().strokeBorder(border))
    }

    private var segments: some View {
        HStack(spacing: 4) {
            ForEach(Route.allCases, id: \.self) { path in
                let active = path == route
                let available = ready(path)
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) { route = path }
                } label: {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(available ? OSTheme.statusGreenText : path == .backup ? OSTheme.auraOrange : OSTheme.inkMuted)
                            .frame(width: 6, height: 6)
                        Text("\(path.rawValue) · \(provider(path).name)")
                        if path == .backup && available {
                            Text("热备")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(OSTheme.statusGreenText)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(OSTheme.statusGreenBg, in: Capsule())
                        }
                    }
                    .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? OSTheme.inkPrimary : OSTheme.inkSecondary)
                    .frame(maxWidth: .infinity, minHeight: 30)
                    .background(active ? Color.white : Color.clear, in: Capsule())
                    .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 4, y: 1)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .padding(4)
        .background(OSTheme.windowBg, in: Capsule())
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                ForEach(LLMProviderPreset.all, id: \.self) { item in
                    let recommend = item == .alibaba && route == .backup && item != preset
                    chip(recommend ? "阿里云百炼（推荐）" : item.name, active: item == preset) {
                        guard item != preset else { return }
                        url.wrappedValue = item.baseURL
                        model.wrappedValue = item.model
                        thinking.wrappedValue = item.disableThinking
                    }
                }
            }
            labeledRow("Base URL") {
                PorcelainTextField("OpenAI 兼容接口地址", text: url, isMonospaced: true)
            }
            VStack(alignment: .leading, spacing: 7) {
                labeledRow("模型名称") {
                    PorcelainTextField("模型 ID", text: model, isMonospaced: true)
                }
                if preset == .alibaba {
                    HStack(spacing: 6) {
                        ForEach(preset.recommendedModels, id: \.self) { name in
                            chip(name, active: name == model.wrappedValue, compact: true) {
                                model.wrappedValue = name
                            }
                        }
                    }
                    .padding(.leading, 96)
                }
            }
            labeledRow("API Key") {
                RevealableSecretField("填写独立的 API Key", text: key).id(url.wrappedValue)
                if route == .backup {
                    if hasBackupKey {
                        chip("清空备用", active: false) {
                            savedKeys[.backup] = nil
                            key.wrappedValue = ""
                            coordinator.saveConfiguration()
                        }
                    } else if preset == .alibaba && !store.credentials.dashscopeAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("填入百炼语音 Key") {
                            key.wrappedValue = store.credentials.dashscopeAPIKey
                            save()
                        }
                        .buttonStyle(CoralPillButtonStyle())
                        .fixedSize()
                    }
                }
            }
        }
    }

    private func chip(_ title: String, active: Bool, compact: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: compact ? 11 : 12, weight: .medium))
                .foregroundStyle(active ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                .padding(.horizontal, compact ? 8 : 11).padding(.vertical, compact ? 4 : 6)
                .background(active ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: Capsule())
                .overlay(Capsule().strokeBorder(active ? OSTheme.coralButtonBorder : OSTheme.cardBorder))
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private var thinkingCaption: String {
        switch MouthpieceRequestBuilder.thinkingDisableStyle(
            baseURL: url.wrappedValue, model: model.wrappedValue, disableThinking: thinking.wrappedValue
        ) {
        case .enableThinkingFalse: return "自动发送 enable_thinking: false，跳过推理链实现低延迟改写"
        case .thinkingDisabledObject: return "自动发送 thinking: disabled，跳过推理链实现毫秒级改写"
        case .none: return thinking.wrappedValue ? "未知自定义网关默认不附加非标思考字段，避免 400 报错" : "沿用平台默认设置，不附加思考字段"
        }
    }

    private var thinkingRow: some View {
        let enabled = thinking.wrappedValue
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt.circle.fill").foregroundStyle(OSTheme.brandOrange)
                    Text("极速非思考直出（自动适配平台协议）")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                }
                Text(thinkingCaption)
                    .font(.system(size: 11.5))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
            Spacer()
            Toggle("", isOn: Binding(get: { thinking.wrappedValue }, set: { value in
                thinking.wrappedValue = value
                coordinator.saveConfiguration()
            }))
                .labelsHidden().toggleStyle(.switch).tint(OSTheme.brandOrange)
                .accessibilityLabel("极速非思考直出")
        }
        .padding(14)
        .background(enabled ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(enabled ? OSTheme.coralButtonBorder : OSTheme.cardBorder))
    }

    private var advancedOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) { advanced.toggle() }
            } label: {
                HStack {
                    Text("高级参数 · 超时、预热与温度")
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Image(systemName: advanced ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(OSTheme.inkSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if advanced {
                VStack(alignment: .leading, spacing: 12) {
                    labeledRow("主云端超时") {
                        Slider(value: $store.config.llmPrimaryTimeoutSeconds, in: 2...30, step: 1)
                        Text(String(format: "%.0f 秒", store.config.llmPrimaryTimeoutSeconds))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                    Text("双路热备时按设定时间切换（默认 6 秒）。单云端与备路请求均为 12 秒。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkSecondary)
                    HStack {
                        Text("按键时零成本预热连接（不消耗 Token）")
                        Spacer()
                        Toggle("", isOn: $store.config.llmPrewarmEnabled)
                            .labelsHidden().toggleStyle(.switch)
                            .accessibilityLabel("按键时预热连接")
                            .onChange(of: store.config.llmPrewarmEnabled) { coordinator.saveConfiguration() }
                    }
                    labeledRow("Temperature") {
                        Slider(value: $store.config.llmTemperature, in: 0...1, step: 0.05)
                        Text(String(format: "%.2f", store.config.llmTemperature))
                            .monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                .font(.system(size: 12.5))
                .foregroundStyle(OSTheme.inkPrimary)
                .tint(OSTheme.brandOrange)
                .padding(14)
                .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var footer: some View {
        let busy = testing.contains(route)
        return HStack(spacing: 12) {
            Button(action: test) {
                HStack(spacing: 7) {
                    if busy {
                        ProgressView().controlSize(.small).tint(.white)
                    } else {
                        Image(systemName: "paperplane.fill")
                    }
                    Text(busy ? "正在测速…" : route == .backup ? "测试备用连接" : "测试主云端连接")
                }
            }
            .buttonStyle(BrandOrangePillButtonStyle())
            .fixedSize()
            .disabled(busy)
            if let result = results[route] {
                HStack(spacing: 6) {
                    Image(systemName: result.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                    Text(result.message).lineLimit(1)
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(result.success ? OSTheme.statusGreenText : Color.red)
                .padding(.horizontal, 11).padding(.vertical, 5)
                .background(result.success ? OSTheme.statusGreenBg : Color.red.opacity(0.08), in: Capsule())
                .help(result.message)
            }
            Spacer()
            Button("保存配置", action: save).buttonStyle(CoralPillButtonStyle()).fixedSize()
        }
    }

    private func save() {
        if hasBackupKey { store.config.backupLLMEnabled = true }
        coordinator.saveConfiguration()
    }

    private func test() {
        save()
        let path = route
        let config = configuration(path)
        guard config.isReady else {
            results[path] = ("请检查地址、模型名称和 API Key", false)
            return
        }
        testing.insert(path)
        results[path] = nil
        let service = path == .backup ? MouthpieceService(configuration: config) : MouthpieceService(router: coordinator.llmRouter)
        Task { @MainActor in
            defer { testing.remove(path) }
            let result: (String, Bool)
            do {
                let response = try await service.testConnection()
                result = ("\(response.model) · \(response.latencyMs) ms", true)
            } catch {
                result = (error.localizedDescription, false)
            }
            if config == configuration(path) { results[path] = result }
        }
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
                .frame(width: 84, alignment: .leading)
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
