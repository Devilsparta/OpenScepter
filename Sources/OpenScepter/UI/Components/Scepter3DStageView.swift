import Cocoa
import OpenScepterCore
import SceneKit
import SwiftUI

// MARK: - 3D Cyber Prism Models & 4 Official Colorways

public enum ScepterColorway: String, CaseIterable, Identifiable {
    case cyberOrange = "活力橙"
    case obsidianBlack = "曜石黑"
    case titaniumBlueGray = "钛蓝灰"
    case ceramicWhite = "陶瓷白"

    public var id: String { rawValue }

    public var swatchColor: Color {
        switch self {
        case .cyberOrange: return Color(hex: 0xF16A18)
        case .obsidianBlack: return Color(hex: 0x222327)
        case .titaniumBlueGray: return Color(hex: 0x4E5869)
        case .ceramicWhite: return Color(hex: 0xECEDEF)
        }
    }

    var shellNSColor: NSColor {
        switch self {
        case .cyberOrange: return NSColor(srgbRed: 241/255, green: 106/255, blue: 24/255, alpha: 1)      // #F16A18
        case .obsidianBlack: return NSColor(srgbRed: 34/255, green: 35/255, blue: 39/255, alpha: 1)       // #222327
        case .titaniumBlueGray: return NSColor(srgbRed: 78/255, green: 88/255, blue: 105/255, alpha: 1)   // #4E5869
        case .ceramicWhite: return NSColor(srgbRed: 236/255, green: 237/255, blue: 239/255, alpha: 1)     // #ECEDEF
        }
    }

    var accentNSColor: NSColor {
        switch self {
        case .cyberOrange: return NSColor(srgbRed: 249/255, green: 146/255, blue: 69/255, alpha: 1)       // #F99245
        case .obsidianBlack: return NSColor(srgbRed: 56/255, green: 59/255, blue: 67/255, alpha: 1)       // #383B43
        case .titaniumBlueGray: return NSColor(srgbRed: 103/255, green: 115/255, blue: 135/255, alpha: 1) // #677387
        case .ceramicWhite: return NSColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1)                 // #FFFFFF
        }
    }

    var glassNSColor: NSColor {
        switch self {
        case .cyberOrange: return NSColor(srgbRed: 7/255, green: 7/255, blue: 9/255, alpha: 1)            // #070709
        case .obsidianBlack: return NSColor(srgbRed: 5/255, green: 5/255, blue: 6/255, alpha: 1)          // #050506
        case .titaniumBlueGray: return NSColor(srgbRed: 8/255, green: 10/255, blue: 14/255, alpha: 1)     // #080A0E
        case .ceramicWhite: return NSColor(srgbRed: 9/255, green: 10/255, blue: 13/255, alpha: 1)         // #090A0D
        }
    }

    var shellRoughness: CGFloat {
        switch self {
        case .cyberOrange: return 0.30
        case .obsidianBlack: return 0.34
        case .titaniumBlueGray: return 0.32
        case .ceramicWhite: return 0.24
        }
    }

    var shellMetalness: CGFloat {
        switch self {
        case .cyberOrange: return 0.08
        case .obsidianBlack: return 0.18
        case .titaniumBlueGray: return 0.42
        case .ceramicWhite: return 0.06
        }
    }
}

public enum ScepterControlID: String, CaseIterable, Identifiable {
    case keyB
    case keyC
    case keyA
    case wheel
    case touch

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .keyA: return "按键 A"
        case .keyB: return "按键 B"
        case .keyC: return "按键 C"
        case .wheel: return "滚轮"
        case .touch: return "触控板"
        }
    }

    public var keyBadge: String {
        switch self {
        case .keyA: return "F17"
        case .keyB: return "F18"
        case .keyC: return "F19"
        case .wheel: return "F20"
        case .touch: return "Touch"
        }
    }

    public var keyCode: UInt16? {
        switch self {
        case .keyA: return 64
        case .keyB: return 79
        case .keyC: return 80
        case .wheel: return 90
        case .touch: return nil
        }
    }

    public static func from(keyCode: UInt16) -> ScepterControlID? {
        switch keyCode {
        case 64: return .keyA
        case 79: return .keyB
        case 80: return .keyC
        case 90: return .wheel
        default: return nil
        }
    }

    /// Optimal showcase angles (yaw, pitch, roll in radians) when focusing this control.
    var focusAngles: (yaw: Float, pitch: Float, roll: Float) {
        switch self {
        case .keyB: return (0.42, 0.44, -0.05)    // tilt to show top-left sloped roof key
        case .keyC: return (0.86, 0.08, -0.04)    // swing right to highlight left vertical wall key
        case .keyA: return (-0.42, 0.24, 0.04)    // angle left to showcase upper-right 45° shoulder key
        case .wheel: return (-0.76, 0.06, 0.03)   // swing left to showcase right-edge knurled scroll wheel
        case .touch: return (0.22, 0.08, -0.04)   // clean front-facing showcase of dual-tone glass + touchpad
        }
    }

    /// Outward surface normal in device local space (used for normal-axis lift & occlusion check).
    var localNormal: SCNVector3 {
        switch self {
        case .keyA: return SCNVector3(0.6644, 0.7474, 0.0)   // upper-right 45° sloped shoulder
        case .keyB: return SCNVector3(-0.3304, 0.9439, 0.0)  // upper-left sloped roof plane
        case .keyC: return SCNVector3(-1.0, 0.0, 0.0)        // left vertical wall
        case .wheel: return SCNVector3(1.0, 0.0, 0.0)        // right vertical wall
        case .touch: return SCNVector3(0.0, 0.0, 1.0)        // front face
        }
    }
}

