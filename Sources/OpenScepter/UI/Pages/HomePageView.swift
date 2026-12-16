import AVFoundation
import OpenScepterCore
import SwiftUI

struct HomePageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var deviceManager: AudioDeviceManager
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var telemetryMonitor: DeviceTelemetryMonitor

    @State private var sandboxText: String = "点击这里，直接按住 F17 试试语音直输；或者选中这句话后单击 F17，对智能嘴替说“改成更干练的英文”！"

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.deviceManager = coordinator.deviceManager
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.historyStore = coordinator.historyStore
        self.telemetryMonitor = coordinator.telemetryMonitor
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                heroStageCard

                if !coordinator.allPermissionsReady || telemetryMonitor.hidOpenNeedsRestart || telemetryMonitor.isHIDPermissionDenied {
                    nativePermissionWizardCard
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }

                if telemetryMonitor.isOfficialClientRunning {
                    officialClientConflictBanner
                }

                hardwareTelemetryCard
                statsRow
                quickStartAndSandboxCard
            }
            .padding(28)
            .animation(.easeInOut(duration: 0.24), value: coordinator.allPermissionsReady)
        }
        .onAppear {
            coordinator.refreshAllPermissionStates(autoRecover: true)
            deviceManager.refreshDevices()
            telemetryMonitor.refreshAll()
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

                        Text("v0.4.1")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(OSTheme.brandOrangeSoftBg, in: Capsule())

                    }

                    // Hardware connection status capsule
                    hardwareStatusPill

                    // Live reactive permission status badges (Input Monitoring is required for 0x04 keys & 0x03 battery)
                    HStack(spacing: 8) {
                        permissionPill(
                            title: "麦克风",
                            granted: coordinator.isMicrophoneAuthorized
                        ) {
                            coordinator.requestMicrophoneAuthorization()
                        }

                        permissionPill(
                            title: "辅助功能",
                            granted: coordinator.isAccessibilityAuthorized
                        ) {
                            coordinator.requestAndOpenAccessibilitySettings()
                        }

                        let inputOK = coordinator.isInputMonitoringAuthorized && !telemetryMonitor.isHIDPermissionDenied && !telemetryMonitor.hidOpenNeedsRestart
                        permissionPill(
                            title: inputOK ? "输入监控" : "授权输入监控（实体按键与电量必需）",
                            granted: inputOK,
                            useRawLabelWhenDenied: true
                        ) {
                            if telemetryMonitor.hidOpenNeedsRestart {
                                coordinator.relaunchApp()
                            } else {
                                coordinator.requestInputMonitoringAuthorization()
                            }
                        }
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
    private func permissionPill(
        title: String,
        granted: Bool,
        useRawLabelWhenDenied: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            if !granted { action() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(granted ? OSTheme.statusGreenText : OSTheme.brandOrange)
                Text(granted ? "\(title)已就绪" : (useRawLabelWhenDenied ? title : "授权\(title)"))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(granted ? OSTheme.inkPrimary : OSTheme.brandOrangeDeep)
                    .lineLimit(1)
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

    // MARK: - 1.2 Native Permission Quick-Ready Wizard (auto-hides once all 3 permissions are ready)

    private var nativePermissionWizardCard: some View {
        PorcelainCard(
            background: OSTheme.warmHintBg,
            borderColor: OSTheme.coralButtonBorder,
            padding: 18
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.brandOrange)
                    Text("原生权限快速就绪向导")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text("授权后自动感知，无需重启")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    Spacer()
                }

                HStack(alignment: .top, spacing: 12) {
                    wizardStepBox(
                        step: "1",
                        title: "授权麦克风",
                        subtitle: "采集 WhisPrompt USB 16kHz 实时音频",
                        granted: coordinator.isMicrophoneAuthorized,
                        buttonTitle: "立即授权"
                    ) {
                        coordinator.requestMicrophoneAuthorization()
                    }

                    wizardStepBox(
                        step: "2",
                        title: "开启辅助功能",
                        subtitle: "拦截 F17 硬件按键与无损 ⌘V 上屏",
                        granted: coordinator.isAccessibilityAuthorized,
                        buttonTitle: "开启辅助功能",
                        extraFooter: {
                            AnyView(
                                Group {
                                    if !coordinator.isAccessibilityAuthorized {
                                        Button {
                                            coordinator.resetAndReauthorizeAccessibility()
                                        } label: {
                                            Text(coordinator.isResettingAccessibility ? "正在重置权限缓存…" : "已打开开关仍未生效？点此一键修复缓存")
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(OSTheme.brandOrangeDeep)
                                                .underline()
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(coordinator.isResettingAccessibility)
                                    }
                                }
                            )
                        }
                    ) {
                        coordinator.requestAndOpenAccessibilitySettings()
                    }

                    let inputReady = coordinator.isInputMonitoringAuthorized && !telemetryMonitor.isHIDPermissionDenied && !telemetryMonitor.hidOpenNeedsRestart
                    wizardStepBox(
                        step: "3",
                        title: "输入监控（必选）",
                        subtitle: telemetryMonitor.hidOpenNeedsRestart
                            ? "系统已授权，重启一次应用即可接管 0x04 实体按键与 0x03 电量"
                            : "实体按键（Report 0x04）与实时电量必需",
                        granted: inputReady,
                        buttonTitle: telemetryMonitor.hidOpenNeedsRestart
                            ? "立即重启 OpenScepter 生效输入监控"
                            : "开启输入监控"
                    ) {
                        if telemetryMonitor.hidOpenNeedsRestart {
                            coordinator.relaunchApp()
                        } else {
                            coordinator.requestInputMonitoringAuthorization()
                        }
                    }
                }
            }
        }
    }

    private func wizardStepBox(
        step: String,
        title: String,
        subtitle: String,
        granted: Bool,
        buttonTitle: String,
        extraFooter: (() -> AnyView)? = nil,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(step)
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .frame(width: 18, height: 18)
                    .background(granted ? OSTheme.statusGreenText : OSTheme.brandOrange, in: Circle())
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)
                Spacer()
                if granted {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(OSTheme.statusGreenText)
                }
            }

            Text(subtitle)
                .font(.system(size: 11))
                .foregroundStyle(OSTheme.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 2)

            if granted {
                Text("已就绪")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(OSTheme.statusGreenText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(OSTheme.statusGreenBg, in: Capsule())
            } else {
                Button(buttonTitle, action: action)
                    .buttonStyle(CoralPillButtonStyle())
            }

            if let extraFooter {
                extraFooter()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.white)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(granted ? OSTheme.statusGreenBorder : OSTheme.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - 1.5 Official Client Conflict Banner & Hardware Telemetry Card

    private var officialClientConflictBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(OSTheme.brandOrange)

            VStack(alignment: .leading, spacing: 2) {
                Text("检测到官方 WhisPrompt 正在后台运行")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                Text("官方客户端会同时占用 F17 按键与 HID 实时电量通道，建议退出后由 OpenScepter 完整接管。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(OSTheme.inkSecondary)
            }

            Spacer(minLength: 8)

            Button("退出官方客户端并完整接管") {
                telemetryMonitor.quitOfficialClient()
            }
            .buttonStyle(CoralPillButtonStyle())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(OSTheme.brandOrangeSoftBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1)
        )
    }

    private var hardwareTelemetryCard: some View {
        let snap = telemetryMonitor.telemetry

        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Image(systemName: "cpu")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OSTheme.brandOrange)
                        .frame(width: 26, height: 26)
                        .background(OSTheme.brandOrangeSoftBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Text("硬件遥测与固件状态")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)

                    if snap.isReceiverConnected {
                        Text("只读在线")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(OSTheme.statusGreenText)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(OSTheme.statusGreenBg, in: Capsule())
                            .overlay(Capsule().strokeBorder(OSTheme.statusGreenBorder, lineWidth: 0.8))
                    }

                    Spacer()

                    Button {
                        telemetryMonitor.refreshAll()
                        deviceManager.refreshDevices()
                    } label: {
                        HStack(spacing: 5) {
                            if telemetryMonitor.isRefreshing {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(OSTheme.brandOrange)
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            Text("刷新硬件信息")
                        }
                    }
                    .buttonStyle(CoralPillButtonStyle())
                }

                // Three crisp telemetry blocks
                HStack(alignment: .top, spacing: 12) {
                    telemetryBlock(
                        title: "手持端电量",
                        icon: batteryIconName(for: snap.battery),
                        iconColor: batteryIconColor(for: snap.battery)
                    ) {
                        if let battery = snap.battery {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text("\(battery.percent)%")
                                    .font(.system(size: 20, weight: .bold, design: .rounded))
                                    .foregroundStyle(OSTheme.inkPrimary)
                                if battery.isCharging {
                                    Text("充电中")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(OSTheme.statusGreenText)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(OSTheme.statusGreenBg, in: Capsule())
                                }
                            }
                            if let mv = battery.voltageMillivolts {
                                Text(String(format: "电池电压 %.2f V", Double(mv) / 1000.0))
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(OSTheme.inkMuted)
                            } else {
                                Text("HID 0xFF00 实时同步")
                                    .font(.system(size: 11))
                                    .foregroundStyle(OSTheme.inkMuted)
                            }
                        } else if telemetryMonitor.isOfficialClientRunning && !telemetryMonitor.isHIDTelemetryConnected {
                            Text("退出官方客户端后解锁实时电量")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(OSTheme.brandOrangeDeep)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if telemetryMonitor.isHIDPermissionDenied
                                    || (!telemetryMonitor.isHIDTelemetryConnected && (!coordinator.isInputMonitoringAuthorized || !coordinator.isAccessibilityAuthorized)) {
                            Text("待授权读取")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(OSTheme.brandOrangeDeep)
                            Button("开启权限读取电量") {
                                if !coordinator.isInputMonitoringAuthorized {
                                    coordinator.requestInputMonitoringAuthorization()
                                } else {
                                    coordinator.requestAndOpenAccessibilitySettings()
                                }
                            }
                            .buttonStyle(CoralPillButtonStyle())
                        } else if snap.isReceiverConnected && snap.isHandsetOnline == true {
                            Text("实时同步中…")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                            Text("按机身任意键或稍候同步电量")
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.inkMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if snap.isReceiverConnected && snap.isHandsetOnline == false {
                            Text("待机省电中")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                            Text("按下机身按键后同步实时电量")
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.inkMuted)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            Text("未检测到硬件")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(OSTheme.inkSecondary)
                            Text("请插入 WhisPrompt USB 接收器")
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.inkMuted)
                        }
                    }

                    telemetryBlock(
                        title: "接收器固件 & 序列号",
                        icon: "memorychip",
                        iconColor: OSTheme.brandOrange
                    ) {
                        if let fw = snap.receiverFirmwareDisplayVersion {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(fw)
                                    .font(.system(size: 17, weight: .bold, design: .rounded))
                                    .foregroundStyle(OSTheme.inkPrimary)
                                if let raw = snap.receiverFirmwareRaw {
                                    Text("(\(raw))")
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(OSTheme.inkMuted)
                                        .lineLimit(1)
                                }
                            }
                            Text(snap.receiverSerial ?? snap.receiverMAC?.uppercased() ?? "序列号读取中…")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OSTheme.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        } else {
                            Text("暂未读取到固件")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(OSTheme.inkSecondary)
                            Text("通过 CDC 只读串口查询")
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.inkMuted)
                        }
                    }

                    telemetryBlock(
                        title: "无线配对与信道",
                        icon: "antenna.radiowaves.left.and.right",
                        iconColor: snap.isHandsetOnline == true ? OSTheme.statusGreenText : OSTheme.inkSecondary
                    ) {
                        HStack(spacing: 6) {
                            let online = snap.isHandsetOnline == true
                            Text(snap.isReceiverConnected ? (online ? "在线" : "待机省电") : "未连接")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(online ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(
                                    (online ? OSTheme.statusGreenBg : OSTheme.brandOrangeSoftBg),
                                    in: Capsule()
                                )

                            if let ch = snap.wirelessChannel {
                                Text("CH \(ch)")
                                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(OSTheme.inkPrimary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2.5)
                                    .background(OSTheme.cardSubtleBg, in: Capsule())
                                    .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                            }
                        }

                        if let peer = snap.peerMAC, !peer.isEmpty {
                            Text(peer.uppercased())
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(OSTheme.inkSecondary)
                                .lineLimit(1)
                        } else {
                            Text(snap.isPaired == true ? "已配对手持端" : "等待配对信息")
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.inkMuted)
                        }
                    }
                }

                Text("仅通过只读协议读取实时电量与固件版本；如需加密 OTA 固件升级，请临时打开官方客户端完成后退出。")
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkMuted)
            }
        }
    }

    private func telemetryBlock<Content: View>(
        title: String,
        icon: String,
        iconColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OSTheme.cardSubtleBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
    }

    private func batteryIconName(for battery: BatteryTelemetry?) -> String {
        guard let battery else { return "battery.0percent" }
        if battery.isCharging { return "battery.100percent.bolt" }
        switch battery.percent {
        case 85...100: return "battery.100percent"
        case 60..<85: return "battery.75percent"
        case 35..<60: return "battery.50percent"
        case 15..<35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func batteryIconColor(for battery: BatteryTelemetry?) -> Color {
        guard let battery else { return OSTheme.inkMuted }
        if battery.isCharging || battery.percent >= 35 { return OSTheme.statusGreenText }
        if battery.percent >= 15 { return OSTheme.brandOrange }
        return .red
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
