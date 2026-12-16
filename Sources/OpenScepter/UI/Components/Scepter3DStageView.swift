import Cocoa
import OpenScepterCore
import SceneKit
import SwiftUI

// MARK: - 3D Stage Data Types

public enum ScepterColorway: String, CaseIterable, Identifiable {
    case orangeWhite = "橙白"
    case stoneGray = "岩灰"
    case obsidianBlack = "曜黑"

    public var id: String { rawValue }
}

public enum ScepterControlID: String, CaseIterable, Identifiable {
    case keyA
    case wheel
    case keyB
    case keyC
    case touch

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .keyA: return "按键 A"
        case .wheel: return "滚轮"
        case .keyB: return "按键 B"
        case .keyC: return "按键 C"
        case .touch: return "触控板"
        }
    }

    public var keyBadge: String {
        switch self {
        case .keyA: return "F17"
        case .wheel: return "F20"
        case .keyB: return "F18"
        case .keyC: return "F19"
        case .touch: return "Touch"
        }
    }

    public var keyCode: UInt16? {
        switch self {
        case .keyA: return 64  // F17
        case .wheel: return 90 // F20
        case .keyB: return 79  // F18
        case .keyC: return 80  // F19
        case .touch: return nil
        }
    }

    public static func from(keyCode: UInt16) -> ScepterControlID? {
        switch keyCode {
        case 64: return .keyA
        case 90: return .wheel
        case 79: return .keyB
        case 80: return .keyC
        default: return nil
        }
    }

    /// Optimal showcase rotation (yaw, pitch in radians) when focusing this control.
    var focusAngles: (yaw: Float, pitch: Float) {
        switch self {
        case .keyA: return (-0.66, 0.08)   // reveal right (+X) edge
        case .wheel: return (0.68, 0.06)   // reveal left (-X) edge
        case .keyB: return (0.28, 0.56)    // tilt forward to reveal top (+Y) shoulder
        case .keyC: return (0.72, -0.06)   // reveal lower-left (-X) edge
        case .touch: return (0.04, 0.04)   // face front (+Z)
        }
    }

    /// Outward surface normal in device local space.
    var localNormal: SCNVector3 {
        switch self {
        case .keyA: return SCNVector3(1, 0, 0)
        case .wheel: return SCNVector3(-1, 0, 0)
        case .keyB: return SCNVector3(0, 1, 0)
        case .keyC: return SCNVector3(-1, 0, 0)
        case .touch: return SCNVector3(0, 0, 1)
        }
    }

    var isRightSideTag: Bool {
        switch self {
        case .keyA, .touch: return true
        case .keyB, .wheel, .keyC: return false
        }
    }
}

public struct ProjectedAnchorState: Equatable {
    public let point: CGPoint
    public let isOccluded: Bool
}

// MARK: - SwiftUI 3D Interactive Stage Container

public struct Scepter3DStageView: View {
    @Binding public var selectedControl: ScepterControlID
    public let activeTriggerKeyCode: UInt16
    public let hardwarePulse: HardwareKeyPulse?
    public let lastGestureEvent: ScepterKeyGestureEvent?
    public let lastGestureToken: UUID
    public let simulatedPressToken: UUID?
    public let onBindKeyCode: (UInt16) -> Void

    @State private var colorway: ScepterColorway = .orangeWhite
    @State private var hoveredControl: ScepterControlID?
    @State private var projectedAnchors: [ScepterControlID: ProjectedAnchorState] = [:]
    @State private var resetCameraToken = UUID()
    @State private var pulseWave = false
    @State private var liveSignalText: String?
    @State private var liveSignalClearWorkItem: DispatchWorkItem?

