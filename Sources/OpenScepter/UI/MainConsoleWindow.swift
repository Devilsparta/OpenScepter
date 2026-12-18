import Cocoa
import OpenScepterCore
import SwiftUI

public enum ConsoleNavItem: String, CaseIterable, Identifiable {
    case home = "首页"
    case keyBinding = "按键绑定"
    case voiceEngine = "语音引擎"
    case mouthpiece = "智能嘴替"
    case skills = "场景技能"
    case history = "历史与词库"

    public var id: String { rawValue }

    /// Crisp linear SF Symbols matching the industrial monochrome / black-capsule nav aesthetic.
    public var iconName: String {
        switch self {
        case .home: return "house"
        case .keyBinding: return "command"
        case .voiceEngine: return "waveform"
        case .mouthpiece: return "sparkles"
        case .skills: return "square.grid.2x2"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

@MainActor
public final class MainConsoleWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private weak var coordinator: AppCoordinator?
    private let navState = ConsoleNavigationState()

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    public func show(tab: ConsoleNavItem? = nil) {
        guard let coordinator else { return }
        if let tab {
            navState.selectedItem = tab
        }

        NSApp.setActivationPolicy(.regular)
        coordinator.setMainConsoleVisible(true)

        if let existing = window {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let rootView = MainConsoleRootView(coordinator: coordinator, navState: navState)
            .preferredColorScheme(.light)
        let hosting = NSHostingController(rootView: rootView)

        let win = NSWindow(contentViewController: hosting)
        win.title = "OpenScepter"
        win.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.isMovableByWindowBackground = true
        win.backgroundColor = OSTheme.windowNSColor
        win.appearance = NSAppearance(named: .aqua)
        win.setContentSize(NSSize(width: 1020, height: 676))
        win.minSize = NSSize(width: 900, height: 590)
        win.center()
        win.isReleasedWhenClosed = false
        win.delegate = self

        self.window = win
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func windowDidMiniaturize(_ notification: Notification) {
        coordinator?.micPreview.stop()
    }

    public func windowWillClose(_ notification: Notification) {
        coordinator?.hotkeyInterceptor.cancelKeyRecording()
        coordinator?.saveConfiguration()
        coordinator?.setMainConsoleVisible(false)
        NSApp.setActivationPolicy(.accessory)
    }
}

@MainActor
final class ConsoleNavigationState: ObservableObject {
    @Published var selectedItem: ConsoleNavItem = .home
}

struct MainConsoleRootView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var navState: ConsoleNavigationState
    @ObservedObject var deviceManager: AudioDeviceManager
    @ObservedObject var hotkeyInterceptor: HotkeyInterceptor
    @ObservedObject var telemetryMonitor: DeviceTelemetryMonitor
    @ObservedObject var vocabMemoryStore: VocabularyMemoryStore

    @State private var hoveredNav: ConsoleNavItem?
    @State private var showRobotStatusPopover = false
    @State private var dotBreathing = false

    init(coordinator: AppCoordinator, navState: ConsoleNavigationState) {
        self.coordinator = coordinator
        self.navState = navState
        self.deviceManager = coordinator.deviceManager
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.telemetryMonitor = coordinator.telemetryMonitor
        self.vocabMemoryStore = coordinator.vocabMemoryStore
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left Independent Floating Pure-White Rounded-Capsule Sidebar (184pt wide, 12pt margins)
            floatingWhiteSidebar
                .frame(width: 184)
                .padding(.leading, 12)
                .padding(.top, 12)
                .padding(.bottom, 12)

            // Right Borderless Open #F4F5F7 Canvas
            ZStack {
                OSTheme.windowBg

                Group {
                    switch navState.selectedItem {
                    case .home:
                        HomePageView(coordinator: coordinator)
                    case .keyBinding:
                        KeyBindingPageView(coordinator: coordinator)
                    case .voiceEngine:
                        VoiceEnginePageView(coordinator: coordinator)
                    case .mouthpiece:
                        MouthpiecePageView(coordinator: coordinator)
                    case .skills:
                        SkillsPageView(coordinator: coordinator)
                    case .history:
                        HistoryAndVocabPageView(coordinator: coordinator)
                    }
                }
                .id(navState.selectedItem)
                .transition(.opacity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeOut(duration: 0.16), value: navState.selectedItem)
        }
        .background(OSTheme.windowBg)
        .ignoresSafeArea(.all, edges: .top)
        .preferredColorScheme(.light)
        .onChange(of: navState.selectedItem) { _, _ in coordinator.micPreview.stop() }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                dotBreathing = true
            }
        }
    }

    // MARK: - Floating White Capsule Sidebar (184pt, cornerRadius 26pt)

    private var floatingWhiteSidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Safe top clearance for macOS traffic lights inside the floating card
            Spacer().frame(height: 36)

            // Geek Industrial Wordmark Logo: /OpenScepter_
            HStack(spacing: 0) {
                Text("/")
                    .foregroundStyle(OSTheme.brandOrange)
                Text("OpenScepter")
                    .foregroundStyle(OSTheme.inkPrimary)
                Text("_")
                    .foregroundStyle(OSTheme.brandOrange)
            }
            .font(.system(size: 16, weight: .bold, design: .monospaced))
            .tracking(-0.4)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, 16)
            .padding(.bottom, 22)

