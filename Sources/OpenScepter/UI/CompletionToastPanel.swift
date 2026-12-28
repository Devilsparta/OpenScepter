import AppKit
import OpenScepterCore
import SwiftUI

@MainActor
final class CompletionToastViewModel: ObservableObject {
    @Published private(set) var queue: [AgentCompletionNotice] = []
    @Published private(set) var currentIndex = 0
    @Published private(set) var isHovered = false
    @Published private(set) var durationSeconds = 8
    @Published private(set) var remaining: TimeInterval = 0
    @Published var presented = false

    @Published private(set) var focusedActionIndex = 0
    @Published var hardwareEnabled = false
    @Published var hooksEnabled = false
    @Published private(set) var suspended = false
    var onDecision: ((String, HookDecision) -> Void)?
    var onSelectionChanged: (() -> Void)?
    var onSetup: (() -> Void)?
    var onPresent: ((AgentCompletionNotice) -> Void)?
    var onSuspended: (() -> Void)?
    var timed: Bool { current?.kind == .completed && durationSeconds > 0 }

    var isFull: Bool { queue.count >= 10 }
    var onSpaceAvailable: (() -> Void)?
    var onActivate: ((AgentCompletionNotice) -> Void)?
    var onChange: ((AgentCompletionNotice?, Bool) -> Void)?
    private var seen = Set<String>()
    private var countdown: Task<Void, Never>?
    private var startedAt: TimeInterval?
    private let uptime: () -> TimeInterval

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    deinit { countdown?.cancel() }

    var current: AgentCompletionNotice? {
        queue.indices.contains(currentIndex) ? queue[currentIndex] : nil
    }

    func configure(duration: Int) {
        guard duration != durationSeconds else { return }
        durationSeconds = duration
        resetCountdown()
    }

    func enqueue(_ notice: AgentCompletionNotice) {
        guard !queue.contains(where: { $0.id == notice.id }) else { return }
        if notice.kind == .waitingForInput && queue.contains(where: {
            $0.kind != .completed && $0.session.id == notice.session.id
        }) { return }
        if isFull {
            // Never silently discard a live permission request or pinned question.
            guard let index = queue.indices.first(where: { $0 != currentIndex && queue[$0].kind == .completed }) else {
                if notice.kind == .directApproval { onDecision?(notice.id, .jump) }
                return
            }
            seen.remove(queue.remove(at: index).id)
            if currentIndex > index { currentIndex -= 1 }
        }
        queue.append(notice)
        let promote = !isHovered && (notice.isTestNotice ||
            (notice.kind == .directApproval && current?.kind != .directApproval))
        if promote { currentIndex = queue.count - 1 }
        if queue.count == 1 || promote { selectionChanged() }
    }

    func move(by delta: Int) {
        guard queue.count > 1, !suspended else { return }
        currentIndex = (currentIndex + delta % queue.count + queue.count) % queue.count
        selectionChanged()
    }

    func wheel(_ step: Int) {
        if current?.kind == .directApproval {
            guard !suspended else { return }
            let end = HookDecision.allCases.count - 1
            focusedActionIndex = max(0, min(end, focusedActionIndex + max(-end, min(end, step))))
        } else { move(by: step) }
    }

    func confirm() {
        guard !suspended else { return }
        if current?.kind == .directApproval, let decision = HookDecision(rawValue: focusedActionIndex) {
            choose(decision)
        } else { activate() }
    }

    func choose(_ decision: HookDecision) {
        guard !suspended, let notice = current, notice.kind == .directApproval else { return }
        remove(id: notice.id)
        if !notice.isTestNotice {
            onDecision?(notice.id, decision)
            if decision == .jump { onActivate?(notice) }
        }
    }

    func reconcileWaiting(_ waiting: Set<String>) {
        for notice in queue where notice.kind == .waitingForInput && !notice.isTestNotice &&
            !notice.id.hasPrefix("native:") && !waiting.contains(notice.session.id) { remove(id: notice.id) }
    }

    func setSuspended(_ value: Bool) {
        guard suspended != value else { return }
        if value {
            if !isHovered { remaining = timeLeft }
            isHovered = false
        }
        suspended = value
        scheduleDismissal()
        if value { onSuspended?() }
        else if current != nil { presentSelection() }
    }