    public init(
        selectedControl: Binding<ScepterControlID>,
        activeTriggerKeyCode: UInt16,
        hardwarePulse: HardwareKeyPulse?,
        lastGestureEvent: ScepterKeyGestureEvent?,
        lastGestureToken: UUID,
        simulatedPressToken: UUID?,
        onBindKeyCode: @escaping (UInt16) -> Void
    ) {
        self._selectedControl = selectedControl
        self.activeTriggerKeyCode = activeTriggerKeyCode
        self.hardwarePulse = hardwarePulse
        self.lastGestureEvent = lastGestureEvent
        self.lastGestureToken = lastGestureToken
        self.simulatedPressToken = simulatedPressToken
        self.onBindKeyCode = onBindKeyCode
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Top bar: Left colorway switcher (橙白 / 岩灰 / 曜黑), Right reset view button
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(ScepterColorway.allCases) { scheme in
                        let active = colorway == scheme
                        Button(scheme.rawValue) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                colorway = scheme
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? OSTheme.inkPrimary : OSTheme.inkSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            Capsule(style: .continuous)
                                .fill(active ? Color.white : Color.clear)
                        )
                        .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 3, y: 1)
                    }
                }
                .padding(3)
                .background(Color(hex: 0xECEEF1), in: Capsule())

                Spacer()

                Button {
                    resetCameraToken = UUID()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 10, weight: .semibold))
                        Text("重置视角")
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(OSTheme.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(Color.white, in: Capsule())
                    .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 4)

            // 3D SceneKit Canvas + Dynamic Projected Spatial Anchor Leader Lines
            GeometryReader { geo in
                let size = geo.size
                ZStack {
                    // Subtle radial stage backdrop glow
                    RadialGradient(
                        colors: [
                            OSTheme.brandOrange.opacity(0.08),
                            Color(hex: 0xF5F6F8).opacity(0.35),
                            Color.clear
                        ],
                        center: .center,
                        startRadius: 12,
                        endRadius: max(size.width, size.height) * 0.55
                    )

                    ScepterSCNRepresentable(
                        colorway: colorway,
                        selectedControl: selectedControl,
                        hoveredControl: hoveredControl,
                        resetCameraToken: resetCameraToken,
                        hardwarePulse: hardwarePulse,
                        simulatedPressToken: simulatedPressToken,
                        onSelectControl: { ctrl in
                            selectedControl = ctrl
                            if let code = ctrl.keyCode {
                                onBindKeyCode(code)
                            }
                        },
                        onHoverControl: { ctrl in
                            hoveredControl = ctrl
                        },
                        onUpdateAnchors: { anchors in
                            projectedAnchors = anchors
                        }
                    )

                    // Real-time bent leader lines connecting 3D projected anchor points to left/right tags
                    Canvas { context, canvasSize in
                        for ctrl in ScepterControlID.allCases {
                            guard let anchor = projectedAnchors[ctrl] else { continue }
                            let pillAnchor = tagConnectionPoint(for: ctrl, in: canvasSize)
                            let isHighlighted = (selectedControl == ctrl || hoveredControl == ctrl)
                            let isBoundTrigger = (ctrl.keyCode != nil && ctrl.keyCode == activeTriggerKeyCode)

                            var path = Path()
                            let elbowX = ctrl.isRightSideTag
                                ? max(anchor.point.x + 16, pillAnchor.x - 18)
                                : min(anchor.point.x - 16, pillAnchor.x + 18)
                            path.move(to: anchor.point)
                            path.addLine(to: CGPoint(x: elbowX, y: pillAnchor.y))
                            path.addLine(to: pillAnchor)

                            let strokeColor: Color = (isHighlighted || isBoundTrigger)
                                ? OSTheme.brandOrange.opacity(anchor.isOccluded ? 0.35 : 0.90)
                                : Color(hex: 0xB8BDC7).opacity(anchor.isOccluded ? 0.25 : 0.72)

                            let style = StrokeStyle(
                                lineWidth: isHighlighted ? 1.5 : 1.0,
                                lineCap: .round,
                                lineJoin: .round,
                                dash: anchor.isOccluded ? [3, 3] : []
                            )
                            context.stroke(path, with: .color(strokeColor), style: style)

                            // Outer halo & inner dot right on the 3D surface anchor
                            let dotRadius: CGFloat = isHighlighted ? 4.2 : 3.0
                            let haloRadius: CGFloat = isHighlighted ? 8.5 : 5.5
                            let haloRect = CGRect(
                                x: anchor.point.x - haloRadius,
                                y: anchor.point.y - haloRadius,
                                width: haloRadius * 2,
                                height: haloRadius * 2
                            )
                            context.fill(
                                Path(ellipseIn: haloRect),
                                with: .color(
                                    (isHighlighted || isBoundTrigger ? OSTheme.brandOrange : Color(hex: 0x9CA3AF))
                                        .opacity(anchor.isOccluded ? 0.12 : (isHighlighted ? 0.28 : 0.16))
                                )
                            )
                            let dotRect = CGRect(
                                x: anchor.point.x - dotRadius,
                                y: anchor.point.y - dotRadius,
                                width: dotRadius * 2,
                                height: dotRadius * 2
                            )
                            context.fill(
                                Path(ellipseIn: dotRect),
                                with: .color(
                                    (isHighlighted || isBoundTrigger ? OSTheme.brandOrange : Color(hex: 0x6B7280))
                                        .opacity(anchor.isOccluded ? 0.40 : 1.0)
                                )
                            )
                        }
                    }
                    .allowsHitTesting(false)

                    // Left & Right Floating Anchor Pills
                    ForEach(ScepterControlID.allCases) { ctrl in
                        anchorPill(for: ctrl)
                            .position(tagCenterPoint(for: ctrl, in: size))
                    }
                }
            }

            // Bottom subtle drag hint OR live hardware gesture confirmation pill
            Group {
                if let liveSignalText {
                    HStack(spacing: 5) {
                        Text(liveSignalText)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 4)
                    .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    .overlay(Capsule().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1))
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.draw")
                            .font(.system(size: 10.5))
                            .foregroundStyle(OSTheme.inkMuted)
                        Text("拖拽旋转 3D 机身 · 点击按键聚焦或设为触发键")
                            .font(.system(size: 10.5))
                            .foregroundStyle(OSTheme.inkMuted)
                    }
                }
            }
            .frame(height: 24)
            .padding(.bottom, 8)
            .animation(.easeOut(duration: 0.18), value: liveSignalText)
        }
        .frame(width: 332, height: 454)
        .background(
            RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius, style: .continuous)
                .fill(OSTheme.cardSubtleBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulseWave = true
            }
        }
        .onChange(of: lastGestureToken) { _, _ in
            guard let evt = lastGestureEvent else { return }
            if let ctrl = ScepterControlID.from(keyCode: evt.button.virtualKeyCode) {
                selectedControl = ctrl
            }
            liveSignalClearWorkItem?.cancel()
            liveSignalText = "⚡ 收到真机信号：\(evt.button.displayName) · \(evt.gesture.displayName)"
            let item = DispatchWorkItem {
                liveSignalText = nil
            }
            liveSignalClearWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: item)
        }
    }

    private func anchorPill(for ctrl: ScepterControlID) -> some View {
        let isSelected = selectedControl == ctrl
        let isHovered = hoveredControl == ctrl
        let isBoundTrigger = (ctrl.keyCode != nil && ctrl.keyCode == activeTriggerKeyCode)
        let isOccluded = projectedAnchors[ctrl]?.isOccluded == true

        return Button {
            selectedControl = ctrl
            if let code = ctrl.keyCode {
                onBindKeyCode(code)
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(isBoundTrigger || isSelected ? OSTheme.brandOrange : OSTheme.inkMuted.opacity(0.6))
                    .frame(width: 5.5, height: 5.5)
                    .scaleEffect(isSelected && pulseWave ? 1.25 : 1.0)
                Text(ctrl.label)
                    .font(.system(size: 10.5, weight: isSelected || isBoundTrigger ? .bold : .semibold))
                    .foregroundStyle(isSelected || isBoundTrigger ? OSTheme.brandOrangeDeep : OSTheme.inkPrimary)
                Text(ctrl.keyBadge)
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(isSelected || isBoundTrigger ? OSTheme.brandOrange : OSTheme.inkMuted)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isSelected || isHovered
                            ? OSTheme.brandOrangeSoftBg
                            : Color.white.opacity(isOccluded ? 0.78 : 0.96)
                    )
            )
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(
                        isSelected || isBoundTrigger
                            ? OSTheme.brandOrange
                            : (isHovered ? OSTheme.coralButtonBorder : OSTheme.cardBorder),
                        lineWidth: isSelected || isBoundTrigger ? 1.2 : 1.0
                    )
            )
            .shadow(
                color: isSelected ? OSTheme.brandOrange.opacity(0.18) : Color.black.opacity(0.05),
                radius: isSelected ? 6 : 3,
                y: 2
            )
            .opacity(isOccluded && !isSelected ? 0.72 : 1.0)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredControl = inside ? ctrl : (hoveredControl == ctrl ? nil : hoveredControl)
        }
    }

    private func tagCenterPoint(for ctrl: ScepterControlID, in size: CGSize) -> CGPoint {
        switch ctrl {
        case .keyB:
            return CGPoint(x: 56, y: size.height * 0.16)
        case .wheel:
            return CGPoint(x: 52, y: size.height * 0.44)
        case .keyC:
            return CGPoint(x: 56, y: size.height * 0.72)
        case .keyA:
            return CGPoint(x: size.width - 56, y: size.height * 0.28)
        case .touch:
            return CGPoint(x: size.width - 60, y: size.height * 0.72)
        }
    }

    private func tagConnectionPoint(for ctrl: ScepterControlID, in size: CGSize) -> CGPoint {
        let center = tagCenterPoint(for: ctrl, in: size)
        return CGPoint(
            x: ctrl.isRightSideTag ? center.x - 42 : center.x + 42,
            y: center.y
        )
    }
}

