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

public struct CapturedFocusContext: Equatable, Sendable {
    public let app: ForegroundAppInfo
    public let sourceText: String?
    public let usedAutoSelectAll: Bool

    public init(app: ForegroundAppInfo, sourceText: String?, usedAutoSelectAll: Bool) {
        self.app = app
        self.sourceText = sourceText
        self.usedAutoSelectAll = usedAutoSelectAll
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

/// Bridges OpenScepter with macOS foreground apps via Accessibility (`AXUIElement`) and
/// lossless pasteboard-backed keyboard synthesis (`⌘A` / `⌘C` / `⌘V`), including
/// Antigravity / Chromium auto-select-all draft extraction and fallback safety.
public final class FocusTextBridge {
    public init() {}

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

    /// Captures the foreground app metadata and currently selected text (if any).
    /// When `selectedText` is empty and the frontmost app matches `autoSelectAllBundleIDs`
    /// (e.g. `com.google.antigravity`), automatically backs up the pasteboard, synthesizes
    /// `⌘A` -> 40ms -> `⌘C`, polls `changeCount` for up to 120ms, reads the entire draft,
    /// and restores the original pasteboard.
    @MainActor
    public func captureContextForMouthpiece(
        autoSelectAllEnabled: Bool,
        autoSelectAllBundleIDs: [String]
    ) async -> CapturedFocusContext {
        let app = currentForegroundApp()

        // 1. Try direct AXSelectedTextAttribute first (zero side effects).
        if let axSelected = readAXSelectedText(), !axSelected.isEmpty {
            return CapturedFocusContext(app: app, sourceText: axSelected, usedAutoSelectAll: false)
        }

        // 2. If empty and app is configured for Chromium/Antigravity auto-select-all enhancement:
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
            return CapturedFocusContext(app: app, sourceText: nil, usedAutoSelectAll: false)
        }

        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot(pasteboard: pasteboard)
        let initialChangeCount = pasteboard.changeCount

        // Synthesize ⌘A -> wait 40ms -> synthesize ⌘C
        postCommandKey(keyCode: KeyCodeNames.keyA)
        try? await Task.sleep(nanoseconds: 40_000_000)
        postCommandKey(keyCode: KeyCodeNames.keyC)

        // Poll pasteboard changeCount up to 120ms (12 * 10ms)
        var capturedDraft: String?
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 10_000_000)
            if pasteboard.changeCount != initialChangeCount {
                capturedDraft = pasteboard.string(forType: .string)
                break
            }
        }

        // Always restore original pasteboard contents losslessly.
        snapshot.restore(to: pasteboard)

        if let draft = capturedDraft, !draft.isEmpty {
            return CapturedFocusContext(app: app, sourceText: draft, usedAutoSelectAll: true)
        }
        return CapturedFocusContext(app: app, sourceText: nil, usedAutoSelectAll: false)
    }

    /// Writes `text` back into the currently focused input field by backing up the pasteboard,
    /// placing `text`, synthesizing `⌘V`, and restoring the original pasteboard after 180ms.
    /// Falls back to `.requiresManualCopy` when Accessibility is unavailable or focus was lost.
    @MainActor
    public func writeBack(
        text: String,
        expectedTargetPID: pid_t? = nil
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

        // Wait 180ms so the target application finishes consuming ⌘V before restoring user's clipboard.
        try? await Task.sleep(nanoseconds: 180_000_000)
        snapshot.restore(to: pasteboard)

        return .pastedAutomatically
    }

    // MARK: - Accessibility & Event Synthesis

    private func readAXSelectedText() -> String? {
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
        let axElement = focusedElement as! AXUIElement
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
