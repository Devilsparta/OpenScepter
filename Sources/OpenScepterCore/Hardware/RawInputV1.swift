import CoreGraphics
import Foundation

public enum RawInputV1 {
    public static let reportIDInput: UInt8 = 0x05
    public static let reportIDFeatureLease: UInt8 = 0x06
    public static let protocolVersion: UInt8 = 0x01
    public static let defaultLeaseMs: UInt32 = 3000
    public static let renewIntervalSeconds: TimeInterval = 1.0

    public enum LeaseOp: UInt8, Sendable {
        case claim = 0x01, renew = 0x02, release = 0x03
    }

    public static func isSupportedFeatureResponse(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 2 && bytes[0] == reportIDFeatureLease && bytes[1] == protocolVersion
    }

    public static func makeLeaseFeatureFrame(
        op: LeaseOp, ownerToken: UInt32, leaseMs: UInt32 = defaultLeaseMs
    ) -> [UInt8] {
        precondition(op == .release || ownerToken != 0)
        var bytes: [UInt8] = [reportIDFeatureLease, protocolVersion, op.rawValue, 0, 0]
        for value in [ownerToken, op == .release ? 0 : leaseMs, 0] {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }
        return bytes
    }
}

public struct RawInputV1Frame: Equatable, Sendable {
    public let flags, buttonsPhysical, buttonsTouch: UInt8
    public let session, seq, timestampUs: UInt32
    public let cumX, cumY: Int32
    public let cumWheel, cumPan, cumWheelRaw: Int16
    public let edgeCount: UInt8
    public let edgeSeq, edgeTimestampUs: UInt32?
    public let edgeButtonsPhysical, edgeButtonsTouch: UInt8?
    public let lastEdgeSeq, epoch: UInt32

    public var isBaseline: Bool { flags & 0x10 != 0 }
    public var isCancel: Bool { flags & 0x08 != 0 }

    public init?(reportID: UInt32, bytes: [UInt8]) {
        let id = RawInputV1.reportIDInput
        let frame: [UInt8]
        switch bytes.count {
        case 64 where (reportID == 0 || reportID == id) && bytes[0] == id:
            frame = bytes
        case 63 where reportID == id:
            frame = [id] + bytes
        default:
            return nil
        }
        guard frame[1] == RawInputV1.protocolVersion, frame[31] <= 1 else { return nil }

        func read<T: FixedWidthInteger>(_ offset: Int) -> T {
            frame.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: T.self)) }
        }
        flags = frame[2]
        buttonsPhysical = frame[3]
        buttonsTouch = frame[4]
        session = read(5)
        seq = read(9)
        timestampUs = read(13)
        cumX = read(17)
        cumY = read(21)
        cumWheel = read(25)
        cumPan = read(27)
        cumWheelRaw = read(29)
        edgeCount = frame[31]
        edgeSeq = edgeCount == 1 ? read(32) : nil
        edgeTimestampUs = edgeCount == 1 ? read(36) : nil
        edgeButtonsPhysical = edgeCount == 1 ? frame[54] : nil
        edgeButtonsTouch = edgeCount == 1 ? frame[55] : nil
        lastEdgeSeq = read(56)
        epoch = read(60)
    }
}

public struct RawInputV1Parser: Sendable {
    public struct ButtonEdge: Equatable, Sendable {
        public let button: ScepterHardwareButton
        public let isDown: Bool
    }

    public struct ParsedUpdate: Equatable, Sendable {
        public let buttonEdges: [ButtonEdge]
        public let dx, dy, wheelDelta: Int
        public let isBaseline, isCancelled, epochChanged: Bool
    }

    private var previous: RawInputV1Frame?
    private var lastProcessedEdgeSeq: UInt32?

    public init() {}

    public mutating func reset() {
        previous = nil
        lastProcessedEdgeSeq = nil
    }

