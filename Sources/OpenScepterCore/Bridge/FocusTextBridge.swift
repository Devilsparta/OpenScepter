import ApplicationServices
import Cocoa
import Foundation

public struct ForegroundAppInfo: Equatable, Sendable {
    public let name: String
    public let bundleIdentifier: String
    public let processIdentifier: pid_t

    public init(name: String, bundleIdentifier: String, processIdentifier: pid_t) {
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.processIdentifier = processIdentifier
    }
}

public enum FocusCaptureScope: Equatable, Sendable {
    /// No existing text was extracted (empty input field -> Generate mode).
    case none
    /// User explicitly highlighted a text selection (`kAXSelectedTextAttribute`).
    case selection
    /// Entire draft was read directly via `kAXValueAttribute` with zero `⌘A` flash or clipboard mutation.
    case wholeField
    /// Fallback `⌘A -> 50ms -> ⌘C` extraction when `AXValue` was unavailable.
    case selectAllCopy

    public var shouldReplaceWholeFieldOnWriteBack: Bool {
        self == .wholeField || self == .selectAllCopy
    }
}

public struct CapturedFocusContext: Equatable, Sendable {
    public let app: ForegroundAppInfo
    public let sourceText: String?
    public let usedAutoSelectAll: Bool
    public let captureScope: FocusCaptureScope

    public init(
        app: ForegroundAppInfo,
        sourceText: String?,
        usedAutoSelectAll: Bool,
        captureScope: FocusCaptureScope? = nil
    ) {
        self.app = app
        self.sourceText = sourceText
        self.usedAutoSelectAll = usedAutoSelectAll
        if let captureScope {
            self.captureScope = captureScope
        } else if usedAutoSelectAll {
            self.captureScope = .selectAllCopy
        } else if let sourceText, !sourceText.isEmpty {
            self.captureScope = .selection
        } else {
            self.captureScope = .none
        }
    }
}

public enum WriteBackOutcome: Equatable, Sendable {
    case pastedAutomatically
    case requiresManualCopy(text: String, reason: String)
}

/// Lossless multi-UTI snapshot of `NSPasteboard.general`.
public struct PasteboardSnapshot {
    private let itemsData: [[(NSPasteboard.PasteboardType, Data)]]

    public init(pasteboard: NSPasteboard = .general) {
        var captured: [[(NSPasteboard.PasteboardType, Data)]] = []
        if let items = pasteboard.pasteboardItems {
            for item in items {
                var pairs: [(NSPasteboard.PasteboardType, Data)] = []
                for type in item.types {
                    if let data = item.data(forType: type) {
                        pairs.append((type, data))
                    }
                }
                if !pairs.isEmpty {
                    captured.append(pairs)
                }
            }
        }
        self.itemsData = captured
    }

    public func restore(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        guard !itemsData.isEmpty else { return }

        var restoredItems: [NSPasteboardItem] = []
        for pairs in itemsData {
            let item = NSPasteboardItem()
            for (type, data) in pairs {
                item.setData(data, forType: type)
            }
            restoredItems.append(item)
        }
        pasteboard.writeObjects(restoredItems)
    }
}

/// Bridges OpenScepter with macOS foreground apps via Accessibility (`AXUIElement` + `AXManualAccessibility`
/// prewarming for Electron/Chromium/Antigravity) and lossless pasteboard-backed keyboard synthesis
/// with `post_paste_verify` polling and `guard_hold` clipboard protection.
public final class FocusTextBridge {
    private static let axManualAccessibilityAttr = "AXManualAccessibility" as CFString
    private var appActivationObserver: NSObjectProtocol?

    public init() {}

    deinit {
        stopForegroundPrewarm()
    }

