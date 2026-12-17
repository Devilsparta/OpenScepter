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
    public let switcherViewModel: SwitcherViewModel

    private var hudPanel: FloatingCapsulePanel!
    private var switcherPanel: SwitcherPanel!
    private var sessionActivator: AgentSessionActivator!
    private var statusBarController: StatusBarController!
    private var mainConsoleController: MainConsoleWindowController!

    private let v2GestureRouter = ProtocolV2GestureRouter()
    private var preRollTimeoutTimer: Timer?
    private var activeASR: ASRProvider?
    private var audioFrameContinuation: AsyncStream<Data>.Continuation?
    private var audioSenderTask: Task<Void, Never>?
    private var activeSessionTask: Task<Void, Never>?
    private var activeTargetApp: ForegroundAppInfo?
    private var activeCapturedContext: CapturedFocusContext?
    private var permissionMonitorTimer: Timer?
    private var appActiveObserver: NSObjectProtocol?
    private var isMainConsoleVisible: Bool = false

    // Thread-safe fast flag & scroll wheel accumulator for CGEventTap callback
    private let switcherLock = NSLock()
    private var _isSwitcherActiveFlag: Bool = false
    private var scrollAccumulator: Double = 0
    private var lastScrollStepTime: CFAbsoluteTime = 0
    private var fallbackKeyDownTimes: [ScepterHardwareButton: CFAbsoluteTime] = [:]
    private var fallbackPendingSingleTap: [ScepterHardwareButton: DispatchWorkItem] = [:]
    private var fallbackSequence: UInt64 = 10_000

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
        self.switcherViewModel = SwitcherViewModel()
        self.sessionActivator = AgentSessionActivator(focusBridge: focusBridge)

        setupCallbacks()
        self.hudPanel = FloatingCapsulePanel(viewModel: hudViewModel)
        self.switcherPanel = SwitcherPanel(viewModel: switcherViewModel)
        self.statusBarController = StatusBarController(coordinator: self)
        self.mainConsoleController = MainConsoleWindowController(coordinator: self)

        refreshAllPermissionStates(autoRecover: false)
    }

    deinit {
        preRollTimeoutTimer?.invalidate()
        permissionMonitorTimer?.invalidate()
        if let observer = appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    public func start() {
        applyConfiguration()
        telemetryMonitor.start()
        focusBridge.startForegroundPrewarm()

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
            self?.audioCapture.switchDeviceIfActive(to: newDevice?.uid, deviceName: newDevice?.name)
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

        hudViewModel.onFinishSession = { [weak self] in
            self?.finishActiveSessionFromHUD()
        }

        hudViewModel.onCancelSession = { [weak self] in
            self?.hotkeyInterceptor.notifySessionEndedExternally()
            self?.cancelActiveSession()
        }

        hudViewModel.onDismiss = { [weak self] in
            self?.hudViewModel.presentation = .hidden
        }

        // Switcher overlay lifecycle & closed-loop scroll/key interception
        switcherViewModel.onSelectSession = { [weak self] session in
            guard let self else { return }
            self.setSwitcherActiveFlag(false)
            Task { @MainActor [weak self] in
                guard let self else { return }
                let result = await self.sessionActivator.activate(session: session)
                if result == .appNotFound {
                    self.hudViewModel.anchorRect = nil
                    self.hudViewModel.presentation = .toast(message: "正在打开 \(session.platform.displayName)…")
                }
            }
        }

        switcherViewModel.onSelectWindow = { [weak self] window in
            guard let self else { return }
            self.setSwitcherActiveFlag(false)
            _ = self.sessionActivator.activate(window: window)
        }

        switcherViewModel.onDismiss = { [weak self] in
            self?.setSwitcherActiveFlag(false)
        }

        hotkeyInterceptor.isSwitcherActive = { [weak self] in
            self?.getSwitcherActiveFlag() ?? false
        }

        hotkeyInterceptor.onSwitcherScrollDelta = { [weak self] delta, isContinuous in
            self?.handleSwitcherScrollDelta(delta: delta, isContinuous: isContinuous)
        }

        hotkeyInterceptor.onSwitcherKeyDown = { [weak self] keyCode in
            self?.handleSwitcherKeyDown(keyCode: keyCode) ?? false
        }

        hotkeyInterceptor.onFallbackHardwareKey = { [weak self] button, isDown in
            self?.handleFallbackHardwareKey(button: button, isDown: isDown) ?? false
        }
    }

    private func setSwitcherActiveFlag(_ active: Bool) {
        switcherLock.lock()
        _isSwitcherActiveFlag = active
        if !active {
            scrollAccumulator = 0
            lastScrollStepTime = 0
        }
        switcherLock.unlock()
    }

    private func getSwitcherActiveFlag() -> Bool {
        switcherLock.lock()
        let v = _isSwitcherActiveFlag
        switcherLock.unlock()
        return v
    }

    public func openSwitcher(tab: SwitcherTab) {
        if switcherViewModel.isVisible {
            if switcherViewModel.activeTab == tab {
                switcherViewModel.dismiss()
            } else {
                switcherViewModel.setTab(tab)
            }
            return
        }
        setSwitcherActiveFlag(true)
        switcherViewModel.present(tab: tab)
    }

    private func handleSwitcherScrollDelta(delta: Double, isContinuous: Bool) {
        guard abs(delta) > 0.001 else { return }
        let now = CFAbsoluteTimeGetCurrent()

        switcherLock.lock()
        let stepThreshold: Double = isContinuous ? 18.0 : 1.0
        let minStepInterval: CFTimeInterval = isContinuous ? 0.065 : 0.045

        // Reset accumulator if direction reversed
        if (scrollAccumulator > 0 && delta < 0) || (scrollAccumulator < 0 && delta > 0) {
            scrollAccumulator = 0
        }
        scrollAccumulator += delta

        var stepDirection = 0
        if abs(scrollAccumulator) >= stepThreshold && (now - lastScrollStepTime) >= minStepInterval {
            // Natural scroll down (negative delta) moves selection down (+1); scroll up (positive delta) moves up (-1)
            stepDirection = scrollAccumulator < 0 ? 1 : -1
            scrollAccumulator = 0
            lastScrollStepTime = now
        }
        switcherLock.unlock()

        if stepDirection != 0 {
            Task { @MainActor [weak self] in
                self?.switcherViewModel.moveSelection(by: stepDirection)
            }
        }
    }

    private func handleSwitcherKeyDown(keyCode: UInt16) -> Bool {
        switch keyCode {
        case KeyCodeNames.escape:
            Task { @MainActor [weak self] in self?.switcherViewModel.dismiss() }
            return true
        case KeyCodeNames.returnKey, KeyCodeNames.keypadEnter:
            Task { @MainActor [weak self] in self?.switcherViewModel.confirmSelection() }
            return true
        case KeyCodeNames.tab, KeyCodeNames.leftArrow, KeyCodeNames.rightArrow:
            Task { @MainActor [weak self] in self?.switcherViewModel.toggleTab() }
            return true
        case KeyCodeNames.upArrow:
            Task { @MainActor [weak self] in self?.switcherViewModel.moveSelection(by: -1) }
            return true
        case KeyCodeNames.downArrow:
            Task { @MainActor [weak self] in self?.switcherViewModel.moveSelection(by: 1) }
            return true
        default:
            return false
        }
    }

    /// Keyboard-channel fallback for F17(64)/F18(79)/F19(80)/F20(90) when Protocol v2 HID is not driving them.
    private func handleFallbackHardwareKey(button: ScepterHardwareButton, isDown: Bool) -> Bool {
        let now = CFAbsoluteTimeGetCurrent()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let holdSec = Double(self.configStore.config.holdThresholdMs) / 1000.0
            self.fallbackSequence += 1
            let seq = self.fallbackSequence

            if isDown {
                self.fallbackKeyDownTimes[button] = now
                self.handleProtocolV2Gesture(ScepterKeyGestureEvent(button: button, gesture: .trigger, sequence: seq, isSynthetic: true))
            } else {
                let elapsed = now - (self.fallbackKeyDownTimes[button] ?? now)
                self.fallbackKeyDownTimes[button] = nil
                if elapsed >= holdSec {
                    self.handleProtocolV2Gesture(ScepterKeyGestureEvent(button: button, gesture: .longStart, sequence: seq, isSynthetic: true))
                    self.handleProtocolV2Gesture(ScepterKeyGestureEvent(button: button, gesture: .longEnd, sequence: seq + 1, isSynthetic: true))
                } else if let pending = self.fallbackPendingSingleTap[button] {
                    pending.cancel()
                    self.fallbackPendingSingleTap[button] = nil
                    self.handleProtocolV2Gesture(ScepterKeyGestureEvent(button: button, gesture: .double, sequence: seq, isSynthetic: true))
                } else {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.fallbackPendingSingleTap[button] = nil
                        self.fallbackSequence += 1
                        self.handleProtocolV2Gesture(ScepterKeyGestureEvent(button: button, gesture: .single, sequence: self.fallbackSequence, isSynthetic: true))
                    }
                    self.fallbackPendingSingleTap[button] = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
                }
            }
        }
        return true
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
        case .trigger, .longStart:
            lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: true)
        case .longEnd:
            lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: false)
        case .single, .double:
            lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                self?.lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: false)
            }
        }

        let cfg = configStore.config
        guard cfg.isEnabled else { return }

        // 2. Closed-loop hardware control while SwitcherPanel is active
        if switcherViewModel.isVisible {
            switch (event.button, event.gesture) {
            case (.wheel, .single), (.buttonB, .single):
                switcherViewModel.confirmSelection()
            case (.wheel, .double):
                switcherViewModel.toggleTab()
            case (.buttonC, .single):
                switcherViewModel.dismiss()
            default:
                break
            }
            return
        }

        let commands = v2GestureRouter.handle(
            event: event,
            bindings: cfg.resolvedHardwareBindings()
        )

        for command in commands {
            executeV2Command(command, sourceKeyCode: keyCode)
        }
    }

    private func executeV2Command(_ command: ProtocolV2GestureCommand, sourceKeyCode: UInt16) {
        switch command {
        case .armPreRoll(let timeoutSeconds):
            beginPreRoll()
            schedulePreRollTimeout(seconds: timeoutSeconds, releaseKeyCode: sourceKeyCode)

        case .cancelPreRollTimeout:
            cancelPreRollTimeoutTimer()

        case .cancelPreRollSilently:
            cancelPreRollTimeoutTimer()
            cancelPreRollSilently()

        case .startHoldDictation(let includePreRoll):
            startDictationSession(isTapMode: false, includePreRoll: includePreRoll, sourceKeyCode: sourceKeyCode)

        case .startTapDictation(let includePreRoll):
            startDictationSession(isTapMode: true, includePreRoll: includePreRoll, sourceKeyCode: sourceKeyCode)

        case .finishDictation:
            finishDictationSession()

        case .startHoldMouthpiece(let includePreRoll):
            startMouthpieceSession(isHoldMode: true, includePreRoll: includePreRoll, sourceKeyCode: sourceKeyCode)

        case .startTapMouthpiece(let includePreRoll):
            startMouthpieceSession(isHoldMode: false, includePreRoll: includePreRoll, sourceKeyCode: sourceKeyCode)

        case .finishMouthpiece:
            finishMouthpieceSession()

        case .postDoubleTapSelectAll:
            _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyA, flags: .maskCommand)

        case .postCompanionKey(let code, let commandFlag, let optionFlag):
            var flags: CGEventFlags = []
            if commandFlag { flags.insert(.maskCommand) }
            if optionFlag { flags.insert(.maskAlternate) }
            _ = focusBridge.postKeyPress(keyCode: code, flags: flags)

        case .postShortcut(let shortcut):
            _ = focusBridge.postKeyPress(keyCode: shortcut.keyCode, flags: shortcut.cgEventFlags)

        case .openAISessionSwitcher:
            openSwitcher(tab: .aiSessions)

        case .openWindowSwitcher:
            openSwitcher(tab: .windows)
        }
    }

    private func schedulePreRollTimeout(seconds: TimeInterval, releaseKeyCode: UInt16) {
        cancelPreRollTimeoutTimer()
        preRollTimeoutTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let cmds = self.v2GestureRouter.handlePreRollTimeout()
                if !cmds.isEmpty {
                    self.lastHardwareKeyPulse = HardwareKeyPulse(keyCode: releaseKeyCode, isDown: false)
                    for cmd in cmds {
                        self.executeV2Command(cmd, sourceKeyCode: releaseKeyCode)
                    }
                }
            }
        }
    }

    private func cancelPreRollTimeoutTimer() {
        preRollTimeoutTimer?.invalidate()
        preRollTimeoutTimer = nil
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
            cancelPreRollTimeoutTimer()
            v2GestureRouter.activeOrigin = swapped ? .tapDictation : .holdDictation
            startDictationSession(isTapMode: swapped, includePreRoll: true)
        case .finishDictation:
            v2GestureRouter.reset()
            finishDictationSession()
        case .enterMouthpiece:
            cancelPreRollTimeoutTimer()
            v2GestureRouter.activeOrigin = swapped ? .holdMouthpiece : .tapMouthpiece
            startMouthpieceSession(isHoldMode: swapped, includePreRoll: true)
        case .finishMouthpiece:
            v2GestureRouter.reset()
            finishMouthpieceSession()
        case .cancelActiveSession:
            v2GestureRouter.reset()
            cancelActiveSession()
        }
    }

    private func finishActiveSessionFromHUD() {
        let currentOrigin = v2GestureRouter.activeOrigin
        v2GestureRouter.reset()
        hotkeyInterceptor.notifySessionEndedExternally()
        cancelPreRollTimeoutTimer()

        switch currentOrigin {
        case .tapMouthpiece, .holdMouthpiece:
            finishMouthpieceSession()
        case .tapDictation, .holdDictation:
            finishDictationSession()
        case .none:
            if menuBarState == .mouthpiece {
                finishMouthpieceSession()
            } else if menuBarState == .dictation {
                finishDictationSession()
            }
        }
    }

    private func beginPreRoll() {
        telemetryMonitor.setVoiceSleepInhibit(active: true)
        let activeDev = deviceManager.activeDevice
        do {
            try audioCapture.startPreRoll(
                deviceUID: activeDev?.uid,
                deviceName: activeDev?.name
            ) { [weak self] level in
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
        telemetryMonitor.setVoiceSleepInhibit(active: false)
        hudViewModel.resetWaveform()
        refreshIdleMenuBarState()
    }

    // MARK: - Strict FIFO Audio Frame Pipeline

    private func resetAudioSenderPipeline() {
        audioFrameContinuation?.finish()
        audioFrameContinuation = nil
        audioSenderTask?.cancel()
        audioSenderTask = nil
    }

    private func startAudioSenderPipeline(for asr: ASRProvider) -> AsyncStream<Data>.Continuation {
        resetAudioSenderPipeline()
        var capturedContinuation: AsyncStream<Data>.Continuation!
        let stream = AsyncStream<Data>(bufferingPolicy: .unbounded) { continuation in
            capturedContinuation = continuation
        }
        audioFrameContinuation = capturedContinuation
        audioSenderTask = Task {
            for await pcmFrame in stream {
                if Task.isCancelled { break }
                try? await asr.sendAudioFrame(pcmFrame)
            }
        }
        return capturedContinuation
    }

    // MARK: - Dictation Flow

    private func startDictationSession(
        isTapMode: Bool? = nil,
        includePreRoll: Bool = true,
        sourceKeyCode: UInt16? = nil
    ) {
        cancelPreRollTimeoutTimer()
        activeSessionTask?.cancel()
        resetAudioSenderPipeline()
        activeCapturedContext = nil
        activeTargetApp = focusBridge.currentForegroundApp()
        // Capture & lock focused input field rect for above-input streaming HUD anchoring
        hudViewModel.anchorRect = focusBridge.queryFocusedElementScreenRect()
        menuBarState = .dictation
        telemetryMonitor.setVoiceSleepInhibit(active: true)

        let keyName = triggerDisplayLabel(for: sourceKeyCode ?? configStore.config.triggerKeyCode)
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

                let frameContinuation = self.startAudioSenderPipeline(for: asr)
                let activeDev = self.deviceManager.activeDevice
                try self.audioCapture.startStreaming(
                    deviceUID: activeDev?.uid,
                    deviceName: activeDev?.name,
                    includePreRoll: includePreRoll,
                    onFrame: { pcmFrame in
                        frameContinuation.yield(pcmFrame)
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
        cancelPreRollTimeoutTimer()
        audioCapture.stop(flushRemaining: true)
        audioFrameContinuation?.finish()
        audioFrameContinuation = nil
        let pendingSender = audioSenderTask
        audioSenderTask = nil

        telemetryMonitor.setVoiceSleepInhibit(active: false)
        menuBarState = .processing
        let asr = activeASR
        let targetApp = activeTargetApp ?? focusBridge.currentForegroundApp()
        activeASR = nil

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            do {
                await pendingSender?.value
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

                await self.deliverTextToFocus(
                    finalText,
                    targetPID: targetApp.processIdentifier,
                    replaceWholeField: false
                )
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    // MARK: - Mouthpiece Flow

    private func startMouthpieceSession(
        isHoldMode: Bool? = nil,
        includePreRoll: Bool = true,
        sourceKeyCode: UInt16? = nil
    ) {
        cancelPreRollTimeoutTimer()
        activeSessionTask?.cancel()
        resetAudioSenderPipeline()
        menuBarState = .mouthpiece
        telemetryMonitor.setVoiceSleepInhibit(active: true)

        let keyName = triggerDisplayLabel(for: sourceKeyCode ?? configStore.config.triggerKeyCode)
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
            // Capture & lock focused input field rect after AX prewarm
            self.hudViewModel.anchorRect = self.focusBridge.queryFocusedElementScreenRect()
            let capturedCount = captured.sourceText?.count

            self.hudViewModel.presentation = .mouthpieceRecording(
                appName: captured.app.name,
                captureScope: captured.captureScope,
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
                                appName: captured.app.name,
                                captureScope: captured.captureScope,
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

                let frameContinuation = self.startAudioSenderPipeline(for: asr)
                let activeDev = self.deviceManager.activeDevice
                try self.audioCapture.startStreaming(
                    deviceUID: activeDev?.uid,
                    deviceName: activeDev?.name,
                    includePreRoll: includePreRoll,
                    onFrame: { pcmFrame in
                        frameContinuation.yield(pcmFrame)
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
        cancelPreRollTimeoutTimer()
        audioCapture.stop(flushRemaining: true)
        audioFrameContinuation?.finish()
        audioFrameContinuation = nil
        let pendingSender = audioSenderTask
        audioSenderTask = nil

        telemetryMonitor.setVoiceSleepInhibit(active: false)
        menuBarState = .processing

        let asr = activeASR
        activeASR = nil
        let captured = activeCapturedContext ?? CapturedFocusContext(
            app: focusBridge.currentForegroundApp(),
            sourceText: nil,
            usedAutoSelectAll: false,
            captureScope: FocusCaptureScope.none
        )
        let targetPID = captured.app.processIdentifier
        let capturedCount = captured.sourceText?.count
        let shouldReplaceWholeField = captured.captureScope.shouldReplaceWholeFieldOnWriteBack

        hudViewModel.presentation = .mouthpieceThinking(
            capturedCharCount: capturedCount,
            streamingOutput: ""
        )

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            do {
                await pendingSender?.value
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

                await self.deliverTextToFocus(
                    rewritten,
                    targetPID: targetPID,
                    replaceWholeField: shouldReplaceWholeField
                )
            } catch is CancellationError {
                self.hudViewModel.presentation = .hidden
                self.refreshIdleMenuBarState()
            } catch {
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    private func triggerDisplayLabel(for keyCode: UInt16) -> String {
        switch keyCode {
        case 64: return "按键 A"
        case 79: return "按键 B"
        case 80: return "按键 C"
        case 90: return "滚轮"
        default: return KeyCodeNames.name(for: keyCode)
        }
    }

    private func cancelActiveSession() {
        cancelPreRollTimeoutTimer()
        v2GestureRouter.reset()
        activeSessionTask?.cancel()
        activeSessionTask = nil
        resetAudioSenderPipeline()
        audioCapture.stop(flushRemaining: false)
        telemetryMonitor.setVoiceSleepInhibit(active: false)
        let asr = activeASR
        activeASR = nil
        Task {
            await asr?.cancelSession()
        }
        hudViewModel.resetWaveform()
        hudViewModel.presentation = .hidden
        refreshIdleMenuBarState()
    }

    private func deliverTextToFocus(
        _ text: String,
        targetPID: pid_t?,
        replaceWholeField: Bool
    ) async {
        let outcome = await focusBridge.writeBack(
            text: text,
            expectedTargetPID: targetPID,
            replaceWholeField: replaceWholeField
        )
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
        cancelPreRollTimeoutTimer()
        v2GestureRouter.reset()
        resetAudioSenderPipeline()
        audioCapture.stop(flushRemaining: false)
        telemetryMonitor.setVoiceSleepInhibit(active: false)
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
