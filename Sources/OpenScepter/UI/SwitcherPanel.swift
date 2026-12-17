import Cocoa
import Combine
import OpenScepterCore
import SwiftUI

public enum SwitcherTab: Int, CaseIterable, Identifiable {
    case aiSessions = 0
    case windows = 1

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .aiSessions: return "✦ 大模型会话"
        case .windows: return "❐ 窗口切换"
        }
    }
}

@MainActor
public final class SwitcherViewModel: ObservableObject {
    @Published public var isVisible: Bool = false
    @Published public var activeTab: SwitcherTab = .aiSessions
    @Published public var platformFilter: AgentPlatform? = nil
    @Published public var sessions: [AgentSessionItem] = []
    @Published public var windows: [DesktopWindowItem] = []
    @Published public var selectedIndex: Int = 0
    @Published public var isLoading: Bool = false

    public var onSelectSession: ((AgentSessionItem) -> Void)?
    public var onSelectWindow: ((DesktopWindowItem) -> Void)?
    public var onDismiss: (() -> Void)?

    public init() {}

    public var filteredSessions: [AgentSessionItem] {
        guard let filter = platformFilter else { return sessions }
        return sessions.filter { $0.platform == filter }
    }

    public var currentItemCount: Int {
        switch activeTab {
        case .aiSessions: return filteredSessions.count
        case .windows: return windows.count
        }
    }

    public func present(tab: SwitcherTab) {
        activeTab = tab
        platformFilter = nil
        selectedIndex = 0
        isVisible = true
        reloadData()
    }

    public func reloadData() {
        isLoading = true
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let foundSessions = AgentSessionDiscovery.discoverAllAgentSessions()
            let foundWindows = AgentSessionDiscovery.discoverDesktopWindows()
            DispatchQueue.main.async {
                guard let self else { return }
                self.sessions = foundSessions
                self.windows = foundWindows
                self.isLoading = false
                self.clampSelection()
            }
        }
    }

    public func dismiss() {
        guard isVisible else { return }
        isVisible = false
        onDismiss?()
    }

    public func toggleTab() {
        activeTab = (activeTab == .aiSessions) ? .windows : .aiSessions
        selectedIndex = 0
        clampSelection()
    }

    public func setTab(_ tab: SwitcherTab) {
        guard activeTab != tab else { return }
        activeTab = tab
        selectedIndex = 0
        clampSelection()
    }

    public func setPlatformFilter(_ platform: AgentPlatform?) {
        platformFilter = platform
        selectedIndex = 0
        clampSelection()
    }

    public func moveSelection(by delta: Int) {
        let count = currentItemCount
        guard count > 0 else {
            selectedIndex = 0
            return
        }
        var next = selectedIndex + delta
        if next < 0 { next = count - 1 }
        if next >= count { next = 0 }
        selectedIndex = next
    }

    public func confirmSelection() {
        switch activeTab {
        case .aiSessions:
            let list = filteredSessions
            guard selectedIndex >= 0, selectedIndex < list.count else {
                dismiss()
                return
            }
            let target = list[selectedIndex]
            dismiss()
            onSelectSession?(target)

        case .windows:
            guard selectedIndex >= 0, selectedIndex < windows.count else {
                dismiss()
                return
            }
            let target = windows[selectedIndex]
            dismiss()
            onSelectWindow?(target)
        }
    }

    private func clampSelection() {
        let count = currentItemCount
        if count == 0 {
            selectedIndex = 0
        } else {
            selectedIndex = min(max(0, selectedIndex), count - 1)
        }
    }
}

/// Non-activating white-porcelain frosted-glass overlay for scroll-wheel AI session & window switching.
public final class SwitcherPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private let viewModel: SwitcherViewModel
    private let hostingView: NSHostingView<AnyView>
    private var cancellables = Set<AnyCancellable>()
    private var outsideClickMonitor: Any?

    private let panelWidth: CGFloat = 604
    private let panelHeight: CGFloat = 492

    @MainActor
    public init(viewModel: SwitcherViewModel) {
        self.viewModel = viewModel
        self.hostingView = NSHostingView(
            rootView: AnyView(
                SwitcherOverlayView(viewModel: viewModel)
                    .preferredColorScheme(.light)
            )
        )

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = false
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = false
        self.animationBehavior = .none
        self.appearance = NSAppearance(named: .aqua)

        hostingView.translatesAutoresizingMaskIntoConstraints = true
        self.contentView = hostingView

        viewModel.$isVisible
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in
                if visible {
                    self?.showCenteredOnActiveScreen()
                } else {
                    self?.hidePanel()
                }
            }
            .store(in: &cancellables)
    }

    deinit {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    @MainActor
    private func showCenteredOnActiveScreen() {
        let screen = activeMouseScreen()
        let vis = screen.visibleFrame
        let x = vis.midX - panelWidth / 2.0
        let y = vis.midY - panelHeight / 2.0 + 14
        setFrame(NSRect(x: x, y: y, width: panelWidth, height: panelHeight), display: true)

        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.14
            self.animator().alphaValue = 1.0
        }

        installOutsideClickMonitor()
    }

    @MainActor
    private func hidePanel() {
        removeOutsideClickMonitor()
        orderOut(nil)
    }

    private func installOutsideClickMonitor() {
        removeOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self else { return }
            let loc = NSEvent.mouseLocation
            if !self.frame.contains(loc) {
                Task { @MainActor in
                    self.viewModel.dismiss()
                }
            }
        }
    }

    private func removeOutsideClickMonitor() {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    private func activeMouseScreen() -> NSScreen {
        let loc = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }
}