    /// Starts observing foreground application switches and sets `AXManualAccessibility = true`
    /// on newly activated processes (aligned with official `editable_target::capture::ax_prewarm`).
    public func startForegroundPrewarm() {
        stopForegroundPrewarm()
        if let front = NSWorkspace.shared.frontmostApplication {
            prewarmAccessibility(for: front.processIdentifier)
        }
        appActivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else {
                return
            }
            self?.prewarmAccessibility(for: app.processIdentifier)
        }
    }

    public func stopForegroundPrewarm() {
        if let observer = appActivationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            appActivationObserver = nil
        }
    }

    /// Wakes up Electron / Chromium / Antigravity native `AXTextArea` accessibility trees
    /// by enabling `AXManualAccessibility` on the target application element.
    @discardableResult
    public func prewarmAccessibility(for pid: pid_t) -> Bool {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier, AXIsProcessTrusted() else {
            return false
        }
        let appElement = AXUIElementCreateApplication(pid)
        let err = AXUIElementSetAttributeValue(appElement, Self.axManualAccessibilityAttr, kCFBooleanTrue)
        return err == .success
    }

    public func currentForegroundApp() -> ForegroundAppInfo {
        if let app = NSWorkspace.shared.frontmostApplication {
            return ForegroundAppInfo(
                name: app.localizedName ?? "Unknown App",
                bundleIdentifier: app.bundleIdentifier ?? "",
                processIdentifier: app.processIdentifier
            )
        }
        return ForegroundAppInfo(name: "Unknown App", bundleIdentifier: "", processIdentifier: 0)
    }

    /// Detects Electron / Chromium / WebView apps where asynchronous paste handling requires
    /// an extended `guard_hold` clipboard window (>= 420ms) before restoring the user's clipboard.
    public static func isElectronOrChromiumApp(bundleIdentifier: String) -> Bool {
        let lower = bundleIdentifier.lowercased()
        let markers = [
            "antigravity", "vscode", "cursor", "electron", "chromium", "chrome",
            "brave", "arc", "edge", "slack", "lark", "feishu", "notion",
            "obsidian", "discord", "linear", "figma", "windsurf", "trae", "zed"
        ]
        return markers.contains { lower.contains($0) }
    }

    /// Captures the foreground app metadata and source text for Intelligent Mouthpiece with 3-tier priority:
    /// 1. Direct `kAXSelectedTextAttribute` (`.selection`) — zero side effects.
    /// 2. Direct `kAXValueAttribute` on editable fields (`.wholeField`, excluding placeholder text) — zero `⌘A` flash, zero clipboard mutation.
    /// 3. Fallback `⌘A -> 50ms -> ⌘C` (`.selectAllCopy`) ONLY when `AXValue` is unavailable AND app matches `autoSelectAllBundleIDs`.
    @MainActor
    public func captureContextForMouthpiece(
        autoSelectAllEnabled: Bool,
        autoSelectAllBundleIDs: [String]
    ) async -> CapturedFocusContext {
        let app = currentForegroundApp()

        // Prewarm target app's AX tree (crucial for Antigravity / VS Code / Cursor / Chromium).
        if prewarmAccessibility(for: app.processIdentifier) {
            // Give Chromium a tiny 12ms beat to materialize focused AXTextArea if newly enabled.
            try? await Task.sleep(nanoseconds: 12_000_000)
        }

        // Priority 1: Explicit user text selection via AXSelectedTextAttribute.
        if let axSelected = readAXSelectedText(), !axSelected.isEmpty {
            return CapturedFocusContext(
                app: app,
                sourceText: axSelected,
                usedAutoSelectAll: false,
                captureScope: .selection
            )
        }

        // Priority 2: Zero-flash direct draft read via AXValueAttribute (excluding placeholder).
        if let focusedElement = copyFocusedAXElement() {
            let editable = isEditableAXElement(focusedElement)
            if editable || autoSelectAllEnabled,
               let draft = readNonPlaceholderAXValue(from: focusedElement),
               !draft.isEmpty {
                return CapturedFocusContext(
                    app: app,
                    sourceText: draft,
                    usedAutoSelectAll: false,
                    captureScope: .wholeField
                )
            }
        }

        // Priority 3: Fallback ⌘A -> 50ms -> ⌘C only when AXValue could not be read and app is whitelisted.
        let normalizedTargets = Set(
            autoSelectAllBundleIDs
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        let shouldAutoSelectAll = autoSelectAllEnabled
            && AXIsProcessTrusted()
            && !app.bundleIdentifier.isEmpty
            && normalizedTargets.contains(app.bundleIdentifier.lowercased())

        guard shouldAutoSelectAll else {
            return CapturedFocusContext(
                app: app,
                sourceText: nil,
                usedAutoSelectAll: false,
                captureScope: FocusCaptureScope.none
            )
        }

        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pasteboard)
        let initialChangeCount = pasteboard.changeCount

        // Synthesize ⌘A -> wait 50ms -> synthesize ⌘C
        postCommandKey(keyCode: KeyCodeNames.keyA)
        try? await Task.sleep(nanoseconds: 50_000_000)
        postCommandKey(keyCode: KeyCodeNames.keyC)

        // Poll pasteboard changeCount up to 140ms (14 * 10ms)
        var capturedDraft: String?
        for _ in 0..<14 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if pasteboard.changeCount != initialChangeCount {
                capturedDraft = pasteboard.string(forType: .string)
                break
            }
        }

        // Always restore original pasteboard contents losslessly.
        snapshot.restore(to: pasteboard)

        if let draft = capturedDraft, !draft.isEmpty {
            return CapturedFocusContext(
                app: app,
                sourceText: draft,
                usedAutoSelectAll: true,
                captureScope: .selectAllCopy
            )
        }
        return CapturedFocusContext(
            app: app,
            sourceText: nil,
            usedAutoSelectAll: false,
            captureScope: FocusCaptureScope.none
        )
    }

    /// Writes `text` back into the currently focused input field:
    /// - When `replaceWholeField == true` and current selection length is 0, selects the full field first
    ///   (preferring `AXSelectedTextRange`, falling back to `⌘A` + 40ms) so the rewritten draft replaces
    ///   the original text rather than appending at the caret.
    /// - Posts `⌘V`, then runs `post_paste_verify` polling `AXValue` up to 900ms while respecting a
    ///   `guard_hold` minimum floor (420ms for Electron/Antigravity, 180ms for native apps) before
    ///   restoring `PasteboardSnapshot`.
    @MainActor
    public func writeBack(
        text: String,
        expectedTargetPID: pid_t? = nil,
        replaceWholeField: Bool = false
    ) async -> WriteBackOutcome {
        guard AXIsProcessTrusted() else {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return .requiresManualCopy(
                text: text,
                reason: "没能自动输入 · 结果已复制到剪贴板，请手动粘贴"
            )
        }

        // Verify target window is still active (allow OpenScepter's own Practice Sandbox when keyWindow exists).
        let currentApp = currentForegroundApp()
        let isOwnApp = (Bundle.main.bundleIdentifier?.isEmpty == false && currentApp.bundleIdentifier == Bundle.main.bundleIdentifier)
            || currentApp.processIdentifier == ProcessInfo.processInfo.processIdentifier
        if isOwnApp && NSApp.keyWindow == nil {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return .requiresManualCopy(
                text: text,
                reason: "没能自动输入 · 结果已复制到剪贴板，请手动粘贴"
            )
        }
        if let expectedTargetPID,
           expectedTargetPID != 0,
           currentApp.processIdentifier != expectedTargetPID,
           currentApp.processIdentifier == 0 {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            return .requiresManualCopy(
                text: text,
                reason: "没能自动输入 · 结果已复制到剪贴板，请手动粘贴"
            )
        }

        _ = prewarmAccessibility(for: currentApp.processIdentifier)

        // When replacing a whole-field mouthpiece draft and nothing is currently selected,
        // select all text in the focused field before pasting.
        if replaceWholeField && currentSelectionLength() == 0 {
            let selectedViaAX = selectWholeFieldViaAX()
            if !selectedViaAX {
                _ = postCommandKey(keyCode: KeyCodeNames.keyA)
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }

        let prePasteAXValue = readFocusedAXValue()

        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pasteboard)

        pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        guard wrote else {
            snapshot.restore(to: pasteboard)
            return .requiresManualCopy(
                text: text,
                reason: "写入系统剪贴板失败，请手动复制结果。"
            )
        }

        guard postCommandKey(keyCode: KeyCodeNames.keyV) else {
            snapshot.restore(to: pasteboard)
            return .requiresManualCopy(
                text: text,
                reason: "合成粘贴事件失败，请点击下方按钮复制结果。"
            )
        }

        // post_paste_verify + guard_hold clipboard protection
        let isElectron = Self.isElectronOrChromiumApp(bundleIdentifier: currentApp.bundleIdentifier)
        let minGuardHoldNs: UInt64 = isElectron ? 420_000_000 : 180_000_000
        let maxVerifyWaitNs: UInt64 = 900_000_000
        let pollStepNs: UInt64 = 25_000_000

        let startNs = DispatchTime.now().uptimeNanoseconds
        var pasteObserved = false

        while true {
            try? await Task.sleep(nanoseconds: pollStepNs)
            let elapsed = DispatchTime.now().uptimeNanoseconds - startNs

            if !pasteObserved, let currentValue = readFocusedAXValue() {
                if let before = prePasteAXValue {
                    if currentValue != before || currentValue.contains(text) {
                        pasteObserved = true
                    }
                } else if currentValue.contains(text) {
                    pasteObserved = true
                }
            }

            if elapsed >= minGuardHoldNs {
                if pasteObserved {
                    break
                }
                // If AXValue wasn't readable at all, finish once the guard_hold window has elapsed.
                if prePasteAXValue == nil && readFocusedAXValue() == nil {
                    break
                }
            }
            if elapsed >= maxVerifyWaitNs {
                break
            }
        }

        snapshot.restore(to: pasteboard)
        return .pastedAutomatically
    }

    /// Pure coordinate transform from macOS Accessibility top-left screen coordinates
    /// (origin at primary screen top-left, Y increasing downward) to AppKit bottom-left screen coordinates.
    /// Rejects anomalous/non-input frames (width < 20, height < 10, or height > 600).
    public static func convertAXRectToAppKit(
        axOrigin: CGPoint,
        axSize: CGSize,
        primaryScreenMaxY: CGFloat
    ) -> NSRect? {
        guard axOrigin.x.isFinite, axOrigin.y.isFinite,
              axSize.width.isFinite, axSize.height.isFinite,
              primaryScreenMaxY.isFinite else {
            return nil
        }
        guard axSize.width >= 20, axSize.height >= 10, axSize.height <= 600 else {
            return nil
        }
        let appKitY = primaryScreenMaxY - axOrigin.y - axSize.height
        return NSRect(x: axOrigin.x, y: appKitY, width: axSize.width, height: axSize.height)
    }

    /// Compact editable AX roles allowed to anchor the floating HUD directly above the input field.
    /// Explicitly excludes `AXWebArea` so Electron/Chromium full-page views fall back cleanly to the
    /// bottom-center golden sightline (`visibleFrame.minY + 72pt`).
    public static let compactInputAnchorRoles: Set<String> = [
        kAXTextFieldRole as String,
        kAXTextAreaRole as String,
        kAXComboBoxRole as String,
        "AXSearchField"
    ]

    /// Maximum height (pt) for a focused AX element to qualify as a compact input anchor.
    public static let maxCompactInputAnchorHeight: CGFloat = 240

    /// Validates that a focused AX element's role and size represent a compact editable input field
    /// (excluding `AXWebArea` and tall containers with `height > 240pt`), then converts to AppKit coordinates.
    public static func validatedFocusedInputAnchorRect(
        role: String?,
        axOrigin: CGPoint,
        axSize: CGSize,
        primaryScreenMaxY: CGFloat
    ) -> NSRect? {
        guard let role, compactInputAnchorRoles.contains(role) else {
            return nil
        }
        guard axSize.height <= maxCompactInputAnchorHeight else {
            return nil
        }
        return convertAXRectToAppKit(
            axOrigin: axOrigin,
            axSize: axSize,
            primaryScreenMaxY: primaryScreenMaxY
        )
    }

    /// Queries the screen bounding rect (in AppKit bottom-left coordinates) of the foreground app's
    /// focused UI element (`kAXFocusedUIElementAttribute`), returning `nil` if unavailable,
    /// non-compact (`AXWebArea` or `height > 240pt`), or anomalous.
    public func queryFocusedElementScreenRect(primaryScreenMaxY: CGFloat? = nil) -> NSRect? {
        guard let focused = copyFocusedAXElement() else { return nil }

        var roleRef: CFTypeRef?
        let role = (AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &roleRef) == .success)
            ? (roleRef as? String)
            : nil
        guard let role, Self.compactInputAnchorRoles.contains(role) else {
            return nil
        }

        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(focused, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let posVal = posRef,
              let sizeVal = sizeRef else {
            return nil
        }

        var axPoint = CGPoint.zero
        var axSize = CGSize.zero
        // swiftlint:disable force_cast
        guard AXValueGetValue(posVal as! AXValue, .cgPoint, &axPoint),
              AXValueGetValue(sizeVal as! AXValue, .cgSize, &axSize) else {
            return nil
        }
        // swiftlint:enable force_cast

        let maxY: CGFloat
        if let explicit = primaryScreenMaxY {
            maxY = explicit
        } else if let primary = NSScreen.screens.first(where: { abs($0.frame.origin.x) < 1 && abs($0.frame.origin.y) < 1 }) {
            maxY = primary.frame.maxY
        } else if let first = NSScreen.screens.first {
            maxY = first.frame.maxY
        } else {
            return nil
        }

        return Self.validatedFocusedInputAnchorRect(
            role: role,
            axOrigin: axPoint,
            axSize: axSize,
            primaryScreenMaxY: maxY
        )
    }

    // MARK: - Accessibility Helpers

    private func copyFocusedAXElement() -> AXUIElement? {
        guard AXIsProcessTrusted() else { return nil }
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusErr = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusErr == .success, let focusedElement = focusedRef else {
            return nil
        }
        // swiftlint:disable:next force_cast
        return (focusedElement as! AXUIElement)
    }

    private func readAXSelectedText() -> String? {
        guard let axElement = copyFocusedAXElement() else { return nil }
        var selectedTextRef: CFTypeRef?
        let textErr = AXUIElementCopyAttributeValue(
            axElement,
            kAXSelectedTextAttribute as CFString,
            &selectedTextRef
        )
        guard textErr == .success, let selected = selectedTextRef as? String else {
            return nil
        }
        return selected
    }

    private func readFocusedAXValue() -> String? {
        guard let axElement = copyFocusedAXElement() else { return nil }
        var valueRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(axElement, kAXValueAttribute as CFString, &valueRef)
        guard err == .success, let str = valueRef as? String else { return nil }
        return str
    }

    private func readNonPlaceholderAXValue(from element: AXUIElement) -> String? {
        var valueRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef) == .success,
              let value = valueRef as? String else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Reject placeholder text exposed as AXValue by some web/Electron inputs.
        var placeholderRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXPlaceholderValueAttribute as CFString, &placeholderRef) == .success,
           let placeholder = placeholderRef as? String,
           !placeholder.isEmpty,
           value == placeholder {
            return nil
        }
        return value
    }

    private func isEditableAXElement(_ element: AXUIElement) -> Bool {
        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            let editableRoles: Set<String> = [
                kAXTextAreaRole as String,
                kAXTextFieldRole as String,
                kAXComboBoxRole as String,
                "AXSearchField",
                "AXWebArea"
            ]
            if editableRoles.contains(role) {
                // Check if AXValue is settable or role is explicitly a text input.
                var settable: DarwinBoolean = false
                if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success,
                   settable.boolValue {
                    return true
                }
                if role == (kAXTextAreaRole as String) || role == (kAXTextFieldRole as String) {
                    return true
                }
            }
        }
        var settable: DarwinBoolean = false
        if AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &settable) == .success {
            return settable.boolValue
        }
        return false
    }

    private func currentSelectionLength() -> Int {
        if let selected = readAXSelectedText(), !selected.isEmpty {
            return selected.count
        }
        guard let element = copyFocusedAXElement() else { return 0 }
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeValue = rangeRef else {
            return 0
        }
        var cfRange = CFRange(location: 0, length: 0)
        // swiftlint:disable:next force_cast
        if AXValueGetValue(rangeValue as! AXValue, .cfRange, &cfRange) {
            return max(0, cfRange.length)
        }
        return 0
    }

    private func selectWholeFieldViaAX() -> Bool {
        guard let element = copyFocusedAXElement(),
              let value = readNonPlaceholderAXValue(from: element),
              !value.isEmpty else {
            return false
        }
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextRangeAttribute as CFString, &settable) == .success,
              settable.boolValue else {
            return false
        }
        var fullRange = CFRange(location: 0, length: (value as NSString).length)
        guard let axRange = AXValueCreate(.cfRange, &fullRange) else { return false }
        let err = AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, axRange)
        return err == .success && currentSelectionLength() > 0
    }

    /// Synthesizes a single tagged keyboard shortcut (e.g. ⌘A, Return, Option+Return, Delete, ⌘Z)
    /// into the foreground application. Tagged with `OpenScepterEventTag` so `HotkeyInterceptor` ignores it.
    @discardableResult
    public func postKeyPress(keyCode: UInt16, flags: CGEventFlags = []) -> Bool {
        guard AXIsProcessTrusted(),
              let source = CGEventSource(stateID: .hidSystemState),
              let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }

        keyDown.flags = flags
        keyUp.flags = flags
        keyDown.setIntegerValueField(.eventSourceUserData, value: OpenScepterEventTag.userDataValue)
        keyUp.setIntegerValueField(.eventSourceUserData, value: OpenScepterEventTag.userDataValue)

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
        return true
    }

    @discardableResult
    private func postCommandKey(keyCode: UInt16) -> Bool {
        postKeyPress(keyCode: keyCode, flags: .maskCommand)
    }
}
