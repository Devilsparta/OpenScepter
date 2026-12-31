import Cocoa
import Combine
import OpenScepterCore
import SwiftUI

public enum HUDPresentation: Equatable {
    case hidden
    case skillPreselect(
        selectedLabel: String,
        isRawDictation: Bool,
        pills: [HUDQuickSkillPill]
    )
    case dictation(
        partialText: String,
        keyName: String,
        isTapMode: Bool,
        micLabel: String = "🎙 手持端麦",
        isHandsetMic: Bool = true,
        engineLabel: String = "豆包2.0",
        confirmedSkillLabel: String? = nil,
        isSkillManuallyConfirmed: Bool = false,
        skillPreviewStrip: [HUDQuickSkillPill]? = nil
    )
    case mouthpieceRecording(
        appName: String,
        captureScope: FocusCaptureScope,
        capturedCharCount: Int?,
        partialInstruction: String,
        keyName: String,
        isHoldMode: Bool,
        micLabel: String = "🎙 手持端麦",
        isHandsetMic: Bool = true,
        engineLabel: String = "豆包2.0",
        selectedSkillName: String? = nil
    )
    case mouthpieceThinking(capturedCharCount: Int?, streamingOutput: String, skillName: String? = nil)
    case manualCopy(text: String, reason: String)
    case error(message: String)
    case toast(message: String)

    /// Coarse presentation mode key so SwiftUI only animates mode transitions,
    /// never delaying high-frequency streaming `partialText` / `partialInstruction` updates.
    public var modeAnimationKey: String {
        switch self {
        case .hidden: return "hidden"
        case .skillPreselect: return "skillPreselect"
        case .dictation(_, _, _, _, _, _, _, _, let previewStrip):
            return previewStrip != nil ? "dictationSkillPicker" : "dictation"
        case .mouthpieceRecording: return "mouthpieceRecording"
        case .mouthpieceThinking(_, let output, _): return output.isEmpty ? "mouthpieceThinkingCompact" : "mouthpieceThinkingExpanded"
        case .manualCopy: return "manualCopy"
        case .error: return "error"
        case .toast: return "toast"
        }
    }

    /// Explicit target panel width (including horizontal transparent shadow bleed)
    /// to prevent NSHostingView `willSet` timing from ever clipping the capsule to 320pt.
    public var targetPanelWidth: CGFloat {
        switch self {
        case .hidden: return 536
        case .skillPreselect: return 596
        case .dictation(_, _, _, _, _, _, _, _, let previewStrip):
            return previewStrip != nil ? 596 : 536
        case .mouthpieceRecording: return 584
        case .mouthpieceThinking, .manualCopy: return 536
        case .error: return 480
        case .toast: return 340
        }
    }
}

@MainActor
public final class HUDViewModel: ObservableObject {
    var preselectTrigger = "按键 A"
    var preselectTap = false
    var preselectShortcut: String?
    @Published public var presentation: HUDPresentation = .hidden
    /// 7 rounded dynamic waveform bars driven by real microphone RMS.
    @Published public var waveformBars: [CGFloat] = [0.16, 0.22, 0.18, 0.26, 0.18, 0.22, 0.16]
    @Published public var copiedFeedback: Bool = false
    /// Screen rect (AppKit bottom-left coordinates) of the active input field captured at session start.
    public var anchorRect: NSRect? = nil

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
    private var outsideClickMonitor: Any?
    private var lastAppliedPresentation: HUDPresentation = .hidden

    /// Transparent bleed insets matching `CapsuleHUDView` outer padding so soft shadows never clip.
    private let bleedInsets = HUDAnchorPlacement.BleedInsets(horizontal: 24, top: 16, bottom: 30)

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

