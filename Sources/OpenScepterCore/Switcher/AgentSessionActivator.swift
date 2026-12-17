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
    /// supporting exact matches and ellipsis-truncated prefixes (`>= 8` characters).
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

        if stripped.count >= 8 && rhs.hasPrefix(stripped) {
            return true
        }
        if rhs.count >= 8 && lhs.hasPrefix(rhs) {
            return true
        }
        return false
    }

    // MARK: - macOS 14+ Force Foreground Activation (Non-Activating Panel Safe)

    /// Cooperative `app.activate()` is silently ignored on macOS 14+ when invoked from a
    /// `.nonactivatingPanel` LSUIElement process. Yield activation explicitly, activate with
    /// `.activateAllWindows` + `.activateIgnoringOtherApps`, and assert `kAXFrontmostAttribute`.
    @MainActor
    public func forceActivateApplication(_ app: NSRunningApplication) {
        NSApp.yieldActivation(to: app)
        app.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        if AXIsProcessTrusted() {
            let appElement = AXUIElementCreateApplication(app.processIdentifier)
            _ = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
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

    // MARK: - Antigravity Multi-Window Direct Jump + Spatial-Pruned Left-Sidebar AX Click (< 15ms)

    @MainActor
    private func activateAntigravitySession(_ session: AgentSessionItem) async -> SessionActivationResult {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && $0.bundleIdentifier == Self.antigravityBundleID
        }) else {
            return .appNotFound
        }

        let wasFrontmost = (NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier)
        forceActivateApplication(app)
        _ = focusBridge.prewarmAccessibility(for: app.processIdentifier)

        // Step 1: Check all AXWindows of Antigravity.app — if any window title directly contains
        // `session.title` (supports multi-window & fullscreen Spaces), jump directly to it and send ⌘L.
        if AXIsProcessTrusted(),
           let directWindow = findAXWindow(for: app.processIdentifier, matchingTitle: session.title) {
            focusAXWindow(directWindow)
            if !wasFrontmost {
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            _ = focusBridge.postKeyPress(keyCode: KeyCodeNames.keyL, flags: .maskCommand)
            return .activatedViaAXSidebar
        }

        // Otherwise raise main window (preferring workspace window if workspaceName is known)
        let targetWindow = raiseMainWindow(
            for: app.processIdentifier,
            preferredWindowID: nil,
            preferredTitle: session.workspaceName.isEmpty ? nil : session.workspaceName
        )

        if !wasFrontmost {
            try? await Task.sleep(nanoseconds: 45_000_000)
        }

        // Step 2: Spatial-pruned left-sidebar deep search (maxDepth = 28, maxNodes = 6000;
        // prunes right-side main editor / conversation stream subtrees where width > 100 && x > winX + 440).
        if AXIsProcessTrusted(),
           clickSidebarItemByTitle(
               pid: app.processIdentifier,
               rootWindow: targetWindow,
               targetTitle: session.title,
               maxDepth: 28,
               maxNodes: 6000,
               pruneRightOfOffsetX: 440
           ) {
            try? await Task.sleep(nanoseconds: 55_000_000)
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

    // MARK: - Codex Switching (Terminal/IDE Window First; NEVER Cold-Launch ChatGPT.app / WhisPrompt.app)

    @MainActor
    private func activateCodexSession(_ session: AgentSessionItem) async -> SessionActivationResult {
        // 1. Prefer an already-open Terminal / IDE window whose title matches workspaceName or "codex".
        let windows = AgentSessionDiscovery.discoverDesktopWindows()
        let workspaceNeedle = session.workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let terminalWindows = windows.filter { Self.terminalAndIDEBundleIDs.contains($0.bundleIdentifier) }
        if !workspaceNeedle.isEmpty {
            if let exactBoth = terminalWindows.first(where: {
                let t = $0.windowTitle.lowercased()
                return t.contains(workspaceNeedle) && t.contains("codex")
            }) {
                return activate(window: exactBoth)
            }
            if let matchedWS = terminalWindows.first(where: {
                $0.windowTitle.lowercased().contains(workspaceNeedle)
            }) {
                return activate(window: matchedWS)
            }
        }
        if let matchedCodexTerm = terminalWindows.first(where: {
            $0.windowTitle.lowercased().contains("codex")
        }) {
            return activate(window: matchedCodexTerm)
        }

        // 2. Only when `com.openai.codex` (or running Codex/ChatGPT app) is ALREADY running,
        //    activate it without ever cold-launching `/Applications/ChatGPT.app` or `/Applications/WhisPrompt.app`.
        if let codexApp = NSWorkspace.shared.runningApplications.first(where: {
            !$0.isTerminated && Self.codexBundleIDs.contains($0.bundleIdentifier ?? "")
        }) {
            forceActivateApplication(codexApp)
            _ = focusBridge.prewarmAccessibility(for: codexApp.processIdentifier)
            let raised = raiseMainWindow(for: codexApp.processIdentifier, preferredWindowID: nil, preferredTitle: session.title)

            if let url = URL(string: "codex://threads/\(session.sessionId)"),
               let handlerURL = NSWorkspace.shared.urlForApplication(toOpen: url),
               let runningURL = codexApp.bundleURL,
               handlerURL.standardizedFileURL == runningURL.standardizedFileURL {
                NSWorkspace.shared.open(url)
                try? await Task.sleep(nanoseconds: 65_000_000)
                _ = clickSidebarItemByTitle(
                    pid: codexApp.processIdentifier,
                    rootWindow: raised,
                    targetTitle: session.title,
                    maxDepth: 20,
                    maxNodes: 3000,
                    pruneRightOfOffsetX: 440
                )
                return .activatedViaDeepLink
            }

            try? await Task.sleep(nanoseconds: 50_000_000)
            if clickSidebarItemByTitle(
                pid: codexApp.processIdentifier,
                rootWindow: raised,
                targetTitle: session.title,
                maxDepth: 20,
                maxNodes: 3000,
                pruneRightOfOffsetX: 440
            ) {
                return .activatedViaAXSidebar
            }
            return .activatedWindow
        }

        // 3. Strictly refuse cold-launching closed native clients.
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
            !$0.isTerminated && Self.terminalAndIDEBundleIDs.contains($0.bundleIdentifier ?? "")
        }) {
            forceActivateApplication(anyTerm)
            _ = raiseMainWindow(for: anyTerm.processIdentifier, preferredWindowID: nil, preferredTitle: session.workspaceName)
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
                !$0.isTerminated && $0.bundleIdentifier == Self.cursorBundleID
            }
        }
        guard let app = targetApp else { return .appNotFound }
        forceActivateApplication(app)
        _ = raiseMainWindow(for: app.processIdentifier, preferredWindowID: nil, preferredTitle: session.title)
        return .activatedWindow
    }

    @MainActor
    @discardableResult
    public func activate(window: DesktopWindowItem) -> SessionActivationResult {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else {
            return .appNotFound
        }
        forceActivateApplication(app)
        _ = raiseMainWindow(
            for: window.pid,
            preferredWindowID: window.windowID,
            preferredTitle: window.windowTitle
        )
        return .activatedWindow
    }

    // MARK: - Spatial-Pruned Left-Sidebar AX Traversal & Multi-Window Raise

    private func clickSidebarItemByTitle(
        pid: pid_t,
        rootWindow: AXUIElement? = nil,
        targetTitle: String,
        maxDepth: Int = 28,
        maxNodes: Int = 6000,
        pruneRightOfOffsetX: CGFloat? = 440
    ) -> Bool {
        let startRoot: AXUIElement = rootWindow ?? AXUIElementCreateApplication(pid)
        let windowOriginX: CGFloat? = {
            guard pruneRightOfOffsetX != nil else { return nil }
            if let rootWindow, let pos = copyAXPosition(rootWindow) {
                return pos.x
            }
            if let firstWin = fetchAXWindows(for: pid).first, let pos = copyAXPosition(firstWin) {
                return pos.x
            }
            return nil
        }()

        // DFS/BFS bounded traversal with spatial pruning of the right-hand editor/conversation pane
        var stack: [(element: AXUIElement, depth: Int)] = [(startRoot, 0)]
        var visitedCount = 0

        while let (node, depth) = stack.popLast(), visitedCount < maxNodes {
            visitedCount += 1

            if depth > 0 {
                // Prune large right-side main editor / conversation stream subtrees (width > 100 && x > winX + 440)
                if let winX = windowOriginX, let maxSidebarWidth = pruneRightOfOffsetX,
                   let pos = copyAXPosition(node), let size = copyAXSize(node),
                   size.width > 100 && pos.x > winX + maxSidebarWidth {
                    continue
                }

                if elementMatchesTitle(node, targetTitle: targetTitle) {
                    if performPressOnSelfOrAncestor(node, maxUpwardSteps: 4) {
                        return true
                    }
                }
            }

            guard depth < maxDepth else { continue }
            var childrenRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenRef) == .success,
               let children = childrenRef as? [AXUIElement], !children.isEmpty {
                // Push in reverse so earlier (left/top sidebar) children are explored first.
                for child in children.reversed() {
                    if stack.count >= maxNodes * 2 { break }
                    stack.append((child, depth + 1))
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

    private func copyAXPosition(_ element: AXUIElement) -> CGPoint? {
        var posRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              let val = posRef else {
            return nil
        }
        var pt = CGPoint.zero
        // swiftlint:disable:next force_cast
        return AXValueGetValue(val as! AXValue, .cgPoint, &pt) ? pt : nil
    }

    private func copyAXSize(_ element: AXUIElement) -> CGSize? {
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let val = sizeRef else {
            return nil
        }
        var sz = CGSize.zero
        // swiftlint:disable:next force_cast
        return AXValueGetValue(val as! AXValue, .cgSize, &sz) ? sz : nil
    }

    private func fetchAXWindows(for pid: pid_t) -> [AXUIElement] {
        guard AXIsProcessTrusted() else { return [] }
        let appElement = AXUIElementCreateApplication(pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement] else {
            return []
        }
        return axWindows
    }

    private func findAXWindow(for pid: pid_t, matchingTitle targetTitle: String) -> AXUIElement? {
        let needle = targetTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return nil }
        let axWindows = fetchAXWindows(for: pid)
        for win in axWindows {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String,
               title == needle || title.localizedCaseInsensitiveContains(needle) {
                return win
            }
        }
        return nil
    }

    private func focusAXWindow(_ window: AXUIElement) {
        _ = AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(window, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
    }

    @discardableResult
    private func raiseMainWindow(
        for pid: pid_t,
        preferredWindowID: CGWindowID?,
        preferredTitle: String?
    ) -> AXUIElement? {
        let axWindows = fetchAXWindows(for: pid)
        guard !axWindows.isEmpty else { return nil }

        var chosen: AXUIElement?

        // 1. Exact CGWindowID match for multi-window apps (Chrome, VS Code, Antigravity, Ghostty, etc.)
        if let preferredWindowID, preferredWindowID != 0 {
            chosen = axWindows.first { win in
                AgentSessionDiscovery.resolveCGWindowID(for: win) == preferredWindowID
            }
        }

        // 2. Exact title match, then case-insensitive contains match
        if chosen == nil,
           let needle = preferredTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !needle.isEmpty {
            chosen = axWindows.first { win in
                var titleRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                      let title = titleRef as? String else {
                    return false
                }
                return title == needle
            } ?? axWindows.first { win in
                var titleRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(win, kAXTitleAttribute as CFString, &titleRef) == .success,
                      let title = titleRef as? String else {
                    return false
                }
                return title.localizedCaseInsensitiveContains(needle)
            }
        }

        let targetWindow = chosen ?? axWindows[0]
        focusAXWindow(targetWindow)
        return targetWindow
    }
}
