import Cocoa
import OpenScepterCore
import SwiftUI
import WebKit

// MARK: - 4 Official Colorways & Interactive Controls

public enum ScepterColorway: String, CaseIterable, Identifiable {
    case cyberOrange = "活力橙"
    case obsidianBlack = "岩石黑"
    case titaniumBlueGray = "午夜蓝"
    case ceramicWhite = "极简白"

    public var id: String { rawValue }

    /// Exact official `BindingsDeviceStage` theme identifier (`an[theme]`).
    public var stageThemeKey: String {
        switch self {
        case .cyberOrange: return "orange"
        case .obsidianBlack: return "rock"
        case .titaniumBlueGray: return "night"
        case .ceramicWhite: return "white"
        }
    }

    public var swatchColor: Color {
        switch self {
        case .cyberOrange: return Color(hex: 0xE85A1B)
        case .obsidianBlack: return Color(hex: 0x26292E)
        case .titaniumBlueGray: return Color(hex: 0x455166)
        case .ceramicWhite: return Color(hex: 0xE1E4E7)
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

    /// Official `BindingsDeviceStage` control key (`A`, `B`, `C`, `Wheel`, `Touch`).
    public var stageControlKey: String {
        switch self {
        case .keyA: return "A"
        case .keyB: return "B"
        case .keyC: return "C"
        case .wheel: return "Wheel"
        case .touch: return "Touch"
        }
    }

    public static func from(stageKey: String) -> ScepterControlID? {
        switch stageKey {
        case "A": return .keyA
        case "B": return .keyB
        case "C": return .keyC
        case "Wheel": return .wheel
        case "Touch": return .touch
        default: return nil
        }
    }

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
}

public struct ProjectedAnchorState: Equatable {
    public let point: CGPoint
    public let isOccluded: Bool
}

// MARK: - Custom Offline Scheme Handler (`openscepter://`)

private final class ScepterStageSchemeHandler: NSObject, WKURLSchemeHandler {
    private let stageHTMLData: Data

    override init() {
        self.stageHTMLData = Data(ScepterWebGL2StageTemplate.html.utf8)
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(NSError(domain: "OpenScepterStage", code: 400))
            return
        }

        if url.host == "stage" {
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "text/html; charset=utf-8",
                    "Content-Length": "\(stageHTMLData.count)",
                    "Cache-Control": "no-store"
                ]
            )!
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(stageHTMLData)
            urlSchemeTask.didFinish()
            return
        }

        if url.host == "assets" && url.path == "/device.glb" {
            if let glbData = OfficialModelAssetLoader.shared.loadCachedOfficialGLB() {
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "model/gltf-binary",
                        "Content-Length": "\(glbData.count)",
                        "Access-Control-Allow-Origin": "*",
                        "Cache-Control": "max-age=3600"
                    ]
                )!
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(glbData)
                urlSchemeTask.didFinish()
            } else {
                // Local WhisPrompt.app not installed -> signal WebGL2 stage to use procedural 10-part CAD mesh.
                let empty = Data()
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 404,
                    httpVersion: "HTTP/1.1",
                    headerFields: [
                        "Content-Type": "text/plain",
                        "Content-Length": "0"
                    ]
                )!
                urlSchemeTask.didReceive(response)
                urlSchemeTask.didReceive(empty)
                urlSchemeTask.didFinish()
            }
            return
        }

        let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}

// MARK: - Full-Canvas Offline WebGL2 Stage Representable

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

    public func makeCoordinator() -> WebGL2StageCoordinator {
        WebGL2StageCoordinator(
            onSelectControl: onSelectControl,
            onClickBackground: onClickBackground,
            onHoverControl: onHoverControl,
            onUpdateAnchors: onUpdateAnchors
        )
    }

    public func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(ScepterStageSchemeHandler(), forURLScheme: "openscepter")
        config.userContentController.add(context.coordinator, name: "scepterStage")
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.setValue(false, forKey: "drawsBackground")
        webView.allowsMagnification = false
        webView.allowsBackForwardNavigationGestures = false

        context.coordinator.webView = webView
        context.coordinator.pendingTheme = colorway.stageThemeKey
        context.coordinator.pendingTouchEnabled = touchpadEnabled
        context.coordinator.pendingFocused = selectedControl?.stageControlKey
        context.coordinator.pendingHighlighted = hoveredControl?.stageControlKey
        context.coordinator.pendingDrawerOpen = isDrawerOpen

        if let url = URL(string: "openscepter://stage/index.html") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    public func updateNSView(_ nsView: WKWebView, context: Context) {
        let c = context.coordinator
        c.onSelectControl = onSelectControl
        c.onClickBackground = onClickBackground
        c.onHoverControl = onHoverControl
        c.onUpdateAnchors = onUpdateAnchors

        c.syncState(
            theme: colorway.stageThemeKey,
            focused: selectedControl?.stageControlKey,
            highlighted: hoveredControl?.stageControlKey,
            touchEnabled: touchpadEnabled,
            drawerOpen: isDrawerOpen
        )

        if c.lastResetToken != resetCameraToken {
            c.lastResetToken = resetCameraToken
            c.resetView()
        }

        if let pulse = hardwarePulse, c.lastHardwarePulseToken != pulse.token {
            c.lastHardwarePulseToken = pulse.token
            if let ctrl = ScepterControlID.from(keyCode: pulse.keyCode) {
                c.sendHardwarePulse(control: ctrl.stageControlKey, isDown: pulse.isDown)
            }
        }

        if let simToken = simulatedPressToken, c.lastSimPressToken != simToken {
            c.lastSimPressToken = simToken
            let targetCtrl = (selectedControl ?? .keyA).stageControlKey
            c.triggerSimulatedPress(control: targetCtrl)
        }
    }

    public static func dismantleNSView(_ nsView: WKWebView, coordinator: WebGL2StageCoordinator) {
        nsView.configuration.userContentController.removeScriptMessageHandler(forName: "scepterStage")
        coordinator.webView = nil
    }
}

// MARK: - Swift <-> WebGL2 Bridge Coordinator

public final class WebGL2StageCoordinator: NSObject, WKScriptMessageHandler {
    var onSelectControl: (ScepterControlID) -> Void
    var onClickBackground: () -> Void
    var onHoverControl: (ScepterControlID?) -> Void
    var onUpdateAnchors: ([ScepterControlID: ProjectedAnchorState]) -> Void

    weak var webView: WKWebView?
    var lastResetToken: UUID?
    var lastHardwarePulseToken: UUID?
    var lastSimPressToken: UUID?

    var isStageReady = false
    var pendingTheme: String = "orange"
    var pendingFocused: String?
    var pendingHighlighted: String?
    var pendingTouchEnabled: Bool = true
    var pendingDrawerOpen: Bool = false

    private var lastSyncedJSON: String = ""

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
    }

    func syncState(
        theme: String,
        focused: String?,
        highlighted: String?,
        touchEnabled: Bool,
        drawerOpen: Bool
    ) {
        pendingTheme = theme
        pendingFocused = focused
        pendingHighlighted = highlighted
        pendingTouchEnabled = touchEnabled
        pendingDrawerOpen = drawerOpen
        guard isStageReady else { return }
        pushPendingStateToJS(force: false)
    }

    private func pushPendingStateToJS(force: Bool) {
        let payload: [String: Any] = [
            "theme": pendingTheme,
            "focused": pendingFocused ?? NSNull(),
            "highlighted": pendingHighlighted ?? NSNull(),
            "touchEnabled": pendingTouchEnabled,
            "drawerOpen": pendingDrawerOpen
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        if !force && json == lastSyncedJSON { return }
        lastSyncedJSON = json
        webView?.evaluateJavaScript("window.__OSStage && window.__OSStage.setState(\(json));", completionHandler: nil)
    }

    func resetView() {
        guard isStageReady else { return }
        webView?.evaluateJavaScript("window.__OSStage && window.__OSStage.resetView();", completionHandler: nil)
    }

    func sendHardwarePulse(control: String, isDown: Bool) {
        guard isStageReady else { return }
        webView?.evaluateJavaScript(
            "window.__OSStage && window.__OSStage.setHardwarePress(\"\(control)\", \(isDown ? "true" : "false"));",
            completionHandler: nil
        )
    }

    func triggerSimulatedPress(control: String) {
        guard isStageReady else { return }
        webView?.evaluateJavaScript(
            "window.__OSStage && window.__OSStage.triggerSimPress(\"\(control)\");",
            completionHandler: nil
        )
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }

        switch type {
        case "ready":
            isStageReady = true
            pushPendingStateToJS(force: true)

        case "select":
            if let key = dict["control"] as? String, let ctrl = ScepterControlID.from(stageKey: key) {
                DispatchQueue.main.async { self.onSelectControl(ctrl) }
            } else {
                DispatchQueue.main.async { self.onClickBackground() }
            }

        case "hover":
            let ctrl = (dict["control"] as? String).flatMap(ScepterControlID.from(stageKey:))
            DispatchQueue.main.async { self.onHoverControl(ctrl) }

        case "anchors":
            guard let rawAnchors = dict["anchors"] as? [String: [String: Any]] else { return }
            var mapped: [ScepterControlID: ProjectedAnchorState] = [:]
            for (k, v) in rawAnchors {
                guard let ctrl = ScepterControlID.from(stageKey: k),
                      let x = v["x"] as? Double,
                      let y = v["y"] as? Double else { continue }
                let occluded = (v["occluded"] as? Bool) ?? false
                mapped[ctrl] = ProjectedAnchorState(point: CGPoint(x: x, y: y), isOccluded: occluded)
            }
            if !mapped.isEmpty {
                DispatchQueue.main.async { self.onUpdateAnchors(mapped) }
            }

        default:
            break
        }
    }
}

// MARK: - 100% Offline Self-Contained WebGL2 Engine (`BindingsDeviceStage` Spec)

enum ScepterWebGL2StageTemplate {
    static let glbParserScript: String = #"""
  const PART_NAMES = {
    shell: '外壳',
    screen: '屏幕',
    glass: 'AG玻璃',
    touch: '触控版',
    A: '按键1',
    B: '按键2',
    C: '按键3',
    wheel: '金属滑轮',
    acoustic: '声学网',
    typec: 'typec接口金属边缘',
  };