    func activate() {
        guard let notice = current else { return }
        dismiss()
        if !notice.isTestNotice { onActivate?(notice) }
    }

    func dismiss() {
        guard let current else { return }
        remove(id: current.id)
        if !current.isTestNotice && (current.kind == .directApproval || current.id.hasPrefix("native:")) {
            onDecision?(current.id, .jump)
        }
    }

    func remove(id: String) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let selected = index == currentIndex
        seen.remove(id)
        queue.remove(at: index)
        if index < currentIndex { currentIndex -= 1 }
        if currentIndex >= queue.count { currentIndex = 0 }
        if selected { selectionChanged() }
        onSpaceAvailable?()
    }

    func clear() {
        for notice in queue where notice.kind == .directApproval && !notice.isTestNotice {
            onDecision?(notice.id, .jump)
        }
        queue.removeAll()
        seen.removeAll()
        currentIndex = 0
        selectionChanged()
    }

    private func selectionChanged() {
        onSelectionChanged?()
        if current == nil { isHovered = false }
        resetCountdown()
        focusedActionIndex = 0
        if !suspended { presentSelection() }
    }

    private func presentSelection() {
        let firstPresentation = current.map { seen.insert($0.id).inserted } ?? false
        onChange?(current, firstPresentation)
        if firstPresentation, let current { onPresent?(current) }
    }

    private func resetCountdown() {
        remaining = timed ? TimeInterval(durationSeconds) : 0
        scheduleDismissal()
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered, current != nil else { return }
        if hovered { remaining = timeLeft }
        isHovered = hovered
        if !hovered && current?.kind != .directApproval,
           let pending = queue.firstIndex(where: { $0.kind == .directApproval && !seen.contains($0.id) }) {
            currentIndex = pending
            selectionChanged()
        } else { scheduleDismissal() }
    }

    private var timeLeft: TimeInterval {
        max(0, remaining - (startedAt.map { uptime() - $0 } ?? 0))
    }

    var progress: Double {
        durationSeconds > 0 ? min(1, timeLeft / Double(durationSeconds)) : 0
    }

    private func scheduleDismissal() {
        countdown?.cancel()
        startedAt = nil
        guard timed, !suspended, !isHovered else { return }
        startedAt = uptime()
        let delay = remaining
        countdown = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}

