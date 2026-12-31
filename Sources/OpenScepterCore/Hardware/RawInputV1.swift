import CoreGraphics
import Foundation

public enum RawInputV1 {
    public static let reportIDInput: UInt8 = 0x05
    public static let reportIDFeatureLease: UInt8 = 0x06
    public static let reportIDFeaturePointerGain: UInt8 = 0x03
    public static let commandPointerGain: UInt8 = 0x15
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

    public enum PointerGainResponse: Equatable, Sendable {
        case gain(RawInputV1PointerGain)
        case unsupported
        case unmatched
    }

    public static func makePointerGainGetRequest(sequence: UInt16) -> [UInt8] {
        precondition(sequence != 0)
        var request = [UInt8](repeating: 0, count: 64)
        request[0...4] = [reportIDFeaturePointerGain, 0x02, 0x01, 0x01, commandPointerGain]
        request[5] = UInt8(truncatingIfNeeded: sequence)
        request[6] = UInt8(sequence >> 8)
        return request
    }

    public static func parsePointerGainGetResponse(
        _ bytes: [UInt8], expectedSequence: UInt16
    ) -> PointerGainResponse {
        guard bytes.count >= 19,
              bytes[0...4] == [reportIDFeaturePointerGain, 0x02, 0x01, 0x01, commandPointerGain],
              bytes[5] == UInt8(truncatingIfNeeded: expectedSequence),
              bytes[6] == UInt8(expectedSequence >> 8) else { return .unmatched }
        if bytes[7] == 0x03 || bytes[8] == 0x04 { return .unsupported }
        guard bytes[7] == 0, bytes[8] == 5, bytes[9] == 1 || bytes[9] == 2,
              bytes[10] == 2, bytes[15...18] == [0, 0, 0, 0] else { return .unmatched }
        let gain = RawInputV1PointerGain(gainX: UInt16(bytes[11]) | UInt16(bytes[12]) << 8,
                                         gainY: UInt16(bytes[13]) | UInt16(bytes[14]) << 8)
        return gain.isValid ? .gain(gain) : .unsupported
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

    public enum TouchButton: UInt8, CaseIterable, Equatable, Hashable, Sendable {
        case left = 0x01
        case right = 0x02
    }

    public struct TouchButtonEdge: Equatable, Sendable {
        public let button: TouchButton
        public let isDown: Bool

        public init(button: TouchButton, isDown: Bool) {
            self.button = button
            self.isDown = isDown
        }
    }

    public struct ParsedUpdate: Equatable, Sendable {
        public let buttonEdges: [ButtonEdge]
        public let touchButtonEdges: [TouchButtonEdge]
        public let dx, dy, wheelDelta: Int
        public let isBaseline, isCancelled, epochChanged: Bool

        public init(buttonEdges: [ButtonEdge], touchButtonEdges: [TouchButtonEdge] = [],
                    dx: Int, dy: Int, wheelDelta: Int, isBaseline: Bool, isCancelled: Bool, epochChanged: Bool) {
            self.buttonEdges = buttonEdges
            self.touchButtonEdges = touchButtonEdges
            self.dx = dx
            self.dy = dy
            self.wheelDelta = wheelDelta
            self.isBaseline = isBaseline
            self.isCancelled = isCancelled
            self.epochChanged = epochChanged
        }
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
        var touchEdges: [TouchButtonEdge] = []
        var touch = last.buttonsTouch
        func transitionTouch(to next: UInt8) {
            let changed = touch ^ next
            for button in TouchButton.allCases where changed & button.rawValue != 0 {
                touchEdges.append(TouchButtonEdge(button: button, isDown: next & button.rawValue != 0))
            }
            touch = next
        }
        // A complete tap can fit between two snapshots. Replay the edge before the final mask.
        if newEdge {
            if let physical = frame.edgeButtonsPhysical { transition(to: physical) }
            if let touch = frame.edgeButtonsTouch { transitionTouch(to: touch) }
            lastProcessedEdgeSeq = frame.edgeSeq
        }
        transition(to: frame.buttonsPhysical)
        transitionTouch(to: frame.buttonsTouch)
        previous = frame
        return ParsedUpdate(buttonEdges: edges, touchButtonEdges: touchEdges,
                            dx: Int(frame.cumX &- last.cumX),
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

public struct RawInputV1TouchButtonState: Sendable {
    public typealias Button = RawInputV1Parser.TouchButton

    public struct Click: Equatable, Sendable {
        public let button: Button
        public let clickState: Int64
        public var mouseButton: CGMouseButton { button == .left ? .left : .right }
        public var downType: CGEventType { button == .left ? .leftMouseDown : .rightMouseDown }
        public var upType: CGEventType { button == .left ? .leftMouseUp : .rightMouseUp }
    }

    private var held: [Button: Click] = [:]
    private var lastDown: (click: Click, point: CGPoint, time: TimeInterval)?

    public init() {}

    public var moveEventType: (type: CGEventType, button: CGMouseButton) {
        if held[.left] != nil { return (.leftMouseDragged, .left) }
        if held[.right] != nil { return (.rightMouseDragged, .right) }
        return (.mouseMoved, .left)
    }

    public mutating func handle(_ edge: RawInputV1Parser.TouchButtonEdge, at now: TimeInterval,
                                position: CGPoint, doubleClickInterval: TimeInterval) -> Click? {
        if !edge.isDown { return held.removeValue(forKey: edge.button) }
        guard held[edge.button] == nil else { return nil }
        var count: Int64 = 1
        if let last = lastDown, last.click.button == edge.button,
           now >= last.time, now - last.time <= doubleClickInterval,
           hypot(position.x - last.point.x, position.y - last.point.y) <= 4 {
            count = last.click.clickState % 3 + 1
        }
        let click = Click(button: edge.button, clickState: count)
        held[edge.button] = click
        lastDown = (click, position, now)
        return click
    }

    public mutating func releaseAll() -> [Click] {
        let releases = Button.allCases.compactMap { held[$0] }
        held.removeAll()
        lastDown = nil
        return releases
    }
}

public struct RawInputV1PointerGain: Equatable, Sendable {
    public static let `default` = Self(gainX: 20_000, gainY: 12_500)
    public static let validRange: ClosedRange<UInt16> = 5_000...40_000
    public let gainX: UInt16
    public let gainY: UInt16

    public init(gainX: UInt16, gainY: UInt16) {
        self.gainX = gainX
        self.gainY = gainY
    }

    public var isValid: Bool { Self.validRange.contains(gainX) && Self.validRange.contains(gainY) }
}

/// Firmware already accounts for speed. Carry signed fractions across reports
/// so that reversals cancel exactly, even for sub-pixel motion.
public struct RawInputV1PointerGainScaler: Sendable {
    public private(set) var gain: RawInputV1PointerGain
    public private(set) var remX: Int64 = 0
    public private(set) var remY: Int64 = 0

    public init(gain: RawInputV1PointerGain = .default) {
        self.gain = gain.isValid ? gain : .default
    }

    public mutating func updateGain(_ gain: RawInputV1PointerGain) {
        guard gain.isValid, gain != self.gain else { return }
        self.gain = gain
        resetRemainders()
    }

    public mutating func resetRemainders() {
        remX = 0
        remY = 0
    }

    public mutating func scale(dx: Int, dy: Int) -> (Int, Int) {
        let totalX = remX + Int64(gain.gainX) * Int64(dx)
        let totalY = remY + Int64(gain.gainY) * Int64(dy)
        let (x, rx) = totalX.quotientAndRemainder(dividingBy: 10_000)
        let (y, ry) = totalY.quotientAndRemainder(dividingBy: 10_000)
        remX = rx
        remY = ry
        return (Int(x), Int(y))
    }
}

/// Interpolate cumulative screen points, so rounding at intermediate ticks
/// never changes the final distance.
public struct RawInputV1RelativeMotion: Sendable {
    public static let windowNs: UInt64 = 8_000_000
    public static let leadNs: UInt64 = 2_000_000
    private var targetX: Int64 = 0
    private var targetY: Int64 = 0
    private var emittedX: Int64 = 0
    private var emittedY: Int64 = 0
    private var startNs: UInt64 = 0
    public private(set) var progressNs: UInt64 = 0
    public private(set) var hasPending = false

    public init() {}

    public mutating func push(dx: Int, dy: Int, nowNs: UInt64) -> (Int, Int) {
        targetX = targetX - emittedX + Int64(dx)
        targetY = targetY - emittedY + Int64(dy)
        emittedX = 0
        emittedY = 0
        startNs = nowNs
        progressNs = 0
        hasPending = targetX != 0 || targetY != 0
        return tick(nowNs: nowNs)
    }

    public mutating func tick(nowNs: UInt64) -> (Int, Int) {
        guard hasPending else { return (0, 0) }
        let elapsed = nowNs >= startNs ? nowNs - startNs : 0
        let lead = min(elapsed, Self.windowNs - Self.leadNs) + Self.leadNs
        progressNs = max(progressNs, lead)
        let wantX = targetX * Int64(progressNs) / Int64(Self.windowNs)
        let wantY = targetY * Int64(progressNs) / Int64(Self.windowNs)
        let step = (Int(wantX - emittedX), Int(wantY - emittedY))
        emittedX = wantX
        emittedY = wantY
        if emittedX == targetX && emittedY == targetY { reset() }
        return step
    }

    public mutating func flush() -> (Int, Int) {
        guard hasPending else { return (0, 0) }
        let remaining = (Int(targetX - emittedX), Int(targetY - emittedY))
        reset()
        return remaining
    }

    public mutating func reset() { self = Self() }
}

public struct RawInputV1PointerTracker: Sendable {
    public static let idleResyncSeconds: TimeInterval = 0.120
    public static let externalMoveResyncDistance: CGFloat = 4
    public private(set) var position: CGPoint?
    public private(set) var lastPostedPoint: CGPoint?
    public private(set) var lastEventTimestamp: TimeInterval?

    public init() {}

    public mutating func reset() { self = Self() }

    public func needsSystemResync(at now: TimeInterval) -> Bool {
        guard position != nil, let lastEventTimestamp else { return true }
        return now > lastEventTimestamp + Self.idleResyncSeconds
    }

    // Anchor even a zero-step lead, without claiming a mouse event was posted.
    public mutating func syncPosition(at now: TimeInterval, observedSystemLocation observed: CGPoint?) {
        guard let observed else { return }
        if needsSystemResync(at: now) || position.map({
            hypot(observed.x - $0.x, observed.y - $0.y) > Self.externalMoveResyncDistance
        }) == true {
            position = observed
            lastEventTimestamp = now
        }
    }

    public mutating func buttonLocation(at now: TimeInterval, observedSystemLocation: CGPoint?) -> CGPoint? {
        syncPosition(at: now, observedSystemLocation: observedSystemLocation)
        lastEventTimestamp = now
        lastPostedPoint = position
        return position
    }

    public mutating func applyStep(dx: Int, dy: Int, at now: TimeInterval, observedSystemLocation: CGPoint?,
                                   displayBounds: [CGRect]) -> CGPoint? {
        syncPosition(at: now, observedSystemLocation: observedSystemLocation)
        guard let current = position else { return nil }
        position = RawInputV1EventSynthesizer.nextCursorPoint(current: current, dx: dx, dy: dy,
                                                              displayBounds: displayBounds)
        lastPostedPoint = position
        lastEventTimestamp = now
        return position
    }
}

public enum RawInputV1EventSynthesizer {
    public static func wheelScrollLines(delta: Int, invertNormalWheel: Bool) -> Int32 {
        Int32(invertNormalWheel ? -delta : delta)
    }

    public static func nextCursorPoint(current: CGPoint, dx: Int, dy: Int, displayBounds: [CGRect]) -> CGPoint {
        let candidate = CGPoint(x: current.x + CGFloat(dx), y: current.y + CGFloat(dy))
        return clamp(candidate, from: current, displayBounds: displayBounds)
    }

    static func clamp(_ candidate: CGPoint, from current: CGPoint, displayBounds: [CGRect]) -> CGPoint {
        if let rect = displayBounds.first(where: { $0.contains(candidate) }) {
            // Preserve fractional progress through a shared display edge.
            var point = candidate
            if point.x > rect.maxX - 1 && !displayBounds.contains(where: { $0.contains(CGPoint(x: rect.maxX, y: candidate.y)) }) {
                point.x = rect.maxX - 1
            }
            if point.y > rect.maxY - 1 && !displayBounds.contains(where: { $0.contains(CGPoint(x: candidate.x, y: rect.maxY)) }) {
                point.y = rect.maxY - 1
            }
            return point
        }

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