    public mutating func ingest(reportID: UInt32, bytes: [UInt8]) -> ParsedUpdate? {
        guard let frame = RawInputV1Frame(reportID: reportID, bytes: bytes) else { return nil }
        let epochChanged = previous.map { $0.epoch != frame.epoch } ?? false
        guard let last = previous, !frame.isCancel, !frame.isBaseline,
              !epochChanged, last.session == frame.session else {
            if frame.isCancel {
                reset()
            } else {
                previous = frame
                lastProcessedEdgeSeq = frame.lastEdgeSeq
            }
            return ParsedUpdate(buttonEdges: [], dx: 0, dy: 0, wheelDelta: 0,
                                isBaseline: !frame.isCancel, isCancelled: frame.isCancel, epochChanged: epochChanged)
        }

        let newEdge = frame.edgeSeq != nil && frame.edgeSeq != lastProcessedEdgeSeq
        guard Int32(bitPattern: frame.seq &- last.seq) > 0 || newEdge else { return nil }

        var edges: [ButtonEdge] = []
        var buttons = last.buttonsPhysical
        func transition(to next: UInt8) {
            let changed = buttons ^ next
            guard changed != 0 else { return }
            for button in ScepterHardwareButton.allCases {
                let bit: UInt8 = 1 << button.rawValue
                if changed & bit != 0 {
                    edges.append(ButtonEdge(button: button, isDown: next & bit != 0))
                }
            }
            buttons = next
        }
        // A complete tap can fit between two snapshots. Replay the edge before the final mask.
        if newEdge, let intermediate = frame.edgeButtonsPhysical {
            transition(to: intermediate)
            lastProcessedEdgeSeq = frame.edgeSeq
        }
        transition(to: frame.buttonsPhysical)
        previous = frame
        return ParsedUpdate(buttonEdges: edges, dx: Int(frame.cumX &- last.cumX),
                            dy: Int(frame.cumY &- last.cumY), wheelDelta: Int(frame.cumWheel &- last.cumWheel),
                            isBaseline: false, isCancelled: false, epochChanged: false)
    }
}

/// Confined to the HID callback's main queue, including all scheduled actions.
public final class RawInputV1GestureClassifier {
    public static let longPressThreshold: TimeInterval = 0.26
    public static let doubleTapWindow: TimeInterval = 0.22
    public var holdThresholdSeconds = longPressThreshold
    public var shouldEmitImmediateSingleTap: (ScepterHardwareButton) -> Bool = { _ in false }
    public var onGesture: ((ScepterKeyGestureEvent) -> Void)?

    private enum Press {
        case waiting(HotkeyTimerToken)
        case long
    }

    private let scheduler: HotkeyScheduler
    private var presses: [ScepterHardwareButton: Press] = [:]
    private var pendingTaps: [ScepterHardwareButton: HotkeyTimerToken] = [:]
    private var sequence: UInt64 = 0

    public init(scheduler: HotkeyScheduler = DispatchHotkeyScheduler()) {
        self.scheduler = scheduler
    }

    public func handle(button: ScepterHardwareButton, isDown: Bool) {
        if isDown {
            guard presses[button] == nil else { return }
            let delay = Int((holdThresholdSeconds * 1000).rounded())
            presses[button] = .waiting(scheduler.schedule(afterMilliseconds: delay) { [weak self] in
                guard let self, case .waiting = self.presses[button] else { return }
                self.presses[button] = .long
                self.pendingTaps.removeValue(forKey: button)?.cancel()
                self.emit(button, .longStart)
            })
            emit(button, .trigger)
            return
        }

        guard let press = presses.removeValue(forKey: button) else { return }
        switch press {
        case .long:
            emit(button, .longEnd)
        case .waiting(let timer):
            timer.cancel()
            let pending = pendingTaps.removeValue(forKey: button)
            pending?.cancel()
            if shouldEmitImmediateSingleTap(button) {
                emit(button, .single)
            } else if pending != nil {
                emit(button, .double)
            } else {
                let window = Int((Self.doubleTapWindow * 1000).rounded())
                pendingTaps[button] = scheduler.schedule(afterMilliseconds: window) { [weak self] in
                    guard let self, self.pendingTaps.removeValue(forKey: button) != nil else { return }
                    self.emit(button, .single)
                }
            }
        }
    }

