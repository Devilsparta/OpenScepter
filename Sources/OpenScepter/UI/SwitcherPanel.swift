import Cocoa
import Combine
import OpenScepterCore
import SwiftUI

/// Non-activating cursor-side dark frosted-glass Arc Wheel Carousel panel
/// for independent Desktop Window switching (short-press wheel) and AI Session switching (long-press wheel).
public final class SwitcherPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private let viewModel: SwitcherViewModel
    private let hostingView: NSHostingView<AnyView>
    private var cancellables = Set<AnyCancellable>()
    private var outsideClickMonitor: Any?

    private let panelWidth: CGFloat = 446
    private let panelHeight: CGFloat = 516

    @MainActor
    public init(viewModel: SwitcherViewModel) {
        self.viewModel = viewModel
        self.hostingView = NSHostingView(
            rootView: AnyView(
                ArcWheelCarouselView(viewModel: viewModel)
                    .preferredColorScheme(.dark)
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
        self.appearance = NSAppearance(named: .darkAqua)

        hostingView.translatesAutoresizingMaskIntoConstraints = true
        self.contentView = hostingView

        viewModel.$isVisible
            .receive(on: RunLoop.main)
            .sink { [weak self] visible in
                if visible {
                    self?.showBesideCursor()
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
    private func showBesideCursor() {
        let mouse = NSEvent.mouseLocation
        let screen = activeMouseScreen(for: mouse)
        let vis = screen.visibleFrame
        let margin: CGFloat = 10
        let cursorGap: CGFloat = 14

        // Expand on the right of the cursor when room permits; otherwise mirror to the left.
        let expandRight = (vis.maxX - mouse.x) >= (panelWidth + cursorGap + margin)
        viewModel.expandSide = expandRight ? .right : .left

        var x = expandRight
            ? (mouse.x + cursorGap)
            : (mouse.x - panelWidth - cursorGap)
        var y = mouse.y - panelHeight / 2.0

        let minX = vis.minX + margin
        let maxX = max(minX, vis.maxX - panelWidth - margin)
        let minY = vis.minY + margin
        let maxY = max(minY, vis.maxY - panelHeight - margin)

        x = min(max(x, minX), maxX)
        y = min(max(y, minY), maxY)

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

    private func activeMouseScreen(for mouse: NSPoint) -> NSScreen {
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }
}

// MARK: - Cursor-Side Dark Frosted Glass Arc Wheel Carousel

struct ArcWheelCarouselView: View {
    @ObservedObject var viewModel: SwitcherViewModel
    @State private var pulseRunningGlow = false

    private let cardWidth: CGFloat = 356
    private let cardHeight: CGFloat = 74

    var body: some View {
        ZStack {
            // 1. Subtle glowing vertical arc guide rail on the cursor anchor side
            arcGuideRail

            // 2. Top minimal mode badge pill (pure single-mode indicator, zero tabs)
            VStack {
                topModePill
                    .padding(.top, 10)
                Spacer()
            }

            // 3. Stacked -3...+3 arc cards centered on selectedIndex
            if viewModel.currentItemCount == 0 {
                emptyArcCard
            } else {
                arcCardsLayer
                    .offset(y: boundaryBounceOffset)
            }
        }
        .frame(width: 446, height: 516)
        .animation(.spring(response: 0.22, dampingFraction: 0.84), value: viewModel.selectedIndex)
        .animation(.spring(response: 0.16, dampingFraction: 0.62), value: viewModel.boundaryBounceDirection)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                pulseRunningGlow = true
            }
        }
    }

    private var boundaryBounceOffset: CGFloat {
        switch viewModel.boundaryBounceDirection {
        case -1: return 11
        case 1: return -11
        default: return 0
        }
    }

    // MARK: - Glowing Arc Guide Rail

    private var arcGuideRail: some View {
        let isRight = (viewModel.expandSide == .right)
        return Canvas { context, size in
            let midY = size.height / 2.0
            let anchorX: CGFloat = isRight ? 18 : (size.width - 18)
            let curveApexX: CGFloat = isRight ? 46 : (size.width - 46)

            var arcPath = Path()
            arcPath.move(to: CGPoint(x: anchorX, y: 54))
            arcPath.addQuadCurve(
                to: CGPoint(x: anchorX, y: size.height - 54),
                control: CGPoint(x: curveApexX, y: midY)
            )

            let gradient = Gradient(stops: [
                .init(color: Color.white.opacity(0.0), location: 0.0),
                .init(color: Color.white.opacity(0.24), location: 0.28),
                .init(color: OSTheme.brandOrange.opacity(0.85), location: 0.50),
                .init(color: Color.white.opacity(0.24), location: 0.72),
                .init(color: Color.white.opacity(0.0), location: 1.0)
            ])

            context.stroke(
                arcPath,
                with: .linearGradient(
                    gradient,
                    startPoint: CGPoint(x: anchorX, y: 54),
                    endPoint: CGPoint(x: anchorX, y: size.height - 54)
                ),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
            )

            // Center focal diamond/dot on the arc apex
            let apexX = (anchorX + curveApexX) / 2.0
            let dotRect = CGRect(x: apexX - 4, y: midY - 4, width: 8, height: 8)
            context.fill(Path(ellipseIn: dotRect), with: .color(OSTheme.brandOrange))
        }
        .allowsHitTesting(false)
    }

    // MARK: - Minimal Top Mode Badge

    private var topModePill: some View {
        let isRight = (viewModel.expandSide == .right)
        return HStack {
            if !isRight { Spacer() }

            HStack(spacing: 6) {
                Image(systemName: viewModel.mode.iconName)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(OSTheme.brandOrange)

                Text(viewModel.mode.badgeTitle)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.92))

                if viewModel.currentItemCount > 0 {
                    Text("\(viewModel.selectedIndex + 1)/\(viewModel.currentItemCount)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(Color.white.opacity(0.55))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                ZStack {
                    Capsule(style: .continuous)
                        .fill(.ultraThinMaterial)
                    Capsule(style: .continuous)
                        .fill(Color(red: 20 / 255, green: 22 / 255, blue: 30 / 255).opacity(0.84))
                }
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
            )
            .shadow(color: Color.black.opacity(0.32), radius: 10, y: 4)

            if isRight { Spacer() }
        }
        .padding(.horizontal, 52)
    }

    // MARK: - 7-Card Arc Stack (-3 ... +3)

    private var arcCardsLayer: some View {
        let count = viewModel.currentItemCount
        let selected = min(max(0, viewModel.selectedIndex), max(0, count - 1))
        let isRight = (viewModel.expandSide == .right)
        let baseShiftX: CGFloat = isRight ? 26 : -26

        // Draw far cards first and center selected card on top (zIndex = 10 - abs(offset))
        let visibleOffsets: [Int] = (-3...3).filter { offset in
            let idx = selected + offset
            return idx >= 0 && idx < count
        }

        return ZStack {
            ForEach(visibleOffsets, id: \.self) { offset in
                let idx = selected + offset
                let absOffset = abs(offset)
                let scale = cardScale(for: absOffset)
                let opacity = cardOpacity(for: absOffset)
                let tuckSign: CGFloat = isRight ? -1.0 : 1.0
                let dx = baseShiftX + tuckSign * CGFloat(absOffset) * 20.0
                let dy = CGFloat(offset) * 74.0

                cardView(at: idx, isCenter: offset == 0)
                    .scaleEffect(scale, anchor: isRight ? .leading : .trailing)
                    .opacity(opacity)
                    .offset(x: dx, y: dy)
                    .zIndex(Double(10 - absOffset))
                    .onTapGesture {
                        viewModel.selectedIndex = idx
                        viewModel.confirmSelection()
                    }
            }
        }
    }

    private func cardScale(for absOffset: Int) -> CGFloat {
        switch absOffset {
        case 0: return 1.0
        case 1: return 0.89
        case 2: return 0.79
        default: return 0.70
        }
    }

    private func cardOpacity(for absOffset: Int) -> Double {
        switch absOffset {
        case 0: return 1.0
        case 1: return 0.72
        case 2: return 0.45
        default: return 0.20
        }
    }

    @ViewBuilder
    private func cardView(at index: Int, isCenter: Bool) -> some View {
        switch viewModel.mode {
        case .windows:
            if index < viewModel.windows.count {
                desktopWindowArcCard(window: viewModel.windows[index], isCenter: isCenter)
            }
        case .aiSessions:
            if index < viewModel.sessions.count {
                aiSessionArcCard(session: viewModel.sessions[index], isCenter: isCenter)
            }
        }
    }

    // MARK: - Window Card

    private func desktopWindowArcCard(window: DesktopWindowItem, isCenter: Bool) -> some View {
        arcCardShell(isCenter: isCenter) {
            HStack(spacing: 13) {
                windowAppIcon(for: window)

                VStack(alignment: .leading, spacing: 3.5) {
                    Text(window.windowTitle)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)

                    Text(window.appName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.64))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder
    private func windowAppIcon(for window: DesktopWindowItem) -> some View {
        if let app = NSRunningApplication(processIdentifier: window.pid), let icon = app.icon {
            Image(nsImage: icon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(Color.white.opacity(0.10))
                Image(systemName: "macwindow")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
            .frame(width: 48, height: 48)
        }
    }

    // MARK: - AI Session Card

    private func aiSessionArcCard(session: AgentSessionItem, isCenter: Bool) -> some View {
        arcCardShell(isCenter: isCenter) {
            HStack(spacing: 13) {
                platformIconBadge(for: session.platform)

                VStack(alignment: .leading, spacing: 3.5) {
                    Text(session.title)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        let subLabel = session.workspaceName.isEmpty
                            ? session.platform.displayName
                            : "\(session.platform.displayName) · \(session.workspaceName)"
                        Text(subLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.64))
                            .lineLimit(1)

                        Text("·")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.35))

                        Text(relativeTimeString(from: session.lastModified))
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.54))
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if session.isRunning {
                    runningWorkBadge
                }
            }
        }
    }

    private var runningWorkBadge: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255))
                .frame(width: 6.5, height: 6.5)
                .shadow(color: Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(0.9), radius: pulseRunningGlow ? 5 : 2)
                .scaleEffect(pulseRunningGlow ? 1.22 : 0.86)

            Text("工作中")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(Color(red: 110 / 255, green: 231 / 255, blue: 183 / 255))
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255).opacity(0.18))
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color(red: 52 / 255, green: 211 / 255, blue: 153 / 255).opacity(0.50), lineWidth: 1)
        )
        .fixedSize()
    }

    @ViewBuilder
    private func platformIconBadge(for platform: AgentPlatform) -> some View {
        if let nativeIcon = Self.cachedPlatformAppIcon(for: platform) {
            Image(nsImage: nativeIcon)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 48, height: 48)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        } else {
            let gradient = platformBadgeGradient(for: platform)
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(gradient)
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)

                VStack(spacing: 1) {
                    Image(systemName: platformSymbol(for: platform))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(Color.white)
                    Text(platform.badgeShortName)
                        .font(.system(size: 8.5, weight: .heavy, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.92))
                }
            }
            .frame(width: 48, height: 48)
        }
    }

    // MARK: - Dark Frosted Card Shell

    private func arcCardShell<Content: View>(
        isCenter: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .padding(.horizontal, 14)
            .frame(width: cardWidth, height: cardHeight, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            Color(red: 22 / 255, green: 24 / 255, blue: 32 / 255)
                                .opacity(isCenter ? 0.88 : 0.78)
                        )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        isCenter
                            ? AnyShapeStyle(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.62),
                                        OSTheme.brandOrange.opacity(0.78),
                                        Color.white.opacity(0.28)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            : AnyShapeStyle(Color.white.opacity(0.14)),
                        lineWidth: isCenter ? 1.5 : 1.0
                    )
            )
            .shadow(
                color: isCenter ? Color.black.opacity(0.42) : Color.black.opacity(0.22),
                radius: isCenter ? 22 : 10,
                y: isCenter ? 10 : 4
            )
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var emptyArcCard: some View {
        arcCardShell(isCenter: true) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                    Image(systemName: viewModel.mode.iconName)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(OSTheme.brandOrange)
                }
                .frame(width: 48, height: 48)

                VStack(alignment: .leading, spacing: 3) {
                    Text(
                        viewModel.isLoading
                            ? (viewModel.mode == .windows ? "正在扫描桌面应用窗口…" : "正在扫描本机大模型会话…")
                            : (viewModel.mode == .windows ? "暂无可切换的应用窗口" : "未发现本机大模型会话")
                    )
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(Color.white)

                    Text(viewModel.mode == .windows ? "打开其他应用窗口后即可短按滚轮秒切" : "支持 Antigravity / Codex / Claude Code / Cursor")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Color.white.opacity(0.58))
                        .lineLimit(1)
                }
            }
        }
    }

    // MARK: - Platform Visual Helpers

    private static var platformIconCache: [AgentPlatform: NSImage] = [:]

    private static func cachedPlatformAppIcon(for platform: AgentPlatform) -> NSImage? {
        if let cached = platformIconCache[platform] {
            return cached
        }
        let bundleID: String?
        switch platform {
        case .antigravity: bundleID = "com.google.antigravity"
        case .cursor: bundleID = "com.todesktop.230313mzl4w4u92"
        case .codex, .claudeCode: bundleID = nil
        }
        guard let bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        platformIconCache[platform] = icon
        return icon
    }

    private func platformBadgeGradient(for platform: AgentPlatform) -> LinearGradient {
        switch platform {
        case .antigravity:
            return LinearGradient(colors: [Color(hex: 0xFF791B), Color(hex: 0xEA580C)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .codex:
            return LinearGradient(colors: [Color(hex: 0x10B981), Color(hex: 0x047857)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .claudeCode:
            return LinearGradient(colors: [Color(hex: 0xF59E0B), Color(hex: 0xB45309)], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .cursor:
            return LinearGradient(colors: [Color(hex: 0x3B82F6), Color(hex: 0x1D4ED8)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func platformSymbol(for platform: AgentPlatform) -> String {
        switch platform {
        case .antigravity: return "sparkles"
        case .codex: return "terminal.fill"
        case .claudeCode: return "chevron.left.forwardslash.chevron.right"
        case .cursor: return "cursorarrow.rays"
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
