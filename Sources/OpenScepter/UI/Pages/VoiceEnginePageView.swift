import OpenScepterCore
import SwiftUI

struct VoiceEnginePageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var deviceManager: AudioDeviceManager

    @ObservedObject private var runtime = LocalQwenRuntimeManager.shared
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
                    subtitle: "选择语音识别引擎，调整麦克风与人声探测灵敏度"
                )

                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                    asrModeCard(provider: .localQwenASR, title: "本地 Qwen3-ASR（Apple Silicon 离线）",
                                subtitle: "中英技术混说 · Metal 加速 · 托管模式音频留在本机",
                                icon: "cpu", badge: "本地首选 · 免 Key")
                    asrModeCard(provider: .dashscopeQwen, title: "阿里百炼 · Qwen3-ASR-Flash 实时流式",
                                subtitle: "全双工实时跳字 · 中英混说与自然标点",
                                icon: "waveform.and.mic", badge: "云端推荐")
                    asrModeCard(provider: .volcengine, title: "火山引擎 · 豆包流式大模型 2.0",
                                subtitle: "双向流式 WebSocket · 1.6 秒断句窗口",
                                icon: "waveform.path.ecg")
                    asrModeCard(provider: .appleNative, title: "macOS 原生离线语音",
                                subtitle: "系统内置 · 无需 API Key · 适合快速试用",
                                icon: "apple.logo")
                }
                microphoneCard
                gateCard
                switch configStore.config.asrProvider {
                case .localQwenASR: localCard
                case .dashscopeQwen: dashCard
                case .volcengine: volcengineConfigCard
                case .appleNative: appleNativeConfigCard
                }
                testControls
            }
            .padding(28)
        }
        .onChange(of: configStore.config.asrProvider) { _, _ in asrTestMessage = nil }
        .onAppear {
            syncPresetSelection()
            deviceManager.refreshDevices()
        }
    }

    // MARK: - Engine Selection Cards

    private func asrModeCard(
        provider: ASRProviderType,
        title: String,
        subtitle: String,
        icon: String,
        badge: String? = nil
    ) -> some View {
        let isSelected = configStore.config.asrProvider == provider

        return Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                coordinator.selectASRProvider(provider)
            }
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

                    if let badge {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(OSTheme.brandOrange, in: Capsule())
                    }
                    if isSelected {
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
                        get: { coordinator.selectedMicrophoneUID ?? "" },
                        set: { coordinator.selectMicrophone(uid: $0.isEmpty ? nil : $0) }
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
                    Text("本地文件权限 0600")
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

    private var testControls: some View {
        HStack(spacing: 12) {
            Button {
                testConnection()
            } label: {
                HStack(spacing: 7) {
                    if isTestingASR {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "bolt.horizontal.circle.fill")
                    }
                    Text(isTestingASR ? "正在测试…" : (configStore.config.asrProvider == .localQwenASR ? "测试本地引擎" : "测试语音连接"))
                }
            }
            .buttonStyle(BrandOrangePillButtonStyle())
            .disabled(isTestingASR || (runtime.installing && configStore.config.asrProvider == .localQwenASR))

            if let asrTestMessage, let ok = asrTestSuccess {
                HStack(spacing: 6) {
                    Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(ok ? OSTheme.statusGreenText : Color.red)
                    Text(asrTestMessage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ok ? OSTheme.statusGreenText : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    (ok ? OSTheme.statusGreenBg : Color.red.opacity(0.08)),
                    in: RoundedRectangle(cornerRadius: 12)
                )
            }

            Spacer()

            Button("保存配置") {
                coordinator.saveConfiguration()
            }
            .buttonStyle(CoralPillButtonStyle())
        }
    }

    private func testConnection() {
        coordinator.saveConfiguration()
        isTestingASR = true
        asrTestMessage = nil
        let label = configStore.config.engineLabel
        let engine = coordinator.makeASREngine()
        Task { @MainActor in
            defer { isTestingASR = false }
            do {
                let result = try await engine.testConnection()
                guard configStore.config.engineLabel == label else { return }
                asrTestSuccess = true
                asrTestMessage = "\(label) · \(result.successMessage) · \(result.latencyMs) ms"
            } catch {
                guard configStore.config.engineLabel == label else { return }
                asrTestSuccess = false
                asrTestMessage = "\(label) · \(error.localizedDescription)"
            }
        }
    }

    private var gateCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 18) {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: $configStore.config.vadGateEnabled) {
                    Label("智能人声探测门控（Local VAD Gate）", systemImage: "waveform.badge.magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                }
                .toggleStyle(.switch)
                .tint(OSTheme.brandOrange)
                .onChange(of: configStore.config.vadGateEnabled) { _, _ in coordinator.saveConfiguration() }
                Text("松手后或拿起手持设备时，麦克风会待命 25 秒，只在内存中滚动保留最近 400 ms。")
                    .font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary)
                Text("确认人声后补送句首，持续识别到松手。全程静音不提交。")
                    .font(.system(size: 12)).foregroundStyle(OSTheme.inkSecondary)
                Picker("灵敏度", selection: $configStore.config.vadSensitivity) {
                    ForEach(VADSensitivity.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!configStore.config.vadGateEnabled)
                .onChange(of: configStore.config.vadSensitivity) { _, _ in coordinator.saveConfiguration() }
            }
        }
    }

    private var dashCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                Label("百炼实时识别", systemImage: "cloud").font(.headline)
                labeledRow("服务地域") {
                    Picker("", selection: $configStore.config.dashscopeEndpoint) {
                        Text("北京").tag(DashScopeConfiguration.beijing)
                        Text("新加坡（国际）").tag(DashScopeConfiguration.singapore)
                    }
                    .labelsHidden().pickerStyle(.segmented)
                    .onChange(of: configStore.config.dashscopeEndpoint) { _, _ in coordinator.saveConfiguration() }
                }
                labeledRow("API Key") {
                    RevealableSecretField("填写所选地域的百炼 API Key", text: $configStore.credentials.dashscopeAPIKey)
                }
                labeledRow("模型名称") {
                    PorcelainTextField(DashScopeConfiguration.defaultModel, text: $configStore.config.dashscopeModel, isMonospaced: true)
                }
                labeledRow("语种提示") {
                    Picker("", selection: $configStore.config.dashscopeLanguage) {
                        Text("自动识别（中英混说）").tag("")
                        Text("中文").tag("zh")
                        Text("英语").tag("en")
                    }
                    .labelsHidden()
                    .onChange(of: configStore.config.dashscopeLanguage) { _, _ in coordinator.saveConfiguration() }
                }
                Text("音频发送到所选地域。连接测试会发送 200 ms 静音，费用按百炼规则计算。")
                    .font(.caption).foregroundStyle(OSTheme.inkSecondary)
            }
        }
    }

    private var localCard: some View {
        PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
            VStack(alignment: .leading, spacing: 14) {
                Picker("运行方式", selection: $configStore.config.localQwenMode) {
                    Text("本机托管 · MLX").tag(LocalQwenMode.managed)
                    Text("自定义兼容端点").tag(LocalQwenMode.endpoint)
                }
                .pickerStyle(.segmented)
                .onChange(of: configStore.config.localQwenMode) { _, _ in
                    asrTestMessage = nil
                    coordinator.saveConfiguration()
                }
                if configStore.config.localQwenMode == .managed {
                    managedControls
                } else {
                    labeledRow("转写地址") {
                        PorcelainTextField("http://127.0.0.1:8000/v1/audio/transcriptions",
                                           text: $configStore.config.localQwenEndpoint, isMonospaced: true)
                    }
                    labeledRow("服务模型名") {
                        PorcelainTextField("whisper-1", text: $configStore.config.localQwenEndpointModel)
                    }
                    labeledRow("API Key") {
                        RevealableSecretField("可选", text: $configStore.credentials.localASRKey)
                    }
                    Text("松手后向该地址提交整段 WAV。请仅使用可信服务，跨设备时建议使用 HTTPS。")
                        .font(.caption).foregroundStyle(OSTheme.inkSecondary)
                }
            }
        }
    }

    private var managedControls: some View {
        let model = configStore.config.localQwenModel
        let source = configStore.config.localQwenSource
        return VStack(alignment: .leading, spacing: 12) {
            labeledRow("模型规格") {
                Picker("", selection: $configStore.config.localQwenModel) {
                    Text("Qwen3-ASR 0.6B（极速推荐 · 约 1.01 GB）").tag(LocalQwenModel.small)
                    Text("Qwen3-ASR 1.7B（旗舰高精 · 约 2.46 GB）").tag(LocalQwenModel.large)
                }
                .labelsHidden()
                .onChange(of: model) { _, _ in
                    asrTestMessage = nil
                    coordinator.saveConfiguration()
                }
            }
            labeledRow("下载源") {
                Picker("", selection: $configStore.config.localQwenSource) {
                    Text("国内镜像加速（hf-mirror.com，推荐）").tag(LocalQwenSource.mirror)
                    Text("Hugging Face 官方源").tag(LocalQwenSource.official)
                }
                .labelsHidden().onChange(of: source) { _, _ in coordinator.saveConfiguration() }
            }
            Toggle("录音时预览文字（前 30 秒，每约 1.2 秒更新）", isOn: $configStore.config.localQwenPreview)
                .onChange(of: configStore.config.localQwenPreview) { _, _ in coordinator.saveConfiguration() }
            HStack {
                Button("一键安装运行时并下载模型") {
                    coordinator.saveConfiguration()
                    Task { try? await runtime.install(model: model, source: source) }
                }
                .buttonStyle(CoralPillButtonStyle())
                Button("预热加载") { Task { try? await runtime.warm(model) } }
                Button("释放内存") { runtime.release() }
            }
            HStack {
                if runtime.installing { ProgressView().controlSize(.small) }
                Text(runtime.status.isEmpty ? (runtime.isInstalled(model) ? "已安装 · 可离线使用" : "首次安装需联网下载独立 Python 环境和模型") : runtime.status)
                    .font(.caption).foregroundStyle(OSTheme.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .disabled(runtime.installing || isTestingASR)
    }
}