  const M4 = {
    identity: () => new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, 0,0,0,1]),
    mul(a, b, ArrayType = Float32Array) {
      const o = new ArrayType(16);
      for (let c = 0; c < 4; c++) {
        for (let r = 0; r < 4; r++) {
          o[c*4+r] = a[0*4+r]*b[c*4+0] + a[1*4+r]*b[c*4+1] + a[2*4+r]*b[c*4+2] + a[3*4+r]*b[c*4+3];
        }
      }
      return o;
    },
  };

  const KNOWN_PART_NAMES = new Set([...Object.values(PART_NAMES), '按键内腔']);

  function decodeUTF8(bytes) {
    if (typeof TextDecoder !== 'undefined') return new TextDecoder().decode(bytes);
    // Standalone JavaScriptCore lacks the browser's TextDecoder.
    return decodeURIComponent(Array.from(bytes, b => '%' + b.toString(16).padStart(2, '0')).join(''));
  }

  function localMatrix(node) {
    if (node.matrix?.length === 16) return node.matrix;
    const [tx, ty, tz] = node.translation || [0, 0, 0];
    const [sx, sy, sz] = node.scale || [1, 1, 1];
    const q = node.rotation || [0, 0, 0, 1];
    const length = Math.hypot(...q) || 1;
    const [x, y, z, w] = q.map(v => v / length);
    // Column-major T * R * S, with each rotation column scaled independently.
    return [
      (1-2*(y*y+z*z))*sx, 2*(x*y+w*z)*sx, 2*(x*z-w*y)*sx, 0,
      2*(x*y-w*z)*sy, (1-2*(x*x+z*z))*sy, 2*(y*z+w*x)*sy, 0,
      2*(x*z+w*y)*sz, 2*(y*z-w*x)*sz, (1-2*(x*x+y*y))*sz, 0,
      tx, ty, tz, 1
    ];
  }

  function transformGeometry(m, positions, normals, indices) {
    // Cofactor columns in double precision. Normalization cancels |det|,
    // avoiding division by a tiny determinant on quantized meshes.
    const [a,b,c,, d,e,f,, g,h,i] = m;
    const nx = [e*i-f*h, f*g-d*i, d*h-e*g];
    const ny = [h*c-i*b, i*a-g*c, g*b-h*a];
    const nz = [b*f-c*e, c*d-a*f, a*e-b*d];
    const det = a*nx[0] + b*nx[1] + c*nx[2];
    if (det < 0) {
      for (let k = 0; k < indices.length; k += 3) {
        const tmp = indices[k+1];
        indices[k+1] = indices[k+2];
        indices[k+2] = tmp;
      }
    }
    for (let k = 0; k < positions.length; k += 3) {
      const x = positions[k], y = positions[k+1], z = positions[k+2];
      positions[k]   = a*x + d*y + g*z + m[12];
      positions[k+1] = b*x + e*y + h*z + m[13];
      positions[k+2] = c*x + f*y + i*z + m[14];
      if (!normals) continue;
      const u = normals[k], v = normals[k+1], w = normals[k+2];
      const X = nx[0]*u + ny[0]*v + nz[0]*w;
      const Y = nx[1]*u + ny[1]*v + nz[1]*w;
      const Z = nx[2]*u + ny[2]*v + nz[2]*w;
      const factor = (det < 0 ? -1 : 1) / (Math.hypot(X, Y, Z) || 1);
      normals[k] = X*factor;
      normals[k+1] = Y*factor;
      normals[k+2] = Z*factor;
    }
    return { positions, normals: normals || computeNormals(positions, indices), indices };
  }

  function mergeGeometry({ name, chunks }) {
    if (chunks.length === 1) return { name, ...chunks[0] };
    const positions = new Float32Array(chunks.reduce((sum, c) => sum + c.positions.length, 0));
    const normals = new Float32Array(positions.length);
    const indices = new Uint32Array(chunks.reduce((sum, c) => sum + c.indices.length, 0));
    let offset = 0, index = 0;
    for (const chunk of chunks) {
      positions.set(chunk.positions, offset);
      normals.set(chunk.normals, offset);
      for (const i of chunk.indices) indices[index++] = i + offset / 3;
      offset += chunk.positions.length;
    }
    return { name, positions, normals, indices };
  }

  function parseGLB(arrayBuffer) {
    const dv = new DataView(arrayBuffer);
    if (dv.byteLength < 20 || dv.getUint32(0, true) !== 0x46546C67 || dv.getUint32(4, true) !== 2) {
      throw new Error('Invalid GLB header');
    }
    const jsonLen = dv.getUint32(12, true);
    const gltf = JSON.parse(decodeUTF8(new Uint8Array(arrayBuffer, 20, jsonLen)));
    const binHeader = 20 + jsonLen;
    const bin = new DataView(arrayBuffer, binHeader + 8, dv.getUint32(binHeader, true));
    const formats = {
      5120: [1, 'getInt8',   v => Math.max(v / 127, -1)],
      5121: [1, 'getUint8',  v => v / 255],
      5122: [2, 'getInt16',  v => Math.max(v / 32767, -1)],
      5123: [2, 'getUint16', v => v / 65535],
      5125: [4, 'getUint32'],
      5126: [4, 'getFloat32']
    };

    function readAccessor(accIndex, asIndex = false) {
      const acc = gltf.accessors[accIndex];
      const view = gltf.bufferViews[acc.bufferView];
      const [size, getter, normalize] = formats[acc.componentType];
      const width = { SCALAR: 1, VEC2: 2, VEC3: 3, VEC4: 4 }[acc.type];
      if (!width || (asIndex && (width !== 1 || ![5121, 5123, 5125].includes(acc.componentType)))) {
        throw new Error('Invalid accessor type');
      }
      const stride = view.byteStride || size * width;
      const start = (view.byteOffset || 0) + (acc.byteOffset || 0);
      const end = start + (acc.count - 1) * stride + size * width;
      if (stride < size * width || end > bin.byteLength || end > (view.byteOffset || 0) + view.byteLength) {
        throw new Error('Accessor exceeds buffer view');
      }
      const out = asIndex ? new Uint32Array(acc.count) : new Float32Array(acc.count * width);
      const convert = !asIndex && acc.normalized && normalize;
      for (let i = 0; i < acc.count; i++) {
        for (let c = 0; c < width; c++) {
          const value = bin[getter](start + i * stride + c * size, true);
          out[i * width + c] = convert ? convert(value) : value;
        }
      }
      return out;
    }

    const groups = new Map();
    function visit(nodeIndex, parentMat, inheritedSemantic) {
      const node = gltf.nodes[nodeIndex];
      const world = M4.mul(parentMat, localMatrix(node), Float64Array);
      const mesh = node.mesh === undefined ? null : gltf.meshes[node.mesh];
      const name = KNOWN_PART_NAMES.has(node.name) ? node.name
        : KNOWN_PART_NAMES.has(inheritedSemantic) ? inheritedSemantic
        : node.name || inheritedSemantic || mesh?.name || '';
      if (mesh) {
        const key = name || Symbol();
        if (!groups.has(key)) groups.set(key, { name, chunks: [] });
        for (const prim of mesh.primitives) {
          const positions = readAccessor(prim.attributes.POSITION);
          const normals = prim.attributes.NORMAL === undefined ? null : readAccessor(prim.attributes.NORMAL);
          const indices = prim.indices === undefined
            ? new Uint32Array(positions.length / 3).map((_, i) => i)
            : readAccessor(prim.indices, true);
          groups.get(key).chunks.push(transformGeometry(world, positions, normals, indices));
        }
      }
      for (const child of node.children || []) visit(child, world, name);
    }

    let roots = gltf.scenes?.[gltf.scene || 0]?.nodes;
    if (!roots) {
      // Without an explicit scene, avoid visiting child meshes twice.
      const children = new Set(gltf.nodes.flatMap(n => n.children || []));
      roots = gltf.nodes.map((_, i) => i).filter(i => !children.has(i));
    }
    for (const root of roots) visit(root, M4.identity(), '');
    return Array.from(groups.values(), mergeGeometry);
  }

  function computeNormals(pos, idx) {
    const n = new Float32Array(pos.length);
    const triCount = idx ? idx.length / 3 : pos.length / 9;
    for (let t = 0; t < triCount; t++) {
      const i0 = idx ? idx[t*3] : t*3;
      const i1 = idx ? idx[t*3+1] : t*3+1;
      const i2 = idx ? idx[t*3+2] : t*3+2;
      const ax = pos[i0*3], ay = pos[i0*3+1], az = pos[i0*3+2];
      const bx = pos[i1*3], by = pos[i1*3+1], bz = pos[i1*3+2];
      const cx = pos[i2*3], cy = pos[i2*3+1], cz = pos[i2*3+2];
      const ux = bx-ax, uy = by-ay, uz = bz-az;
      const vx = cx-ax, vy = cy-ay, vz = cz-az;
      const nx = uy*vz - uz*vy, ny = uz*vx - ux*vz, nz = ux*vy - uy*vx;
      for (const k of [i0, i1, i2]) { n[k*3] += nx; n[k*3+1] += ny; n[k*3+2] += nz; }
    }
    for (let i = 0; i < n.length; i += 3) {
      const l = Math.hypot(n[i], n[i+1], n[i+2]) || 1;
      n[i] /= l; n[i+1] /= l; n[i+2] /= l;
    }
    return n;
  }
"""#

    static let html: String = #"""
<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width,initial-scale=1.0" />
<style>
  html, body {
    margin: 0;
    padding: 0;
    width: 100%;
    height: 100%;
    overflow: hidden;
    background: transparent;
    user-select: none;
    -webkit-user-select: none;
  }
  #stage-wrap {
    position: relative;
    width: 100%;
    height: 100%;
    --sh-scale: 1;
    --sh-opacity: 0.30;
    --sh-blur: 12px;
  }
  #ground-shadow {
    position: absolute;
    left: 50%;
    top: 79%;
    width: 220px;
    height: 46px;
    transform: translate(-50%, -50%) scale(var(--sh-scale));
    border-radius: 50%;
    background: radial-gradient(ellipse at center, rgba(16, 20, 28, 0.52) 0%, rgba(16, 20, 28, 0.16) 54%, rgba(16, 20, 28, 0) 76%);
    opacity: var(--sh-opacity);
    filter: blur(var(--sh-blur));
    pointer-events: none;
    transition: opacity 0.25s ease;
  }
  #gl-canvas {
    position: absolute;
    inset: 0;
    width: 100%;
    height: 100%;
    display: block;
    cursor: grab;
    touch-action: none;
  }
  #gl-canvas.dragging { cursor: grabbing; }
  #gl-canvas.pointer { cursor: pointer; }
</style>
</head>
<body>
<div id="stage-wrap">
  <div id="ground-shadow"></div>
  <canvas id="gl-canvas"></canvas>
