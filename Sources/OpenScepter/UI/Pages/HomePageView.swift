import AVFoundation
import OpenScepterCore
import SwiftUI

struct HomePageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var deviceManager: AudioDeviceManager
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor
    @ObservedObject var historyStore: HistoryStore

    @State private var sandboxText: String = "点击这里，直接按住 F17 试试语音直输；或者选中这句话后单击 F17，对智能嘴替说“改成更干练的英文”！"

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.deviceManager = coordinator.deviceManager
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.historyStore = coordinator.historyStore
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroStageCard
                statsRow
                quickStartAndSandboxCard
            }
            .padding(28)
        }
        .onAppear {
            hotkeyInterceptor.refreshAccessibilityStatus()
            deviceManager.refreshDevices()
        }
    }

    // MARK: - 1. Pixel Robot Mascot Hero Stage

    private var heroStageCard: some View {
        PorcelainCard(
            background: OSTheme.cardSubtleBg,
            borderColor: OSTheme.cardBorder,
            padding: 22
        ) {
            HStack(alignment: .center, spacing: 24) {
                PixelRobotMascotView(style: .hero, animated: true)
                    .frame(width: 96, height: 96)

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Text("OpenScepter")
                            .font(.system(size: 22, weight: .bold))
                            .foregroundStyle(OSTheme.inkPrimary)

                        Text("v0.2")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    }

                    // Hardware connection status capsule
                    hardwareStatusPill

                    // One-click permission self-check row
                    HStack(spacing: 10) {
                        permissionPill(
                            title: "辅助功能",
                            granted: hotkeyInterceptor.accessibilityStatus == .granted
                        ) {
                            coordinator.requestAndOpenAccessibilitySettings()
                        }

                        permissionPill(
                            title: "麦克风",
                            granted: AudioCaptureService.authorizationStatus() == .authorized
                        ) {
                            Task {
                                _ = await AudioCaptureService.requestMicrophonePermission()
                            }
                        }

                        Button {
                            coordinator.retryStartInterceptor()
                            deviceManager.refreshDevices()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                                Text("刷新状态")
                                    .font(.system(size: 11.5, weight: .medium))
                            }
                            .foregroundStyle(OSTheme.inkSecondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.white, in: Capsule())
                            .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 0)
            }
        }
    }

    private var hardwareStatusPill: some View {
        let isWhisPromptConnected = deviceManager.activeDevice?.isWhisPrompt == true
        let activeName = deviceManager.activeDevice?.name ?? "未检测到麦克风"

        return HStack(spacing: 7) {
            Circle()
                .fill(isWhisPromptConnected ? OSTheme.statusGreenText : OSTheme.brandOrange)
                .frame(width: 7.5, height: 7.5)
            Text(
                isWhisPromptConnected
                    ? "WhisPrompt 接收器已连接 · 专属麦克风已锁定"
                    : "当前输入麦：\(activeName)（插入 WhisPrompt 后自动锁定）"
            )
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isWhisPromptConnected ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
            .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(isWhisPromptConnected ? OSTheme.statusGreenBg : OSTheme.brandOrangeSoftBg)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    isWhisPromptConnected ? OSTheme.statusGreenBorder : OSTheme.coralButtonBorder,
                    lineWidth: 1
                )
        )
    }

    @ViewBuilder
    private func permissionPill(title: String, granted: Bool, action: @escaping () -> Void) -> some View {
        Button {
            if !granted { action() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(granted ? OSTheme.statusGreenText : OSTheme.brandOrange)
                Text(granted ? "\(title)已就绪" : "授权\(title)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(granted ? OSTheme.inkPrimary : OSTheme.brandOrangeDeep)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(granted ? Color.white : OSTheme.coralButtonBg, in: Capsule())
            .overlay(
                Capsule().strokeBorder(
                    granted ? OSTheme.cardBorder : OSTheme.coralButtonBorder,
                    lineWidth: 1
                )
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2. Three Efficiency Stat Cards

    private var statsRow: some View {
        let todayChars = historyStore.todayDictationCharacters()
        let todayMouthpiece = historyStore.todayMouthpieceCount()
        let savedMinutes = historyStore.totalSavedMinutes

        return HStack(spacing: 14) {
            statCard(
                icon: "waveform",
                iconColor: OSTheme.brandOrange,
                title: "今日语音输入",
                value: "\(todayChars)",
                unit: "字"
            )
            statCard(
                icon: "sparkles",
                iconColor: OSTheme.auraPurple,
                title: "智能嘴替改写",
                value: "\(todayMouthpiece)",
                unit: "次"
            )
            statCard(
                icon: "clock.badge.checkmark",
                iconColor: OSTheme.statusGreenText,
                title: "累计节省时间",
                value: savedMinutes >= 10 ? String(format: "%.0f", savedMinutes) : String(format: "%.1f", savedMinutes),
                unit: "分钟"
            )
        }
    }

    private func statCard(
        icon: String,
        iconColor: Color,
        title: String,
        value: String,
        unit: String
    ) -> some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(iconColor)
                        .frame(width: 26, height: 26)
                        .background(iconColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)
                }

                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text(value)
                        .font(.system(size: 28, weight: .bold, design: .rounded))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text(unit)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(OSTheme.inkMuted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - 3. Warm Quick-Start & Built-in Practice Sandbox

    private var quickStartAndSandboxCard: some View {
        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)
        let swapped = configStore.config.swapHoldAndTapActions
        let holdLabel = swapped ? "智能嘴替" : "语音直输"
        let tapLabel = swapped ? "语音直输" : "智能嘴替"

        return PorcelainCard(
            background: OSTheme.warmHintBg,
            borderColor: OSTheme.coralButtonBorder.opacity(0.8),
            padding: 20
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("快速上手 · 内置演练沙盒")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)

                    Spacer()

                    Text("长按 \(keyName) \(holdLabel) · 单击 \(keyName) \(tapLabel)\(configStore.config.doubleTapAvoidanceEnabled ? " · 双击 ⌘A 自动避让" : "")")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                }

                Text("无需切出窗口：直接点进下方演练框，按下 \(keyName) 即可现场体验实时听写与智能嘴替改写。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(OSTheme.inkSecondary)

                TextEditor(text: $sandboxText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .scrollContentBackground(.hidden)
                    .padding(12)
                    .frame(minHeight: 112, maxHeight: 150)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.white)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                    )

                HStack {
                    Button("清空沙盒") {
                        sandboxText = ""
                    }
                    .buttonStyle(CoralPillButtonStyle())

                    Button("恢复示例句") {
                        sandboxText = "点击这里，直接按住 \(keyName) 试试语音直输；或者选中这句话后单击 \(keyName)，对智能嘴替说“改成更干练的英文”！"
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.inkSecondary)

                    Spacer()

                    Text("按 Esc 随时取消录音")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkMuted)
                }
            }
        }
    }
}
