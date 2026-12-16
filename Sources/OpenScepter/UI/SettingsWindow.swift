import AVFoundation
import Cocoa
import OpenScepterCore
import SwiftUI

@MainActor
public final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var coordinator: AppCoordinator?

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public func show() {
        guard let coordinator else { return }
        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = SettingsView(coordinator: coordinator)
        let hosting = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hosting)
        win.title = "OpenScepter 偏好设置"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        win.setContentSize(NSSize(width: 700, height: 580))
        win.minSize = NSSize(width: 640, height: 520)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func windowWillClose(_ notification: Notification) {
        coordinator?.hotkeyInterceptor.cancelKeyRecording()
        coordinator?.saveConfiguration()
    }
}

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general = "硬件与热键"
    case asr = "语音识别"
    case mouthpiece = "智能嘴替"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .general: return "keyboard"
        case .asr: return "waveform"
        case .mouthpiece: return "sparkles"
        }
    }
}

struct SettingsView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var deviceManager: AudioDeviceManager
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor

    @State private var selectedTab: SettingsTab = .general
    @State private var vocabText: String = ""
    @State private var bundleIDsText: String = ""
    @State private var selectedResourcePreset: VolcengineResourcePreset = .seedASR

    @State private var isTestingASR = false
    @State private var asrTestStatus: String?
    @State private var asrTestSuccess: Bool = false

    @State private var isTestingLLM = false
    @State private var llmTestStatus: String?
    @State private var llmTestSuccess: Bool = false

    @State private var promptTab: Int = 0
    @State private var saveToast: String?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.deviceManager = coordinator.deviceManager
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top segmented bar
            HStack(spacing: 12) {
                ForEach(SettingsTab.allCases) { tab in
                    Button {
                        selectedTab = tab
                    } label: {
                        Label(tab.rawValue, systemImage: tab.icon)
                            .font(.system(size: 13, weight: selectedTab == tab ? .semibold : .regular))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                selectedTab == tab
                                    ? Color.accentColor.opacity(0.16)
                                    : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8)
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer()
                if let saveToast {
                    Text(saveToast)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.green)
                }
                Button("保存配置") {
                    commitAndSave()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch selectedTab {
                    case .general:
                        generalSection
                    case .asr:
                        asrSection
                    case .mouthpiece:
                        mouthpieceSection
                    }
                }
                .padding(20)
            }
        }
        .onAppear {
            syncLocalTextFields()
            hotkeyInterceptor.refreshAccessibilityStatus()
            deviceManager.refreshDevices()
        }
        .onDisappear {
            commitAndSave()
        }
    }

    // MARK: - General & Hardware

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("系统权限状态") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Image(systemName: hotkeyInterceptor.accessibilityStatus == .granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(hotkeyInterceptor.accessibilityStatus == .granted ? .green : .orange)
                        Text("辅助功能权限（全局拦截硬件按键与无损粘贴上屏）")
                            .font(.system(size: 13))
                        Spacer()
                        if hotkeyInterceptor.accessibilityStatus == .granted {
                            Text("已授权").font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                        } else {
                            Button("前往授权") {
                                coordinator.requestAndOpenAccessibilitySettings()
                            }
                            .controlSize(.small)
                        }
                    }

                    HStack {
                        let micGranted = AudioCaptureService.authorizationStatus() == .authorized
                        Image(systemName: micGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(micGranted ? .green : .orange)
                        Text("麦克风权限（16kHz PCM 实时音频采集）")
                            .font(.system(size: 13))
                        Spacer()
                        if micGranted {
                            Text("已授权").font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                        } else {
                            Button("请求权限") {
                                Task {
                                    _ = await AudioCaptureService.requestMicrophonePermission()
                                }
                            }
                            .controlSize(.small)
                        }
                    }

                    HStack {
                        Spacer()
                        Button("刷新权限并尝试启动监听") {
                            coordinator.retryStartInterceptor()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(8)
            }

            GroupBox("硬件按键与状态机") {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("启用全局硬件按键拦截", isOn: $configStore.config.isEnabled)

                    HStack {
                        Text("触发按键")
                            .frame(width: 110, alignment: .leading)
                        Text(
                            hotkeyInterceptor.isRecordingHotkey
                                ? "请按下目标按键（Esc 取消）…"
                                : "\(KeyCodeNames.name(for: configStore.config.triggerKeyCode)) (keyCode \(configStore.config.triggerKeyCode))"
                        )
                        .font(.system(size: 13, design: .monospaced))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))

                        Button(hotkeyInterceptor.isRecordingHotkey ? "取消录制" : "录制改键") {
                            if hotkeyInterceptor.isRecordingHotkey {
                                hotkeyInterceptor.cancelKeyRecording()
                            } else {
                                hotkeyInterceptor.beginKeyRecording { newCode in
                                    configStore.config.triggerKeyCode = newCode
                                    commitAndSave()
                                }
                            }
                        }
                        .controlSize(.small)

                        Button("恢复 F17") {
                            configStore.config.triggerKeyCode = KeyCodeNames.f17
                            commitAndSave()
                        }
                        .controlSize(.small)
                    }

                    HStack {
                        Text("长按判定阈值")
                            .frame(width: 110, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(configStore.config.holdThresholdMs) },
                                set: { configStore.config.holdThresholdMs = Int($0) }
                            ),
                            in: 120...600,
                            step: 10
                        )
                        Text("\(configStore.config.holdThresholdMs) ms")
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 58, alignment: .trailing)
                    }

                    HStack {
                        Text("双击 ⌘A 避让窗口")
                            .frame(width: 110, alignment: .leading)
                        Slider(
                            value: Binding(
                                get: { Double(configStore.config.doubleTapAvoidanceMs) },
                                set: { configStore.config.doubleTapAvoidanceMs = Int($0) }
                            ),
                            in: 100...350,
                            step: 10
                        )
                        Text("\(configStore.config.doubleTapAvoidanceMs) ms")
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 58, alignment: .trailing)
                    }

                    Text("说明：按住满阈值进入「语音直输」；短按松开后若避让窗口内收到硬件双击发出的 ⌘A 则静默取消，否则进入「智能嘴替」。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .padding(8)
            }

            GroupBox("专属麦克风锁定（CoreAudio 热插拔监听）") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("音频输入设备")
                            .frame(width: 110, alignment: .leading)
                        Picker("", selection: Binding(
                            get: { configStore.config.selectedMicrophoneUID ?? "" },
                            set: { newVal in
                                configStore.config.selectedMicrophoneUID = newVal.isEmpty ? nil : newVal
                                coordinator.applyConfiguration()
                            }
                        )) {
                            Text("自动优先 WhisPrompt Microphone（拔出自动回退系统默认）").tag("")
                            ForEach(deviceManager.inputDevices) { dev in
                                Text("\(dev.name)\(dev.isWhisPrompt ? " ★" : "")").tag(dev.uid)
                            }
                        }
                        .labelsHidden()

                        Button("刷新") {
                            deviceManager.refreshDevices()
                        }
                        .controlSize(.small)
                    }

                    HStack {
                        Text("当前活动设备")
                            .frame(width: 110, alignment: .leading)
                        Text(deviceManager.activeDevice?.name ?? "无可用输入设备")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(deviceManager.activeDevice?.isWhisPrompt == true ? .green : .secondary)
                    }
                }
                .padding(8)
            }

            GroupBox("Antigravity / Chromium 无选区自动全选增强") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("嘴替触发且当前无选区时，对指定应用自动执行 ⌘A → ⌘C 捕获整框草稿", isOn: $configStore.config.autoSelectAllEnabled)

                    Text("匹配 Bundle ID 列表（每行一个，默认包含 com.google.antigravity）：")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)

                    TextEditor(text: $bundleIDsText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 68)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }
                .padding(8)
            }
        }
    }

    // MARK: - ASR Section

    private var asrSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("语音识别引擎") {
                VStack(alignment: .leading, spacing: 12) {
                    Picker("识别服务", selection: $configStore.config.asrProvider) {
                        ForEach(ASRProviderType.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    .pickerStyle(.radioGroup)

                    if configStore.config.asrProvider == .appleNative {
                        HStack {
                            Text("识别语言区域")
                                .frame(width: 110, alignment: .leading)
                            TextField("zh-CN", text: $configStore.config.appleSpeechLocale)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 160)
                        }
                        Text("使用 macOS 原生 SFSpeechRecognizer，无需 API Key，适合快速体验或离线兜底。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
            }

            if configStore.config.asrProvider == .volcengine {
                GroupBox("火山引擎 · 豆包流式语音大模型 2.0（V3 SAUC）") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("WebSocket URL")
                                .frame(width: 120, alignment: .leading)
                            TextField(
                                "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async",
                                text: $configStore.config.volcengineEndpoint
                            )
                            .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            Text("AppID (App-Key)")
                                .frame(width: 120, alignment: .leading)
                            TextField("填写火山控制台 AppID", text: $configStore.credentials.volcengineAppKey)
                                .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            Text("Access Token")
                                .frame(width: 120, alignment: .leading)
                            SecureField("填写火山控制台 Access Token", text: $configStore.credentials.volcengineAccessKey)
                                .textFieldStyle(.roundedBorder)
                        }

                        HStack {
                            Text("Resource ID")
                                .frame(width: 120, alignment: .leading)
                            Picker("", selection: $selectedResourcePreset) {
                                ForEach(VolcengineResourcePreset.allCases) { preset in
                                    Text(preset.displayName).tag(preset)
                                }
                            }
                            .labelsHidden()
                            .onChange(of: selectedResourcePreset) { _, newValue in
                                if newValue != .custom {
                                    configStore.config.volcengineResourceId = newValue.rawValue
                                }
                            }
                        }

                        if selectedResourcePreset == .custom {
                            HStack {
                                Text("自定义 ID")
                                    .frame(width: 120, alignment: .leading)
                                TextField("volc.seedasr.sauc.duration", text: $configStore.config.volcengineResourceId)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }

                        HStack(spacing: 12) {
                            Button {
                                runASRConnectionTest()
                            } label: {
                                if isTestingASR {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("测试 ASR 连接")
                                }
                            }
                            .disabled(isTestingASR)

                            if let asrTestStatus {
                                Text(asrTestStatus)
                                    .font(.system(size: 12))
                                    .foregroundStyle(asrTestSuccess ? .green : .red)
                                    .lineLimit(2)
                            }
                            Spacer()
                        }
                        .padding(.top, 4)

                        Text("凭证以 0600 仅当前用户可读写权限存储于 ~/Library/Application Support/OpenScepter/credentials.json。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .padding(8)
                }
            }

            GroupBox("个人热词与专有名词词库") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("每行一个词（或使用逗号分隔），自动注入豆包 ASR corpus.context 热词与智能嘴替 <custom_vocabulary>：")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $vocabText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 84)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                }
                .padding(8)
            }
        }
    }

    // MARK: - Mouthpiece LLM Section

    private var mouthpieceSection: some View {
        VStack(alignment: .leading, spacing: 18) {
            GroupBox("DeepSeek-Flash / OpenAI 兼容接口") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Base URL")
                            .frame(width: 110, alignment: .leading)
                        TextField("https://api.deepseek.com", text: $configStore.config.llmBaseURL)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack {
                        Text("API Key")
                            .frame(width: 110, alignment: .leading)
                        SecureField("sk-...", text: $configStore.credentials.llmAPIKey)
                            .textFieldStyle(.roundedBorder)
                    }

                    HStack {
                        Text("模型名称")
                            .frame(width: 110, alignment: .leading)
                        TextField("deepseek-flash", text: $configStore.config.llmModel)
                            .textFieldStyle(.roundedBorder)
                    }

                    Toggle("关闭深度思考（请求体顶层注入 thinking: {\"type\": \"disabled\"}，极速低延迟）", isOn: $configStore.config.llmDisableThinking)

                    HStack {
                        Text("Temperature")
                            .frame(width: 110, alignment: .leading)
                        Slider(value: $configStore.config.llmTemperature, in: 0.0...1.0, step: 0.05)
                        Text(String(format: "%.2f", configStore.config.llmTemperature))
                            .font(.system(size: 12, design: .monospaced))
                            .frame(width: 44, alignment: .trailing)
                    }

                    HStack(spacing: 12) {
                        Button {
                            runLLMConnectionTest()
                        } label: {
                            if isTestingLLM {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("测试嘴替模型连接")
                            }
                        }
                        .disabled(isTestingLLM)

                        if let llmTestStatus {
                            Text(llmTestStatus)
                                .font(.system(size: 12))
                                .foregroundStyle(llmTestSuccess ? .green : .red)
                                .lineLimit(2)
                        }
                        Spacer()
                    }
                    .padding(.top, 4)
                }
                .padding(8)
            }

            GroupBox("双模式保真 System Prompt") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Picker("", selection: $promptTab) {
                            Text("有原文修改模式 (Modify)").tag(0)
                            Text("空框生成模式 (Generate)").tag(1)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        Button("一键重置默认") {
                            if promptTab == 0 {
                                configStore.config.prompts.modifySystemPrompt = MouthpiecePrompts.defaultModifySystemPrompt
                            } else {
                                configStore.config.prompts.generateSystemPrompt = MouthpiecePrompts.defaultGenerateSystemPrompt
                            }
                            commitAndSave()
                        }
                        .controlSize(.small)
                    }

                    if promptTab == 0 {
                        TextEditor(text: $configStore.config.prompts.modifySystemPrompt)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 150)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    } else {
                        TextEditor(text: $configStore.config.prompts.generateSystemPrompt)
                            .font(.system(size: 12, design: .monospaced))
                            .frame(height: 150)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Helpers

    private func syncLocalTextFields() {
        vocabText = configStore.config.customVocabulary.joined(separator: "\n")
        bundleIDsText = configStore.config.autoSelectAllBundleIDs.joined(separator: "\n")

        if let preset = VolcengineResourcePreset(rawValue: configStore.config.volcengineResourceId),
           preset != .custom {
            selectedResourcePreset = preset
        } else {
            selectedResourcePreset = .custom
        }
    }

    private func commitAndSave() {
        let vocab = vocabText
            .components(separatedBy: CharacterSet(charactersIn: "\n,，"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        configStore.config.customVocabulary = vocab

        let bundleIDs = bundleIDsText
            .components(separatedBy: CharacterSet(charactersIn: "\n,"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        configStore.config.autoSelectAllBundleIDs = bundleIDs

        coordinator.saveConfiguration()
        saveToast = "已保存"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
            saveToast = nil
        }
    }

    private func runASRConnectionTest() {
        commitAndSave()
        isTestingASR = true
        asrTestStatus = nil

        let cfg = VolcengineASRConfiguration(
            endpoint: configStore.config.volcengineEndpoint,
            appKey: configStore.credentials.volcengineAppKey,
            accessKey: configStore.credentials.volcengineAccessKey,
            resourceId: configStore.config.volcengineResourceId,
            hotwords: configStore.config.customVocabulary
        )

        Task {
            do {
                let result = try await VolcengineBigModelASR(configuration: cfg).testConnection()
                await MainActor.run {
                    self.isTestingASR = false
                    self.asrTestSuccess = true
                    self.asrTestStatus = "\(result.successMessage) · 延迟 \(result.latencyMs) ms"
                }
            } catch {
                await MainActor.run {
                    self.isTestingASR = false
                    self.asrTestSuccess = false
                    self.asrTestStatus = error.localizedDescription
                }
            }
        }
    }

    private func runLLMConnectionTest() {
        commitAndSave()
        isTestingLLM = true
        llmTestStatus = nil

        let cfg = MouthpieceConfiguration(
            baseURL: configStore.config.llmBaseURL,
            apiKey: configStore.credentials.llmAPIKey,
            model: configStore.config.llmModel,
            disableThinking: configStore.config.llmDisableThinking,
            temperature: configStore.config.llmTemperature,
            prompts: configStore.config.prompts
        )

        Task {
            do {
                let result = try await MouthpieceService(configuration: cfg).testConnection()
                await MainActor.run {
                    self.isTestingLLM = false
                    self.llmTestSuccess = true
                    self.llmTestStatus = "连接成功（\(result.model)）· 响应耗时 \(result.latencyMs) ms"
                }
            } catch {
                await MainActor.run {
                    self.isTestingLLM = false
                    self.llmTestSuccess = false
                    self.llmTestStatus = error.localizedDescription
                }
            }
        }
    }
}
