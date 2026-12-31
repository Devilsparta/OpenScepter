import Cocoa
import Darwin
import Foundation
import IOKit
import IOKit.hid
import IOKit.serial
import IOKit.usb
import os

// MARK: - Protocol v2 Hardware Button & Gesture Models (Report ID 0x04)

public enum ScepterHardwareButton: UInt8, CaseIterable, Equatable, Sendable {
    /// Physical `btn_a` (left-lower edge key) -> virtual F19 (keyCode 80)
    case buttonC = 0
    /// Physical `btn_b` (top-left shoulder key) -> virtual F18 (keyCode 79)
    case buttonB = 1
    /// Physical `btn_c` (right-upper primary voice key) -> virtual F17 (keyCode 64)
    case buttonA = 2
    /// Physical `w` (left-middle metallic scroll wheel click) -> virtual F20 (keyCode 90)
    case wheel = 3

    public var displayName: String {
        switch self {
        case .buttonA: return "按键 A"
        case .buttonB: return "按键 B"
        case .buttonC: return "按键 C"
        case .wheel: return "滚轮"
        }
    }

    public var virtualKeyCode: UInt16 {
        switch self {
        case .buttonA: return 64 // F17
        case .buttonB: return 79 // F18
        case .buttonC: return 80 // F19
        case .wheel: return 90   // F20
        }
    }

    public var configKey: String {
        switch self {
        case .buttonA: return "buttonA"
        case .buttonB: return "buttonB"
        case .buttonC: return "buttonC"
        case .wheel: return "wheel"
        }
    }

    public static func from(configKey: String) -> ScepterHardwareButton? {
        switch configKey {
        case "buttonA": return .buttonA
        case "buttonB": return .buttonB
        case "buttonC": return .buttonC
        case "wheel": return .wheel
        default: return nil
        }
    }

    public static func from(triggerKeyCode: UInt16) -> ScepterHardwareButton {
        switch triggerKeyCode {
        case 64: return .buttonA
        case 79: return .buttonB
        case 80: return .buttonC
        case 90: return .wheel
        default: return .buttonA
        }
    }

    public static func exactFrom(virtualKeyCode: UInt16) -> ScepterHardwareButton? {
        switch virtualKeyCode {
        case 64: return .buttonA
        case 79: return .buttonB
        case 80: return .buttonC
        case 90: return .wheel
        default: return nil
        }
    }
}

public enum ScepterHardwareGesture: UInt8, CaseIterable, Equatable, Sendable {
    case single = 1
    case double = 2
    case longStart = 3
    case longEnd = 4
    case trigger = 5

    public var displayName: String {
        switch self {
        case .single: return "单击"
        case .double: return "双击"
        case .longStart: return "长按开始"
        case .longEnd: return "长按松开"
        case .trigger: return "瞬时触发"
        }
    }
}

public struct ScepterKeyGestureEvent: Equatable, Sendable {
    public let button: ScepterHardwareButton
    public let gesture: ScepterHardwareGesture
    public let sequence: UInt64
    public let isSynthetic: Bool

    public init(
        button: ScepterHardwareButton,
        gesture: ScepterHardwareGesture,
        sequence: UInt64,
        isSynthetic: Bool = false
    ) {
        self.button = button
        self.gesture = gesture
        self.sequence = sequence
        self.isSynthetic = isSynthetic
    }
}

// MARK: - Telemetry Models

public struct BatteryTelemetry: Equatable, Sendable {
    public let percent: Int
    public let isCharging: Bool
    public let rawState: UInt8
    public let voltageMillivolts: Int?

    public init(
        percent: Int,
        isCharging: Bool,
        rawState: UInt8,
        voltageMillivolts: Int? = nil
    ) {
        self.percent = percent
        self.isCharging = isCharging
        self.rawState = rawState
        self.voltageMillivolts = voltageMillivolts
    }
}

public enum V2TelemetryEvent: Equatable, Sendable {
    case battery(BatteryTelemetry)
    case linkState(isOnline: Bool)
    case handsetGoingDown(reasonCode: UInt8)
    case handsetBooted
    case handsetActivity(isActive: Bool)
    case deviceString(field: UInt8, value: String)
}

public struct CDCStatusSnapshot: Equatable, Sendable {
    public let role: String?
    public let version: String?
    public let mac: String?
    public let health: String?
    public let uptimeSeconds: Int?

    public init(
        role: String? = nil,
        version: String? = nil,
        mac: String? = nil,
        health: String? = nil,
        uptimeSeconds: Int? = nil
    ) {
        self.role = role
        self.version = version
        self.mac = mac
        self.health = health
        self.uptimeSeconds = uptimeSeconds
    }
}

public struct CDCPairInfoSnapshot: Equatable, Sendable {
    public let serial: String?
    public let paired: Bool?
    public let peerMAC: String?
    public let linkOnline: Bool?

    public init(
        serial: String? = nil,
        paired: Bool? = nil,
        peerMAC: String? = nil,
        linkOnline: Bool? = nil
    ) {
        self.serial = serial
        self.paired = paired
        self.peerMAC = peerMAC
        self.linkOnline = linkOnline
    }
}

public struct CDCChannelStatusSnapshot: Equatable, Sendable {
    public let currentChannel: Int?
    public let connected: Bool?

    public init(currentChannel: Int? = nil, connected: Bool? = nil) {
        self.currentChannel = currentChannel
        self.connected = connected
    }
}

public struct HardwareTelemetrySnapshot: Equatable, Sendable {
    public var isReceiverConnected: Bool = false
    public var serialPortPath: String?
    public var receiverFirmwareRaw: String?
    public var receiverFirmwareDisplayVersion: String?
    public var receiverMAC: String?
    public var receiverHealth: String?
    public var receiverUptimeSeconds: Int?
    public var receiverSerial: String?
    public var isPaired: Bool?
    public var peerMAC: String?
    public var wirelessChannel: Int?
    public var isHandsetOnline: Bool?
    public var battery: BatteryTelemetry?
    public var handsetIdentifier: String?
    public var lastUpdatedAt: Date?

    public init() {}

    /// Compact single-line summary for sidebar card and menu bar dropdown.
    public var compactSummaryLine: String? {
        if let battery {
            let bolt = battery.isCharging ? " (⚡)" : ""
            if let fw = receiverFirmwareDisplayVersion {
                return "🔋 手持端 \(battery.percent)%\(bolt) · 固件 \(fw)"
            }
            return "🔋 手持端 \(battery.percent)%\(bolt)"
        }
        if let fw = receiverFirmwareDisplayVersion {
            let stateText = (isHandsetOnline == true) ? "手持端在线" : "手持端待机"
            return "📡 接收器 \(fw) · \(stateText)"
        }
        return nil
    }
}

public enum HapticCueKind: Sendable {
    case completed, attentionNeeded, test
    var duration: UInt16 {
        switch self {
        case .completed: 160
        case .attentionNeeded: 320
        case .test: 220
        }
    }
}

struct HapticGate {
    private var lastAutomatic: TimeInterval?
    mutating func permit(_ kind: HapticCueKind, at now: TimeInterval, capturing: Bool, online: Bool) -> Bool {
        guard online, !capturing else { return false }
        if kind == .test { return true }
        if let previous = lastAutomatic, now - previous < 1.5 { return false }
        lastAutomatic = now
        return true
    }
}

