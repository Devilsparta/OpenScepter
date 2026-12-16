import Cocoa
import Combine
import SwiftUI

public enum HUDPresentation: Equatable {
    case hidden
    case dictation(partialText: String, keyName: String)
    case mouthpieceRecording(capturedCharCount: Int?, partialInstruction: String, keyName: String)
    case mouthpieceThinking(capturedCharCount: Int?, streamingOutput: String)
    case manualCopy(text: String, reason: String)
    case error(message: String)
    case toast(message: String)
}

@MainActor
public final class HUDViewModel: ObservableObject {
    @Published public var presentation: HUDPresentation = .hidden
    @Published public var waveformBars: [CGFloat] = Array(repeating: 0.12, count: 14)
    @Published public var copiedFeedback: Bool = false

    public var onCopyResult: ((String) -> Void)?
    public var onDismiss: (() -> Void)?

    public init() {}

    public func pushAudioLevel(_ level: Float) {
        let clamped = CGFloat(min(1.0, max(0.08, level)))
        var next = waveformBars
        if !next.isEmpty {
            next.removeFirst()
        }
        // Add subtle organic variance across bars while preserving RMS responsiveness.
        next.append(clamped)
        waveformBars = next
    }

    public func resetWaveform() {
        waveformBars = Array(repeating: 0.12, count: 14)
    }
}

/// Borderless, non-activating floating top capsule HUD that NEVER steals keyboard focus
/// from the user's active text field.
public final class FloatingCapsulePanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private let viewModel: HUDViewModel
    private let hostingView: NSHostingView<CapsuleHUDView>
    private var cancellables = Set<AnyCancellable>()
    private var autoHideWorkItem: DispatchWorkItem?

    @MainActor
    public init(viewModel: HUDViewModel) {
        self.viewModel = viewModel
        self.hostingView = NSHostingView(rootView: CapsuleHUDView(viewModel: viewModel))

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = false
        self.animationBehavior = .none

        hostingView.translatesAutoresizingMaskIntoConstraints = true
        self.contentView = hostingView

        viewModel.$presentation
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.applyPresentation(state)
            }
            .store(in: &cancellables)
    }

    @MainActor
    private func applyPresentation(_ state: HUDPresentation) {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil

        switch state {
        case .hidden:
            orderOut(nil)
            return
        case .toast:
            showAndResize()
            scheduleAutoHide(after: 1.2)
        case .error:
            showAndResize()
            scheduleAutoHide(after: 5.5)
        case .dictation, .mouthpieceRecording, .mouthpieceThinking, .manualCopy:
            showAndResize()
        }
    }

    @MainActor
    private func showAndResize() {
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width = min(max(fitting.width, 280), 620)
        let height = min(max(fitting.height, 52), 260)

        let screen = targetScreen()
        let visibleFrame = screen.visibleFrame
        let x = visibleFrame.midX - (width / 2.0)
        let y = visibleFrame.maxY - height - 14.0

        setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        if !isVisible {
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                self.animator().alphaValue = 1.0
            }
        } else {
            orderFrontRegardless()
        }
    }

    @MainActor
    private func scheduleAutoHide(after seconds: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                self.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor [weak self] in
                    self?.viewModel.presentation = .hidden
                }
            })
        }
        autoHideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func targetScreen() -> NSScreen {
        let mouseLocation = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }
}

private struct VisualEffectBlur: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

public struct CapsuleHUDView: View {
    @ObservedObject var viewModel: HUDViewModel