            // 5 Navigation Pills (Active: pure charcoal #1A1A1D capsule, height 40pt, radius 20pt)
            VStack(spacing: 5) {
                ForEach(ConsoleNavItem.allCases) { item in
                    sidebarPillButton(item)
                }
            }
            .padding(.horizontal, 12)

            Spacer()

            // Minimalist Bottom Status Bar
            HStack(spacing: 8) {
                // Bottom-left: 28x28 orange pixel robot + 7pt live status dot -> Popover
                Button {
                    showRobotStatusPopover.toggle()
                } label: {
                    ZStack(alignment: .topTrailing) {
                        PixelRobotMascotView(style: .sidebar, animated: true)
                            .scaleEffect(0.92)
                            .frame(width: 28, height: 28)

                        let allGreen = isHardwareAndPermissionsHealthy
                        Circle()
                            .fill(allGreen ? OSTheme.statusGreenText : OSTheme.brandOrange)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.2))
                            .scaleEffect(!allGreen && dotBreathing ? 1.2 : 1.0)
                            .offset(x: 2, y: -2)
                    }
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("查看实时电量、固件版本与权限状态")
                .popover(isPresented: $showRobotStatusPopover, arrowEdge: .trailing) {
                    sidebarRobotPopover
                }

                Spacer()

                // Bottom-right: two 28x28 circular fine-line utility buttons (? and gearshape)
                sidebarCircleIconButton(systemName: "questionmark", help: "首页演练沙盒与指南") {
                    navState.selectedItem = .home
                }