// MARK: - SwiftUI Frosted Porcelain Switcher View

struct SwitcherOverlayView: View {
    @ObservedObject var viewModel: SwitcherViewModel
    @State private var pulseRunningDot = false

    var body: some View {
        VStack(spacing: 0) {
            // 1. Header Bar: Dual Tabs + Close Button
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(SwitcherTab.allCases) { tab in
                        let isActive = (viewModel.activeTab == tab)
                        Button {
                            viewModel.setTab(tab)
                        } label: {
                            HStack(spacing: 5) {
                                Text(tab.title)
                                    .font(.system(size: 13, weight: isActive ? .semibold : .medium))
                                Text(tab == .aiSessions ? "\(viewModel.filteredSessions.count)" : "\(viewModel.windows.count)")
                                    .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                                    .foregroundStyle(isActive ? Color.white.opacity(0.85) : OSTheme.inkMuted)
                            }
                            .foregroundStyle(isActive ? Color.white : OSTheme.inkSecondary)
                            .padding(.horizontal, 13)
                            .frame(height: 32)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isActive ? OSTheme.sidebarActivePill : Color.clear)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(3)
                .background(OSTheme.windowBg, in: Capsule(style: .continuous))

                Spacer()

                Button {
                    viewModel.reloadData()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 28, height: 28)
                        .background(OSTheme.windowBg, in: Circle())
                }
                .buttonStyle(.plain)
                .help("刷新列表")

                Button {
                    viewModel.dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 28, height: 28)
                        .background(OSTheme.windowBg, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)
            .padding(.bottom, 10)

            // Optional platform filter bar when in AI Sessions tab
            if viewModel.activeTab == .aiSessions {
                HStack(spacing: 6) {
                    platformFilterPill(label: "全部", platform: nil)
                    ForEach(AgentPlatform.allCases) { plat in
                        let count = viewModel.sessions.filter { $0.platform == plat }.count
                        platformFilterPill(
                            label: count > 0 ? "\(plat.displayName) \(count)" : plat.displayName,
                            platform: plat
                        )
                    }
                    Spacer()
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 10)
            }

            Divider().overlay(OSTheme.cardBorder)

            // 2. Scrollable List with ScrollViewReader tracking selectedIndex
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if viewModel.activeTab == .aiSessions {
                            let items = viewModel.filteredSessions
                            if items.isEmpty {
                                emptyPlaceholder(
                                    icon: "sparkles",
                                    title: viewModel.isLoading ? "正在扫描本机大模型会话…" : "未发现本地大模型会话",
                                    subtitle: "支持 Antigravity / Codex / Claude Code / Cursor"
                                )
                            } else {
                                ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                                    agentSessionRow(item: item, isSelected: idx == viewModel.selectedIndex)
                                        .id(idx)
                                        .onTapGesture {
                                            viewModel.selectedIndex = idx
                                            viewModel.confirmSelection()
                                        }
                                }
                            }
                        } else {
                            let wins = viewModel.windows
                            if wins.isEmpty {
                                emptyPlaceholder(
                                    icon: "macwindow.on.rectangle",
                                    title: viewModel.isLoading ? "正在枚举桌面窗口…" : "没有可切换的桌面窗口",
                                    subtitle: "打开任意应用窗口后即可使用滚轮快速切屏"
                                )
                            } else {
                                ForEach(Array(wins.enumerated()), id: \.element.id) { idx, win in
                                    desktopWindowRow(window: win, isSelected: idx == viewModel.selectedIndex)
                                        .id(idx)
                                        .onTapGesture {
                                            viewModel.selectedIndex = idx
                                            viewModel.confirmSelection()
                                        }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .onChange(of: viewModel.selectedIndex) { _, newIdx in
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(newIdx, anchor: .center)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider().overlay(OSTheme.cardBorder)

            // 3. Footer Operation Legend
            HStack(spacing: 8) {
                Image(systemName: "computermouse.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.brandOrange)
                Text("拨动滚轮选择 · 按下滚轮跳转 · 双击滚轮切页 · C键/Esc关闭")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(OSTheme.inkSecondary)
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(OSTheme.cardSubtleBg)
        }
        .frame(width: 556, height: 444)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white.opacity(0.95))
            }
        )
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(0.95), lineWidth: 1.5)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 22, y: 10)
        .padding(24)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                pulseRunningDot = true
            }
        }
    }

    private func platformFilterPill(label: String, platform: AgentPlatform?) -> some View {
        let isSelected = (viewModel.platformFilter == platform)
        return Button {
            viewModel.setPlatformFilter(platform)
        } label: {
            Text(label)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(isSelected ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(isSelected ? OSTheme.coralButtonBorder : OSTheme.cardBorder, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func agentSessionRow(item: AgentSessionItem, isSelected: Bool) -> some View {
        HStack(spacing: 11) {
            // Platform pill badge
            Text(item.platform.badgeShortName)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .foregroundStyle(platformTint(item.platform))
                .frame(width: 48, height: 26)
                .background(platformTint(item.platform).opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.title)
                        .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(OSTheme.inkPrimary)
                        .lineLimit(1)

                    if item.isRunning {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(OSTheme.statusGreenText)
                                .frame(width: 6, height: 6)
                                .scaleEffect(pulseRunningDot ? 1.25 : 0.85)
                            Text("Running")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(OSTheme.statusGreenText)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(OSTheme.statusGreenBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(OSTheme.statusGreenBorder, lineWidth: 0.8))
                    }
                }

                HStack(spacing: 6) {
                    if !item.workspaceName.isEmpty {
                        Label(item.workspaceName, systemImage: "folder")
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkSecondary)
                            .lineLimit(1)
                    } else if !item.preview.isEmpty {
                        Text(item.preview)
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkSecondary)
                            .lineLimit(1)
                    } else {
                        Text(item.platform.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkMuted)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(relativeTimeString(from: item.lastModified))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(OSTheme.inkMuted)

            if isSelected {
                Image(systemName: "return")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(OSTheme.brandOrange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? OSTheme.brandOrangeSoftBg : Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? OSTheme.brandOrange.opacity(0.65) : OSTheme.cardBorder, lineWidth: isSelected ? 1.3 : 1)
        )
        .contentShape(Rectangle())
    }

    private func desktopWindowRow(window: DesktopWindowItem, isSelected: Bool) -> some View {
        HStack(spacing: 11) {
            if let icon = NSRunningApplication(processIdentifier: window.pid)?.icon {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 26, height: 26)
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 16))
                    .foregroundStyle(OSTheme.inkSecondary)
                    .frame(width: 26, height: 26)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(window.windowTitle)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .lineLimit(1)
                Text(window.appName)
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isSelected {
                Image(systemName: "return")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(OSTheme.brandOrange)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? OSTheme.brandOrangeSoftBg : Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isSelected ? OSTheme.brandOrange.opacity(0.65) : OSTheme.cardBorder, lineWidth: isSelected ? 1.3 : 1)
        )
        .contentShape(Rectangle())
    }

    private func emptyPlaceholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26))
                .foregroundStyle(OSTheme.inkMuted)
            Text(title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(OSTheme.inkPrimary)
            Text(subtitle)
                .font(.system(size: 12))
                .foregroundStyle(OSTheme.inkSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 72)
    }

    private func platformTint(_ platform: AgentPlatform) -> Color {
        switch platform {
        case .antigravity: return OSTheme.brandOrange
        case .codex: return OSTheme.statusGreenText
        case .claudeCode: return Color(hex: 0xD97706)
        case .cursor: return OSTheme.auraBlue
        }
    }

    private func relativeTimeString(from date: Date) -> String {
        let delta = max(0, Int(Date().timeIntervalSince(date)))
        if delta < 60 { return "刚刚" }
        if delta < 3600 { return "\(delta / 60) 分钟前" }
        if delta < 86_400 { return "\(delta / 3600) 小时前" }
        let days = delta / 86_400
        if days < 30 { return "\(days) 天前" }
        let df = DateFormatter()
        df.dateFormat = "MM-dd"
        return df.string(from: date)
    }
}
