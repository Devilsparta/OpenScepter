import AVFoundation
import Cocoa
import Combine
import OpenScepterCore
import os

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

    @Published public private(set) var isWhisPromptHardwareConnected = false
    let micPreview = MicrophoneLevelPreviewer()

    public var isKeyboardFirstMode: Bool {
        configStore.config.isKeyboardFirstMode(isHardwareConnected: isWhisPromptHardwareConnected)
    }

    public var effectiveTriggerKeyCode: UInt16 {
        configStore.config.effectiveTriggerKeyCode(isHardwareConnected: isWhisPromptHardwareConnected)
    }

    var triggerLabel: String { triggerDisplayLabel(for: effectiveTriggerKeyCode) }

    var swapHoldAndTap: Bool {
        let cfg = configStore.config
        return isKeyboardFirstMode ? cfg.keyboardInput.swapHoldAndTapActions : cfg.swapHoldAndTapActions
    }

    var selectedMicrophoneUID: String? {
        let cfg = configStore.config
        return isKeyboardFirstMode ? cfg.keyboardInput.microphoneUID : cfg.selectedMicrophoneUID
    }

    public var allPermissionsReady: Bool {
        if isKeyboardFirstMode {
            return isMicrophoneAuthorized && isAccessibilityAuthorized
        }
        return isMicrophoneAuthorized && isAccessibilityAuthorized && isInputMonitoringAuthorized
    }

    public let configStore: ConfigStore
    public let historyStore: HistoryStore
    public let vocabMemoryStore: VocabularyMemoryStore
    public let deviceManager: AudioDeviceManager
    public let telemetryMonitor: DeviceTelemetryMonitor
    public let audioCapture: AudioCaptureService
    public let hotkeyInterceptor: HotkeyInterceptor
    public let focusBridge: FocusTextBridge
    public let hudViewModel: HUDViewModel
    public let switcherViewModel: SwitcherViewModel

    private var hudPanel: FloatingCapsulePanel!
    private var switcherPanel: SwitcherPanel!
    private let completionPanel = CompletionToastPanel()
    private var completionPolling: Task<Void, Never>?
    private var nativePolling: Task<Void, Never>?
    private let nativePromptMonitor = NativeAgentPromptMonitor()
    private var dismissedNativePromptIDs = Set<String>()
    private var pendingLookups = [String: AgentHookRequest]()
    private var terminalObserver: NSObjectProtocol?
    private var toastWheel = ToastWheelStepGate()
    private var lastToastHID: TimeInterval?
    private var deferredNotices: [AgentCompletionNotice] = []
    private var knownSessions: [String: AgentSessionItem] = [:]
    private var toastPress: [ScepterHardwareButton: String] = [:]
    private let stability = CompletionStabilityController()
    private var completionDedupe = CompletionDeduplicator()
    private let hookManager = AgentHookSetupManager()
    private var preparedHookHelper = false
    @Published private(set) var installedHooks: Set<AgentPlatform> = []
    @Published private(set) var hookError: String?
    private var hookWindow: NSWindow?
    private lazy var hookServer = AgentHookServer(
        receive: { [weak self] request in
            DispatchQueue.main.async { self?.receiveHook(request) }
        }, cancel: { [weak self] id in
            DispatchQueue.main.async { self?.removeHook(id) }
        })
    private var sessionActivator: AgentSessionActivator!
    private var statusBarController: StatusBarController!
    private var mainConsoleController: MainConsoleWindowController!

    private let v2GestureRouter = ProtocolV2GestureRouter()
    private var preRollTimeoutTimer: Timer?
    private var activeASR: ASRProvider?
    private var activeRecordingSessionID: UUID? = nil
    private var audioSessionGeneration: UInt64 = 0
    private var audioFrameContinuation: AsyncStream<Data>.Continuation?
    private var audioSenderTask: Task<Void, Never>?
    private var activeSessionTask: Task<Void, Never>?
    public static let skillPreselectTimeoutSeconds: TimeInterval = 6.0

    private var activeTargetApp: ForegroundAppInfo?
    private var dictationSkillSelector: DictationSkillSelector?
    private var preRollSkillSelector: DictationSkillSelector?
    private var preselectedSkillSelector: DictationSkillSelector?
    private var isSkillPreselectActive: Bool = false
    private var skillPreselectDismissTimer: Timer?
    private var chordedSkillTracker = ChordedSkillGestureTracker()
    private var isKeyboardF17PreRollActive: Bool = false
    private var activeDictationHUDMeta: (
        partialText: String,
        keyName: String,
        isTapMode: Bool,
        micLabel: String,
        isHandsetMic: Bool,
        baseEngineLabel: String
    )?
    private var mouthpieceRecording: (
        selector: DictationSkillSelector, partialInstruction: String, keyName: String, holdMode: Bool,
        badge: (micLabel: String, isHandsetMic: Bool, engineLabel: String)
    )?
    private var activeCapturedContext: CapturedFocusContext?
    private var permissionMonitorTimer: Timer?
    private var appActiveObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var isMainConsoleVisible: Bool = false
    private var cancellables = Set<AnyCancellable>()

    // Thread-safe fast flags & scroll wheel quantizer for IOHID & CGEventTap callbacks
    private let switcherLock = NSLock()
    private var _isSwitcherActiveFlag: Bool = false
    private var _isHIDTelemetryConnectedFlag: Bool = false
    private var _reverseSwitcherWheelDirectionFlag = false
    private var _reverseNormalWheelDirectionFlag = false
    private var _isHardwareDictationChordActiveFlag: Bool = false
    private var _isSkillPreselectActiveFlag: Bool = false
    private var scrollQuantizer = SwitcherScrollQuantizer()
    private var fallbackHoldTimers: [ScepterHardwareButton: DispatchWorkItem] = [:]
    private var fallbackDidFireLongStart: Set<ScepterHardwareButton> = []
    private var fallbackPendingSingleTap: [ScepterHardwareButton: DispatchWorkItem] = [:]
    private var fallbackSequence: UInt64 = 10_000

    public init(configStore: ConfigStore = ConfigStore()) {
        self.configStore = configStore
        self.historyStore = HistoryStore(baseDirectory: configStore.baseDirectory)
        self.vocabMemoryStore = VocabularyMemoryStore(baseDirectory: configStore.baseDirectory)
        self.deviceManager = AudioDeviceManager(
            preferredKeyword: configStore.config.preferredMicrophoneKeyword,
            manuallySelectedUID: configStore.config.selectedMicrophoneUID
        )
        self.telemetryMonitor = DeviceTelemetryMonitor()
        self.audioCapture = AudioCaptureService()
        self.hotkeyInterceptor = HotkeyInterceptor()
        self.focusBridge = FocusTextBridge()
        self.hudViewModel = HUDViewModel()
        self.switcherViewModel = SwitcherViewModel()
        self.sessionActivator = AgentSessionActivator(focusBridge: focusBridge)

        isWhisPromptHardwareConnected = deviceManager.inputDevices.contains(where: \.isWhisPrompt)
        setupCallbacks()
        applyConfiguration()
        self.hudPanel = FloatingCapsulePanel(viewModel: hudViewModel)
        self.switcherPanel = SwitcherPanel(viewModel: switcherViewModel)
        self.statusBarController = StatusBarController(coordinator: self)
        self.mainConsoleController = MainConsoleWindowController(coordinator: self)

        refreshAllPermissionStates(autoRecover: false)
    }

    deinit {
        rawMotionTimer?.cancel()
        nativePolling?.cancel()
        if let terminalObserver { NSWorkspace.shared.notificationCenter.removeObserver(terminalObserver) }
        completionPolling?.cancel()
        preRollTimeoutTimer?.invalidate()
        skillPreselectDismissTimer?.invalidate()
        permissionMonitorTimer?.invalidate()
        if let observer = appActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver)
        }
    }

    @MainActor public func prepareForTermination() {
        resetRawTouchpad()
        stopNativePolling()
        pendingLookups.removeAll()
        stability.cancelAll()
        completionPolling?.cancel()
        completionPolling = nil
        deferredNotices.removeAll()
        completionPanel.shutdown()
        hookServer.stop()
        hookWindow?.close()
        resetPendingInput()
        hotkeyInterceptor.stop()
        permissionMonitorTimer?.invalidate()
        telemetryMonitor.releaseHostPowerLeases()
        telemetryMonitor.stop()
        hasStarted = false
        LocalQwenRuntimeManager.shared.select(nil)
    }

    public func start() {
        applyConfiguration()
        telemetryMonitor.start()
        focusBridge.startForegroundPrewarm()

        installAppActivationObserver()
        terminalObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  AgentCompletionNotice.isTerminal(app.bundleIdentifier) else { return }
            MainActor.assumeIsolated { self?.releaseTerminalHooks() }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.resetPendingInput()
                self.telemetryMonitor.releaseHostPowerLeases()
            }
        }
        refreshAllPermissionStates(autoRecover: true)
        updatePermissionPollingSchedule()

        // v0.9.0: Immediately scan existing history.json for mouthpiece word-level edits
        // and silently trigger today's daily vocab summary in background if enabled & pending.
        vocabMemoryStore.ingestRecords(
            historyStore.records,
            existingVocabulary: configStore.config.customVocabulary
        )
        if configStore.config.autoDailyVocabSummaryEnabled {
            let todayKey = VocabularyMemoryStore.dateKey()
            let alreadySummarizedToday = (vocabMemoryStore.latestReport?.dateKey == todayKey)
                || (vocabMemoryStore.lastAutoSummaryDateKey == todayKey)
            let hasMouthpieceRecords = historyStore.records.contains { $0.kind == .mouthpiece }
            if !alreadySummarizedToday && hasMouthpieceRecords {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.vocabMemoryStore.runSummary(
                        records: self.historyStore.records,
                        configStore: self.configStore,
                        scopeTitle: "今日"
                    )
                }
            }
        }

        // Auto-open main console on launch if permissions or the selected engine need setup
        // (prevents users on notch Macs from losing track of the menu bar icon on first launch).
        let creds = configStore.credentials
        let cfg = configStore.config
        let hasNoKeys: Bool
        switch cfg.asrProvider {
        case .volcengine:
            hasNoKeys = [creds.volcengineAppKey, creds.volcengineAccessKey].contains {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        case .dashscopeQwen:
            hasNoKeys = creds.dashscopeAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .localQwenASR:
            hasNoKeys = cfg.localQwenMode == .managed
                ? !LocalQwenRuntimeManager.shared.isInstalled(cfg.localQwenModel)
                : cfg.localQwenEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .appleNative:
            hasNoKeys = false
        }
        if !allPermissionsReady || hasNoKeys {
            showMainConsole(tab: .home)
        }
        hasStarted = true
        configureCompletionPopups(cfg)
        refreshHooks { if cfg.agentHooksEnabled { try hookManager.refreshExistingPaths() } }
        presentUpgradeGuideIfReady()
        LocalQwenRuntimeManager.shared.select(LocalQwenRuntimeManager.managedModel(for: cfg))
    }

    private var voiceActive: Bool {
        if activeRecordingSessionID != nil || v2GestureRouter.activeOrigin != .none { return true }
        switch hudViewModel.presentation {
        case .dictation, .mouthpieceRecording, .mouthpieceThinking: return true
        default: return false
        }
    }

    private var preRollActive: Bool {
        v2GestureRouter.isPreRollArmed || isKeyboardF17PreRollActive || hotkeyInterceptor.stateMachine.state != .idle
    }

    private var toastGate: ToastHardwareGate {
        let model = completionPanel.model
        return ToastHardwareGate(enabled: model.hardwareEnabled && !isSkillPreselectActive,
            visible: model.current != nil && model.presented && !model.suspended,
            switcher: switcherViewModel.isVisible, voice: voiceActive, preRoll: preRollActive)
    }

    private func removeHook(_ id: String) {
        pendingLookups.removeValue(forKey: id)
        deferredNotices.removeAll { $0.id == id }
        completionPanel.model.remove(id: id)
    }

    private func releaseTerminalHooks() {
        let ids = (completionPanel.model.queue + deferredNotices).filter(\.isCLIPermission).map(\.id)
            + pendingLookups.values.filter { !$0.isStop }.map(\.id)
        for id in ids {
            hookServer.resolve(id, decision: .jump)
            removeHook(id)
        }
    }

    private func receiveHook(_ request: AgentHookRequest) {
        guard hasStarted, installedHooks.contains(request.platform) else {
            hookServer.resolve(request.id, decision: .jump)
            return
        }
        let key = "\(request.platform.rawValue):\(request.sessionID)"
        if !request.isStop { cancelCompletion(key) }
        let needsGate = request.isStop && request.platform == .antigravity
        let cached = knownSessions[key]
        if let session = cached, !needsGate {
            presentHook(request, matching: session)
            return
        }
        pendingLookups[request.id] = request
        Task { [weak self] in
            let (suppressed, match) = await Task.detached(priority: .userInitiated) { () -> (Bool, AgentSessionItem?) in
                if needsGate, AgentSessionDiscovery.antigravityConversationState(id: request.sessionID)?.shouldSuppressCompletion == true {
                    return (true, nil)
                }
                if let cached { return (false, cached) }
                let sessions: [AgentSessionItem]
                switch request.platform {
                case .antigravity: sessions = AgentSessionDiscovery.discoverAntigravitySessions(limit: 64)
                case .codex: sessions = AgentSessionDiscovery.discoverCodexSessions(limit: 32)
                case .claudeCode: sessions = AgentSessionDiscovery.discoverClaudeCodeSessions(limit: 32)
                case .cursor: sessions = AgentSessionDiscovery.discoverCursorSessions()
                }
                return (false, sessions.first { $0.id == key })
            }.value
            guard let self, pendingLookups.removeValue(forKey: request.id) != nil else { return }
            if suppressed {
                stability.cancel(key)
                deferredNotices.removeAll { $0.kind == .completed && $0.session.id == key }
                return
            }
            presentHook(request, matching: knownSessions[key] ?? match)
        }
    }

    private func presentHook(_ request: AgentHookRequest, matching session: AgentSessionItem?) {
        guard hasStarted, installedHooks.contains(request.platform) else {
            hookServer.resolve(request.id, decision: .jump)
            return
        }
        let notice = request.notice(matching: session)
        let key = notice.session.id
        deferredNotices.removeAll { $0.kind == .waitingForInput && $0.session.id == key }
        for old in completionPanel.model.queue where old.kind == .waitingForInput && old.session.id == key {
            completionPanel.model.remove(id: old.id)
        }
        submitNotices([notice])
    }

    private func refreshHooks(_ change: () throws -> Void) {
        hookError = nil
        do { try change() } catch { hookError = "部分配置无法更新，请检查文件格式与权限。" }
        installedHooks = hookManager.installed
        for item in completionPanel.model.queue where item.isCLIPermission && !installedHooks.contains(item.session.platform) {
            hookServer.resolve(item.id, decision: .jump)
            removeHook(item.id)
        }
        for item in Array(pendingLookups.values) where !installedHooks.contains(item.platform) {
            hookServer.resolve(item.id, decision: .jump)
            removeHook(item.id)
        }
        if installedHooks.isEmpty {
            hookServer.stop()
        } else {
            do {
                try hookServer.start()
                prepareHookHelper()
            }
            catch {
                hookError = "无法启动本地 Hook 服务，请检查是否有重复运行的实例。"
                installedHooks.removeAll()
            }
        }
        completionPanel.model.hooksEnabled = !installedHooks.isDisjoint(with: [.claudeCode, .codex])
    }

    /// Let macOS perform first-launch checks on a newly installed helper during
    /// setup. With no arguments it exits before opening a socket or reading stdin.
    private func prepareHookHelper() {
        guard !preparedHookHelper, let url = Bundle.main.url(forAuxiliaryExecutable: "openscepter-hook") else { return }
        preparedHookHelper = true
        DispatchQueue.global(qos: .utility).async {
            let probe = Process()
            probe.executableURL = url
            probe.environment = [:]
            probe.standardInput = FileHandle.nullDevice
            probe.standardOutput = FileHandle.nullDevice
            probe.standardError = FileHandle.nullDevice
            try? probe.run()
        }
    }

    func configureHooks(_ enabled: Bool, agent: AgentPlatform? = nil) {
        refreshHooks {
            if let agent { try hookManager.setEnabled(enabled, for: agent) }
            else if enabled { try hookManager.enableAllDetected() }
            else { try hookManager.disableAllAndRestore() }
        }
        configStore.update {
            $0.didPresentV163HookUpgradePrompt = true
            $0.agentHooksEnabled = !installedHooks.isEmpty
        }
        if hookError != nil || (enabled && installedHooks.isEmpty) { showHookWindow() }
    }

    private func presentUpgradeGuideIfReady() {
        guard hasStarted, allPermissionsReady, !configStore.config.didPresentV163HookUpgradePrompt,
              !hookManager.hasAnyHookInstalled else { return }
        configStore.update { $0.didPresentV163HookUpgradePrompt = true }
        showHookWindow(guide: true)
    }

    func showHookWindow(guide: Bool = false) {
        hookWindow?.close()
        let window = HookSettingsView.window(coordinator: self, guide: guide)
        hookWindow = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if guide {
            DispatchQueue.main.async { [weak window] in
                guard let window, window.isVisible else { return }
                NSApp.runModal(for: window)
            }
        }
    }

    private func activateSession(_ session: AgentSessionItem) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if await sessionActivator.activate(session: session) == .appNotFound {
                hudViewModel.anchorRect = nil
                hudViewModel.presentation = .toast(message: "该会话所在终端或客户端当前未打开")
            }
        }
    }

    private func stopNativePolling() {
        nativePolling?.cancel()
        nativePolling = nil
        nativePromptMonitor.clear()
        dismissedNativePromptIDs.removeAll()
        deferredNotices.removeAll { $0.id.hasPrefix("native:") }
        for item in completionPanel.model.queue where item.id.hasPrefix("native:") {
            completionPanel.model.remove(id: item.id)
        }
        completionPanel.avoidNativePrompts([])
    }

    private func startNativePolling() {
        guard nativePolling == nil else { return }
        nativePolling = Task.detached(priority: .utility) { [weak self, nativePromptMonitor] in
            while !Task.isCancelled {
                let next = ContinuousClock.now + .milliseconds(1100)
                guard let sessions = await self?.knownSessions else { return }
                let snapshot = autoreleasepool { nativePromptMonitor.scan(knownSessions: Array(sessions.values)) }
                await self?.reconcileNative(snapshot)
                do { try await Task.sleep(until: max(next, .now + .milliseconds(100)), clock: .continuous) }
                catch { return }
            }
        }
    }

    private func reconcileNative(_ snapshot: NativeAgentPromptMonitor.Snapshot) {
        guard !Task.isCancelled, configStore.config.completionPopupEnabled else { return }
        completionPanel.avoidNativePrompts(snapshot.protectedFrames)
        let changes = snapshot.changes(queued: completionPanel.model.queue + deferredNotices,
                                       dismissed: &dismissedNativePromptIDs)
        deferredNotices.removeAll { changes.remove.contains($0.id) }
        for id in changes.remove { completionPanel.model.remove(id: id) }
        submitNotices(changes.add)
    }

    private func decide(_ id: String, _ decision: HookDecision) {
        guard id.hasPrefix("native:") else {
            hookServer.resolve(id, decision: decision)
            return
        }
        dismissedNativePromptIDs.insert(id)
        guard decision != .jump else { return }
        Task { [weak self, nativePromptMonitor] in
            let success = await Task.detached(priority: .userInitiated) {
                nativePromptMonitor.actuate(id: id, approve: decision == .allow)
            }.value
            if !success { self?.dismissedNativePromptIDs.remove(id) }
        }
    }

    // One cancellable clock owns the tracker. Slow scans never overlap or run on the main actor.
    private func configureCompletionPopups(_ config: AppConfig) {
        completionPanel.soundEnabled = config.completionPopupSoundEnabled
        completionPanel.model.hardwareEnabled = config.isEnabled && config.completionPopupHardwareControlEnabled
            && !config.isKeyboardFirstMode(isHardwareConnected: isWhisPromptHardwareConnected)
        telemetryMonitor.hapticsEnabled = config.isEnabled && config.completionPopupHapticEnabled
        completionPanel.model.configure(duration: config.completionPopupDurationSeconds)
        guard config.completionPopupEnabled else {
            stability.cancelAll()
            pendingLookups = pendingLookups.filter { !$0.value.isStop }
            stopNativePolling()
            if completionPolling != nil {
                completionPolling?.cancel()
                completionPolling = nil
                deferredNotices.removeAll()
                for item in completionPanel.model.queue where item.kind != .directApproval {
                    completionPanel.model.remove(id: item.id)
                }
            }
            return
        }
        startNativePolling()
        guard completionPolling == nil else { return }
        completionPolling = Task.detached(priority: .utility) { [weak self] in
            var tracker = AgentSessionCompletionTracker()
            while !Task.isCancelled {
                let nextPoll = ContinuousClock.now + .milliseconds(2500)
                let sessions = autoreleasepool { AgentSessionDiscovery.discoverAllAgentSessions() }
                guard !Task.isCancelled, let includeWaiting = await self?.includeWaitingNotices else { return }
                let notices = tracker.ingest(sessions: sessions, includeWaitingForInput: includeWaiting,
                                             previewResolver: AgentResponsePreview.resolve)
                await self?.updateSessions(sessions, notices: notices)
                // A slow or locked data source must not turn polling into a tight loop.
                let wake = max(nextPoll, ContinuousClock.now + .milliseconds(250))
                do { try await Task.sleep(until: wake, clock: .continuous) } catch { return }
            }
        }
    }

    private func updateSessions(_ sessions: [AgentSessionItem], notices: [AgentCompletionNotice]) {
        guard !Task.isCancelled else { return }
        knownSessions = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for session in sessions {
            if stability.observe(session) { removeStaleCompletions(session.id) }
        }
        let waiting = Set(sessions.filter { includeWaitingNotices && $0.isWaitingForInput }.map(\.id))
        deferredNotices.removeAll { $0.kind == .waitingForInput && !$0.id.hasPrefix("native:") && !waiting.contains($0.session.id) }
        completionPanel.model.reconcileWaiting(waiting)
        submitNotices(notices)
    }

    private func cancelCompletion(_ id: String) {
        stability.cancel(id)
        removeStaleCompletions(id)
    }

    private func removeStaleCompletions(_ id: String) {
        deferredNotices.removeAll { $0.kind == .completed && $0.session.id == id }
        pendingLookups = pendingLookups.filter { _, hook in
            !hook.isStop || "\(hook.platform.rawValue):\(hook.sessionID)" != id
        }
    }

    private func submitNotices(_ notices: [AgentCompletionNotice]) {
        for notice in notices {
            if !notice.isTestNotice {
                if notice.kind == .completed && !configStore.config.completionPopupEnabled { continue }
                if notice.kind != .completed { cancelCompletion(notice.session.id) }
            }
            stability.submit(notice, recheck: { [weak self] session in
                let current = self?.knownSessions[session.id] ?? session
                let settled = await Task.detached(priority: .utility) {
                    CompletionStabilityController.isSettled(current)
                }.value
                let status = self?.knownSessions[session.id]?.status
                return settled && self?.configStore.config.completionPopupEnabled == true &&
                    status != .running && status != .waitingForInput
            }, deliver: { [weak self] in self?.deliverCompletionNotices([$0]) })
        }
    }

    private var includeWaitingNotices: Bool { configStore.config.completionPopupIncludeWaitingForInput }

    private func deliverCompletionNotices(_ notices: [AgentCompletionNotice], draining: Bool = false) {
        guard !Task.isCancelled else { return }
        let cfg = configStore.config
        let front = NSWorkspace.shared.frontmostApplication
        for notice in notices {
            if !draining && !completionDedupe.accept(notice) { continue }
            if !notice.isTestNotice && notice.kind == .waitingForInput && !includeWaitingNotices { continue }
            let decision = CompletionPopupGate.decision(
                notice: notice, enabled: cfg.completionPopupEnabled,
                suppressWhenHostFrontmost: cfg.completionPopupSuppressWhenHostFrontmost,
                isSwitcherVisible: switcherViewModel.isVisible, isVoiceHUDActive: hudViewModel.presentation != .hidden,
                frontmostBundleID: front?.bundleIdentifier, frontmostAppName: front?.localizedName,
                frontmostPID: front?.processIdentifier
            )
            switch decision {
            case .suppress: continue
            case .deferUntilClear: deferredNotices.append(notice)
            case .showNow:
                if (draining || notice.id.hasPrefix("native:")) && completionPanel.model.isFull {
                    deferredNotices.append(notice)
                } else {
                    completionPanel.model.enqueue(notice)
                }
            }
        }
    }

    private func flushDeferredNotices() {
        guard !deferredNotices.isEmpty, !switcherViewModel.isVisible, hudViewModel.presentation == .hidden else { return }
        let pending = deferredNotices
        deferredNotices.removeAll()
        deliverCompletionNotices(pending, draining: true)
    }

    func previewCompletionToast(kind: AgentCompletionNotice.Kind) {
        let done = kind == .completed
        let session = AgentSessionItem(
            sessionId: UUID().uuidString, platform: done ? .codex : .claudeCode,
            title: kind == .directApproval ? "示例会话（仅测试滚轮手感）" : (done ? "优化会话切换体验" : "整理项目文档"),
            status: done ? .completed : .waitingForInput
        )
        let preview = done
            ? "已优化会话列表的加载速度，并补充了滚轮切换的回归测试。所有测试均已通过。"
            : "中文使用指南已经整理完成。需要我同时更新英文版中的快捷键说明吗？"
        deliverCompletionNotices([AgentCompletionNotice(session: session, kind: kind, preview: kind == .directApproval ? "sudo pmset -g  # 示例预览，不会执行真实命令" : preview, isTestNotice: true, tool: "Shell")])
    }

    public func setMainConsoleVisible(_ visible: Bool) {
        isMainConsoleVisible = visible
        if visible {
            refreshAllPermissionStates(autoRecover: true)
        } else {
            micPreview.stop()
        }
        updatePermissionPollingSchedule()
    }

    let llmBreaker = LLMCircuitBreaker()

    var llmRouter: DualCloudLLMRouter {
        DualCloudLLMRouter(config: configStore.config, credentials: configStore.credentials, breaker: llmBreaker)
    }

    public func saveConfiguration() {
        llmBreaker.configure(.init(config: configStore.config, credentials: configStore.credentials))
        configStore.saveSilently()
        applyConfiguration()
    }

    private var hasStarted = false

    public func applyConfiguration() {
        let cfg = configStore.config
        if hasStarted {
            LocalQwenRuntimeManager.shared.select(LocalQwenRuntimeManager.managedModel(for: cfg))
        }
        let connected = isWhisPromptHardwareConnected
        let keyboard = isKeyboardFirstMode
        if !cfg.touchpadEnabled || !cfg.isEnabled || keyboard { resetRawTouchpad() }
        completionPanel.model.hardwareEnabled = cfg.isEnabled && cfg.completionPopupHardwareControlEnabled && !keyboard
        let trigger = effectiveTriggerKeyCode
        if lastKeyboardMode != keyboard || hotkeyInterceptor.stateMachine.triggerKeyCode != trigger
            || (hotkeyInterceptor.isEnabled && !cfg.isEnabled) {
            resetPendingInput()
        }
        lastKeyboardMode = keyboard
        // 240 ms is the legacy keyboard default. Raw input defaults to 260 ms.
        telemetryMonitor.rawInputHoldThresholdSeconds = cfg.holdThresholdMs == 240
            ? RawInputV1GestureClassifier.longPressThreshold
            : Double(max(80, cfg.holdThresholdMs)) / 1000
        telemetryMonitor.setRawInputLeaseWanted(cfg.isEnabled && !keyboard)
        setWheelDirectionFlags(cfg)
        if deviceManager.preferredKeyword != cfg.preferredMicrophoneKeyword {
            deviceManager.preferredKeyword = cfg.preferredMicrophoneKeyword
            deviceManager.refreshDevices()
        }
        if deviceManager.manuallySelectedUID != selectedMicrophoneUID {
            deviceManager.manuallySelectedUID = selectedMicrophoneUID
        }
        hotkeyInterceptor.hardwareKeysEnabled = !keyboard
        hotkeyInterceptor.updateConfiguration(
            triggerKeyCode: trigger,
            holdThresholdMs: keyboard ? cfg.keyboardInput.holdThresholdMs : cfg.holdThresholdMs,
            doubleTapAvoidanceEnabled: !keyboard && cfg.doubleTapAvoidanceEnabled,
            doubleTapAvoidanceMs: cfg.doubleTapAvoidanceMs,
            swapHoldAndTapActions: swapHoldAndTap,
            isEnabled: cfg.isEnabled,
            aiSessionSwitcherShortcut: cfg.effectiveAISessionSwitcherShortcut(isHardwareConnected: connected),
            windowSwitcherShortcut: cfg.windowSwitcherShortcut,
            skillQuickPickerShortcut: cfg.effectiveSkillQuickPickerShortcut(isHardwareConnected: connected)
        )
        refreshIdleMenuBarState()
        if isSkillPreselectActive { refreshSkillPreselectHUDPresentation() }
    }

    private var lastKeyboardMode: Bool?

    private func resetPendingInput() {
        micPreview.stop()
        hotkeyInterceptor.cancelKeyRecording()
        fallbackHoldTimers.values.forEach { $0.cancel() }
        fallbackPendingSingleTap.values.forEach { $0.cancel() }
        fallbackHoldTimers.removeAll()
        fallbackPendingSingleTap.removeAll()
        fallbackDidFireLongStart.removeAll()
        // The session ID clears on key-up, before the 110 ms audio drain ends.
        if activeRecordingSessionID != nil || audioFrameContinuation != nil {
            cancelActiveSession()
        } else if v2GestureRouter.isPreRollArmed || isKeyboardF17PreRollActive || hotkeyInterceptor.stateMachine.state != .idle {
            cancelPreRollTimeoutTimer()
            v2GestureRouter.reset()
            cancelPreRollSilently()
            if isSkillPreselectActive { dismissSkillPreselect() }
        }
        // Standby has no active session ID or pressed key.
        audioCapture.stop()
        hotkeyInterceptor.resetInputState()
    }

    func updateHardwareConnection(_ connected: Bool) {
        guard connected != isWhisPromptHardwareConnected else { return }
        isWhisPromptHardwareConnected = connected
        if connected && configStore.config.standaloneKeyboardMode {
            configStore.config.standaloneKeyboardMode = false
            configStore.saveSilently()
        }
        applyConfiguration()
        updatePermissionPollingSchedule()
    }

    public func enableStandaloneKeyboardMode() {
        configStore.config.standaloneKeyboardMode = true
        saveConfiguration()
        updatePermissionPollingSchedule()
    }

    public func switchToUSBHardwareMode() {
        configStore.config.standaloneKeyboardMode = false
        saveConfiguration()
        updatePermissionPollingSchedule()
    }

    public func toggleEnabled() {
        configStore.config.isEnabled.toggle()
        saveConfiguration()
    }

    public func selectMicrophone(uid: String?) {
        if isKeyboardFirstMode {
            configStore.config.keyboardInput.microphoneUID = uid
        } else {
            configStore.config.selectedMicrophoneUID = uid
        }
        saveConfiguration()
    }

    func toggleMicPreview() {
        if micPreview.isRunning { micPreview.stop(); return }
        guard isMicrophoneAuthorized else { requestMicrophoneAuthorization(); return }
        guard isKeyboardFirstMode, menuBarState != .processing,
              activeRecordingSessionID == nil, hotkeyInterceptor.stateMachine.state == .idle,
              !v2GestureRouter.isPreRollArmed, let device = deviceManager.activeDevice else { return }
        audioCapture.stop()
        micPreview.start(device: device)
    }

    public func selectASRProvider(_ provider: ASRProviderType) {
        configStore.config.asrProvider = provider
        configStore.config.preferAppleNativeASR = (provider == .appleNative)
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
            // Only permission transitions warrant a reprobe. This runs every 0.6 s
            // while the console is visible, even if the receiver cannot open.
            if inputOK && !prevInput {
                telemetryMonitor.restartHIDManager()
            } else if axOK && !prevAX {
                telemetryMonitor.restartHIDIfNeeded()
            }
        }

        refreshIdleMenuBarState()
        updatePermissionPollingSchedule()
        presentUpgradeGuideIfReady()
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
        // @Published emits in willSet. Combine the emitted values, then apply on the next
        // main queue turn so resolving a microphone cannot recursively change the mode.
        Publishers.CombineLatest3(telemetryMonitor.$telemetry, deviceManager.$inputDevices, deviceManager.$activeDevice)
            .map { telemetry, devices, active in
                telemetry.isReceiverConnected || active?.isWhisPrompt == true || devices.contains(where: \.isWhisPrompt)
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] connected in self?.updateHardwareConnection(connected) }
            .store(in: &cancellables)

        // A pinned non-USB input does not change when the receiver is removed.
        // Reprobe CDC/HID then too, so a stale receiver snapshot cannot keep F17 active.
        deviceManager.$inputDevices
            .map { $0.contains(where: \.isWhisPrompt) }
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in
                guard let monitor = self?.telemetryMonitor, !monitor.isHIDTelemetryConnected else { return }
                monitor.refreshAll()
            }
            .store(in: &cancellables)

        deviceManager.onActiveDeviceChanged = { [weak self] newDevice in
            self?.micPreview.stop()
            self?.audioCapture.switchDeviceIfActive(to: newDevice?.uid, deviceName: newDevice?.name)
        }

        telemetryMonitor.onOfficialClientQuitReprobe = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.deviceManager.refreshDevices()
                self.refreshAllPermissionStates(autoRecover: true)
            }
        }

        // A lock or dark display can swallow the key-up even if the Mac stays awake.
        telemetryMonitor.onHostSessionSuspended = { [weak self] in
            self?.resetPendingInput()
        }

        audioCapture.onStartFailure = { [weak self] error in
            guard let self, self.audioFrameContinuation != nil else { return }
            self.abortWithError(error.localizedDescription)
        }

        telemetryMonitor.onHandsetWake = { [weak self] in
            guard let self, self.configStore.config.isEnabled,
                  !self.telemetryMonitor.isHostSessionSuspended else { return }
            LocalQwenRuntimeManager.shared.prepareSelectedModel()
            guard !self.micPreview.isRunning, AudioCaptureService.authorizationStatus() == .authorized else { return }
            let device = self.deviceManager.activeDevice
            try? self.audioCapture.warmPreRoll(deviceUID: device?.uid, deviceName: device?.name)
        }
        telemetryMonitor.onHandsetGoingDown = { [weak self] in
            self?.micPreview.stop()
            self?.audioCapture.stop(flushRemaining: true)
        }

        telemetryMonitor.shouldEmitImmediateSingleTap = { [weak self] button in
            guard let self else { return false }
            return switcherViewModel.isVisible || menuBarState == .mouthpiece || isSkillPreselectActive
                || toastGate.captures || configStore.config.bindings(for: button).double == .none
        }
        telemetryMonitor.shouldInvertNormalWheel = { [weak self] in
            guard let self else { return false }
            return configStore.config.shouldReverseNormalWheel(isHardwareConnected: isWhisPromptHardwareConnected)
        }
        telemetryMonitor.isTouchpadEnabled = { [weak self] in self?.configStore.config.touchpadEnabled ?? false }
        rawGainScaler.updateGain(telemetryMonitor.rawInputPointerGain)
        telemetryMonitor.onRawPointerGainChanged = { [weak self] gain in self?.rawGainScaler.updateGain(gain) }
        telemetryMonitor.onBeforeRawWheelEvent = { [weak self] in self?.flushRawTouchpadMotion() }
        telemetryMonitor.onRawTouchpadDelta = { [weak self] dx, dy in self?.moveRawCursor(dx: dx, dy: dy) }
        telemetryMonitor.onRawTouchpadButtons = { [weak self] in self?.handleRawTouchpadButtons($0) }
        telemetryMonitor.onRawTouchpadReset = { [weak self] in self?.resetRawTouchpad() }
        NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in
                self?.rawDisplayBounds = nil
                self?.resetRawTouchpad()
            }
            .store(in: &cancellables)

        telemetryMonitor.onRawInputReset = { [weak self] in
            guard let self else { return }
            resetRawTouchpad()
            toastPress.removeAll()
            // Losing the lease can swallow the release of a recording button.
            if v2GestureRouter.isPreRollArmed || v2GestureRouter.activeButton != nil {
                resetPendingInput()
            }
        }
        telemetryMonitor.onHardwareGesture = { [weak self] event in
            // Raw edges and lease resets share the main queue. Finish routing each
            // edge before a cancellation or a subsequent report can overtake it.
            if self?.telemetryMonitor.isRawInputV1Active == true {
                self?.handleProtocolV2Gesture(event)
            } else {
                Task { @MainActor [weak self] in self?.handleProtocolV2Gesture(event) }
            }
        }

        hotkeyInterceptor.onAction = { [weak self] action in
            Task { @MainActor [weak self] in
                self?.handleHotkeyAction(action)
            }
        }

        hotkeyInterceptor.onOpenAISessionSwitcher = { [weak self] in
            Task { @MainActor [weak self] in
                if self?.isSkillPreselectActive == true { self?.dismissSkillPreselect() }
                self?.openSwitcher(mode: .aiSessions, openedViaWheelHold: false)
            }
        }

        hotkeyInterceptor.onOpenSkillQuickPicker = { [weak self] in
            Task { @MainActor [weak self] in
                self?.openOrCycleSkillPreselect()
            }
        }

        hotkeyInterceptor.onOpenWindowSwitcher = { [weak self] in
            Task { @MainActor [weak self] in
                if self?.isSkillPreselectActive == true { self?.dismissSkillPreselect() }
                self?.openSwitcher(mode: .windows, openedViaWheelHold: false)
            }
        }

        hotkeyInterceptor.onHardwareKeyActivity = { [weak self] keyCode, isDown in
            Task { @MainActor [weak self] in
                guard let self, !self.isKeyboardFirstMode else { return }
                self.lastHardwareKeyPulse = HardwareKeyPulse(keyCode: keyCode, isDown: isDown)
                if isDown, ScepterHardwareButton.exactFrom(virtualKeyCode: keyCode) != nil {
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
            guard let self else { return }
            if self.isSkillPreselectActive {
                self.dismissSkillPreselect()
            } else {
                self.hudViewModel.presentation = .hidden
            }
        }

        // Mirror Protocol v2 HID connection state into lock-protected fast flag for CGEventTap thread
        telemetryMonitor.$isHIDTelemetryConnected
            .sink { [weak self] connected in
                self?.setHIDTelemetryConnectedFlag(connected)
            }
            .store(in: &cancellables)

        configStore.$config
            .sink { [weak self] config in
                self?.setWheelDirectionFlags(config)
                if self?.hasStarted == true { self?.configureCompletionPopups(config) }
            }
            .store(in: &cancellables)

        hotkeyInterceptor.isHIDTelemetryActive = { [weak self] in
            self?.getHIDTelemetryConnectedFlag() ?? false
        }

        hotkeyInterceptor.isMouthpieceActive = { [weak self] in self?.menuBarState == .mouthpiece }

        hotkeyInterceptor.isHardwareDictationChordActive = { [weak self] in
            self?.getHardwareDictationChordActiveFlag() ?? false
        }

        hotkeyInterceptor.onChordCompanionKeyDuringHardwareHold = { [weak self] button, gesture in
            guard let self else { return false }
            Task { @MainActor [weak self] in
                self?.handleKeyboardChordCompanionKey(button: button, gesture: gesture)
            }
            return true
        }

        hotkeyInterceptor.isSkillPreselectActive = { [weak self] in
            self?.getSkillPreselectActiveFlag() ?? false
        }

        hotkeyInterceptor.onSkillPreselectKey = { [weak self] keyCode, flags in
            guard let self else { return false }
            return self.handleSkillPreselectKeyEvent(keyCode: keyCode, flags: flags)
        }

        // Both IOHIDManager and the event tap are scheduled on the main run loop.
        telemetryMonitor.isWheelCaptureActive = { [weak self] in
            guard let self else { return false }
            return getSwitcherActiveFlag() || toastGate.captures
        }
        hotkeyInterceptor.isToastWheelActive = { [weak self] in self?.toastGate.captures ?? false }
        hotkeyInterceptor.onToastWheelDelta = { [weak self] delta in
            guard let self, toastGate.captures else { return }
            let now = ProcessInfo.processInfo.systemUptime
            // A detent may change cards before its event-tap echo arrives.
            if let lastToastHID, now < lastToastHID + ToastWheelStepGate.hidEchoSuppressionWindow { return }
            let step = toastWheel.acceptCGWheelDelta(delta, now: now)
            applyToastStep(step)
        }
        completionPanel.model.onSelectionChanged = { [weak self] in self?.toastWheel.reset() }
        telemetryMonitor.isMicrophoneBusy = { [weak self] in
            guard let self else { return true }
            return voiceActive || preRollActive || micPreview.isRunning || audioCapture.isCaptureActive
        }
        completionPanel.model.onDecision = { [weak self] id, decision in
            self?.decide(id, decision)
        }
        completionPanel.model.onSetup = { [weak self] in self?.showHookWindow() }
        completionPanel.model.onPresent = { [weak self] item in
            self?.telemetryMonitor.triggerHapticCue(item.kind == .completed ? .completed : .attentionNeeded)
        }

        telemetryMonitor.onHardwareWheelStep = { [weak self] rawStep in
            self?.handleHardwareHIDWheelStep(rawStep)
        }

        completionPanel.model.onActivate = { [weak self] notice in
            if notice.id.hasPrefix("native:") {
                _ = self?.nativePromptMonitor.focus(id: notice.id)
                return
            }
            self?.activateSession(notice.session)
        }
        completionPanel.model.onSpaceAvailable = { [weak self] in self?.flushDeferredNotices() }
        switcherViewModel.$isVisible
            .combineLatest(hudViewModel.$presentation.map { $0 != .hidden }.removeDuplicates())
            .receive(on: RunLoop.main)
            .sink { [weak self] switcher, hud in
                self?.completionPanel.model.setSuspended(switcher || hud)
                if !switcher && !hud { self?.flushDeferredNotices() }
            }
            .store(in: &cancellables)

        // Switcher overlay lifecycle & closed-loop scroll/key interception
        switcherViewModel.onSelectSession = { [weak self] session in
            guard let self else { return }
            self.setSwitcherActiveFlag(false)
            self.activateSession(session)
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

        hotkeyInterceptor.isReverseNormalWheelEnabled = { [weak self] in
            guard let self else { return false }
            return self.switcherLock.withLock { self._reverseNormalWheelDirectionFlag }
        }

        hotkeyInterceptor.onSwitcherScrollEvent = { [weak self] delta, isContinuous, scrollPhase, momentumPhase in
            self?.handleSwitcherScrollEvent(
                delta: delta,
                isContinuous: isContinuous,
                scrollPhase: scrollPhase,
                momentumPhase: momentumPhase
            )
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
            scrollQuantizer.reset()
        }
        switcherLock.unlock()
    }

    private func getSwitcherActiveFlag() -> Bool {
        switcherLock.lock()
        let v = _isSwitcherActiveFlag
        switcherLock.unlock()
        return v
    }

    private func setHIDTelemetryConnectedFlag(_ connected: Bool) {
        switcherLock.lock()
        _isHIDTelemetryConnectedFlag = connected
        switcherLock.unlock()
    }

    private func getHIDTelemetryConnectedFlag() -> Bool {
        switcherLock.lock()
        let v = _isHIDTelemetryConnectedFlag
        switcherLock.unlock()
        return v
    }

    private func setWheelDirectionFlags(_ config: AppConfig) {
        switcherLock.withLock {
            _reverseSwitcherWheelDirectionFlag = config.reverseSwitcherWheelDirection
            _reverseNormalWheelDirectionFlag = config.shouldReverseNormalWheel(isHardwareConnected: isWhisPromptHardwareConnected)
        }
    }

    private func refreshHardwareDictationChordFlag() {
        let cfg = configStore.config
        let isHardwareCapable = !isKeyboardFirstMode
        let isV2PreRollForDictation = v2GestureRouter.isPreRollArmed
            && (v2GestureRouter.preRollButton.map { cfg.bindings(for: $0).longPress == .voiceDictation } ?? false)
        let active = isHardwareCapable && (
            (menuBarState == .dictation || menuBarState == .mouthpiece)
                || (v2GestureRouter.activeOrigin == .holdDictation)
                || (v2GestureRouter.activeOrigin == .tapDictation)
                || isV2PreRollForDictation
                || isKeyboardF17PreRollActive
        )
        switcherLock.lock()
        _isHardwareDictationChordActiveFlag = active
        switcherLock.unlock()
    }

    private func getHardwareDictationChordActiveFlag() -> Bool {
        switcherLock.lock()
        let v = _isHardwareDictationChordActiveFlag
        switcherLock.unlock()
        return v
    }

    private func setSkillPreselectActive(_ active: Bool) {
        isSkillPreselectActive = active
        switcherLock.lock()
        _isSkillPreselectActiveFlag = active
        switcherLock.unlock()
    }

    private func getSkillPreselectActiveFlag() -> Bool {
        switcherLock.lock()
        let v = _isSkillPreselectActiveFlag
        switcherLock.unlock()
        return v
    }

    /// Thread-safe keyboard / fallback handler while the Skill Pre-Selection Capsule is open.
    private nonisolated func handleSkillPreselectKeyEvent(keyCode: UInt16, flags: CGEventFlags) -> Bool {
        switch keyCode {
        case KeyCodeNames.escape, KeyCodeNames.returnKey, KeyCodeNames.keypadEnter, KeyCodeNames.f18:
            Task { @MainActor [weak self] in
                self?.dismissSkillPreselect()
            }
            return true
        case KeyCodeNames.deleteKey, KeyCodeNames.f19:
            Task { @MainActor [weak self] in
                self?.cyclePreselectedSkill(steps: 1)
            }
            return true
        case KeyCodeNames.keyZ where flags.contains(.maskCommand):
            Task { @MainActor [weak self] in
                self?.cyclePreselectedSkill(steps: 2)
            }
            return true
        default:
            return false
        }
    }

    public func openSwitcher(mode: SwitcherMode, openedViaWheelHold: Bool = false) {
        if switcherViewModel.isVisible {
            if switcherViewModel.mode == mode {
                switcherViewModel.dismiss()
            } else {
                switcherViewModel.present(mode: mode, openedViaWheelHold: openedViaWheelHold)
            }
            return
        }
        setSwitcherActiveFlag(true)
        switcherViewModel.present(mode: mode, openedViaWheelHold: openedViaWheelHold)
    }

    private func applyToastStep(_ step: Int) {
        guard step != 0 else { return }
        completionPanel.model.wheel(configStore.config.reverseSwitcherWheelDirection ? -step : step)
    }

    private var rawDisplayBounds: [CGRect]?
    private let rawMouseSource = CGEventSource(stateID: .hidSystemState)
    private var rawGainScaler = RawInputV1PointerGainScaler()
    private var rawMotion = RawInputV1RelativeMotion()
    private var rawMotionTimer: DispatchSourceTimer?
    private var rawPointer = RawInputV1PointerTracker()
    private var rawButtons = RawInputV1TouchButtonState()
    private var rawMouseMonitors: [Any] = []
    private var externalPointerMoved = false

    private func observeExternalPointerIfNeeded() {
        guard rawMouseMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let observe: (NSEvent) -> Void = { [weak self] event in
            guard let cg = event.cgEvent,
                  cg.getIntegerValueField(.eventSourceUserData) != OpenScepterEventTag.userDataValue else { return }
            self?.externalPointerMoved = true
        }
        rawMouseMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: mask, handler: observe),
            NSEvent.addLocalMonitorForEvents(matching: mask) { event in observe(event); return event }
        ].compactMap { $0 }
    }

    private func rawCursorObservation(at now: TimeInterval, pressing: Bool = false) -> CGPoint? {
        observeExternalPointerIfNeeded()
        // A just-posted move may still be queued in WindowServer. Only sample
        // during a streak if another device moved, or a tap follows a pause.
        let paused = now - (rawPointer.lastEventTimestamp ?? 0) > 0.024
        guard rawPointer.needsSystemResync(at: now) || externalPointerMoved || (pressing && paused) else { return nil }
        externalPointerMoved = false
        return CGEvent(source: nil)?.location
    }

    private func rawCursorBounds() -> [CGRect]? {
        if rawDisplayBounds == nil {
            // Quartz cursor coordinates use the top-left origin, unlike NSScreen.frame.
            rawDisplayBounds = NSScreen.screens.compactMap { screen in
                guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
                else { return nil }
                return CGDisplayBounds(id.uint32Value)
            }
        }
        guard let bounds = rawDisplayBounds, !bounds.isEmpty else { return nil }
        return bounds
    }

    private func moveRawCursor(dx: Int, dy: Int) {
        guard configStore.config.touchpadEnabled, rawMouseSource != nil, rawCursorBounds() != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let observed = rawCursorObservation(at: now)
        rawPointer.syncPosition(at: now, observedSystemLocation: observed)
        guard rawPointer.position != nil else { return }

        let (scaledX, scaledY) = rawGainScaler.scale(dx: dx, dy: dy)
        let step = rawMotion.push(dx: scaledX, dy: scaledY, nowNs: DispatchTime.now().uptimeNanoseconds)
        postRawTouchpadStep(step)
        guard rawMotion.hasPending else {
            stopRawMotionTimer()
            return
        }
        guard rawMotionTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .milliseconds(2), repeating: .milliseconds(2), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in self?.tickRawTouchpadMotion() }
        rawMotionTimer = timer
        timer.resume()
    }

    private func stopRawMotionTimer() {
        rawMotionTimer?.cancel()
        rawMotionTimer = nil
    }

    private func tickRawTouchpadMotion() {
        guard configStore.config.touchpadEnabled else {
            stopRawMotionTimer()
            rawMotion.reset()
            return
        }
        let step = rawMotion.tick(nowNs: DispatchTime.now().uptimeNanoseconds)
        postRawTouchpadStep(step)
        if !rawMotion.hasPending { stopRawMotionTimer() }
    }

    private func flushRawTouchpadMotion() {
        stopRawMotionTimer()
        let step = rawMotion.flush()
        if configStore.config.touchpadEnabled { postRawTouchpadStep(step) }
    }

    private func postRawTouchpadStep(_ step: (Int, Int)) {
        let (stepX, stepY) = step
        guard stepX != 0 || stepY != 0, let rawMouseSource, let bounds = rawCursorBounds() else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let observed = externalPointerMoved ? rawCursorObservation(at: now) : nil
        let move = rawButtons.moveEventType
        guard let target = rawPointer.applyStep(dx: stepX, dy: stepY, at: now, observedSystemLocation: observed,
                                                displayBounds: bounds),
              let event = CGEvent(mouseEventSource: rawMouseSource, mouseType: move.type,
                                  mouseCursorPosition: target, mouseButton: move.button) else { return }
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(stepX))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(stepY))
        event.setIntegerValueField(.eventSourceUserData, value: OpenScepterEventTag.userDataValue)
        event.post(tap: .cghidEventTap)
    }

    private func handleRawTouchpadButtons(_ edges: [RawInputV1Parser.TouchButtonEdge]) {
        flushRawTouchpadMotion()
        guard configStore.config.touchpadEnabled, rawMouseSource != nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let observed = rawCursorObservation(at: now, pressing: edges.contains { $0.isDown })
        guard let point = rawPointer.buttonLocation(at: now, observedSystemLocation: observed) else { return }
        for edge in edges {
            guard let click = rawButtons.handle(edge, at: now, position: point,
                                                doubleClickInterval: NSEvent.doubleClickInterval) else { continue }
            postRawClick(click, down: edge.isDown, at: point)
        }
    }

    private func postRawClick(_ click: RawInputV1TouchButtonState.Click, down: Bool, at point: CGPoint) {
        guard let event = CGEvent(mouseEventSource: rawMouseSource, mouseType: down ? click.downType : click.upType,
                                  mouseCursorPosition: point, mouseButton: click.mouseButton) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: click.clickState)
        event.setIntegerValueField(.eventSourceUserData, value: OpenScepterEventTag.userDataValue)
        event.post(tap: .cghidEventTap)
    }

    private func resetRawTouchpad() {
        flushRawTouchpadMotion()
        let releases = rawButtons.releaseAll()
        if !releases.isEmpty {
            let now = ProcessInfo.processInfo.systemUptime
            let observed = rawCursorObservation(at: now)
            let point = rawPointer.buttonLocation(at: now, observedSystemLocation: observed) ?? .zero
            for click in releases { postRawClick(click, down: false, at: point) }
        }
        rawMotion.reset()
        rawGainScaler.resetRemainders()
        rawPointer.reset()
        rawMouseMonitors.forEach { NSEvent.removeMonitor($0) }
        rawMouseMonitors.removeAll()
        externalPointerMoved = false
    }

    private func handleHardwareHIDWheelStep(_ rawStep: Int) {
        guard !isKeyboardFirstMode else { return }
        if toastGate.captures {
            let now = ProcessInfo.processInfo.systemUptime
            if rawStep != 0 { lastToastHID = now }
            let step = toastWheel.acceptHIDStep(rawStep, now: now)
            applyToastStep(step)
            return
        }
        guard switcherViewModel.isVisible else { return }
        let now = CFAbsoluteTimeGetCurrent()

        switcherLock.lock()
        let reversed = _reverseSwitcherWheelDirectionFlag
        let effectiveStep = scrollQuantizer.handleHIDWheelStep(
            rawStep,
            now: now,
            reverseDirection: reversed
        )
        switcherLock.unlock()

        if effectiveStep != 0 {
            switcherViewModel.moveSelection(by: effectiveStep)
        }
    }

    /// Fallback `CGEventTap` `.scrollWheel` handler for trackpad two-finger scroll & standard mice.
    /// Automatically suppresses echoes within 160ms of a hardware HID `0x02` detent and filters momentum coasting.
    private func handleSwitcherScrollEvent(
        delta: Double,
        isContinuous: Bool,
        scrollPhase: Int64,
        momentumPhase: Int64
    ) {
        let now = CFAbsoluteTimeGetCurrent()

        switcherLock.lock()
        let reversed = _reverseSwitcherWheelDirectionFlag
        let stepDelta = scrollQuantizer.handleCGScrollEvent(
            delta: delta,
            isContinuous: isContinuous,
            scrollPhase: scrollPhase,
            momentumPhase: momentumPhase,
            now: now,
            reverseDirection: reversed
        )
        switcherLock.unlock()

        if stepDelta != 0 {
            Task { @MainActor [weak self] in
                self?.switcherViewModel.moveSelection(by: stepDelta)
            }
        }
    }

    private func handleSwitcherKeyDown(keyCode: UInt16) -> Bool {
        switch keyCode {
        case KeyCodeNames.escape:
            Task { @MainActor [weak self] in self?.switcherViewModel.dismiss() }
            return true
        case KeyCodeNames.returnKey, KeyCodeNames.keypadEnter, KeyCodeNames.space:
            Task { @MainActor [weak self] in self?.switcherViewModel.confirmSelection() }
            return true
        case KeyCodeNames.upArrow:
            Task { @MainActor [weak self] in self?.switcherViewModel.moveSelection(by: -1) }
            return true
        case KeyCodeNames.downArrow, KeyCodeNames.tab:
            Task { @MainActor [weak self] in self?.switcherViewModel.moveSelection(by: 1) }
            return true
        case 18, 19, 20, 21, 23, 22, 26, 28, 25: // Digit keys 1...9 for instant jump
            let digitMap: [UInt16: Int] = [18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8]
            if let idx = digitMap[keyCode] {
                Task { @MainActor [weak self] in self?.switcherViewModel.selectAndConfirm(index: idx) }
                return true
            }
            return false
        default:
            return false
        }
    }

    /// Keyboard-channel fallback for F17(64)/F18(79)/F19(80)/F20(90) ONLY when Protocol v2 HID (`0xFF00`)
    /// is NOT connected. Starts a `holdThresholdMs` (240ms) timer on `keyDown` so `.longStart` fires
    /// immediately upon reaching hold threshold (without waiting for release), and release only fires `.longEnd`.
    private func handleFallbackHardwareKey(button: ScepterHardwareButton, isDown: Bool) -> Bool {
        if getHIDTelemetryConnectedFlag() {
            return true
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard !self.isKeyboardFirstMode, !self.telemetryMonitor.isHIDTelemetryConnected else { return }
            let holdSec = Double(max(80, self.configStore.config.holdThresholdMs)) / 1000.0
            self.fallbackSequence += 1
            let seq = self.fallbackSequence

            if isDown {
                self.fallbackHoldTimers[button]?.cancel()
                self.fallbackHoldTimers[button] = nil
                self.fallbackDidFireLongStart.remove(button)

                self.handleProtocolV2Gesture(
                    ScepterKeyGestureEvent(button: button, gesture: .trigger, sequence: seq, isSynthetic: true)
                )

                let holdWork = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.fallbackHoldTimers[button] = nil
                    self.fallbackDidFireLongStart.insert(button)
                    self.fallbackSequence += 1
                    self.handleProtocolV2Gesture(
                        ScepterKeyGestureEvent(button: button, gesture: .longStart, sequence: self.fallbackSequence, isSynthetic: true)
                    )
                }
                self.fallbackHoldTimers[button] = holdWork
                DispatchQueue.main.asyncAfter(deadline: .now() + holdSec, execute: holdWork)
            } else {
                self.fallbackHoldTimers[button]?.cancel()
                self.fallbackHoldTimers[button] = nil

                if self.fallbackDidFireLongStart.remove(button) != nil {
                    self.handleProtocolV2Gesture(
                        ScepterKeyGestureEvent(button: button, gesture: .longEnd, sequence: seq, isSynthetic: true)
                    )
                } else if let pending = self.fallbackPendingSingleTap[button] {
                    pending.cancel()
                    self.fallbackPendingSingleTap[button] = nil
                    self.handleProtocolV2Gesture(
                        ScepterKeyGestureEvent(button: button, gesture: .double, sequence: seq, isSynthetic: true)
                    )
                } else if self.switcherViewModel.isVisible
                    // Deliver each fallback C release immediately. Two taps advance twice,
                    // and a quick A confirmation cannot leave a delayed Delete behind.
                    || (self.menuBarState == .mouthpiece && (button == .buttonB || button == .buttonC))
                    || self.configStore.config.bindings(for: button).double == .none {
                    self.handleProtocolV2Gesture(
                        ScepterKeyGestureEvent(button: button, gesture: .single, sequence: seq, isSynthetic: true)
                    )
                } else {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.fallbackPendingSingleTap[button] = nil
                        self.fallbackSequence += 1
                        self.handleProtocolV2Gesture(
                            ScepterKeyGestureEvent(button: button, gesture: .single, sequence: self.fallbackSequence, isSynthetic: true)
                        )
                    }
                    self.fallbackPendingSingleTap[button] = work
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
                }
            }
        }
        return true
    }

    private func refreshIdleMenuBarState(forceExitActiveSession: Bool = false) {
        menuBarState = SessionStateGuard.resolvedIdleMenuBarState(
            current: menuBarState,
            activeRecordingSessionID: activeRecordingSessionID,
            isAccessibilityAuthorized: isAccessibilityAuthorized,
            isEnabled: configStore.config.isEnabled,
            forceExitActiveSession: forceExitActiveSession
        )
        refreshHardwareDictationChordFlag()
    }

    // MARK: - Protocol v2 Hardware Gesture Closed-Loop (Report ID 0x04)

    private func handleProtocolV2Gesture(_ event: ScepterKeyGestureEvent) {
        guard !telemetryMonitor.isHostSessionSuspended else { return }
        // Bind a physical press to what was visible at key-down. A disconnect or
        // queue change between trigger and single must never approve a different tool.
        if event.gesture == .trigger {
            toastPress[event.button] = toastGate.captures ? completionPanel.model.current?.id : ""
        }
        let pressedCard = event.gesture == .single ? toastPress.removeValue(forKey: event.button) : nil
        if event.gesture == .longStart || event.gesture == .double { toastPress[event.button] = nil }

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
        guard cfg.isEnabled, !isKeyboardFirstMode else { return }

        if let controls = v2GestureRouter.consumeMouthpieceControls(event, menuBarState: menuBarState) {
            for command in controls { executeV2Command(command, sourceKeyCode: keyCode) }
            return
        }

        // 2. Closed-loop hardware control while SwitcherPanel is active
        if switcherViewModel.isVisible {
            switch (event.button, event.gesture) {
            case (.wheel, .longEnd):
                _ = switcherViewModel.handleWheelLongEnd()
            case (.wheel, .single), (.buttonB, .single):
                switcherViewModel.confirmSelection()
            case (.buttonC, .single):
                switcherViewModel.dismiss()
            default:
                break
            }
            return
        }

        if toastGate.consumes(event, binding: cfg.bindings(for: event.button).single) {
            if let pressedCard, pressedCard != completionPanel.model.current?.id { return }
            if event.button == .wheel { completionPanel.model.confirm() }
            else { completionPanel.model.dismiss() }
            return
        }

        // 2.2 v1.3.0 Closed-loop hardware control while Skill Pre-Selection Capsule is open
        if isSkillPreselectActive {
            switch (event.button, event.gesture) {
            case (.buttonC, .longEnd):
                // Finger lifted after long-pressing C to open capsule: keep capsule open & refresh 6s timeout
                resetSkillPreselectDismissTimer()
                return
            case (.buttonC, .single), (.buttonC, .longStart):
                cyclePreselectedSkill(steps: 1)
                return
            case (.buttonC, .double):
                cyclePreselectedSkill(steps: 2)
                return
            case (.buttonC, .trigger):
                return
            case (.buttonB, .single), (.buttonB, .longStart), (.buttonB, .double):
                dismissSkillPreselect()
                return
            case (.buttonB, .trigger), (.buttonB, .longEnd):
                return
            case (.wheel, .single), (.wheel, .longStart):
                // Silently dismiss preselect capsule and allow switcher to open
                clearSkillPreselectState()
                hudViewModel.presentation = .hidden
            case (_, .trigger) where cfg.bindings(for: event.button).hasVoiceOrMouthpiece:
                // Pause auto-dismiss timer while user starts holding Button A (prevents 5.9s race)
                pauseSkillPreselectDismissTimer()
            default:
                break
            }
        }

        // 2.5 v1.2.1 Chorded live skill switching while holding dictation button (0ms .trigger + Pre-Roll early promotion)
        let isDictationActive = (menuBarState == .dictation)
            || (v2GestureRouter.activeOrigin == .holdDictation)
            || (v2GestureRouter.activeOrigin == .tapDictation)
        let isDictationPreRoll = v2GestureRouter.isPreRollArmed
            && (v2GestureRouter.preRollButton.map { cfg.bindings(for: $0).longPress == .voiceDictation } ?? false)
        let isTriggeringDictationButton = (event.button == v2GestureRouter.activeButton)
            || (event.button == v2GestureRouter.preRollButton)

        if (isDictationActive || isDictationPreRoll)
            && (event.button == .buttonC || event.button == .buttonB)
            && !isTriggeringDictationButton {
            if isDictationPreRoll && !isDictationActive && event.gesture != .longEnd {
                let promotedButton = v2GestureRouter.preRollButton ?? .buttonA
                if v2GestureRouter.promotePreRollToHoldDictationIfArmed() {
                    cancelPreRollTimeoutTimer()
                    startDictationSession(
                        isTapMode: false,
                        includePreRoll: true,
                        sourceKeyCode: promotedButton.virtualKeyCode
                    )
                }
            }
            applyChordedSkillGesture(button: event.button, gesture: event.gesture)
            return
        }

        let commands = v2GestureRouter.handle(
            event: event,
            bindings: cfg.resolvedHardwareBindings()
        )
        refreshHardwareDictationChordFlag()
        let openedViaWheelHold = (event.button == .wheel && event.gesture == .longStart)

        for command in commands {
            executeV2Command(command, sourceKeyCode: keyCode, openedViaWheelHold: openedViaWheelHold)
        }
        refreshHardwareDictationChordFlag()
    }

    private func executeV2Command(
        _ command: ProtocolV2GestureCommand,
        sourceKeyCode: UInt16,
        openedViaWheelHold: Bool = false
    ) {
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

        case .cycleMouthpieceSkill(let steps):
            cycleMouthpieceSkill(steps: steps)

        case .cancelMouthpiece:
            hotkeyInterceptor.notifySessionEndedExternally()
            cancelActiveSession()
            hudViewModel.presentation = .toast(message: "已取消智能嘴替")

        case .postDoubleTapSelectAll:
            if isSkillPreselectActive { dismissSkillPreselect() }
            _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyA, flags: .maskCommand)

        case .postCompanionKey(let code, let commandFlag, let optionFlag):
            if isSkillPreselectActive { dismissSkillPreselect() }
            var flags: CGEventFlags = []
            if commandFlag { flags.insert(.maskCommand) }
            if optionFlag { flags.insert(.maskAlternate) }
            _ = focusBridge.postKeyPress(keyCode: code, flags: flags)

        case .postShortcut(let shortcut):
            if isSkillPreselectActive { dismissSkillPreselect() }
            _ = focusBridge.postKeyPress(keyCode: shortcut.keyCode, flags: shortcut.cgEventFlags)

        case .openAISessionSwitcher:
            if isSkillPreselectActive { dismissSkillPreselect() }
            openSwitcher(mode: .aiSessions, openedViaWheelHold: openedViaWheelHold)

        case .openWindowSwitcher:
            if isSkillPreselectActive { dismissSkillPreselect() }
            openSwitcher(mode: .windows, openedViaWheelHold: openedViaWheelHold)

        case .openSkillQuickPicker:
            openOrCycleSkillPreselect()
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
        if telemetryMonitor.isHostSessionSuspended {
            hotkeyInterceptor.resetInputState()
            return
        }
        let swapped = swapHoldAndTap
        switch action {
        case .startPreRoll:
            if isSkillPreselectActive {
                pauseSkillPreselectDismissTimer()
            }
            if !isKeyboardFirstMode && effectiveTriggerKeyCode == KeyCodeNames.f17 {
                isKeyboardF17PreRollActive = true
                refreshHardwareDictationChordFlag()
            }
            beginPreRoll()
        case .cancelPreRollSilently:
            isKeyboardF17PreRollActive = false
            refreshHardwareDictationChordFlag()
            if isSkillPreselectActive {
                resetSkillPreselectDismissTimer()
            }
            cancelPreRollSilently()
        case .enterDictation:
            isKeyboardF17PreRollActive = false
            cancelPreRollTimeoutTimer()
            if menuBarState == .dictation && activeRecordingSessionID != nil {
                // Already promoted early during F17 pre-roll by chorded C/B press; keep current session & skill selector.
                refreshHardwareDictationChordFlag()
                return
            }
            v2GestureRouter.activeOrigin = swapped ? .tapDictation : .holdDictation
            startDictationSession(isTapMode: swapped, includePreRoll: true)
        case .finishDictation:
            isKeyboardF17PreRollActive = false
            v2GestureRouter.reset()
            finishDictationSession()
        case .enterMouthpiece:
            isKeyboardF17PreRollActive = false
            cancelPreRollTimeoutTimer()
            v2GestureRouter.activeOrigin = swapped ? .holdMouthpiece : .tapMouthpiece
            startMouthpieceSession(isHoldMode: swapped, includePreRoll: true)
        case .finishMouthpiece:
            isKeyboardF17PreRollActive = false
            v2GestureRouter.reset()
            finishMouthpieceSession()
        case .cancelActiveSession:
            if menuBarState == .mouthpiece {
                executeV2Command(.cancelMouthpiece, sourceKeyCode: effectiveTriggerKeyCode)
                return
            }
            // Right Option starts pre-roll on every chord. Keep the existing selection
            // so a second Option+C advances it rather than reopening at item one.
            if isSkillPreselectActive && activeRecordingSessionID == nil {
                cancelPreRollSilently()
                resetSkillPreselectDismissTimer()
                return
            }
            isKeyboardF17PreRollActive = false
            v2GestureRouter.reset()
            cancelActiveSession()
        }
        refreshHardwareDictationChordFlag()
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

    private func prewarmLLMConnectionIfNeeded() {
        guard configStore.config.llmPrewarmEnabled else { return }
        let endpoint = llmRouter.activeEndpoint
        LLMConnectionPrewarmer.shared.prewarmIfNeeded(baseURL: endpoint.baseURL, apiKey: endpoint.apiKey)
    }

    private func beginPreRoll() {
        LocalQwenRuntimeManager.shared.prepareSelectedModel()
        micPreview.stop()
        audioSessionGeneration &+= 1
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
        telemetryMonitor.setVoiceSleepInhibit(active: true)
        prewarmLLMConnectionIfNeeded()
    }

    private func cancelPreRollSilently() {
        guard activeRecordingSessionID == nil else { return }
        isKeyboardF17PreRollActive = false
        preRollSkillSelector = nil
        chordedSkillTracker.reset()
        audioCapture.stop(flushRemaining: false)
        telemetryMonitor.setVoiceSleepInhibit(active: false)
        hudViewModel.resetWaveform()
        refreshIdleMenuBarState()
    }

    // MARK: - v1.3.0 Skill Pre-Selection Capsule (Long-Press C -> Tap C Cycle -> Hold A Speak)

    private func openOrCycleSkillPreselect() {
        guard !switcherViewModel.isVisible else { return }
        if menuBarState == .mouthpiece {
            cycleMouthpieceSkill(steps: 1)
            return
        }
        guard menuBarState != .dictation, menuBarState != .processing else { return }

        if isSkillPreselectActive {
            cyclePreselectedSkill(steps: 1)
            return
        }

        let targetApp = focusBridge.currentForegroundApp()
        let matched = SkillMatcher.matchedSkill(for: targetApp.bundleIdentifier, in: configStore.config)
        var selector = DictationSkillSelector(
            voiceSkills: configStore.config.voiceSkills,
            initialMatchedSkill: matched
        )
        // Immediately jump to the first skill (e.g. ⚡职场即时消息) so pressing A right away works in 0 extra taps!
        selector.cycleNext()

        preselectedSkillSelector = selector
        setSkillPreselectActive(true)
        hudViewModel.anchorRect = focusBridge.queryFocusedElementScreenRect()
        refreshSkillPreselectHUDPresentation()
        resetSkillPreselectDismissTimer()
    }

    private func cyclePreselectedSkill(steps: Int) {
        guard isSkillPreselectActive, var selector = preselectedSkillSelector else { return }
        selector.cycleNext(steps: steps)
        preselectedSkillSelector = selector
        refreshSkillPreselectHUDPresentation()
        resetSkillPreselectDismissTimer()
    }

    private func refreshSkillPreselectHUDPresentation() {
        guard let selector = preselectedSkillSelector else { return }
        let pills = selector.hudPreviewPills() ?? []
        let isRaw = (selector.confirmedOption == .rawDictation)
        let label = selector.confirmedOption.compactBadgeLabel
        hudViewModel.preselectTrigger = isKeyboardFirstMode ? triggerLabel : "按键 A"
        hudViewModel.preselectTap = swapHoldAndTap
        hudViewModel.preselectShortcut = isKeyboardFirstMode ? (hotkeyInterceptor.skillQuickPickerShortcut?.displayString ?? "Delete") : nil
        hudViewModel.presentation = .skillPreselect(
            selectedLabel: label,
            isRawDictation: isRaw,
            pills: pills
        )
    }

    private func resetSkillPreselectDismissTimer() {
        skillPreselectDismissTimer?.invalidate()
        skillPreselectDismissTimer = Timer.scheduledTimer(
            withTimeInterval: Self.skillPreselectTimeoutSeconds,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.dismissSkillPreselect()
            }
        }
    }

    private func pauseSkillPreselectDismissTimer() {
        skillPreselectDismissTimer?.invalidate()
        skillPreselectDismissTimer = nil
    }

    private func clearSkillPreselectState() {
        pauseSkillPreselectDismissTimer()
        preselectedSkillSelector = nil
        setSkillPreselectActive(false)
    }

    private func dismissSkillPreselect() {
        clearSkillPreselectState()
        if case .skillPreselect = hudViewModel.presentation {
            hudViewModel.presentation = .hidden
        }
    }

    // MARK: - Chorded Live Skill Switching (Hold A + Tap C / B)

    private func ensureDictationSkillSelector(isPreRoll: Bool) {
        if isPreRoll {
            if preRollSkillSelector == nil {
                let targetApp = focusBridge.currentForegroundApp()
                let matched = SkillMatcher.matchedSkill(for: targetApp.bundleIdentifier, in: configStore.config)
                preRollSkillSelector = DictationSkillSelector(
                    voiceSkills: configStore.config.voiceSkills,
                    initialMatchedSkill: matched
                )
            }
        } else if dictationSkillSelector == nil {
            let targetApp = activeTargetApp ?? focusBridge.currentForegroundApp()
            let matched = SkillMatcher.matchedSkill(for: targetApp.bundleIdentifier, in: configStore.config)
            dictationSkillSelector = DictationSkillSelector(
                voiceSkills: configStore.config.voiceSkills,
                initialMatchedSkill: matched
            )
        }
    }

    private func applyChordedSkillGesture(button: ScepterHardwareButton, gesture: ScepterHardwareGesture) {
        ensureDictationSkillSelector(isPreRoll: false)
        guard var selector = dictationSkillSelector else { return }
        let changed = chordedSkillTracker.handle(
            button: button,
            gesture: gesture,
            now: CFAbsoluteTimeGetCurrent(),
            selector: &selector
        )
        dictationSkillSelector = selector
        if changed {
            refreshDictationHUDPresentation()
        }
    }

    private func handleKeyboardChordCompanionKey(button: ScepterHardwareButton, gesture: ScepterHardwareGesture) {
        guard configStore.config.isEnabled, !switcherViewModel.isVisible else { return }

        if menuBarState == .mouthpiece {
            let event = ScepterKeyGestureEvent(button: button, gesture: gesture, sequence: 0, isSynthetic: true)
            for command in v2GestureRouter.consumeMouthpieceControls(event, menuBarState: menuBarState) ?? [] {
                executeV2Command(command, sourceKeyCode: button.virtualKeyCode)
            }
            return
        }

        let isDictationActive = (menuBarState == .dictation)
            || (v2GestureRouter.activeOrigin == .holdDictation)
            || (v2GestureRouter.activeOrigin == .tapDictation)

        if !isDictationActive {
            if v2GestureRouter.isPreRollArmed,
               let preRollBtn = v2GestureRouter.preRollButton,
               configStore.config.bindings(for: preRollBtn).longPress == .voiceDictation {
                if v2GestureRouter.promotePreRollToHoldDictationIfArmed() {
                    cancelPreRollTimeoutTimer()
                    startDictationSession(
                        isTapMode: false,
                        includePreRoll: true,
                        sourceKeyCode: preRollBtn.virtualKeyCode
                    )
                }
            } else if isKeyboardF17PreRollActive {
                isKeyboardF17PreRollActive = false
                _ = hotkeyInterceptor.stateMachine.promotePendingHoldToDictationIfArmed()
                v2GestureRouter.activeOrigin = .holdDictation
                startDictationSession(
                    isTapMode: false,
                    includePreRoll: true,
                    sourceKeyCode: KeyCodeNames.f17
                )
            } else {
                return
            }
        }

        applyChordedSkillGesture(button: button, gesture: gesture)
    }

    private func refreshDictationHUDPresentation() {
        guard let meta = activeDictationHUDMeta else { return }
        let selector = dictationSkillSelector
        let confirmedLabel = selector?.hudConfirmedSkillLabel
        let isManual = selector?.wasManuallyConfirmed ?? false
        let previewStrip = selector?.hudPreviewPills()

        let effectiveEngineLabel: String
        if !isManual, let autoSkill = selector?.confirmedOption.skill {
            let badgePrefix = autoSkill.isGlobalSkill ? "🌐" : "⚡"
            effectiveEngineLabel = "\(meta.baseEngineLabel) · \(badgePrefix)\(autoSkill.name)"
        } else {
            effectiveEngineLabel = meta.baseEngineLabel
        }

        hudViewModel.presentation = .dictation(
            partialText: meta.partialText,
            keyName: meta.keyName,
            isTapMode: meta.isTapMode,
            micLabel: meta.micLabel,
            isHandsetMic: meta.isHandsetMic,
            engineLabel: effectiveEngineLabel,
            confirmedSkillLabel: confirmedLabel,
            isSkillManuallyConfirmed: isManual,
            skillPreviewStrip: previewStrip
        )
    }

    // MARK: - Strict FIFO Audio Frame Pipeline (0ms Zero-Latency Buffering)

    private func resetAudioSenderPipeline() {
        audioFrameContinuation?.finish()
        audioFrameContinuation = nil
        audioSenderTask?.cancel()
        audioSenderTask = nil
    }

    private func createAudioFrameBuffer() -> (stream: AsyncStream<Data>, continuation: AsyncStream<Data>.Continuation) {
        resetAudioSenderPipeline()
        var capturedContinuation: AsyncStream<Data>.Continuation!
        let stream = AsyncStream<Data>(bufferingPolicy: .unbounded) { continuation in
            capturedContinuation = continuation
        }
        audioFrameContinuation = capturedContinuation
        return (stream, capturedContinuation)
    }

    private func attachAudioSenderPipeline(stream: AsyncStream<Data>, to asr: ASRProvider, mouthpiece: Bool = false) {
        audioSenderTask?.cancel()
        let generation = audioSessionGeneration
        audioSenderTask = Task { [weak self] in
            do {
                for await pcmFrame in stream {
                    try Task.checkCancellation()
                    try await asr.sendAudioFrame(pcmFrame)
                }
            } catch where mouthpiece && MouthpieceSpeech.isNoSpeech(error) {
                // The provider retains its terminal result for finishMouthpieceSession.
                return
            } catch {
                await asr.cancelSession()
                guard let self, !Task.isCancelled, self.audioSessionGeneration == generation else { return }
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    private func currentMicAndEngineBadge() -> (micLabel: String, isHandsetMic: Bool, engineLabel: String) {
        let engineLabel = configStore.config.engineLabel
        guard let dev = deviceManager.activeDevice else {
            return ("🎧 默认麦", false, engineLabel)
        }
        if dev.isWhisPrompt {
            return ("🎙 手持端麦", true, engineLabel)
        }
        let raw = dev.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shortName: String
        if raw.localizedCaseInsensitiveContains("MacBook")
            || raw.localizedCaseInsensitiveContains("Built-in")
            || raw.contains("内置") {
            shortName = "内置麦"
        } else if raw.count > 14 {
            shortName = String(raw.prefix(14)) + "…"
        } else if raw.isEmpty {
            shortName = "默认麦"
        } else {
            shortName = raw
        }
        return ("🎧 \(shortName)", false, engineLabel)
    }

    // MARK: - Dictation Flow

    private func startDictationSession(
        isTapMode: Bool? = nil,
        includePreRoll: Bool = true,
        sourceKeyCode: UInt16? = nil
    ) {
        micPreview.stop()
        cancelPreRollTimeoutTimer()
        activeSessionTask?.cancel()
        audioSessionGeneration &+= 1
        let sessionID = UUID()
        let generation = audioSessionGeneration
        activeRecordingSessionID = sessionID
        activeCapturedContext = nil
        activeTargetApp = focusBridge.currentForegroundApp()
        // Capture & lock focused input field rect (rejects AXWebArea & height > 240 -> bottom golden zone)
        hudViewModel.anchorRect = focusBridge.queryFocusedElementScreenRect()
        menuBarState = .dictation
        refreshHardwareDictationChordFlag()
        telemetryMonitor.setVoiceSleepInhibit(active: true)

        let keyName = triggerDisplayLabel(for: sourceKeyCode ?? effectiveTriggerKeyCode)
        let tapMode = isTapMode ?? swapHoldAndTap
        let badge = currentMicAndEngineBadge()
        let vocab = configStore.config.customVocabulary
        if isSkillPreselectActive, var preselected = preselectedSkillSelector {
            preselected.collapsePreviewKeepingSelection()
            dictationSkillSelector = preselected
            preRollSkillSelector = nil
            chordedSkillTracker.reset()
            clearSkillPreselectState()
        } else if let preRollSel = preRollSkillSelector {
            dictationSkillSelector = preRollSel
            preRollSkillSelector = nil
        } else {
            chordedSkillTracker.reset()
            let matchedSkill = SkillMatcher.matchedSkill(
                for: activeTargetApp?.bundleIdentifier,
                in: configStore.config
            )
            dictationSkillSelector = DictationSkillSelector(
                voiceSkills: configStore.config.voiceSkills,
                initialMatchedSkill: matchedSkill
            )
        }
        if dictationSkillSelector?.effectiveSkillForFinish != nil {
            prewarmLLMConnectionIfNeeded()
        }
        activeDictationHUDMeta = (
            partialText: "",
            keyName: keyName,
            isTapMode: tapMode,
            micLabel: badge.micLabel,
            isHandsetMic: badge.isHandsetMic,
            baseEngineLabel: badge.engineLabel
        )
        refreshDictationHUDPresentation()

        let asr = makeASRProvider()
        activeASR = asr

        // 0ms zero-latency parallel audio capture into FIFO AsyncStream while WebSocket handshakes
        let (audioStream, frameContinuation) = createAudioFrameBuffer()
        var audioStartedImmediately = false
        if AudioCaptureService.authorizationStatus() == .authorized {
            isMicrophoneAuthorized = true
            let activeDev = deviceManager.activeDevice
            do {
                try audioCapture.startStreaming(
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
                audioStartedImmediately = true
            } catch {
                abortWithError(error.localizedDescription)
                return
            }
        }

        activeSessionTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.audioSessionGeneration == generation else { return }
            if !audioStartedImmediately {
                let micGranted = await AudioCaptureService.requestMicrophonePermission()
                guard !Task.isCancelled, self.audioSessionGeneration == generation else { return }
                self.isMicrophoneAuthorized = micGranted
                guard micGranted else {
                    self.abortWithError(AudioCaptureError.microphonePermissionDenied.localizedDescription)
                    return
                }
                let activeDev = self.deviceManager.activeDevice
                do {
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
                    return
                }
            }

            do {
                try await asr.startSession(
                    onPartial: { [weak self] text in
                        let corrected = VocabularyCorrector.apply(to: text, vocabulary: vocab)
                        Task { @MainActor [weak self] in
                            guard let self,
                                  SessionStateGuard.shouldAcceptStreamingCallback(
                                      callbackSessionID: sessionID,
                                      activeRecordingSessionID: self.activeRecordingSessionID
                                  ) else { return }
                            self.activeDictationHUDMeta?.partialText = corrected
                            self.refreshDictationHUDPresentation()
                        }
                    },
                    onError: { [weak self] err in
                        Task { @MainActor [weak self] in
                            guard let self,
                                  SessionStateGuard.shouldAcceptStreamingCallback(
                                      callbackSessionID: sessionID,
                                      activeRecordingSessionID: self.activeRecordingSessionID
                                  ) else { return }
                            self.abortWithError(err.localizedDescription)
                        }
                    }
                )
                guard !Task.isCancelled, self.audioSessionGeneration == generation else { return }
                self.attachAudioSenderPipeline(stream: audioStream, to: asr)
            } catch {
                if !Task.isCancelled && self.audioSessionGeneration == generation {
                    self.abortWithError(error.localizedDescription)
                }
            }
        }
    }

    private func finishDictationSession() {
        cancelPreRollTimeoutTimer()
        activeRecordingSessionID = nil
        let startupTask = activeSessionTask
        let drainGeneration = audioSessionGeneration
        let capturedContinuation = audioFrameContinuation

        menuBarState = .processing
        let asr = activeASR
        let targetApp = activeTargetApp ?? focusBridge.currentForegroundApp()
        let selector = dictationSkillSelector ?? DictationSkillSelector(
            voiceSkills: configStore.config.voiceSkills,
            initialMatchedSkill: SkillMatcher.matchedSkill(
                for: targetApp.bundleIdentifier,
                in: configStore.config
            )
        )
        dictationSkillSelector = nil
        preRollSkillSelector = nil
        chordedSkillTracker.reset()
        isKeyboardF17PreRollActive = false
        activeDictationHUDMeta = nil
        refreshHardwareDictationChordFlag()
        let vocab = configStore.config.customVocabulary
        activeASR = nil

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 110ms wireless RF tail-audio drain so trailing soft particles (e.g. "呢/吗/了") are never clipped.
                try? await Task.sleep(nanoseconds: 110_000_000)
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else {
                    capturedContinuation?.finish()
                    startupTask?.cancel()
                    return
                }
                self.audioCapture.finishStreamingAndCoast()
                capturedContinuation?.finish()
                self.audioFrameContinuation = nil
                self.telemetryMonitor.setVoiceSleepInhibit(active: false)

                await startupTask?.value
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                let pendingSender = self.audioSenderTask
                self.audioSenderTask = nil
                await pendingSender?.value
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }

                let rawFinal = try await asr?.finishSession() ?? ""
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                let finalText = VocabularyCorrector.apply(to: rawFinal, vocabulary: vocab)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !finalText.isEmpty else {
                    self.hudViewModel.presentation = .hidden
                    self.refreshIdleMenuBarState(forceExitActiveSession: true)
                    return
                }

                guard let skill = selector.effectiveSkillForFinish else {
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
                        replaceWholeField: false,
                        successToastMessage: selector.wasManuallyConfirmed
                            ? "已上屏（原话直出 · \(finalText.count) 字）"
                            : nil
                    )
                    return
                }

                // Short-utterance 0ms bypass protection (skipped when user manually confirmed a skill via B / double-C)
                guard selector.shouldTriggerRewrite(transcript: finalText) else {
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
                        replaceWholeField: false,
                        successToastMessage: "已上屏（短句直出 · \(finalText.count) 字）"
                    )
                    return
                }

                // Matched skill rewrite with zero-drop fallback guarantee
                let cfg = self.configStore.config
                let skillThinkingLabel = skill.isGlobalSkill ? "🌐 \(skill.name)" : skill.name
                self.hudViewModel.presentation = .mouthpieceThinking(
                    capturedCharCount: finalText.count,
                    streamingOutput: "",
                    skillName: skillThinkingLabel
                )

                let skillService = SkillRewriteService(router: self.llmRouter)
                let execution = OSAllocatedUnfairLock<LLMExecutionMetadata?>(initialState: nil)

                do {
                    let rewritten = try await skillService.streamApply(
                        skill: skill,
                        transcript: finalText,
                        appName: targetApp.name,
                        bundleID: targetApp.bundleIdentifier,
                        customVocabulary: VocabularyCorrector.hotwords(from: cfg.customVocabulary),
                        globalExtraRule: cfg.globalSkillExtraRule,
                        onExecutionMetadata: { metadata in execution.withLock { $0 = metadata } }
                    ) { [weak self] partial in
                        await MainActor.run { [weak self] in
                            guard let self, !Task.isCancelled, self.audioSessionGeneration == drainGeneration,
                                  self.menuBarState == .processing else { return }
                            self.hudViewModel.presentation = .mouthpieceThinking(
                                capturedCharCount: finalText.count,
                                streamingOutput: partial,
                                skillName: skillThinkingLabel
                            )
                        }
                    }

                    guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                    self.historyStore.append(
                        HistoryRecord(
                            kind: .dictation,
                            appName: targetApp.name,
                            sourceText: finalText,
                            resultText: rewritten,
                            appliedSkillName: skill.name,
                            execution: execution.withLock { $0 }
                        )
                    )

                    let toastIcon = skill.isGlobalSkill ? "🌐" : "⚡"
                    await self.deliverTextToFocus(
                        rewritten,
                        targetPID: targetApp.processIdentifier,
                        replaceWholeField: false,
                        successToastMessage: "\(toastIcon) \(skill.name) 已上屏（\(rewritten.count) 字）"
                    )
                } catch {
                    guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                    let fallback = CloudRewriteFallback(mode: .generate, transcript: rawFinal)
                    self.historyStore.append(HistoryRecord(
                        kind: .dictation, appName: targetApp.name, resultText: rawFinal, execution: execution.withLock { $0 }
                    ))
                    await self.deliverTextToFocus(rawFinal, targetPID: targetApp.processIdentifier,
                                                  replaceWholeField: false, successToastMessage: fallback.toast)
                }
            } catch {
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    // MARK: - Mouthpiece Flow

    private func cycleMouthpieceSkill(steps: Int) {
        mouthpieceRecording?.selector.cycleNext(steps: steps)
        refreshMouthpieceHUD()
    }

    private func refreshMouthpieceHUD() {
        guard let recording = mouthpieceRecording, let captured = activeCapturedContext,
              menuBarState == .mouthpiece else { return }
        hudViewModel.presentation = .mouthpieceRecording(
            appName: captured.app.name, captureScope: captured.captureScope,
            capturedCharCount: captured.sourceText?.count, partialInstruction: recording.partialInstruction,
            keyName: recording.keyName, isHoldMode: recording.holdMode,
            micLabel: recording.badge.micLabel, isHandsetMic: recording.badge.isHandsetMic,
            engineLabel: recording.badge.engineLabel,
            selectedSkillName: recording.selector.effectiveSkillForFinish?.name
        )
    }

    private func startMouthpieceSession(
        isHoldMode: Bool? = nil,
        includePreRoll: Bool = true,
        sourceKeyCode: UInt16? = nil
    ) {
        activeCapturedContext = nil
        micPreview.stop()
        prewarmLLMConnectionIfNeeded()
        let cfg = configStore.config
        let matched = SkillMatcher.matchedSkill(for: focusBridge.currentForegroundApp().bundleIdentifier, in: cfg)
        let selector = DictationSkillSelector.mouthpiece(
            voiceSkills: cfg.voiceSkills, matched: matched,
            preselected: isSkillPreselectActive ? preselectedSkillSelector : nil
        )
        clearSkillPreselectState()
        cancelPreRollTimeoutTimer()
        activeSessionTask?.cancel()
        audioSessionGeneration &+= 1
        let generation = audioSessionGeneration
        let sessionID = UUID()
        activeRecordingSessionID = sessionID
        menuBarState = .mouthpiece
        telemetryMonitor.setVoiceSleepInhibit(active: true)

        let keyName = triggerDisplayLabel(for: sourceKeyCode ?? effectiveTriggerKeyCode)
        let holdMode = isHoldMode ?? swapHoldAndTap
        mouthpieceRecording = (selector, "", keyName, holdMode, currentMicAndEngineBadge())
        let vocab = cfg.customVocabulary

        let asr = makeASRProvider()
        activeASR = asr

        // 0ms zero-latency parallel audio capture into FIFO AsyncStream if mic is already authorized
        let (audioStream, frameContinuation) = createAudioFrameBuffer()
        var audioStartedImmediately = false
        if AudioCaptureService.authorizationStatus() == .authorized {
            isMicrophoneAuthorized = true
            let activeDev = deviceManager.activeDevice
            do {
                try audioCapture.startStreaming(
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
                audioStartedImmediately = true
            } catch {
                abortWithError(error.localizedDescription)
                return
            }
        }

        activeSessionTask = Task { [weak self] in
            guard let self, !Task.isCancelled, self.audioSessionGeneration == generation else { return }

            if !audioStartedImmediately {
                let micGranted = await AudioCaptureService.requestMicrophonePermission()
                guard !Task.isCancelled, self.audioSessionGeneration == generation else { return }
                self.isMicrophoneAuthorized = micGranted
                guard micGranted else {
                    self.abortWithError(AudioCaptureError.microphonePermissionDenied.localizedDescription)
                    return
                }
                let activeDev = self.deviceManager.activeDevice
                do {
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
                    return
                }
            }

            let captured = await self.focusBridge.captureContextForMouthpiece(
                autoSelectAllEnabled: cfg.autoSelectAllEnabled,
                autoSelectAllBundleIDs: cfg.autoSelectAllBundleIDs
            )
            guard !Task.isCancelled, self.audioSessionGeneration == generation else { return }
            self.activeCapturedContext = captured
            self.activeTargetApp = captured.app
            // Capture & lock focused input field rect after AX prewarm
            self.hudViewModel.anchorRect = self.focusBridge.queryFocusedElementScreenRect()
            self.refreshMouthpieceHUD()

            do {
                try await asr.startSession(
                    onPartial: { [weak self] text in
                        let corrected = VocabularyCorrector.apply(to: text, vocabulary: vocab)
                        Task { @MainActor [weak self] in
                            guard let self,
                                  SessionStateGuard.shouldAcceptStreamingCallback(
                                      callbackSessionID: sessionID,
                                      activeRecordingSessionID: self.activeRecordingSessionID
                                  ) else { return }
                            self.mouthpieceRecording?.partialInstruction = corrected
                            self.refreshMouthpieceHUD()
                        }
                    },
                    onError: { [weak self] err in
                        guard !MouthpieceSpeech.isNoSpeech(err) else { return }
                        Task { @MainActor [weak self] in
                            guard let self,
                                  SessionStateGuard.shouldAcceptStreamingCallback(
                                      callbackSessionID: sessionID,
                                      activeRecordingSessionID: self.activeRecordingSessionID
                                  ) else { return }
                            self.abortWithError(err.localizedDescription)
                        }
                    }
                )
                guard !Task.isCancelled, self.audioSessionGeneration == generation else { return }
                self.attachAudioSenderPipeline(stream: audioStream, to: asr, mouthpiece: true)
            } catch {
                if !Task.isCancelled && self.audioSessionGeneration == generation {
                    self.abortWithError(error.localizedDescription)
                }
            }
        }
    }

    private func finishMouthpieceSession() {
        cancelPreRollTimeoutTimer()
        activeRecordingSessionID = nil
        let startupTask = activeSessionTask
        let drainGeneration = audioSessionGeneration
        let capturedContinuation = audioFrameContinuation

        let selectedSkill = mouthpieceRecording?.selector.effectiveSkillForFinish
        mouthpieceRecording = nil
        menuBarState = .processing
        refreshHardwareDictationChordFlag()

        let asr = activeASR
        activeASR = nil
        let vocab = configStore.config.customVocabulary

        hudViewModel.presentation = .mouthpieceThinking(
            capturedCharCount: activeCapturedContext?.sourceText?.count,
            streamingOutput: "", skillName: selectedSkill?.name
        )

        activeSessionTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 110ms wireless RF tail-audio drain so trailing soft particles are captured completely.
                try? await Task.sleep(nanoseconds: 110_000_000)
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else {
                    capturedContinuation?.finish()
                    startupTask?.cancel()
                    return
                }
                self.audioCapture.finishStreamingAndCoast()
                capturedContinuation?.finish()
                self.audioFrameContinuation = nil
                self.telemetryMonitor.setVoiceSleepInhibit(active: false)

                await withTaskCancellationHandler {
                    await startupTask?.value
                } onCancel: {
                    startupTask?.cancel()
                }
                // A quick release can beat ⌘A + ⌘C. Only this generation may consume its draft.
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                let captured = self.activeCapturedContext
                self.activeCapturedContext = nil
                guard let captured else {
                    self.abortWithError("未能获取本次输入上下文，请重试。")
                    return
                }
                let capturedCount = captured.sourceText?.count
                self.hudViewModel.presentation = .mouthpieceThinking(
                    capturedCharCount: capturedCount,
                    streamingOutput: "", skillName: selectedSkill?.name
                )
                let pendingSender = self.audioSenderTask
                self.audioSenderTask = nil
                await pendingSender?.value
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }

                let rawInstruction = try await MouthpieceSpeech.finish(asr)
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                let instruction = VocabularyCorrector.apply(to: rawInstruction, vocabulary: vocab)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let plan = MouthpieceExecutionPlan.resolve(sourceText: captured.sourceText, instruction: instruction,
                                                            selectedSkill: selectedSkill)
                let cfg = self.configStore.config
                let service = MouthpieceService(router: self.llmRouter)
                let execution = OSAllocatedUnfairLock<LLMExecutionMetadata?>(initialState: nil)
                let rewritten: String
                do {
                    let output = try await service.execute(
                        plan, appName: captured.app.name, bundleID: captured.app.bundleIdentifier,
                        customVocabulary: VocabularyCorrector.hotwords(from: cfg.customVocabulary),
                        globalExtraRule: cfg.globalSkillExtraRule,
                        onExecutionMetadata: { metadata in execution.withLock { $0 = metadata } }
                    ) { [weak self] partial in
                        await MainActor.run { [weak self] in
                            guard let self, !Task.isCancelled, self.audioSessionGeneration == drainGeneration,
                                  self.menuBarState == .processing else { return }
                            self.hudViewModel.presentation = .mouthpieceThinking(
                                capturedCharCount: capturedCount, streamingOutput: partial, skillName: selectedSkill?.name
                            )
                        }
                    }
                    guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                    guard let output else {
                        self.hudViewModel.resetWaveform()
                        self.hudViewModel.presentation = .hidden
                        self.refreshIdleMenuBarState(forceExitActiveSession: true)
                        return
                    }
                    rewritten = output
                } catch {
                    guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                    let fallback = plan.fallback(rawInstruction: rawInstruction)
                    switch fallback {
                    case .insert(let text):
                        self.historyStore.append(HistoryRecord(
                            kind: .dictation, appName: captured.app.name, resultText: text, execution: execution.withLock { $0 }
                        ))
                        await self.deliverTextToFocus(text, targetPID: captured.app.processIdentifier,
                                                      replaceWholeField: false, successToastMessage: fallback.toast)
                    case .preserve:
                        self.hudViewModel.resetWaveform()
                        self.refreshIdleMenuBarState(forceExitActiveSession: true)
                        self.hudViewModel.presentation = .toast(message: fallback.toast)
                    }
                    return
                }

                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                let newRecord = HistoryRecord(
                    kind: .mouthpiece,
                    appName: captured.app.name,
                    sourceText: captured.sourceText,
                    voiceInstruction: instruction.isEmpty ? nil : instruction,
                    resultText: rewritten,
                    appliedSkillName: selectedSkill?.name,
                    execution: execution.withLock { $0 }
                )
                self.historyStore.append(newRecord)
                self.vocabMemoryStore.ingestRecords(
                    [newRecord],
                    existingVocabulary: self.configStore.config.customVocabulary
                )

                await self.deliverTextToFocus(
                    rewritten,
                    targetPID: captured.app.processIdentifier,
                    replaceWholeField: captured.captureScope.shouldReplaceWholeFieldOnWriteBack,
                    reselectViaKeyboard: captured.captureScope == .selectAllCopy
                )
            } catch is CancellationError {
                guard self.audioSessionGeneration == drainGeneration else { return }
                self.hudViewModel.presentation = .hidden
                self.refreshIdleMenuBarState(forceExitActiveSession: true)
            } catch {
                guard !Task.isCancelled, self.audioSessionGeneration == drainGeneration else { return }
                self.abortWithError(error.localizedDescription)
            }
        }
    }

    private func triggerDisplayLabel(for keyCode: UInt16) -> String {
        if isKeyboardFirstMode {
            return KeyCodeNames.name(for: keyCode)
        }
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
        activeCapturedContext = nil
        audioSessionGeneration &+= 1
        activeRecordingSessionID = nil
        mouthpieceRecording = nil
        dictationSkillSelector = nil
        preRollSkillSelector = nil
        clearSkillPreselectState()
        chordedSkillTracker.reset()
        isKeyboardF17PreRollActive = false
        activeDictationHUDMeta = nil
        v2GestureRouter.reset()
        refreshHardwareDictationChordFlag()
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
        refreshIdleMenuBarState(forceExitActiveSession: true)
    }

    private func deliverTextToFocus(
        _ text: String,
        targetPID: pid_t?,
        replaceWholeField: Bool,
        reselectViaKeyboard: Bool = false,
        successToastMessage: String? = nil
    ) async {
        let outcome = await focusBridge.writeBack(
            text: text,
            expectedTargetPID: targetPID,
            replaceWholeField: replaceWholeField,
            reselectViaKeyboard: reselectViaKeyboard
        )
        guard !Task.isCancelled else { return }
        hudViewModel.resetWaveform()
        refreshIdleMenuBarState(forceExitActiveSession: true)

        switch outcome {
        case .pastedAutomatically:
            hudViewModel.presentation = .toast(message: successToastMessage ?? "已上屏（\(text.count) 字）")
        case .requiresManualCopy(let preservedText, let reason):
            hudViewModel.copiedFeedback = false
            hudViewModel.presentation = .manualCopy(text: preservedText, reason: reason)
        }
    }

    private func abortWithError(_ message: String) {
        cancelPreRollTimeoutTimer()
        activeCapturedContext = nil
        audioSessionGeneration &+= 1
        activeRecordingSessionID = nil
        mouthpieceRecording = nil
        dictationSkillSelector = nil
        preRollSkillSelector = nil
        clearSkillPreselectState()
        chordedSkillTracker.reset()
        isKeyboardF17PreRollActive = false
        activeDictationHUDMeta = nil
        v2GestureRouter.reset()
        refreshHardwareDictationChordFlag()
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
        refreshIdleMenuBarState(forceExitActiveSession: true)
    }

    private func makeASRProvider() -> ASRProvider {
        let engine = makeASREngine()
        guard configStore.config.vadGateEnabled else { return engine }
        return VoiceGatedASR(engine: engine, sensitivity: configStore.config.vadSensitivity)
    }

    // Connection tests send synthetic silence directly, bypassing the speech gate.
    func makeASREngine() -> ASREngine {
        let cfg = configStore.config
        let creds = configStore.credentials
        let effectiveHotwords = VocabularyCorrector.hotwords(from: cfg.customVocabulary)
        switch cfg.asrProvider {
        case .volcengine:
            return VolcengineBigModelASR(
                configuration: VolcengineASRConfiguration(
                    endpoint: cfg.volcengineEndpoint,
                    appKey: creds.volcengineAppKey,
                    accessKey: creds.volcengineAccessKey,
                    resourceId: cfg.volcengineResourceId,
                    hotwords: effectiveHotwords,
                    enableDDC: cfg.volcengineEnableDDC
                )
            )
        case .dashscopeQwen:
            return DashScopeRealtimeASR(configuration: .init(
                endpoint: cfg.dashscopeEndpoint, model: cfg.dashscopeModel,
                apiKey: creds.dashscopeAPIKey, language: cfg.dashscopeLanguage
            ))
        case .localQwenASR:
            return LocalQwenASR(configuration: .init(config: cfg, apiKey: creds.localASRKey))
        case .appleNative:
            return AppleNativeASR(
                localeIdentifier: cfg.appleSpeechLocale,
                contextualStrings: effectiveHotwords
            )
        }
    }
}