                sidebarCircleIconButton(systemName: "gearshape", help: "语音引擎与服务设置") {
                    navState.selectedItem = .voiceEngine
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(Color.white)
        )
        .shadow(color: Color.black.opacity(0.045), radius: 14, y: 3)
    }

    private func sidebarPillButton(_ item: ConsoleNavItem) -> some View {
        let isSelected = navState.selectedItem == item
        let isHovered = hoveredNav == item

        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                navState.selectedItem = item
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.iconName)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.white : OSTheme.inkNavInactive)
                    .frame(width: 18)

                Text(item.rawValue)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.white : OSTheme.inkNavInactive)

                Spacer()

                if item == .history && !vocabMemoryStore.pendingCandidates.isEmpty {
                    let count = vocabMemoryStore.pendingCandidates.count
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(OSTheme.brandOrange, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(
                        isSelected
                            ? OSTheme.sidebarActivePill
                            : (isHovered ? OSTheme.windowBg : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredNav = inside ? item : (hoveredNav == item ? nil : hoveredNav)
        }
    }

    private func sidebarCircleIconButton(systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
                .frame(width: 28, height: 28)
                .background(Color.white, in: Circle())
                .overlay(Circle().strokeBorder(Color(hex: 0xE2E4E9), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private var isHardwareAndPermissionsHealthy: Bool {
        if coordinator.isKeyboardFirstMode {
            return coordinator.isMicrophoneAuthorized && coordinator.isAccessibilityAuthorized
        }
        let inputOK = coordinator.isInputMonitoringAuthorized
            && !telemetryMonitor.isHIDPermissionDenied
            && !telemetryMonitor.hidOpenNeedsRestart
        let hwOnline = coordinator.isWhisPromptHardwareConnected
        return coordinator.isMicrophoneAuthorized
            && coordinator.isAccessibilityAuthorized
            && inputOK
            && hwOnline
    }

    // MARK: - Robot Quick Status Popover

    private var sidebarRobotPopover: some View {
        let snap = telemetryMonitor.telemetry
        let standalone = coordinator.isKeyboardFirstMode
        let inputReady = coordinator.isInputMonitoringAuthorized
            && !telemetryMonitor.isHIDPermissionDenied
            && !telemetryMonitor.hidOpenNeedsRestart

        return VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                PixelRobotMascotView(style: .sidebar, animated: false)
                VStack(alignment: .leading, spacing: 1) {
                    Text(standalone ? "OpenScepter 纯键盘模式" : "OpenScepter 硬件与权限")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(OSTheme.inkPrimary)
                    Text(
                        standalone
                            ? "麦克风：\(deviceManager.activeDevice?.name ?? "系统默认") · 触发键 \(coordinator.triggerLabel)"
                            : (snap.compactSummaryLine ?? (deviceManager.activeDevice?.name ?? "等待 WhisPrompt 接收器"))
                    )
                        .font(.system(size: 11))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .lineLimit(1)
                }
            }

            Divider().overlay(OSTheme.cardBorder)

            VStack(alignment: .leading, spacing: 7) {
                popoverPermRow(title: "麦克风采集", ok: coordinator.isMicrophoneAuthorized) {
                    coordinator.requestMicrophoneAuthorization()
                }
                popoverPermRow(title: "辅助功能上屏", ok: coordinator.isAccessibilityAuthorized) {
                    coordinator.requestAndOpenAccessibilitySettings()
                }
                if standalone {
                    popoverPermRow(
                        title: "输入监控（仅 USB 硬件需开启）",
                        ok: true,
                        readyLabel: "免硬件无需"
                    ) {}
                } else {
                    popoverPermRow(
                        title: telemetryMonitor.hidOpenNeedsRestart ? "输入监控（需重启生效）" : "输入监控（按键与电量）",
                        ok: inputReady,
                        actionLabel: telemetryMonitor.hidOpenNeedsRestart ? "重启" : "授权"
                    ) {
                        if telemetryMonitor.hidOpenNeedsRestart {
                            coordinator.relaunchApp()
                        } else {
                            coordinator.requestInputMonitoringAuthorization()
                        }
                    }
                }
            }

            Divider().overlay(OSTheme.cardBorder)

            HStack {
                Button("前往首页查看详情") {
                    showRobotStatusPopover = false
                    navState.selectedItem = .home
                }
                .buttonStyle(CoralPillButtonStyle())
                Spacer()
                Button("刷新") {
                    coordinator.refreshAllPermissionStates(autoRecover: true)
                    telemetryMonitor.refreshAll()
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(OSTheme.inkSecondary)
            }
        }
        .padding(14)
        .frame(width: 264)
        .background(Color.white)
        .preferredColorScheme(.light)
    }

    private func popoverPermRow(
        title: String,
        ok: Bool,
        actionLabel: String = "授权",
        readyLabel: String = "已就绪",
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(ok ? OSTheme.statusGreenText : OSTheme.brandOrange)
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OSTheme.inkPrimary)
            Spacer()
            if ok {
                Text(readyLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(OSTheme.statusGreenText)
            } else {
                Button(actionLabel, action: action)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(OSTheme.brandOrange)
            }
        }
    }
}
