import OpenScepterCore
import SwiftUI

struct KeyBindingPageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor
    @ObservedObject var telemetryMonitor: DeviceTelemetryMonitor

    @State private var colorway: ScepterColorway = .cyberOrange
    @State private var drawerControl: ScepterControlID? = nil
    @State private var hoveredControl: ScepterControlID? = nil
    @State private var projectedAnchors: [ScepterControlID: ProjectedAnchorState] = [:]
    @State private var resetCameraToken = UUID()
    @State private var simulatedPressToken: UUID?
    @State private var swapRotation: Double = 0
    @State private var liveSignalText: String?
    @State private var liveSignalWorkItem: DispatchWorkItem?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.telemetryMonitor = coordinator.telemetryMonitor
    }

    private var primaryControl: ScepterControlID {
        ScepterControlID.from(keyCode: configStore.config.triggerKeyCode) ?? .keyA
    }

    private var boundActionCount: Int {
        var count = 0
        if configStore.config.isEnabled { count += 2 } // Hold + Tap on primary button
        if configStore.config.doubleTapAvoidanceEnabled { count += 1 } // Double-tap ⌘A
        if configStore.config.enableCompanionButtons { count += 4 } // B single/double + C single/double
        if configStore.config.touchpadEnabled { count += 1 } // Touchpad active
        return count
    }

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let isDrawerOpen = drawerControl != nil

            ZStack {
                // 1. Full-Bleed Borderless 60fps 3D Faceted Cyber Prism Canvas
                ScepterCyberPrismCanvasView(
                    colorway: colorway,
                    selectedControl: drawerControl,
                    hoveredControl: hoveredControl,
                    touchpadEnabled: configStore.config.touchpadEnabled,
                    isDrawerOpen: isDrawerOpen,
                    resetCameraToken: resetCameraToken,
                    hardwarePulse: coordinator.lastHardwareKeyPulse,
                    simulatedPressToken: simulatedPressToken,
                    onSelectControl: { ctrl in
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            drawerControl = ctrl
                        }
                    },
                    onClickBackground: {
                        if drawerControl != nil {
                            withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                                drawerControl = nil
                            }
                        }
                    },
                    onHoverControl: { ctrl in
                        hoveredControl = ctrl
                    },
                    onUpdateAnchors: { anchors in
                        projectedAnchors = anchors
                    }
                )

                // 2. Architectural Two-Segment Leader Lines + Orange/White 3D Anchor Dots
                Canvas { context, canvasSize in
                    for ctrl in ScepterControlID.allCases {
                        // Hide right-side leader lines cleanly while right slide-over drawer is open
                        if isDrawerOpen && isRightAnnotation(ctrl) { continue }
                        guard let anchor = projectedAnchors[ctrl] else { continue }

                        let labelStub = leaderStubPoint(for: ctrl, in: canvasSize)
                        let isHighlighted = (drawerControl == ctrl || hoveredControl == ctrl)
                        let isRight = isRightAnnotation(ctrl)
                        let bendX = isRight ? (labelStub.x - 28) : (labelStub.x + 28)

                        var path = Path()
                        path.move(to: labelStub)
                        path.addLine(to: CGPoint(x: bendX, y: labelStub.y))
                        path.addLine(to: anchor.point)

                        let lineColor: Color = isHighlighted
                            ? OSTheme.brandOrange.opacity(anchor.isOccluded ? 0.45 : 0.95)
                            : OSTheme.leaderLineGray.opacity(anchor.isOccluded ? 0.35 : 0.90)

                        context.stroke(
                            path,
                            with: .color(lineColor),
                            style: StrokeStyle(
                                lineWidth: isHighlighted ? 1.5 : 1.0,
                                lineCap: .round,
                                lineJoin: .round,
                                dash: anchor.isOccluded ? [3, 3] : []
                            )
                        )

                        // 8pt vibrant orange dot + 2.5pt pure white outer ring right on 3D surface anchor
                        let outerDiameter: CGFloat = 13.0 // 8pt core + 2.5pt ring on each side
                        let innerDiameter: CGFloat = 8.0
                        let outerRect = CGRect(
                            x: anchor.point.x - outerDiameter / 2,
                            y: anchor.point.y - outerDiameter / 2,
                            width: outerDiameter,
                            height: outerDiameter
                        )
                        let innerRect = CGRect(
                            x: anchor.point.x - innerDiameter / 2,
                            y: anchor.point.y - innerDiameter / 2,
                            width: innerDiameter,
                            height: innerDiameter
                        )

                        context.fill(
                            Path(ellipseIn: outerRect),
                            with: .color(Color.white.opacity(anchor.isOccluded ? 0.55 : 0.98))
                        )
                        context.fill(
                            Path(ellipseIn: innerRect),
                            with: .color(OSTheme.brandOrange.opacity(anchor.isOccluded ? 0.45 : 1.0))
                        )
                    }
                }
                .allowsHitTesting(false)

                // 3. Five Open Borderless Annotation Groups directly on #F4F5F7
                // Left-Top: Button B | Left-Bottom: Button A (matches real CAD pose G!)
                annotationGroup(for: .keyB)
                    .position(annotationCenter(for: .keyB, in: size))

                annotationGroup(for: .keyA)
                    .position(annotationCenter(for: .keyA, in: size))

                // Right-Side Annotations (fade smoothly when slide-over drawer opens)
                if !isDrawerOpen {
                    annotationGroup(for: .keyC)
                        .position(annotationCenter(for: .keyC, in: size))
                        .transition(.opacity)

                    annotationGroup(for: .wheel)
                        .position(annotationCenter(for: .wheel, in: size))
                        .transition(.opacity)

                    annotationGroup(for: .touch)
                        .position(annotationCenter(for: .touch, in: size))
                        .transition(.opacity)
                }

                // 4. Top-Center Floating White Capsule Toolbar
                VStack {
                    topFloatingToolbar
                        .padding(.top, 22)
                    Spacer()
                    bottomColorwayPillDock
                        .padding(.bottom, 22)
                }
                .frame(maxWidth: .infinity)
                .offset(x: isDrawerOpen ? -140 : 0)
                .animation(.spring(response: 0.34, dampingFraction: 0.85), value: isDrawerOpen)

                // 5. Right Slide-Over Inspector Drawer (Hidden by default!)
                if let activeControl = drawerControl {
                    HStack {
                        Spacer()
                        slideOverInspectorDrawer(for: activeControl)
                            .padding(.top, 14)
                            .padding(.trailing, 14)
                            .padding(.bottom, 14)
                    }
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.32, dampingFraction: 0.86), value: drawerControl)
        }
        .onChange(of: telemetryMonitor.lastGestureToken) { _, _ in
            guard let evt = telemetryMonitor.lastGestureEvent else { return }
            liveSignalWorkItem?.cancel()
            liveSignalText = "⚡ 收到真机信号：\(evt.button.displayName) · \(evt.gesture.displayName)"
            let work = DispatchWorkItem {
                liveSignalText = nil
            }
            liveSignalWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
        }
    }

    // MARK: - Top Floating White Capsule Toolbar

    private var topFloatingToolbar: some View {
        HStack(spacing: 12) {
            if let liveSignalText {
                Text(liveSignalText)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                    .transition(.opacity)
            } else {
                HStack(spacing: 6) {
                    Text("//")
                        .font(.system(size: 12, weight: .black, design: .monospaced))
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("已绑定 \(boundActionCount)/8")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                }
            }

            Rectangle()
                .fill(Color(hex: 0xE5E7EB))
                .frame(width: 1, height: 14)

            Button {
                resetAllBindings()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 11, weight: .semibold))
                    Text("全部重置")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundStyle(OSTheme.inkSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .frame(height: 36)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white)
        )
        .shadow(color: Color.black.opacity(0.055), radius: 12, y: 3)
        .animation(.easeOut(duration: 0.18), value: liveSignalText)
    }

    // MARK: - Bottom 4-Colorway Pill Dock

    private var bottomColorwayPillDock: some View {
        HStack(spacing: 10) {
            ForEach(ScepterColorway.allCases) { scheme in
                let isSelected = colorway == scheme
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        colorway = scheme
                    }
                } label: {
                    ZStack {
                        if isSelected {
                            Circle()
                                .strokeBorder(Color.white, lineWidth: 2.2)
                                .frame(width: 20, height: 20)
                                .shadow(color: Color.black.opacity(0.12), radius: 2, y: 1)
                        }
                        Circle()
                            .fill(scheme.swatchColor)
                            .frame(width: 14, height: 14)
                            .overlay(
                                Circle().strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                            )
                    }
                    .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help(scheme.rawValue)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(
            Capsule(style: .continuous)
                .fill(OSTheme.swatchDockBg)
        )
    }

    // MARK: - Five Open Borderless Annotation Groups

    private func annotationGroup(for ctrl: ScepterControlID) -> some View {
        let isHovered = hoveredControl == ctrl
        let isSelected = drawerControl == ctrl

        return VStack(alignment: .leading, spacing: 7) {
            // Header row: geometric orange icon + 18pt semibold title (+ black switch for touchpad)
            HStack(spacing: 8) {
                controlGeometricIcon(for: ctrl)
                Text(ctrl.label)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isHovered || isSelected ? OSTheme.brandOrange : OSTheme.inkPrimary)

                if ctrl == .touch {
                    BlackCapsuleSwitch(isOn: $configStore.config.touchpadEnabled) { _ in
                        coordinator.saveConfiguration()
                    }
                    .padding(.leading, 4)
                }
            }

            // Action detail rows
            switch ctrl {
            case .keyB:
                if primaryControl == .keyB {
                    primaryVoiceAnnotationRows(includeDoubleA: false)
                } else if configStore.config.enableCompanionButtons {
                    HStack(spacing: 6) {
                        GestureDotPrefix(.single)
                        KeycapBadge("Enter")
                    }
                    HStack(spacing: 6) {
                        GestureDotPrefix(.double)
                        KeycapBadge("⌥")
                        KeycapBadge("Enter")
                    }
                } else {
                    Text("副键快捷动作未启用")
                        .font(.system(size: 12))
                        .foregroundStyle(OSTheme.inkMuted)
                }

            case .keyC:
                if primaryControl == .keyC {
                    primaryVoiceAnnotationRows(includeDoubleA: false)
                } else if configStore.config.enableCompanionButtons {
                    HStack(spacing: 6) {
                        GestureDotPrefix(.single)
                        KeycapBadge("delete")
                    }
                    HStack(spacing: 6) {
                        GestureDotPrefix(.double)
                        KeycapBadge("⌘")
                        KeycapBadge("Z")
                    }
                } else {
                    Text("副键快捷动作未启用")
                        .font(.system(size: 12))
                        .foregroundStyle(OSTheme.inkMuted)
                }

            case .keyA:
                if primaryControl == .keyA {
                    primaryVoiceAnnotationRows(includeDoubleA: true)
                } else {
                    HStack(spacing: 6) {
                        GestureDotPrefix(.single)
                        Text("点击设为语音主键")
                            .font(.system(size: 12))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                }

            case .wheel:
                if primaryControl == .wheel {
                    primaryVoiceAnnotationRows(includeDoubleA: false)
                } else {
                    HStack(spacing: 6) {
                        GestureDotPrefix(.single)
                        Text("滚动浏览 / 快捷触发")
                            .font(.system(size: 12.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                }
                settingsChevronLink(for: .wheel)

            case .touch:
                settingsChevronLink(for: .touch)
            }
        }
        .frame(width: ctrl == .keyA ? 228 : 178, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                drawerControl = ctrl
            }
        }
        .onHover { inside in
            hoveredControl = inside ? ctrl : (hoveredControl == ctrl ? nil : hoveredControl)
        }
    }

    @ViewBuilder
    private func primaryVoiceAnnotationRows(includeDoubleA: Bool) -> some View {
        let swapped = configStore.config.swapHoldAndTapActions
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                GestureDotPrefix(swapped ? .single : .long)
                // Mini dark mic circle + 语音输入
                ZStack {
                    Circle().fill(OSTheme.inkPrimary).frame(width: 16, height: 16)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text(swapped ? "语音输入 (单击)" : "语音输入 (长按)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()
            }

            HStack(spacing: 5) {
                Text("+")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(OSTheme.inkMuted)
                    .frame(width: 14, alignment: .center)
                // Mini orange robot icon + 智能嘴替
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(OSTheme.brandOrange)
                    .frame(width: 16, height: 16)
                    .overlay(
                        RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                            .fill(OSTheme.inkPrimary)
                            .frame(width: 11, height: 7)
                            .overlay(
                                HStack(spacing: 2.5) {
                                    Rectangle().fill(Color.white).frame(width: 2, height: 3.2)
                                    Rectangle().fill(Color.white).frame(width: 2, height: 3.2)
                                }
                            )
                    )
                Text(swapped ? "智能嘴替 (长按)" : "智能嘴替 (单击)")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()
            }

            if includeDoubleA {
                HStack(spacing: 6) {
                    GestureDotPrefix(.double)
                    KeycapBadge("⌘", dimmed: !configStore.config.doubleTapAvoidanceEnabled)
                    KeycapBadge("A", dimmed: !configStore.config.doubleTapAvoidanceEnabled)
                }
            }
        }
    }

    private func settingsChevronLink(for ctrl: ScepterControlID) -> some View {
        Button {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                drawerControl = ctrl
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "gearshape")
                    .font(.system(size: 11, weight: .medium))
                Text("设置 ›")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(OSTheme.inkSecondary)
        }
        .buttonStyle(.plain)
    }

    /// Signature orange geometric keycap icons matching each physical facet shape.
    @ViewBuilder
    private func controlGeometricIcon(for ctrl: ScepterControlID) -> some View {
        switch ctrl {
        case .keyB:
            // Sloped roof keycap
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(OSTheme.brandOrange)
                .frame(width: 16, height: 8)
                .rotationEffect(.degrees(-18))
                .frame(width: 18, height: 18)
        case .keyC:
            // Vertical left-wall capsule keycap
            Capsule(style: .continuous)
                .fill(OSTheme.brandOrange)
                .frame(width: 7, height: 16)
                .frame(width: 18, height: 18)
        case .keyA:
            // 45° upper-right shoulder sloped keycap
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(OSTheme.brandOrange)
                .frame(width: 16, height: 8)
                .rotationEffect(.degrees(42))
                .frame(width: 18, height: 18)
        case .wheel:
            // Half-disc protruding scroll wheel icon
            Circle()
                .trim(from: 0.25, to: 0.75)
                .fill(OSTheme.brandOrange)
                .rotationEffect(.degrees(180))
                .frame(width: 15, height: 15)
                .frame(width: 18, height: 18)
        case .touch:
            // Rounded rectangle touchpad icon
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(OSTheme.brandOrange, lineWidth: 2)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(OSTheme.brandOrange.opacity(0.18)))
                .frame(width: 14, height: 17)
                .frame(width: 18, height: 18)
        }
    }

    // MARK: - Spatial Annotation Coordinates & Leader Stub Geometry

    private func isRightAnnotation(_ ctrl: ScepterControlID) -> Bool {
        switch ctrl {
        case .keyB, .keyA: return false
        case .keyC, .wheel, .touch: return true
        }
    }

    private func annotationCenter(for ctrl: ScepterControlID, in size: CGSize) -> CGPoint {
        let leftX = max(124, size.width * 0.16)
        let rightX = min(size.width - 118, size.width * 0.84)

        switch ctrl {
        case .keyB:
            return CGPoint(x: leftX, y: size.height * 0.25)
        case .keyA:
            return CGPoint(x: leftX + 12, y: size.height * 0.63)
        case .keyC:
            return CGPoint(x: rightX, y: size.height * 0.24)
        case .wheel:
            return CGPoint(x: rightX, y: size.height * 0.49)
        case .touch:
            return CGPoint(x: rightX, y: size.height * 0.74)
        }
    }

    private func leaderStubPoint(for ctrl: ScepterControlID, in size: CGSize) -> CGPoint {
        let center = annotationCenter(for: ctrl, in: size)
        switch ctrl {
        case .keyB:
            return CGPoint(x: center.x + 82, y: center.y - 18)
        case .keyA:
            return CGPoint(x: center.x + 106, y: center.y - 30)
        case .keyC:
            return CGPoint(x: center.x - 84, y: center.y - 18)
        case .wheel:
            return CGPoint(x: center.x - 84, y: center.y - 16)
        case .touch:
            return CGPoint(x: center.x - 84, y: center.y - 10)
        }
    }

    // MARK: - Right Slide-Over Inspector Drawer (310pt pure white floating card)

    private func slideOverInspectorDrawer(for ctrl: ScepterControlID) -> some View {
        let isPrimary = (primaryControl == ctrl)

        return VStack(alignment: .leading, spacing: 0) {
            // Drawer Header
            HStack(spacing: 10) {
                controlGeometricIcon(for: ctrl)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(ctrl.label) 设置")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text(isPrimary ? "当前主语音与智能嘴替触发键（\(ctrl.keyBadge)）" : "物理硬件映射：\(ctrl.keyBadge)")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkSecondary)
                }
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                        drawerControl = nil
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 26, height: 26)
                        .background(OSTheme.windowBg, in: Circle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider().overlay(OSTheme.cardBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if ctrl == .touch {
                        touchpadDrawerSection
                    } else if isPrimary {
                        primaryVoiceDrawerSection
                    } else {
                        secondaryButtonDrawerSection(for: ctrl)
                    }

                    // 3D Press Preview button for every interactive button
                    if ctrl != .touch {
                        Button {
                            simulatedPressToken = UUID()
                        } label: {
                            HStack {
                                Image(systemName: "hand.point.up.left.fill")
                                Text("模拟 3D 按压预览")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(CoralPillButtonStyle())
                    }
                }
                .padding(18)
            }
        }
        .frame(width: 310)
        .frame(maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 22, y: 6)
    }

    private var primaryVoiceDrawerSection: some View {
        let swapped = configStore.config.swapHoldAndTapActions
        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)

        return VStack(alignment: .leading, spacing: 14) {
            // Dual-Action 180° Swap Card
            VStack(alignment: .leading, spacing: 10) {
                Text("语音输入 ⇄ 智能嘴替")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)

                ZStack {
                    VStack(spacing: 8) {
                        drawerActionTile(
                            badge: "长按 \(keyName)",
                            title: swapped ? "智能嘴替（按住指令）" : "语音输入（按住直输）",
                            icon: swapped ? "sparkles" : "mic.fill",
                            tint: swapped ? OSTheme.auraPurple : OSTheme.brandOrange
                        )
                        drawerActionTile(
                            badge: "单击 \(keyName)",
                            title: swapped ? "语音输入（单击直输）" : "智能嘴替（改写/生成）",
                            icon: swapped ? "mic.fill" : "sparkles",
                            tint: swapped ? OSTheme.brandOrange : OSTheme.auraPurple
                        )
                    }

                    Button {
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.72)) {
                            swapRotation += 180
                            configStore.config.swapHoldAndTapActions.toggle()
                        }
                        coordinator.saveConfiguration()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .rotationEffect(.degrees(swapRotation))
                            .frame(width: 30, height: 30)
                            .background(Color.white, in: Circle())
                            .overlay(Circle().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1.2))
                            .shadow(color: OSTheme.brandOrange.opacity(0.18), radius: 6, y: 2)
                    }
                    .buttonStyle(.plain)
                    .help("一键互换长按与单击功能")
                }
            }

            Divider().overlay(OSTheme.cardBorder)

            Toggle("启用全局语音/嘴替拦截", isOn: $configStore.config.isEnabled)
                .toggleStyle(.switch)
                .tint(OSTheme.brandOrange)
                .font(.system(size: 12.5, weight: .medium))
                .onChange(of: configStore.config.isEnabled) { _, _ in
                    coordinator.saveConfiguration()
                }

            Toggle(isOn: $configStore.config.doubleTapAvoidanceEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("双击 ⌘A 全选支持与避让")
                        .font(.system(size: 12.5, weight: .medium))
                    Text("按键 A 双击合成 ⌘A 全选")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkSecondary)
                }
            }
            .toggleStyle(.switch)
            .tint(OSTheme.brandOrange)
            .onChange(of: configStore.config.doubleTapAvoidanceEnabled) { _, _ in
                coordinator.saveConfiguration()
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("长按判定阈值")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Text("\(configStore.config.holdThresholdMs) ms")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                }
                Slider(
                    value: Binding(
                        get: { Double(min(400, max(150, configStore.config.holdThresholdMs))) },
                        set: {
                            configStore.config.holdThresholdMs = Int($0)
                            coordinator.saveConfiguration()
                        }
                    ),
                    in: 150...400,
                    step: 10
                )
                .tint(OSTheme.brandOrange)
            }

            Divider().overlay(OSTheme.cardBorder)

            // Custom keyboard trigger recorder
            VStack(alignment: .leading, spacing: 8) {
                Text("自定义键盘备用触发键")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkSecondary)
                HStack {
                    Text(
                        hotkeyInterceptor.isRecordingHotkey
                            ? "请按键 (Esc 取消)…"
                            : "\(KeyCodeNames.name(for: configStore.config.triggerKeyCode)) (\(configStore.config.triggerKeyCode))"
                    )
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(OSTheme.cardBorder, lineWidth: 1))

                    Spacer()

                    Button(hotkeyInterceptor.isRecordingHotkey ? "取消" : "录制改键") {
                        if hotkeyInterceptor.isRecordingHotkey {
                            hotkeyInterceptor.cancelKeyRecording()
                        } else {
                            hotkeyInterceptor.beginKeyRecording { newCode in
                                configStore.config.triggerKeyCode = newCode
                                coordinator.saveConfiguration()
                            }
                        }
                    }
                    .buttonStyle(CoralPillButtonStyle())
                }
            }
        }
    }

    private func secondaryButtonDrawerSection(for ctrl: ScepterControlID) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text("当前手势映射")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)

                switch ctrl {
                case .keyB:
                    HStack(spacing: 8) {
                        Text("单击").font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary).frame(width: 34, alignment: .leading)
                        KeycapBadge("Enter")
                        Text("确认 / 换行").font(.system(size: 11.5)).foregroundStyle(OSTheme.inkMuted)
                    }
                    HStack(spacing: 8) {
                        Text("双击").font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary).frame(width: 34, alignment: .leading)
                        KeycapBadge("⌥")
                        KeycapBadge("Enter")
                        Text("软换行").font(.system(size: 11.5)).foregroundStyle(OSTheme.inkMuted)
                    }
                case .keyC:
                    HStack(spacing: 8) {
                        Text("单击").font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary).frame(width: 34, alignment: .leading)
                        KeycapBadge("delete")
                        Text("退格删除").font(.system(size: 11.5)).foregroundStyle(OSTheme.inkMuted)
                    }
                    HStack(spacing: 8) {
                        Text("双击").font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary).frame(width: 34, alignment: .leading)
                        KeycapBadge("⌘")
                        KeycapBadge("Z")
                        Text("撤销上一步").font(.system(size: 11.5)).foregroundStyle(OSTheme.inkMuted)
                    }
                case .wheel:
                    Text("默认用于页面自然滚动浏览；也可以将其一键设为主语音/智能嘴替触发键。")
                        .font(.system(size: 12))
                        .foregroundStyle(OSTheme.inkSecondary)
                case .keyA, .touch:
                    EmptyView()
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if ctrl == .keyB || ctrl == .keyC {
                Toggle(isOn: $configStore.config.enableCompanionButtons) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用机身副键快捷动作")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("B 键回车 · C 键退格与 ⌘Z 撤销")
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                }
                .toggleStyle(.switch)
                .tint(OSTheme.brandOrange)
                .onChange(of: configStore.config.enableCompanionButtons) { _, _ in
                    coordinator.saveConfiguration()
                }
            }

            Divider().overlay(OSTheme.cardBorder)

            if let targetCode = ctrl.keyCode {
                Button {
                    configStore.config.triggerKeyCode = targetCode
                    coordinator.saveConfiguration()
                } label: {
                    HStack {
                        Image(systemName: "mic.badge.plus")
                        Text("将此实体键设为主语音/嘴替触发键")
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(BrandOrangePillButtonStyle())
            }
        }
    }

    private var touchpadDrawerSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("正面电容触控板")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text(configStore.config.touchpadEnabled ? "当前已开启" : "当前已静默关闭")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkSecondary)
                }
                Spacer()
                BlackCapsuleSwitch(isOn: $configStore.config.touchpadEnabled) { _ in
                    coordinator.saveConfiguration()
                }
            }
            .padding(14)
            .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            Text("正面大面积齐平电容触控板支持原机指针与滑动手势；关闭时 3D 机身触控区同步呈现低亮静默状态。")
                .font(.system(size: 12))
                .foregroundStyle(OSTheme.inkSecondary)
                .lineSpacing(3)
        }
    }

    private func drawerActionTile(badge: String, title: String, icon: String, tint: Color) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1.5) {
                Text(badge)
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)
            }
            Spacer()
        }
        .padding(10)
        .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(OSTheme.cardBorder, lineWidth: 1))
    }

    private func resetAllBindings() {
        configStore.config.triggerKeyCode = KeyCodeNames.f17
        configStore.config.swapHoldAndTapActions = false
        configStore.config.doubleTapAvoidanceEnabled = true
        configStore.config.doubleTapAvoidanceMs = 180
        configStore.config.holdThresholdMs = 240
        configStore.config.enableCompanionButtons = true
        configStore.config.touchpadEnabled = true
        configStore.config.isEnabled = true
        coordinator.saveConfiguration()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            drawerControl = nil
        }
        resetCameraToken = UUID()
    }
}
