import Cocoa
import Combine
import OpenScepterCore
import SwiftUI

public enum HUDPresentation: Equatable {
    case hidden
    case dictation(partialText: String, keyName: String, isTapMode: Bool)
    case mouthpieceRecording(
        appName: String,
        captureScope: FocusCaptureScope,
        capturedCharCount: Int?,
        partialInstruction: String,
        keyName: String,
        isHoldMode: Bool
    )
    case mouthpieceThinking(capturedCharCount: Int?, streamingOutput: String)
    case manualCopy(text: String, reason: String)
    case error(message: String)
    case toast(message: String)
}

@MainActor
public final class HUDViewModel: ObservableObject {
    @Published public var presentation: HUDPresentation = .hidden
    /// 7 rounded dynamic waveform bars driven by real microphone RMS.
    @Published public var waveformBars: [CGFloat] = [0.16, 0.22, 0.18, 0.26, 0.18, 0.22, 0.16]
    @Published public var copiedFeedback: Bool = false

    public var onCopyResult: ((String) -> Void)?
    public var onFinishSession: (() -> Void)?
    public var onCancelSession: (() -> Void)?
    public var onDismiss: (() -> Void)?

    public init() {}

    public func pushAudioLevel(_ level: Float) {
        let base = CGFloat(min(1.0, max(0.10, level)))
        // Sculpt a balanced 7-bar center-weighted dynamic envelope from real RMS
        let weights: [CGFloat] = [0.55, 0.78, 0.96, 1.0, 0.94, 0.76, 0.52]
        waveformBars = weights.enumerated().map { idx, w in
            let jitter = CGFloat.random(in: -0.07...0.07)
            let blended = (waveformBars[idx] * 0.35) + (base * w * 0.65) + jitter
            return min(1.0, max(0.12, blended))
        }
    }

    public func resetWaveform() {
        waveformBars = [0.16, 0.22, 0.18, 0.26, 0.18, 0.22, 0.16]
    }
}

