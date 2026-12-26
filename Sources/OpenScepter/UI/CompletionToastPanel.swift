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
        if isFull {
            // Keep the item being read in place, evict the oldest other item.
            let index = currentIndex == 0 ? 1 : 0
            seen.remove(queue.remove(at: index).id)
            if currentIndex > index { currentIndex -= 1 }
        }
        queue.append(notice)
        if notice.isTestNotice { currentIndex = queue.count - 1 }
        if queue.count == 1 || notice.isTestNotice { selectionChanged() }
    }

    func move(by delta: Int) {
        guard queue.count > 1 else { return }
        currentIndex = (currentIndex + delta + queue.count) % queue.count
        selectionChanged()
    }

    func activate() {
        guard let notice = current else { return }
        dismiss()
        if !notice.isTestNotice { onActivate?(notice) }
    }

    func dismiss() {
        guard let current else { return }
        seen.remove(current.id)
        queue.remove(at: currentIndex)
        if currentIndex >= queue.count { currentIndex = 0 }
        selectionChanged()
        onSpaceAvailable?()
    }

    func clear() {
        queue.removeAll()
        seen.removeAll()
        currentIndex = 0
        selectionChanged()
    }

    private func selectionChanged() {
        if current == nil { isHovered = false }
        resetCountdown()
        let firstPresentation = current.map { seen.insert($0.id).inserted } ?? false
        onChange?(current, firstPresentation)
    }

    private func resetCountdown() {
        remaining = current == nil ? 0 : TimeInterval(durationSeconds)
        scheduleDismissal()
    }

    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered, current != nil else { return }
        if hovered { remaining = timeLeft }
        isHovered = hovered
        scheduleDismissal()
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
        guard current != nil, durationSeconds > 0, !isHovered else { return }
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
        let frame = Self.placement(size: host.fittingSize, visibleFrame: screen.visibleFrame)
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
        Button(action: model.activate) {
            VStack(alignment: .leading, spacing: 12) {
                header
                HStack(alignment: .top, spacing: 11) {
                    PixelRobotMascotView(style: .hud, animated: true)
                        .frame(width: 32, height: 32)
                        .background(accent.opacity(0.08), in: Circle())
                    Text(notice.preview)
                        .font(.system(size: 12))
                        .lineSpacing(2)
                        .foregroundStyle(OSTheme.inkSecondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 34)
                HStack {
                    Text(notice.isTestNotice ? "测试弹窗 · 点击关闭" : "点击回到该会话")
                    Spacer()
                    Image(systemName: "chevron.right").fontWeight(.semibold)
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 17)
            .frame(width: 356)
            .frame(minHeight: 146, maxHeight: 176)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background(Color.white)
        .overlay(alignment: .top) {
            LinearGradient(colors: [.clear, accent.opacity(0.6), .clear], startPoint: .leading, endPoint: .trailing)
                .frame(height: 3).allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) { controls.padding(.top, 16).padding(.trailing, 15) }
        .overlay(alignment: .bottom) {
            if model.durationSeconds > 0 {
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

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(platformColor).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 4) {
                Text(notice.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(notice.kind == .completed ? "已完成" : "待输入")
                        .foregroundStyle(accent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(accent.opacity(0.09), in: Capsule())
                    Text("· \(notice.session.platform.displayName)").foregroundStyle(OSTheme.inkSecondary)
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