    var hasPendingGestures: Bool { !presses.isEmpty || !pendingTaps.isEmpty }

    public func cancelAll() {
        for case .waiting(let timer) in presses.values { timer.cancel() }
        for timer in pendingTaps.values { timer.cancel() }
        presses.removeAll()
        pendingTaps.removeAll()
    }

    private func emit(_ button: ScepterHardwareButton, _ gesture: ScepterHardwareGesture) {
        sequence &+= 1
        onGesture?(ScepterKeyGestureEvent(button: button, gesture: gesture, sequence: sequence))
    }
}

public enum RawInputV1EventSynthesizer {
    public static func wheelScrollLines(delta: Int, invertNormalWheel: Bool) -> Int32 {
        Int32(invertNormalWheel ? delta : -delta)
    }

    public static func nextCursorPoint(current: CGPoint, dx: Int, dy: Int, displayBounds: [CGRect]) -> CGPoint {
        let candidate = CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy))
        if displayBounds.contains(where: { $0.contains(candidate) }) { return candidate }

        // Display maxima are exclusive. Keep the last addressable pixel on each axis.
        var nearest = current
        var bestDistance = CGFloat.infinity
        for rect in displayBounds where !rect.isEmpty {
            let point = CGPoint(x: max(rect.minX, min(candidate.x, rect.maxX - 1)),
                                y: max(rect.minY, min(candidate.y, rect.maxY - 1)))
            if rect.contains(current) { return point }
            let distance = hypot(candidate.x - point.x, candidate.y - point.y)
            if distance < bestDistance {
                nearest = point
                bestDistance = distance
            }
        }
        return nearest
    }
}

/// One owner per matched receiver. A single cancellable timer handles both
/// renewal and recovery, so a delayed Claim cannot outlive a Release.
final class RawInputV1Lease {
    private let ownerToken = UInt32.random(in: 1...UInt32.max)
    private let scheduler: HotkeyScheduler
    private let uptime: () -> TimeInterval
    private let send: ([UInt8]) -> Bool
    private let resetInput: () -> Void
    private var timer: HotkeyTimerToken?
    private var lastClaim: TimeInterval = 0
    private(set) var isClaimed = false

    init(scheduler: HotkeyScheduler = DispatchHotkeyScheduler(),
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         send: @escaping ([UInt8]) -> Bool, resetInput: @escaping () -> Void) {
        self.scheduler = scheduler
        self.uptime = uptime
        self.send = send
        self.resetInput = resetInput
    }

    func start() {
        guard timer == nil else { return }
        claim()
    }

    func stop(disconnected: Bool = false) {
        guard let timer else { return }
        timer.cancel()
        self.timer = nil
        isClaimed = false
        if !disconnected { _ = write(.release) }
        resetInput()
    }

    func recover() {
        guard isClaimed, let pending = timer else { return }
        isClaimed = false
        pending.cancel()
        resetInput()
        // A reset callback may itself disable hardware input.
        guard timer === pending else { return }
        let remaining = 0.5 - (uptime() - lastClaim)
        if remaining > 0 {
            schedule(after: remaining)
        } else {
            claim()
        }
    }

    private func claim() {
        lastClaim = uptime()
        isClaimed = write(.claim)
        // Retry a failed write at the normal cadence, without accepting input.
        schedule(after: RawInputV1.renewIntervalSeconds)
    }

    private func schedule(after seconds: TimeInterval) {
        timer = scheduler.schedule(afterMilliseconds: Int(ceil(seconds * 1000))) { [weak self] in
            guard let self else { return }
            if !self.isClaimed {
                self.claim()
            } else if self.write(.renew) {
                self.schedule(after: RawInputV1.renewIntervalSeconds)
            } else {
                self.recover()
            }
        }
    }

    private func write(_ op: RawInputV1.LeaseOp) -> Bool {
        send(RawInputV1.makeLeaseFeatureFrame(op: op, ownerToken: ownerToken))
    }
}
