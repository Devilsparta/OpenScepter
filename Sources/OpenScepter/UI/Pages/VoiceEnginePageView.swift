import OpenScepterCore
import SwiftUI

struct VoiceEnginePageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var deviceManager: AudioDeviceManager

    @State private var selectedResourcePreset: VolcengineResourcePreset = .seedASR
    @State private var isTestingASR = false
    @State private var asrTestSuccess: Bool?
    @State private var asrTestMessage: String?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.deviceManager = coordinator.deviceManager
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                PageHeaderView(
                    title: "语音引擎",
                    subtitle: "切换豆包流式大模型 2.0 或 macOS 原生离线识别，管理专属麦克风与鉴权配置"
                )

                // Top dual large mode selection cards
                HStack(spacing: 16) {
                    asrModeCard(
                        provider: .volcengine,
                        title: "火山引擎 · 豆包流式大模型 2.0",
                        subtitle: "双向流式 WebSocket · 松手即出字 · 高精度标点与热词",
                        icon: "waveform.path.ecg",
                        recommended: true
                    )
                    asrModeCard(
                        provider: .appleNative,
                        title: "macOS 原生离线语音",
                        subtitle: "系统内置 SFSpeechRecognizer · 免 Key 零成本兜底",
                        icon: "apple.logo",
                        recommended: false
                    )
                }

                // Microphone selector card
                microphoneCard

                // Provider-specific settings card
                if configStore.config.asrProvider == .volcengine {
                    volcengineConfigCard
                } else {
                    appleNativeConfigCard
                }
            }
            .padding(28)
        }
        .onAppear {
            syncPresetSelection()
            deviceManager.refreshDevices()
        }
    }

    // MARK: - Dual Mode Selection Cards

    private func asrModeCard(
        provider: ASRProviderType,
        title: String,
        subtitle: String,
        icon: String,
        recommended: Bool
    ) -> some View {
        let isSelected = configStore.config.asrProvider == provider

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                configStore.config.asrProvider = provider
                configStore.config.preferAppleNativeASR = (provider == .appleNative)
            }
            coordinator.saveConfiguration()
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top) {
                    Image(systemName: icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(isSelected ? OSTheme.brandOrange : OSTheme.inkSecondary)
                        .frame(width: 38, height: 38)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? Color.white : OSTheme.cardSubtleBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? OSTheme.coralButtonBorder : OSTheme.cardBorder, lineWidth: 1)
                        )

                    Spacer()

                    if recommended {
                        Text("推荐")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(OSTheme.brandOrange, in: Capsule())
                    } else if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(OSTheme.brandOrange)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 126, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius, style: .continuous)
                    .fill(isSelected ? OSTheme.brandOrangeSoftBg : Color.white)
            )
            .overlay(
                RoundedRectangle(cornerRadius: OSTheme.cardCornerRadius, style: .continuous)
                    .strokeBorder(
                        isSelected ? OSTheme.brandOrange : OSTheme.cardBorder,
                        lineWidth: isSelected ? 1.5 : 1
                    )
            )
            .shadow(
                color: isSelected ? OSTheme.brandOrangeDeep.opacity(0.10) : Color.black.opacity(0.02),
                radius: isSelected ? 24 : 8,
                y: isSelected ? 8 : 2
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Microphone Lock Card

    private var microphoneCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("输入麦克风锁定（16kHz Int16 Mono PCM）", systemImage: "mic.badge.plus")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Button("刷新设备") {
                        deviceManager.refreshDevices()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                }

                HStack(spacing: 12) {
                    Picker("", selection: Binding(
                        get: { configStore.config.selectedMicrophoneUID ?? "" },
                        set: { newVal in
                            configStore.config.selectedMicrophoneUID = newVal.isEmpty ? nil : newVal
                            coordinator.saveConfiguration()
                        }
                    )) {
                        Text("自动优先 WhisPrompt USB 麦克风（热插拔自动切换系统默认）").tag("")
                        ForEach(deviceManager.inputDevices) { device in
                            Text("\(device.name)\(device.isWhisPrompt ? " ★" : (device.isDefault ? " (系统默认)" : ""))")
                                .tag(device.uid)
                        }
                    }
                    .labelsHidden()

                    if let active = deviceManager.activeDevice {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(active.isWhisPrompt ? OSTheme.statusGreenText : OSTheme.brandOrange)
                                .frame(width: 7, height: 7)
                            Text(active.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(OSTheme.inkSecondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(OSTheme.cardSubtleBg, in: Capsule())
                        .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                    }
                }
            }
        }
    }

    // MARK: - Volcengine Configuration Card

    private var volcengineConfigCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("火山引擎 V3 SAUC 凭证与资源配置")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Spacer()
                    Text("0600 本地加密权限保存")
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkMuted)
                }

                labeledRow("WebSocket 地址") {
                    PorcelainTextField(
                        "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
                        text: $configStore.config.volcengineEndpoint,
                        isMonospaced: true
                    )
                }

                labeledRow("AppID") {
                    PorcelainTextField(
                        "填写火山引擎控制台 AppID (X-Api-App-Key)",
                        text: $configStore.credentials.volcengineAppKey,
                        isMonospaced: true
                    )
                }

                labeledRow("Access Token") {
                    RevealableSecretField(
                        "填写 Access Token (X-Api-Access-Key)",
                        text: $configStore.credentials.volcengineAccessKey
                    )
                }

                labeledRow("Resource ID") {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            resourcePresetChip(.seedASR, title: "2.0 小时版", detail: "volc.seedasr.sauc.duration")
                            resourcePresetChip(.bigASR, title: "1.0 小时版", detail: "volc.bigasr.sauc.duration")
                            resourcePresetChip(.custom, title: "自定义", detail: "Custom ID")
                        }

                        if selectedResourcePreset == .custom {
                            PorcelainTextField(
                                "输入自定义 Resource ID",
                                text: $configStore.config.volcengineResourceId,
                                isMonospaced: true
                            )
                        }
                    }
                }

                // Semantic smoothing (DDC) toggle — OFF by default to preserve Chinese modal particles
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("口语去语气词 / 语义顺滑（DDC，默认关闭）")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("默认关闭以完整保留‘人呢、行吧、好啊’等语气词；仅在长篇会议纪要场景建议开启")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }
                    Spacer()
                    Toggle("", isOn: $configStore.config.volcengineEnableDDC)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(OSTheme.brandOrange)
                        .onChange(of: configStore.config.volcengineEnableDDC) { _, _ in
                            coordinator.saveConfiguration()
                        }
                }
                .padding(12)
                .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                )

                Divider().overlay(OSTheme.cardBorder)

                HStack(spacing: 12) {
                    Button {
                        testVolcengineConnection()
                    } label: {
                        HStack(spacing: 7) {
                            if isTestingASR {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "bolt.horizontal.circle.fill")
                            }
                            Text(isTestingASR ? "正在握手测试…" : "测试语音连接")
                        }
                    }
                    .buttonStyle(BrandOrangePillButtonStyle())
                    .disabled(isTestingASR)

                    if let asrTestMessage, let ok = asrTestSuccess {
                        HStack(spacing: 6) {
                            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .foregroundStyle(ok ? OSTheme.statusGreenText : Color.red)
                            Text(asrTestMessage)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ok ? OSTheme.statusGreenText : Color.red)
                                .lineLimit(2)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            (ok ? OSTheme.statusGreenBg : Color.red.opacity(0.08)),
                            in: Capsule()
                        )
                    }

                    Spacer()

                    Button("保存配置") {
                        coordinator.saveConfiguration()
                    }
                    .buttonStyle(CoralPillButtonStyle())
                }
            }
        }
    }

    private func resourcePresetChip(_ preset: VolcengineResourcePreset, title: String, detail: String) -> some View {
        let active = selectedResourcePreset == preset
        return Button {
            selectedResourcePreset = preset
            if preset != .custom {
                configStore.config.volcengineResourceId = preset.rawValue
                coordinator.saveConfiguration()
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(active ? OSTheme.brandOrangeDeep : OSTheme.inkPrimary)
                Text(detail)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(active ? OSTheme.brandOrange : OSTheme.inkMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(active ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(active ? OSTheme.brandOrange : OSTheme.cardBorder, lineWidth: active ? 1.2 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Apple Native Fallback Card

    private var appleNativeConfigCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text("macOS 原生语音识别设置")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(OSTheme.inkPrimary)

                labeledRow("识别语言区域") {
                    HStack(spacing: 10) {
                        PorcelainTextField("zh-CN", text: $configStore.config.appleSpeechLocale, isMonospaced: true)
                            .frame(width: 150)

                        ForEach(["zh-CN", "en-US", "ja-JP"], id: \.self) { loc in
                            Button(loc) {
                                configStore.config.appleSpeechLocale = loc
                                coordinator.saveConfiguration()
                            }
                            .buttonStyle(CoralPillButtonStyle())
                        }
                    }
                }

                Text("无需任何 API Key，直接调用系统 SFSpeechRecognizer，适合快速上手或离线兜底。")
                    .font(.system(size: 12))
                    .foregroundStyle(OSTheme.inkSecondary)
            }
        }
    }

    private func labeledRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Text(label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
                .frame(width: 110, alignment: .leading)
            content()
        }
    }

    private func syncPresetSelection() {
        if let preset = VolcengineResourcePreset(rawValue: configStore.config.volcengineResourceId),
           preset != .custom {
            selectedResourcePreset = preset
        } else {
            selectedResourcePreset = .custom
        }
    }

    private func testVolcengineConnection() {
        coordinator.saveConfiguration()
        isTestingASR = true
        asrTestSuccess = nil
        asrTestMessage = nil

        let cfg = VolcengineASRConfiguration(
            endpoint: configStore.config.volcengineEndpoint,
            appKey: configStore.credentials.volcengineAppKey,
            accessKey: configStore.credentials.volcengineAccessKey,
            resourceId: configStore.config.volcengineResourceId,
            hotwords: VocabularyCorrector.hotwords(from: configStore.config.customVocabulary)
        )

        Task {
            do {
                let result = try await VolcengineBigModelASR(configuration: cfg).testConnection()
                await MainActor.run {
                    self.isTestingASR = false
                    self.asrTestSuccess = true
                    self.asrTestMessage = "连接正常 · \(result.latencyMs)ms"
                }
            } catch {
                await MainActor.run {
                    self.isTestingASR = false
                    self.asrTestSuccess = false
                    self.asrTestMessage = error.localizedDescription
                }
            }
        }
    }
}
