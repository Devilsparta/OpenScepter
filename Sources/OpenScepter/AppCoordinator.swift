import AVFoundation
import Cocoa
import Combine
import OpenScepterCore

public struct HardwareKeyPulse: Equatable {
    public let keyCode: UInt16
    public let isDown: Bool
    public let token: UUID

    public init(keyCode: UInt16, isDown: Bool, token: UUID = UUID()) {
        self.keyCode = keyCode
        self.isDown = isDown
        self.token = token
    }
}

@MainActor
public final class AppCoordinator: ObservableObject {
    @Published public private(set) var menuBarState: MenuBarVisualState = .idle
    @Published public private(set) var isMicrophoneAuthorized: Bool = false
    @Published public private(set) var isAccessibilityAuthorized: Bool = false
    @Published public private(set) var isInputMonitoringAuthorized: Bool = false
    @Published public private(set) var isResettingAccessibility: Bool = false
    @Published public private(set) var lastHardwareKeyPulse: HardwareKeyPulse?

    public var allPermissionsReady: Bool {
        isMicrophoneAuthorized && isAccessibilityAuthorized && isInputMonitoringAuthorized
    }

    public let configStore: ConfigStore
    public let historyStore: HistoryStore
    public let deviceManager: AudioDeviceManager
    public let telemetryMonitor: DeviceTelemetryMonitor
    public let audioCapture: AudioCaptureService
    public let hotkeyInterceptor: HotkeyInterceptor
    public let focusBridge: FocusTextBridge
    public let hudViewModel: HUDViewModel

    private var hudPanel: FloatingCapsulePanel!
    private var statusBarController: StatusBarController!
    private var mainConsoleController: MainConsoleWindowController!

    private enum ActiveRecordingOrigin {
        case none
        case holdDictation
        case tapDictation
        case holdMouthpiece
        case tapMouthpiece

        var isTapSession: Bool {
            self == .tapDictation || self == .tapMouthpiece
        }

        var isHoldSession: Bool {
            self == .holdDictation || self == .holdMouthpiece
        }
    }

    private var activeASR: ASRProvider?
    private var activeSessionTask: Task<Void, Never>?
    private var activeTargetApp: ForegroundAppInfo?
    private var activeCapturedContext: CapturedFocusContext?
    private var activeRecordingOrigin: ActiveRecordingOrigin = .none
    private var permissionMonitorTimer: Timer?
    private var appActiveObserver: NSObjectProtocol?
    private var isMainConsoleVisible: Bool = false

    public init() {
        self.configStore = ConfigStore()
        self.historyStore = HistoryStore()
        self.deviceManager = AudioDeviceManager(
            preferredKeyword: configStore.config.preferredMicrophoneKeyword,
            manuallySelectedUID: configStore.config.selectedMicrophoneUID
        )
        self.telemetryMonitor = DeviceTelemetryMonitor()
        self.audioCapture = AudioCaptureService()
        self.hotkeyInterceptor = HotkeyInterceptor(
            triggerKeyCode: configStore.config.triggerKeyCode,
            holdThresholdMs: configStore.config.holdThresholdMs,
            doubleTapAvoidanceEnabled: configStore.config.doubleTapAvoidanceEnabled,
            doubleTapAvoidanceMs: configStore.config.doubleTapAvoidanceMs,
            swapHoldAndTapActions: configStore.config.swapHoldAndTapActions
        )
        self.focusBridge = FocusTextBridge()
        self.hudViewModel = HUDViewModel()

        setupCallbacks()
        self.hudPanel = FloatingCapsulePanel(viewModel: hudViewModel)
        self.statusBarController = StatusBarController(coordinator: self)
        self.mainConsoleController = MainConsoleWindowController(coordinator: self)

        refreshAllPermissionStates(autoRecover: false)
    }