    public var body: some View {
        Group {
            switch viewModel.presentation {
            case .hidden:
                EmptyView()
            case .dictation(let partialText, let keyName):
                dictationBody(partialText: partialText, keyName: keyName)
            case .mouthpieceRecording(let capturedCharCount, let partialInstruction, let keyName):
                mouthpieceRecordingBody(
                    capturedCharCount: capturedCharCount,
                    partialInstruction: partialInstruction,
                    keyName: keyName
                )
            case .mouthpieceThinking(let capturedCharCount, let streamingOutput):
                mouthpieceThinkingBody(
                    capturedCharCount: capturedCharCount,
                    streamingOutput: streamingOutput
                )
            case .manualCopy(let text, let reason):
                manualCopyBody(text: text, reason: reason)
            case .error(let message):
                errorBody(message: message)
            case .toast(let message):
                toastBody(message: message)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minWidth: 300, maxWidth: 600, alignment: .leading)
        .background(
            ZStack {
                VisualEffectBlur(material: .hudWindow, blendingMode: .behindWindow)
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(accentTint.opacity(0.08))
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(accentTint.opacity(0.38), lineWidth: 1)
        )
        .padding(4)
    }

    private var accentTint: Color {
        switch viewModel.presentation {
        case .dictation:
            return .orange
        case .mouthpieceRecording, .mouthpieceThinking:
            return Color(red: 0.48, green: 0.42, blue: 0.98)
        case .manualCopy:
            return .blue
        case .error:
            return .red
        case .toast:
            return .green
        case .hidden:
            return .clear
        }
    }

    @ViewBuilder
    private func dictationBody(partialText: String, keyName: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 9, height: 9)
                Text("语音直输")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.orange)
                WaveformStrip(bars: viewModel.waveformBars, color: .orange)
                Spacer(minLength: 8)
                Text("松开 \(keyName) 上屏 · Esc 取消")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if !partialText.isEmpty {
                Text(partialText)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("正在聆听…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func mouthpieceRecordingBody(
        capturedCharCount: Int?,
        partialInstruction: String,
        keyName: String
    ) -> some View {
        let indigo = Color(red: 0.48, green: 0.42, blue: 0.98)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(indigo)
                Text("智能嘴替")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(indigo)

                Text(capturedCharCount.map { "已捕获原文 \($0) 字" } ?? "空框生成")
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(indigo.opacity(0.18), in: Capsule())
                    .foregroundStyle(indigo)

                WaveformStrip(bars: viewModel.waveformBars, color: indigo)
                Spacer(minLength: 6)
                Text("再按 \(keyName) 改写 · Esc 取消")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if !partialInstruction.isEmpty {
                Text(partialInstruction)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("请口述修改或生成指令…")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func mouthpieceThinkingBody(
        capturedCharCount: Int?,
        streamingOutput: String
    ) -> some View {
        let indigo = Color(red: 0.48, green: 0.42, blue: 0.98)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(capturedCharCount != nil ? "智能嘴替改写中…" : "智能嘴替生成中…")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(indigo)
                Spacer()
                Text("DeepSeek-Flash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            if !streamingOutput.isEmpty {
                Text(streamingOutput)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .lineLimit(5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func manualCopyBody(text: String, reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.clipboard")
                    .foregroundStyle(.blue)
                Text(reason)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button {
                    viewModel.onDismiss?()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            ScrollView {
                Text(text)
                    .font(.system(size: 13))
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(maxHeight: 120)
            .padding(8)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))

            HStack {
                Spacer()
                Button {
                    viewModel.onCopyResult?(text)
                } label: {
                    Label(
                        viewModel.copiedFeedback ? "已复制到剪贴板" : "复制结果",
                        systemImage: viewModel.copiedFeedback ? "checkmark" : "doc.on.doc"
                    )
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(viewModel.copiedFeedback ? .green : .blue)
            }
        }
    }

    @ViewBuilder
    private func errorBody(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.system(size: 15))
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button {
                viewModel.onDismiss?()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private func toastBody(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.primary)
            Spacer()
        }
    }
}

private struct WaveformStrip: View {
    let bars: [CGFloat]
    let color: Color

    var body: some View {
        HStack(alignment: .center, spacing: 2.5) {
            ForEach(Array(bars.enumerated()), id: \.offset) { _, value in
                Capsule()
                    .fill(color.opacity(0.9))
                    .frame(width: 2.5, height: max(4, value * 18))
            }
        }
        .frame(height: 20)
        .animation(.linear(duration: 0.06), value: bars)
    }
}