</div>
<script>
(() => {
  'use strict';

  const postSwift = (payload) => {
    try {
      window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.scepterStage.postMessage(payload);
    } catch (_) {}
  };

  // =========================================================================
  // 1. Official Palettes, Presets, & Math Utilities (Verified from BindingsPage)
  // =========================================================================
  const deg2rad = (d) => d * Math.PI / 180;
  const clamp = (v, lo, hi) => Math.max(lo, Math.min(hi, v));
  const hexToRGB = (hex) => [((hex >> 16) & 255) / 255, ((hex >> 8) & 255) / 255, (hex & 255) / 255];
  const lerp3 = (a, b, t) => [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];

  const THEMES = {
    white:  { shell: 0x969A9C, touch: 0x74787E, A: 0x51555B, B: 0x51555B, C: 0x51555B, wheel: 0x17181A },
    rock:   { shell: 0x050607, touch: 0x0A0C0E, A: 0x101316, B: 0x15181B, C: 0x15181B, wheel: 0x17181A },
    orange: { shell: 0xB91402, touch: 0xD52004, A: 0xE72B06, B: 0xF13808, C: 0xF13808, wheel: 0x17181A },
    night:  { shell: 0x141A26, touch: 0x1A2132, A: 0x20283C, B: 0x262E44, C: 0x262E44, wheel: 0x17181A },
  };
  const TOUCH_OUTLINE_HEX = { orange: 0xFFAEAB, rock: 0x858585, night: 0x999999, white: 0x999999 };
  const WIPE_GLOW_HEX     = { white: 0xB9C9D8, rock: 0x6671AD, orange: 0xFF4916, night: 0x86A0D8 };

\#(glbParserScript)

  const CONTROL_NORMALS = {
    A: [-1, 0, 0],
    B: [0, 1, 0],
    C: [1, 0, 0],
    Wheel: [-1, 0, 0],
    Touch: (() => { const l = Math.hypot(0, 0.86, -0.5); return [0, 0.86 / l, -0.5 / l]; })(),
  };

  const Os = -0.05;
  const R = Math.PI + 0.72;
  const DEFAULT_POSE = {
    rx: Os + deg2rad(10), ry: R - deg2rad(8), rz: 0,
    cx: -1.75, cy: 2.55, cz: 7.35,
    lx: 0, ly: 0, dx: 0, dy: 0
  };
  const FOCUS_PRESETS = {
    A:     { rx: 0.16,  ry: Math.PI - 1.15,rz: 0, cx: -1.75, cy: 2.25, cz: 6.55, lx: 0, ly: 0,    dx: -0.30, dy: -0.42 },
    B:     { rx: Os,    ry: R - deg2rad(8),rz: 0, cx: -1.50, cy: 2.52, cz: 6.35, lx: 0, ly: 0.08, dx: 0,     dy: -0.48 },
    C:     { rx: Os,    ry: R,             rz: 0, cx: -1.75, cy: 2.25, cz: 6.55, lx: 0, ly: 0,    dx: 0,     dy: -0.46 },
    Wheel: { rx: 0.02,  ry: Math.PI - 1.32,rz: 0, cx: -1.75, cy: 2.25, cz: 6.45, lx: 0, ly: 0,    dx: -0.30, dy: -0.34 },
    Touch: { rx: -0.03, ry: Math.PI - 0.18,rz: 0, cx: -1.75, cy: 2.25, cz: 7.35, lx: 0, ly: 0,    dx: 0,     dy: -0.08 },
  };

  const YAW_MIN_IDLE = Math.PI - 1.32;
  const YAW_MAX_IDLE = deg2rad(235);
  const YAW_MIN_FOCUS = deg2rad(100);
  const YAW_MAX_FOCUS = deg2rad(235);
  const PITCH_LIMIT = deg2rad(22.5);

  const WIPE_DIR = (() => {
    const l = Math.hypot(0.62, 0.72, 0.31);
    return [0.62 / l, 0.72 / l, 0.31 / l];
  })();
  const KEY_LIGHT_POS = [-4.6, 3.5, 6.2];
  const RIM_LIGHT_POS = [4.0, 1.4, -3.5];

  // =========================================================================
  // 2. Minimal Fast 4x4 Matrix & Vector Math (Column-Major WebGL)
  // =========================================================================
  Object.assign(M4, {
    perspective(fovDeg, aspect, near, far) {
      const f = 1 / Math.tan(deg2rad(fovDeg) * 0.5);
      const nf = 1 / (near - far);
      const o = new Float32Array(16);
      o[0] = f / aspect; o[5] = f;
      o[10] = (far + near) * nf; o[11] = -1;
      o[14] = (2 * far * near) * nf;
      return o;
    },
    ortho(l, r, b, t, n, f) {
      const o = new Float32Array(16);
      o[0] = 2 / (r - l); o[5] = 2 / (t - b); o[10] = -2 / (f - n);
      o[12] = -(r + l) / (r - l); o[13] = -(t + b) / (t - b); o[14] = -(f + n) / (f - n); o[15] = 1;
      return o;
    },
    lookAt(eye, target, up = [0, 1, 0]) {
      let zx = eye[0]-target[0], zy = eye[1]-target[1], zz = eye[2]-target[2];
      let zl = Math.hypot(zx, zy, zz) || 1; zx /= zl; zy /= zl; zz /= zl;
      let xx = up[1]*zz - up[2]*zy, xy = up[2]*zx - up[0]*zz, xz = up[0]*zy - up[1]*zx;
      let xl = Math.hypot(xx, xy, xz) || 1; xx /= xl; xy /= xl; xz /= xl;
      const yx = zy*xz - zz*xy, yy = zz*xx - zx*xz, yz = zx*xy - zy*xx;
      return new Float32Array([
        xx, yx, zx, 0,
        xy, yy, zy, 0,
        xz, yz, zz, 0,
        -(xx*eye[0]+xy*eye[1]+xz*eye[2]),
        -(yx*eye[0]+yy*eye[1]+yz*eye[2]),
        -(zx*eye[0]+zy*eye[1]+zz*eye[2]),
        1
      ]);
    },
    // YXZ Euler + Translation + Uniform Scale (matches Three.js deviceGroup.rotation.order = 'YXZ')
    composeYXZ(tx, ty, tz, rx, ry, rz, s) {
      const cx = Math.cos(rx), sx = Math.sin(rx);
      const cy = Math.cos(ry), sy = Math.sin(ry);
      const cz = Math.cos(rz), sz = Math.sin(rz);
      const m00 = (cy*cz + sy*sx*sz) * s;
      const m01 = (sz*cx) * s;
      const m02 = (-sy*cz + cy*sx*sz) * s;
      const m10 = (-cy*sz + sy*sx*cz) * s;
      const m11 = (cz*cx) * s;
      const m12 = (sy*sz + cy*sx*cz) * s;
      const m20 = (sy*cx) * s;
      const m21 = (-sx) * s;
      const m22 = (cy*cx) * s;
      return new Float32Array([
        m00, m01, m02, 0,
        m10, m11, m12, 0,
        m20, m21, m22, 0,
        tx,  ty,  tz,  1
      ]);
    },
    translate(tx, ty, tz) {
      return new Float32Array([1,0,0,0, 0,1,0,0, 0,0,1,0, tx,ty,tz,1]);
    },
    transformPoint(m, p) {
      const x = p[0], y = p[1], z = p[2];
      const w = m[3]*x + m[7]*y + m[11]*z + m[15] || 1;
      return [
        (m[0]*x + m[4]*y + m[8]*z  + m[12]) / w,
        (m[1]*x + m[5]*y + m[9]*z  + m[13]) / w,
        (m[2]*x + m[6]*y + m[10]*z + m[14]) / w
      ];
    },
    transformDir(m, d) {
      const x = d[0], y = d[1], z = d[2];
      const ox = m[0]*x + m[4]*y + m[8]*z;
      const oy = m[1]*x + m[5]*y + m[9]*z;
      const oz = m[2]*x + m[6]*y + m[10]*z;
      const l = Math.hypot(ox, oy, oz) || 1;
      return [ox/l, oy/l, oz/l];
    },
    invert(m) {
      const inv = new Float32Array(16);
      const a00=m[0],a01=m[1],a02=m[2],a03=m[3],a10=m[4],a11=m[5],a12=m[6],a13=m[7],
            a20=m[8],a21=m[9],a22=m[10],a23=m[11],a30=m[12],a31=m[13],a32=m[14],a33=m[15];
      const b00=a00*a11-a01*a10, b01=a00*a12-a02*a10, b02=a00*a13-a03*a10, b03=a01*a12-a02*a11,
            b04=a01*a13-a03*a11, b05=a02*a13-a03*a12, b06=a20*a31-a21*a30, b07=a20*a32-a22*a30,
            b08=a20*a33-a23*a30, b09=a21*a32-a22*a31, b10=a21*a33-a23*a31, b11=a22*a33-a23*a32;
      let det = b00*b11-b01*b10+b02*b09+b03*b08-b04*b07+b05*b06;
      if (!det) return M4.identity();
      det = 1 / det;
      inv[0]=(a11*b11-a12*b10+a13*b09)*det; inv[1]=(a02*b10-a01*b11-a03*b09)*det;
      inv[2]=(a31*b05-a32*b04+a33*b03)*det; inv[3]=(a22*b04-a21*b05-a23*b03)*det;
      inv[4]=(a12*b08-a10*b11-a13*b07)*det; inv[5]=(a00*b11-a02*b08+a03*b07)*det;
      inv[6]=(a32*b02-a30*b05-a33*b01)*det; inv[7]=(a20*b05-a22*b02+a23*b01)*det;
      inv[8]=(a10*b10-a11*b08+a13*b06)*det; inv[9]=(a01*b08-a00*b10-a03*b06)*det;
      inv[10]=(a30*b04-a31*b02+a33*b00)*det; inv[11]=(a21*b02-a20*b04-a23*b00)*det;
      inv[12]=(a11*b07-a10*b09-a12*b06)*det; inv[13]=(a00*b09-a01*b07+a02*b06)*det;
      inv[14]=(a31*b01-a30*b03-a32*b00)*det; inv[15]=(a20*b03-a21*b01+a22*b00)*det;
      return inv;
    }
  });

  // =========================================================================
  // 4. 10-Part Chamfered Procedural CAD Fallback Mesh (Same 10 Official Names)
  // =========================================================================
  function makeRoundedBox(minX, maxX, minY, maxY, minZ, maxZ, bevel = 1.1, segs = 3) {
    // Superellipsoid-chamfered box for clean industrial silhouette & crisp specular edges
    const cx = (minX + maxX) * 0.5, cy = (minY + maxY) * 0.5, cz = (minZ + maxZ) * 0.5;
    const hx = (maxX - minX) * 0.5, hy = (maxY - minY) * 0.5, hz = (maxZ - minZ) * 0.5;
    const b = Math.min(bevel, hx * 0.45, hy * 0.45, hz * 0.45);
    const ix = hx - b, iy = hy - b, iz = hz - b;
    const pos = [], norm = [], idx = [];
    const rings = segs * 4, slices = segs * 4;
    for (let j = 0; j <= rings; j++) {
      const v = (j / rings) * Math.PI - Math.PI * 0.5;
      const cv = Math.cos(v), sv = Math.sin(v);
      for (let i = 0; i <= slices; i++) {
        const u = (i / slices) * Math.PI * 2;
        const cu = Math.cos(u), su = Math.sin(u);
        const nx = cv * cu, ny = sv, nz = cv * su;
        const px = cx + Math.sign(nx) * ix + nx * b;
        const py = cy + Math.sign(ny) * iy + ny * b;
        const pz = cz + Math.sign(nz) * iz + nz * b;
        pos.push(px * 0.001, py * 0.001, pz * 0.001);
        const nl = Math.hypot(nx, ny, nz) || 1;
        norm.push(nx / nl, ny / nl, nz / nl);
      }
    }
    const stride = slices + 1;
    for (let j = 0; j < rings; j++) {
      for (let i = 0; i < slices; i++) {
        const a = j * stride + i, b0 = a + 1, c = a + stride, d = c + 1;
        idx.push(a, c, b0, b0, c, d);
      }
    }
    return { positions: new Float32Array(pos), normals: new Float32Array(norm), indices: new Uint32Array(idx) };
  }

  function makeChamferedPrismPolygon(poly2D, zMin, zMax, bevelZ = 1.6) {
    const pos = [], norm = [], idx = [];
    const n = poly2D.length;
    const cx = poly2D.reduce((s, p) => s + p[0], 0) / n;
    const cy = poly2D.reduce((s, p) => s + p[1], 0) / n;
    const inset = (p, f) => [cx + (p[0] - cx) * f, cy + (p[1] - cy) * f];
    const zLayers = [
      { z: zMin, f: 0.94 },
      { z: zMin + bevelZ, f: 1.0 },
      { z: zMax - bevelZ, f: 1.0 },
      { z: zMax, f: 0.94 },
    ];
    const rings = zLayers.map(l => poly2D.map(p => [...inset(p, l.f), l.z]));
    const pushTri = (a, b, c) => {
      const base = pos.length / 3;
      const ux = b[0]-a[0], uy = b[1]-a[1], uz = b[2]-a[2];
      const vx = c[0]-a[0], vy = c[1]-a[1], vz = c[2]-a[2];
      let nx = uy*vz - uz*vy, ny = uz*vx - ux*vz, nz = ux*vy - uy*vx;
      const nl = Math.hypot(nx, ny, nz) || 1; nx/=nl; ny/=nl; nz/=nl;
      for (const p of [a, b, c]) {
        pos.push(p[0]*0.001, p[1]*0.001, p[2]*0.001);
        norm.push(nx, ny, nz);
      }
      idx.push(base, base+1, base+2);
    };
    // Front (-Z) & Back (+Z) caps
    const frontCenter = [cx, cy, zMin], backCenter = [cx, cy, zMax];
    for (let i = 0; i < n; i++) {
      const ni = (i + 1) % n;
      pushTri(frontCenter, rings[0][ni], rings[0][i]);
      pushTri(backCenter, rings[3][i], rings[3][ni]);
    }
    // Side & bevel bands
    for (let r = 0; r < rings.length - 1; r++) {
      for (let i = 0; i < n; i++) {
        const ni = (i + 1) % n;
        const a = rings[r][i], b = rings[r][ni], c = rings[r+1][ni], d = rings[r+1][i];
        pushTri(a, b, c);
        pushTri(a, c, d);
      }
    }
    return { positions: new Float32Array(pos), normals: new Float32Array(norm), indices: new Uint32Array(idx) };
  }

  function makeWheelCylinder(cx, cy, cz, r, thickness, segs = 32) {
    const pos = [], norm = [], idx = [];
    const hz = thickness * 0.5;
    for (let i = 0; i < segs; i++) {
      const a0 = (i / segs) * Math.PI * 2, a1 = ((i + 1) / segs) * Math.PI * 2;
      const r0 = r * (i % 2 === 0 ? 1.0 : 0.96);
      const r1 = r * ((i + 1) % 2 === 0 ? 1.0 : 0.96);
      const x0 = cx + Math.cos(a0)*r0, y0 = cy + Math.sin(a0)*r0;
      const x1 = cx + Math.cos(a1)*r1, y1 = cy + Math.sin(a1)*r1;
      const base = pos.length / 3;
      const am = (a0 + a1) * 0.5;
      const nx = Math.cos(am), ny = Math.sin(am);
      const pts = [[x0, y0, cz-hz], [x1, y1, cz-hz], [x1, y1, cz+hz], [x0, y0, cz+hz]];
      for (const p of pts) { pos.push(p[0]*0.001, p[1]*0.001, p[2]*0.001); norm.push(nx, ny, 0); }
      idx.push(base, base+1, base+2, base, base+2, base+3);
      // Caps
      const cb = pos.length / 3;
      pos.push(cx*0.001, cy*0.001, (cz-hz)*0.001, x1*0.001, y1*0.001, (cz-hz)*0.001, x0*0.001, y0*0.001, (cz-hz)*0.001);
      norm.push(0,0,-1, 0,0,-1, 0,0,-1);
      idx.push(cb, cb+1, cb+2);
      const cf = pos.length / 3;
      pos.push(cx*0.001, cy*0.001, (cz+hz)*0.001, x0*0.001, y0*0.001, (cz+hz)*0.001, x1*0.001, y1*0.001, (cz+hz)*0.001);
      norm.push(0,0,1, 0,0,1, 0,0,1);
      idx.push(cf, cf+1, cf+2);
    }
    return { positions: new Float32Array(pos), normals: new Float32Array(norm), indices: new Uint32Array(idx) };
  }

  function buildProceduralFallbackParts() {
    // Exact millimeter coordinates aligned with official GLB orientation (front face on -Z)
    const shellPoly = [
      [19, 103], [58.5, 89], [58.5, 30], [39.5, 17], [15.5, 17], [0.8, 37], [0.8, 87]
    ];
    return [
      { name: PART_NAMES.shell,    ...makeChamferedPrismPolygon(shellPoly, -7.4, 7.4, 1.8) },
      { name: PART_NAMES.screen,   ...makeRoundedBox(37.5, 57.0, 48.9, 85.4, -7.2, -5.0, 0.8, 2) },
      { name: PART_NAMES.glass,    ...makeRoundedBox(37.0, 57.7, 18.5, 96.5, -7.55, -6.2, 1.1, 2) },
      { name: PART_NAMES.touch,    ...makeRoundedBox(2.2, 35.4, 38.0, 86.8, -7.5, -5.2, 1.2, 3) },
      { name: PART_NAMES.A,        ...makeRoundedBox(2.3, 13.4, 89.2, 101.2, -2.7, 2.0, 1.1, 2) },
      { name: PART_NAMES.B,        ...makeRoundedBox(38.4, 53.1, 92.7, 98.2, -2.8, 1.9, 1.1, 2) },
      { name: PART_NAMES.C,        ...makeRoundedBox(57.3, 59.6, 69.4, 84.2, -2.75, 1.95, 0.9, 2) },
      { name: PART_NAMES.wheel,    ...makeWheelCylinder(5.8, 77.3, -0.75, 8.0, 3.0, 32) },
      { name: PART_NAMES.acoustic, ...makeRoundedBox(12.3, 37.1, 90.4, 100.8, -7.2, -5.6, 0.6, 2) },
      { name: PART_NAMES.typec,    ...makeRoundedBox(30.5, 38.5, 16.4, 19.2, -2.2, 2.2, 0.6, 2) },
    ];
  }

  // =========================================================================
  // 5. 28-Degree Crease-Angle Outline Extractor (for 触控版)
  // =========================================================================
  function buildCreaseEdges(positions, indices, thresholdDeg = 28) {
    const cosThresh = Math.cos(deg2rad(thresholdDeg));
    const triCount = indices ? indices.length / 3 : positions.length / 9;
    const edgeMap = new Map();
    const qKey = (x, y, z) => `${Math.round(x * 2000)},${Math.round(y * 2000)},${Math.round(z * 2000)}`;
    const lines = [];

    for (let t = 0; t < triCount; t++) {
      const i0 = indices ? indices[t*3] : t*3;
      const i1 = indices ? indices[t*3+1] : t*3+1;
      const i2 = indices ? indices[t*3+2] : t*3+2;
      const p = [
        [positions[i0*3], positions[i0*3+1], positions[i0*3+2]],
        [positions[i1*3], positions[i1*3+1], positions[i1*3+2]],
        [positions[i2*3], positions[i2*3+1], positions[i2*3+2]],
      ];
      const ux = p[1][0]-p[0][0], uy = p[1][1]-p[0][1], uz = p[1][2]-p[0][2];
      const vx = p[2][0]-p[0][0], vy = p[2][1]-p[0][1], vz = p[2][2]-p[0][2];
      let nx = uy*vz - uz*vy, ny = uz*vx - ux*vz, nz = ux*vy - uy*vx;
      const nl = Math.hypot(nx, ny, nz);
      if (nl < 1e-8) continue;
      nx /= nl; ny /= nl; nz /= nl;

      const edges = [[0, 1], [1, 2], [2, 0]];
      for (const [a, b] of edges) {
        const ka = qKey(p[a][0], p[a][1], p[a][2]);
        const kb = qKey(p[b][0], p[b][1], p[b][2]);
        const key = ka < kb ? `${ka}|${kb}` : `${kb}|${ka}`;
        const prev = edgeMap.get(key);
        if (!prev) {
          edgeMap.set(key, { n: [nx, ny, nz], a: p[a], b: p[b], count: 1 });
        } else {
          prev.count++;
          const dot = prev.n[0]*nx + prev.n[1]*ny + prev.n[2]*nz;
          if (dot < cosThresh) {
            lines.push(p[a][0], p[a][1], p[a][2], p[b][0], p[b][1], p[b][2]);
          }
        }
      }
    }
    for (const e of edgeMap.values()) {
      if (e.count === 1) {
        lines.push(e.a[0], e.a[1], e.a[2], e.b[0], e.b[1], e.b[2]);
      }
    }
    return new Float32Array(lines);
  }

  // =========================================================================
  // 6. WebGL2 Shaders (Shadow, Toon+SkinWipe, Black AG-Glass, Metallic PBR, Lines)
  // =========================================================================
  const TONE_MAP_GLSL = `
    vec3 RRTAndODTFit(vec3 v) {
      vec3 a = v * (v + 0.0245786) - 0.000090537;
      vec3 b = v * (0.983729 * v + 0.4329510) + 0.238081;
      return a / b;
    }
    vec3 ACESFilmic(vec3 color) {
      const mat3 ACESInputMat = mat3(
        0.59719, 0.07600, 0.02840,
        0.35458, 0.90834, 0.13383,
        0.04823, 0.01566, 0.83777
      );
      const mat3 ACESOutputMat = mat3(
        1.60475, -0.10208, -0.00327,
       -0.53108,  1.10813, -0.07276,
       -0.07367, -0.00605,  1.07602
      );
      color *= (0.9 / 0.6);
      color = ACESInputMat * color;
      color = RRTAndODTFit(color);
      color = ACESOutputMat * color;
      return clamp(color, 0.0, 1.0);
    }
    vec3 linearToSRGB(vec3 c) {
      return mix(c * 12.92, 1.055 * pow(max(c, vec3(0.0)), vec3(1.0 / 2.4)) - 0.055, step(0.0031308, c));
    }
  `;

  const SHADOW_VS = `#version 300 es
    layout(location=0) in vec3 aPosition;
    uniform mat4 uLightVP;
    uniform mat4 uModel;
    void main() {
      gl_Position = uLightVP * uModel * vec4(aPosition, 1.0);
    }
  `;
  const SHADOW_FS = `#version 300 es
    precision highp float;
    void main() {}
  `;

  const MAIN_VS = `#version 300 es
    layout(location=0) in vec3 aPosition;
    layout(location=1) in vec3 aNormal;
    uniform mat4 uModel;
    uniform mat4 uViewProj;
    uniform mat4 uLightVP;
    out vec3 vWorldPos;
    out vec3 vWorldNormal;
    out vec4 vShadowCoord;
    void main() {
      vec4 wp = uModel * vec4(aPosition, 1.0);
      vWorldPos = wp.xyz;
      vWorldNormal = normalize(mat3(uModel) * aNormal);
      // Normal bias 0.035 matching official directional shadow normalBias
      vShadowCoord = uLightVP * vec4(wp.xyz + vWorldNormal * 0.035, 1.0);
      gl_Position = uViewProj * wp;
    }
  `;

  const SURFACE_FS = `#version 300 es
    precision highp float;
    in vec3 vWorldPos;
    in vec3 vWorldNormal;
    in vec4 vShadowCoord;
    out vec4 fragColor;

    uniform int uMatType; // 0=toon3, 1=toon4, 2=metallicPBR, 3=matteAcoustic, 4=blackGlass
    uniform vec3 uBaseColor;
    uniform vec3 uEmissive;
    uniform float uEmissiveIntensity;
    uniform float uRoughness;
    uniform float uMetalness;
    uniform float uOpacity;
    uniform vec3 uCameraPos;

    uniform sampler2D uShadowMap;

    // Warm orange seam glow light (#FF4F20)
    uniform vec3 uGlowPos;
    uniform float uGlowIntensity;

    // Diagonal Skin-Wipe uniforms (class qd exact formula)
    uniform float uSkinEnabled;
    uniform float uSkinEnergy;
    uniform float uSkinSweep;
    uniform vec3 uSkinCenter;
    uniform float uSkinRadius;
    uniform vec3 uSkinDir;
    uniform vec3 uSkinGlowColor;
    uniform vec3 uSkinFromColor;
    uniform vec3 uSkinToColor;
    uniform vec3 uSkinFromAccent;
    uniform vec3 uSkinToAccent;

    ${TONE_MAP_GLSL}

    float sampleShadowPCF(vec4 sc) {
      vec3 proj = sc.xyz / sc.w * 0.5 + 0.5;
      if (proj.x < 0.0 || proj.x > 1.0 || proj.y < 0.0 || proj.y > 1.0 || proj.z > 1.0) return 1.0;
      float bias = 0.00035;
      float texel = 1.0 / 2048.0;
      float vis = 0.0;
      for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
          float d = texture(uShadowMap, proj.xy + vec2(float(x), float(y)) * texel).r;
          vis += (proj.z - bias <= d) ? 1.0 : 0.0;
        }
      }
      return vis / 9.0;
    }

    float toonRamp3(float u) {
      if (u < 0.3333) return 92.0 / 255.0;
      if (u < 0.6666) return 174.0 / 255.0;
      return 1.0;
    }

    float toonRamp4(float u) {
      if (u < 0.25) return 78.0 / 255.0;
      if (u < 0.50) return 138.0 / 255.0;
      if (u < 0.75) return 196.0 / 255.0;
      return 1.0;
    }

    void main() {
      vec3 N = normalize(vWorldNormal);
      vec3 V = normalize(uCameraPos - vWorldPos);
      vec3 keyPos = vec3(-4.6, 3.5, 6.2);
      vec3 keyDir = normalize(keyPos);
      vec3 rimDir = normalize(vec3(4.0, 1.4, -3.5));

      // Diagonal skin-wipe coordinate
      float skinAxis = dot(vWorldPos - uSkinCenter, uSkinDir) / max(uSkinRadius, 0.0001);
      float skinCoord = clamp(skinAxis * 0.5 + 0.5, 0.0, 1.0);
      float skinWobble = (sin(vWorldPos.y * 13.0 + vWorldPos.x * 7.0) + sin(vWorldPos.z * 11.0 + vWorldPos.y * 5.0)) * 0.014;
      skinCoord = clamp(skinCoord + skinWobble * uSkinEnergy, 0.0, 1.0);
      float skinReveal = smoothstep(uSkinSweep - 0.13, uSkinSweep + 0.13, skinCoord);
      float skinBandMain = exp(-pow((skinCoord - uSkinSweep) * 11.0, 2.0));
      float skinBandTail = exp(-pow((skinCoord - uSkinSweep - 0.09) * 6.5, 2.0));
      float skinFlash    = exp(-pow((skinCoord - uSkinSweep) * 26.0, 2.0));

      // --- Mat Type 4: Black Screen & AG-Glass (Official Shader) ---
      if (uMatType == 4) {
        if (dot(N, V) < 0.0) N = -N;
        vec3 L = normalize(keyPos - vWorldPos);
        vec3 H = normalize(L + V);
        float alignment = max(dot(N, H), 0.0);
        float highlight = pow(smoothstep(0.87, 0.965, alignment), 3.0) * 0.19;
        vec3 skinAccent = mix(uSkinFromAccent, uSkinToAccent, skinReveal);
        vec3 panelLight = vec3(1.0) * highlight;
        panelLight += skinAccent * (skinBandMain * 0.42 + skinBandTail * 0.18) * uSkinEnergy;
        panelLight += skinAccent * (skinReveal * uSkinEnabled * 0.014);
        panelLight = mix(panelLight, vec3(1.0), skinFlash * 0.32 * uSkinEnergy);
        vec3 col = linearToSRGB(ACESFilmic(panelLight));
        fragColor = vec4(col, 1.0);
        return;
      }

      // Compute diffuse albedo with skin-wipe (except matte acoustic & typec)
      vec3 albedo = uBaseColor;
      if (uMatType == 0 || uMatType == 1 || uMatType == 2) {
        vec3 skinSurface = mix(uSkinFromColor, uSkinToColor, skinReveal);
        albedo = mix(albedo, skinSurface, uSkinEnabled);
        albedo += uSkinGlowColor * (skinBandMain * 0.50 + skinBandTail * 0.22) * uSkinEnergy;
        albedo = mix(albedo, vec3(1.0), skinFlash * 0.34 * uSkinEnergy);
      }

      float shadow = sampleShadowPCF(vShadowCoord);
      vec3 ambientColor = vec3(1.0) * 0.40;
      vec3 keyColor = vec3(1.0, 0.992, 0.973) * 1.18;
      vec3 rimColor = vec3(0.867, 0.890, 1.0) * 0.30;

      // Warm orange seam point light (#FF4F20)
      vec3 glowVec = uGlowPos - vWorldPos;
      float glowDist = length(glowVec);
      vec3 glowDir = glowVec / max(glowDist, 0.0001);
      float glowAtten = pow(clamp(1.0 - glowDist / 1.3, 0.0, 1.0), 2.0) * uGlowIntensity;
      vec3 glowColor = vec3(1.0, 0.31, 0.125) * glowAtten;

      vec3 lit = vec3(0.0);

      if (uMatType == 0 || uMatType == 1) {
        // 3-step or 4-step nearest-neighbor Toon Industrial Shading
        float ndlKey = dot(N, keyDir) * 0.5 + 0.5;
        float ndlRim = dot(N, rimDir) * 0.5 + 0.5;
        float ndlGlow = max(dot(N, glowDir), 0.0);
        float kStep = (uMatType == 1) ? toonRamp4(ndlKey) : toonRamp3(ndlKey);
        float rStep = (uMatType == 1) ? toonRamp4(ndlRim) : toonRamp3(ndlRim);

        vec3 irradiance = ambientColor + keyColor * kStep * mix(0.32, 1.0, shadow) + rimColor * rStep * 0.65;
        irradiance += glowColor * (0.28 + 0.72 * ndlGlow);
        lit = albedo * irradiance + uEmissive * uEmissiveIntensity;
      } else if (uMatType == 2) {
        // Metallic PBR (Wheel & Type-C collar)
        float rough = clamp(uRoughness, 0.08, 1.0);
        float metal = clamp(uMetalness, 0.0, 1.0);
        vec3 F0 = mix(vec3(0.04), albedo, metal);
        vec3 diffuseColor = albedo * (1.0 - metal);

        float ndlKey = max(dot(N, keyDir), 0.0);
        float ndlRim = max(dot(N, rimDir), 0.0);
        float ndv = max(dot(N, V), 0.001);

        // GGX key highlight
        vec3 Hk = normalize(keyDir + V);
        float ndhK = max(dot(N, Hk), 0.0);
        float a = rough * rough;
        float a2 = a * a;
        float denomK = (ndhK * ndhK * (a2 - 1.0) + 1.0);
        float Dk = a2 / (3.14159 * denomK * denomK + 0.0001);
        vec3 Fk = F0 + (1.0 - F0) * pow(1.0 - max(dot(Hk, V), 0.0), 5.0);
        vec3 specK = (Dk * Fk) / max(4.0 * ndv * ndlKey + 0.15, 0.15);

        // Rim highlight
        vec3 Hr = normalize(rimDir + V);
        float ndhR = max(dot(N, Hr), 0.0);
        float denomR = (ndhR * ndhR * (a2 - 1.0) + 1.0);
        float Dr = a2 / (3.14159 * denomR * denomR + 0.0001);
        vec3 specR = (Dr * F0) / max(4.0 * ndv * ndlRim + 0.25, 0.25);

        lit = diffuseColor * (ambientColor + keyColor * ndlKey * shadow + rimColor * ndlRim)
            + specK * keyColor * ndlKey * shadow
            + specR * rimColor * ndlRim
            + albedo * glowColor * (0.35 + 0.65 * max(dot(N, glowDir), 0.0))
            + uEmissive * uEmissiveIntensity;
      } else {
        // Matte acoustic mesh (#080808)
        float ndlKey = max(dot(N, keyDir), 0.0);
        lit = albedo * (ambientColor + keyColor * ndlKey * shadow);
      }

      vec3 finalSRGB = linearToSRGB(ACESFilmic(lit));
      fragColor = vec4(finalSRGB * uOpacity, uOpacity);
    }
  `;

  const LINE_VS = `#version 300 es
    layout(location=0) in vec3 aPosition;
    uniform mat4 uModel;
    uniform mat4 uViewProj;
    void main() {
      gl_Position = uViewProj * uModel * vec4(aPosition, 1.0);
      gl_Position.z -= 0.0004;
    }
  `;
  const LINE_FS = `#version 300 es
    precision highp float;
    uniform vec3 uLineColor;
    uniform float uLineOpacity;
    out vec4 fragColor;
    ${TONE_MAP_GLSL}
    void main() {
      vec3 c = linearToSRGB(ACESFilmic(uLineColor));
      fragColor = vec4(c * uLineOpacity, uLineOpacity);
    }
  `;

  // =========================================================================
  // 7. WebGL2 Initialization & Scene Setup
  // =========================================================================
  const wrap = document.getElementById('stage-wrap');
  const canvas = document.getElementById('gl-canvas');
  const gl = canvas.getContext('webgl2', {
    alpha: true,
    antialias: true,
    premultipliedAlpha: true,
    powerPreference: 'high-performance'
  });
  if (!gl) {
    postSwift({ type: 'ready', modelSource: 'unavailable' });
    return;
  }

  function compileShader(type, src) {
    const sh = gl.createShader(type);
    gl.shaderSource(sh, src);
    gl.compileShader(sh);
    if (!gl.getShaderParameter(sh, gl.COMPILE_STATUS)) {
      console.error('Shader compile error:', gl.getShaderInfoLog(sh));
    }
    return sh;
  }
  function createProgram(vs, fs) {
    const p = gl.createProgram();
    gl.attachShader(p, compileShader(gl.VERTEX_SHADER, vs));
    gl.attachShader(p, compileShader(gl.FRAGMENT_SHADER, fs));
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) {
      console.error('Program link error:', gl.getProgramInfoLog(p));
    }
    return p;
  }

  const shadowProg = createProgram(SHADOW_VS, SHADOW_FS);
  const surfaceProg = createProgram(MAIN_VS, SURFACE_FS);
  const lineProg = createProgram(LINE_VS, LINE_FS);

  // 2048x2048 PCF Shadow Map FBO
  const SHADOW_SIZE = 2048;
  const shadowTex = gl.createTexture();
  gl.bindTexture(gl.TEXTURE_2D, shadowTex);
  gl.texImage2D(gl.TEXTURE_2D, 0, gl.DEPTH_COMPONENT24, SHADOW_SIZE, SHADOW_SIZE, 0, gl.DEPTH_COMPONENT, gl.UNSIGNED_INT, null);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
  gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);

  const shadowFBO = gl.createFramebuffer();
  gl.bindFramebuffer(gl.FRAMEBUFFER, shadowFBO);
  gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.TEXTURE_2D, shadowTex, 0);
  gl.drawBuffers([gl.NONE]);
  gl.readBuffer(gl.NONE);
  gl.bindFramebuffer(gl.FRAMEBUFFER, null);

  const lightView = M4.lookAt(KEY_LIGHT_POS, [0, 0, 0], [0, 1, 0]);
  const lightProj = M4.ortho(-5, 5, -4, 6, 1, 22);
  const lightVP = M4.mul(lightProj, lightView);

  // Uniform locations
  const uShadow = {
    lightVP: gl.getUniformLocation(shadowProg, 'uLightVP'),
    model:   gl.getUniformLocation(shadowProg, 'uModel'),
  };
  const uSurf = {};
  for (const name of [
    'uModel','uViewProj','uLightVP','uMatType','uBaseColor','uEmissive','uEmissiveIntensity',
    'uRoughness','uMetalness','uOpacity','uCameraPos','uShadowMap','uGlowPos','uGlowIntensity',
    'uSkinEnabled','uSkinEnergy','uSkinSweep','uSkinCenter','uSkinRadius','uSkinDir',
    'uSkinGlowColor','uSkinFromColor','uSkinToColor','uSkinFromAccent','uSkinToAccent'
  ]) {
    uSurf[name] = gl.getUniformLocation(surfaceProg, name);
  }
  const uLine = {
    model: gl.getUniformLocation(lineProg, 'uModel'),
    viewProj: gl.getUniformLocation(lineProg, 'uViewProj'),
    color: gl.getUniformLocation(lineProg, 'uLineColor'),
    opacity: gl.getUniformLocation(lineProg, 'uLineOpacity'),
  };

  // =========================================================================
  // 8. Scene State, Theme Wipe, 9-DOF Spring, Controls & Hit Testing
  // =========================================================================
  const state = {
    theme: 'orange',
    focused: null,
    highlighted: null,
    localHover: null,
    touchEnabled: true,
    drawerOpen: false,
    previewGesture: null,
    previewStart: performance.now(),
    simPressControl: null,
    simPressUntil: 0,
    hardwareDown: {},
  };

  const targetPose = { ...DEFAULT_POSE };
  const currentPose = { ...DEFAULT_POSE };
  let savedIdlePose = null;

  const skin = {
    activeTheme: 'orange',
    phase: null, // 'sweep' | 'settle' | null
    start: 0,
    settleStart: 0,
    enabled: 0,
    energy: 0,
    sweep: -0.18,
    scale: 1,
    fromColors: {},
    toColors: {},
    currentColors: {},
    glowColor: hexToRGB(WIPE_GLOW_HEX.orange),
    fromAccent: hexToRGB(WIPE_GLOW_HEX.orange),
    toAccent: hexToRGB(WIPE_GLOW_HEX.orange),
    center: [0, 0, 0],
    radius: 1.8,
  };

  function initThemeColors(themeName) {
    const pal = THEMES[themeName] || THEMES.orange;
    for (const k of ['shell', 'touch', 'A', 'B', 'C', 'wheel']) {
      const rgb = hexToRGB(pal[k]);
      skin.currentColors[k] = rgb.slice();
      skin.fromColors[k] = rgb.slice();
      skin.toColors[k] = rgb.slice();
    }
    const accent = hexToRGB(WIPE_GLOW_HEX[themeName] || WIPE_GLOW_HEX.orange);
    skin.glowColor = accent.slice();
    skin.fromAccent = accent.slice();
    skin.toAccent = accent.slice();
    skin.activeTheme = themeName;
  }
  initThemeColors('orange');

  function applyTheme(nextTheme, immediate = false) {
    if (!THEMES[nextTheme]) return;
    if (immediate) {
      initThemeColors(nextTheme);
      skin.phase = null;
      skin.enabled = 0;
      skin.energy = 0;
      skin.sweep = -0.18;
      skin.scale = 1;
      return;
    }
    if (nextTheme === skin.activeTheme) return;
    const pal = THEMES[nextTheme];
    for (const k of ['shell', 'touch', 'A', 'B', 'C', 'wheel']) {
      skin.fromColors[k] = (skin.currentColors[k] || hexToRGB(pal[k])).slice();
      skin.toColors[k] = hexToRGB(pal[k]);
    }
    skin.fromAccent = skin.toAccent.slice();
    skin.toAccent = hexToRGB(WIPE_GLOW_HEX[nextTheme]);
    skin.glowColor = skin.toAccent.slice();
    skin.activeTheme = nextTheme;
    skin.phase = 'sweep';
    skin.start = performance.now();
    skin.enabled = 1;
    skin.energy = 0;
    skin.sweep = 1.18;
  }

  function updateSkinTransition(now) {
    if (!skin.phase) return;
    if (skin.phase === 'sweep') {
      const u = clamp((now - skin.start) / 1000.0, 0, 1);
      const quint = u < 0.5 ? 16 * Math.pow(u, 5) : 1 - Math.pow(-2 * u + 2, 5) / 2;
      skin.sweep = 1.18 - quint * 1.36;
      skin.enabled = 1;
      skin.energy = Math.pow(Math.sin(Math.PI * u), 0.75);
      skin.scale = 1 + 0.016 * Math.sin(Math.PI * u);
      if (u >= 1) {
        skin.phase = 'settle';
        skin.settleStart = now;
        for (const k of Object.keys(skin.toColors)) {
          skin.currentColors[k] = skin.toColors[k].slice();
        }
      }
      return;
    }
    const k = clamp((now - skin.settleStart) / 400.0, 0, 1);
    skin.sweep = -0.18;
    skin.enabled = 1 - k;
    skin.energy = 0;
    if (k >= 1) {
      skin.enabled = 0;
      skin.scale = 1;
      skin.phase = null;
    }
  }

  // Controls & Renderables
  let renderMeshes = [];
  let touchOutlineVAO = null;
  let touchOutlineCount = 0;
  const controlEffects = {}; // { A, B, C, Wheel, Touch }
  const controlAnchorsLocal = {}; // normalized local anchor points

  function setupSceneGeometry(rawParts) {
    // 1. Compute combined bounding box of all parts
    let minX = Infinity, minY = Infinity, minZ = Infinity;
    let maxX = -Infinity, maxY = -Infinity, maxZ = -Infinity;
    for (const p of rawParts) {
      const arr = p.positions;
      for (let i = 0; i < arr.length; i += 3) {
        const x = arr[i], y = arr[i+1], z = arr[i+2];
        if (x < minX) minX = x; if (x > maxX) maxX = x;
        if (y < minY) minY = y; if (y > maxY) maxY = y;
        if (z < minZ) minZ = z; if (z > maxZ) maxZ = z;
      }
    }
    const sizeX = maxX - minX, sizeY = maxY - minY, sizeZ = maxZ - minZ;
    const maxDim = Math.max(sizeX, sizeY, sizeZ) || 1;
    const normScale = 3.1 / maxDim;
    const cx = (minX + maxX) * 0.5, cy = (minY + maxY) * 0.5, cz = (minZ + maxZ) * 0.5;

    skin.center = [0, 0, 0];
    skin.radius = Math.hypot(sizeX * normScale, sizeY * normScale, sizeZ * normScale) * 0.5;

    renderMeshes = [];

    for (const p of rawParts) {
      // Normalize vertex positions into centered 3.1-unit device space
      const pos = new Float32Array(p.positions.length);
      let pMinX = Infinity, pMinY = Infinity, pMinZ = Infinity;
      let pMaxX = -Infinity, pMaxY = -Infinity, pMaxZ = -Infinity;
      for (let i = 0; i < pos.length; i += 3) {
        const x = (p.positions[i] - cx) * normScale;
        const y = (p.positions[i+1] - cy) * normScale;
        const z = (p.positions[i+2] - cz) * normScale;
        pos[i] = x; pos[i+1] = y; pos[i+2] = z;
        if (x < pMinX) pMinX = x; if (x > pMaxX) pMaxX = x;
        if (y < pMinY) pMinY = y; if (y > pMaxY) pMaxY = y;
        if (z < pMinZ) pMinZ = z; if (z > pMaxZ) pMaxZ = z;
      }

      const vao = gl.createVertexArray();
      gl.bindVertexArray(vao);

      const pbo = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, pbo);
      gl.bufferData(gl.ARRAY_BUFFER, pos, gl.STATIC_DRAW);
      gl.enableVertexAttribArray(0);
      gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0);

      const nbo = gl.createBuffer();
      gl.bindBuffer(gl.ARRAY_BUFFER, nbo);
      gl.bufferData(gl.ARRAY_BUFFER, p.normals, gl.STATIC_DRAW);
      gl.enableVertexAttribArray(1);
      gl.vertexAttribPointer(1, 3, gl.FLOAT, false, 0, 0);

      let indexCount = 0;
      let vertexCount = pos.length / 3;
      if (p.indices) {
        const ibo = gl.createBuffer();
        gl.bindBuffer(gl.ELEMENT_ARRAY_BUFFER, ibo);
        gl.bufferData(gl.ELEMENT_ARRAY_BUFFER, p.indices, gl.STATIC_DRAW);
        indexCount = p.indices.length;
      }
      gl.bindVertexArray(null);

      // Classify role & material
      let role = 'shell', matType = 0, themeKey = 'shell', controlKey = null;
      let roughness = 0.5, metalness = 0.0, fixedColor = null;

      if (p.name === PART_NAMES.shell) {
        role = 'shell'; matType = 0; themeKey = 'shell';
      } else if (p.name === PART_NAMES.screen || p.name === PART_NAMES.glass) {
        role = 'glass'; matType = 4; themeKey = null;
      } else if (p.name === PART_NAMES.touch) {
        role = 'touch'; matType = 0; themeKey = 'touch'; controlKey = 'Touch';
        const lines = buildCreaseEdges(pos, p.indices, 28);
        touchOutlineCount = lines.length / 3;
        touchOutlineVAO = gl.createVertexArray();
        gl.bindVertexArray(touchOutlineVAO);
        const lbo = gl.createBuffer();
        gl.bindBuffer(gl.ARRAY_BUFFER, lbo);
        gl.bufferData(gl.ARRAY_BUFFER, lines, gl.STATIC_DRAW);
        gl.enableVertexAttribArray(0);
        gl.vertexAttribPointer(0, 3, gl.FLOAT, false, 0, 0);
        gl.bindVertexArray(null);
      } else if (p.name === PART_NAMES.A) {
        role = 'A'; matType = 1; themeKey = 'A'; controlKey = 'A'; // 4-step toon!
      } else if (p.name === PART_NAMES.B) {
        role = 'B'; matType = 0; themeKey = 'B'; controlKey = 'B';
      } else if (p.name === PART_NAMES.C) {
        role = 'C'; matType = 0; themeKey = 'C'; controlKey = 'C';
      } else if (p.name === PART_NAMES.wheel) {
        role = 'wheel'; matType = 2; themeKey = 'wheel'; controlKey = 'Wheel';
        roughness = 0.45; metalness = 0.38;
      } else if (p.name === PART_NAMES.acoustic) {
        role = 'acoustic'; matType = 3; themeKey = null; fixedColor = hexToRGB(0x080808);
      } else if (p.name === PART_NAMES.typec) {
        role = 'typec'; matType = 2; themeKey = null; fixedColor = hexToRGB(0x696969);
        roughness = 0.32; metalness = 0.68;
      }

      const bbox = {
        min: [pMinX, pMinY, pMinZ],
        max: [pMaxX, pMaxY, pMaxZ],
        center: [(pMinX + pMaxX)*0.5, (pMinY + pMaxY)*0.5, (pMinZ + pMaxZ)*0.5],
        size: [pMaxX - pMinX, pMaxY - pMinY, pMaxZ - pMinZ],
      };

      const item = {
        name: p.name, role, matType, themeKey, controlKey,
        roughness, metalness, fixedColor,
        vao, indexCount, vertexCount, bbox
      };
      renderMeshes.push(item);

      if (controlKey) {
        const nrm = CONTROL_NORMALS[controlKey];
        const liftDist = controlKey === 'Wheel' ? 0.072 : (controlKey === 'Touch' ? 0.0 : 0.20);
        controlEffects[controlKey] = {
          liftVec: [nrm[0] * liftDist, nrm[1] * liftDist, nrm[2] * liftDist],
          center: bbox.center.slice(),
          progress: 0, target: 0,
          pressProgress: 0, pressTarget: 0,
        };

        // Official surface anchor projection formula (tt in BindingsDeviceStage)
        const offsetMag = Math.abs(nrm[0])*bbox.size[0]*0.5 + Math.abs(nrm[1])*bbox.size[1]*0.5 + Math.abs(nrm[2])*bbox.size[2]*0.5 + 0.012;
        const anc = [
          bbox.center[0] + nrm[0] * offsetMag,
          bbox.center[1] + nrm[1] * offsetMag,
          bbox.center[2] + nrm[2] * offsetMag,
        ];
        if (controlKey === 'Touch') {
          anc[0] += 0.06 * bbox.size[0] * 0.5;
          anc[1] -= 1.25 * bbox.size[1] * 0.5;
        }
        controlAnchorsLocal[controlKey] = anc;
      }
    }
  }

  // Gesture rhythm preview (zd in BindingsPage)
  const GESTURE_RHYTHMS = {
    single: { cycle: 2200, taps: [320] },
    double: { cycle: 2500, taps: [280, 590] },
    long:   { cycle: 2800, hold: [320, 480, 1380, 1620] },
  };
  function evalGestureRhythm(gesture, elapsedMs) {
    const g = GESTURE_RHYTHMS[gesture];
    if (!g) return 0;
    const t = ((elapsedMs % g.cycle) + g.cycle) % g.cycle;
    if (g.hold) {
      const [k, a, u, P] = g.hold;
      const x = (t < k || t >= P) ? 0 : (t < a ? (t - k) / (a - k) : (t < u ? 1 : 1 - (t - u) / (P - u)));
      return x * x * (3 - 2 * x);
    }
    return g.taps.reduce((acc, start) => {
      const u = (t - start) / 190;
      return (u < 0 || u > 1) ? acc : Math.max(acc, Math.pow(Math.sin(Math.PI * u), 1.35));
    }, 0);
  }

  function dampAlpha(k, dt60) {
    return 1 - Math.pow(1 - k, dt60);
  }

  function activeHighlightControl() {
    return state.localHover || state.highlighted || state.focused || null;
  }

  function updateFocusTarget() {
    if (state.focused && FOCUS_PRESETS[state.focused]) {
      if (!savedIdlePose) savedIdlePose = { ...targetPose };
      Object.assign(targetPose, FOCUS_PRESETS[state.focused]);
      if (state.drawerOpen) {
        targetPose.dx -= 0.22;
      }
    } else {
      Object.assign(targetPose, savedIdlePose || DEFAULT_POSE);
      savedIdlePose = null;
      if (state.drawerOpen) {
        targetPose.dx -= 0.22;
      }
    }
  }

  // =========================================================================
  // 9. Pointer Interaction (Hover, Click, Drag Rotate, Double-Click Reset)
  // =========================================================================
  let lastViewProj = M4.identity();
  let lastDeviceMat = M4.identity();
  let lastCamPos = [DEFAULT_POSE.cx, DEFAULT_POSE.cy, DEFAULT_POSE.cz];
  let drag = null;

  function rayIntersectsAABB(ro, rd, minB, maxB) {
    let tmin = -Infinity, tmax = Infinity;
    for (let i = 0; i < 3; i++) {
      if (Math.abs(rd[i]) < 1e-8) {
        if (ro[i] < minB[i] || ro[i] > maxB[i]) return null;
      } else {
        let t1 = (minB[i] - ro[i]) / rd[i];
        let t2 = (maxB[i] - ro[i]) / rd[i];
        if (t1 > t2) { const tmp = t1; t1 = t2; t2 = tmp; }
        if (t1 > tmin) tmin = t1;
        if (t2 < tmax) tmax = t2;
        if (tmin > tmax) return null;
      }
    }
    return tmax >= 0 ? Math.max(0, tmin) : null;
  }

  function pickControl(clientX, clientY) {
    const rect = canvas.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return null;
    const ndcX = ((clientX - rect.left) / rect.width) * 2 - 1;
    const ndcY = -(((clientY - rect.top) / rect.height) * 2 - 1);

    const invVP = M4.invert(lastViewProj);
    const pNear = M4.transformPoint(invVP, [ndcX, ndcY, -1]);
    const pFar  = M4.transformPoint(invVP, [ndcX, ndcY, 1]);
    const invDev = M4.invert(lastDeviceMat);
    const lNear = M4.transformPoint(invDev, pNear);
    const lFar  = M4.transformPoint(invDev, pFar);
    let rdx = lFar[0]-lNear[0], rdy = lFar[1]-lNear[1], rdz = lFar[2]-lNear[2];
    const rl = Math.hypot(rdx, rdy, rdz) || 1;
    const rd = [rdx/rl, rdy/rl, rdz/rl];

    let bestCtrl = null, bestT = Infinity;
    for (const m of renderMeshes) {
      if (!m.controlKey) continue;
      const eff = controlEffects[m.controlKey];
      const Q = 1 - Math.pow(1 - eff.progress, 3);
      const q = 1 - Math.pow(1 - eff.pressProgress, 2);
      const f = Q - q * 0.46;
      const pad = m.controlKey === 'Touch' ? 0.0 : 0.06;
      const mn = [
        m.bbox.min[0] + eff.liftVec[0]*f - pad,
        m.bbox.min[1] + eff.liftVec[1]*f - pad,
        m.bbox.min[2] + eff.liftVec[2]*f - pad
      ];
      const mx = [
        m.bbox.max[0] + eff.liftVec[0]*f + pad,
        m.bbox.max[1] + eff.liftVec[1]*f + pad,
        m.bbox.max[2] + eff.liftVec[2]*f + pad
      ];
      const t = rayIntersectsAABB(lNear, rd, mn, mx);
      if (t !== null && t < bestT) {
        bestT = t;
        bestCtrl = m.controlKey;
      }
    }

    // Prioritize non-Touch physical keys via projected anchor proximity (official Ut logic)
    if (!bestCtrl || bestCtrl === 'Touch') {
      let bestRatio = Infinity;
      let proxCtrl = null;
      for (const [key, localPt] of Object.entries(controlAnchorsLocal)) {
        if (key === 'Touch') continue;
        const wp = M4.transformPoint(lastDeviceMat, localPt);
        const ndc = M4.transformPoint(lastViewProj, wp);
        if (ndc[2] <= -1 || ndc[2] >= 1) continue;
        const sx = rect.left + (ndc[0] * 0.5 + 0.5) * rect.width;
        const sy = rect.top + (-ndc[1] * 0.5 + 0.5) * rect.height;
        const radius = key === 'Wheel' ? 46 : 42;
        const ratio = Math.hypot(clientX - sx, clientY - sy) / radius;
        if (ratio <= 1 && ratio < bestRatio) {
          bestRatio = ratio;
          proxCtrl = key;
        }
      }
      if (proxCtrl) return proxCtrl;
    }
    return bestCtrl;
  }

  function updateCursor() {
    canvas.classList.toggle('dragging', !!drag);
    canvas.classList.toggle('pointer', !drag && !!state.localHover);
  }

  canvas.addEventListener('pointerdown', (e) => {
    drag = { x: e.clientX, y: e.clientY, rx: targetPose.rx, ry: targetPose.ry, moved: false, id: e.pointerId };
    canvas.setPointerCapture(e.pointerId);
    updateCursor();
  });

  canvas.addEventListener('pointermove', (e) => {
    if (drag) {
      const dx = e.clientX - drag.x;
      const dy = e.clientY - drag.y;
      if (Math.abs(dx) + Math.abs(dy) > 3) drag.moved = true;
      const focused = !!state.focused;
      targetPose.ry = clamp(drag.ry + dx * 0.009, focused ? YAW_MIN_FOCUS : YAW_MIN_IDLE, focused ? YAW_MAX_FOCUS : YAW_MAX_IDLE);
      targetPose.rx = clamp(drag.rx - dy * 0.006, -PITCH_LIMIT, PITCH_LIMIT);
      updateCursor();
      return;
    }
    const hit = pickControl(e.clientX, e.clientY);
    if (hit !== state.localHover) {
      state.localHover = hit;
      postSwift({ type: 'hover', control: hit });
      updateCursor();
    }
  });

  const endDrag = (e) => {
    const prev = drag;
    drag = null;
    if (canvas.hasPointerCapture(e.pointerId)) canvas.releasePointerCapture(e.pointerId);
    if (prev && !prev.moved) {
      const hit = pickControl(e.clientX, e.clientY);
      postSwift({ type: 'select', control: hit });
    } else if (prev && prev.moved) {
      state.localHover = null;
      postSwift({ type: 'hover', control: null });
    }
    updateCursor();
  };
  canvas.addEventListener('pointerup', endDrag);
  canvas.addEventListener('pointercancel', endDrag);
  canvas.addEventListener('pointerleave', () => {
    if (!drag && state.localHover) {
      state.localHover = null;
      postSwift({ type: 'hover', control: null });
      updateCursor();
    }
  });
  canvas.addEventListener('dblclick', () => {
    Object.assign(targetPose, DEFAULT_POSE);
    savedIdlePose = null;
    if (state.drawerOpen) targetPose.dx -= 0.22;
  });

  // =========================================================================
  // 10. 60fps Main Render Loop & Real-Time 3D Anchor Projection
  // =========================================================================
  let lastTime = performance.now();
  let lastAnchorsSent = '';

  function resizeIfNeeded() {
    const dpr = Math.min(window.devicePixelRatio || 1, 2);
    const w = Math.max(1, Math.floor(canvas.clientWidth * dpr));
    const h = Math.max(1, Math.floor(canvas.clientHeight * dpr));
    if (canvas.width !== w || canvas.height !== h) {
      canvas.width = w;
      canvas.height = h;
    }
  }

  function renderFrame(now) {
    resizeIfNeeded();
    const dt60 = clamp((now - lastTime) / (1000 / 60), 0, 3);
    lastTime = now;

    // 9-DOF frame-rate independent exponential spring (exact official k values)
    const aRot = dampAlpha(0.09, dt60);
    const aCam = dampAlpha(0.075, dt60);
    const aCz  = dampAlpha(0.08, dt60);
    const aOff = dampAlpha(0.085, dt60);

    currentPose.rx += (targetPose.rx - currentPose.rx) * aRot;
    currentPose.ry += (targetPose.ry - currentPose.ry) * aRot;
    currentPose.rz += (targetPose.rz - currentPose.rz) * aRot;
    currentPose.cx += (targetPose.cx - currentPose.cx) * aCam;
    currentPose.cy += (targetPose.cy - currentPose.cy) * aCam;
    currentPose.cz += (targetPose.cz - currentPose.cz) * aCz;
    currentPose.lx += (targetPose.lx - currentPose.lx) * aCam;
    currentPose.ly += (targetPose.ly - currentPose.ly) * aCam;
    currentPose.dx += (targetPose.dx - currentPose.dx) * aOff;
    currentPose.dy += (targetPose.dy - currentPose.dy) * aOff;

    // Pure vertical idle levitation (NO distracting horizontal sway!)
    const hoverY = Math.sin(now * 0.0012) * 0.055;
    if (!state.focused) {
      const n = hoverY / 0.055;
      wrap.style.setProperty('--sh-scale', (1 - n * 0.14).toFixed(3));
      wrap.style.setProperty('--sh-opacity', (0.30 - n * 0.08).toFixed(3));
      wrap.style.setProperty('--sh-blur', `${(12 + n * 4).toFixed(1)}px`);
    } else {
      wrap.style.setProperty('--sh-opacity', '0.16');
    }

    updateSkinTransition(now);

    // Control lift, press preview & real hardware press springs
    const hiCtrl = activeHighlightControl();
    let glowWorldPos = [0, 0, 0];
    let glowWorldIntensity = 0;

    for (const [key, eff] of Object.entries(controlEffects)) {
      const isActive = (key === hiCtrl);
      eff.target = isActive ? 1 : 0;

      let pTarget = 0;
      if (state.hardwareDown[key]) {
        pTarget = 1.0;
      } else if (state.simPressControl === key && now < state.simPressUntil) {
        const u = 1 - (state.simPressUntil - now) / 260;
        pTarget = Math.pow(Math.sin(Math.PI * clamp(u, 0, 1)), 1.35);
      } else if (state.previewGesture && key === (state.focused || state.highlighted)) {
        pTarget = evalGestureRhythm(state.previewGesture, now - state.previewStart);
      }
      eff.pressTarget = pTarget;

      eff.progress += (eff.target - eff.progress) * dampAlpha(0.16, dt60);
      eff.pressProgress += (eff.pressTarget - eff.pressProgress) * dampAlpha(0.24, dt60);

      const Q = 1 - Math.pow(1 - eff.progress, 3);
      const q = 1 - Math.pow(1 - eff.pressProgress, 2);
      const muted = (key === 'Touch' && (skin.activeTheme === 'rock' || skin.activeTheme === 'night')) ? 0.06 : 1.0;
      const gInt = (Q * 2.4 + q * 1.1) * muted;
      if (gInt > glowWorldIntensity) {
        glowWorldIntensity = gInt;
        glowWorldPos = eff.center.slice();
      }
    }

    const deviceMat = M4.composeYXZ(
      currentPose.dx, currentPose.dy + hoverY, 0,
      currentPose.rx, currentPose.ry, currentPose.rz,
      skin.scale
    );
    lastDeviceMat = deviceMat;
    const glowWorld = M4.transformPoint(deviceMat, glowWorldPos);

    const aspect = canvas.width / Math.max(1, canvas.height);
    const camPos = [currentPose.cx, currentPose.cy, currentPose.cz];
    lastCamPos = camPos;
    const viewMat = M4.lookAt(camPos, [currentPose.lx, currentPose.ly, 0], [0, 1, 0]);
    const projMat = M4.perspective(32, aspect, 0.1, 100);
    const viewProj = M4.mul(projMat, viewMat);
    lastViewProj = viewProj;

    const partModelMatrix = (m) => {
      if (!m.controlKey) return deviceMat;
      const eff = controlEffects[m.controlKey];
      const Q = 1 - Math.pow(1 - eff.progress, 3);
      const q = 1 - Math.pow(1 - eff.pressProgress, 2);
      const disp = Q - q * 0.46;
      if (Math.abs(disp) < 1e-5) return deviceMat;
      return M4.mul(deviceMat, M4.translate(eff.liftVec[0]*disp, eff.liftVec[1]*disp, eff.liftVec[2]*disp));
    };

    // --- PASS 1: 2048x2048 Shadow Map ---
    gl.bindFramebuffer(gl.FRAMEBUFFER, shadowFBO);
    gl.viewport(0, 0, SHADOW_SIZE, SHADOW_SIZE);
    gl.enable(gl.DEPTH_TEST);
    gl.depthMask(true);
    gl.disable(gl.BLEND);
    gl.clear(gl.DEPTH_BUFFER_BIT);
    gl.useProgram(shadowProg);
    gl.uniformMatrix4fv(uShadow.lightVP, false, lightVP);

    for (const m of renderMeshes) {
      if (m.role === 'touch' && !state.touchEnabled) continue;
      gl.uniformMatrix4fv(uShadow.model, false, partModelMatrix(m));
      gl.bindVertexArray(m.vao);
      if (m.indexCount > 0) gl.drawElements(gl.TRIANGLES, m.indexCount, gl.UNSIGNED_INT, 0);
      else gl.drawArrays(gl.TRIANGLES, 0, m.vertexCount);
    }
    gl.bindFramebuffer(gl.FRAMEBUFFER, null);

    // --- PASS 2: Main Transparent Stage Render ---
    gl.viewport(0, 0, canvas.width, canvas.height);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);
    gl.enable(gl.DEPTH_TEST);
    gl.depthMask(true);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);

    gl.useProgram(surfaceProg);
    gl.uniformMatrix4fv(uSurf.uViewProj, false, viewProj);
    gl.uniformMatrix4fv(uSurf.uLightVP, false, lightVP);
    gl.uniform3fv(uSurf.uCameraPos, camPos);
    gl.uniform3fv(uSurf.uGlowPos, glowWorld);
    gl.uniform1f(uSurf.uGlowIntensity, glowWorldIntensity);

    gl.uniform1f(uSurf.uSkinEnabled, skin.enabled);
    gl.uniform1f(uSurf.uSkinEnergy, skin.energy);
    gl.uniform1f(uSurf.uSkinSweep, skin.sweep);
    gl.uniform3fv(uSurf.uSkinCenter, M4.transformPoint(deviceMat, skin.center));
    gl.uniform1f(uSurf.uSkinRadius, skin.radius);
    gl.uniform3fv(uSurf.uSkinDir, WIPE_DIR);
    gl.uniform3fv(uSurf.uSkinGlowColor, skin.glowColor);
    gl.uniform3fv(uSurf.uSkinFromAccent, skin.fromAccent);
    gl.uniform3fv(uSurf.uSkinToAccent, skin.toAccent);

    gl.activeTexture(gl.TEXTURE0);
    gl.bindTexture(gl.TEXTURE_2D, shadowTex);
    gl.uniform1i(uSurf.uShadowMap, 0);

    const drawPart = (m, opacity) => {
      const isActive = (m.controlKey && m.controlKey === hiCtrl);
      const isWhiteTouch = (skin.activeTheme === 'white' && m.controlKey === 'Touch');
      const isDarkTouch = (m.controlKey === 'Touch' && (skin.activeTheme === 'rock' || skin.activeTheme === 'night'));

      let baseColor = m.fixedColor || (m.themeKey ? skin.currentColors[m.themeKey] : [0, 0, 0]);
      let fromCol = m.themeKey ? skin.fromColors[m.themeKey] : baseColor;
      let toCol = m.themeKey ? skin.toColors[m.themeKey] : baseColor;
      let emissive = [0, 0, 0], emInt = 0;

      if (isActive) {
        if (isWhiteTouch) {
          baseColor = lerp3(baseColor, hexToRGB(0xD92702), 0.18);
          emissive = hexToRGB(0x240400); emInt = 0.18;
        } else if (isDarkTouch) {
          emissive = hexToRGB(0xFF2B00); emInt = 0.025;
        } else {
          baseColor = hexToRGB(m.controlKey === 'Wheel' ? 0xC91A00 : 0xD92702);
          emissive = hexToRGB(m.controlKey === 'Wheel' ? 0x9A0F00 : 0x8A0B00);
          emInt = m.controlKey === 'Wheel' ? 0.62 : 0.42;
        }
        if (skin.enabled < 0.01) {
          fromCol = baseColor;
          toCol = baseColor;
        }
      }

      gl.uniformMatrix4fv(uSurf.uModel, false, partModelMatrix(m));
      gl.uniform1i(uSurf.uMatType, m.matType);
      gl.uniform3fv(uSurf.uBaseColor, baseColor);
      gl.uniform3fv(uSurf.uSkinFromColor, fromCol);
      gl.uniform3fv(uSurf.uSkinToColor, toCol);
      gl.uniform3fv(uSurf.uEmissive, emissive);
      gl.uniform1f(uSurf.uEmissiveIntensity, emInt);
      gl.uniform1f(uSurf.uRoughness, m.roughness);
      gl.uniform1f(uSurf.uMetalness, m.metalness);
      gl.uniform1f(uSurf.uOpacity, opacity);

      if (m.matType === 4) {
        gl.enable(gl.POLYGON_OFFSET_FILL);
        gl.polygonOffset(1, 2);
      } else {
        gl.disable(gl.POLYGON_OFFSET_FILL);
      }

      gl.bindVertexArray(m.vao);
      if (m.indexCount > 0) gl.drawElements(gl.TRIANGLES, m.indexCount, gl.UNSIGNED_INT, 0);
      else gl.drawArrays(gl.TRIANGLES, 0, m.vertexCount);
    };

    // Opaque pass first
    const deferredTouches = [];
    for (const m of renderMeshes) {
      if (m.role === 'touch' && !state.touchEnabled) {
        deferredTouches.push(m);
        continue;
      }
      drawPart(m, 1.0);
    }
    // Semi-transparent dimmed touchpad when disabled (opacity 0.28)
    for (const touch of deferredTouches) drawPart(touch, 0.28);
    gl.disable(gl.POLYGON_OFFSET_FILL);

    // Touchpad 28-degree crease outline pass
    if (touchOutlineVAO && touchOutlineCount > 0) {
      gl.useProgram(lineProg);
      gl.depthMask(false);
      gl.uniformMatrix4fv(uLine.model, false, deviceMat);
      gl.uniformMatrix4fv(uLine.viewProj, false, viewProj);
      gl.uniform3fv(uLine.color, hexToRGB(TOUCH_OUTLINE_HEX[skin.activeTheme] || 0x999999));
      gl.uniform1f(uLine.opacity, state.touchEnabled ? 0.48 : 0.22);
      gl.bindVertexArray(touchOutlineVAO);
      gl.drawArrays(gl.LINES, 0, touchOutlineCount);
      gl.depthMask(true);
    }
    gl.bindVertexArray(null);

    // --- 60fps 3D -> 2D Spatial Anchor Projection for Leader Lines ---
    const cssW = canvas.clientWidth;
    const cssH = canvas.clientHeight;
    if (cssW > 0 && cssH > 0) {
      const anchorsOut = {};
      let sig = '';
      for (const [key, localPt] of Object.entries(controlAnchorsLocal)) {
        const eff = controlEffects[key];
        const Q = 1 - Math.pow(1 - eff.progress, 3);
        const q = 1 - Math.pow(1 - eff.pressProgress, 2);
        const disp = Q - q * 0.46;
        const shiftedLocal = [
          localPt[0] + eff.liftVec[0] * disp,
          localPt[1] + eff.liftVec[1] * disp,
          localPt[2] + eff.liftVec[2] * disp
        ];
        const wp = M4.transformPoint(deviceMat, shiftedLocal);
        const ndc = M4.transformPoint(viewProj, wp);
        const sx = (ndc[0] * 0.5 + 0.5) * cssW;
        const sy = (-ndc[1] * 0.5 + 0.5) * cssH;
        const worldNrm = M4.transformDir(deviceMat, CONTROL_NORMALS[key]);
        const toCam = [camPos[0]-wp[0], camPos[1]-wp[1], camPos[2]-wp[2]];
        const tl = Math.hypot(toCam[0], toCam[1], toCam[2]) || 1;
        const facing = (worldNrm[0]*toCam[0] + worldNrm[1]*toCam[1] + worldNrm[2]*toCam[2]) / tl;
        const occluded = facing < -0.14;
        anchorsOut[key] = { x: Math.round(sx * 10) / 10, y: Math.round(sy * 10) / 10, occluded };
        sig += `${key}:${Math.round(sx*2)},${Math.round(sy*2)},${occluded?1:0};`;
      }
      if (sig !== lastAnchorsSent) {
        lastAnchorsSent = sig;
        postSwift({ type: 'anchors', anchors: anchorsOut });
      }
    }

    requestAnimationFrame(renderFrame);
  }

  // =========================================================================
  // 11. Public Bridge API & Dual-Mode GLB Bootstrap
  // =========================================================================
  window.__OSStage = {
    setState(next) {
      if (next.theme && next.theme !== state.theme) {
        state.theme = next.theme;
        applyTheme(next.theme, false);
      }
      const focusChanged = (next.focused !== state.focused) || (next.drawerOpen !== state.drawerOpen);
      state.focused = next.focused || null;
      state.highlighted = next.highlighted || null;
      state.touchEnabled = next.touchEnabled !== false;
      state.drawerOpen = !!next.drawerOpen;
      if (focusChanged) updateFocusTarget();
    },
    resetView() {
      state.focused = null;
      savedIdlePose = null;
      Object.assign(targetPose, DEFAULT_POSE);
    },
    setHardwarePress(ctrl, isDown) {
      state.hardwareDown[ctrl] = !!isDown;
    },
    triggerSimPress(ctrl) {
      state.simPressControl = ctrl;
      state.simPressUntil = performance.now() + 260;
    },
  };

  async function boot() {
    let modelSource = 'procedural_fallback';
    try {
      const resp = await fetch('openscepter://assets/device.glb');
      if (resp.ok) {
        const buf = await resp.arrayBuffer();
        const parts = parseGLB(buf);
        if (parts.length >= 8) {
          setupSceneGeometry(parts);
          modelSource = 'official_glb';
        }
      }
    } catch (_) {
      // Seamless fallback below
    }
    if (renderMeshes.length === 0) {
      setupSceneGeometry(buildProceduralFallbackParts());
    }
    applyTheme(state.theme, true);
    postSwift({ type: 'ready', modelSource });
    requestAnimationFrame(renderFrame);
  }

  boot();
})();
</script>
</body>
</html>
"""#
}