public struct ProjectedAnchorState: Equatable {
    public let point: CGPoint
    public let isOccluded: Bool
}

// MARK: - Full-Canvas SceneKit Representable for the Faceted Cyber Prism

public struct ScepterCyberPrismCanvasView: NSViewRepresentable {
    public let colorway: ScepterColorway
    public let selectedControl: ScepterControlID?
    public let hoveredControl: ScepterControlID?
    public let touchpadEnabled: Bool
    public let isDrawerOpen: Bool
    public let resetCameraToken: UUID
    public let hardwarePulse: HardwareKeyPulse?
    public let simulatedPressToken: UUID?
    public let onSelectControl: (ScepterControlID) -> Void
    public let onClickBackground: () -> Void
    public let onHoverControl: (ScepterControlID?) -> Void
    public let onUpdateAnchors: ([ScepterControlID: ProjectedAnchorState]) -> Void

    public init(
        colorway: ScepterColorway,
        selectedControl: ScepterControlID?,
        hoveredControl: ScepterControlID?,
        touchpadEnabled: Bool,
        isDrawerOpen: Bool,
        resetCameraToken: UUID,
        hardwarePulse: HardwareKeyPulse?,
        simulatedPressToken: UUID?,
        onSelectControl: @escaping (ScepterControlID) -> Void,
        onClickBackground: @escaping () -> Void,
        onHoverControl: @escaping (ScepterControlID?) -> Void,
        onUpdateAnchors: @escaping ([ScepterControlID: ProjectedAnchorState]) -> Void
    ) {
        self.colorway = colorway
        self.selectedControl = selectedControl
        self.hoveredControl = hoveredControl
        self.touchpadEnabled = touchpadEnabled
        self.isDrawerOpen = isDrawerOpen
        self.resetCameraToken = resetCameraToken
        self.hardwarePulse = hardwarePulse
        self.simulatedPressToken = simulatedPressToken
        self.onSelectControl = onSelectControl
        self.onClickBackground = onClickBackground
        self.onHoverControl = onHoverControl
        self.onUpdateAnchors = onUpdateAnchors
    }

    public func makeCoordinator() -> CyberPrism3DCoordinator {
        CyberPrism3DCoordinator(
            onSelectControl: onSelectControl,
            onClickBackground: onClickBackground,
            onHoverControl: onHoverControl,
            onUpdateAnchors: onUpdateAnchors
        )
    }

    public func makeNSView(context: Context) -> InteractivePrismSCNView {
        let view = InteractivePrismSCNView()
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.allowsCameraControl = false
        view.autoenablesDefaultLighting = false
        view.isPlaying = true
        view.rendersContinuously = true
        view.preferredFramesPerSecond = 60

        context.coordinator.attach(to: view)
        context.coordinator.applyColorway(colorway, touchpadEnabled: touchpadEnabled)
        context.coordinator.resetToHeroPerspective(immediate: true)
        return view
    }

    public func updateNSView(_ nsView: InteractivePrismSCNView, context: Context) {
        context.coordinator.onSelectControl = onSelectControl
        context.coordinator.onClickBackground = onClickBackground
        context.coordinator.onHoverControl = onHoverControl
        context.coordinator.onUpdateAnchors = onUpdateAnchors

        context.coordinator.applyColorway(colorway, touchpadEnabled: touchpadEnabled)
        context.coordinator.updateInteractionState(
            selected: selectedControl,
            hovered: hoveredControl,
            isDrawerOpen: isDrawerOpen
        )

        if context.coordinator.lastResetToken != resetCameraToken {
            context.coordinator.lastResetToken = resetCameraToken
            context.coordinator.resetToHeroPerspective(immediate: false)
        }

        if let pulse = hardwarePulse, context.coordinator.lastHardwarePulseToken != pulse.token {
            context.coordinator.lastHardwarePulseToken = pulse.token
            if let ctrl = ScepterControlID.from(keyCode: pulse.keyCode) {
                context.coordinator.applyPhysicalPress(control: ctrl, isDown: pulse.isDown)
            }
        }

        if let simToken = simulatedPressToken, context.coordinator.lastSimPressToken != simToken {
            context.coordinator.lastSimPressToken = simToken
            context.coordinator.triggerSimulatedPress(control: selectedControl ?? .keyA)
        }
    }
}