/// One cancellation token per receiver attachment. Only the flag is shared
/// with the main thread. Never hold the lock while sleeping or accessing HID.
final class RawPointerGainQuery: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool { cancelled.withLock { $0 } }
    func cancel() { cancelled.withLock { $0 = true } }

    func resolve(sequence: UInt16, send: ([UInt8]) -> Bool, read: () -> [UInt8],
                 wait: (UInt32) -> Void = { usleep($0) }) -> RawInputV1PointerGain? {
        let request = RawInputV1.makePointerGainGetRequest(sequence: sequence)
        guard !isCancelled, send(request) else { return nil }
        for attempt in 0..<4 {
            guard !isCancelled else { return nil }
            wait(attempt == 0 ? 20_000 : 25_000)
            guard !isCancelled else { return nil }
            let bytes = read()
            guard !isCancelled else { return nil }
            switch RawInputV1.parsePointerGainGetResponse(bytes, expectedSequence: sequence) {
            case .gain(let gain): return gain
            case .unsupported: return nil
            case .unmatched: continue
            }
        }
        return nil
    }
}

// MARK: - Receiver telemetry and host power leases

/// CDC only reads receiver diagnostics. Vendor HID delivers asynchronous handset events
/// and controls the temporary voice and host leases. Idle checks never contact the device.
public final class DeviceTelemetryMonitor: ObservableObject {
    public static let vendorID: Int = 0x303A
    public static let productID: Int = 0x8001
    public static let vendorUsagePage: Int = 0xFF00
    public static let vendorUsage: Int = 0x01
    public static let v2MouseWheelReportID: UInt8 = 0x02
    public static let v2ReportID: UInt8 = 0x03
    public static let v2KeyGestureReportID: UInt8 = 0x04
    public static let v2ProtocolVersion: UInt8 = 0x02
    public static let officialClientBundleID = "ai.whisprompt.desktop"

    public static let cdcReadOnlyCommands: [String] = ["STATUS\n", "PAIR INFO\n", "CHANNEL STATUS\n"]
    public static let handheldAwakeWindowSeconds: TimeInterval = 5.0

    @Published public private(set) var telemetry = HardwareTelemetrySnapshot()
    @Published public private(set) var isOfficialClientRunning: Bool = false
    @Published public private(set) var isHIDTelemetryConnected: Bool = false
    @Published public private(set) var isHIDPermissionDenied: Bool = false
    /// True when macOS reports Input Monitoring TCC as granted, yet the current process's
    /// `IOHIDManagerOpen` still receives `kIOReturnNotPermitted` (requires relaunching the app).
    @Published public private(set) var hidOpenNeedsRestart: Bool = false
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastGestureEvent: ScepterKeyGestureEvent?
    @Published public private(set) var lastGestureToken: UUID = UUID()

    @Published public private(set) var isRawInputV1Active = false
    @Published public private(set) var rawInputPointerGain: RawInputV1PointerGain = .default
    public var onRawPointerGainChanged: ((RawInputV1PointerGain) -> Void)?
    public var onBeforeRawWheelEvent: (() -> Void)?
    public var shouldEmitImmediateSingleTap: ((ScepterHardwareButton) -> Bool)?
    public var shouldInvertNormalWheel: (() -> Bool)?
    public var isTouchpadEnabled: (() -> Bool)?
    public var onRawTouchpadDelta: ((Int, Int) -> Void)?
    public var onRawTouchpadButtons: (([RawInputV1Parser.TouchButtonEdge]) -> Void)?
    public var onRawTouchpadReset: (() -> Void)?
    public var onRawInputReset: (() -> Void)?
    public var rawInputHoldThresholdSeconds: TimeInterval {
        get { rawInputGestureClassifier.holdThresholdSeconds }
        set { rawInputGestureClassifier.holdThresholdSeconds = newValue }
    }

    /// Both firmware generations deliver physical gestures on the main run loop.
    public var onHardwareGesture: ((ScepterKeyGestureEvent) -> Void)?

    /// Thread-safe fast gate checked directly on the IOHID callback thread before parsing `Report ID 0x02`.
    /// When `false` (switcher hidden), `0x02` mouse/wheel reports are ignored with 0% idle overhead.
    public var isWheelCaptureActive: (() -> Bool)?

    /// Captured hardware wheel steps use +1 down, -1 up on both firmware generations.
    public var onHardwareWheelStep: ((Int) -> Void)?

    /// Called after the official client is gracefully terminated so `AppCoordinator` can
    /// re-verify `HotkeyInterceptor` and `AudioDeviceManager`.
    public var onOfficialClientQuitReprobe: (() -> Void)?

    private let hapticQueue = DispatchQueue(label: "com.openscepter.haptics", qos: .userInitiated)
    private var hapticGate = HapticGate()
    public var isMicrophoneBusy: () -> Bool = { true }
    public var hapticsEnabled = true

    private let cdcQueue = DispatchQueue(label: "com.openscepter.hardware.cdc", qos: .utility)
    private static let rawInputLogger = Logger(subsystem: "com.openscepter.app", category: "RawInputV1")
    private let hidControlQueue = DispatchQueue(label: "com.openscepter.hardware.control", qos: .utility)
    private var pointerGainQuery: RawPointerGainQuery?
    private var deferredHIDRead = false
    private var hidManager: IOHIDManager?
    private var activeHIDDevice: IOHIDDevice?
    private let hidReportBuffer: UnsafeMutablePointer<UInt8>
    private let hidReportBufferCapacity = 64
    private var querySequence: UInt16 = 1
    private var rawInputLeaseWanted = true
    private var rawInputLease: RawInputV1Lease?
    private var rawInputParser = RawInputV1Parser()
    private let rawInputGestureClassifier = RawInputV1GestureClassifier()
    private var lastRawBatteryQuery: Date?
    var postRawWheelEvent: (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }

    private var pollTimer: Timer?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var isStarted = false
    private var lastHandsetActivityAt: Date?
    private var lastBatteryTelemetryAt: Date?
    private var cdcRequestID: UUID?

    // Screen sleep, screen lock and system sleep can overlap and resume in any order.
    enum Suspension { case system, display, lock }
    public var onHostSessionSuspended: (() -> Void)?
    public var onHandsetWake: (() -> Void)?
    public var onHandsetGoingDown: (() -> Void)?
    private var suspensions: Set<Suspension> = []
    public var isHostSessionSuspended: Bool { !suspensions.isEmpty }

