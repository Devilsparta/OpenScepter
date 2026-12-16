import OpenScepterCore
import SwiftUI

struct KeyBindingPageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor

    @State private var swapRotation: Double = 0
    @State private var pulseActive: Bool = false

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeaderView(
                    title: "按键绑定",
                    subtitle: "可视化配置 WhisPrompt 硬件按键、长按/单击功能分配与双击 ⌘A 避让窗口"
                )

                HStack(alignment: .top, spacing: 18) {
                    hardwareDiagramCard
                        .frame(width: 248)

                    VStack(spacing: 16) {
                        dualActionComboCard
                        triggerRecorderAndThresholdsCard
                    }
                }
            }
            .padding(28)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.5).repeatForever(autoreverses: true)) {
                pulseActive = true
            }
        }
    }

    // MARK: - Left: WhisPrompt Remote Vector Diagram

    private var hardwareDiagramCard: some View {
        PorcelainCard(background: OSTheme.cardSubtleBg, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(spacing: 14) {
                HStack {
                    Text("硬件交互示意")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Text("点击锚点速设")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkMuted)
                }

                ZStack {
                    // Remote body chassis
                    RoundedRectangle(cornerRadius: 42, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.white, Color(hex: 0xF5F6F8)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 112, height: 266)
                        .overlay(
                            RoundedRectangle(cornerRadius: 42, style: .continuous)
                                .strokeBorder(Color(hex: 0xE2E5EA), lineWidth: 1.4)
                        )
                        .shadow(color: Color.black.opacity(0.06), radius: 14, y: 8)

                    // Top mic grille dots
                    HStack(spacing: 5) {
                        ForEach(0..<3, id: \.self) { _ in
                            Circle()
                                .fill(Color(hex: 0xD1D5DB))
                                .frame(width: 3.5, height: 3.5)
                        }
                    }
                    .offset(y: -112)

                    // Primary Key A (F17) circular tactile pad
                    Circle()
                        .fill(
                            configStore.config.triggerKeyCode == 64
                                ? OSTheme.brandOrangeSoftBg
                                : Color(hex: 0xF3F4F6)
                        )
                        .frame(width: 52, height: 52)
                        .overlay(
                            Circle().strokeBorder(
                                configStore.config.triggerKeyCode == 64
                                    ? OSTheme.brandOrange
                                    : Color(hex: 0xD9DDE3),
                                lineWidth: 1.5
                            )
                        )
                        .overlay(
                            Image(systemName: "mic.fill")
                                .font(.system(size: 16))
                                .foregroundStyle(
                                    configStore.config.triggerKeyCode == 64
                                        ? OSTheme.brandOrange
                                        : OSTheme.inkSecondary
                                )
                        )
                        .offset(y: -58)

                    // Scroll Wheel (F20) pill
                    Capsule()
                        .fill(
                            configStore.config.triggerKeyCode == 90
                                ? OSTheme.brandOrangeSoftBg
                                : Color(hex: 0xECEEF2)
                        )
                        .frame(width: 18, height: 42)
                        .overlay(
                            Capsule().strokeBorder(
                                configStore.config.triggerKeyCode == 90
                                    ? OSTheme.brandOrange
                                    : Color(hex: 0xD1D5DB),
                                lineWidth: 1.2
                            )
                        )
                        .offset(y: 6)

                    // Key B (F18)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            configStore.config.triggerKeyCode == 79
                                ? OSTheme.brandOrangeSoftBg
                                : Color(hex: 0xF3F4F6)
                        )
                        .frame(width: 30, height: 22)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    configStore.config.triggerKeyCode == 79
                                        ? OSTheme.brandOrange
                                        : Color(hex: 0xD9DDE3),
                                    lineWidth: 1.2
                                )
                        )
                        .offset(x: -20, y: 64)

                    // Key C (F19)
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            configStore.config.triggerKeyCode == 80
                                ? OSTheme.brandOrangeSoftBg
                                : Color(hex: 0xF3F4F6)
                        )
                        .frame(width: 30, height: 22)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(
                                    configStore.config.triggerKeyCode == 80
                                        ? OSTheme.brandOrange
                                        : Color(hex: 0xD9DDE3),
                                    lineWidth: 1.2
                                )
                        )
                        .offset(x: 20, y: 64)

                    // Four Pulsing Anchor Hotspots
                    hotspotAnchor(label: "按键 A", code: 64, keyTitle: "F17")
                        .offset(x: 52, y: -62)

                    hotspotAnchor(label: "滚轮", code: 90, keyTitle: "F20")
                        .offset(x: -54, y: 6)

                    hotspotAnchor(label: "按键 B", code: 79, keyTitle: "F18")
                        .offset(x: -52, y: 66)

                    hotspotAnchor(label: "按键 C", code: 80, keyTitle: "F19")
                        .offset(x: 52, y: 66)
                }
                .frame(width: 212, height: 288)

                Text("当前绑定主触发键：\(KeyCodeNames.name(for: configStore.config.triggerKeyCode))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(OSTheme.brandOrangeSoftBg, in: Capsule())
            }
        }
    }

    private func hotspotAnchor(label: String, code: UInt16, keyTitle: String) -> some View {
        let isSelected = configStore.config.triggerKeyCode == code
        return Button {
            configStore.config.triggerKeyCode = code
            coordinator.saveConfiguration()
        } label: {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .fill(OSTheme.brandOrange.opacity(isSelected ? 0.28 : 0.14))
                        .frame(width: pulseActive && isSelected ? 22 : 14, height: pulseActive && isSelected ? 22 : 14)
                    Circle()
                        .fill(isSelected ? OSTheme.brandOrange : OSTheme.brandOrange.opacity(0.65))
                        .frame(width: 8, height: 8)
                }
                .frame(width: 22, height: 22)

                Text("\(label) (\(keyTitle))")
                    .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.95), in: Capsule())
                    .overlay(
                        Capsule().strokeBorder(
                            isSelected ? OSTheme.brandOrange : OSTheme.cardBorder,
                            lineWidth: 1
                        )
                    )
            }
        }
        .buttonStyle(.plain)
    }

    // MARK: - Right Top: Official Dual-Action Combo Card with 180° Swap Button

    private var dualActionComboCard: some View {
        let swapped = configStore.config.swapHoldAndTapActions
        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)

        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("「语音输入 + 智能嘴替」双动作组合")
                        .font(.system(size: 14.5, weight: .semibold))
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
                    VStack(spacing: 10) {
                        actionSlotRow(
                            gestureBadge: "长按 \(keyName)",
                            title: swapped ? "智能嘴替（按住说指令）" : "语音输入（按住直输）",
                            detail: swapped
                                ? "按住满阈值后捕获当前选区，松开立即由 DeepSeek-Flash 改写上屏"
                                : "按住说话，顶部胶囊实时流式出字，松开自动粘贴到焦点输入框",
                            icon: swapped ? "sparkles" : "mic.fill",
                            tint: swapped ? OSTheme.auraPurple : OSTheme.brandOrange
                        )

                        actionSlotRow(
                            gestureBadge: "单击 \(keyName)",
                            title: swapped ? "语音输入（免按住模式）" : "智能嘴替（编辑 / 生成）",
                            detail: swapped
                                ? "单击开始持续语音直输，说完再次单击 \(keyName) 上屏，Esc 取消"
                                : "单击提取选区/原文后说出修改指令，再按一次 \(keyName) 完成改写",
                            icon: swapped ? "mic.fill" : "sparkles",
                            tint: swapped ? OSTheme.brandOrange : OSTheme.auraPurple
                        )
                    }

                    // 180° rotating swap button centered between the two action slots
                    Button {
                        withAnimation(.spring(response: 0.38, dampingFraction: 0.72)) {
                            swapRotation += 180
                            configStore.config.swapHoldAndTapActions.toggle()
                        }
                        coordinator.saveConfiguration()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .rotationEffect(.degrees(swapRotation))
                            .frame(width: 34, height: 34)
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
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
                .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(gestureBadge)
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                }
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OSTheme.cardSubtleBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
    }

    // MARK: - Right Bottom: Custom Key Recorder & Thresholds

    private var triggerRecorderAndThresholdsCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 14) {
                Text("自定义触发键与防误触调优")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)

                // Key recorder row
                HStack(spacing: 10) {
                    Text("自定义触发键")
                        .font(.system(size: 13))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 96, alignment: .leading)

                    Text(
                        hotkeyInterceptor.isRecordingHotkey
                            ? "请按下目标按键（Esc 取消）…"
                            : "\(KeyCodeNames.name(for: configStore.config.triggerKeyCode))  (keyCode \(configStore.config.triggerKeyCode))"
                    )
                    .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(hotkeyInterceptor.isRecordingHotkey ? OSTheme.brandOrangeDeep : OSTheme.inkPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(hotkeyInterceptor.isRecordingHotkey ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(hotkeyInterceptor.isRecordingHotkey ? OSTheme.brandOrange : OSTheme.cardBorder, lineWidth: 1)
                    )

                    Spacer()

                    Button(hotkeyInterceptor.isRecordingHotkey ? "取消" : "录制改键") {
                        if hotkeyInterceptor.isRecordingHotkey {
                            hotkeyInterceptor.cancelKeyRecording()
                        } else {
                            hotkeyInterceptor.beginKeyRecording { newCode in
                                configStore.config.triggerKeyCode = newCode
                                coordinator.saveConfiguration()
                            }
                        }
                    }
                    .buttonStyle(CoralPillButtonStyle())

                    Button("恢复 F17") {
                        configStore.config.triggerKeyCode = KeyCodeNames.f17
                        coordinator.saveConfiguration()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(OSTheme.inkSecondary)
                }

                Divider().overlay(OSTheme.cardBorder)

                // Hold threshold slider (150ms ~ 400ms, default 240ms)
                HStack(spacing: 12) {
                    Text("长按判定阈值")
                        .font(.system(size: 13))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .frame(width: 96, alignment: .leading)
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
                        .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(OSTheme.inkPrimary)
                        .frame(width: 56, alignment: .trailing)
                }

                Divider().overlay(OSTheme.cardBorder)

                // Double-tap ⌘A avoidance switch + window indicator
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(isOn: $configStore.config.doubleTapAvoidanceEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("双击 ⌘A 全选避让窗口（\(configStore.config.doubleTapAvoidanceMs)ms）")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(OSTheme.inkPrimary)
                            Text("硬件双击发出 ⌘A 全选时静默取消单击录音，防止误触发智能嘴替")
                                .font(.system(size: 11.5))
                                .foregroundStyle(OSTheme.inkSecondary)
                        }
                    }
                    .toggleStyle(.switch)
                    .tint(OSTheme.brandOrange)
                    .onChange(of: configStore.config.doubleTapAvoidanceEnabled) { _, _ in
                        coordinator.saveConfiguration()
                    }

                    if configStore.config.doubleTapAvoidanceEnabled {
                        HStack(spacing: 12) {
                            Text("避让时长")
                                .font(.system(size: 12))
                                .foregroundStyle(OSTheme.inkMuted)
                                .frame(width: 96, alignment: .leading)
                            Slider(
                                value: Binding(
                                    get: { Double(configStore.config.doubleTapAvoidanceMs) },
                                    set: {
                                        configStore.config.doubleTapAvoidanceMs = Int($0)
                                        coordinator.saveConfiguration()
                                    }
                                ),
                                in: 100...320,
                                step: 10
                            )
                            .tint(OSTheme.brandOrange)
                            Text("\(configStore.config.doubleTapAvoidanceMs) ms")
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(OSTheme.inkSecondary)
                                .frame(width: 56, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}