private final class ToastHostingView: NSHostingView<CompletionToastView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
final class CompletionToastPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    nonisolated static let inset: CGFloat = 22
    let model = CompletionToastViewModel()
    var soundEnabled = true
    private var hideTask: Task<Void, Never>?
    private var sound: NSSound?
    private var protectedFrames = [CGRect]()

    func avoidNativePrompts(_ frames: [CGRect]) {
        guard frames != protectedFrames else { return }
        protectedFrames = frames
        if let notice = model.current, !model.suspended { display(notice, playSound: false) }
    }

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        isFloatingPanel = true
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        animationBehavior = .none
        isMovable = false
        appearance = NSAppearance(named: .aqua)
        model.onSuspended = { [weak self] in
            self?.hideTask?.cancel()
            self?.model.presented = false
            self?.orderOut(nil)
        }
        model.onChange = { [weak self] notice, first in
            guard let self else { return }
            if let notice { display(notice, playSound: first) }
            else { fadeOut() }
        }
    }

    nonisolated static func placement(size: CGSize, visibleFrame: CGRect) -> CGRect {
        CGRect(x: visibleFrame.maxX - size.width - 20 + inset,
               y: visibleFrame.minY + 16 - inset, width: size.width, height: size.height)
    }

    nonisolated static func placement(size: CGSize, visibleFrame: CGRect, avoiding frames: [CGRect]) -> CGRect? {
        let base = placement(size: size, visibleFrame: visibleFrame)
        let bounds = visibleFrame.insetBy(dx: -inset, dy: -inset)
        let xs = [base.minX, visibleFrame.minX + 16 - inset] + frames.flatMap { [$0.minX - size.width - 4, $0.maxX + 4] }
        let ys = [base.minY, visibleFrame.maxY - size.height - 16 + inset] + frames.flatMap { [$0.maxY + 4, $0.minY - size.height - 4] }
        for x in xs {
            for y in ys {
                let candidate = CGRect(origin: CGPoint(x: x, y: y), size: size)
                if bounds.contains(candidate) && !frames.contains(where: { $0.intersects(candidate) }) { return candidate }
            }
        }
        return nil
    }

    private func display(_ notice: AgentCompletionNotice, playSound: Bool) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? NSScreen.main else { return }
        hideTask?.cancel()
        ignoresMouseEvents = false
        // Retain the rendered notice through the exit animation, even after the queue empties.
        let root = CompletionToastView(model: model, notice: notice)
        let host: ToastHostingView
        if let existing = contentView as? ToastHostingView {
            host = existing
            host.rootView = root
        } else {
            host = ToastHostingView(rootView: root)
            host.sizingOptions = [.intrinsicContentSize]
            contentView = host
        }
        let top = NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY
        let avoid = protectedFrames.map { CGRect(x: $0.minX, y: top - $0.maxY, width: $0.width, height: $0.height) }
        guard let frame = Self.placement(size: host.fittingSize, visibleFrame: screen.visibleFrame, avoiding: avoid) else {
            model.presented = false
            orderOut(nil)
            return
        }
        setFrame(frame, display: true)
        orderFrontRegardless()
        if !model.presented {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { model.presented = true }
        }
        if playSound && soundEnabled {
            sound = NSSound(named: .init(notice.kind == .completed ? "Glass" : "Pop"))
            sound?.volume = 0.35
            sound?.play()
        }
    }

    private func fadeOut() {
        ignoresMouseEvents = true
        withAnimation(.easeOut(duration: 0.16)) { model.presented = false }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
            guard let self, !Task.isCancelled, model.current == nil else { return }
            orderOut(nil)
            contentView = nil
        }
    }

    func shutdown() {
        model.clear()
        hideTask?.cancel()
        sound?.stop()
        orderOut(nil)
        contentView = nil
    }
}

struct CompletionToastView: View {
    @ObservedObject var model: CompletionToastViewModel
    let notice: AgentCompletionNotice
    @State private var overClose = false

    private var accent: Color { notice.kind == .completed ? OSTheme.statusGreenText : OSTheme.brandOrange }

