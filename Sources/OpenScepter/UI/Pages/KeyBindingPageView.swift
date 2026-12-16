import OpenScepterCore
import SwiftUI

struct KeyBindingPageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor
    @ObservedObject var telemetryMonitor: DeviceTelemetryMonitor

    @State private var selectedControl: ScepterControlID = .keyA
    @State private var swapRotation: Double = 0
    @State private var simulatedPressToken: UUID?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.telemetryMonitor = coordinator.telemetryMonitor
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeaderView(
                    title: "按键绑定",
                    subtitle: "3D 可旋转机身交互舞台 · 自由分配长按/单击功能与双击 ⌘A 避让窗口"
                )

                HStack(alignment: .top, spacing: 18) {
                    // Left: 60fps SceneKit 3D PBR Interactive Scepter Stage
                    Scepter3DStageView(
                        selectedControl: $selectedControl,
                        activeTriggerKeyCode: configStore.config.triggerKeyCode,
                        hardwarePulse: coordinator.lastHardwareKeyPulse,
                        lastGestureEvent: telemetryMonitor.lastGestureEvent,
                        lastGestureToken: telemetryMonitor.lastGestureToken,
                        simulatedPressToken: simulatedPressToken,
                        onBindKeyCode: { newCode in
                            configStore.config.triggerKeyCode = newCode
                            coordinator.saveConfiguration()
                        }
                    )

                    // Right: Selected 3D Control Inspector + Dual-Action Combo + Thresholds
                    VStack(spacing: 14) {
                        selectedControlBannerCard
                        dualActionComboCard
                        triggerRecorderAndThresholdsCard
                    }
                }
            }
            .padding(28)
        }
        .onAppear {
            if let matched = ScepterControlID.from(keyCode: configStore.config.triggerKeyCode) {
                selectedControl = matched
            }
        }
    }

    // MARK: - Selected 3D Control Banner & Simulate Press Preview

    private var selectedControlBannerCard: some View {
        let isCurrentTrigger = selectedControl.keyCode == configStore.config.triggerKeyCode

        return PorcelainCard(background: OSTheme.warmHintBg, borderColor: OSTheme.coralButtonBorder.opacity(0.75), padding: 14) {
            HStack(spacing: 12) {
                Image(systemName: selectedControl == .touch ? "hand.tap.fill" : "button.programmable")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(OSTheme.brandOrange)
                    .frame(width: 34, height: 34)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("当前聚焦：\(selectedControl.label) (\(selectedControl.keyBadge))")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(OSTheme.inkPrimary)

                        if isCurrentTrigger {
                            Text("当前触发键")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(OSTheme.brandOrange, in: Capsule())
                        }
                    }

                    Text(
                        selectedControl == .touch
                            ? "正面电容触控区域（用于原生指针/滑动交互）"
                            : "按下真实硬件按键或点击右侧按钮即可预览 3D 按键物理回弹与光波反馈"
                    )
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
                }

                Spacer()

                Button {
                    simulatedPressToken = UUID()
                } label: {
                    Label("模拟按压", systemImage: "hand.point.up.left.fill")
                }
                .buttonStyle(CoralPillButtonStyle())
            }
        }
    }

    // MARK: - Dual-Action Combo Card with 180° Swap Button

    private var dualActionComboCard: some View {
        let swapped = configStore.config.swapHoldAndTapActions
        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)

        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("「语音输入 + 智能嘴替」双动作组合")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Toggle("启用全局拦截", isOn: $configStore.config.isEnabled)
                        .toggleStyle(.switch)
                        .tint(OSTheme.brandOrange)
                        .controlSize(.small)
                        .onChange(of: configStore.config.isEnabled) { _, _ in
                            coordinator.saveConfiguration()
                        }
                }

                ZStack {
                    VStack(spacing: 9) {
                        actionSlotRow(
                            gestureBadge: "长按 \(keyName)",
                            title: swapped ? "智能嘴替（按住说指令）" : "语音输入（按住直输）",
                            detail: swapped
                                ? "按住满阈值捕获选区，松开立即由 DeepSeek-Flash 改写上屏"
                                : "按住说话，顶部胶囊实时流式出字，松开自动粘贴到输入框",
                            icon: swapped ? "sparkles" : "mic.fill",
                            tint: swapped ? OSTheme.auraPurple : OSTheme.brandOrange
                        )

                        actionSlotRow(
                            gestureBadge: "单击 \(keyName)",
                            title: swapped ? "语音输入（免按住模式）" : "智能嘴替（编辑 / 生成）",
                            detail: swapped
                                ? "单击开始持续语音直输，说完再按一次 \(keyName) 上屏，Esc 取消"
                                : "单击提取选区/原文后说出修改指令，再按一次 \(keyName) 完成改写",
                            icon: swapped ? "mic.fill" : "sparkles",
                            tint: swapped ? OSTheme.brandOrange : OSTheme.auraPurple
                        )
                    }

                    Button {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                            swapRotation += 180
                            configStore.config.swapHoldAndTapActions.toggle()
                        }
                        coordinator.saveConfiguration()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .rotationEffect(.degrees(swapRotation))
                            .frame(width: 32, height: 32)
                            .background(Color.white, in: Circle())
                            .overlay(Circle().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1.2))
                            .shadow(color: OSTheme.brandOrange.opacity(0.16), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .help("一键互换长按与单击功能")
                }
            }
        }
    }

    private func actionSlotRow(
        gestureBadge: String,
        title: String,
        detail: String,
        icon: String,
        tint: Color
    ) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 7) {
                    Text(gestureBadge)
                        .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                }
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(OSTheme.cardSubtleBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - Custom Key Recorder & Thresholds

    private var triggerRecorderAndThresholdsCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 16) {
            VStack(alignment: .leading, spacing: 12) {
                Text("自定义触发键与防误触调优")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)

                HStack(spacing: 8) {
                    Text("触发键")
                        .font(.system(size: 12.5))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 78, alignment: .leading)

                    Text(
                        hotkeyInterceptor.isRecordingHotkey
                            ? "请按下目标按键（Esc 取消）…"
                            : "\(KeyCodeNames.name(for: configStore.config.triggerKeyCode)) (\(configStore.config.triggerKeyCode))"
                    )
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(hotkeyInterceptor.isRecordingHotkey ? OSTheme.brandOrangeDeep : OSTheme.inkPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(hotkeyInterceptor.isRecordingHotkey ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(hotkeyInterceptor.isRecordingHotkey ? OSTheme.brandOrange : OSTheme.cardBorder, lineWidth: 1)
                    )

                    Spacer()

                    Button(hotkeyInterceptor.isRecordingHotkey ? "取消" : "录制改键") {
                        if hotkeyInterceptor.isRecordingHotkey {
                            hotkeyInterceptor.cancelKeyRecording()
                        } else {
                            hotkeyInterceptor.beginKeyRecording { newCode in
                                configStore.config.triggerKeyCode = newCode
                                if let ctrl = ScepterControlID.from(keyCode: newCode) {
                                    selectedControl = ctrl
                                }
                                coordinator.saveConfiguration()
                            }
                        }
                    }
                    .buttonStyle(CoralPillButtonStyle())

                    Button("恢复 F17") {
                        configStore.config.triggerKeyCode = KeyCodeNames.f17
                        selectedControl = .keyA
                        coordinator.saveConfiguration()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5))
                    .foregroundStyle(OSTheme.inkSecondary)
                }

                Divider().overlay(OSTheme.cardBorder)

                HStack(spacing: 10) {
                    Text("长按阈值")
                        .font(.system(size: 12.5))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 78, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(min(400, max(150, configStore.config.holdThresholdMs))) },
                            set: {
                                configStore.config.holdThresholdMs = Int($0)
                                coordinator.saveConfiguration()
                            }
                        ),
                        in: 150...400,
                        step: 10
                    )
                    .tint(OSTheme.brandOrange)
                    Text("\(configStore.config.holdThresholdMs) ms")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .foregroundStyle(OSTheme.inkPrimary)
                        .frame(width: 52, alignment: .trailing)
                }

                Divider().overlay(OSTheme.cardBorder)

                Toggle(isOn: $configStore.config.doubleTapAvoidanceEnabled) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("双击 ⌘A 全选支持与避让（\(configStore.config.doubleTapAvoidanceMs)ms）")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("按键 A 双击自动发送 ⌘A 全选，并在键盘模式中静默避让误触")
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                }
                .toggleStyle(.switch)
                .tint(OSTheme.brandOrange)
                .onChange(of: configStore.config.doubleTapAvoidanceEnabled) { _, _ in
                    coordinator.saveConfiguration()
                }

                Divider().overlay(OSTheme.cardBorder)

                Toggle(isOn: $configStore.config.enableCompanionButtons) {
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("启用机身副键快捷动作：按键 B 回车 / 按键 C 退格与撤销")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("按键 B 单击回车、双击 Option+回车；按键 C 单击退格、双击 ⌘Z 撤销")
                            .font(.system(size: 11))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                }
                .toggleStyle(.switch)
                .tint(OSTheme.brandOrange)
                .onChange(of: configStore.config.enableCompanionButtons) { _, _ in
                    coordinator.saveConfiguration()
                }
            }
        }
    }
}