// MARK: - Interactive Mouse-Tracking SCNView

public final class InteractivePrismSCNView: SCNView {
    var onDragDelta: ((CGFloat, CGFloat) -> Void)?
    var onClickPoint: ((CGPoint) -> Void)?
    var onHoverPoint: ((CGPoint?) -> Void)?
    var isPointOverControl: ((CGPoint) -> Bool)?

    private var dragStartPoint: CGPoint?
    private var lastDragPoint: CGPoint?
    private var isDragging = false
    private var trackingAreaRef: NSTrackingArea?

    public override func updateTrackingAreas() {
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

    public override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        dragStartPoint = pt
        lastDragPoint = pt
        isDragging = false
        NSCursor.closedHand.set()
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let prev = lastDragPoint, let start = dragStartPoint else { return }
        if hypot(pt.x - start.x, pt.y - start.y) > 3.5 {
            isDragging = true
        }
        let dx = pt.x - prev.x
        let dy = pt.y - prev.y
        lastDragPoint = pt
        onDragDelta?(dx, dy)
        NSCursor.closedHand.set()
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !isDragging {
            onClickPoint?(pt)
        }
        dragStartPoint = nil
        lastDragPoint = nil
        isDragging = false
        updateCursor(at: pt)
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        onHoverPoint?(pt)
        updateCursor(at: pt)
    }

