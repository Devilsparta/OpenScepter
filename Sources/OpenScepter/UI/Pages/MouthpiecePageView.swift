import Cocoa
import OpenScepterCore
import SwiftUI

struct MouthpiecePageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore

    @State private var isTestingLLM = false
    @State private var llmTestSuccess: Bool?
    @State private var llmTestMessage: String?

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
                    subtitle: "配置 DeepSeek-Chat 极速非思考模型、AXManualAccessibility 无闪烁直读草稿与双模式 Prompt"
                )

                llmConfigCard
                autoSelectAllWhitelistCard
                promptCustomizationCard
            }
            .padding(28)
        }
        .onAppear {
            refreshRunningApps()
        }
    }

    // MARK: - 1. DeepSeek-Flash Model Card

    private var llmConfigCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(OSTheme.mouthpieceGradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DeepSeek-Chat / OpenAI 兼容嘴替引擎")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("默认 deepseek-chat 非思考模式（~350ms 响应），自动忽略 reasoning_content，只输出可替换纯文本")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    Spacer()
                }

                labeledRow("Base URL") {
                    PorcelainTextField("https://api.deepseek.com", text: $configStore.config.llmBaseURL, isMonospaced: true)
                }

                labeledRow("API Key") {
                    RevealableSecretField("sk-...", text: $configStore.credentials.llmAPIKey)
                }

                labeledRow("模型名称") {
                    HStack(spacing: 10) {
                        PorcelainTextField("deepseek-chat", text: $configStore.config.llmModel, isMonospaced: true)
                        Button("DeepSeek-Chat") {
                            configStore.config.llmBaseURL = "https://api.deepseek.com"
                            configStore.config.llmModel = "deepseek-chat"
                            coordinator.saveConfiguration()
                        }
                        .buttonStyle(CoralPillButtonStyle())
                    }
                }

                // Highlighted Brand-Orange Non-Thinking Capsule Toggle
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Image(systemName: "bolt.circle.fill")
                                .foregroundStyle(OSTheme.brandOrange)
                            Text("极速非思考直出（强制 thinking: disabled）")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                        }
                        Text("开启后在请求顶层注入 {\"thinking\": {\"type\": \"disabled\"}}，跳过推理链实现毫秒级改写响应")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: $configStore.config.llmDisableThinking)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(OSTheme.brandOrange)
                        .onChange(of: configStore.config.llmDisableThinking) { _, _ in
                            coordinator.saveConfiguration()
                        }
                }
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(configStore.config.llmDisableThinking ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(
                            configStore.config.llmDisableThinking ? OSTheme.coralButtonBorder : OSTheme.cardBorder,
                            lineWidth: 1
                        )
                )

                Toggle("按键时零成本预热连接（0 Token 提前握手，消除冷启动延迟）", isOn: $configStore.config.llmPrewarmEnabled)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .toggleStyle(.switch)
                    .tint(OSTheme.brandOrange)
                    .onChange(of: configStore.config.llmPrewarmEnabled) { _, _ in
                        coordinator.saveConfiguration()
                    }

                labeledRow("Temperature") {
                    HStack(spacing: 10) {
                        Slider(value: $configStore.config.llmTemperature, in: 0.0...1.0, step: 0.05)
                            .tint(OSTheme.brandOrange)
                        Text(String(format: "%.2f", configStore.config.llmTemperature))
                            .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OSTheme.inkPrimary)
                            .frame(width: 44, alignment: .trailing)
                    }
                }

                Divider().overlay(OSTheme.cardBorder)

                HStack(spacing: 12) {
                    Button {
                        testLLMConnection()
                    } label: {
                        HStack(spacing: 7) {
                            if isTestingLLM {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "paperplane.fill")
                            }
                            Text(isTestingLLM ? "正在测速…" : "测试嘴替响应")
                        }
                    }
                    .buttonStyle(BrandOrangePillButtonStyle())
                    .disabled(isTestingLLM)

                    if let llmTestMessage, let ok = llmTestSuccess {
                        HStack(spacing: 6) {
                            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(ok ? OSTheme.statusGreenText : Color.red)
                            Text(llmTestMessage)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(ok ? OSTheme.statusGreenText : Color.red)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            (ok ? OSTheme.statusGreenBg : Color.red.opacity(0.08)),
                            in: Capsule()
                        )
                    }

                    Spacer()

                    Button("保存配置") {
                        coordinator.saveConfiguration()
                    }
                    .buttonStyle(CoralPillButtonStyle())
                }
            }
        }
    }

    // MARK: - 2. Auto-Select-All Whitelist Card (Antigravity + Running Apps Picker)

    private var autoSelectAllWhitelistCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("无选区自动全选应用白名单")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("在 Antigravity 等 Chromium 编辑器中未手动划词时，自动无损备份剪贴板并 ⌘A → ⌘C 捕获整框草稿")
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

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
                .frame(width: 94, alignment: .leading)
            content()
        }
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

    private func testLLMConnection() {
        coordinator.saveConfiguration()
        isTestingLLM = true
        llmTestSuccess = nil
        llmTestMessage = nil

        let cfg = MouthpieceConfiguration(
            baseURL: configStore.config.llmBaseURL,
            apiKey: configStore.credentials.llmAPIKey,
            model: configStore.config.llmModel,
            disableThinking: configStore.config.llmDisableThinking,
            temperature: configStore.config.llmTemperature,
            prompts: configStore.config.prompts
        )

        Task {
            do {
                let result = try await MouthpieceService(configuration: cfg).testConnection()
                await MainActor.run {
                    self.isTestingLLM = false
                    self.llmTestSuccess = true
                    self.llmTestMessage = "连接正常 · \(result.latencyMs)ms"
                }
            } catch {
                await MainActor.run {
                    self.isTestingLLM = false
                    self.llmTestSuccess = false
                    self.llmTestMessage = error.localizedDescription
                }
            }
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
