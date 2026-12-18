import OpenScepterCore
import SwiftUI

struct MicrophoneMenu<Content: View>: View {
    let coordinator: AppCoordinator
    @ViewBuilder let label: () -> Content

    var body: some View {
        Menu {
            Button("自动优先（WhisPrompt / 系统默认）") { coordinator.selectMicrophone(uid: nil) }
            Divider()
            ForEach(coordinator.deviceManager.inputDevices) { device in
                Button {
                    coordinator.selectMicrophone(uid: device.uid)
                } label: {
                    if device.uid == coordinator.deviceManager.activeDevice?.uid {
                        Label(device.name, systemImage: "checkmark")
                    } else {
                        Text(device.name)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) { label() }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: false, vertical: true)
        .help("切换输入麦克风")
    }
}

private enum ShortcutAction: String, CaseIterable {
    case sessions = "大模型会话切换"
    case skills = "场景技能快捷预选"
    case windows = "应用窗口切换"

    func shortcut(in config: AppConfig) -> CustomKeyShortcut? {
        switch self {
        case .sessions: return config.effectiveAISessionSwitcherShortcut(isHardwareConnected: false)
        case .skills: return config.effectiveSkillQuickPickerShortcut(isHardwareConnected: false)
        case .windows: return config.windowSwitcherShortcut
        }
    }

    // Restoring an implicit default must not activate it on the hardware side.
    func set(_ value: CustomKeyShortcut?, clear: Bool = false, in config: inout AppConfig) {
        switch self {
        case .sessions:
            config.aiSessionSwitcherShortcut = value
            config.didClearDefaultAISwitcherShortcut = clear
        case .skills:
            config.skillQuickPickerShortcut = value
            config.didClearDefaultSkillPickerShortcut = clear
        case .windows:
            config.windowSwitcherShortcut = value
        }
    }
}

/// The home workbench and full binding console edit the same keyboard profile.
struct KeyboardWorkbench: View {
    @ObservedObject private var coordinator: AppCoordinator
    @ObservedObject private var store: ConfigStore
    @ObservedObject private var devices: AudioDeviceManager
    @ObservedObject private var recorder: HotkeyInterceptor
    @State private var recording: ShortcutAction?
    @State private var conflict: String?
    private let showStage: (() -> Void)?
    private var expanded: Bool { showStage != nil }

    init(coordinator: AppCoordinator, showStage: (() -> Void)? = nil) {
        self.coordinator = coordinator
        store = coordinator.configStore
        devices = coordinator.deviceManager
        recorder = coordinator.hotkeyInterceptor
        self.showStage = showStage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: expanded ? 18 : 14) {
            HStack {
                Label(expanded ? "键盘快捷键 & 输入麦克风控制台" : "键盘快捷键 & 输入麦克风工作台",
                      systemImage: "keyboard")
                    .font(.system(size: expanded ? 19 : 16, weight: .bold))
                Spacer()
                if let showStage {
                    Button(coordinator.isWhisPromptHardwareConnected ? "切回 USB 硬件模式" : "查看手持硬件 3D 舞台",
                           action: showStage)
                        .buttonStyle(CoralPillButtonStyle())
                }
            }
            section { microphone }
            if !expanded { Divider() }
            section { trigger }
            if !expanded { Divider() }
            VStack(alignment: .leading, spacing: 10) {
                Label("全局效率组合键", systemImage: "bolt.fill")
                    .font(.system(size: 13, weight: .semibold))
                HStack(spacing: 10) {
                    ForEach(ShortcutAction.allCases, id: \.self) { action in
                        shortcutCard(action)
                    }
                }
                if let conflict { Text(conflict).font(.caption).foregroundStyle(OSTheme.brandOrangeDeep) }
            }
        }
        .foregroundStyle(OSTheme.inkPrimary)
        .padding(expanded ? 0 : 20)
        .background(expanded ? Color.clear : .white, in: RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius))
        .onChange(of: recorder.isRecordingShortcut) { _, active in if !active { recording = nil } }
        .onDisappear {
            coordinator.micPreview.stop()
            recorder.cancelKeyRecording()
        }
    }