    public override func mouseExited(with event: NSEvent) {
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

// MARK: - 1:1 Procedural Millimeter-Accurate Faceted Cyber Prism Builder & 60fps Renderer

public final class CyberPrism3DCoordinator: NSObject, SCNSceneRendererDelegate {
    /// 1mm = 0.032 SceneKit units.
    private static let mm: CGFloat = 0.032
    /// Default 3-face perspective: +28° Y, +8° X, -5° Z.
    private static let defaultYaw: Float = 0.49
    private static let defaultPitch: Float = 0.14
    private static let defaultRoll: Float = -0.087

    var onSelectControl: (ScepterControlID) -> Void
    var onClickBackground: () -> Void
    var onHoverControl: (ScepterControlID?) -> Void
    var onUpdateAnchors: ([ScepterControlID: ProjectedAnchorState]) -> Void

    var lastResetToken: UUID?
    var lastHardwarePulseToken: UUID?
    var lastSimPressToken: UUID?

    private weak var scnView: InteractivePrismSCNView?
    private let scene = SCNScene()
    private let stageShiftNode = SCNNode()
    private let deviceRoot = SCNNode()
    private let shadowNode = SCNNode()

    private var shellMaterial: SCNMaterial?
    private var glassMaterial: SCNMaterial?
    private var wheelRibMaterial: SCNMaterial?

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
    private var appliedColorway: ScepterColorway?
    private var appliedTouchpadEnabled: Bool = true
    private var selectedControl: ScepterControlID?
    private var hoveredControl: ScepterControlID?

    private var currentYaw: Float = defaultYaw
    private var currentPitch: Float = defaultPitch
    private var currentRoll: Float = defaultRoll
    private var targetYaw: Float = defaultYaw
    private var targetPitch: Float = defaultPitch
    private var targetRoll: Float = defaultRoll

    private var currentShiftX: Float = 0
    private var targetShiftX: Float = 0

    private var lastFrameTime: TimeInterval = 0
    private var lastAnchorPublishTime: TimeInterval = 0

    init(
        onSelectControl: @escaping (ScepterControlID) -> Void,
        onClickBackground: @escaping () -> Void,
        onHoverControl: @escaping (ScepterControlID?) -> Void,
        onUpdateAnchors: @escaping ([ScepterControlID: ProjectedAnchorState]) -> Void
    ) {
        self.onSelectControl = onSelectControl
        self.onClickBackground = onClickBackground
        self.onHoverControl = onHoverControl
        self.onUpdateAnchors = onUpdateAnchors
        super.init()
        buildCyberPrismScene()
    }

    func attach(to view: InteractivePrismSCNView) {
        self.scnView = view
        view.scene = scene
        view.delegate = self

        view.onDragDelta = { [weak self] dx, dy in
            guard let self else { return }
            self.targetYaw += Float(dx) * 0.011
            self.targetPitch = min(0.85, max(-0.75, self.targetPitch + Float(dy) * 0.009))
            self.targetRoll = 0
        }

        view.onClickPoint = { [weak self] pt in
            guard let self else { return }
            if let hit = self.hitControl(at: pt) {
                self.focus(on: hit)
                DispatchQueue.main.async {
                    self.onSelectControl(hit)
                }
            } else {
                DispatchQueue.main.async {
                    self.onClickBackground()
                }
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

    func updateInteractionState(selected: ScepterControlID?, hovered: ScepterControlID?, isDrawerOpen: Bool) {
        if selected != selectedControl {
            selectedControl = selected
            if let selected {
                focus(on: selected)
            } else {
                resetToHeroPerspective(immediate: false)
            }
        }
        hoveredControl = hovered
        targetShiftX = isDrawerOpen ? -0.48 : 0.0
    }

    func focus(on control: ScepterControlID) {
        let angles = control.focusAngles
        targetYaw = angles.yaw
        targetPitch = angles.pitch
        targetRoll = angles.roll
    }

    func resetToHeroPerspective(immediate: Bool) {
        targetYaw = Self.defaultYaw
        targetPitch = Self.defaultPitch
        targetRoll = Self.defaultRoll
        if immediate {
            currentYaw = Self.defaultYaw
            currentPitch = Self.defaultPitch
            currentRoll = Self.defaultRoll
        }
    }

    func applyPhysicalPress(control: ScepterControlID, isDown: Bool) {
        rigs[control]?.targetPress = isDown ? -0.055 : 0.0
    }

    func triggerSimulatedPress(control: ScepterControlID) {
        focus(on: control)
        rigs[control]?.targetPress = -0.055
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
            self?.rigs[control]?.targetPress = 0.0
        }
    }

    func applyColorway(_ colorway: ScepterColorway, touchpadEnabled: Bool) {
        guard appliedColorway != colorway || appliedTouchpadEnabled != touchpadEnabled else { return }
        appliedColorway = colorway
        appliedTouchpadEnabled = touchpadEnabled

        shellMaterial?.diffuse.contents = colorway.shellNSColor
        shellMaterial?.roughness.contents = colorway.shellRoughness
        shellMaterial?.metalness.contents = colorway.shellMetalness
        glassMaterial?.diffuse.contents = colorway.glassNSColor

        let accent = colorway.accentNSColor
        rigs[.keyA]?.material.diffuse.contents = accent
        rigs[.keyB]?.material.diffuse.contents = accent
        rigs[.keyC]?.material.diffuse.contents = accent
        rigs[.wheel]?.material.diffuse.contents = accent

        if touchpadEnabled {
            rigs[.touch]?.material.diffuse.contents = accent
            rigs[.touch]?.material.roughness.contents = 0.24
        } else {
            // Muted dimmed touchpad state when switched OFF
            let dimmed = colorway.shellNSColor.blended(withFraction: 0.35, of: .black) ?? colorway.shellNSColor
            rigs[.touch]?.material.diffuse.contents = dimmed
            rigs[.touch]?.material.roughness.contents = 0.55
        }

        wheelRibMaterial?.diffuse.contents = accent.blended(withFraction: 0.28, of: .black) ?? accent
    }

    // MARK: - Scene Construction

    private func buildCyberPrismScene() {
        let s = Self.mm

        // Studio Perspective Camera
        let cameraNode = SCNNode()
        let camera = SCNCamera()
        camera.fieldOfView = 33
        camera.zNear = 0.1
        camera.zFar = 50
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0.04, 6.25)
        scene.rootNode.addChildNode(cameraNode)

        // Balanced soft industrial studio lighting
        addLight(type: .ambient, color: NSColor(white: 0.99, alpha: 1), intensity: 480, position: SCNVector3(0, 0, 0))
        addLight(type: .omni, color: NSColor(srgbRed: 1.0, green: 0.985, blue: 0.96, alpha: 1), intensity: 1180, position: SCNVector3(3.0, 3.8, 4.6))
        addLight(type: .omni, color: NSColor(srgbRed: 0.90, green: 0.94, blue: 1.0, alpha: 1), intensity: 640, position: SCNVector3(-3.6, 1.4, 3.4))
        addLight(type: .omni, color: NSColor(srgbRed: 1.0, green: 0.88, blue: 0.78, alpha: 1), intensity: 660, position: SCNVector3(0.4, 2.6, -3.8))

        scene.rootNode.addChildNode(stageShiftNode)

        // Soft elliptical ground air-contact shadow below the levitating prism
        let shadowPlane = SCNPlane(width: 2.35, height: 1.65)
        let shadowMat = SCNMaterial()
        shadowMat.diffuse.contents = Self.makeSoftEllipticalShadowImage()
        shadowMat.lightingModel = .constant
        shadowMat.isDoubleSided = true
        shadowMat.writesToDepthBuffer = false
        shadowPlane.materials = [shadowMat]
        shadowNode.geometry = shadowPlane
        shadowNode.eulerAngles = SCNVector3(-Float.pi / 2, 0, 0)
        shadowNode.position = SCNVector3(0, -1.78, 0)
        stageShiftNode.addChildNode(shadowNode)

        stageShiftNode.addChildNode(deviceRoot)

        // 1. Exact 8-Vertex Asymmetric Faceted Cyber Prism Shell (58mm × 86mm × 14.8mm)
        let shellVerticesMM: [CGPoint] = [
            CGPoint(x: 11, y: 43),   // 1. Top peak right-of-center ridge
            CGPoint(x: -29, y: 29),  // 2. Top-left sloped roof cut (Button B facet)
            CGPoint(x: -29, y: -30), // 3. Left vertical wall (Button C facet)
            CGPoint(x: -10, y: -43), // 4. Bottom-left bevel corner
            CGPoint(x: 14, y: -43),  // 5. Bottom horizontal base (USB-C facet)
            CGPoint(x: 29, y: -23),  // 6. Bottom-right signature 50° cyber chamfer
            CGPoint(x: 29, y: 27)    // 7. Right vertical wall (Scroll Wheel facet) -> closes to (11,43) Button A slope
        ]
        let shellPath = Self.makeRoundedPolygonPath(
            pointsMM: shellVerticesMM,
            cornerRadiusMM: 2.6,
            scale: s
        )
        let depth = 14.8 * s
        let halfZ = depth / 2.0
        let shellShape = SCNShape(path: shellPath, extrusionDepth: depth)
        shellShape.chamferRadius = 1.9 * s
        shellShape.chamferMode = .both

        let sMat = makePBRMaterial(color: ScepterColorway.cyberOrange.shellNSColor, roughness: 0.30, metalness: 0.08)
        self.shellMaterial = sMat
        shellShape.materials = [sMat]
        let shellNode = SCNNode(geometry: shellShape)
        deviceRoot.addChildNode(shellNode)

        // 2. Front Left Obsidian AG Glass Vertical Strip (x ∈ [-26.6, -7.5], follows roof slope & bottom bevel)
        let glassVerticesMM: [CGPoint] = [
            CGPoint(x: -7.5, y: 34.4),
            CGPoint(x: -26.5, y: 27.6),
            CGPoint(x: -26.5, y: -28.6),
            CGPoint(x: -10.0, y: -40.3),
            CGPoint(x: -7.5, y: -40.3)
        ]
        let glassPath = Self.makeRoundedPolygonPath(
            pointsMM: glassVerticesMM,
            cornerRadiusMM: 1.8,
            scale: s
        )
        let glassShape = SCNShape(path: glassPath, extrusionDepth: 0.55 * s)
        glassShape.chamferRadius = 0.14 * s
        let gMat = makePBRMaterial(color: ScepterColorway.cyberOrange.glassNSColor, roughness: 0.12, metalness: 0.08)
        self.glassMaterial = gMat
        glassShape.materials = [gMat]
        let glassNode = SCNNode(geometry: glassShape)
        glassNode.position = SCNVector3(0, 0, halfZ + 0.08 * s)
        deviceRoot.addChildNode(glassNode)

        // Subtle vertical micro-separator seam along the black-orange boundary
        let seamGeo = SCNBox(width: 0.45 * s, height: 73.5 * s, length: 0.35 * s, chamferRadius: 0.1 * s)
        let seamMat = makePBRMaterial(color: NSColor(white: 0.06, alpha: 0.55), roughness: 0.5, metalness: 0.1)
        seamGeo.materials = [seamMat]
        let seamNode = SCNNode(geometry: seamGeo)
        seamNode.position = SCNVector3(-6.7 * s, -2.5 * s, halfZ + 0.02 * s)
        deviceRoot.addChildNode(seamNode)

        // 3. Front Right Flush Large Touchpad (x ∈ [-4.8, +26.2], y ∈ [-20, +25])
        let touchW = 31.0 * s
        let touchH = 45.0 * s
        let touchPath = NSBezierPath(
            roundedRect: NSRect(x: -touchW / 2, y: -touchH / 2, width: touchW, height: touchH),
            xRadius: 2.5 * s,
            yRadius: 2.5 * s
        )
        let touchShape = SCNShape(path: touchPath, extrusionDepth: 0.5 * s)
        touchShape.chamferRadius = 0.16 * s
        let touchMat = makePBRMaterial(color: ScepterColorway.cyberOrange.accentNSColor, roughness: 0.24, metalness: 0.06)
        touchShape.materials = [touchMat]
        let touchMover = SCNNode(geometry: touchShape)
        touchMover.name = "control_touch"
        let touchBase = SCNVector3(10.7 * s, 2.5 * s, halfZ + 0.06 * s)
        touchMover.position = touchBase
        deviceRoot.addChildNode(touchMover)

        registerControlRig(
            control: .touch,
            mover: touchMover,
            basePosition: touchBase,
            anchorOffset: SCNVector3(5.0 * s, -7.0 * s, 0.4 * s),
            material: touchMat
        )

        // 4. Upper-Right Forehead 5 Slanted Micro-Engraved Acoustic Grooves (/////)
        let grooveMat = makePBRMaterial(color: NSColor(srgbRed: 0.36, green: 0.14, blue: 0.04, alpha: 0.55), roughness: 0.75, metalness: 0.1)
        for i in 0..<5 {
            let gx = (2.2 + CGFloat(i) * 3.6) * s
            let groove = SCNBox(width: 0.95 * s, height: 6.8 * s, length: 0.28 * s, chamferRadius: 0.35 * s)
            groove.materials = [grooveMat]
            let gNode = SCNNode(geometry: groove)
            gNode.position = SCNVector3(gx, 32.2 * s, halfZ + 0.03 * s)
            // 65° slant matching /////
            gNode.eulerAngles = SCNVector3(0, 0, -0.436)
            deviceRoot.addChildNode(gNode)
        }

        // 5. Button A (keyA / F17) — Upper-Right 45° Sloped Shoulder between (+11,+43) & (+29,+27)
        let keyAMat = makePBRMaterial(color: ScepterColorway.cyberOrange.accentNSColor, roughness: 0.24, metalness: 0.12)
        let keyAGeo = SCNBox(width: 15.8 * s, height: 2.4 * s, length: 8.6 * s, chamferRadius: 0.9 * s)
        keyAGeo.materials = [keyAMat]
        let keyAMover = SCNNode(geometry: keyAGeo)
        keyAMover.name = "control_keyA"
        let slopeAngleA = Float(atan2(-16.0, 18.0)) // ~ -0.7266 rad
        keyAMover.eulerAngles = SCNVector3(0, 0, slopeAngleA)
        let keyABase = SCNVector3(20.4 * s, 35.4 * s, 0)
        keyAMover.position = keyABase
        deviceRoot.addChildNode(keyAMover)

        registerControlRig(
            control: .keyA,
            mover: keyAMover,
            basePosition: keyABase,
            anchorOffset: SCNVector3(0, 1.5 * s, 0),
            material: keyAMat
        )

        // 6. Button B (keyB / F18) — Flush on Upper-Left Sloped Roof between (-29,+29) & (+11,+43)
        let keyBMat = makePBRMaterial(color: ScepterColorway.cyberOrange.accentNSColor, roughness: 0.24, metalness: 0.12)
        let keyBGeo = SCNBox(width: 18.5 * s, height: 2.2 * s, length: 8.2 * s, chamferRadius: 0.85 * s)
        keyBGeo.materials = [keyBMat]
        let keyBMover = SCNNode(geometry: keyBGeo)
        keyBMover.name = "control_keyB"
        let slopeAngleB = Float(atan2(14.0, 40.0)) // ~ +0.3367 rad
        keyBMover.eulerAngles = SCNVector3(0, 0, slopeAngleB)
        let keyBBase = SCNVector3(-9.6 * s, 36.1 * s, 0)
        keyBMover.position = keyBBase
        deviceRoot.addChildNode(keyBMover)

        registerControlRig(
            control: .keyB,
            mover: keyBMover,
            basePosition: keyBBase,
            anchorOffset: SCNVector3(0, 1.4 * s, 0),
            material: keyBMat
        )

        // 7. Button C (keyC / F19) — Vertical Elongated Capsule on Left Vertical Wall (y ∈ [+4, +20])
        let keyCMat = makePBRMaterial(color: ScepterColorway.cyberOrange.accentNSColor, roughness: 0.24, metalness: 0.12)
        let keyCGeo = SCNBox(width: 2.2 * s, height: 16.0 * s, length: 7.4 * s, chamferRadius: 0.9 * s)
        keyCGeo.materials = [keyCMat]
        let keyCMover = SCNNode(geometry: keyCGeo)
        keyCMover.name = "control_keyC"
        let keyCBase = SCNVector3(-29.2 * s, 12.0 * s, 0)
        keyCMover.position = keyCBase
        deviceRoot.addChildNode(keyCMover)

        registerControlRig(
            control: .keyC,
            mover: keyCMover,
            basePosition: keyCBase,
            anchorOffset: SCNVector3(-1.3 * s, 0, 0),
            material: keyCMat
        )

        // 8. Knurled Disc Scroll Wheel (wheel / F20) — Right Vertical Wall Upper (y ∈ [+6, +21], protrudes +2.2mm)
        let wMat = makePBRMaterial(color: ScepterColorway.cyberOrange.accentNSColor, roughness: 0.22, metalness: 0.45)
        let ribMat = makePBRMaterial(color: NSColor(white: 0.42, alpha: 1), roughness: 0.28, metalness: 0.72)
        self.wheelRibMaterial = ribMat

        let wheelMover = SCNNode()
        wheelMover.name = "control_wheel"
        let wheelRadius = 7.5 * s
        let wheelThickness = 7.0 * s
        // Center at x = (29 - 7.5 + 2.2) = 23.7mm so it protrudes exactly 2.2mm past right edge
        let wheelBase = SCNVector3(23.7 * s, 13.5 * s, 0)
        wheelMover.position = wheelBase

        let wheelDrum = SCNCylinder(radius: wheelRadius, height: wheelThickness)
        wheelDrum.radialSegmentCount = 36
        wheelDrum.materials = [wMat]
        let drumNode = SCNNode(geometry: wheelDrum)
        drumNode.name = "control_wheel"
        drumNode.eulerAngles = SCNVector3(Float.pi / 2, 0, 0)
        wheelMover.addChildNode(drumNode)

        for i in 0..<18 {
            let angle = Float(i) * (Float.pi * 2 / 18)
            let rib = SCNBox(width: 0.55 * s, height: 0.65 * s, length: wheelThickness + 0.15 * s, chamferRadius: 0.14 * s)
            rib.materials = [ribMat]
            let ribNode = SCNNode(geometry: rib)
            ribNode.name = "control_wheel"
            ribNode.position = SCNVector3(CGFloat(cos(angle)) * (wheelRadius - 0.1 * s), CGFloat(sin(angle)) * (wheelRadius - 0.1 * s), 0)
            ribNode.eulerAngles = SCNVector3(0, 0, angle)
            wheelMover.addChildNode(ribNode)
        }
        deviceRoot.addChildNode(wheelMover)

        registerControlRig(
            control: .wheel,
            mover: wheelMover,
            basePosition: wheelBase,
            anchorOffset: SCNVector3(wheelRadius + 0.4 * s, 0, 0),
            material: wMat
        )

        // 9. Bottom Metallic USB-C Port Ring
        let usbcRingMat = makePBRMaterial(color: NSColor(white: 0.76, alpha: 1), roughness: 0.22, metalness: 0.88)
        let usbcRing = SCNBox(width: 9.6 * s, height: 0.9 * s, length: 3.6 * s, chamferRadius: 1.5 * s)
        usbcRing.materials = [usbcRingMat]
        let usbcRingNode = SCNNode(geometry: usbcRing)
        usbcRingNode.position = SCNVector3(2.0 * s, -43.0 * s, 0)
        deviceRoot.addChildNode(usbcRingNode)

        let usbcHoleMat = makePBRMaterial(color: NSColor(white: 0.08, alpha: 1), roughness: 0.5, metalness: 0.2)
        let usbcHole = SCNBox(width: 7.8 * s, height: 1.0 * s, length: 2.2 * s, chamferRadius: 0.9 * s)
        usbcHole.materials = [usbcHoleMat]
        let usbcHoleNode = SCNNode(geometry: usbcHole)
        usbcHoleNode.position = SCNVector3(2.0 * s, -43.1 * s, 0)
        deviceRoot.addChildNode(usbcHoleNode)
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
        glow.color = NSColor(srgbRed: 0.953, green: 0.427, blue: 0.110, alpha: 1.0) // #F36D1C
        glow.intensity = 0
        glow.attenuationStartDistance = 0.05
        glow.attenuationEndDistance = 1.65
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

    /// Creates a crisp closed rounded-corner polygon `NSBezierPath` from clockwise/CCW millimeter vertices.
    private static func makeRoundedPolygonPath(
        pointsMM: [CGPoint],
        cornerRadiusMM: CGFloat,
        scale: CGFloat
    ) -> NSBezierPath {
        let pts = pointsMM.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
        let r = cornerRadiusMM * scale
        let n = pts.count
        let path = NSBezierPath()
        guard n >= 3 else { return path }

        for i in 0..<n {
            let prev = pts[(i - 1 + n) % n]
            let curr = pts[i]
            let next = pts[(i + 1) % n]

            let vIn = CGPoint(x: prev.x - curr.x, y: prev.y - curr.y)
            let vOut = CGPoint(x: next.x - curr.x, y: next.y - curr.y)
            let lenIn = hypot(vIn.x, vIn.y)
            let lenOut = hypot(vOut.x, vOut.y)
            let trim = min(r, min(lenIn, lenOut) * 0.42)

            let pStart = CGPoint(x: curr.x + vIn.x / lenIn * trim, y: curr.y + vIn.y / lenIn * trim)
            let pEnd = CGPoint(x: curr.x + vOut.x / lenOut * trim, y: curr.y + vOut.y / lenOut * trim)

            if i == 0 {
                path.move(to: pStart)
            } else {
                path.line(to: pStart)
            }

            // Quadratic Bezier corner converted accurately to cubic control points
            let cp1 = CGPoint(x: pStart.x + (curr.x - pStart.x) * (2.0 / 3.0), y: pStart.y + (curr.y - pStart.y) * (2.0 / 3.0))
            let cp2 = CGPoint(x: pEnd.x + (curr.x - pEnd.x) * (2.0 / 3.0), y: pEnd.y + (curr.y - pEnd.y) * (2.0 / 3.0))
            path.curve(to: pEnd, controlPoint1: cp1, controlPoint2: cp2)
        }

        path.close()
        return path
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

    // MARK: - 60fps Damped Animation & Spatial Projection Loop

    public func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt = lastFrameTime == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, time - lastFrameTime))
        lastFrameTime = time
        let smooth = Float(1.0 - exp(-dt * 11.0))
        let fastSmooth = Float(1.0 - exp(-dt * 19.0))

        // 1. Damped 3D attitude + breathing levitation + drawer slide shift
        currentYaw += (targetYaw - currentYaw) * smooth
        currentPitch += (targetPitch - currentPitch) * smooth
        currentRoll += (targetRoll - currentRoll) * smooth
        currentShiftX += (targetShiftX - currentShiftX) * smooth

        let breathY = Float(sin(time * 1.25) * 0.048)
        stageShiftNode.position = SCNVector3(currentShiftX, 0, 0)
        deviceRoot.eulerAngles = SCNVector3(currentPitch, currentYaw, currentRoll)
        deviceRoot.position = SCNVector3(0, breathY, 0)

        // Subtle shadow scale breathing in sync with height
        let shadowScale = CGFloat(1.0 - breathY * 0.65)
        shadowNode.scale = SCNVector3(shadowScale, shadowScale, 1)

        // 2. Per-control normal-axis lift, press depression, orange emission & omni glow
        for ctrl in ScepterControlID.allCases {
            guard var rig = rigs[ctrl] else { continue }
            let isSelected = (selectedControl == ctrl)
            let isHovered = (hoveredControl == ctrl)
            let isPressed = rig.targetPress < -0.001

            let targetLift: Float = isSelected ? 0.048 : (isHovered ? 0.028 : 0.0)
            let targetGlow: Float = isPressed ? 1.0 : (isSelected ? 0.72 : (isHovered ? 0.42 : 0.0))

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

            let g = CGFloat(rig.currentGlow)
            rig.material.emission.contents = NSColor(
                srgbRed: 0.96 * g * 0.55,
                green: 0.42 * g * 0.40,
                blue: 0.10 * g * 0.14,
                alpha: 1.0
            )
            rig.glowLight.intensity = g * 720.0
            rigs[ctrl] = rig
        }

        // 3. Project all 5 surface anchors to 2D SwiftUI coordinates at 60fps
        guard time - lastAnchorPublishTime >= (1.0 / 60.0), let view = scnView else { return }
        lastAnchorPublishTime = time

        let viewBounds = view.bounds
        guard viewBounds.width > 10, viewBounds.height > 10 else { return }

        var projected: [ScepterControlID: ProjectedAnchorState] = [:]
        for ctrl in ScepterControlID.allCases {
            guard let rig = rigs[ctrl] else { continue }
            let worldPos = rig.anchorNode.presentation.worldPosition
            let proj = renderer.projectPoint(worldPos)
            let pt = CGPoint(x: CGFloat(proj.x), y: viewBounds.height - CGFloat(proj.y))

            let worldNormal = deviceRoot.presentation.convertVector(ctrl.localNormal, to: nil)
            let isOccluded = worldNormal.z < -0.22
            projected[ctrl] = ProjectedAnchorState(point: pt, isOccluded: isOccluded)
        }

        DispatchQueue.main.async { [weak self] in
            self?.onUpdateAnchors(projected)
        }
    }

    private static func makeSoftEllipticalShadowImage() -> NSImage {
        let size = NSSize(width: 256, height: 256)
        let img = NSImage(size: size)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: size)
        let grad = NSGradient(colors: [
            NSColor(srgbRed: 0.14, green: 0.11, blue: 0.09, alpha: 0.22),
            NSColor(srgbRed: 0.14, green: 0.11, blue: 0.09, alpha: 0.08),
            NSColor.clear
        ])
        grad?.draw(in: NSBezierPath(ovalIn: rect), relativeCenterPosition: .zero)
        img.unlockFocus()
        return img
    }
}
