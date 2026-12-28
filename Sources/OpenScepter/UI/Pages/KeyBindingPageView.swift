import OpenScepterCore
import SwiftUI

private enum DrawerGestureSlot: String, CaseIterable, Identifiable {
    case single
    case double
    case longPress

    var id: String { rawValue }

    var title: String {
        switch self {
        case .single: return "单击"
        case .double: return "双击"
        case .longPress: return "长按"
        }
    }

    var dotKind: GestureDotPrefix.Kind {
        switch self {
        case .single: return .single
        case .double: return .double
        case .longPress: return .long
        }
    }
}

private enum BoundActionCategory: String, CaseIterable, Identifiable {
    case voiceDictation = "语音输入"
    case mouthpiece = "智能嘴替"
    case aiSessionSwitcher = "大模型会话切换"
    case windowSwitcher = "应用窗口切换"
    case skillQuickPicker = "技能快捷预选"
    case keyboardShortcut = "自定义快捷键"
    case none = "无动作"

    var id: String { rawValue }

    var iconName: String {
        switch self {
        case .voiceDictation: return "mic.fill"
        case .mouthpiece: return "sparkles"
        case .aiSessionSwitcher: return "rectangle.stack.badge.play"
        case .windowSwitcher: return "macwindow.on.rectangle"
        case .skillQuickPicker: return "bolt.fill"
        case .keyboardShortcut: return "keyboard"
        case .none: return "minus.circle"
        }
    }

    static func from(_ action: ScepterBoundAction) -> BoundActionCategory {
        switch action {
        case .voiceDictation: return .voiceDictation
        case .mouthpiece: return .mouthpiece
        case .aiSessionSwitcher: return .aiSessionSwitcher
        case .windowSwitcher: return .windowSwitcher
        case .skillQuickPicker: return .skillQuickPicker
        case .keyboardShortcut: return .keyboardShortcut
        case .none: return .none
        }
    }
}