    deinit {
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    @MainActor
    private func setOutsideClickMonitor(enabled: Bool) {
        if enabled {
            guard outsideClickMonitor == nil else { return }
            outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, case .skillPreselect = self.lastAppliedPresentation else { return }
                    let mouseLoc = NSEvent.mouseLocation
                    if !self.frame.contains(mouseLoc) {
                        self.viewModel.onDismiss?()
                    }
                }
            }
        } else if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    @MainActor
    private func applyPresentation(_ state: HUDPresentation) {
        autoHideWorkItem?.cancel()
        autoHideWorkItem = nil
        lastAppliedPresentation = state

        if case .skillPreselect = state {
            setOutsideClickMonitor(enabled: true)
        } else {
            setOutsideClickMonitor(enabled: false)
        }

        switch state {
        case .hidden:
            orderOut(nil)
            return
        case .toast:
            showAndResize(for: state)
            scheduleAutoHide(after: 1.3)
        case .error:
            showAndResize(for: state)
            scheduleAutoHide(after: 5.5)
        case .skillPreselect, .dictation, .mouthpieceRecording, .mouthpieceThinking, .manualCopy:
            showAndResize(for: state)
        }
    }

    @MainActor
    private func showAndResize(for state: HUDPresentation) {
        layoutAndPositionPanel(for: state, animateFadeIn: !isVisible)

        // Re-verify fittingSize on the next main RunLoop tick after SwiftUI commits the new body
        // so `@Published` willSet timing can never clip the panel to a stale 320pt frame.
        let expectedMode = state.modeAnimationKey
        DispatchQueue.main.async { [weak self] in
            guard let self,
                  self.lastAppliedPresentation != .hidden,
                  self.lastAppliedPresentation.modeAnimationKey == expectedMode else {
                return
            }
            self.layoutAndPositionPanel(for: self.lastAppliedPresentation, animateFadeIn: false)
        }
    }

    @MainActor
    private func layoutAndPositionPanel(for state: HUDPresentation, animateFadeIn: Bool) {
        let targetWidth = state.targetPanelWidth
        if abs(hostingView.frame.width - targetWidth) > 0.5 {
            hostingView.frame = NSRect(x: 0, y: 0, width: targetWidth, height: max(hostingView.frame.height, 112))
        }
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        let width: CGFloat
        if case .toast = state {
            width = min(max(fitting.width, targetWidth), 520)
        } else {
            width = max(targetWidth, min(fitting.width, 620))
        }
        let height = min(max(fitting.height, 102), 440)

        let anchor = viewModel.anchorRect
        let screen = targetScreen(for: anchor)
        let targetFrame = HUDAnchorPlacement.computePanelFrame(
            panelSize: CGSize(width: width, height: height),
            anchorRect: anchor,
            visibleFrame: screen.visibleFrame,
            bleed: bleedInsets
        )

        setFrame(targetFrame, display: true)
        if animateFadeIn {
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.14
                self.animator().alphaValue = 1.0
            }
        } else {
            alphaValue = 1.0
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

    private func targetScreen(for anchorRect: NSRect? = nil) -> NSScreen {
        if let anchorRect {
            let center = NSPoint(x: anchorRect.midX, y: anchorRect.midY)
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(center) || $0.frame.intersects(anchorRect) }) {
                return screen
            }
        }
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

            case .skillPreselect(let selectedLabel, let isRawDictation, let pills):
                compactCapsuleShell(width: 548) {
                    skillPreselectCompactContent(
                        selectedLabel: selectedLabel,
                        isRawDictation: isRawDictation,
                        pills: pills
                    )
                }

            case .dictation(let partialText, let keyName, let isTapMode, let micLabel, let isHandsetMic, let engineLabel, let confirmedSkillLabel, let isSkillManuallyConfirmed, let skillPreviewStrip):
                let hasPreview = (skillPreviewStrip?.isEmpty == false)
                compactCapsuleShell(width: hasPreview ? 548 : 488) {
                    dictationCompactContent(
                        partialText: partialText,
                        keyName: keyName,
                        isTapMode: isTapMode,
                        micLabel: micLabel,
                        isHandsetMic: isHandsetMic,
                        engineLabel: engineLabel,
                        confirmedSkillLabel: confirmedSkillLabel,
                        isSkillManuallyConfirmed: isSkillManuallyConfirmed,
                        skillPreviewStrip: skillPreviewStrip
                    )
                }