// MARK: - NSViewRepresentable & 60fps SceneKit Controller

private struct ScepterSCNRepresentable: NSViewRepresentable {
    let colorway: ScepterColorway
    let selectedControl: ScepterControlID
    let hoveredControl: ScepterControlID?
    let resetCameraToken: UUID
    let hardwarePulse: HardwareKeyPulse?
    let simulatedPressToken: UUID?
    let onSelectControl: (ScepterControlID) -> Void
    let onHoverControl: (ScepterControlID?) -> Void
    let onUpdateAnchors: ([ScepterControlID: ProjectedAnchorState]) -> Void

    func makeCoordinator() -> Scepter3DCoordinator {
        Scepter3DCoordinator(
            onSelectControl: onSelectControl,
            onHoverControl: onHoverControl,
            onUpdateAnchors: onUpdateAnchors
        )
    }

    func makeNSView(context: Context) -> InteractiveScepterSCNView {
        let view = InteractiveScepterSCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.isPlaying = true
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60

        context.coordinator.attach(to: view)
        context.coordinator.applyColorway(colorway)
        context.coordinator.focus(on: selectedControl, immediate: true)
        return view
    }

    func updateNSView(_ nsView: InteractiveScepterSCNView, context: Context) {
        context.coordinator.onSelectControl = onSelectControl
        context.coordinator.onHoverControl = onHoverControl
        context.coordinator.onUpdateAnchors = onUpdateAnchors

        context.coordinator.applyColorway(colorway)
        context.coordinator.updateSelectionAndHover(selected: selectedControl, hovered: hoveredControl)

        if context.coordinator.lastResetToken != resetCameraToken {
            context.coordinator.lastResetToken = resetCameraToken
            context.coordinator.resetView()
        }

        if let pulse = hardwarePulse, context.coordinator.lastHardwarePulseToken != pulse.token {
            context.coordinator.lastHardwarePulseToken = pulse.token
            if let ctrl = ScepterControlID.from(keyCode: pulse.keyCode) {
                context.coordinator.applyPhysicalPress(control: ctrl, isDown: pulse.isDown)
            }
        }

        if let simToken = simulatedPressToken, context.coordinator.lastSimPressToken != simToken {
            context.coordinator.lastSimPressToken = simToken
            context.coordinator.triggerSimulatedPress(control: selectedControl)
        }
    }
}

private final class InteractiveScepterSCNView: SCNView {
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onClickPoint: ((CGPoint) -> Void)?
    var onHoverPoint: ((CGPoint?) -> Void)?
    var isPointOverControl: ((CGPoint) -> Bool)?