    public init() {
        self.hidReportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: hidReportBufferCapacity)
        self.hidReportBuffer.initialize(repeating: 0, count: hidReportBufferCapacity)
        rawInputGestureClassifier.shouldEmitImmediateSingleTap = { [weak self] button in
            self?.shouldEmitImmediateSingleTap?(button) ?? false
        }
        rawInputGestureClassifier.onGesture = { [weak self] event in self?.publishGesture(event) }
        refreshOfficialClientStatus()
    }

    deinit {
        stop()
        hidReportBuffer.deallocate()
    }

    public func start() {
        guard !isStarted else { return }
        isStarted = true

        refreshOfficialClientStatus()
        installWorkspaceObservers()
        startHIDManager()
        // A successful HID match owns the initial snapshot. CDC alone is still usable
        // when Input Monitoring is unavailable.
        if hidManager == nil { queryCDCSerialAsync() }

        pollTimer = Timer.scheduledTimer(withTimeInterval: 60.0, repeats: true) { [weak self] _ in
            self?.periodicPoll()
        }
    }

    public func stop() {
        pointerGainQuery?.cancel()
        releaseHostPowerLeases()
        isStarted = false
        suspensions.removeAll()
        cdcRequestID = nil
        if isRefreshing { isRefreshing = false }
        pollTimer?.invalidate()
        pollTimer = nil

        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
        for token in distributedObservers {
            DistributedNotificationCenter.default().removeObserver(token)
        }
        distributedObservers.removeAll()

        stopHIDManager()
    }

    /// Triggers an immediate read-only refresh across official client status, CDC Serial, and HID.
    public func refreshAll() {
        refreshOfficialClientStatus()
        guard isStarted, !isHostSessionSuspended else { return }
        queryCDCSerialAsync()
        queryHIDReadOnly()
    }

    /// Gracefully terminates official `WhisPrompt.app` (`ai.whisprompt.desktop`) and schedules
    /// automatic re-probing of HID, CDC Serial, and hotkey interception at +0.8s and +2.0s.
    public func quitOfficialClient() {
        let targets = matchingOfficialClientApps()
        for app in targets {
            app.terminate()
        }

        let reprobe = { [weak self] in
            guard let self, self.isStarted, !self.isHostSessionSuspended else { return }
            self.refreshOfficialClientStatus()
            self.restartHIDIfNeeded()
            self.onOfficialClientQuitReprobe?()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: reprobe)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: reprobe)
    }

    /// Checks macOS Input Monitoring (`kIOHIDRequestTypeListenEvent`) access state.
    public static func isInputMonitoringGranted() -> Bool {
        IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted
    }

    /// Requests macOS Input Monitoring access for compound keyboard+vendor HID `0xFF00` reading,
    /// and schedules automatic HID manager recovery at +0.8s and +2.0s.
    public func requestInputMonitoringPermission() {
        let granted = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
        let retry = { [weak self] in
            guard let self, self.isStarted, !self.isHostSessionSuspended else { return }
            if granted { self.isHIDPermissionDenied = false }
            self.restartHIDIfNeeded()
        }
        if granted {
            DispatchQueue.main.async(execute: retry)
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: retry)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: retry)
        }
    }

    /// A new HID match performs its own one-time receiver checks.
    public func restartHIDIfNeeded() {
        if hidManager == nil || !isHIDTelemetryConnected || isHIDPermissionDenied {
            restartHIDManager()
        }
    }

    public func restartHIDManager() {
        guard isStarted, !isHostSessionSuspended else { return }
        startHIDManager()
    }

    /// A physical key press is evidence of activity. A CDC snapshot is not.
    public func notifyHardwareActivity() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.notifyHardwareActivity() }
            return
        }
        guard isStarted, !isHostSessionSuspended else { return }
        lastHandsetActivityAt = Date()
        if telemetry.battery == nil { queryHIDReadOnly() }
    }

    public static func shouldAllowHandsetBatteryRead(
        isHandsetOnline: Bool?,
        lastHandsetActivityAt: Date?,
        now: Date = Date(),
        awakeWindow: TimeInterval = handheldAwakeWindowSeconds
    ) -> Bool {
        guard isHandsetOnline != false, let last = lastHandsetActivityAt else { return false }
        let age = now.timeIntervalSince(last)
        return age >= 0 && age < awakeWindow
    }

    /// Matches either standalone Vendor HID (`PrimaryUsagePage=0xFF00, PrimaryUsage=0x01`)
    /// OR compound macOS USB HID devices where `0xFF00/0x01` is exposed inside `DeviceUsagePairs`.
    public static func matchesVendorUsage(
        primaryUsagePage: Int?,
        primaryUsage: Int?,
        usagePairs: [[String: Any]]?
    ) -> Bool {
        if primaryUsagePage == vendorUsagePage && primaryUsage == vendorUsage {
            return true
        }
        guard let usagePairs else { return false }
        let pageKey = kIOHIDDeviceUsagePageKey as String
        let usageKey = kIOHIDDeviceUsageKey as String
        for pair in usagePairs {
            let page = (pair[pageKey] as? NSNumber)?.intValue ?? (pair[pageKey] as? Int)
            let usage = (pair[usageKey] as? NSNumber)?.intValue ?? (pair[usageKey] as? Int)
            if page == vendorUsagePage && usage == vendorUsage {
                return true
            }
        }
        return false
    }

    // MARK: - Official Client Process Detection

    @discardableResult
    public func refreshOfficialClientStatus() -> Bool {
        let running = !matchingOfficialClientApps().isEmpty
        if Thread.isMainThread {
            updateOfficialClientStatus(running)
        } else {
            DispatchQueue.main.async { self.updateOfficialClientStatus(running) }
        }
        return running
    }

    func updateOfficialClientStatus(_ running: Bool) {
        guard isOfficialClientRunning != running else { return }
        isOfficialClientRunning = running
        reconcileRawInputLease()
    }

    private func matchingOfficialClientApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { app in
            if app.isTerminated { return false }
            if app.bundleIdentifier?.lowercased() == Self.officialClientBundleID {
                return true
            }
            if app.executableURL?.lastPathComponent == "WhisPrompt" {
                return true
            }
            if app.localizedName == "WhisPrompt" {
                return true
            }
            return false
        }
    }

    private func installWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        let launchObserver = nc.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshOfficialClientStatus()
        }
        let termObserver = nc.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            let wasRunning = self.isOfficialClientRunning
            let nowRunning = self.refreshOfficialClientStatus()
            if wasRunning && !nowRunning {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self, self.isStarted, !self.isHostSessionSuspended else { return }
                    self.restartHIDIfNeeded()
                    self.onOfficialClientQuitReprobe?()
                }
            }
        }
        workspaceObservers = [launchObserver, termObserver]
        for (sleep, wake, reason) in [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, Suspension.system),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .display)
        ] {
            workspaceObservers.append(nc.addObserver(forName: sleep, object: nil, queue: .main) { [weak self] _ in
                self?.suspend(reason)
            })
            workspaceObservers.append(nc.addObserver(forName: wake, object: nil, queue: .main) { [weak self] _ in
                self?.resume(reason)
            })
        }

        let distributed = DistributedNotificationCenter.default()
        distributedObservers = [
            distributed.addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                self?.suspend(.lock)
            },
            distributed.addObserver(forName: .init("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                self?.resume(.lock)
            }
        ]
    }

    func suspend(_ reason: Suspension) {
        let wasSuspended = isHostSessionSuspended
        suspensions.insert(reason)
        lastHandsetActivityAt = nil
        releaseHostPowerLeases()
        if !wasSuspended { onHostSessionSuspended?() }
    }

    func resume(_ reason: Suspension) {
        suspensions.remove(reason)
        refreshOfficialClientStatus()
        reconcileRawInputLease()
    }

    private func periodicPoll() {
        guard isStarted, !isHostSessionSuspended else { return }
        refreshOfficialClientStatus()
    }

    // MARK: - Pure Testable Parsers (Protocol v2 HID & CDC Serial)

    /// Parses a Protocol v2 `Report ID 0x04` physical button gesture frame (13 or 19 bytes).
    /// Also accepts a 12/18-byte buffer starting directly at protocol `0x02` if Report ID was stripped.
    public static func parseV2KeyGestureFrame(_ rawBytes: [UInt8]) -> ScepterKeyGestureEvent? {
        let normalized: [UInt8]
        if rawBytes.count >= 13 && rawBytes[0] == v2KeyGestureReportID && rawBytes[1] == v2ProtocolVersion {
            normalized = rawBytes
        } else if rawBytes.count >= 12 && rawBytes[0] == v2ProtocolVersion {
            normalized = [v2KeyGestureReportID] + rawBytes
        } else {
            return nil
        }

        guard normalized.count >= 13,
              normalized[0] == v2KeyGestureReportID,
              normalized[1] == v2ProtocolVersion,
              let button = ScepterHardwareButton(rawValue: normalized[2]),
              let gesture = ScepterHardwareGesture(rawValue: normalized[3]),
              normalized[12] <= 1 else {
            return nil
        }

        var seq: UInt64 = 0
        for i in 0..<8 {
            seq |= UInt64(normalized[4 + i]) << UInt64(i * 8)
        }

        return ScepterKeyGestureEvent(
            button: button,
            gesture: gesture,
            sequence: seq,
            isSynthetic: normalized[12] == 1
        )
    }

    public static func makeV2HapticPulseFrame(durationMs: UInt16, sequence: UInt16) -> [UInt8] {
        let ms = min(5000, max(1, durationMs))
        return [v2ReportID, v2ProtocolVersion, 5, 4, 2, UInt8(truncatingIfNeeded: sequence),
                UInt8(sequence >> 8), 0, 2, 0, UInt8(truncatingIfNeeded: ms), UInt8(ms >> 8),
                0, 0, 0, 0, 0, 0, 0]
    }

    @MainActor public func triggerHapticCue(_ kind: HapticCueKind) {
        guard hapticsEnabled, let device = activeHIDDevice, !isHostSessionSuspended,
              hapticGate.permit(kind, at: ProcessInfo.processInfo.systemUptime,
                                capturing: isMicrophoneBusy(), online: telemetry.isHandsetOnline == true) else { return }
        querySequence &+= 1
        let frame = Self.makeV2HapticPulseFrame(durationMs: kind.duration, sequence: querySequence)
        let identifier = ObjectIdentifier(device)
        // A queued report may have been overtaken by a microphone trigger or disconnect.
        let recheck: @MainActor @Sendable () -> IOHIDDevice? = { [weak self] in
            guard let self, self.hapticsEnabled, !self.isHostSessionSuspended,
                  self.telemetry.isHandsetOnline == true, let active = self.activeHIDDevice,
                  ObjectIdentifier(active) == identifier, !self.isMicrophoneBusy() else { return nil }
            return active
        }
        hapticQueue.async {
            guard let device = DispatchQueue.main.sync(execute: { recheck() }) else { return }
            _ = frame.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(Self.v2ReportID), $0.baseAddress!, $0.count)
            }
        }
    }

    /// Receiver keepalive payload starts after the reserved byte. Never request a wake.
    public static func makeV2HostKeepaliveFrame(active: Bool = true, sequence: UInt16) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 19)
        frame[0] = v2ReportID
        frame[1] = v2ProtocolVersion
        frame[2] = 0x01 // target: receiver
        frame[3] = 0x02 // op: write
        frame[4] = 0x02 // field: keepalive
        frame[5] = UInt8(sequence & 0xFF)
        frame[6] = UInt8((sequence >> 8) & 0xFF)
        frame[7] = 0x00
        frame[8] = 0x02 // payloadLen = 2
        frame[9] = 0x00 // reserved
        frame[10] = active ? 0x01 : 0x00
        frame[11] = 0x00 // wake_request
        return frame
    }

    public static func makeV2HostKeepaliveReleaseFrame(sequence: UInt16) -> [UInt8] {
        makeV2HostKeepaliveFrame(active: false, sequence: sequence)
    }

    /// Builds a 19-byte Protocol v2 Voice Sleep Inhibit frame (`commands::device_io::voice_inhibit`).
    /// Keeps the wireless handset RF audio link awake during pre-roll and active voice capture.
    /// Layout: `[0x03, 0x02, 0x01, 0x02, 0x0A, seqLo, seqHi, 0x00, 0x01, 0x00, active ? 0x01 : 0x00, 0...0]`
    public static func makeV2VoiceInhibitFrame(active: Bool, sequence: UInt16) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 19)
        frame[0] = v2ReportID
        frame[1] = v2ProtocolVersion
        frame[2] = 0x01 // target: host/system
        frame[3] = 0x02 // op: write
        frame[4] = 0x0A // field: voice sleep inhibit
        frame[5] = UInt8(sequence & 0xFF)
        frame[6] = UInt8((sequence >> 8) & 0xFF)
        frame[7] = 0x00
        frame[8] = 0x01 // payloadLen = 1
        frame[9] = 0x00
        frame[10] = active ? 0x01 : 0x00
        return frame
    }

    /// Parses a Protocol v2 19-byte Vendor HID telemetry frame (Report ID `0x03`, protocol `0x02`).
    /// Also accepts an 18-byte buffer starting directly at protocol `0x02` if the OS stripped Report ID.
    public static func parseV2Frame(_ rawBytes: [UInt8]) -> V2TelemetryEvent? {
        let bytes: [UInt8]
        if rawBytes.count >= 19 && rawBytes[0] == v2ReportID && rawBytes[1] == v2ProtocolVersion {
            bytes = rawBytes
        } else if rawBytes.count >= 18 && rawBytes[0] == v2ProtocolVersion {
            bytes = [v2ReportID] + rawBytes
        } else {
            return nil
        }

        let target = bytes[2]
        let op = bytes[3]
        let field = bytes[4]
        let status = bytes[7]
        let payloadLen = Int(bytes[8])

        // Only accept async Notify (0x05) or successful Read Reply (0x01 with status == 0x00).
        if op == 0x01 {
            guard status == 0x00 else { return nil }
        } else if op != 0x05 {
            return nil
        }

        guard payloadLen >= 0 && payloadLen <= 9 else { return nil }
        let payloadEnd = 10 + payloadLen
        guard payloadEnd <= bytes.count else { return nil }

        if op == 0x05 {
            switch (target, field, payloadLen) {
            case (0x01, 0x05, 1...9):
                return .handsetGoingDown(reasonCode: bytes[10])
            case (0x01, 0x06, 9):
                return .handsetBooted
            case (0x09, 0x02, 1) where bytes[10] == 0x01 || bytes[10] == 0x02:
                return .handsetActivity(isActive: bytes[10] == 0x01)
            default:
                break
            }
        }

        // 1. Battery telemetry: target=0x08, field=0x01, payloadLen=9
        if target == 0x08 && field == 0x01 && payloadLen == 9 {
            let rawState = bytes[10]
            let percent = Int(bytes[11])
            let chargingByte = bytes[12]

            guard rawState <= 3, (0...100).contains(percent), chargingByte <= 1 else {
                return nil
            }

            let rawMillivolts = UInt16(bytes[17]) | (UInt16(bytes[18]) << 8)
            let voltage: Int? = (rawMillivolts != 0xFFFF && rawMillivolts > 0) ? Int(rawMillivolts) : nil

            return .battery(
                BatteryTelemetry(
                    percent: percent,
                    isCharging: chargingByte == 0x01,
                    rawState: rawState,
                    voltageMillivolts: voltage
                )
            )
        }

        // 2. Wireless link online state: target=0x01, field=0x01, payloadLen>=1
        if target == 0x01 && field == 0x01 && payloadLen >= 1 {
            let onlineByte = bytes[10]
            guard onlineByte <= 1 else { return nil }
            return .linkState(isOnline: onlineByte == 0x01)
        }

        // 3. Handset serial / version ASCII string: target=0x01, field in {0x03, 0x04, 0x09}
        if target == 0x01 && (field == 0x09 || field == 0x03 || field == 0x04) && payloadLen >= 1 {
            let slice = bytes[10..<payloadEnd].prefix { $0 != 0x00 }
            guard !slice.isEmpty, slice.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }),
                  let str = String(bytes: slice, encoding: .ascii)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !str.isEmpty else {
                return nil
            }
            return .deviceString(field: field, value: str)
        }

        return nil
    }

    /// Parses Protocol v2 HID Report ID 0x02 (Mouse + Wheel) and extracts a strictly normalized
    /// physical wheel detent step: `+1` for rolling down (next item), `-1` for rolling up (previous item),
    /// or `nil` if the report is not a wheel detent (e.g. touchpad X/Y movement with wheel == 0, or report 0x03/0x04).
    public static func parseV2WheelDetent(reportID: UInt32, rawBytes: [UInt8]) -> Int? {
        if reportID == UInt32(v2ReportID) || reportID == UInt32(v2KeyGestureReportID) {
            return nil
        }
        if reportID == 0 && rawBytes.first != v2MouseWheelReportID {
            return nil
        }

        let wheelRaw: Int8
        if (reportID == UInt32(v2MouseWheelReportID) || reportID == 0),
           rawBytes.count >= 7,
           rawBytes[0] == v2MouseWheelReportID {
            // Form A: 8-byte report with leading 0x02 report ID [0x02, buttons, xLo, xHi, yLo, yHi, wheelInt8, panInt8?]
            wheelRaw = Int8(bitPattern: rawBytes[6])
        } else if reportID == UInt32(v2MouseWheelReportID),
                  rawBytes.first != v2MouseWheelReportID,
                  rawBytes.count >= 6 {
            // Form B: 7-byte report with leading report ID stripped by macOS IOHID [buttons, xLo, xHi, yLo, yHi, wheelInt8, panInt8?]
            wheelRaw = Int8(bitPattern: rawBytes[5])
        } else {
            return nil
        }

        guard wheelRaw != 0 else {
            return nil
        }
        return wheelRaw < 0 ? 1 : -1
    }

    /// Builds a 19-byte read-only Protocol v2 HID query frame (op = `0x01` Read).
    public static func makeV2ReadRequest(
        target: UInt8,
        field: UInt8,
        sequence: UInt16,
        payload: [UInt8] = []
    ) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 19)
        let clamped = Array(payload.prefix(9))
        frame[0] = v2ReportID
        frame[1] = v2ProtocolVersion
        frame[2] = target
        frame[3] = 0x01 // Read-only op
        frame[4] = field
        frame[5] = UInt8(sequence & 0xFF)
        frame[6] = UInt8((sequence >> 8) & 0xFF)
        frame[7] = 0x00
        frame[8] = UInt8(clamped.count)
        for (idx, b) in clamped.enumerated() {
            frame[10 + idx] = b
        }
        return frame
    }

    public static func parseCDCKeyValues(from response: String, expectedPrefix: String) -> [String: String]? {
        let lines = response
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }

        guard let targetLine = lines.first(where: { $0.hasPrefix(expectedPrefix) }) else {
            return nil
        }

        let remainder = targetLine.dropFirst(expectedPrefix.count)
        let tokens = remainder.split(whereSeparator: { $0.isWhitespace })
        var map: [String: String] = [:]
        for token in tokens {
            let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { continue }
            let key = String(parts[0]).trimmingCharacters(in: .whitespaces)
            let value = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if !key.isEmpty {
                map[key] = value
            }
        }
        return map
    }

    public static func parseStatusResponse(_ response: String) -> CDCStatusSnapshot? {
        guard let kv = parseCDCKeyValues(from: response, expectedPrefix: "OK STATUS") else {
            return nil
        }
        return CDCStatusSnapshot(
            role: kv["role"],
            version: kv["version"],
            mac: kv["mac"],
            health: kv["health"],
            uptimeSeconds: kv["uptime"].flatMap(Int.init)
        )
    }

    public static func parsePairInfoResponse(_ response: String) -> CDCPairInfoSnapshot? {
        guard let kv = parseCDCKeyValues(from: response, expectedPrefix: "OK PAIR INFO") else {
            return nil
        }
        return CDCPairInfoSnapshot(
            serial: kv["serial"],
            paired: kv["paired"].map { $0 == "1" || $0.lowercased() == "true" },
            peerMAC: kv["peer"],
            linkOnline: kv["link"].map { $0 == "1" || $0.lowercased() == "true" }
        )
    }

    public static func parseChannelStatusResponse(_ response: String) -> CDCChannelStatusSnapshot? {
        guard let kv = parseCDCKeyValues(from: response, expectedPrefix: "OK CHANNEL STATUS") else {
            return nil
        }
        return CDCChannelStatusSnapshot(
            currentChannel: kv["current"].flatMap(Int.init),
            connected: kv["connected"].map { $0 == "1" || $0.lowercased() == "true" }
        )
    }

    /// Formats raw firmware version string (e.g. `"app-0.5.13"` -> `"v0.5.13"`).
    public static func formatFirmwareDisplayVersion(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped: String
        if trimmed.lowercased().hasPrefix("app-") {
            stripped = String(trimmed.dropFirst(4))
        } else {
            stripped = trimmed
        }
        if stripped.lowercased().hasPrefix("v") {
            return stripped
        }
        return "v\(stripped)"
    }

    // MARK: - Channel A: USB CDC Serial Short-Lived Read-Only Query

    private func queryCDCSerialAsync() {
        guard isStarted, !isHostSessionSuspended, cdcRequestID == nil else { return }
        let requestID = UUID()
        cdcRequestID = requestID
        isRefreshing = true

        cdcQueue.async { [weak self] in
            guard let self else { return }
            let result = self.performCDCSnapshotQuery()

            DispatchQueue.main.async {
                guard self.cdcRequestID == requestID else { return }
                self.cdcRequestID = nil
                self.isRefreshing = false
                guard self.isStarted, !self.isHostSessionSuspended else { return }
                guard let result else {
                    if !self.isHIDTelemetryConnected {
                        self.telemetry.isReceiverConnected = false
                    }
                    return
                }

                var updated = self.telemetry
                updated.isReceiverConnected = true
                updated.serialPortPath = result.portPath
                if let status = result.status {
                    updated.receiverFirmwareRaw = status.version ?? updated.receiverFirmwareRaw
                    updated.receiverFirmwareDisplayVersion = Self.formatFirmwareDisplayVersion(updated.receiverFirmwareRaw)
                    updated.receiverMAC = status.mac ?? updated.receiverMAC
                    updated.receiverHealth = status.health ?? updated.receiverHealth
                    updated.receiverUptimeSeconds = status.uptimeSeconds ?? updated.receiverUptimeSeconds
                }
                if let pair = result.pairInfo {
                    updated.receiverSerial = pair.serial ?? updated.receiverSerial
                    updated.isPaired = pair.paired ?? updated.isPaired
                    updated.peerMAC = pair.peerMAC ?? updated.peerMAC
                    // A delayed snapshot must not override a newer HID sleep notification.
                    if let link = pair.linkOnline, !self.isHIDTelemetryConnected || updated.isHandsetOnline == nil {
                        updated.isHandsetOnline = link
                    }
                }
                if let channel = result.channelStatus {
                    updated.wirelessChannel = channel.currentChannel ?? updated.wirelessChannel
                    if let connected = channel.connected, updated.isHandsetOnline == nil {
                        updated.isHandsetOnline = connected
                    }
                }
                updated.lastUpdatedAt = Date()
                self.telemetry = updated
            }
        }
    }

    private struct CDCQueryBundle {
        let portPath: String
        let status: CDCStatusSnapshot?
        let pairInfo: CDCPairInfoSnapshot?
        let channelStatus: CDCChannelStatusSnapshot?
    }

    private func performCDCSnapshotQuery() -> CDCQueryBundle? {
        let candidates = discoverCDCSerialPorts()
        for path in candidates {
            if let bundle = querySingleCDCPort(path: path) {
                return bundle
            }
        }
        return nil
    }

    /// Discovers `/dev/cu.usbmodem*` matching `VID=0x303A, PID=0x8001` via IOKit first,
    /// falling back to scanning `/dev/cu.usbmodem*` verified by `OK STATUS` response.
    private func discoverCDCSerialPorts() -> [String] {
        var matchedPorts: [String] = []

        if let matching = IOServiceMatching(kIOSerialBSDServiceValue) {
            var iterator: io_iterator_t = 0
            if IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS {
                defer { IOObjectRelease(iterator) }
                var service = IOIteratorNext(iterator)
                while service != 0 {
                    defer {
                        IOObjectRelease(service)
                        service = IOIteratorNext(iterator)
                    }
                    if let callout = IORegistryEntryCreateCFProperty(
                        service,
                        kIOCalloutDeviceKey as CFString,
                        kCFAllocatorDefault,
                        0
                    )?.takeRetainedValue() as? String,
                       callout.contains("cu.usbmodem"),
                       Self.hasMatchingUSBParent(service: service, vid: Self.vendorID, pid: Self.productID) {
                        matchedPorts.append(callout)
                    }
                }
            }
        }

        if !matchedPorts.isEmpty {
            return matchedPorts
        }

        // Fallback scan of /dev/cu.usbmodem* (validated strictly by response content below).
        if let devEntries = try? FileManager.default.contentsOfDirectory(atPath: "/dev") {
            return devEntries
                .filter { $0.hasPrefix("cu.usbmodem") }
                .sorted()
                .map { "/dev/\($0)" }
        }
        return []
    }

    private static func hasMatchingUSBParent(service: io_registry_entry_t, vid: Int, pid: Int) -> Bool {
        var current: io_registry_entry_t = service
        IOObjectRetain(current)
        defer { IOObjectRelease(current) }

        for _ in 0..<12 {
            let vProp = IORegistryEntryCreateCFProperty(
                current,
                kUSBVendorID as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? NSNumber
            let pProp = IORegistryEntryCreateCFProperty(
                current,
                kUSBProductID as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? NSNumber

            if let vProp, let pProp, vProp.intValue == vid, pProp.intValue == pid {
                return true
            }

            var parent: io_registry_entry_t = 0
            let status = IORegistryEntryGetParentEntry(current, kIOServicePlane, &parent)
            if status != KERN_SUCCESS || parent == 0 {
                break
            }
            IOObjectRelease(current)
            current = parent
        }
        return false
    }

    private func querySingleCDCPort(path: String) -> CDCQueryBundle? {
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }

        // Configure 115200 8N1 raw mode without echo or canonical line buffering.
        var tty = termios()
        guard tcgetattr(fd, &tty) == 0 else { return nil }
        cfmakeraw(&tty)
        cfsetspeed(&tty, speed_t(B115200))
        tty.c_cflag |= tcflag_t(CS8 | CREAD | CLOCAL)
        tty.c_cflag &= ~tcflag_t(PARENB | CSTOPB)
        tty.c_lflag &= ~tcflag_t(ECHO | ICANON | ISIG | IEXTEN)
        guard tcsetattr(fd, TCSANOW, &tty) == 0 else { return nil }
        tcflush(fd, TCIOFLUSH)

        // Strictly 3 read-only diagnostic commands (zero mutating/OTA/factory commands).
        guard let statusRaw = sendReadOnlyCDCCommand(Self.cdcReadOnlyCommands[0], expectedPrefix: "OK STATUS", fd: fd) else {
            return nil
        }

        // Guard against unrelated usbmodem devices.
        let isRecognized = statusRaw.contains("OK STATUS")
            || statusRaw.localizedCaseInsensitiveContains("role=dongle")
            || statusRaw.localizedCaseInsensitiveContains("CytoScepter")
        guard isRecognized else { return nil }

        let status = Self.parseStatusResponse(statusRaw)
        let pairRaw = sendReadOnlyCDCCommand(Self.cdcReadOnlyCommands[1], expectedPrefix: "OK PAIR INFO", fd: fd)
        let pairInfo = pairRaw.flatMap(Self.parsePairInfoResponse)

        let channelRaw = sendReadOnlyCDCCommand(Self.cdcReadOnlyCommands[2], expectedPrefix: "OK CHANNEL STATUS", fd: fd)
        let channelStatus = channelRaw.flatMap(Self.parseChannelStatusResponse)

        return CDCQueryBundle(
            portPath: path,
            status: status,
            pairInfo: pairInfo,
            channelStatus: channelStatus
        )
    }

    private func sendReadOnlyCDCCommand(_ command: String, expectedPrefix: String, fd: Int32) -> String? {
        tcflush(fd, TCIFLUSH)
        guard let data = command.data(using: .utf8) else { return nil }

        let wrote: Int = data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.baseAddress else { return -1 }
            return Darwin.write(fd, ptr, rawBuf.count)
        }
        guard wrote == data.count else { return nil }

        var accumulated = Data()
        var readBuf = [UInt8](repeating: 0, count: 512)
        let deadline = CFAbsoluteTimeGetCurrent() + 0.35

        while CFAbsoluteTimeGetCurrent() < deadline {
            let remainingMs = Int32(max(10, (deadline - CFAbsoluteTimeGetCurrent()) * 1000))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = Darwin.poll(&pfd, 1, min(remainingMs, 80))
            if ready > 0 && (pfd.revents & Int16(POLLIN)) != 0 {
                let n = Darwin.read(fd, &readBuf, readBuf.count)
                if n > 0 {
                    accumulated.append(contentsOf: readBuf[0..<n])
                    if let text = String(data: accumulated, encoding: .utf8),
                       text.contains(expectedPrefix),
                       text.contains("\n") {
                        return text
                    }
                }
            } else if ready < 0 {
                break
            }
        }

        return String(data: accumulated, encoding: .utf8)
    }

    // MARK: - Channel B: Vendor HID 0xFF00 Non-Exclusive Listener

    private func startHIDManager() {
        stopHIDManager()

        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matchDict: [String: Any] = [
            kIOHIDVendorIDKey as String: Self.vendorID,
            kIOHIDProductIDKey as String: Self.productID
        ]
        IOHIDManagerSetDeviceMatching(manager, matchDict as CFDictionary)

        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let monitor = Unmanaged<DeviceTelemetryMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handleHIDDeviceMatched(device)
        }, context)

        IOHIDManagerRegisterDeviceRemovalCallback(manager, { ctx, _, _, device in
            guard let ctx else { return }
            let monitor = Unmanaged<DeviceTelemetryMonitor>.fromOpaque(ctx).takeUnretainedValue()
            monitor.handleHIDDeviceRemoved(device)
        }, context)

        IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        let openResult = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if openResult == kIOReturnSuccess {
            self.hidManager = manager
            let inputGranted = Self.isInputMonitoringGranted()
            DispatchQueue.main.async {
                self.hidOpenNeedsRestart = false
                self.isHIDPermissionDenied = !inputGranted && !self.isHIDTelemetryConnected
            }
        } else {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            self.hidManager = nil
            let inputGranted = Self.isInputMonitoringGranted()
            let notPermitted = (openResult == kIOReturnNotPermitted)
            DispatchQueue.main.async {
                self.isHIDTelemetryConnected = false
                self.isHIDPermissionDenied = notPermitted || !inputGranted
                self.hidOpenNeedsRestart = notPermitted && inputGranted
            }
        }
    }

    private func stopHIDManager() {
        clearRawInputDevice(disconnected: false)
        lastHandsetActivityAt = nil
        lastBatteryTelemetryAt = nil
        if let dev = activeHIDDevice {
            IOHIDDeviceRegisterInputReportCallback(dev, hidReportBuffer, hidReportBufferCapacity, nil, nil)
            activeHIDDevice = nil
        }
        if let manager = hidManager {
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
            hidManager = nil
        }
        if isHIDTelemetryConnected { isHIDTelemetryConnected = false }
    }

    private func handleHIDDeviceMatched(_ device: IOHIDDevice) {
        let primaryUsagePage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsagePageKey as CFString) as? NSNumber)?.intValue
        let primaryUsage = (IOHIDDeviceGetProperty(device, kIOHIDPrimaryUsageKey as CFString) as? NSNumber)?.intValue
        let usagePairs = IOHIDDeviceGetProperty(device, kIOHIDDeviceUsagePairsKey as CFString) as? [[String: Any]]

        guard Self.matchesVendorUsage(
            primaryUsagePage: primaryUsagePage,
            primaryUsage: primaryUsage,
            usagePairs: usagePairs
        ) else {
            return
        }

        guard isStarted, activeHIDDevice == nil else { return }
        activeHIDDevice = device
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(
            device,
            hidReportBuffer,
            hidReportBufferCapacity,
            { ctx, result, _, _, reportID, reportPtr, reportLength in
                guard let ctx, result == kIOReturnSuccess, reportLength > 0 else { return }
                let monitor = Unmanaged<DeviceTelemetryMonitor>.fromOpaque(ctx).takeUnretainedValue()
                guard monitor.isStarted else { return }
                let raw = Array(UnsafeBufferPointer(start: reportPtr, count: Int(reportLength)))
                monitor.handleHIDInputReport(reportID: reportID, bytes: raw)
            },
            context
        )

        // IOHID callbacks run on the main run loop. Clear a previous host's lease
        // before asking the USB receiver for its own link state. No RF probe here.
        releaseHIDHostKeepalive()
        probeRawInput(device)
        isHIDTelemetryConnected = true
        isHIDPermissionDenied = false
        hidOpenNeedsRestart = false
        telemetry.isReceiverConnected = true
        if !isHostSessionSuspended {
            sendHIDReadFrame(device: device, target: 0x01, field: 0x01)
            queryCDCSerialAsync()
        }
        // Finish the initial 0x03 link request before sending CMD_POINTER_GAIN.
        if isRawInputV1Active { queryRawPointerGain(device) }
    }

    private func handleHIDDeviceRemoved(_ device: IOHIDDevice) {
        guard let active = activeHIDDevice, CFEqual(active, device) else { return }
        clearRawInputDevice(disconnected: true)
        IOHIDDeviceRegisterInputReportCallback(active, hidReportBuffer, hidReportBufferCapacity, nil, nil)
        activeHIDDevice = nil
        lastHandsetActivityAt = nil
        lastBatteryTelemetryAt = nil
        cdcRequestID = nil
        isRefreshing = false
        isHIDTelemetryConnected = false
        telemetry = HardwareTelemetrySnapshot()
    }

    // MARK: - Raw input v1 (main run loop)

    private func probeRawInput(_ device: IOHIDDevice) {
        let id = CFIndex(RawInputV1.reportIDFeatureLease)
        var buffer = [UInt8](repeating: 0, count: 17)
        buffer[0] = RawInputV1.reportIDFeatureLease
        var length = buffer.count
        let status = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, id, &buffer, &length)
        guard status == kIOReturnSuccess else { return }
        configureRawInput(featureResponse: Array(buffer.prefix(max(0, length)))) { frame in
            IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, id, frame, frame.count) == kIOReturnSuccess
        }
    }

    func configureRawInput(featureResponse: [UInt8], send: @escaping ([UInt8]) -> Bool) {
        guard RawInputV1.isSupportedFeatureResponse(featureResponse) else { return }
        rawInputParser.reset()
        rawInputGestureClassifier.cancelAll()
        rawInputLease = RawInputV1Lease(send: send) { [weak self] in
            guard let self else { return }
            self.rawInputParser.reset()
            self.rawInputGestureClassifier.cancelAll()
            self.lastRawBatteryQuery = nil
            self.onRawTouchpadReset?()
            self.onRawInputReset?()
        }
        isRawInputV1Active = true
        reconcileRawInputLease()
    }

    private func queryRawPointerGain(_ device: IOHIDDevice) {
        let query = RawPointerGainQuery()
        pointerGainQuery = query
        querySequence = querySequence == .max ? 1 : querySequence + 1
        let sequence = querySequence
        let id = CFIndex(RawInputV1.reportIDFeaturePointerGain)
        hidControlQueue.async { [weak self] in
            let resolved = query.resolve(sequence: sequence, send: { request in
                IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, id, request, request.count) == kIOReturnSuccess
            }, read: {
                var response = [UInt8](repeating: 0, count: 64)
                response[0] = RawInputV1.reportIDFeaturePointerGain
                var length = response.count
                guard IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, id, &response, &length) == kIOReturnSuccess
                else { return [] }
                return Array(response.prefix(max(0, length)))
            })
            guard !query.isCancelled else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.pointerGainQuery === query, !query.isCancelled, self.isRawInputV1Active else { return }
                self.pointerGainQuery = nil
                let gain = resolved ?? .default
                let source = resolved == nil ? "default" : "dongle"
                Self.rawInputLogger.notice("RawInputV1 pointer gain resolved: gainX=\(gain.gainX) gainY=\(gain.gainY) source=\(source, privacy: .public)")
                if let resolved {
                    self.rawInputPointerGain = resolved
                    self.onRawPointerGainChanged?(resolved)
                }
                if self.deferredHIDRead {
                    self.deferredHIDRead = false
                    self.queryHIDReadOnly()
                }
            }
        }
    }

    private func clearRawInputDevice(disconnected: Bool) {
        pointerGainQuery?.cancel()
        pointerGainQuery = nil
        deferredHIDRead = false
        rawInputLease?.stop(disconnected: disconnected)
        rawInputLease = nil
        if isRawInputV1Active {
            isRawInputV1Active = false
            rawInputPointerGain = .default
            onRawPointerGainChanged?(.default)
        }
    }

    public func setRawInputLeaseWanted(_ wanted: Bool) {
        rawInputLeaseWanted = wanted
        reconcileRawInputLease()
    }

    private var shouldClaimRawInputLease: Bool {
        isRawInputV1Active && rawInputLeaseWanted && !isHostSessionSuspended && !isOfficialClientRunning
    }

    private func reconcileRawInputLease() {
        if shouldClaimRawInputLease {
            rawInputLease?.start()
        } else {
            rawInputLease?.stop()
        }
    }

    private func handleRawInputReport(reportID: UInt32, bytes: [UInt8]) {
        guard shouldClaimRawInputLease, let lease = rawInputLease, lease.isClaimed,
              let update = rawInputParser.ingest(reportID: reportID, bytes: bytes) else { return }
        if update.isCancelled || update.epochChanged {
            lease.recover()
            return
        }
        if update.isBaseline {
            onRawTouchpadReset?()
            // A session change can discard a matching key-up. Also clear the
            // router's pre-roll or held recording, without emitting a gesture.
            if rawInputGestureClassifier.hasPendingGestures {
                rawInputGestureClassifier.cancelAll()
                onRawInputReset?()
            }
            return
        }
        guard !update.buttonEdges.isEmpty || !update.touchButtonEdges.isEmpty
                || update.wheelDelta != 0 || update.dx != 0 || update.dy != 0 else { return }

        let now = Date()
        lastHandsetActivityAt = now
        // Cursor reports can arrive at high frequency. Avoid publishing a UI
        // refresh or making synchronous RF requests on every movement.
        if !telemetry.isReceiverConnected || telemetry.isHandsetOnline != true {
            markHandsetOnline(at: now)
        }
        for edge in update.buttonEdges {
            rawInputGestureClassifier.handle(button: edge.button, isDown: edge.isDown)
        }
        if update.wheelDelta != 0 {
            onBeforeRawWheelEvent?()
            if isWheelCaptureActive?() == true {
                onHardwareWheelStep?(update.wheelDelta)
            } else {
                let lines = RawInputV1EventSynthesizer.wheelScrollLines(
                    delta: update.wheelDelta, invertNormalWheel: shouldInvertNormalWheel?() ?? false
                )
                if let event = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                       wheel1: lines, wheel2: 0, wheel3: 0) {
                    postRawWheelEvent(event)
                }
            }
        }
        if lease.isClaimed, isTouchpadEnabled?() != false {
            if update.dx != 0 || update.dy != 0 { onRawTouchpadDelta?(update.dx, update.dy) }
            if !update.touchButtonEdges.isEmpty { onRawTouchpadButtons?(update.touchButtonEdges) }
        }
        if telemetry.battery == nil, lastRawBatteryQuery.map({ now.timeIntervalSince($0) >= 3 }) ?? true {
            lastRawBatteryQuery = now
            queryHIDReadOnly()
        }
    }

    private func markHandsetOnline(at now: Date) {
        var updated = telemetry
        updated.isReceiverConnected = true
        updated.isHandsetOnline = true
        updated.lastUpdatedAt = now
        telemetry = updated
    }

    private func publishGesture(_ event: ScepterKeyGestureEvent) {
        lastGestureEvent = event
        lastGestureToken = UUID()
        onHardwareGesture?(event)
    }

    func handleHIDInputReport(reportID: UInt32, bytes: [UInt8]) {
        if reportID == RawInputV1.reportIDInput || (reportID == 0 && bytes.first == RawInputV1.reportIDInput) {
            handleRawInputReport(reportID: reportID, bytes: bytes)
            return
        }

        // Only legacy receivers use 0x02 and 0x04 for input. Both use 0x03 for telemetry.
        if reportID == UInt32(Self.v2MouseWheelReportID)
            || (reportID == 0 && bytes.first == Self.v2MouseWheelReportID) {
            if !isRawInputV1Active, !isHostSessionSuspended, isWheelCaptureActive?() == true,
               let step = Self.parseV2WheelDetent(reportID: reportID, rawBytes: bytes) {
                DispatchQueue.main.async {
                    self.onHardwareWheelStep?(step)
                }
            }
            return
        }

        // 1. Report ID 0x04: Protocol v2 Hardware Button Gesture Stream
        if reportID == UInt32(Self.v2KeyGestureReportID) || bytes.first == Self.v2KeyGestureReportID {
            guard !isRawInputV1Active else { return }
            let normalized: [UInt8] = (bytes.first == Self.v2KeyGestureReportID)
                ? bytes
                : ([Self.v2KeyGestureReportID] + bytes)
            guard !isHostSessionSuspended, let gestureEvent = Self.parseV2KeyGestureFrame(normalized) else { return }

            let now = Date()
            lastHandsetActivityAt = now
            markHandsetOnline(at: now)
            publishGesture(gestureEvent)
            if telemetry.battery == nil { queryHIDReadOnly() }
            return
        }

        // 2. Report ID 0x03: Protocol v2 Telemetry (Battery / Link State / Identifiers)
        let normalized: [UInt8]
        if bytes.first == Self.v2ReportID {
            normalized = bytes
        } else if reportID == UInt32(Self.v2ReportID) {
            normalized = [Self.v2ReportID] + bytes
        } else {
            normalized = bytes
        }

        guard let event = Self.parseV2Frame(normalized) else { return }

        applyTelemetryEvent(event)
    }

    func applyTelemetryEvent(_ event: V2TelemetryEvent, now: Date = Date()) {
        // Accept sleep reports while locked, but never carry an awake window across wake.
        if isHostSessionSuspended {
            switch event {
            case .handsetGoingDown, .linkState(isOnline: false): break
            default: return
            }
        }
        var updated = telemetry
        updated.isReceiverConnected = true
        switch event {
        case .battery(let battery):
            updated.battery = battery
            updated.isHandsetOnline = true
            lastHandsetActivityAt = now
            lastBatteryTelemetryAt = now
        case .linkState(let online):
            updated.isHandsetOnline = online
            lastHandsetActivityAt = online ? now : nil
        case .handsetGoingDown:
            updated.isHandsetOnline = false
            lastHandsetActivityAt = nil
        case .handsetBooted, .handsetActivity:
            updated.isHandsetOnline = true
            lastHandsetActivityAt = now
        case .deviceString(_, let value):
            updated.handsetIdentifier = value
        }
        updated.lastUpdatedAt = now
        telemetry = updated
        switch event {
        case .handsetBooted, .handsetActivity(isActive: true): onHandsetWake?()
        case .handsetGoingDown: onHandsetGoingDown?()
        default: break
        }
        if event == .handsetBooted, updated.battery == nil { queryHIDReadOnly() }
    }

    /// Explicit opt-in only. Normal operation never renews a host lease.
    public func sendHIDHostKeepalive() {
        guard let device = activeHIDDevice, !isHostSessionSuspended else { return }
        querySequence &+= 1
        sendHIDReportBytes(device: device, frame: Self.makeV2HostKeepaliveFrame(sequence: querySequence))
    }

    public func releaseHIDHostKeepalive() {
        guard let device = activeHIDDevice else { return }
        querySequence &+= 1
        sendHIDReportBytes(device: device, frame: Self.makeV2HostKeepaliveReleaseFrame(sequence: querySequence))
    }

    public func releaseHostPowerLeases() {
        rawInputLease?.stop()
        guard activeHIDDevice != nil else { return }
        setVoiceSleepInhibit(active: false)
        releaseHIDHostKeepalive()
    }

    /// Sends the 19-byte Voice Sleep Inhibit frame (`field = 0x0A`) to keep the wireless handset's
    /// RF microphone stream awake while recording (`active = true`) or allow normal power-saving (`false`).
    public func setVoiceSleepInhibit(active: Bool) {
        guard let device = activeHIDDevice, !active || !isHostSessionSuspended else { return }
        querySequence &+= 1
        let frame = Self.makeV2VoiceInhibitFrame(active: active, sequence: querySequence)
        sendHIDReportBytes(device: device, frame: frame)
    }

    /// Link state is local to the receiver. Reading the battery crosses the radio link.
    public func queryHIDReadOnly() {
        guard let device = activeHIDDevice, !isHostSessionSuspended else { return }
        // Coalesce reads during calibration, since telemetry can fall back to Feature 0x03.
        if pointerGainQuery != nil {
            deferredHIDRead = true
            return
        }
        sendHIDReadFrame(device: device, target: 0x01, field: 0x01)
        guard shouldQueryHandsetBattery(at: Date()) else { return }
        sendHIDReadFrame(device: device, target: 0x08, field: 0x01)
    }

    func shouldQueryHandsetBattery(at now: Date) -> Bool {
        guard !isHostSessionSuspended, Self.shouldAllowHandsetBatteryRead(
            isHandsetOnline: telemetry.isHandsetOnline,
            lastHandsetActivityAt: lastHandsetActivityAt,
            now: now
        ) else { return false }
        if telemetry.battery != nil, let lastBatteryTelemetryAt,
           now.timeIntervalSince(lastBatteryTelemetryAt) < 3.0 { return false }
        return true
    }

    private func sendHIDReadFrame(device: IOHIDDevice, target: UInt8, field: UInt8) {
        querySequence &+= 1
        let frame = Self.makeV2ReadRequest(target: target, field: field, sequence: querySequence)
        sendHIDReportBytes(device: device, frame: frame)
    }

    private func sendHIDReportBytes(device: IOHIDDevice, frame: [UInt8]) {
        let status = frame.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            let outStatus = IOHIDDeviceSetReport(
                device,
                kIOHIDReportTypeOutput,
                CFIndex(Self.v2ReportID),
                base,
                frame.count
            )
            if outStatus == kIOReturnSuccess {
                return outStatus
            }
            // Fallback to Feature report if Output report is rejected by compound HID driver.
            return IOHIDDeviceSetReport(
                device,
                kIOHIDReportTypeFeature,
                CFIndex(Self.v2ReportID),
                base,
                frame.count
            )
        }
        if status == kIOReturnExclusiveAccess {
            DispatchQueue.main.async {
                self.isHIDTelemetryConnected = false
            }
        } else if status == kIOReturnNotPermitted {
            let inputGranted = Self.isInputMonitoringGranted()
            DispatchQueue.main.async {
                self.isHIDTelemetryConnected = false
                self.isHIDPermissionDenied = true
                self.hidOpenNeedsRestart = inputGranted
            }
        }
    }
}