            case .mouthpieceRecording(let appName, let captureScope, let capturedCharCount, let partialInstruction, let keyName, let isHoldMode, let micLabel, let isHandsetMic, let engineLabel, let selectedSkillName):
                compactCapsuleShell(width: 536) {
                    mouthpieceCompactContent(
                        appName: appName,
                        captureScope: captureScope,
                        capturedCharCount: capturedCharCount,
                        partialInstruction: partialInstruction,
                        keyName: keyName,
                        isHoldMode: isHoldMode,
                        micLabel: micLabel,
                        isHandsetMic: isHandsetMic,
                        engineLabel: engineLabel,
                        selectedSkillName: selectedSkillName
                    )
                }

            case .mouthpieceThinking(let capturedCharCount, let streamingOutput, let skillName):
                if streamingOutput.isEmpty {
                    compactCapsuleShell(width: 488) {
                        mouthpieceThinkingCompactContent(capturedCharCount: capturedCharCount, skillName: skillName)
                    }
                } else {
                    let formattedSkillTitle = skillName.map(Self.skillTitle)
                    expandedPorcelainCard(
                        statusPill: formattedSkillTitle != nil
                            ? "\(formattedSkillTitle!) 正在整理…"
                            : (capturedCharCount != nil
                                ? "智能嘴替正在改写（原文 \(capturedCharCount!) 字）"
                                : "智能嘴替正在生成内容…"),
                        bodyText: streamingOutput,
                        footerHint: skillName != nil
                            ? "正在按技能整理内容…"
                            : "正在生成内容…",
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
                compactCapsuleShell(width: 432) {
                    errorCompactContent(message: message)
                }

            case .toast(let message):
                toastPill(message: message)
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 30)
        .animation(.spring(response: 0.24, dampingFraction: 0.86), value: viewModel.presentation.modeAnimationKey)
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

    private func skillPreselectCompactContent(
        selectedLabel: String,
        isRawDictation: Bool,
        pills: [HUDQuickSkillPill]
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill((isRawDictation ? OSTheme.statusGreenText : OSTheme.brandOrange).opacity(0.16))
                        .frame(width: 36, height: 36)
                    Circle()
                        .fill(isRawDictation ? OSTheme.inkPrimary : OSTheme.brandOrange)
                        .frame(width: 32, height: 32)
                    Image(systemName: isRawDictation ? "mic.fill" : "bolt.fill")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("已预选技能")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkSecondary)

                        Text(selectedLabel)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(isRawDictation ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isRawDictation ? OSTheme.statusGreenBg : OSTheme.brandOrangeSoftBg)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isRawDictation ? OSTheme.statusGreenBorder : OSTheme.coralButtonBorder, lineWidth: 0.85)
                            )
                    }

                    Text(viewModel.preselectTap
                         ? "单击 \(viewModel.preselectTrigger) 说话，再次单击完成输入"
                         : "按住 \(viewModel.preselectTrigger) 说话，松手即按此技能上屏")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                closeCircleButton {
                    viewModel.onDismiss?()
                }
            }

            if !pills.isEmpty {
                Divider().overlay(OSTheme.cardBorder)
                skillPreviewMarqueeRow(pills: pills, hintText: viewModel.preselectShortcut.map { "\($0) 切换 · Esc 取消" } ?? "单击 C 切换 · B 取消")
            }
        }
    }

    private func dictationCompactContent(
        partialText: String,
        keyName: String,
        isTapMode: Bool,
        micLabel: String,
        isHandsetMic: Bool,
        engineLabel: String,
        confirmedSkillLabel: String? = nil,
        isSkillManuallyConfirmed: Bool = false,
        skillPreviewStrip: [HUDQuickSkillPill]? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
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

                // Center: compact live Mic & Engine status badge + manual skill pill + 46-char sliding tail streaming transcript
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        micAndEngineStatusBadge(micLabel: micLabel, isHandsetMic: isHandsetMic, engineLabel: engineLabel)

                        if isSkillManuallyConfirmed, let skillLabel = confirmedSkillLabel, !skillLabel.isEmpty {
                            let isRaw = (skillLabel == "原话直出")
                            HStack(spacing: 3.5) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 9, weight: .bold))
                                Text(skillLabel)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isRaw ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isRaw ? OSTheme.statusGreenBg : OSTheme.brandOrangeSoftBg)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(isRaw ? OSTheme.statusGreenBorder : OSTheme.coralButtonBorder, lineWidth: 0.8)
                            )
                        }
                    }

                    let displayTranscript = partialText.isEmpty
                        ? (isTapMode ? "正在聆听，再按 \(keyName) 上屏…" : "正在聆听，松开 \(keyName) 上屏…")
                        : HUDTextFormatter.slidingTail(partialText, maxChars: 46)
                    Text(displayTranscript)
                        .font(.system(size: 13.5, weight: partialText.isEmpty ? .regular : .medium))
                        .foregroundStyle(partialText.isEmpty ? OSTheme.hudPlaceholder : OSTheme.inkPrimary)
                        .lineLimit(2)
                        .truncationMode(.head)
                        .transaction { $0.animation = nil }
                }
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

            if let pills = skillPreviewStrip, !pills.isEmpty {
                Divider().overlay(OSTheme.cardBorder)
                skillPreviewMarqueeRow(pills: pills, hintText: "C切技能 · 松开A即生效")
            }
        }
    }

    private func skillPreviewMarqueeRow(pills: [HUDQuickSkillPill], hintText: String = "单击C切换 · 按住A开说 · B取消") -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                ForEach(pills) { pill in
                    HStack(spacing: 3.5) {
                        if pill.isPreviewHighlighted {
                            Text("▸")
                                .font(.system(size: 9.5, weight: .bold))
                        }
                        if !pill.isRawDictation {
                            Text(pill.isGlobalSkill ? "🌐" : "⚡")
                                .font(.system(size: 9.5))
                        }
                        Text(pill.title)
                            .font(.system(size: 11, weight: pill.isPreviewHighlighted ? .bold : .medium))
                            .lineLimit(1)
                        if pill.isCurrentlyConfirmed && !pill.isPreviewHighlighted {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(OSTheme.statusGreenText)
                        }
                    }
                    .foregroundStyle(pill.isPreviewHighlighted ? Color.white : OSTheme.inkSecondary)
                    .padding(.horizontal, 8.5)
                    .padding(.vertical, 4)
                    .background(
                        Capsule(style: .continuous)
                            .fill(pill.isPreviewHighlighted ? OSTheme.brandOrange : OSTheme.cardSubtleBg)
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                pill.isPreviewHighlighted
                                    ? OSTheme.brandOrange
                                    : (pill.isCurrentlyConfirmed ? OSTheme.statusGreenBorder : OSTheme.cardBorder),
                                lineWidth: 0.9
                            )
                    )
                }
            }

            Spacer(minLength: 4)

            Text(hintText)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(OSTheme.inkMuted)
                .lineLimit(1)
                .fixedSize()
        }
    }

    static func skillTitle(_ name: String) -> String {
        if name == "全局技能" { return "🌐 \(name)" }
        if let first = name.first, first.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) {
            return name
        }
        return "⚡ \(name)"
    }

    private func mouthpieceCompactContent(
        appName: String,
        captureScope: FocusCaptureScope,
        capturedCharCount: Int?,
        partialInstruction: String,
        keyName: String,
        isHoldMode: Bool,
        micLabel: String,
        isHandsetMic: Bool,
        engineLabel: String,
        selectedSkillName: String?
    ) -> some View {
        let actionHint = isHoldMode ? "松开\(keyName)" : "再按\(keyName)"
        let anchorLine: String
        if selectedSkillName != nil {
            anchorLine = capturedCharCount != nil
                ? "已选技能 · 直接\(actionHint)改写原文，或开口补充指令（C 切技能 · B 取消）"
                : "已选技能 · 说出内容按技能润色，\(actionHint)完成（C 切技能 · B 取消）"
        } else if let count = capturedCharCount {
            let scopeWord = (captureScope == .selection) ? "选区" : "草稿"
            let cleanApp = appName.isEmpty ? "当前应用" : appName
            anchorLine = "已提取 \(cleanApp) \(scopeWord) (\(count)字) · 说话改稿或按 C 选技能，\(actionHint)完成（B 取消）"
        } else {
            anchorLine = "空框生成 · 说话起草或按 C 选技能，\(actionHint)完成（B 取消）"
        }

        return HStack(spacing: 10) {
            // Left: mini orange-black pixel robot surrounded by tri-color animated aura ring
            ZStack {
                TriColorAuraRing(size: 35, lineWidth: 2.3)
                PixelRobotMascotView(style: .hud, animated: true)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    micAndEngineStatusBadge(micLabel: micLabel, isHandsetMic: isHandsetMic, engineLabel: engineLabel)

                    let selected = selectedSkillName != nil
                    Text(selectedSkillName.map(Self.skillTitle) ?? "自由指令")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(selected ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(selected ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(selected ? OSTheme.coralButtonBorder : OSTheme.cardBorder, lineWidth: 0.7))
                        .layoutPriority(1)

                    if !partialInstruction.isEmpty {
                        Text(
                            capturedCharCount != nil
                                ? "已锚定 \(appName.isEmpty ? "当前应用" : appName) (\(capturedCharCount!)字)"
                                : "空框生成"
                        )
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .lineLimit(1)
                    }
                }

                let displayInstruction = partialInstruction.isEmpty
                    ? anchorLine
                    : HUDTextFormatter.slidingTail(partialInstruction, maxChars: 46)
                Text(displayInstruction)
                    .font(.system(size: 13, weight: partialInstruction.isEmpty ? .regular : .medium))
                    .foregroundStyle(partialInstruction.isEmpty ? OSTheme.hudPlaceholder : OSTheme.inkPrimary)
                    .lineLimit(2)
                    .truncationMode(.head)
                    .transaction { $0.animation = nil }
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

    private func micAndEngineStatusBadge(micLabel: String, isHandsetMic: Bool, engineLabel: String) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(isHandsetMic ? OSTheme.statusGreenText : OSTheme.brandOrange)
                .frame(width: 6, height: 6)
            Text("\(micLabel) · \(engineLabel)")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(isHandsetMic ? OSTheme.inkSecondary : OSTheme.brandOrangeDeep)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(
            Capsule(style: .continuous)
                .fill(isHandsetMic ? OSTheme.cardSubtleBg : OSTheme.brandOrangeSoftBg)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(isHandsetMic ? OSTheme.cardBorder : OSTheme.coralButtonBorder, lineWidth: 0.7)
        )
    }

    private func mouthpieceThinkingCompactContent(capturedCharCount: Int?, skillName: String? = nil) -> some View {
        HStack(spacing: 12) {
            ZStack {
                TriColorAuraRing(size: 35, lineWidth: 2.5)
                PixelRobotMascotView(style: .hud, animated: true)
            }
            .frame(width: 36, height: 36)

            let formattedSkillTitle = skillName.map(Self.skillTitle)
            Text(
                formattedSkillTitle != nil
                    ? "\(formattedSkillTitle!) 正在整理…"
                    : (capturedCharCount != nil
                        ? "智能嘴替正在精准改写原文（\(capturedCharCount!) 字）…"
                        : "智能嘴替正在整理生成内容…")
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
        .frame(width: 488, alignment: .leading)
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