    deinit {
        permissionMonitorTimer?.invalidate()
        if let observer = appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func start() {
        applyConfiguration()
        telemetryMonitor.start()

        installAppActivationObserver()
        refreshAllPermissionStates(autoRecover: true)
        updatePermissionPollingSchedule()

        // Auto-open main console on launch if permissions are incomplete or API keys are both empty
        // (prevents users on notch Macs from losing track of the menu bar icon on first launch).
        let creds = configStore.credentials
        let hasNoKeys = creds.volcengineAccessKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && creds.llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !allPermissionsReady || hasNoKeys {
            showMainConsole(tab: .home)
        }
    }

    public func setMainConsoleVisible(_ visible: Bool) {
        isMainConsoleVisible = visible
        if visible {
            refreshAllPermissionStates(autoRecover: true)
        }
        updatePermissionPollingSchedule()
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
            doubleTapAvoidanceEnabled: cfg.doubleTapAvoidanceEnabled,
            doubleTapAvoidanceMs: cfg.doubleTapAvoidanceMs,
            swapHoldAndTapActions: cfg.swapHoldAndTapActions,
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

    public func showMainConsole(tab: ConsoleNavItem? = nil) {
        mainConsoleController.show(tab: tab)
    }

    // MARK: - Live Native Permission Flows & Self-Healing

    public func refreshAllPermissionStates(autoRecover: Bool = true) {
        let prevAX = isAccessibilityAuthorized
        let prevInput = isInputMonitoringAuthorized

        let micOK = AudioCaptureService.authorizationStatus() == .authorized
        let axOK = hotkeyInterceptor.refreshAccessibilityStatus() == .granted
        let inputOK = DeviceTelemetryMonitor.isInputMonitoringGranted()

        if isMicrophoneAuthorized != micOK { isMicrophoneAuthorized = micOK }
        if isAccessibilityAuthorized != axOK { isAccessibilityAuthorized = axOK }
        if isInputMonitoringAuthorized != inputOK { isInputMonitoringAuthorized = inputOK }

        if autoRecover {
            if axOK && (!hotkeyInterceptor.isTapRunning || !prevAX) {
                _ = hotkeyInterceptor.start()
            }
            if inputOK && (!prevInput || !telemetryMonitor.isHIDTelemetryConnected) {
                telemetryMonitor.restartHIDManager()
                telemetryMonitor.refreshAll()
            } else if axOK && !prevAX {
                telemetryMonitor.restartHIDIfNeeded()
                telemetryMonitor.refreshAll()
            }
        }

        refreshIdleMenuBarState()
        updatePermissionPollingSchedule()
    }

    public func requestMicrophoneAuthorization() {
        switch AudioCaptureService.authorizationStatus() {
        case .authorized:
            refreshAllPermissionStates(autoRecover: true)
        case .notDetermined:
            Task { @MainActor [weak self] in
                let granted = await AudioCaptureService.requestMicrophonePermission()
                guard let self else { return }
                self.isMicrophoneAuthorized = granted
                self.refreshAllPermissionStates(autoRecover: true)
            }
        case .denied, .restricted:
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                NSWorkspace.shared.open(url)
            }
        @unknown default:
            break
        }
    }

    /// Triggers macOS native Accessibility sheet first; only falls back to opening System Settings
    /// after 0.4s if the system did not present a native dialog (so we never bury the native prompt).
    public func requestAndOpenAccessibilitySettings() {
        let alreadyTrusted = hotkeyInterceptor.requestAccessibilityPermission(prompt: true)
        if alreadyTrusted {
            refreshAllPermissionStates(autoRecover: true)
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.refreshAllPermissionStates(autoRecover: true)
            guard !self.isAccessibilityAuthorized else { return }
            // If OpenScepter is still frontmost active, macOS did not take focus with a native prompt.
            if NSApp.isActive,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Resets stale TCC Accessibility cache for `com.openscepter.app` (e.g. after switching from
    /// ad-hoc `cdhash` signing to persistent certificate signing) and re-prompts cleanly.
    public func resetAndReauthorizeAccessibility() {
        guard !isResettingAccessibility else { return }
        isResettingAccessibility = true

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let bundleID = Bundle.main.bundleIdentifier ?? "com.openscepter.app"
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", "Accessibility", bundleID]
            try? process.run()
            process.waitUntilExit()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                self.isResettingAccessibility = false
                self.requestAndOpenAccessibilitySettings()
            }
        }
    }

    public func requestInputMonitoringAuthorization() {
        telemetryMonitor.requestInputMonitoringPermission()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
            guard let self else { return }
            self.refreshAllPermissionStates(autoRecover: true)
            if !self.isInputMonitoringAuthorized,
               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Cleanly relaunches OpenScepter.app so macOS refreshes Input Monitoring entitlements on the process handle.
    public func relaunchApp() {
        saveConfiguration()
        let appPath: String
        if Bundle.main.bundlePath.hasSuffix(".app") {
            appPath = Bundle.main.bundlePath
        } else {
            appPath = "/Applications/OpenScepter.app"
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.35; open \"$1\"", "_", appPath]
        try? proc.run()
        NSApp.terminate(nil)
    }

    public func retryStartInterceptor() {
        refreshAllPermissionStates(autoRecover: true)
        if hotkeyInterceptor.start() {
            telemetryMonitor.restartHIDIfNeeded()
            refreshIdleMenuBarState()
            hudViewModel.presentation = .toast(message: "辅助功能权限已就绪，开始监听硬件按键")
        } else {
            menuBarState = .needsPermission
            hudViewModel.presentation = .error(message: "尚未获得辅助功能权限，请在系统设置中勾选 OpenScepter。")
        }
    }

    // MARK: - Wiring & 0.6s Reactive Permission Polling

    private func installAppActivationObserver() {
        appActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshAllPermissionStates(autoRecover: true)
            }
        }
    }

    private func updatePermissionPollingSchedule() {
        let shouldPoll = !allPermissionsReady || isMainConsoleVisible
        if shouldPoll {
            if permissionMonitorTimer == nil {
                permissionMonitorTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.refreshAllPermissionStates(autoRecover: true)
                    }
                }
            }
        } else {
            permissionMonitorTimer?.invalidate()
            permissionMonitorTimer = nil
        }
    }

    private func setupCallbacks() {
        deviceManager.onActiveDeviceChanged = { [weak self] newDevice in
            self?.audioCapture.switchDeviceIfActive(to: newDevice?.id)
            self?.telemetryMonitor.refreshAll()
        }

        telemetryMonitor.onOfficialClientQuitReprobe = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.deviceManager.refreshDevices()
                self.refreshAllPermissionStates(autoRecover: true)
            }
        }

        telemetryMonitor.onHardwareGesture = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleProtocolV2Gesture(event)
            }
        }

        hotkeyInterceptor.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                self?.handleHotkeyAction(action)
            }
        }

        hotkeyInterceptor.onHardwareKeyActivity = { [weak self] keyCode, isDown in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: isDown)
                if isDown {
                    self.telemetryMonitor.notifyHardwareActivity()
                }
            }
        }

        hudViewModel.onCopyResult = { [weak self] text in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            self?.hudViewModel.copiedFeedback = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) {
                self?.hudViewModel.copiedFeedback = false
                self?.hudViewModel.presentation = .hidden
            }
        }

        hudViewModel.onCancelSession = { [weak self] in
            self?.hotkeyInterceptor.notifySessionEndedExternally()
            self?.cancelActiveSession()
        }

        hudViewModel.onDismiss = { [weak self] in
            self?.hudViewModel.presentation = .hidden
        }
    }

    private func refreshIdleMenuBarState() {
        if !isAccessibilityAuthorized {
            menuBarState = .needsPermission
        } else if !configStore.config.isEnabled {
            menuBarState = .paused
        } else {
            menuBarState = .idle
        }
    }

    // MARK: - Protocol v2 Hardware Gesture Closed-Loop (Report ID 0x04)

    private func handleProtocolV2Gesture(_ event: ScepterKeyGestureEvent) {
        // 1. Always drive 3D stage physical press & rebound feedback immediately.
        let keyCode = event.button.virtualKeyCode
        switch event.gesture {
        case .longStart:
            lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: true)
        case .longEnd:
            lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: false)
        case .single, .double, .trigger:
            lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                self?.lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: false)
            }
        }

        let cfg = configStore.config
        guard cfg.isEnabled else { return }

        let primaryButton = ScepterHardwareButton.from(triggerKeyCode: cfg.triggerKeyCode)

        // 2. Primary hardware voice button routing
        if event.button == primaryButton {
            switch event.gesture {
            case .longStart:
                if activeRecordingOrigin == .none {
                    if cfg.swapHoldAndTapActions {
                        activeRecordingOrigin = .holdMouthpiece
                        startMouthpieceSession(isHoldMode: true)
                    } else {
                        activeRecordingOrigin = .holdDictation
                        startDictationSession(isTapMode: false)
                    }
                } else if activeRecordingOrigin == .tapMouthpiece {
                    activeRecordingOrigin = .none
                    finishMouthpieceSession()
                } else if activeRecordingOrigin == .tapDictation {
                    activeRecordingOrigin = .none
                    finishDictationSession()
                }

            case .longEnd:
                if activeRecordingOrigin == .holdDictation {
                    activeRecordingOrigin = .none
                    finishDictationSession()
                } else if activeRecordingOrigin == .holdMouthpiece {
                    activeRecordingOrigin = .none
                    finishMouthpieceSession()
                }

            case .single, .trigger:
                if activeRecordingOrigin == .tapMouthpiece {
                    activeRecordingOrigin = .none
                    finishMouthpieceSession()
                } else if activeRecordingOrigin == .tapDictation {
                    activeRecordingOrigin = .none
                    finishDictationSession()
                } else if activeRecordingOrigin == .none {
                    if cfg.swapHoldAndTapActions {
                        activeRecordingOrigin = .tapDictation
                        startDictationSession(isTapMode: true)
                    } else {
                        activeRecordingOrigin = .tapMouthpiece
                        startMouthpieceSession(isHoldMode: false)
                    }
                }

            case .double:
                // Preserve classic hardware double-click ⌘A select-all muscle memory on Button A.
                if event.button == .buttonA && cfg.doubleTapAvoidanceEnabled {
                    _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyA, flags: .maskCommand)
                }
            }
            return
        }

        // 3. Companion shortcut actions on non-primary buttons (Button B / Button C)
        guard cfg.enableCompanionButtons else { return }
        switch event.button {
        case .buttonB:
            if event.gesture == .single {
                _ = focusBridge.postKeyPress(keyCode: 36) // Return
            } else if event.gesture == .double {
                _ = focusBridge.postKeyPress(keyCode: 36, flags: .maskAlternate) // Option + Return
            }
        case .buttonC:
            if event.gesture == .single {
                _ = focusBridge.postKeyPress(keyCode: 51) // Delete / Backspace
            } else if event.gesture == .double {
                _ = focusBridge.postKeyPress(keyCode: 6, flags: .maskCommand) // ⌘Z Undo
            }
        case .buttonA, .wheel:
            break
        }
    }

    // MARK: - Hotkey Action Pipeline (CGEventTap Keyboard Channel)

    private func handleHotkeyAction(_ action: HotkeyAction) {
        let swapped = configStore.config.swapHoldAndTapActions
        switch action {
        case .startPreRoll:
            beginPreRoll()
        case .cancelPreRollSilently:
            cancelPreRollSilently()
        case .enterDictation:
            activeRecordingOrigin = swapped ? .tapDictation : .holdDictation
            startDictationSession(isTapMode: swapped)
        case .finishDictation:
            activeRecordingOrigin = .none
            finishDictationSession()
        case .enterMouthpiece:
            activeRecordingOrigin = swapped ? .holdMouthpiece : .tapMouthpiece
            startMouthpieceSession(isHoldMode: swapped)
        case .finishMouthpiece:
            activeRecordingOrigin = .none
            finishMouthpieceSession()
        case .cancelActiveSession:
            activeRecordingOrigin = .none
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

    // MARK: - Dictation Flow

    private func startDictationSession(isTapMode: Bool? = nil) {
        activeSessionTask?.cancel()
        activeCapturedContext = nil
        activeTargetApp = focusBridge.currentForegroundApp()
        menuBarState = .dictation

        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)
        let tapMode = isTapMode ?? configStore.config.swapHoldAndTapActions
        hudViewModel.presentation = .dictation(partialText: "", keyName: keyName, isTapMode: tapMode)

        let asr = makeASRProvider()
        activeASR = asr

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            let micGranted = await AudioCaptureService.requestMicrophonePermission()
            self.isMicrophoneAuthorized = micGranted
            guard micGranted else {
                self.abortWithError(AudioCaptureError.microphonePermissionDenied.localizedDescription)
                return
            }

            do {
                try await asr.startSession(
                    onPartial: { [weak self] text in
                        Task { @MainActor [weak self] in
                            guard let self, self.menuBarState == .dictation else { return }
                            self.hudViewModel.presentation = .dictation(
                                partialText: text,
                                keyName: keyName,
                                isTapMode: tapMode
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
                    onFrame: { [weak self] pcmFrame in
                        Task { @MainActor [weak self] in
                            guard let provider = self?.activeASR else { return }
                            try? await provider.sendAudioFrame(pcmFrame)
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
        let targetApp = activeTargetApp ?? focusBridge.currentForegroundApp()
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

                self.historyStore.append(
                    HistoryRecord(
                        kind: .dictation,
                        appName: targetApp.name,
                        resultText: finalText
                    )
                )

                await self.deliverTextToFocus(finalText, targetPID: targetApp.processIdentifier)
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    // MARK: - Mouthpiece Flow

    private func startMouthpieceSession(isHoldMode: Bool? = nil) {
        activeSessionTask?.cancel()
        menuBarState = .mouthpiece
        let keyName = KeyCodeNames.name(for: configStore.config.triggerKeyCode)
        let holdMode = isHoldMode ?? configStore.config.swapHoldAndTapActions
        let cfg = configStore.config

        activeSessionTask = Task { [weak self] in
            guard let self else { return }

            let micGranted = await AudioCaptureService.requestMicrophonePermission()
            self.isMicrophoneAuthorized = micGranted
            guard micGranted else {
                self.abortWithError(AudioCaptureError.microphonePermissionDenied.localizedDescription)
                return
            }

            let captured = await self.focusBridge.captureContextForMouthpiece(
                autoSelectAllEnabled: cfg.autoSelectAllEnabled,
                autoSelectAllBundleIDs: cfg.autoSelectAllBundleIDs
            )
            self.activeCapturedContext = captured
            self.activeTargetApp = captured.app
            let capturedCount = captured.sourceText?.count

            self.hudViewModel.presentation = .mouthpieceRecording(
                capturedCharCount: capturedCount,
                partialInstruction: "",
                keyName: keyName,
                isHoldMode: holdMode
            )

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
                                keyName: keyName,
                                isHoldMode: holdMode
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
                    onFrame: { [weak self] pcmFrame in
                        Task { @MainActor [weak self] in
                            guard let provider = self?.activeASR else { return }
                            try? await provider.sendAudioFrame(pcmFrame)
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
        let targetPID = captured.app.processIdentifier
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

                self.historyStore.append(
                    HistoryRecord(
                        kind: .mouthpiece,
                        appName: captured.app.name,
                        sourceText: captured.sourceText,
                        voiceInstruction: instruction,
                        resultText: rewritten
                    )
                )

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
        activeRecordingOrigin = .none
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
        activeRecordingOrigin = .none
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
