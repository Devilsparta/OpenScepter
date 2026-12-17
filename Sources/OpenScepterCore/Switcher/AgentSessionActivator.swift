import ApplicationServices
import Cocoa
import Foundation

public enum SessionActivationResult: Equatable, Sendable {
    case activatedViaAXSidebar
    case activatedViaCommandKFallback
    case activatedViaDeepLink
    case activatedWindow
    case appNotFound
}

/// Activates AI Agent sessions (including zero-deeplink native dual-path Antigravity switching)
/// and desktop application windows via macOS Accessibility & NSWorkspace.
public final class AgentSessionActivator {
    public static let antigravityBundleID = "com.google.antigravity"
    public static let codexBundleIDs = ["com.openai.codex", "com.openai.chat"]
    public static let cursorBundleID = "com.todesktop.230313mzl4w4u92"
    private static let terminalAndIDEBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "com.google.antigravity"
    ]

    private let focusBridge: FocusTextBridge

    public init(focusBridge: FocusTextBridge) {
        self.focusBridge = focusBridge
    }

    // MARK: - Pure Title Matching Helper (Testable)

    /// Matches a sidebar Accessibility label against the target session title,
    /// supporting exact matches and ellipsis-truncated prefixes (`>= 10` characters).
    public static func matchesSidebarTitle(candidate: String, target: String) -> Bool {
        let lhs = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhs = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !lhs.isEmpty, !rhs.isEmpty else { return false }
        if lhs == rhs { return true }

        // Strip trailing ellipsis ("…" or "...") from truncated sidebar rows
        var stripped = lhs
        if stripped.hasSuffix("...") {
            stripped = String(stripped.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if stripped.hasSuffix("…") {
            stripped = String(stripped.dropLast(1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if stripped.count >= 10 && rhs.hasPrefix(stripped) {
            return true
        }
        if rhs.count >= 10 && lhs.hasPrefix(rhs) {
            return true
        }
        return false
    }

    // MARK: - Activate AI Agent Session

    @MainActor
    @discardableResult
    public func activate(session: AgentSessionItem) async -> SessionActivationResult {
        switch session.platform {
        case .antigravity:
            return await activateAntigravitySession(session)
        case .codex:
            return await activateCodexSession(session)
        case .claudeCode:
            return activateClaudeCodeSession(session)
        case .cursor:
            return activateCursorSession(session)
        }
    }

    // MARK: - Antigravity Dual-Path Native Switching (Channel A: AX Sidebar Click | Channel B: ⌘K Fallback)

    @MainActor
    private func activateAntigravitySession(_ session: AgentSessionItem) async -> SessionActivationResult {
        let runningApp = NSWorkspace.shared.runningApplications.first {
            $0.bundleIdentifier == Self.antigravityBundleID
        }
        guard let app = runningApp else {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.antigravityBundleID) {
                _ = try? await NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            }
            return .appNotFound
        }

        let wasFrontmost = (NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier)
        app.activate()
        _ = focusBridge.prewarmAccessibility(for: app.processIdentifier)
        raiseMainWindow(for: app.processIdentifier, preferredTitle: nil)

        if !wasFrontmost {
            try? await Task.sleep(nanoseconds: 45_000_000)
        }

        // Channel A (< 40ms zero-keystroke direct AX sidebar press + ⌘L focus composer)
        if AXIsProcessTrusted(),
           clickSidebarItemByTitle(pid: app.processIdentifier, targetTitle: session.title) {
            try? await Task.sleep(nanoseconds: 60_000_000)
            _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyL, flags: .maskCommand)
            return .activatedViaAXSidebar
        }

        // Channel B (⌘K quick-open search fallback for older sessions outside visible sidebar viewport)
        guard AXIsProcessTrusted() else {
            return .activatedWindow
        }

        _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyK, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 95_000_000)

        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pasteboard)
        pasteboard.clearContents()
        pasteboard.setString(session.title, forType: .string)

        _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyV, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 95_000_000)

        _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.returnKey, flags: [])
        try? await Task.sleep(nanoseconds: 110_000_000)

        _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyL, flags: .maskCommand)
        try? await Task.sleep(nanoseconds: 250_000_000)
        snapshot.restore(to: pasteboard)
        return .activatedViaCommandKFallback
    }

    // MARK: - Codex Switching (`codex://threads/<id>` + AX Sidebar Backup)

    @MainActor
    private func activateCodexSession(_ session: AgentSessionItem) async -> SessionActivationResult {
        if let url = URL(string: "codex://threads/\(session.sessionId)"),
           NSWorkspace.shared.urlForApplication(toOpen: url) != nil {
            NSWorkspace.shared.open(url)
            if let codexApp = NSWorkspace.shared.runningApplications.first(where: {
                Self.codexBundleIDs.contains($0.bundleIdentifier ?? "")
            }) {
                codexApp.activate()
                _ = focusBridge.prewarmAccessibility(for: codexApp.processIdentifier)
                try? await Task.sleep(nanoseconds: 80_000_000)
                _ = clickSidebarItemByTitle(pid: codexApp.processIdentifier, targetTitle: session.title)
            }
            return .activatedViaDeepLink
        }

        if let codexApp = NSWorkspace.shared.runningApplications.first(where: {
            Self.codexBundleIDs.contains($0.bundleIdentifier ?? "")
        }) {
            codexApp.activate()
            _ = focusBridge.prewarmAccessibility(for: codexApp.processIdentifier)
            raiseMainWindow(for: codexApp.processIdentifier, preferredTitle: nil)
            try? await Task.sleep(nanoseconds: 50_000_000)
            if clickSidebarItemByTitle(pid: codexApp.processIdentifier, targetTitle: session.title) {
                return .activatedViaAXSidebar
            }
            return .activatedWindow
        }

        return .appNotFound
    }

    // MARK: - Claude Code & Cursor & Desktop Window Switching

    @MainActor
    private func activateClaudeCodeSession(_ session: AgentSessionItem) -> SessionActivationResult {
        let windows = AgentSessionDiscovery.discoverDesktopWindows()
        let workspaceNeedle = session.workspaceName.lowercased()

        // Prefer a terminal/IDE window whose title contains the workspace name or "claude"
        if let matched = windows.first(where: { win in
            let isTerm = Self.terminalAndIDEBundleIDs.contains(win.bundleIdentifier)
            let titleLower = win.windowTitle.lowercased()
            let hitsWorkspace = !workspaceNeedle.isEmpty && titleLower.contains(workspaceNeedle)
            return isTerm && (hitsWorkspace || titleLower.contains("claude"))
        }) {
            return activate(window: matched)
        }

        if let anyTerm = NSWorkspace.shared.runningApplications.first(where: {
            Self.terminalAndIDEBundleIDs.contains($0.bundleIdentifier ?? "")
        }) {
            anyTerm.activate()
            raiseMainWindow(for: anyTerm.processIdentifier, preferredTitle: session.workspaceName)
            return .activatedWindow
        }

        return .appNotFound
    }

    @MainActor
    private func activateCursorSession(_ session: AgentSessionItem) -> SessionActivationResult {
        let targetApp: NSRunningApplication?
        if let pid = session.windowPID {
            targetApp = NSRunningApplication(processIdentifier: pid)
        } else {
            targetApp = NSWorkspace.shared.runningApplications.first {
                $0.bundleIdentifier == Self.cursorBundleID
            }
        }
        guard let app = targetApp else { return .appNotFound }
        app.activate()
        raiseMainWindow(for: app.processIdentifier, preferredTitle: session.title)
        return .activatedWindow
    }

    @MainActor
    @discardableResult
    public func activate(window: DesktopWindowItem) -> SessionActivationResult {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else {
            return .appNotFound
        }
        app.activate()
        raiseMainWindow(for: window.pid, preferredTitle: window.windowTitle)
        return .activatedWindow
    }

    // MARK: - Bounded Accessibility Tree Traversal & Window Raise

    private func clickSidebarItemByTitle(
        pid: pid_t,
        targetTitle: String,
        maxDepth: Int = 15,
        maxNodes: Int = 1500
    ) -> Bool {
        let appElement = AXUIElementCreateApplication(pid)

        var queue: [(element: AXUIElement, depth: Int)] = [(appElement, 0)]
        var head = 0
        var visitedCount = 0

        while head < queue.count && visitedCount < maxNodes {
            let (node, depth) = queue[head]
            head += 1
            visitedCount += 1

            if depth > 0 && elementMatchesTitle(node, targetTitle: targetTitle) {
                if performPressOnSelfOrAncestor(node, maxUpwardSteps: 4) {
                    return true
                }
            }

            guard depth < maxDepth else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement] {
                for child in children {
                    if queue.count >= maxNodes * 2 { break }
                    queue.append((child, depth + 1))
                }
            }
        }

        return false
    }

    private func elementMatchesTitle(_ element: AXUIElement, targetTitle: String) -> Bool {
        let attrs: [String] = [
            kAXTitleAttribute as String,
            kAXDescriptionAttribute as String,
            kAXValueAttribute as String
        ]
        for attr in attrs {
            var ref: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &ref) == .success,
               let text = ref as? String,
               Self.matchesSidebarTitle(candidate: text, target: targetTitle) {
                return true
            }
        }
        return false
    }

    private func performPressOnSelfOrAncestor(_ start: AXUIElement, maxUpwardSteps: Int) -> Bool {
        var current: AXUIElement? = start
        for _ in 0...maxUpwardSteps {
            guard let node = current else { break }
            var actionsRef: CFArray?
            if AXUIElementCopyActionNames(node, &actionsRef) == .success,
               let actions = actionsRef as? [String],
               actions.contains(kAXPressAction as String) {
                if AXUIElementPerformAction(node, kAXPressAction as CFString) == .success {
                    return true
                }
            }
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXParentAttribute as CFString, &parentRef) == .success,
               let parent = parentRef {
                // swiftlint:disable:next force_cast
                current = (parent as! AXUIElement)
            } else {
                break
            }
        }
        return false
    }

    private func raiseMainWindow(for pid: pid_t, preferredTitle: String?) {
        guard AXIsProcessTrusted() else { return }
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement],
              !axWindows.isEmpty else {
            return
        }

        var chosen: AXUIElement?
        if let needle = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !needle.isEmpty {
            chosen = axWindows.first { win in
                var titleRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                      let title = titleRef as? String else {
                    return false
                }
                return title == needle || title.localizedCaseInsensitiveContains(needle)
            }
        }

        let targetWindow = chosen ?? axWindows[0]
        _ = AXUIElementSetAttributeValue(targetWindow, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(targetWindow, kAXRaiseAction as CFString)
    }
}