/// Borderless, non-activating white-porcelain frosted-glass top capsule HUD.
/// Never steals keyboard focus from the user's active input field.
public final class FloatingCapsulePanel: NSPanel {
    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }

    private let viewModel: HUDViewModel
    private let hostingView: NSHostingView<AnyView>
    private var cancellables = Set<AnyCancellable>()
    private var autoHideWorkItem: DispatchWorkItem?

    /// Extra transparent bleed around the SwiftUI card so soft 22pt shadow never clips.
    private let shadowBleed: CGFloat = 28

    @MainActor
    public init(viewModel: HUDViewModel) {
        self.viewModel = viewModel
        self.hostingView = NSHostingView(
            rootView: AnyView(
                CapsuleHUDView(viewModel: viewModel)
                    .preferredColorScheme(.light)
            )
        )

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 510, height: 120),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        self.level = .statusBar
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.isOpaque = false
        self.backgroundColor = .clear
        // SwiftUI renders the exact soft porcelain drop shadow inside the transparent bleed area.
        self.hasShadow = false
        self.isMovable = false
        self.hidesOnDeactivate = false
        self.ignoresMouseEvents = false
        self.animationBehavior = .none
        self.appearance = NSAppearance(named: .aqua)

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
            scheduleAutoHide(after: 1.3)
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
        let width = min(max(fitting.width, 320), 600)
        let height = min(max(fitting.height, 96), 440)

        let screen = targetScreen()
        let fullFrame = screen.frame
        let x = fullFrame.midX - (width / 2.0)
        // Top of visible card sits ~44pt below top of screen (accounting for top shadow bleed).
        let topMargin: CGFloat = 44
        let y = fullFrame.maxY - topMargin - (height - shadowBleed)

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
        let vm = viewModel
        let item = DispatchWorkItem { [weak self] in
            guard let panel = self else { return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.18
                panel.animator().alphaValue = 0.0
            }, completionHandler: {
                Task { @MainActor in
                    vm.presentation = .hidden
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

// MARK: - SwiftUI Porcelain Glass HUD Content

struct CapsuleHUDView: View {
    @ObservedObject var viewModel: HUDViewModel
    @State private var micPulse = false

    var body: some View {
        Group {
            switch viewModel.presentation {
            case .hidden:
                EmptyView()

            case .dictation(let partialText, let keyName, let isTapMode):
                compactCapsuleShell {
                    dictationCompactContent(partialText: partialText, keyName: keyName, isTapMode: isTapMode)
                }

            case .mouthpieceRecording(let appName, let captureScope, let capturedCharCount, let partialInstruction, let keyName, let isHoldMode):
                compactCapsuleShell(width: 520) {
                    mouthpieceCompactContent(
                        appName: appName,
                        captureScope: captureScope,
                        capturedCharCount: capturedCharCount,
                        partialInstruction: partialInstruction,
                        keyName: keyName,
                        isHoldMode: isHoldMode
                    )
                }

            case .mouthpieceThinking(let capturedCharCount, let streamingOutput):
                if streamingOutput.isEmpty {
                    compactCapsuleShell {
                        mouthpieceThinkingCompactContent(capturedCharCount: capturedCharCount)
                    }
                } else {
                    expandedPorcelainCard(
                        statusPill: capturedCharCount != nil
                            ? "智能嘴替正在改写（原文 \(capturedCharCount!) 字）"
                            : "智能嘴替正在生成内容…",
                        bodyText: streamingOutput,
                        footerHint: "DeepSeek-Chat 非思考流式直出中…",
                        isStreaming: true,
                        showCopyButton: false
                    )
                }

            case .manualCopy(let text, let reason):
                expandedPorcelainCard(
                    statusPill: reason,
                    bodyText: text,
                    footerHint: "切回目标输入框按 ⌘V，或点击右侧再次复制",
                    isStreaming: false,
                    showCopyButton: true
                )

            case .error(let message):
                compactCapsuleShell {
                    errorCompactContent(message: message)
                }

            case .toast(let message):
                toastPill(message: message)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 30)
        .animation(.spring(response: 0.28, dampingFraction: 0.84), value: viewModel.presentation)
        .preferredColorScheme(.light)
    }

    // MARK: - State 1 & 2: Compact Porcelain Frosted Capsule (450pt × min 56pt, radius 28pt)

    private func compactCapsuleShell<Content: View>(width: CGFloat = 468, @ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 56)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(.ultraThinMaterial)
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Color.white.opacity(0.94))
                }
            )
            .overlay(
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(Color.white, lineWidth: 1.5)
            )
            .shadow(color: Color.black.opacity(0.13), radius: 22, y: 8)
    }

    private func dictationCompactContent(partialText: String, keyName: String, isTapMode: Bool) -> some View {
        HStack(spacing: 12) {
            // Left 32x32 #1A1A1A circular mic indicator + gentle outer pulse
            ZStack {
                Circle()
                    .fill(OSTheme.brandOrange.opacity(micPulse ? 0.22 : 0.08))
                    .frame(width: micPulse ? 40 : 34, height: micPulse ? 40 : 34)
                Circle()
                    .fill(OSTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                Image(systemName: "mic.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: 36, height: 36)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) {
                    micPulse = true
                }
            }

            // Center streaming transcript
            Text(
                partialText.isEmpty
                    ? (isTapMode ? "正在聆听，再按 \(keyName) 上屏…" : "正在聆听，松开 \(keyName) 上屏…")
                    : partialText
            )
            .font(.system(size: 13.5, weight: partialText.isEmpty ? .regular : .medium))
            .foregroundStyle(partialText.isEmpty ? OSTheme.hudPlaceholder : OSTheme.inkPrimary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right: 7 rounded #FF791B RMS waveform bars + finish (in tap mode) & cancel buttons
            OrangeSevenBarWaveform(bars: viewModel.waveformBars)

            if isTapMode {
                finishPillButton {
                    viewModel.onFinishSession?()
                }
            }

            closeCircleButton {
                viewModel.onCancelSession?()
            }
        }
    }

    private func mouthpieceCompactContent(
        appName: String,
        captureScope: FocusCaptureScope,
        capturedCharCount: Int?,
        partialInstruction: String,
        keyName: String,
        isHoldMode: Bool
    ) -> some View {
        let actionHint = isHoldMode ? "松开\(keyName)完成" : "再按\(keyName)完成"
        let anchorLine: String
        if let count = capturedCharCount {
            let scopeWord = (captureScope == .selection) ? "选区" : "草稿"
            let cleanApp = appName.isEmpty ? "当前应用" : appName
            anchorLine = "已提取 \(cleanApp) \(scopeWord) (\(count)字) · 说出修改指令，\(actionHint)"
        } else {
            anchorLine = "空框生成模式 · 说出要生成的内容，\(actionHint)"
        }

        return HStack(spacing: 10) {
            // Left: mini orange-black pixel robot surrounded by tri-color animated aura ring
            ZStack {
                TriColorAuraRing(size: 35, lineWidth: 2.3)
                PixelRobotMascotView(style: .hud, animated: true)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 2) {
                if !partialInstruction.isEmpty {
                    Text(
                        capturedCharCount != nil
                            ? "已锚定 \(appName.isEmpty ? "当前应用" : appName) (\(capturedCharCount!)字)"
                            : "空框生成模式"
                    )
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                    .lineLimit(1)
                }

                Text(partialInstruction.isEmpty ? anchorLine : partialInstruction)
                    .font(.system(size: 13, weight: partialInstruction.isEmpty ? .regular : .medium))
                    .foregroundStyle(partialInstruction.isEmpty ? OSTheme.hudPlaceholder : OSTheme.inkPrimary)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            OrangeSevenBarWaveform(bars: viewModel.waveformBars)

            finishPillButton {
                viewModel.onFinishSession?()
            }

            cancelPillButton {
                viewModel.onCancelSession?()
            }
        }
    }

    private func mouthpieceThinkingCompactContent(capturedCharCount: Int?) -> some View {
        HStack(spacing: 12) {
            ZStack {
                TriColorAuraRing(size: 35, lineWidth: 2.5)
                PixelRobotMascotView(style: .hud, animated: true)
            }
            .frame(width: 36, height: 36)

            Text(
                capturedCharCount != nil
                    ? "智能嘴替正在精准改写原文（\(capturedCharCount!) 字）…"
                    : "智能嘴替正在整理生成内容…"
            )
            .font(.system(size: 13.5, weight: .medium))
            .foregroundStyle(OSTheme.inkPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)

            ProgressView()
                .controlSize(.small)
                .tint(OSTheme.brandOrange)

            closeCircleButton {
                viewModel.onCancelSession?()
            }
        }
    }

    private func errorCompactContent(message: String) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.red.opacity(0.12))
                .frame(width: 32, height: 32)
                .overlay(
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.red)
                )

            Text(message)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(OSTheme.inkPrimary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            closeCircleButton {
                viewModel.onDismiss?()
            }
        }
    }

    // MARK: - State 3: Expanded White-Porcelain Result Card (460pt, cornerRadius 26pt)

    private func expandedPorcelainCard(
        statusPill: String,
        bodyText: String,
        footerHint: String,
        isStreaming: Bool,
        showCopyButton: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top Header: Robot Left | Floating Status Pill Center | Close × Right
            HStack(spacing: 10) {
                ZStack {
                    if isStreaming {
                        TriColorAuraRing(size: 34, lineWidth: 2.2)
                    }
                    PixelRobotMascotView(style: .hud, animated: true)
                }
                .frame(width: 34, height: 34)

                Spacer(minLength: 4)

                Text(statusPill)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isStreaming ? OSTheme.inkPrimary : OSTheme.brandOrangeDeep)
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isStreaming ? OSTheme.cardSubtleBg : OSTheme.brandOrangeSoftBg)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(isStreaming ? OSTheme.cardBorder : OSTheme.coralButtonBorder, lineWidth: 1)
                    )

                Spacer(minLength: 4)

                closeCircleButton {
                    if isStreaming {
                        viewModel.onCancelSession?()
                    } else {
                        viewModel.onDismiss?()
                    }
                }
            }

            // Middle Readable Output Text Area
            ScrollView {
                Text(bodyText)
                    .font(.system(size: 14.5, weight: .regular))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .lineSpacing(4.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
            .frame(minHeight: 42, maxHeight: 190)
            .padding(.horizontal, 4)

            Divider().overlay(OSTheme.cardBorder)

            // Bottom Action Bar
            HStack(spacing: 10) {
                HStack(spacing: 5) {
                    if isStreaming {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(OSTheme.brandOrange)
                    }
                    Text(footerHint)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .lineLimit(1)
                }

                Spacer()

                if showCopyButton {
                    Button {
                        viewModel.onCopyResult?(bodyText)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: viewModel.copiedFeedback ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11.5, weight: .bold))
                            Text(viewModel.copiedFeedback ? "✓ 已复制" : "复制结果")
                        }
                    }
                    .buttonStyle(CoralPillButtonStyle(isSuccess: viewModel.copiedFeedback))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(width: 460, alignment: .leading)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(.ultraThinMaterial)
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .fill(Color.white.opacity(0.96))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white, lineWidth: 1.5)
        )
        .shadow(color: Color.black.opacity(0.14), radius: 24, y: 10)
    }

    // MARK: - Brief Success Toast Pill

    private func toastPill(message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14))
                .foregroundStyle(OSTheme.statusGreenText)
            Text(message)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(OSTheme.inkPrimary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 11)
        .background(
            ZStack {
                Capsule().fill(.ultraThinMaterial)
                Capsule().fill(Color.white.opacity(0.95))
            }
        )
        .overlay(Capsule().strokeBorder(Color.white, lineWidth: 1.5))
        .shadow(color: Color.black.opacity(0.12), radius: 18, y: 6)
    }

    // MARK: - HUD Action Buttons (Finish / Cancel / Close)

    private func finishPillButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("完成")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 25)
                .background(OSTheme.brandOrange, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func cancelPillButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text("取消")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
                .padding(.horizontal, 9)
                .frame(height: 25)
                .background(Color(hex: 0xF3F4F6), in: Capsule())
                .overlay(Capsule().strokeBorder(Color(hex: 0xE5E7EB), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }

    private func closeCircleButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(OSTheme.inkSecondary)
                .frame(width: 24, height: 24)
                .background(Color(hex: 0xF3F4F6), in: Circle())
                .overlay(Circle().strokeBorder(Color(hex: 0xE5E7EB), lineWidth: 0.8))
        }
        .buttonStyle(.plain)
    }
}

private struct OrangeSevenBarWaveform: View {
    let bars: [CGFloat]

    var body: some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(Array(bars.prefix(7).enumerated()), id: \.offset) { _, value in
                Capsule(style: .continuous)
                    .fill(OSTheme.brandOrange)
                    .frame(width: 3, height: max(5, value * 22))
            }
        }
        .frame(width: 42, height: 24)
        .animation(.linear(duration: 0.06), value: bars)
    }
}