    private var platformColor: Color {
        switch notice.session.platform {
        case .antigravity: OSTheme.auraPurple
        case .codex: OSTheme.auraBlue
        case .claudeCode: OSTheme.brandOrange
        case .cursor: OSTheme.inkPrimary
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            header.allowsHitTesting(false)
            HStack(alignment: .top, spacing: 11) {
                PixelRobotMascotView(style: .hud, animated: true)
                    .frame(width: 32, height: 32)
                    .background(accent.opacity(0.08), in: Circle())
                Text(notice.preview)
                    .font(.system(size: 12, design: notice.kind == .directApproval ? .monospaced : .default))
                    .lineSpacing(2)
                    .foregroundStyle(OSTheme.inkSecondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(notice.kind == .directApproval ? 7 : 3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 34).allowsHitTesting(false)
            if notice.kind == .directApproval {
                HStack(spacing: 8) {
                    action(.allow, notice.isNativeQuestion ? "提交" : "允许执行", OSTheme.statusGreenText)
                    action(.deny, notice.isNativeQuestion ? "跳过" : "拒绝", .red)
                    action(.jump, "切回会话", OSTheme.inkSecondary)
                }
            } else if notice.kind == .waitingForInput && !notice.isNativeQuestion && !model.hooksEnabled && (notice.session.platform == .codex || notice.session.platform == .claudeCode) {
                Button("⚡ 开启 Hook 可直接滚轮批准") { model.onSetup?() }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(OSTheme.brandOrangeSoftBg, in: Capsule())
            }
            HStack {
                Text(footer)
                Spacer()
                if notice.kind == .completed {
                    Image(systemName: "chevron.right").fontWeight(.semibold)
                } else {
                    Label("常驻", systemImage: "pin.fill").foregroundStyle(accent)
                }
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(OSTheme.inkSecondary).allowsHitTesting(false)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 17)
        .frame(width: 356)
        .frame(minHeight: 146, maxHeight: notice.kind == .completed ? 176 : nil)
        .contentShape(shape)
        .background {
            if notice.kind != .directApproval {
                Button {
                    if notice.id == model.current?.id { model.activate() }
                } label: { Color.clear.contentShape(shape) }
                .buttonStyle(.plain)
                .accessibilityLabel("点击回到该会话")
            }
        }
        .background(Color.white)
        .overlay(alignment: .top) {
            LinearGradient(colors: [.clear, accent.opacity(0.6), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: 3).allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) { controls.padding(.top, 16).padding(.trailing, 15) }
        .overlay(alignment: .bottom) {
            if model.timed {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: model.isHovered)) { _ in
                    Rectangle().fill(accent.opacity(0.42))
                        .scaleEffect(x: model.progress, anchor: .leading)
                }
                .frame(height: 2.5)
                .allowsHitTesting(false)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(OSTheme.cardBorder, lineWidth: 1).allowsHitTesting(false))
        .onHover(perform: model.setHovered)
        .shadow(color: .black.opacity(0.12), radius: 28, y: 10)
        .shadow(color: .black.opacity(0.06), radius: 6, y: 2)
        .padding(CompletionToastPanel.inset)
        .fixedSize()
        .opacity(model.presented ? 1 : 0)
        .offset(y: model.presented ? 0 : 12)
    }

    private var footer: String {
        if notice.kind == .directApproval { return "滚轮移焦点 · 按下滚轮确认" }
        if model.hardwareEnabled {
            return notice.kind == .completed && model.queue.count > 1 ? "滚轮切换 · 按下滚轮切回" : "按下滚轮切回"
        }
        return notice.isTestNotice ? "测试弹窗 · 点击关闭" : "点击回到该会话"
    }

    private func action(_ decision: HookDecision, _ label: String, _ color: Color) -> some View {
        let focused = decision.rawValue == model.focusedActionIndex
        return Button {
            if model.current?.id == notice.id { model.choose(decision) }
        } label: {
            Text(label).font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 32)
                .foregroundStyle(color)
                .background(color.opacity(focused ? 0.14 : 0.055), in: Capsule())
                .overlay(Capsule().strokeBorder(color.opacity(focused ? 0.95 : 0.16), lineWidth: focused ? 2 : 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(platformColor).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(notice.kind == .completed ? "已完成" : (notice.kind == .waitingForInput || notice.isNativeQuestion ? "待输入" : "待审批"))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(accent.opacity(0.09), in: Capsule())
                    Text(notice.attribution)
                        .foregroundStyle(OSTheme.inkSecondary).lineLimit(1).truncationMode(.tail)
                }
                .font(.system(size: 11, weight: .medium))
            }
            Spacer(minLength: 0)
        }
        .padding(.trailing, model.queue.count > 1 ? 126 : 32)
    }

    private var controls: some View {
        HStack(spacing: 7) {
            if model.queue.count > 1 {
                HStack(spacing: 1) {
                    navigationButton("chevron.left", step: -1)
                    Text("\(model.currentIndex + 1) / \(model.queue.count)")
                        .monospacedDigit()
                    navigationButton("chevron.right", step: 1)
                }
                .padding(.horizontal, 2)
                .background(OSTheme.windowBg, in: Capsule())
            }
            Button(action: model.dismiss) {
                Image(systemName: "xmark")
                    .frame(width: 24, height: 24)
                    .background(overClose ? OSTheme.keycapBorder : OSTheme.windowBg, in: Circle())
                    .contentShape(Circle())
            }
            .onHover { overClose = $0 }
            .accessibilityLabel("关闭提醒")
        }
        .buttonStyle(.plain)
        .font(.system(size: 10.5, weight: .semibold))
        .foregroundStyle(OSTheme.inkSecondary)
    }

    private func navigationButton(_ symbol: String, step: Int) -> some View {
        Button { model.move(by: step) } label: {
            Image(systemName: symbol).frame(width: 22, height: 24).contentShape(Rectangle())
        }
        .accessibilityLabel(step < 0 ? "上一条提醒" : "下一条提醒")
    }
}