    private var dragStartPoint: CGPoint?
    private var lastDragPoint: CGPoint?
    private var isDragging = false
    private var trackingAreaRef: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStartPoint = pt
        lastDragPoint = pt
        isDragging = false
        NSCursor.closedHand.set()
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let prev = lastDragPoint, let start = dragStartPoint else { return }
        let totalDist = hypot(pt.x - start.x, pt.y - start.y)
        if totalDist > 3.5 {
            isDragging = true
        }
        let dx = pt.x - prev.x
        let dy = pt.y - prev.y
        lastDragPoint = pt
        onDragDelta?(dx, dy)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !isDragging {
            onClickPoint?(pt)
        }
        dragStartPoint = nil
        lastDragPoint = nil
        isDragging = false
        updateCursor(at: pt)
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onHoverPoint?(pt)
        updateCursor(at: pt)
    }

    override func mouseExited(with event: NSEvent) {
        onHoverPoint?(nil)
        NSCursor.arrow.set()
    }

    private func updateCursor(at point: CGPoint) {
        if isPointOverControl?(point) == true {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.openHand.set()
        }
    }
}

private final class Scepter3DCoordinator: NSObject, SCNSceneRendererDelegate {
    var onSelectControl: (ScepterControlID) -> Void
    var onHoverControl: (ScepterControlID?) -> Void
    var onUpdateAnchors: ([ScepterControlID: ProjectedAnchorState]) -> Void

    var lastResetToken: UUID?
    var lastHardwarePulseToken: UUID?
    var lastSimPressToken: UUID?

    private weak var scnView: InteractiveScepterSCNView?
    private let scene = SCNScene()
    private let deviceRoot = SCNNode()

    private var shellMaterial: SCNMaterial?
    private var frameMaterial: SCNMaterial?
    private var glassMaterial: SCNMaterial?
    private var wheelMaterial: SCNMaterial?
    private var touchBezelMaterial: SCNMaterial?

    private struct ControlRig {
        let control: ScepterControlID
        let moverNode: SCNNode
        let anchorNode: SCNNode
        let basePosition: SCNVector3
        let material: SCNMaterial
        let glowLight: SCNLight
        var currentLift: Float = 0
        var currentPress: Float = 0
        var targetPress: Float = 0
        var currentGlow: Float = 0
    }

    private var rigs: [ScepterControlID: ControlRig] = [:]
    private var currentColorway: ScepterColorway?
    private var selectedControl: ScepterControlID = .keyA
    private var hoveredControl: ScepterControlID?

    private var currentYaw: Float = -0.34
    private var currentPitch: Float = 0.08
    private var targetYaw: Float = -0.34
    private var targetPitch: Float = 0.08

    private var lastFrameTime: TimeInterval = 0
    private var lastAnchorPublishTime: TimeInterval = 0

    init(
        onSelectControl: @escaping (ScepterControlID) -> Void,
        onHoverControl: @escaping (ScepterControlID?) -> Void,
        onUpdateAnchors: @escaping ([ScepterControlID: ProjectedAnchorState]) -> Void
    ) {
        self.onSelectControl = onSelectControl
        self.onHoverControl = onHoverControl
        self.onUpdateAnchors = onUpdateAnchors
        super.init()
        buildScene()
    }

    func attach(to view: InteractiveScepterSCNView) {
        self.scnView = view
        view.scene = scene
        view.delegate = self

        view.onDragDelta = { [weak self] dx, dy in
            guard let self else { return }
            self.targetYaw += Float(dx) * 0.011
            self.targetPitch = min(0.85, max(-0.75, self.targetPitch + Float(dy) * 0.009))
        }

        view.onClickPoint = { [weak self] pt in
            guard let self, let hit = self.hitControl(at: pt) else { return }
            self.focus(on: hit, immediate: false)
            DispatchQueue.main.async {
                self.onSelectControl(hit)
            }
        }

        view.onHoverPoint = { [weak self] maybePt in
            guard let self else { return }
            let hit = maybePt.flatMap { self.hitControl(at: $0) }
            if hit != self.hoveredControl {
                self.hoveredControl = hit
                DispatchQueue.main.async {
                    self.onHoverControl(hit)
                }
            }
        }

        view.isPointOverControl = { [weak self] pt in
            self?.hitControl(at: pt) != nil
        }
    }

    func updateSelectionAndHover(selected: ScepterControlID, hovered: ScepterControlID?) {
        if selected != selectedControl {
            selectedControl = selected
            focus(on: selected, immediate: false)
        }
        hoveredControl = hovered
    }

    func focus(on control: ScepterControlID, immediate: Bool) {
        selectedControl = control
        let angles = control.focusAngles
        targetYaw = angles.yaw
        targetPitch = angles.pitch
        if immediate {
            currentYaw = angles.yaw
            currentPitch = angles.pitch
        }
    }

    func resetView() {
        targetYaw = -0.34
        targetPitch = 0.08
    }

    func applyPhysicalPress(control: ScepterControlID, isDown: Bool) {
        rigs[control]?.targetPress = isDown ? -0.055 : 0.0
        if isDown {
            focus(on: control, immediate: false)
        }
    }

