import Cocoa
import Combine
import OpenScepterCore
import SwiftUI

/// Window bounds include transparent shadow falloff. The original visual width
/// still determines which side of the pointer opens.
enum SwitcherLayout {
    static let panelSize = CGSize(width: 544, height: 612)
    static let cardWidth: CGFloat = 358
    static let cardInset = (panelSize.width - cardWidth) / 2
    static let verticalBleed: CGFloat = 38
    static let railShift: CGFloat = 8
    static let shadowPadding: CGFloat = 72

    static func placement(mouse: CGPoint, visibleFrame vis: CGRect, screenFrame screen: CGRect)
        -> (frame: CGRect, side: SwitcherExpandSide) {
        let coreWidth: CGFloat = 468
        let margin: CGFloat = 10
        let cursorGap: CGFloat = 14
        let expandRight = vis.maxX - mouse.x >= coreWidth + cursorGap + margin
        let x = expandRight
            ? mouse.x + cursorGap - railShift
            : mouse.x - panelSize.width - cursorGap + railShift

        // The scaled card ends 85.12 pt from the far edge. At most 64 pt can
        // extend into a Dock inset, leaving over 18 pt of visible clearance.
        let farBleed: CGFloat = 64
        let nearInset: CGFloat = 18
        let minX = expandRight ? vis.minX + nearInset : max(screen.minX, vis.minX - farBleed)
        let maxX = (expandRight ? min(screen.maxX, vis.maxX + farBleed) : vis.maxX - nearInset) - panelSize.width
        let minY = max(screen.minY, vis.minY + margin - verticalBleed)
        let maxY = min(screen.maxY, vis.maxY - margin + verticalBleed) - panelSize.height
        let origin = CGPoint(
            x: min(max(x, minX), maxX),
            y: min(max(mouse.y - panelSize.height / 2, minY), maxY)
        )
        return (CGRect(origin: origin, size: panelSize), expandRight ? .right : .left)
    }
}

/// Non-activating cursor-side dark frosted-glass 3D Drum Arc Wheel Carousel panel
/// for independent Desktop Window switching (short-press wheel) and AI Session switching (long-press wheel).
public final class SwitcherPanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private let viewModel: SwitcherViewModel
    private let hostingView: NSHostingView<AnyView>
    private var cancellables = Set<AnyCancellable>()
    private var outsideClickMonitor: Any?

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
            contentRect: NSRect(origin: .zero, size: SwitcherLayout.panelSize),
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
        let placement = SwitcherLayout.placement(
            mouse: mouse, visibleFrame: screen.visibleFrame, screenFrame: screen.frame
        )
        viewModel.expandSide = placement.side
        setFrame(placement.frame, display: true)

        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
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

// MARK: - Stable Identity Carousel Entry

private struct ArcCarouselEntry: Identifiable {
    enum Payload {
        case window(DesktopWindowItem)
        case session(AgentSessionItem)
    }

    let id: String
    let index: Int
    let payload: Payload
}

// MARK: - Cursor-Side Dark Frosted Glass 3D Drum Arc Wheel Carousel

struct ArcWheelCarouselView: View {
    @ObservedObject var viewModel: SwitcherViewModel
    @State private var pulseRunningGlow = false
    @State private var hoveredEntryID: String?

    private let cardWidth = SwitcherLayout.cardWidth
    private let cardHeight: CGFloat = 76