    @ViewBuilder private func section<Content: View>(@ViewBuilder content: @escaping () -> Content) -> some View {
        if expanded { PorcelainCard(content: content) }
        else { content() }
    }

    private var microphone: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Label("输入麦克风", systemImage: "mic.fill").font(.system(size: 13, weight: .semibold))
                MicrophoneMenu(coordinator: coordinator) {
                    Text(devices.activeDevice?.name ?? "未检测到输入设备").lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: 10))
                }
                .font(.system(size: 12.5, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(OSTheme.windowBg, in: Capsule())
                Spacer(minLength: 0)
                Button { devices.refreshDevices() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary)
            }
            if expanded {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 10)], spacing: 8) {
                    deviceCard(nil)
                    ForEach(devices.inputDevices) { device in deviceCard(device) }
                }
            }
            PreviewMeter(preview: coordinator.micPreview, available: devices.activeDevice != nil,
                         toggle: coordinator.toggleMicPreview)
        }
    }

    private func deviceCard(_ device: AudioInputDevice?) -> some View {
        let selected = device?.uid == coordinator.selectedMicrophoneUID
        let active = device != nil && device?.uid == devices.activeDevice?.uid
        let name = device?.name ?? "自动优先"
        let symbol = device == nil ? "arrow.triangle.swap" :
            (name.localizedCaseInsensitiveContains("AirPods") ? "airpodspro" : "mic.fill")
        return Button { coordinator.selectMicrophone(uid: device?.uid) } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).foregroundStyle(selected ? OSTheme.brandOrange : OSTheme.inkSecondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Text(device == nil ? "接收器 / 系统默认" :
                            (active ? "当前输入" : (device?.isDefault == true ? "系统默认" : "可用")))
                        .font(.system(size: 10.5)).foregroundStyle(active ? OSTheme.statusGreenText : OSTheme.inkSecondary)
                }
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(OSTheme.brandOrange) }
            }
            .padding(11)
            .background(selected ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? OSTheme.coralButtonBorder : OSTheme.cardBorder))
        }.buttonStyle(.plain).help(name)
    }

    private var trigger: some View {
        let code = coordinator.effectiveTriggerKeyCode
        let input = store.config.keyboardInput
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 15) {
                if expanded {
                    Text(KeyCodeNames.keycapLabel(for: code))
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.48)
                        .frame(width: 88, height: 52)
                        .background {
                            RoundedRectangle(cornerRadius: 12).fill(OSTheme.keycapBorder).offset(y: 3)
                            RoundedRectangle(cornerRadius: 12).fill(.white)
                        }
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(OSTheme.keycapBorder))
                }
                VStack(alignment: .leading, spacing: 5) {
                    Label("语音输入 & 智能嘴替主触发键", systemImage: "waveform")
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(coordinator.triggerLabel) · " + (input.swapHoldAndTapActions
                         ? "长按智能嘴替，单击语音直输" : "长按语音直输，单击智能嘴替"))
                        .font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary)
                }
                Spacer()
                Toggle("长按 / 单击互换", isOn: Binding(
                    get: { store.config.keyboardInput.swapHoldAndTapActions },
                    set: { store.config.keyboardInput.swapHoldAndTapActions = $0; coordinator.saveConfiguration() }
                )).toggleStyle(.switch).controlSize(.small).tint(OSTheme.brandOrange)
            }
            HStack(spacing: 7) {
                ForEach([KeyCodeNames.rightOption, KeyCodeNames.rightCommand, KeyCodeNames.f5, KeyCodeNames.f6], id: \.self) { preset in
                    Button { saveTrigger(preset) } label: {
                        Text(KeyCodeNames.name(for: preset))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(code == preset ? Color.white : OSTheme.inkSecondary)
                            .padding(.horizontal, 13).padding(.vertical, 7)
                            .background(code == preset ? OSTheme.inkPrimary : OSTheme.windowBg, in: Capsule())
                    }.buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                Button(recorder.isRecordingHotkey ? "按键或 Esc 取消" : "录制任意键…") {
                    if recorder.isRecordingHotkey { recorder.cancelKeyRecording() }
                    else { recorder.beginKeyRecording(completion: saveTrigger) }
                }.buttonStyle(CoralPillButtonStyle())
            }
            if expanded {
                HStack(spacing: 12) {
                    Text("长按判定").font(.system(size: 12, weight: .medium))
                    Slider(value: Binding(
                        get: { Double(store.config.keyboardInput.holdThresholdMs) },
                        set: { store.config.keyboardInput.holdThresholdMs = Int($0); coordinator.applyConfiguration() }
                    ), in: 150...400, step: 10) { editing in
                        if !editing { coordinator.saveConfiguration() }
                    }.tint(OSTheme.brandOrange)
                    Text("\(input.holdThresholdMs) ms").monospacedDigit().foregroundStyle(OSTheme.brandOrangeDeep)
                }
            }
        }
    }

    private func saveTrigger(_ code: UInt16) {
        recorder.cancelKeyRecording()
        store.config.keyboardTriggerKeyCode = code
        coordinator.saveConfiguration()
    }

    private func shortcutCard(_ action: ShortcutAction) -> some View {
        let shortcut = action.shortcut(in: store.config)
        let active = recording == action && recorder.isRecordingShortcut
        return VStack(alignment: .leading, spacing: 10) {
            Text(action.rawValue).font(.system(size: 12.5, weight: .semibold))
            HStack(spacing: 4) {
                if active {
                    Text("请按组合键，Esc 取消").foregroundStyle(OSTheme.brandOrangeDeep)
                } else if let shortcut {
                    ForEach(Array(shortcut.keycapBadges.enumerated()), id: \.offset) { _, key in KeycapBadge(key) }
                } else {
                    Text("未设置").foregroundStyle(OSTheme.inkSecondary)
                }
            }.frame(height: 24)
            HStack(spacing: 12) {
                Button(active ? "取消" : "录制…") {
                    conflict = nil
                    if active { recorder.cancelShortcutRecording(); return }
                    recording = action
                    recorder.beginShortcutRecording { save(action, $0) }
                }.foregroundStyle(OSTheme.brandOrangeDeep)
                Button(action == .windows ? "设为 ⌥ W" : "恢复默认") {
                    save(action, action == .windows ? .optionW : nil)
                }
                Button("清除") { save(action, nil, clear: true) }.disabled(shortcut == nil)
            }
            .buttonStyle(.plain).foregroundStyle(OSTheme.inkSecondary)
        }
        .font(.system(size: 11.5, weight: .medium))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(expanded ? 16 : 12)
        .background(expanded ? Color.white : OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(active ? OSTheme.brandOrange : OSTheme.cardBorder))
    }

    private func save(_ action: ShortcutAction, _ value: CustomKeyShortcut?, clear: Bool = false) {
        recorder.cancelKeyRecording()
        var updated = store.config
        action.set(value, clear: clear, in: &updated)
        if let shortcut = action.shortcut(in: updated),
           let other = ShortcutAction.allCases.first(where: { $0 != action && $0.shortcut(in: updated) == shortcut }) {
            conflict = "\(shortcut.displayString) 已用于「\(other.rawValue)」，请换一个组合键。"
            return
        }
        conflict = nil
        store.config = updated
        coordinator.saveConfiguration()
    }
}

private struct PreviewMeter: View {
    @ObservedObject var preview: MicrophoneLevelPreviewer
    let available: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 12) {
                Button(preview.isRunning ? "停止试音" : "实时试音", action: toggle)
                    .buttonStyle(BrandOrangePillButtonStyle()).disabled(!available)
                HStack(spacing: 3) {
                    ForEach(0..<40, id: \.self) { index in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Float(index) < preview.level * 40
                                  ? (index > 31 ? OSTheme.brandOrange : OSTheme.statusGreenText)
                                  : OSTheme.swatchDockBg)
                    }
                }
                .frame(height: 16)
                .accessibilityElement().accessibilityLabel("麦克风电平")
                .accessibilityValue("\(Int(preview.level * 100))%")
                Text("15 秒自动停止").font(.system(size: 11)).foregroundStyle(OSTheme.inkSecondary)
            }
            if let error = preview.errorMessage { Text(error).font(.caption).foregroundStyle(OSTheme.brandOrangeDeep) }
        }
    }
}
