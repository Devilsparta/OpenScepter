import Cocoa
import OpenScepterCore
import SwiftUI

public enum ConsoleNavItem: String, CaseIterable, Identifiable {
    case home = "首页"
    case keyBinding = "按键绑定"
    case voiceEngine = "语音引擎"
    case mouthpiece = "智能嘴替"
    case history = "历史与词库"

    public var id: String { rawValue }

    public var iconName: String {
        switch self {
        case .home: return "house.fill"
        case .keyBinding: return "command.circle.fill"
        case .voiceEngine: return "waveform"
        case .mouthpiece: return "sparkles"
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

        // Switch to .regular while console window is visible so macOS Dock & app switcher find it easily
        // (even on MacBook notch screens where menu bar icons may hide behind the notch).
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
        win.setContentSize(NSSize(width: 980, height: 660))
        win.minSize = NSSize(width: 880, height: 580)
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

    init(coordinator: AppCoordinator, navState: ConsoleNavigationState) {
        self.coordinator = coordinator
        self.navState = navState
        self.deviceManager = coordinator.deviceManager
        self.hotkeyInterceptor = coordinator.hotkeyInterceptor
        self.telemetryMonitor = coordinator.telemetryMonitor
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 210)

            // Right White Porcelain Canvas
            ZStack {
                RoundedRectangle(cornerRadius: OSTheme.canvasCornerRadius, style: .continuous)
                    .fill(OSTheme.canvasBg)
                    .shadow(color: Color.black.opacity(0.045), radius: 20, y: 4)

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
                    case .history:
                        HistoryAndVocabPageView(coordinator: coordinator)
                    }
                }
                .id(navState.selectedItem)
                .transition(.opacity.combined(with: .offset(y: 4)))
                .clipShape(RoundedRectangle(cornerRadius: OSTheme.canvasCornerRadius, style: .continuous))
            }
            .padding(.top, 14)
            .padding(.trailing, 14)
            .padding(.bottom, 14)
            .animation(.easeOut(duration: 0.18), value: navState.selectedItem)
        }
        .background(OSTheme.windowBg)
        .ignoresSafeArea(.all, edges: .top)
        .preferredColorScheme(.light)
    }

    // MARK: - Left Sidebar (210pt)

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Safe clearance for macOS traffic lights
            Spacer().frame(height: 44)

            // Brand Header
            HStack(spacing: 10) {
                PixelRobotMascotView(style: .sidebar, animated: true)
                Text("OpenScepter")
                    .font(.system(size: 16.5, weight: .bold))
                    .foregroundStyle(OSTheme.inkPrimary)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 22)

            // 5 Navigation Items
            VStack(spacing: 6) {
                ForEach(ConsoleNavItem.allCases) { item in
                    sidebarButton(item)
                }
            }
            .padding(.horizontal, 14)

            Spacer()

            // Bottom Pinned Compact Hardware & Permission Status Card
            sidebarStatusCard
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
    }

    private func sidebarButton(_ item: ConsoleNavItem) -> some View {
        let isSelected = navState.selectedItem == item
        return Button {
            withAnimation(.easeOut(duration: 0.16)) {
                navState.selectedItem = item
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.iconName)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? OSTheme.brandOrange : OSTheme.inkSecondary)
                    .frame(width: 20)
                Text(item.rawValue)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? OSTheme.inkPrimary : OSTheme.inkSecondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                Capsule(style: .continuous)
                    .fill(isSelected ? Color.white : Color.clear)
                    .shadow(
                        color: isSelected ? Color.black.opacity(0.055) : Color.clear,
                        radius: 8,
                        y: 2
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var sidebarStatusCard: some View {
        let isWhisPromptOnline = deviceManager.activeDevice?.isWhisPrompt == true
        let micName = deviceManager.activeDevice?.name ?? "无输入设备"
        let axGranted = coordinator.isAccessibilityAuthorized
        let inputReady = coordinator.isInputMonitoringAuthorized && !telemetryMonitor.isHIDPermissionDenied && !telemetryMonitor.hidOpenNeedsRestart

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isWhisPromptOnline ? OSTheme.statusGreenText : OSTheme.brandOrange)
                    .frame(width: 7, height: 7)
                Text(isWhisPromptOnline ? "WhisPrompt Mic 在线" : "等待 WhisPrompt")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(isWhisPromptOnline ? OSTheme.statusGreenText : OSTheme.inkPrimary)
                    .lineLimit(1)
            }

            Text(micName)
                .font(.system(size: 10.5))
                .foregroundStyle(OSTheme.inkSecondary)
                .lineLimit(1)

            if let summary = telemetryMonitor.telemetry.compactSummaryLine {
                Text(summary)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Divider().overlay(OSTheme.cardBorder)

            HStack(spacing: 5) {
                Image(systemName: axGranted ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(axGranted ? OSTheme.statusGreenText : OSTheme.brandOrange)
                Text(axGranted ? "辅助功能就绪" : "待授辅助功能")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(axGranted ? OSTheme.inkSecondary : OSTheme.brandOrangeDeep)
                Spacer()
                if !axGranted {
                    Button("授权") {
                        coordinator.requestAndOpenAccessibilitySettings()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(OSTheme.brandOrange)
                }
            }

            HStack(spacing: 5) {
                Image(systemName: inputReady ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(inputReady ? OSTheme.statusGreenText : OSTheme.brandOrange)
                Text(
                    inputReady
                        ? "输入监控就绪"
                        : (telemetryMonitor.hidOpenNeedsRestart ? "重启生效监控" : "待授输入监控")
                )
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(inputReady ? OSTheme.inkSecondary : OSTheme.brandOrangeDeep)
                .lineLimit(1)
                Spacer()
                if !inputReady {
                    Button(telemetryMonitor.hidOpenNeedsRestart ? "重启" : "授权") {
                        if telemetryMonitor.hidOpenNeedsRestart {
                            coordinator.relaunchApp()
                        } else {
                            coordinator.requestInputMonitoringAuthorization()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(OSTheme.brandOrange)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white.opacity(0.92))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.03), radius: 8, y: 2)
    }
}
