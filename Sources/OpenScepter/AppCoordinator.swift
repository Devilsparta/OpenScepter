import Cocoa
import Combine
import OpenScepterCore

@MainActor
public final class AppCoordinator: ObservableObject {
    @Published public private(set) var menuBarState: MenuBarVisualState = .idle

    public let configStore: ConfigStore
    public let deviceManager: AudioDeviceManager
    public let audioCapture: AudioCaptureService
    public let hotkeyInterceptor: HotkeyInterceptor
    public let focusBridge: FocusTextBridge
    public let hudViewModel: HUDViewModel

    private var hudPanel: FloatingCapsulePanel!
    private var statusBarController: StatusBarController!
    private var settingsWindowController: SettingsWindowController!

    private var activeASR: ASRProvider?
    private var activeSessionTask: Task<Void, Never>?
    private var activeTargetPID: pid_t?
    private var activeCapturedContext: CapturedFocusContext?
    private var permissionPollTimer: Timer?

    public init() {
        self.configStore = ConfigStore()
        self.deviceManager = AudioDeviceManager(
            preferredKeyword: configStore.config.preferredMicrophoneKeyword,
            manuallySelectedUID: configStore.config.selectedMicrophoneUID
        )
        self.audioCapture = AudioCaptureService()
        self.hotkeyInterceptor = HotkeyInterceptor(
            triggerKeyCode: configStore.config.triggerKeyCode,
            holdThresholdMs: configStore.config.holdThresholdMs,
            doubleTapAvoidanceMs: configStore.config.doubleTapAvoidanceMs
        )
        self.focusBridge = FocusTextBridge()
        self.hudViewModel = HUDViewModel()

        setupCallbacks()
        self.hudPanel = FloatingCapsulePanel(viewModel: hudViewModel)
        self.statusBarController = StatusBarController(coordinator: self)
        self.settingsWindowController = SettingsWindowController(coordinator: self)
    }

    public func start() {
        applyConfiguration()

        if !hotkeyInterceptor.start() {
            menuBarState = .needsPermission
            startPermissionPolling()
        } else {
            refreshIdleMenuBarState()
        }
    }

    public func saveConfiguration() {
        configStore.saveSilently()
        applyConfiguration()
    }

    public func applyConfiguration() {
        let cfg = configStore.config
        deviceManager.preferredKeyword = cfg.preferredMicrophoneKeyword
        deviceManager.manuallySelectedUID = cfg.selectedMicrophoneUID

        hotkeyInterceptor.updateConfiguration(
            triggerKeyCode: cfg.triggerKeyCode,
            holdThresholdMs: cfg.holdThresholdMs,
            doubleTapAvoidanceMs: cfg.doubleTapAvoidanceMs,
            isEnabled: cfg.isEnabled
        )
        refreshIdleMenuBarState()
    }

    public func toggleEnabled() {
        configStore.config.isEnabled.toggle()
        saveConfiguration()
    }

    public func selectMicrophone(uid: String?) {
        configStore.config.selectedMicrophoneUID = uid
        saveConfiguration()
    }

    public func selectASRProvider(_ provider: ASRProviderType) {
        configStore.config.asrProvider = provider
        saveConfiguration()
    }

    public func showSettingsWindow() {
        settingsWindowController.show()
    }

    public func requestAndOpenAccessibilitySettings() {
        _ = hotkeyInterceptor.requestAccessibilityPermission(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        startPermissionPolling()
    }

    public func retryStartInterceptor() {
        if hotkeyInterceptor.start() {
            permissionPollTimer?.invalidate()
            permissionPollTimer = nil
            refreshIdleMenuBarState()
            hudViewModel.presentation = .toast(message: "辅助功能权限已就绪，开始监听硬件按键")
        } else {
            menuBarState = .needsPermission
            hudViewModel.presentation = .error(message: "尚未获得辅助功能权限，请在系统设置中勾选 OpenScepter 后重试。")
        }
    }

    // MARK: - Wiring

    private func setupCallbacks() {
        deviceManager.onActiveDeviceChanged = { [weak self] newDevice in
            self?.audioCapture.switchDeviceIfActive(to: newDevice?.id)
        }

        hotkeyInterceptor.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                self?.handleHotkeyAction(action)
            }
        }

