import AppKit
import OpenScepterCore
import SwiftUI

struct HookStatusButton: View {
    @ObservedObject var coordinator: AppCoordinator

    var body: some View {
        let count = coordinator.installedHooks.count
        HStack(spacing: 6) {
            Button {
                if count == 0 && !NSEvent.modifierFlags.contains(.option) {
                    coordinator.configureHooks(true)
                } else { coordinator.showHookWindow() }
            } label: {
                Text(count > 0 ? "● Hook 滚轮直批已开启（已接入 \(count) 个 Agent）" : "⚡ 一键开启 Hook 滚轮直批")
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .foregroundStyle(count > 0 ? OSTheme.statusGreenText : OSTheme.brandOrangeDeep)
                    .background(count > 0 ? OSTheme.statusGreenText.opacity(0.08) : OSTheme.brandOrangeSoftBg, in: Capsule())
            }
            Button { coordinator.showHookWindow() } label: {
                Image(systemName: "gearshape").frame(width: 26, height: 26)
            }
            .help("Hook 滚轮直批管理")
        }
        .buttonStyle(.plain).font(.system(size: 12, weight: .semibold))
    }
}

private final class HookPanel: NSPanel {
    override func close() {
        if NSApp.modalWindow === self { NSApp.stopModal() }
        super.close()
        contentView = nil
    }
}

struct HookSettingsView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var store: ConfigStore
    let guide: Bool
    let close: () -> Void

    @MainActor static func window(coordinator: AppCoordinator, guide: Bool) -> NSWindow {
        let window = HookPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                             backing: .buffered, defer: false)
        window.isFloatingPanel = false
        window.level = .normal
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.appearance = NSAppearance(named: .aqua)
        let root = Self(coordinator: coordinator, store: coordinator.configStore, guide: guide,
                        close: { [weak window] in window?.close() })
        let host = NSHostingView(rootView: root)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        window.center()
        return window
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: guide ? "sparkles" : "dial.medium")
                    .font(.system(size: 22, weight: .medium))
                    .foregroundStyle(OSTheme.brandOrangeDeep)
                    .frame(width: 42, height: 42).background(OSTheme.brandOrangeSoftBg, in: Circle())
                Text(guide ? "权杖滚轮免切窗审批 & 完成震动已就绪" : "Hook 滚轮直批管理")
                    .font(.system(size: 19, weight: .bold))
            }
            if guide { introduction } else { management }
        }
        .font(.system(size: 13)).foregroundStyle(OSTheme.inkPrimary)
        .tint(OSTheme.statusGreenText)
        .padding(28).padding(.top, 12).frame(width: 496)
        .background(Color.white)
    }

    private var introduction: some View {
        Group {
            point("bell.badge", "后台任务完成或等待输入时，权杖会轻震。待输入提醒常驻右下角，按下滚轮即可切回会话。")
            point("checkmark.circle", "开启 Hook 后，Claude Code、Codex、Antigravity、Cursor 请求权限时，拨滚轮选「允许 / 拒绝」，按下滚轮确认，无需切换窗口。")
            point("arrow.uturn.backward", "退出 OpenScepter 时自动直通。仅在开启后写入已检测到的 Agent 配置，可随时一键还原。")
            Button("⚡ 一键开启 Hook 滚轮直批（推荐）") {
                close()
                coordinator.configureHooks(true)
            }.buttonStyle(CoralPillButtonStyle()).frame(maxWidth: .infinity)
            Button("暂不开启（仅用无配置提醒）", action: close)
                .buttonStyle(.plain).foregroundStyle(OSTheme.inkSecondary).frame(maxWidth: .infinity)
        }
    }

    private func point(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(OSTheme.statusGreenText).frame(width: 20)
            Text(text).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var management: some View {
        Group {
            VStack(spacing: 12) {
                ForEach(AgentPlatform.allCases) { agent in
                    Toggle(isOn: Binding(get: { coordinator.installedHooks.contains(agent) },
                                         set: { coordinator.configureHooks($0, agent: agent) })) {
                        Text(agent.displayName).frame(maxWidth: .infinity, alignment: .leading)
                    }.toggleStyle(.switch).controlSize(.small)
                }
                Divider()
                Picker("Antigravity", selection: Binding(get: { store.config.antigravityHookGateMode },
                    set: { mode in store.update { $0.antigravityHookGateMode = mode } })) {
                    Text("仅高危命令弹审批").tag(AntigravityHookGateMode.highRiskOnly)
                    Text("全部命令").tag(AntigravityHookGateMode.allCommands)
                }.pickerStyle(.segmented)
            }.padding(16).background(OSTheme.windowBg, in: RoundedRectangle(cornerRadius: 16))
            Text(coordinator.hookError ?? "配置后请在对应 Agent 中确认信任或重启会话。命令预览可能被截断，不确定时请切回会话核对。")
                .font(.caption).foregroundStyle(coordinator.hookError == nil ? OSTheme.inkSecondary : .red)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("测试待审批弹窗") { coordinator.previewCompletionToast(kind: .directApproval) }
                Button("测试权杖震动") { coordinator.telemetryMonitor.triggerHapticCue(.test) }
                    .disabled(!store.config.completionPopupHapticEnabled)
            }
            HStack {
                Button("一键关闭并还原配置") { coordinator.configureHooks(false) }
                    .foregroundStyle(.red).buttonStyle(.plain)
                Spacer()
                Button("完成", action: close).buttonStyle(CoralPillButtonStyle())
            }
        }
    }
}