    var body: some View {
        ZStack {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { viewModel.dismiss() }

            // 1. Velocity-reactive crescent guide rail with rotating ticks & traveling specular sheen
            arcGuideRail

            // 2. Top minimal mode badge pill (pure single-mode indicator, zero tabs)
            VStack {
                topModePill
                    .padding(.top, 10 + SwitcherLayout.verticalBleed)
                Spacer()
            }
            .allowsHitTesting(false)

            // 3. True 3D cylindrical drum cards with stable item identities
            if viewModel.currentItemCount == 0 {
                emptyArcCard
            } else {
                arcCardsLayer
            }
        }
        .frame(width: SwitcherLayout.panelSize.width, height: SwitcherLayout.panelSize.height)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.15).repeatForever(autoreverses: true)) {
                pulseRunningGlow = true
            }
        }
    }

    // MARK: - Velocity-Reactive Crescent Guide Rail

    private var arcGuideRail: some View {
        let isRight = (viewModel.expandSide == .right)
        let scrollPos = viewModel.scrollPosition
        let velocity = viewModel.scrollVelocity
        let entrance = viewModel.entranceProgress

        return Canvas { context, size in
            let midY = size.height / 2.0
            let topY: CGFloat = 52 + SwitcherLayout.verticalBleed
            let botY: CGFloat = size.height - topY
            let anchorX: CGFloat = isRight ? 28 : (size.width - 28)
            let controlX: CGFloat = isRight ? 62 : (size.width - 62)

            let p0 = CGPoint(x: anchorX, y: topY)
            let p1 = CGPoint(x: controlX, y: midY)
            let p2 = CGPoint(x: anchorX, y: botY)

            func quadPoint(_ t: CGFloat) -> CGPoint {
                let u = 1.0 - t
                let x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x
                let y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y
                return CGPoint(x: x, y: y)
            }

            func quadNormal(_ t: CGFloat) -> CGVector {
                let dx = 2 * (1 - t) * (p1.x - p0.x) + 2 * t * (p2.x - p1.x)
                let dy = 2 * (1 - t) * (p1.y - p0.y) + 2 * t * (p2.y - p1.y)
                let len = max(0.001, hypot(dx, dy))
                let sign: CGFloat = isRight ? 1.0 : -1.0
                return CGVector(dx: sign * (dy / len), dy: -sign * (dx / len))
            }

            var arcPath = Path()
            arcPath.move(to: p0)
            arcPath.addQuadCurve(to: p2, control: p1)

            // Base luminous arc rail
            let baseGradient = Gradient(stops: [
                .init(color: Color.white.opacity(0.0), location: 0.0),
                .init(color: Color.white.opacity(0.18 * entrance), location: 0.24),
                .init(color: OSTheme.brandOrange.opacity(0.86 * entrance), location: 0.50),
                .init(color: Color.white.opacity(0.18 * entrance), location: 0.76),
                .init(color: Color.white.opacity(0.0), location: 1.0)
            ])

            context.stroke(
                arcPath,
                with: .linearGradient(baseGradient, startPoint: p0, endPoint: p2),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round)
            )

            // Fine rotating wheel detent tick marks along the crescent rail
            let tickSpacing = 0.075
            let fractional = scrollPos - floor(scrollPos)
            let tickPhase = CGFloat(fractional) * tickSpacing
            var tVal: CGFloat = 0.14 - tickPhase
            while tVal <= 0.88 {
                if tVal >= 0.10 && tVal <= 0.90 {
                    let pt = quadPoint(tVal)
                    let norm = quadNormal(tVal)
                    let distFromMid = abs(tVal - 0.5)
                    let fade = max(0.0, 1.0 - distFromMid / 0.42)
                    let tickLen: CGFloat = (distFromMid < 0.05) ? 7.5 : 4.5

                    var tick = Path()
                    tick.move(to: CGPoint(x: pt.x - norm.dx * 1.5, y: pt.y - norm.dy * 1.5))
                    tick.addLine(to: CGPoint(x: pt.x - norm.dx * (1.5 + tickLen), y: pt.y - norm.dy * (1.5 + tickLen)))
                    context.stroke(
                        tick,
                        with: .color(
                            distFromMid < 0.06
                                ? OSTheme.brandOrange.opacity(0.85 * Double(fade) * entrance)
                                : Color.white.opacity(0.28 * Double(fade) * entrance)
                        ),
                        style: StrokeStyle(lineWidth: distFromMid < 0.06 ? 1.5 : 1.0, lineCap: .round)
                    )
                }
                tVal += tickSpacing
            }

            // Velocity-reactive traveling specular sheen comet along the arc
            let speedNorm = min(1.0, abs(velocity) / 14.0)
            if speedNorm > 0.02 {
                let cometShift = CGFloat(max(-0.24, min(0.24, -velocity * 0.015)))
                let cometCenter = max(0.16, min(0.84, 0.50 + cometShift))
                let halfSpan = CGFloat(0.08 + 0.12 * speedNorm)
                let tStart = max(0.05, cometCenter - halfSpan)
                let tEnd = min(0.95, cometCenter + halfSpan)

                var sheenPath = Path()
                let steps = 16
                for i in 0...steps {
                    let frac = CGFloat(i) / CGFloat(steps)
                    let pt = quadPoint(tStart + (tEnd - tStart) * frac)
                    if i == 0 { sheenPath.move(to: pt) } else { sheenPath.addLine(to: pt) }
                }

                let sheenGradient = Gradient(stops: [
                    .init(color: OSTheme.brandOrange.opacity(0.0), location: 0.0),
                    .init(color: Color.white.opacity(0.85 * speedNorm), location: 0.5),
                    .init(color: OSTheme.brandOrange.opacity(0.0), location: 1.0)
                ])
                context.stroke(
                    sheenPath,
                    with: .linearGradient(sheenGradient, startPoint: quadPoint(tStart), endPoint: quadPoint(tEnd)),
                    style: StrokeStyle(lineWidth: 3.4 + CGFloat(speedNorm * 1.4), lineCap: .round)
                )
            }

            // Center focal amber diamond + soft outer halo on arc apex
            let apex = quadPoint(0.5)
            let haloRadius: CGFloat = 9.0 + CGFloat(speedNorm * 3.5)
            let haloRect = CGRect(
                x: apex.x - haloRadius,
                y: apex.y - haloRadius,
                width: haloRadius * 2,
                height: haloRadius * 2
            )
            context.fill(
                Path(ellipseIn: haloRect),
                with: .radialGradient(
                    Gradient(colors: [
                        OSTheme.brandOrange.opacity((0.52 + 0.28 * speedNorm) * entrance),
                        OSTheme.brandOrange.opacity(0.0)
                    ]),
                    center: apex,
                    startRadius: 1,
                    endRadius: haloRadius
                )
            )

            let diamondHalf: CGFloat = 4.5
            var diamond = Path()
            diamond.move(to: CGPoint(x: apex.x, y: apex.y - diamondHalf))
            diamond.addLine(to: CGPoint(x: apex.x + diamondHalf, y: apex.y))
            diamond.addLine(to: CGPoint(x: apex.x, y: apex.y + diamondHalf))
            diamond.addLine(to: CGPoint(x: apex.x - diamondHalf, y: apex.y))
            diamond.closeSubpath()
            context.fill(diamond, with: .color(OSTheme.brandOrange.opacity(entrance)))
            context.stroke(diamond, with: .color(Color.white.opacity(0.75 * entrance)), lineWidth: 0.8)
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
                        .foregroundStyle(Color.white.opacity(0.58))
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
        .padding(.horizontal, SwitcherLayout.cardInset)
    }

    // MARK: - 3D Cylindrical Drum Carousel Layer (Real Stable Business IDs)

    private var visibleEntries: [ArcCarouselEntry] {
        let pos = viewModel.scrollPosition
        switch viewModel.mode {
        case .windows:
            return viewModel.windows.enumerated().compactMap { idx, win in
                guard abs(Double(idx) - pos) <= 3.6 else { return nil }
                return ArcCarouselEntry(id: "win-\(win.id)", index: idx, payload: .window(win))
            }
        case .aiSessions:
            return viewModel.sessions.enumerated().compactMap { idx, ses in
                guard abs(Double(idx) - pos) <= 3.6 else { return nil }
                return ArcCarouselEntry(id: "ses-\(ses.id)", index: idx, payload: .session(ses))
            }
        }
    }

    private var arcCardsLayer: some View {
        let isRight = (viewModel.expandSide == .right)
        let tuckSign: CGFloat = isRight ? -1.0 : 1.0
        let entrance = viewModel.entranceProgress
        let fan = 0.28 + 0.72 * entrance
        let padding = SwitcherLayout.shadowPadding
        let hinge = padding / (cardWidth + 2 * padding)
        let anchor = UnitPoint(x: isRight ? hinge : 1 - hinge, y: 0.5)
        let introSlideX: CGFloat = (isRight ? -18.0 : 18.0) * CGFloat(1.0 - entrance)

        return ZStack {
            ForEach(visibleEntries) { entry in
                let u = Double(entry.index) - viewModel.scrollPosition
                let absU = abs(u)
                let theta = max(-1.28, min(1.28, u * 0.35))

                // 3D cylindrical drum projection
                let dy = CGFloat(sin(theta) * 214.0 * fan + viewModel.boundaryBumpOffset)
                let arcDepth = (1.0 - cos(theta)) * 126.0
                let dx = introSlideX + tuckSign * CGFloat(arcDepth)

                // Continuous focus weight (0...1), scale, opacity & optical DOF blur
                let focusWeight = max(0.0, 1.0 - absU)
                let scale = CGFloat(max(0.68, cos(theta * 0.76)))
                    * CGFloat(0.90 + 0.10 * entrance)
                    * CGFloat(1.0 + 0.022 * focusWeight)

                let baseOpacity: Double = {
                    if absU <= 2.7 {
                        return max(0.24, 1.0 - (absU / 2.7) * 0.76)
                    } else {
                        return 0.24 * max(0.0, 1.0 - (absU - 2.7) / 0.9)
                    }
                }()
                let finalOpacity = baseOpacity * (0.25 + 0.75 * entrance)
                let dofBlur = CGFloat(max(0.0, (absU - 0.32) * 0.95))
                let isHovered = (hoveredEntryID == entry.id)

                cardContent(for: entry, focusWeight: focusWeight, isHovered: isHovered)
                    // Apply opacity inside the gestures so dimmed cards still receive clicks.
                    .opacity(finalOpacity)
                    .onHover { inside in
                        hoveredEntryID = inside ? entry.id : (hoveredEntryID == entry.id ? nil : hoveredEntryID)
                    }
                    .onTapGesture {
                        viewModel.selectAndConfirm(index: entry.index)
                    }
                    // Keep the rounded hit shape inside the transparent filter bounds.
                    .padding(padding)
                    .scaleEffect(scale, anchor: anchor)
                    .rotation3DEffect(
                        .degrees(-u * 13.0 * fan),
                        axis: (x: 1, y: 0, z: 0),
                        anchor: anchor,
                        perspective: 0.50
                    )
                    .rotation3DEffect(
                        .degrees(Double(tuckSign) * min(absU, 3.0) * 3.2),
                        axis: (x: 0, y: 1, z: 0),
                        anchor: anchor,
                        perspective: 0.65
                    )
                    .blur(radius: dofBlur)
                    .offset(x: dx, y: dy)
                    .zIndex(100.0 - absU * 10.0)
            }
        }
    }

    @ViewBuilder
    private func cardContent(
        for entry: ArcCarouselEntry,
        focusWeight: Double,
        isHovered: Bool
    ) -> some View {
        switch entry.payload {
        case .window(let window):
            desktopWindowArcCard(window: window, focusWeight: focusWeight, isHovered: isHovered)
        case .session(let session):
            aiSessionArcCard(session: session, focusWeight: focusWeight, isHovered: isHovered)
        }
    }

    // MARK: - Window Card

    private func desktopWindowArcCard(
        window: DesktopWindowItem,
        focusWeight: Double,
        isHovered: Bool
    ) -> some View {
        arcCardShell(focusWeight: focusWeight, isHovered: isHovered) {
            HStack(spacing: 13) {
                windowAppIcon(for: window)
                    .scaleEffect(1.0 + 0.05 * focusWeight)

                VStack(alignment: .leading, spacing: 3.5) {
                    Text(window.windowTitle)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.84 + 0.16 * focusWeight))
                        .lineLimit(1)

                    Text(window.appName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.56 + 0.14 * focusWeight))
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

    private func aiSessionArcCard(
        session: AgentSessionItem,
        focusWeight: Double,
        isHovered: Bool
    ) -> some View {
        arcCardShell(focusWeight: focusWeight, isHovered: isHovered) {
            HStack(spacing: 13) {
                platformIconBadge(for: session.platform)
                    .scaleEffect(1.0 + 0.05 * focusWeight)

                VStack(alignment: .leading, spacing: 3.5) {
                    Text(session.title)
                        .font(.system(size: 15.5, weight: .bold))
                        .foregroundStyle(Color.white.opacity(0.84 + 0.16 * focusWeight))
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        let subLabel = session.workspaceName.isEmpty
                            ? session.platform.displayName
                            : "\(session.platform.displayName) · \(session.workspaceName)"
                        Text(subLabel)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Color.white.opacity(0.56 + 0.14 * focusWeight))
                            .lineLimit(1)

                        Text("·")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(Color.white.opacity(0.35))

                        Text(relativeTimeString(from: session.lastModified))
                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(Color.white.opacity(0.48 + 0.12 * focusWeight))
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

    // MARK: - Continuous Focus-Interpolated Dark Frosted Card Shell

    private func arcCardShell<Content: View>(
        focusWeight: Double,
        isHovered: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let clampedFocus = min(1.0, max(0.0, focusWeight))
        let hoverBoost = isHovered ? 0.16 : 0.0
        let glow = min(1.0, clampedFocus + hoverBoost)

        let bgRed = (20.0 + 10.0 * glow) / 255.0
        let bgGreen = (22.0 + 10.0 * glow) / 255.0
        let bgBlue = (30.0 + 11.0 * glow) / 255.0
        let bgOpacity = 0.76 + 0.14 * clampedFocus + (isHovered ? 0.04 : 0.0)

        return content()
            .padding(.horizontal, 14)
            .frame(width: cardWidth, height: cardHeight, alignment: .leading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(Color(red: bgRed, green: bgGreen, blue: bgBlue).opacity(bgOpacity))
                    // Subtle warm amber internal top sheen as card rolls into center focus
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    OSTheme.brandOrange.opacity(0.11 * clampedFocus),
                                    Color.white.opacity(0.04 * glow),
                                    Color.clear
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            )
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.13 + 0.52 * glow),
                                OSTheme.brandOrange.opacity(0.05 + 0.80 * clampedFocus),
                                Color.white.opacity(0.10 + 0.22 * glow)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0 + 0.65 * clampedFocus
                    )
            )
            .shadow(
                color: OSTheme.brandOrange.opacity(0.24 * clampedFocus),
                radius: CGFloat(4.0 + 14.0 * clampedFocus),
                y: CGFloat(2.0 + 4.0 * clampedFocus)
            )
            .shadow(
                color: Color.black.opacity(0.20 + 0.26 * clampedFocus),
                radius: CGFloat(10.0 + 14.0 * clampedFocus),
                y: CGFloat(4.0 + 6.0 * clampedFocus)
            )
            .contentShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var emptyArcCard: some View {
        arcCardShell(focusWeight: 1.0, isHovered: false) {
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