        hudViewModel.onCopyResult = { [weak self] text in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            self?.hudViewModel.copiedFeedback = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self?.hudViewModel.copiedFeedback = false
                self?.hudViewModel.presentation = .hidden
            }
        }

        hudViewModel.onDismiss = { [weak self] in
            self?.hudViewModel.presentation = .hidden
        }
    }

    private func startPermissionPolling() {
        permissionPollTimer?.invalidate()
        permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            Task { @MainActor [weak self] in
                guard let self else {
                    timer.invalidate()
                    return
                }
                if self.hotkeyInterceptor.start() {
                    timer.invalidate()
                    self.permissionPollTimer = nil
                    self.refreshIdleMenuBarState()
                }
            }
        }
    }

    private func refreshIdleMenuBarState() {
        if hotkeyInterceptor.accessibilityStatus != .granted {
            menuBarState = .needsPermission
        } else if !configStore.config.isEnabled {
            menuBarState = .paused
        } else {
            menuBarState = .idle
        }
    }

    // MARK: - Hotkey Action Pipeline

    private func handleHotkeyAction(_ action: HotkeyAction) {
        switch action {
        case .startPreRoll:
            beginPreRoll()
        case .cancelPreRollSilently:
            cancelPreRollSilently()
        case .enterDictation:
            startDictationSession()
        case .finishDictation:
            finishDictationSession()
        case .enterMouthpiece:
            startMouthpieceSession()
        case .finishMouthpiece:
            finishMouthpieceSession()
        case .cancelActiveSession:
            cancelActiveSession()
        }
    }

    private func beginPreRoll() {
        let deviceID = deviceManager.activeDevice?.id
        do {
            try audioCapture.startPreRoll(deviceID: deviceID) { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.hudViewModel.pushAudioLevel(level)
                }
            }
        } catch {
            // Delay showing permission error until user actually commits a mode.
        }
    }

    private func cancelPreRollSilently() {
        audioCapture.stop(flushRemaining: false)
        hudViewModel.resetWaveform()
        refreshIdleMenuBarState()
    }

    // MARK: - Dictation Flow (Hold >= 240ms)

    private func startDictationSession() {
        activeSessionTask?.cancel()
        activeCapturedContext = nil
        activeTargetPID = focusBridge.currentForegroundApp().processIdentifier
        menuBarState = .dictation

        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)
        hudViewModel.presentation = .dictation(partialText: "", keyName: keyName)

        let asr = makeASRProvider()
        activeASR = asr

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            let micGranted = await AudioCaptureService.requestMicrophonePermission()
            guard micGranted else {
                self.abortWithError(AudioCaptureError.microphonePermissionDenied.localizedDescription)
                return
            }

            do {
                try await asr.startSession(
                    onPartial: { [weak self] text in
                        Task { @MainActor [weak self] in
                            guard let self, self.menuBarState == .dictation else { return }
                            self.hudViewModel.presentation = .dictation(partialText: text, keyName: keyName)
                        }
                    },
                    onError: { [weak self] err in
                        Task { @MainActor [weak self] in
                            self?.abortWithError(err.localizedDescription)
                        }
                    }
                )

                try self.audioCapture.startStreaming(
                    deviceID: self.deviceManager.activeDevice?.id,
                    includePreRoll: true,
                    onFrame: { [weak asr] pcmFrame in
                        Task {
                            try? await asr?.sendAudioFrame(pcmFrame)
                        }
                    },
                    onLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            self?.hudViewModel.pushAudioLevel(level)
                        }
                    }
                )
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    private func finishDictationSession() {
        audioCapture.stop(flushRemaining: true)
        menuBarState = .processing
        let asr = activeASR
        let targetPID = activeTargetPID
        activeASR = nil

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let finalText = (try await asr?.finishSession() ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !finalText.isEmpty else {
                    self.hudViewModel.presentation = .hidden
                    self.refreshIdleMenuBarState()
                    return
                }
                await self.deliverTextToFocus(finalText, targetPID: targetPID)
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    // MARK: - Mouthpiece Flow (Tap < 240ms + no ⌘A within 180ms)

    private func startMouthpieceSession() {
        activeSessionTask?.cancel()
        menuBarState = .mouthpiece
        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)
        let cfg = configStore.config

        activeSessionTask = Task { [weak self] in
            guard let self else { return }

            let micGranted = await AudioCaptureService.requestMicrophonePermission()
            guard micGranted else {
                self.abortWithError(AudioCaptureError.microphonePermissionDenied.localizedDescription)
                return
            }

            // 1. Capture focused selection (or Antigravity auto-select-all draft).
            let captured = await self.focusBridge.captureContextForMouthpiece(
                autoSelectAllEnabled: cfg.autoSelectAllEnabled,
                autoSelectAllBundleIDs: cfg.autoSelectAllBundleIDs
            )
            self.activeCapturedContext = captured
            self.activeTargetPID = captured.app.processIdentifier
            let capturedCount = captured.sourceText?.count

            self.hudViewModel.presentation = .mouthpieceRecording(
                capturedCharCount: capturedCount,
                partialInstruction: "",
                keyName: keyName
            )

            // 2. Start streaming ASR for voice instruction.
            let asr = self.makeASRProvider()
            self.activeASR = asr

            do {
                try await asr.startSession(
                    onPartial: { [weak self] text in
                        Task { @MainActor [weak self] in
                            guard let self, self.menuBarState == .mouthpiece else { return }
                            self.hudViewModel.presentation = .mouthpieceRecording(
                                capturedCharCount: capturedCount,
                                partialInstruction: text,
                                keyName: keyName
                            )
                        }
                    },
                    onError: { [weak self] err in
                        Task { @MainActor [weak self] in
                            self?.abortWithError(err.localizedDescription)
                        }
                    }
                )

                try self.audioCapture.startStreaming(
                    deviceID: self.deviceManager.activeDevice?.id,
                    includePreRoll: true,
                    onFrame: { [weak asr] pcmFrame in
                        Task {
                            try? await asr?.sendAudioFrame(pcmFrame)
                        }
                    },
                    onLevel: { [weak self] level in
                        Task { @MainActor [weak self] in
                            self?.hudViewModel.pushAudioLevel(level)
                        }
                    }
                )
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    private func finishMouthpieceSession() {
        audioCapture.stop(flushRemaining: true)
        menuBarState = .processing

        let asr = activeASR
        activeASR = nil
        let captured = activeCapturedContext ?? CapturedFocusContext(
            app: focusBridge.currentForegroundApp(),
            sourceText: nil,
            usedAutoSelectAll: false
        )
        let targetPID = activeTargetPID
        let capturedCount = captured.sourceText?.count

        hudViewModel.presentation = .mouthpieceThinking(
            capturedCharCount: capturedCount,
            streamingOutput: ""
        )

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            do {
                let instruction = (try await asr?.finishSession() ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !instruction.isEmpty else {
                    self.hudViewModel.presentation = .hidden
                    self.refreshIdleMenuBarState()
                    return
                }

                let cfg = self.configStore.config
                let creds = self.configStore.credentials
                let llmConfig = MouthpieceConfiguration(
                    baseURL: cfg.llmBaseURL,
                    apiKey: creds.llmAPIKey,
                    model: cfg.llmModel,
                    disableThinking: cfg.llmDisableThinking,
                    temperature: cfg.llmTemperature,
                    prompts: cfg.prompts
                )
                let context = MouthpieceContext(
                    appName: captured.app.name,
                    appBundleIdentifier: captured.app.bundleIdentifier,
                    customVocabulary: cfg.customVocabulary,
                    sourceText: captured.sourceText,
                    voiceInstruction: instruction
                )

                let service = MouthpieceService(configuration: llmConfig)
                let rewritten = try await service.streamRewrite(context: context) { [weak self] partial in
                    Task { @MainActor [weak self] in
                        self?.hudViewModel.presentation = .mouthpieceThinking(
                            capturedCharCount: capturedCount,
                            streamingOutput: partial
                        )
                    }
                }

                await self.deliverTextToFocus(rewritten, targetPID: targetPID)
            } catch is CancellationError {
                self.hudViewModel.presentation = .hidden
                self.refreshIdleMenuBarState()
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    private func cancelActiveSession() {
        activeSessionTask?.cancel()
        activeSessionTask = nil
        audioCapture.stop(flushRemaining: false)
        let asr = activeASR
        activeASR = nil
        Task {
            await asr?.cancelSession()
        }
        hudViewModel.resetWaveform()
        hudViewModel.presentation = .hidden
        refreshIdleMenuBarState()
    }

    private func deliverTextToFocus(_ text: String, targetPID: pid_t?) async {
        let outcome = await focusBridge.writeBack(text: text, expectedTargetPID: targetPID)
        hudViewModel.resetWaveform()
        refreshIdleMenuBarState()

        switch outcome {
        case .pastedAutomatically:
            hudViewModel.presentation = .toast(message: "已上屏（\(text.count) 字）")
        case .requiresManualCopy(let preservedText, let reason):
            hudViewModel.copiedFeedback = false
            hudViewModel.presentation = .manualCopy(text: preservedText, reason: reason)
        }
    }

    private func abortWithError(_ message: String) {
        audioCapture.stop(flushRemaining: false)
        hotkeyInterceptor.notifySessionEndedExternally()
        let asr = activeASR
        activeASR = nil
        Task {
            await asr?.cancelSession()
        }
        hudViewModel.resetWaveform()
        hudViewModel.presentation = .error(message: message)
        refreshIdleMenuBarState()
    }

    private func makeASRProvider() -> ASRProvider {
        let cfg = configStore.config
        let creds = configStore.credentials
        switch cfg.asrProvider {
        case .volcengine:
            return VolcengineBigModelASR(
                configuration: VolcengineASRConfiguration(
                    endpoint: cfg.volcengineEndpoint,
                    appKey: creds.volcengineAppKey,
                    accessKey: creds.volcengineAccessKey,
                    resourceId: cfg.volcengineResourceId,
                    hotwords: cfg.customVocabulary
                )
            )
        case .appleNative:
            return AppleNativeASR(localeIdentifier: cfg.appleSpeechLocale)
        }
    }
}