private struct RecordingTarget: Equatable {
    let control: ScepterControlID
    let slot: DrawerGestureSlot
}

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
    @State private var recentSignalTrail: [(timestamp: CFAbsoluteTime, text: String)] = []
    @State private var liveSignalWorkItem: DispatchWorkItem?
    @State private var recordingTarget: RecordingTarget? = nil
    @State private var isRecordingAISwitcherShortcut: Bool = false

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.telemetryMonitor = coordinator.telemetryMonitor
    }

    private var boundActionCount: Int {
        configStore.config.totalActiveBindingCount
    }

    @State private var previewHardware = false

    var body: some View {
        Group {
            if coordinator.isKeyboardFirstMode && !previewHardware {
                ScrollView {
                    KeyboardWorkbench(coordinator: coordinator) {
                        if coordinator.isWhisPromptHardwareConnected {
                            coordinator.switchToUSBHardwareMode()
                        } else {
                            previewHardware = true
                        }
                    }
                    .padding(24)
                    CompletionPopupSettingsCard(configStore: configStore, coordinator: coordinator)
                        .padding(.horizontal, 24)
                        .padding(.bottom, 24)
                }
            } else {
                hardwareStage
            }
        }
        .onChange(of: coordinator.isWhisPromptHardwareConnected) { _, _ in
            previewHardware = false
            drawerControl = nil
            hoveredControl = nil
        }
    }

    private var hardwareStage: some View {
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
                        stopShortcutRecordingIfNeeded()
                        withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                            drawerControl = ctrl
                        }
                    },
                    onClickBackground: {
                        stopShortcutRecordingIfNeeded()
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
                        let outerDiameter: CGFloat = 13.0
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

                // 3. Five Open Borderless Annotation Groups directly on #F4F5F7 (zero crossing layout)
                // Left-Top: Button B | Left-Bottom: Button C (stay visible when right drawer opens)
                annotationGroup(for: .keyB)
                    .position(annotationCenter(for: .keyB, in: size))

                annotationGroup(for: .keyC)
                    .position(annotationCenter(for: .keyC, in: size))

                // Right-Side Annotations: Button A (top), Wheel (middle), Touchpad (bottom)
                if !isDrawerOpen {
                    annotationGroup(for: .keyA)
                        .position(annotationCenter(for: .keyA, in: size))
                        .transition(.opacity)

                    annotationGroup(for: .wheel)
                        .position(annotationCenter(for: .wheel, in: size))
                        .transition(.opacity)

                    annotationGroup(for: .touch)
                        .position(annotationCenter(for: .touch, in: size))
                        .transition(.opacity)
                }

                // 4. Top-Center Floating White Capsule Toolbar & Bottom 4-Colorway Dock
                VStack {
                    topFloatingToolbar
                        .padding(.top, 22)
                    Spacer()
                    bottomColorwayPillDock
                        .padding(.bottom, 22)
                }
                .frame(maxWidth: .infinity)
                .offset(x: isDrawerOpen ? -146 : 0)
                .animation(.spring(response: 0.34, dampingFraction: 0.85), value: isDrawerOpen)

                // 5. Right Slide-Over Inspector Drawer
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
            let now = CFAbsoluteTimeGetCurrent()
            recentSignalTrail = recentSignalTrail.filter { now - $0.timestamp <= 1.5 }
            let entryText = "\(evt.button.displayName) (\(evt.gesture.displayName))"
            if recentSignalTrail.last?.text != entryText {
                recentSignalTrail.append((timestamp: now, text: entryText))
                if recentSignalTrail.count > 3 {
                    recentSignalTrail.removeFirst(recentSignalTrail.count - 3)
                }
            }
            liveSignalText = "⚡ 收到真机信号：" + recentSignalTrail.map(\.text).joined(separator: " → ")
            let work = DispatchWorkItem {
                liveSignalText = nil
                recentSignalTrail = []
            }
            liveSignalWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: work)
        }
        .onChange(of: hotkeyInterceptor.isRecordingShortcut) { _, isRec in
            if !isRec {
                recordingTarget = nil
                isRecordingAISwitcherShortcut = false
            }
        }
        .onDisappear {
            stopShortcutRecordingIfNeeded()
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
                    Text("已绑定 \(boundActionCount)/13")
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

            Divider().frame(height: 14)
            Button {
                if previewHardware { previewHardware = false }
                else { coordinator.enableStandaloneKeyboardMode() }
            } label: {
                Label(previewHardware ? "返回键盘控制台" : "键盘备用", systemImage: "keyboard")
                    .font(.system(size: 12, weight: .medium))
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

    private func hardwareButton(for ctrl: ScepterControlID) -> ScepterHardwareButton? {
        switch ctrl {
        case .keyA: return .buttonA
        case .keyB: return .buttonB
        case .keyC: return .buttonC
        case .wheel: return .wheel
        case .touch: return nil
        }
    }

    private func annotationGroup(for ctrl: ScepterControlID) -> some View {
        let isHovered = hoveredControl == ctrl
        let isSelected = drawerControl == ctrl

        return VStack(alignment: .leading, spacing: 6) {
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

            if let hwBtn = hardwareButton(for: ctrl) {
                let bindings = configStore.config.bindings(for: hwBtn)
                dynamicButtonAnnotationRows(bindings: bindings, control: ctrl)
            } else {
                settingsChevronLink(for: .touch)
            }
        }
        .frame(width: ctrl == .keyA ? 214 : 186, alignment: .leading)
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            stopShortcutRecordingIfNeeded()
            withAnimation(.spring(response: 0.34, dampingFraction: 0.84)) {
                drawerControl = ctrl
            }
        }
        .onHover { inside in
            hoveredControl = inside ? ctrl : (hoveredControl == ctrl ? nil : hoveredControl)
        }
    }

    @ViewBuilder
    private func dynamicButtonAnnotationRows(bindings: ButtonGestureBindings, control: ScepterControlID) -> some View {
        let orderedSlots: [(DrawerGestureSlot, ScepterBoundAction)] = {
            if control == .keyA {
                // Show longPress first on A (voice dictation), then single (mouthpiece), then double (⌘A)
                return [
                    (.longPress, bindings.longPress),
                    (.single, bindings.single),
                    (.double, bindings.double)
                ]
            }
            return [
                (.single, bindings.single),
                (.double, bindings.double),
                (.longPress, bindings.longPress)
            ]
        }()

        let activeSlots = orderedSlots.filter { $0.1 != .none }
        if activeSlots.isEmpty {
            Text("点击配置自定义改键")
                .font(.system(size: 12))
                .foregroundStyle(OSTheme.inkMuted)
        } else {
            VStack(alignment: .leading, spacing: 5.5) {
                ForEach(activeSlots, id: \.0.id) { slot, action in
                    annotationActionRow(slot: slot, action: action)
                }
            }
        }

        if control == .wheel && configStore.config.reverseNormalWheelDirection {
            let active = configStore.config.shouldReverseNormalWheel(isHardwareConnected: coordinator.isWhisPromptHardwareConnected)
            Label(active ? "自然方向已开启" : "自然方向已暂停", systemImage: "arrow.up.arrow.down")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(active ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(active ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: Capsule())
        }
    }

    @ViewBuilder
    private func annotationActionRow(slot: DrawerGestureSlot, action: ScepterBoundAction) -> some View {
        HStack(spacing: 5.5) {
            GestureDotPrefix(slot.dotKind)
            switch action {
            case .voiceDictation:
                ZStack {
                    Circle().fill(OSTheme.inkPrimary).frame(width: 16, height: 16)
                    Image(systemName: "mic.fill")
                        .font(.system(size: 8.5, weight: .bold))
                        .foregroundStyle(.white)
                }
                Text("语音输入 (\(slot.title))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()

            case .mouthpiece:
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
                Text("智能嘴替 (\(slot.title))")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()

            case .aiSessionSwitcher:
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(OSTheme.auraBlue.opacity(0.16))
                        .frame(width: 16, height: 16)
                    Image(systemName: "sparkles")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(OSTheme.auraBlue)
                }
                Text("大模型会话")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()

            case .windowSwitcher:
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(OSTheme.inkPrimary.opacity(0.08))
                        .frame(width: 16, height: 16)
                    Image(systemName: "macwindow.on.rectangle")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                }
                Text("应用窗口切换")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()

            case .skillQuickPicker:
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(OSTheme.brandOrangeSoftBg)
                        .frame(width: 16, height: 16)
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(OSTheme.brandOrange)
                }
                Text("技能切换")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .fixedSize()

            case .keyboardShortcut(let shortcut):
                HStack(spacing: 4) {
                    ForEach(Array(shortcut.keycapBadges.enumerated()), id: \.offset) { _, badge in
                        KeycapBadge(badge)
                    }
                }

            case .none:
                EmptyView()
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
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(OSTheme.brandOrange)
                .frame(width: 16, height: 8)
                .rotationEffect(.degrees(-18))
                .frame(width: 18, height: 18)
        case .keyC:
            Capsule(style: .continuous)
                .fill(OSTheme.brandOrange)
                .frame(width: 7, height: 16)
                .frame(width: 18, height: 18)
        case .keyA:
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(OSTheme.brandOrange)
                .frame(width: 16, height: 8)
                .rotationEffect(.degrees(42))
                .frame(width: 18, height: 18)
        case .wheel:
            Circle()
                .trim(from: 0.25, to: 0.75)
                .fill(OSTheme.brandOrange)
                .rotationEffect(.degrees(180))
                .frame(width: 15, height: 15)
                .frame(width: 18, height: 18)
        case .touch:
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(OSTheme.brandOrange, lineWidth: 2)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(OSTheme.brandOrange.opacity(0.18)))
                .frame(width: 14, height: 17)
                .frame(width: 18, height: 18)
        }
    }

    // MARK: - Spatial Annotation Coordinates & Leader Stub Geometry (Official 1:1 Zero-Crossing Layout)

    private func isRightAnnotation(_ ctrl: ScepterControlID) -> Bool {
        ScepterStageLayoutSpec.isRightAnnotation(stageKey: ctrl.stageControlKey)
    }

    private func annotationCenter(for ctrl: ScepterControlID, in size: CGSize) -> CGPoint {
        let leftX = max(126, size.width * 0.16)
        let rightX = min(size.width - 122, size.width * 0.84)

        switch ctrl {
        case .keyB:
            return CGPoint(x: leftX, y: size.height * 0.25)
        case .keyC:
            return CGPoint(x: leftX, y: size.height * 0.63)
        case .keyA:
            return CGPoint(x: rightX - 6, y: size.height * 0.24)
        case .wheel:
            return CGPoint(x: rightX, y: size.height * 0.51)
        case .touch:
            return CGPoint(x: rightX, y: size.height * 0.76)
        }
    }

    private func leaderStubPoint(for ctrl: ScepterControlID, in size: CGSize) -> CGPoint {
        let center = annotationCenter(for: ctrl, in: size)
        switch ctrl {
        case .keyB:
            return CGPoint(x: center.x + 86, y: center.y - 18)
        case .keyC:
            return CGPoint(x: center.x + 86, y: center.y - 18)
        case .keyA:
            return CGPoint(x: center.x - 102, y: center.y - 22)
        case .wheel:
            return CGPoint(x: center.x - 90, y: center.y - 14)
        case .touch:
            return CGPoint(x: center.x - 90, y: center.y - 10)
        }
    }

    // MARK: - Right Slide-Over Inspector Drawer (324pt pure white floating card)

    private func slideOverInspectorDrawer(for ctrl: ScepterControlID) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Drawer Header
            HStack(spacing: 10) {
                controlGeometricIcon(for: ctrl)
                VStack(alignment: .leading, spacing: 1) {
                    Text("\(ctrl.label) 自定义改键")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text(ctrl == .touch ? "正面电容触控区域" : "全手势自由映射 · 备用键码 \(ctrl.keyBadge)")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkSecondary)
                }
                Spacer()
                Button {
                    stopShortcutRecordingIfNeeded()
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
                VStack(alignment: .leading, spacing: 14) {
                    if let hwBtn = hardwareButton(for: ctrl) {
                        buttonGestureEditorSection(for: ctrl, button: hwBtn)
                    } else {
                        touchpadDrawerSection
                    }

                    if ctrl != .touch {
                        if ctrl == .wheel {
                            WheelDirectionCard(configStore: configStore, applyConfiguration: coordinator.applyConfiguration)
                            CompletionPopupSettingsCard(configStore: configStore, coordinator: coordinator)
                        }

                        if ctrl == .keyB || ctrl == .keyC {
                            HStack(alignment: .top, spacing: 8) {
                                Text("💡")
                                    .font(.system(size: 12))
                                Text("技能快捷切换：长按 C 键唤出顶部技能胶囊，单击 C 循环切技能，随后按住 A 键说话松手直接生效（平时单击 C 仍为 0ms 退格）。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(OSTheme.brandOrangeDeep)
                                    .lineSpacing(2.5)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(11)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(OSTheme.warmHintBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1)
                            )
                        }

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
        .frame(width: 324)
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

    private func buttonGestureEditorSection(for ctrl: ScepterControlID, button: ScepterHardwareButton) -> some View {
        let bindings = configStore.config.bindings(for: button)

        return VStack(alignment: .leading, spacing: 12) {
            ForEach(DrawerGestureSlot.allCases) { slot in
                gestureConfigCard(control: ctrl, button: button, slot: slot, action: action(for: slot, in: bindings))
            }

            if bindings.hasBothVoiceAndMouthpiece {
                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.76)) {
                        swapRotation += 180
                        var updated = configStore.config.bindings(for: button)
                        updated.swapVoiceAndMouthpiece()
                        updateButtonBindings(updated, for: button)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11, weight: .bold))
                            .rotationEffect(.degrees(swapRotation))
                        Text("一键互换语音输入 ⇄ 智能嘴替")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(CoralPillButtonStyle())
            }

            HStack(spacing: 8) {
                Button {
                    stopShortcutRecordingIfNeeded()
                    updateButtonBindings(AppConfig.defaultBindings(for: button), for: button)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .semibold))
                        Text("恢复此键默认")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(OSTheme.inkSecondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(OSTheme.cardSubtleBg, in: Capsule())
                    .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)

                Spacer()
            }

            if ctrl == .keyA || bindings.hasVoiceOrMouthpiece {
                Divider().overlay(OSTheme.cardBorder)

                Toggle("启用全局按键与手势监听", isOn: $configStore.config.isEnabled)
                    .toggleStyle(.switch)
                    .tint(OSTheme.brandOrange)
                    .font(.system(size: 12.5, weight: .medium))
                    .onChange(of: configStore.config.isEnabled) { _, _ in
                        coordinator.saveConfiguration()
                    }

                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("键盘通道长按阈值")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Spacer()
                        Text("\(configStore.config.holdThresholdMs) ms")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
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

                if ctrl == .keyA {
                    let hardwareTrigger = configStore.config.triggerKeyCode == KeyCodeNames.rightOption
                        ? KeyCodeNames.f17 : configStore.config.triggerKeyCode
                    VStack(alignment: .leading, spacing: 8) {
                        Text("硬件通道语音触发键")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(OSTheme.inkSecondary)
                        HStack {
                            Text(
                                hotkeyInterceptor.isRecordingHotkey
                                    ? "请按键 (支持右⌥/Esc取消)…"
                                    : "\(KeyCodeNames.name(for: hardwareTrigger)) (\(hardwareTrigger))"
                            )
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OSTheme.inkPrimary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 7))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(OSTheme.cardBorder, lineWidth: 1))

                            Spacer()

                            Button(hotkeyInterceptor.isRecordingHotkey ? "取消" : "录制") {
                                if hotkeyInterceptor.isRecordingHotkey {
                                    hotkeyInterceptor.cancelKeyRecording()
                                } else {
                                    recordingTarget = nil
                                    isRecordingAISwitcherShortcut = false
                                    hotkeyInterceptor.beginKeyRecording { newCode in
                                        configStore.config.triggerKeyCode = newCode == KeyCodeNames.rightOption ? KeyCodeNames.f17 : newCode
                                        coordinator.saveConfiguration()
                                    }
                                }
                            }
                            .buttonStyle(CoralPillButtonStyle())
                        }

                        // Hardware fallback trigger presets
                        HStack(spacing: 6) {
                            ForEach([
                                ("F6", KeyCodeNames.f6),
                                ("F5", KeyCodeNames.f5),
                                ("F17", KeyCodeNames.f17)
                            ], id: \.1) { label, code in
                                let active = hardwareTrigger == code
                                Button {
                                    hotkeyInterceptor.cancelKeyRecording()
                                    configStore.config.triggerKeyCode = code
                                    coordinator.saveConfiguration()
                                } label: {
                                    Text(label)
                                        .font(.system(size: 10.5, weight: active ? .bold : .medium))
                                        .foregroundStyle(active ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule().fill(active ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
                                        )
                                        .overlay(
                                            Capsule().strokeBorder(active ? OSTheme.coralButtonBorder : OSTheme.cardBorder, lineWidth: 0.9)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Divider().overlay(OSTheme.cardBorder).padding(.vertical, 2)

                        // Global AI Session Switcher Keyboard Shortcut
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("大模型会话切换键盘快捷键")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(OSTheme.inkSecondary)
                                Spacer()
                                if let shortcut = configStore.config.aiSessionSwitcherShortcut {
                                    Text(shortcut.displayString)
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundStyle(OSTheme.brandOrangeDeep)
                                } else {
                                    Text("未设置")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(OSTheme.inkMuted)
                                }
                            }

                            HStack(spacing: 6) {
                                Button("设为 ⌥S") {
                                    stopShortcutRecordingIfNeeded()
                                    configStore.config.aiSessionSwitcherShortcut = .optionS
                                    configStore.config.didClearDefaultAISwitcherShortcut = false
                                    coordinator.saveConfiguration()
                                }
                                .buttonStyle(CoralPillButtonStyle())

                                Button(isRecordingAISwitcherShortcut ? "请按键…" : "录制…") {
                                    if isRecordingAISwitcherShortcut {
                                        stopShortcutRecordingIfNeeded()
                                    } else {
                                        recordingTarget = nil
                                        isRecordingAISwitcherShortcut = true
                                        hotkeyInterceptor.beginShortcutRecording { captured in
                                            configStore.config.aiSessionSwitcherShortcut = captured
                                            configStore.config.didClearDefaultAISwitcherShortcut = false
                                            coordinator.saveConfiguration()
                                            isRecordingAISwitcherShortcut = false
                                        }
                                    }
                                }
                                .buttonStyle(CoralPillButtonStyle())

                                if configStore.config.aiSessionSwitcherShortcut != nil {
                                    Button("清除") {
                                        stopShortcutRecordingIfNeeded()
                                        configStore.config.aiSessionSwitcherShortcut = nil
                                        configStore.config.didClearDefaultAISwitcherShortcut = true
                                        coordinator.saveConfiguration()
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(OSTheme.inkMuted)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func gestureConfigCard(
        control: ScepterControlID,
        button: ScepterHardwareButton,
        slot: DrawerGestureSlot,
        action: ScepterBoundAction
    ) -> some View {
        let currentCategory = BoundActionCategory.from(action)
        let isRecordingThisSlot = recordingTarget == RecordingTarget(control: control, slot: slot)
            && hotkeyInterceptor.isRecordingShortcut

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                GestureDotPrefix(slot.dotKind)
                Text(slot.title)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(OSTheme.inkPrimary)

                Spacer()

                Menu {
                    ForEach(BoundActionCategory.allCases) { category in
                        Button {
                            stopShortcutRecordingIfNeeded()
                            let nextAction = defaultAction(for: category, existing: action)
                            setAction(nextAction, for: slot, on: button)
                        } label: {
                            Label(category.rawValue, systemImage: category.iconName)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: currentCategory.iconName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(categoryAccent(currentCategory))
                        Text(currentCategory.rawValue)
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(OSTheme.inkMuted)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(OSTheme.keycapBorder, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            // Detail section for Custom Keyboard Shortcut
            if case .keyboardShortcut(let shortcut) = action {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        ForEach(Array(shortcut.keycapBadges.enumerated()), id: \.offset) { _, badge in
                            KeycapBadge(badge)
                        }
                    }
                    Spacer()
                    Button {
                        if isRecordingThisSlot {
                            stopShortcutRecordingIfNeeded()
                        } else {
                            recordingTarget = RecordingTarget(control: control, slot: slot)
                            hotkeyInterceptor.beginShortcutRecording { captured in
                                setAction(.keyboardShortcut(captured), for: slot, on: button)
                                recordingTarget = nil
                            }
                        }
                    } label: {
                        Text(isRecordingThisSlot ? "请按键 (Esc取消)…" : "点击录制…")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(isRecordingThisSlot ? .white : OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isRecordingThisSlot ? OSTheme.brandOrange : OSTheme.coralButtonBg)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isRecordingThisSlot ? OSTheme.brandOrange : OSTheme.coralButtonBorder, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                }

                // Quick preset pills
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 48), spacing: 5)],
                    alignment: .leading,
                    spacing: 5
                ) {
                    ForEach(CustomKeyShortcut.commonPresets, id: \.label) { preset in
                        let isActivePreset = (shortcut == preset.shortcut)
                        Button {
                            stopShortcutRecordingIfNeeded()
                            setAction(.keyboardShortcut(preset.shortcut), for: slot, on: button)
                        } label: {
                            Text(preset.label)
                                .font(.system(size: 10.5, weight: isActivePreset ? .bold : .medium, design: .rounded))
                                .foregroundStyle(isActivePreset ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 3.5)
                                .background(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .fill(isActivePreset ? OSTheme.brandOrangeSoftBg : Color.white)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(isActivePreset ? OSTheme.coralButtonBorder : OSTheme.keycapBorder, lineWidth: 0.9)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else if action == .voiceDictation {
                Text(slot == .longPress ? "按住说话，松开自动上屏" : "点按开始聆听，再按一次上屏")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
            } else if action == .mouthpiece {
                Text(slot == .longPress ? "按住口述修改/生成指令，松开执行" : "点按提取当前草稿，再按一次改写上屏")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
            } else if action == .aiSessionSwitcher {
                Text("呼出 Antigravity / Codex / Claude / Cursor 会话切换面板，滚轮直选跳转")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
            } else if action == .windowSwitcher {
                Text("呼出桌面应用窗口切换面板，滚轮快速置顶目标窗口")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
            } else if action == .skillQuickPicker {
                Text("长按唤出顶部技能预选胶囊，单击 C 切技能，按住 A 说话松手即按该技能上屏")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(isRecordingThisSlot ? OSTheme.brandOrange : OSTheme.cardBorder, lineWidth: isRecordingThisSlot ? 1.4 : 1)
        )
    }

    private func categoryAccent(_ category: BoundActionCategory) -> Color {
        switch category {
        case .voiceDictation: return OSTheme.inkPrimary
        case .mouthpiece: return OSTheme.brandOrange
        case .aiSessionSwitcher: return OSTheme.auraBlue
        case .windowSwitcher: return OSTheme.inkPrimary
        case .skillQuickPicker: return OSTheme.brandOrange
        case .keyboardShortcut: return OSTheme.brandOrangeDeep
        case .none: return OSTheme.inkMuted
        }
    }

    private func action(for slot: DrawerGestureSlot, in bindings: ButtonGestureBindings) -> ScepterBoundAction {
        switch slot {
        case .single: return bindings.single
        case .double: return bindings.double
        case .longPress: return bindings.longPress
        }
    }

    private func defaultAction(for category: BoundActionCategory, existing: ScepterBoundAction) -> ScepterBoundAction {
        switch category {
        case .voiceDictation: return .voiceDictation
        case .mouthpiece: return .mouthpiece
        case .aiSessionSwitcher: return .aiSessionSwitcher
        case .windowSwitcher: return .windowSwitcher
        case .skillQuickPicker: return .skillQuickPicker
        case .keyboardShortcut:
            if case .keyboardShortcut(let prev) = existing {
                return .keyboardShortcut(prev)
            }
            return .keyboardShortcut(.returnKey)
        case .none:
            return .none
        }
    }

    private func setAction(_ action: ScepterBoundAction, for slot: DrawerGestureSlot, on button: ScepterHardwareButton) {
        var updated = configStore.config.bindings(for: button)
        switch slot {
        case .single: updated.single = action
        case .double: updated.double = action
        case .longPress: updated.longPress = action
        }
        updateButtonBindings(updated, for: button)
    }

    private func updateButtonBindings(_ updated: ButtonGestureBindings, for button: ScepterHardwareButton) {
        configStore.config.setBindings(updated, for: button)
        // Keep legacy summary fields synchronized for keyboard-channel fallback consistency
        if button == .buttonA {
            if updated.longPress == .mouthpiece && updated.single == .voiceDictation {
                configStore.config.swapHoldAndTapActions = true
            } else if updated.longPress == .voiceDictation && updated.single == .mouthpiece {
                configStore.config.swapHoldAndTapActions = false
            }
            configStore.config.doubleTapAvoidanceEnabled = (updated.double == .keyboardShortcut(.commandA))
        }
        coordinator.saveConfiguration()
    }

    private func stopShortcutRecordingIfNeeded() {
        if recordingTarget != nil || isRecordingAISwitcherShortcut || hotkeyInterceptor.isRecordingShortcut || hotkeyInterceptor.isRecordingHotkey {
            recordingTarget = nil
            isRecordingAISwitcherShortcut = false
            hotkeyInterceptor.cancelKeyRecording()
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

    private func resetAllBindings() {
        stopShortcutRecordingIfNeeded()
        configStore.config.triggerKeyCode = KeyCodeNames.f17
        configStore.config.swapHoldAndTapActions = false
        configStore.config.doubleTapAvoidanceEnabled = true
        configStore.config.doubleTapAvoidanceMs = 180
        configStore.config.holdThresholdMs = 240
        configStore.config.enableCompanionButtons = true
        configStore.config.touchpadEnabled = true
        configStore.config.isEnabled = true
        configStore.config.buttonBindings = AppConfig.defaultButtonBindings()
        coordinator.saveConfiguration()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            drawerControl = nil
        }
        resetCameraToken = UUID()
    }
}

struct WheelDirectionCard: View {
    @ObservedObject var configStore: ConfigStore
    let applyConfiguration: () -> Void

    private func preference(_ keyPath: WritableKeyPath<AppConfig, Bool>) -> Binding<Bool> {
        Binding(
            get: { configStore.config[keyPath: keyPath] },
            set: { value in
                configStore.update { $0[keyPath: keyPath] = value }
                applyConfiguration()
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "dial.medium.fill")
                    .foregroundStyle(OSTheme.brandOrange)
                Text("滚轮步进与方向")
            }
            .font(.system(size: 12.5, weight: .bold))
            Toggle(isOn: preference(\.reverseNormalWheelDirection)) {
                Text("反转 WhisPrompt 日常滚轮方向")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            detail("只反转 WhisPrompt 的上下滚动。其他鼠标和触控板继续使用系统设置。")
            Divider().overlay(OSTheme.cardBorder)
            Toggle(isOn: preference(\.reverseSwitcherWheelDirection)) {
                Text("反转切换面板滚轮方向")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            detail("切换面板内，硬件滚轮每拨动 1 格切换 1 个会话或窗口，不受系统滚轮加速度影响。")
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .tint(OSTheme.brandOrange)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(OSTheme.inkPrimary)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
    }

    private func detail(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(OSTheme.inkSecondary)
            .lineSpacing(2.5)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct CompletionPopupSettingsCard: View {
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var coordinator: AppCoordinator

    private func preference<Value>(_ key: WritableKeyPath<AppConfig, Value>) -> Binding<Value> {
        Binding(get: { configStore.config[keyPath: key] },
                set: { value in configStore.update { $0[keyPath: key] = value } })
    }

    var body: some View {
        PorcelainCard(padding: 12) {
            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 6) {
                    Image(systemName: "bell.badge.fill").foregroundStyle(OSTheme.brandOrange)
                    Text("Agent 完成提醒弹窗")
                }
                .font(.system(size: 12.5, weight: .bold))
                setting("Agent 执行完毕时右下角弹窗提醒", \.completionPopupEnabled)
                setting("同时提醒「待输入 / 等审批」状态", \.completionPopupIncludeWaitingForInput)
                setting("前台正在查看该应用时静默不弹", \.completionPopupSuppressWhenHostFrontmost)
                HStack {
                    Text("自动消失")
                    Picker("自动消失", selection: preference(\.completionPopupDurationSeconds)) {
                        ForEach(AppConfig.completionPopupDurations, id: \.self) { value in
                            Text(value == 0 ? "手动关闭" : "\(value) 秒").tag(value)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }
                setting("弹出时播放轻提示音", \.completionPopupSoundEnabled)
                setting("权杖滚轮/按键操控弹窗", \.completionPopupHardwareControlEnabled)
                setting("权杖震动提醒", \.completionPopupHapticEnabled)
                HStack {
                    Button("测试震动") { coordinator.telemetryMonitor.triggerHapticCue(.test) }
                        .disabled(!configStore.config.completionPopupHapticEnabled)
                    Button("Hook 滚轮直批管理") { coordinator.showHookWindow() }
                }
                Divider().overlay(OSTheme.cardBorder)
                HStack(spacing: 8) {
                    testButton("测试「已完成」弹窗", .completed, OSTheme.statusGreenText)
                    testButton("测试「待输入」弹窗", .waitingForInput, OSTheme.brandOrangeDeep)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(OSTheme.inkPrimary)
            .tint(OSTheme.brandOrange)
            .controlSize(.small)
        }
    }

    private func setting(_ label: String, _ key: WritableKeyPath<AppConfig, Bool>) -> some View {
        Toggle(isOn: preference(key)) {
            Text(label).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }

    private func testButton(_ label: String, _ kind: AgentCompletionNotice.Kind, _ color: Color) -> some View {
        Button { coordinator.previewCompletionToast(kind: kind) } label: {
            Text(label)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: 29)
                .background(color.opacity(0.07), in: Capsule())
                .overlay(Capsule().strokeBorder(color.opacity(0.22)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