    func triggerSimulatedPress(control: ScepterControlID) {
        focus(on: control, immediate: false)
        rigs[control]?.targetPress = -0.055
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            self?.rigs[control]?.targetPress = 0.0
        }
    }

    func applyColorway(_ colorway: ScepterColorway) {
        guard currentColorway != colorway else { return }
        currentColorway = colorway

        switch colorway {
        case .orangeWhite:
            shellMaterial?.diffuse.contents = NSColor(srgbRed: 0.965, green: 0.968, blue: 0.976, alpha: 1.0)
            shellMaterial?.roughness.contents = 0.26
            shellMaterial?.metalness.contents = 0.06
            frameMaterial?.diffuse.contents = NSColor(srgbRed: 0.87, green: 0.88, blue: 0.90, alpha: 1.0)
            glassMaterial?.diffuse.contents = NSColor(srgbRed: 0.09, green: 0.095, blue: 0.11, alpha: 1.0)
            wheelMaterial?.diffuse.contents = NSColor(srgbRed: 0.78, green: 0.80, blue: 0.83, alpha: 1.0)
            rigs[.keyA]?.material.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.48, blue: 0.11, alpha: 1.0)
            rigs[.keyB]?.material.diffuse.contents = NSColor(srgbRed: 0.88, green: 0.89, blue: 0.91, alpha: 1.0)
            rigs[.keyC]?.material.diffuse.contents = NSColor(srgbRed: 0.88, green: 0.89, blue: 0.91, alpha: 1.0)
            rigs[.touch]?.material.diffuse.contents = NSColor(srgbRed: 0.92, green: 0.93, blue: 0.95, alpha: 1.0)

        case .stoneGray:
            shellMaterial?.diffuse.contents = NSColor(srgbRed: 0.49, green: 0.51, blue: 0.55, alpha: 1.0)
            shellMaterial?.roughness.contents = 0.34
            shellMaterial?.metalness.contents = 0.38
            frameMaterial?.diffuse.contents = NSColor(srgbRed: 0.40, green: 0.42, blue: 0.46, alpha: 1.0)
            glassMaterial?.diffuse.contents = NSColor(srgbRed: 0.08, green: 0.085, blue: 0.10, alpha: 1.0)
            wheelMaterial?.diffuse.contents = NSColor(srgbRed: 0.64, green: 0.66, blue: 0.70, alpha: 1.0)
            rigs[.keyA]?.material.diffuse.contents = NSColor(srgbRed: 0.98, green: 0.46, blue: 0.12, alpha: 1.0)
            rigs[.keyB]?.material.diffuse.contents = NSColor(srgbRed: 0.42, green: 0.44, blue: 0.48, alpha: 1.0)
            rigs[.keyC]?.material.diffuse.contents = NSColor(srgbRed: 0.42, green: 0.44, blue: 0.48, alpha: 1.0)
            rigs[.touch]?.material.diffuse.contents = NSColor(srgbRed: 0.44, green: 0.46, blue: 0.50, alpha: 1.0)

        case .obsidianBlack:
            shellMaterial?.diffuse.contents = NSColor(srgbRed: 0.145, green: 0.155, blue: 0.175, alpha: 1.0)
            shellMaterial?.roughness.contents = 0.32
            shellMaterial?.metalness.contents = 0.25
            frameMaterial?.diffuse.contents = NSColor(srgbRed: 0.22, green: 0.23, blue: 0.26, alpha: 1.0)
            glassMaterial?.diffuse.contents = NSColor(srgbRed: 0.04, green: 0.045, blue: 0.055, alpha: 1.0)
            wheelMaterial?.diffuse.contents = NSColor(srgbRed: 0.34, green: 0.36, blue: 0.40, alpha: 1.0)
            rigs[.keyA]?.material.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.47, blue: 0.10, alpha: 1.0)
            rigs[.keyB]?.material.diffuse.contents = NSColor(srgbRed: 0.24, green: 0.25, blue: 0.28, alpha: 1.0)
            rigs[.keyC]?.material.diffuse.contents = NSColor(srgbRed: 0.24, green: 0.25, blue: 0.28, alpha: 1.0)
            rigs[.touch]?.material.diffuse.contents = NSColor(srgbRed: 0.12, green: 0.13, blue: 0.15, alpha: 1.0)
        }
    }

    // MARK: - Scene Construction (Procedural PBR Handheld Scepter)

    private func buildScene() {
        // Camera
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 35
        camera.zNear = 0.1
        camera.zFar = 40
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0.02, 5.45)
        scene.rootNode.addChildNode(cameraNode)

        // Studio 3-point lighting
        addLight(type: .ambient, color: NSColor(white: 0.98, alpha: 1), intensity: 460, position: SCNVector3(0, 0, 0))
        addLight(type: .omni, color: NSColor(srgbRed: 1.0, green: 0.98, blue: 0.95, alpha: 1), intensity: 1150, position: SCNVector3(2.8, 3.4, 4.2))
        addLight(type: .omni, color: NSColor(srgbRed: 0.88, green: 0.93, blue: 1.0, alpha: 1), intensity: 560, position: SCNVector3(-3.2, 1.0, 3.0))
        addLight(type: .omni, color: NSColor(srgbRed: 1.0, green: 0.82, blue: 0.68, alpha: 1), intensity: 680, position: SCNVector3(0.0, 2.2, -3.5))

        // Soft floating ground contact shadow plane
        let shadowPlane = SCNPlane(width: 1.75, height: 1.75)
        let shadowMat = SCNMaterial()
        shadowMat.diffuse.contents = Self.makeSoftShadowImage()
        shadowMat.lightingModel = .constant
        shadowMat.isDoubleSided = true
        shadowMat.writesToDepthBuffer = false
        shadowPlane.materials = [shadowMat]
        let shadowNode = SCNNode(geometry: shadowPlane)
        shadowNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        shadowNode.position = SCNVector3(0, -1.66, 0)
        scene.rootNode.addChildNode(shadowNode)

        scene.rootNode.addChildNode(deviceRoot)

        // 1. Main Elongated Capsule Shell (width 0.92, height 2.70, depth 0.34)
        let shellMat = makePBRMaterial(color: .white, roughness: 0.26, metalness: 0.06)
        self.shellMaterial = shellMat
        let shellGeo = SCNBox(width: 0.92, height: 2.70, length: 0.34, chamferRadius: 0.165)
        shellGeo.chamferSegmentCount = 12
        shellGeo.materials = [shellMat]
        let shellNode = SCNNode(geometry: shellGeo)
        deviceRoot.addChildNode(shellNode)

        // Subtle mid-frame accent band
        let fMat = makePBRMaterial(color: NSColor(white: 0.86, alpha: 1), roughness: 0.28, metalness: 0.55)
        self.frameMaterial = fMat
        let midBand = SCNBox(width: 0.928, height: 2.66, length: 0.09, chamferRadius: 0.044)
        midBand.materials = [fMat]
        deviceRoot.addChildNode(SCNNode(geometry: midBand))

        // 2. Front Glossy Obsidian AG Glass Visor (upper half)
        let gMat = makePBRMaterial(color: NSColor(white: 0.09, alpha: 1), roughness: 0.07, metalness: 0.15)
        self.glassMaterial = gMat
        let glassGeo = SCNBox(width: 0.72, height: 1.08, length: 0.028, chamferRadius: 0.09)
        glassGeo.materials = [gMat]
        let glassNode = SCNNode(geometry: glassGeo)
        glassNode.position = SCNVector3(0, 0.54, 0.162)
        deviceRoot.addChildNode(glassNode)

        // Tiny glowing warm-white pixel eyes inside the visor!
        let eyeMat = SCNMaterial()
        eyeMat.lightingModel = .constant
        eyeMat.diffuse.contents = NSColor(srgbRed: 1.0, green: 0.985, blue: 0.95, alpha: 0.92)
        for xOff: CGFloat in [-0.11, 0.11] {
            let eyeGeo = SCNBox(width: 0.075, height: 0.145, length: 0.008, chamferRadius: 0.025)
            eyeGeo.materials = [eyeMat]
            let eyeNode = SCNNode(geometry: eyeGeo)
            eyeNode.position = SCNVector3(xOff, 0.58, 0.176)
            deviceRoot.addChildNode(eyeNode)
        }

        // 3. Control: Touchpad (front lower)
        let touchMat = makePBRMaterial(color: NSColor(white: 0.92, alpha: 1), roughness: 0.22, metalness: 0.05)
        let touchGeo = SCNBox(width: 0.70, height: 0.94, length: 0.024, chamferRadius: 0.11)
        touchGeo.materials = [touchMat]
        let touchMover = SCNNode(geometry: touchGeo)
        touchMover.name = "control_touch"
        let touchBase = SCNVector3(0, -0.62, 0.160)
        touchMover.position = touchBase
        deviceRoot.addChildNode(touchMover)

        let bezelMat = makePBRMaterial(color: NSColor(srgbRed: 1.0, green: 0.48, blue: 0.11, alpha: 0.45), roughness: 0.3, metalness: 0.2)
        self.touchBezelMaterial = bezelMat
        let touchRing = SCNBox(width: 0.725, height: 0.965, length: 0.012, chamferRadius: 0.12)
        touchRing.materials = [bezelMat]
        let touchRingNode = SCNNode(geometry: touchRing)
        touchRingNode.position = SCNVector3(0, 0, -0.008)
        touchMover.addChildNode(touchRingNode)

        registerControlRig(
            control: .touch,
            mover: touchMover,
            basePosition: touchBase,
            anchorOffset: SCNVector3(0.24, -0.05, 0.03),
            material: touchMat
        )

        // 4. Control: Key A (F17) — Right edge upper (+X) with signature warm-orange collar
        let keyAMat = makePBRMaterial(color: NSColor(srgbRed: 1.0, green: 0.48, blue: 0.11, alpha: 1), roughness: 0.24, metalness: 0.18)
        let keyAGeo = SCNBox(width: 0.082, height: 0.54, length: 0.155, chamferRadius: 0.036)
        keyAGeo.materials = [keyAMat]
        let keyAMover = SCNNode(geometry: keyAGeo)
        keyAMover.name = "control_keyA"
        let keyABase = SCNVector3(0.455, 0.56, 0.0)
        keyAMover.position = keyABase
        deviceRoot.addChildNode(keyAMover)

        // Signature warm-orange ring collar recessed on shell edge
        let collarMat = makePBRMaterial(color: NSColor(srgbRed: 1.0, green: 0.47, blue: 0.11, alpha: 1), roughness: 0.22, metalness: 0.35)
        collarMat.emission.contents = NSColor(srgbRed: 0.35, green: 0.12, blue: 0.0, alpha: 1)
        let collarGeo = SCNBox(width: 0.025, height: 0.59, length: 0.19, chamferRadius: 0.04)
        collarGeo.materials = [collarMat]
        let collarNode = SCNNode(geometry: collarGeo)
        collarNode.position = SCNVector3(0.452, 0.56, 0.0)
        deviceRoot.addChildNode(collarNode)

        registerControlRig(
            control: .keyA,
            mover: keyAMover,
            basePosition: keyABase,
            anchorOffset: SCNVector3(0.055, 0, 0),
            material: keyAMat
        )

        // 5. Control: Metallic Scroll Wheel (F20) — Left edge middle (-X) with fine knurled grooves
        let wMat = makePBRMaterial(color: NSColor(white: 0.78, alpha: 1), roughness: 0.18, metalness: 0.85)
        self.wheelMaterial = wMat
        let wheelMover = SCNNode()
        wheelMover.name = "control_wheel"
        let wheelBase = SCNVector3(-0.445, 0.12, 0.0)
        wheelMover.position = wheelBase

        let wheelDrum = SCNCylinder(radius: 0.21, height: 0.12)
        wheelDrum.radialSegmentCount = 32
        wheelDrum.materials = [wMat]
        let drumNode = SCNNode(geometry: wheelDrum)
        drumNode.name = "control_wheel"
        drumNode.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        wheelMover.addChildNode(drumNode)

        // 12 metallic knurled ribs around the scroll wheel
        let ribMat = makePBRMaterial(color: NSColor(white: 0.48, alpha: 1), roughness: 0.25, metalness: 0.90)
        for i in 0..<12 {
            let angle = Float(i) * (Float.pi * 2 / 12)
            let rib = SCNBox(width: 0.016, height: 0.018, length: 0.126, chamferRadius: 0.004)
            rib.materials = [ribMat]
            let ribNode = SCNNode(geometry: rib)
            ribNode.name = "control_wheel"
            ribNode.position = SCNVector3(cos(angle) * 0.205, sin(angle) * 0.205, 0)
            ribNode.eulerAngles = SCNVector3(0, 0, angle)
            wheelMover.addChildNode(ribNode)
        }
        deviceRoot.addChildNode(wheelMover)

        registerControlRig(
            control: .wheel,
            mover: wheelMover,
            basePosition: wheelBase,
            anchorOffset: SCNVector3(-0.14, 0, 0),
            material: wMat
        )

        // 6. Control: Key B (F18) — Top-left shoulder (+Y)
        let keyBMat = makePBRMaterial(color: NSColor(white: 0.88, alpha: 1), roughness: 0.28, metalness: 0.22)
        let keyBGeo = SCNBox(width: 0.34, height: 0.08, length: 0.15, chamferRadius: 0.032)
        keyBGeo.materials = [keyBMat]
        let keyBMover = SCNNode(geometry: keyBGeo)
        keyBMover.name = "control_keyB"
        let keyBBase = SCNVector3(-0.15, 1.345, 0.0)
        keyBMover.position = keyBBase
        deviceRoot.addChildNode(keyBMover)

        registerControlRig(
            control: .keyB,
            mover: keyBMover,
            basePosition: keyBBase,
            anchorOffset: SCNVector3(-0.04, 0.055, 0),
            material: keyBMat
        )

        // 7. Control: Key C (F19) — Left edge lower (-X)
        let keyCMat = makePBRMaterial(color: NSColor(white: 0.88, alpha: 1), roughness: 0.28, metalness: 0.22)
        let keyCGeo = SCNBox(width: 0.078, height: 0.42, length: 0.145, chamferRadius: 0.032)
        keyCGeo.materials = [keyCMat]
        let keyCMover = SCNNode(geometry: keyCGeo)
        keyCMover.name = "control_keyC"
        let keyCBase = SCNVector3(-0.455, -0.62, 0.0)
        keyCMover.position = keyCBase
        deviceRoot.addChildNode(keyCMover)

        registerControlRig(
            control: .keyC,
            mover: keyCMover,
            basePosition: keyCBase,
            anchorOffset: SCNVector3(-0.055, 0, 0),
            material: keyCMat
        )

        // 8. Bottom USB-C Port & Micro Acoustic Grille Details
        let portMat = makePBRMaterial(color: NSColor(white: 0.18, alpha: 1), roughness: 0.3, metalness: 0.85)
        let portGeo = SCNBox(width: 0.22, height: 0.02, length: 0.08, chamferRadius: 0.035)
        portGeo.materials = [portMat]
        let portNode = SCNNode(geometry: portGeo)
        portNode.position = SCNVector3(0, -1.345, 0)
        deviceRoot.addChildNode(portNode)

        let dotMat = makePBRMaterial(color: NSColor(white: 0.22, alpha: 1), roughness: 0.5, metalness: 0.2)
        for idx in -2...2 {
            let hole = SCNCylinder(radius: 0.016, height: 0.014)
            hole.materials = [dotMat]
            let holeNode = SCNNode(geometry: hole)
            holeNode.position = SCNVector3(CGFloat(idx) * 0.055, 1.346, 0.04)
            deviceRoot.addChildNode(holeNode)
        }
    }

    private func registerControlRig(
        control: ScepterControlID,
        mover: SCNNode,
        basePosition: SCNVector3,
        anchorOffset: SCNVector3,
        material: SCNMaterial
    ) {
        let anchor = SCNNode()
        anchor.position = anchorOffset
        mover.addChildNode(anchor)

        let glow = SCNLight()
        glow.type = .omni
        glow.color = NSColor(srgbRed: 1.0, green: 0.475, blue: 0.106, alpha: 1.0)
        glow.intensity = 0
        glow.attenuationStartDistance = 0.05
        glow.attenuationEndDistance = 1.45
        let lightNode = SCNNode()
        lightNode.light = glow
        lightNode.position = anchorOffset
        mover.addChildNode(lightNode)

        rigs[control] = ControlRig(
            control: control,
            moverNode: mover,
            anchorNode: anchor,
            basePosition: basePosition,
            material: material,
            glowLight: glow
        )
    }

    private func makePBRMaterial(color: NSColor, roughness: CGFloat, metalness: CGFloat) -> SCNMaterial {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = color
        m.roughness.contents = roughness
        m.metalness.contents = metalness
        return m
    }

    private func addLight(type: SCNLight.LightType, color: NSColor, intensity: CGFloat, position: SCNVector3) {
        let light = SCNLight()
        light.type = type
        light.color = color
        light.intensity = intensity
        let node = SCNNode()
        node.light = light
        node.position = position
        scene.rootNode.addChildNode(node)
    }

    private func hitControl(at point: CGPoint) -> ScepterControlID? {
        guard let scnView else { return nil }
        let hits = scnView.hitTest(point, options: [.searchMode: SCNHitTestSearchMode.closest.rawValue])
        for hit in hits {
            var cursor: SCNNode? = hit.node
            while let node = cursor {
                if let name = node.name, name.hasPrefix("control_") {
                    let raw = String(name.dropFirst("control_".count))
                    if let ctrl = ScepterControlID(rawValue: raw) {
                        return ctrl
                    }
                }
                cursor = node.parent
            }
        }
        return nil
    }

    // MARK: - 60fps Damped Physics & Spatial Anchor Projection Loop

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt = lastFrameTime == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, time - lastFrameTime))
        lastFrameTime = time
        let smooth = Float(1.0 - exp(-dt * 11.5))

        // 1. Damped rotation + gentle floating breathing levitation
        currentYaw += (targetYaw - currentYaw) * smooth
        currentPitch += (targetPitch - currentPitch) * smooth
        let breathY = Float(sin(time * 1.25) * 0.05)

        deviceRoot.eulerAngles = SCNVector3(currentPitch, currentYaw, 0)
        deviceRoot.position = SCNVector3(0, breathY, 0)

        // 2. Per-control normal-axis lift, physical press depression, emission & omni glow
        let fastSmooth = Float(1.0 - exp(-dt * 18.0))
        for ctrl in ScepterControlID.allCases {
            guard var rig = rigs[ctrl] else { continue }
            let isSelected = (selectedControl == ctrl)
            let isHovered = (hoveredControl == ctrl)
            let isPressed = rig.targetPress < -0.001

            let targetLift: Float = isSelected ? 0.042 : (isHovered ? 0.026 : 0.0)
            let targetGlow: Float = isPressed ? 1.0 : (isSelected ? 0.72 : (isHovered ? 0.45 : 0.0))

            rig.currentLift += (targetLift - rig.currentLift) * smooth
            rig.currentPress += (rig.targetPress - rig.currentPress) * fastSmooth
            rig.currentGlow += (targetGlow - rig.currentGlow) * smooth

            let normal = ctrl.localNormal
            let delta = rig.currentLift + rig.currentPress
            rig.moverNode.position = SCNVector3(
                rig.basePosition.x + normal.x * CGFloat(delta),
                rig.basePosition.y + normal.y * CGFloat(delta),
                rig.basePosition.z + normal.z * CGFloat(delta)
            )

            // Warm orange #FF791B emission + local omni glow
            let g = CGFloat(rig.currentGlow)
            rig.material.emission.contents = NSColor(
                srgbRed: 1.0 * g * 0.58,
                green: 0.475 * g * 0.42,
                blue: 0.106 * g * 0.16,
                alpha: 1.0
            )
            rig.glowLight.intensity = CGFloat(rig.currentGlow) * 680.0
            rigs[ctrl] = rig
        }

        // 3. Project 3D anchor nodes to 2D SwiftUI coordinates (~30-60Hz)
        guard time - lastAnchorPublishTime >= (1.0 / 60.0), let view = scnView else { return }
        lastAnchorPublishTime = time

        let viewBounds = view.bounds
        guard viewBounds.width > 10, viewBounds.height > 10 else { return }

        var projected: [ScepterControlID: ProjectedAnchorState] = [:]
        for ctrl in ScepterControlID.allCases {
            guard let rig = rigs[ctrl] else { continue }
            let worldPos = rig.anchorNode.presentation.worldPosition
            let proj = renderer.projectPoint(worldPos)
            let swiftUIPoint = CGPoint(
                x: CGFloat(proj.x),
                y: viewBounds.height - CGFloat(proj.y)
            )

            // Compute facing dot product against camera +Z vector to detect back-side occlusion
            let worldNormal = deviceRoot.presentation.convertVector(ctrl.localNormal, to: nil)
            let isOccluded = worldNormal.z < -0.18
            projected[ctrl] = ProjectedAnchorState(point: swiftUIPoint, isOccluded: isOccluded)
        }

        DispatchQueue.main.async { [weak self] in
            self?.onUpdateAnchors(projected)
        }
    }

    private static func makeSoftShadowImage() -> NSImage {
        let size = NSSize(width: 256, height: 256)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        let grad = NSGradient(colors: [
            NSColor(srgbRed: 0.12, green: 0.10, blue: 0.08, alpha: 0.18),
            NSColor(srgbRed: 0.12, green: 0.10, blue: 0.08, alpha: 0.06),
            NSColor.clear
        ])
        grad?.draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
        img.unlockFocus()
        return img
    }
}
