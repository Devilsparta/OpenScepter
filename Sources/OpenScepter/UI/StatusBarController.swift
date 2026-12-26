import Cocoa
import Combine
import OpenScepterCore

enum AppVersionInfo {
    static var displayBadge: String { badge(from: Bundle.main.infoDictionary) }

    static func badge(from info: [String: Any]?) -> String {
        guard let short = info?["CFBundleShortVersionString"] as? String, !short.isEmpty,
              let build = info?["CFBundleVersion"] as? String, !build.isEmpty else {
            return "v1.6.2 (Build 34)"
        }
        return "v\(short) (Build \(build))"
    }
}

@MainActor
public final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private weak var coordinator: AppCoordinator?
    private var cancellables = Set<AnyCancellable>()

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        updateIcon(for: coordinator.menuBarState)
        rebuildMenu()

        coordinator.$menuBarState
            .receive(on: RunLoop.main)
            .sink { [weak self] state in
                self?.updateIcon(for: state)
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        coordinator.deviceManager.$activeDevice
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        coordinator.deviceManager.$inputDevices
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        coordinator.configStore.$config
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        coordinator.telemetryMonitor.$telemetry
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)

        coordinator.telemetryMonitor.$isOfficialClientRunning
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildMenu()
            }
            .store(in: &cancellables)
    }

    private func updateIcon(for state: MenuBarVisualState) {
        guard let button = statusItem.button else { return }

        let symbolName: String
        var tintColor: NSColor? = nil
        switch state {
        case .idle:
            symbolName = "waveform.and.mic"
        case .paused:
            symbolName = "mic.slash"
        case .needsPermission:
            symbolName = "exclamationmark.triangle"
            tintColor = .systemOrange
        case .dictation:
            symbolName = "waveform.circle.fill"
            tintColor = NSColor(srgbRed: 1.0, green: 121/255.0, blue: 27/255.0, alpha: 1.0)
        case .mouthpiece:
            symbolName = "sparkles"
            tintColor = .systemIndigo
        case .processing:
            symbolName = "ellipsis.circle.fill"
            tintColor = .systemIndigo
        }

        if let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "OpenScepter") {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let configured = image.withSymbolConfiguration(config) ?? image
            configured.isTemplate = (tintColor == nil)
            button.image = configured
            button.contentTintColor = tintColor
        } else {
            button.title = "OS"
        }
    }

    public func rebuildMenu() {
        guard let coordinator else { return }
        let config = coordinator.configStore.config
        let menu = NSMenu()
        let version = NSMenuItem(title: "OpenScepter \(AppVersionInfo.displayBadge)", action: nil, keyEquivalent: "")
        version.isEnabled = false
        menu.addItem(version)
        menu.addItem(.separator())

        // 1. Header status
        let keyName = KeyCodeNames.name(for: coordinator.effectiveTriggerKeyCode)
        let holdDesc = coordinator.swapHoldAndTap ? "嘴替" : "直输"
        let tapDesc = coordinator.swapHoldAndTap ? "直输" : "嘴替"

        let statusTitle: String
        switch coordinator.menuBarState {
        case .needsPermission:
            statusTitle = "⚠️ 需要辅助功能权限以拦截 \(keyName)"
        case .paused:
            statusTitle = "已暂停监听（触发键 \(keyName)）"
        case .dictation:
            statusTitle = "正在语音直输…"
        case .mouthpiece:
            statusTitle = "正在录制智能嘴替指令…"
        case .processing:
            statusTitle = "DeepSeek-Flash 正在改写…"
        case .idle:
            let modePrefix = coordinator.isKeyboardFirstMode ? "键盘就绪" : "手持硬件就绪"
            statusTitle = "\(modePrefix) · 按住 \(keyName) \(holdDesc) / 单击 \(tapDesc)"
        }

        let statusLine = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)

        if !coordinator.isKeyboardFirstMode, let telemetrySummary = coordinator.telemetryMonitor.telemetry.compactSummaryLine {
            let telemetryItem = NSMenuItem(title: telemetrySummary, action: nil, keyEquivalent: "")
            telemetryItem.isEnabled = false
            menu.addItem(telemetryItem)
        }

        if coordinator.telemetryMonitor.isOfficialClientRunning {
            let quitOfficialItem = NSMenuItem(
                title: "退出官方 WhisPrompt 并完整接管",
                action: #selector(quitOfficialClient),
                keyEquivalent: ""
            )
            quitOfficialItem.target = self
            menu.addItem(quitOfficialItem)
        }

        if coordinator.hotkeyInterceptor.accessibilityStatus != .granted {
            let grantItem = NSMenuItem(
                title: "前往授予辅助功能权限…",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            grantItem.target = self
            menu.addItem(grantItem)
        }

        menu.addItem(.separator())

        // 2. Open Main Console (980x660 WhisPrompt-parity UI)
        let consoleItem = NSMenuItem(
            title: "打开主控制台…",
            action: #selector(openMainConsole),
            keyEquivalent: ","
        )
        consoleItem.target = self
        menu.addItem(consoleItem)

        let skillsItem = NSMenuItem(
            title: "配置场景技能…",
            action: #selector(openSkillsTab),
            keyEquivalent: ""
        )
        skillsItem.target = self
        menu.addItem(skillsItem)

        let historyItem = NSMenuItem(
            title: "查看历史与词库…",
            action: #selector(openHistoryTab),
            keyEquivalent: ""
        )
        historyItem.target = self
        menu.addItem(historyItem)

        menu.addItem(.separator())

        // 3. Enable toggle
        let toggleItem = NSMenuItem(
            title: config.isEnabled ? "暂停按键拦截" : "启用按键拦截",
            action: #selector(toggleEnabled),
            keyEquivalent: ""
        )
        toggleItem.target = self
        menu.addItem(toggleItem)

        // 4. Microphone submenu
        let activeMicName = coordinator.deviceManager.activeDevice?.name ?? "未检测到输入设备"
        let micMenuItem = NSMenuItem(title: "输入麦克风", action: nil, keyEquivalent: "")
        micMenuItem.toolTip = activeMicName
        let micSubmenu = NSMenu()

        let autoMicItem = NSMenuItem(
            title: "自动优先（WhisPrompt / 系统默认）",
            action: #selector(selectAutoMicrophone),
            keyEquivalent: ""
        )
        autoMicItem.target = self
        autoMicItem.state = (coordinator.selectedMicrophoneUID ?? "").isEmpty ? .on : .off
        micSubmenu.addItem(autoMicItem)
        micSubmenu.addItem(.separator())

        for device in coordinator.deviceManager.inputDevices {
            let badge = device.isWhisPrompt ? " ★" : (device.isDefault ? " (系统默认)" : "")
            let item = NSMenuItem(
                title: "\(device.name)\(badge)",
                action: #selector(selectSpecificMicrophone(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = device.uid
            item.state = coordinator.deviceManager.activeDevice?.uid == device.uid ? .on : .off
            micSubmenu.addItem(item)
        }
        micMenuItem.submenu = micSubmenu
        menu.addItem(micMenuItem)

        // 5. ASR Engine submenu
        let asrMenuItem = NSMenuItem(
            title: "识别引擎：\(config.engineLabel)",
            action: nil,
            keyEquivalent: ""
        )
        let asrSubmenu = NSMenu()
        for provider in ASRProviderType.allCases {
            let item = NSMenuItem(
                title: provider.displayName,
                action: #selector(selectASRProvider(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = provider.rawValue
            item.state = (config.asrProvider == provider) ? .on : .off
            asrSubmenu.addItem(item)
        }
        asrMenuItem.submenu = asrSubmenu
        menu.addItem(asrMenuItem)

        menu.addItem(.separator())

        // 6. Quit
        let quitItem = NSMenuItem(
            title: "退出 OpenScepter",
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    @objc private func openMainConsole() {
        coordinator?.showMainConsole(tab: .home)
    }

    @objc private func openSkillsTab() {
        coordinator?.showMainConsole(tab: .skills)
    }

    @objc private func openHistoryTab() {
        coordinator?.showMainConsole(tab: .history)
    }

    @objc private func toggleEnabled() {
        coordinator?.toggleEnabled()
    }

    @objc private func selectAutoMicrophone() {
        coordinator?.selectMicrophone(uid: nil)
    }

    @objc private func selectSpecificMicrophone(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        coordinator?.selectMicrophone(uid: uid)
    }

    @objc private func selectASRProvider(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let provider = ASRProviderType(rawValue: raw) else { return }
        coordinator?.selectASRProvider(provider)
    }

    @objc private func openAccessibilitySettings() {
        coordinator?.requestAndOpenAccessibilitySettings()
    }

    @objc private func quitOfficialClient() {
        coordinator?.telemetryMonitor.quitOfficialClient()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
