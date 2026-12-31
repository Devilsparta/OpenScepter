import CoreGraphics
import Foundation
import Testing
@testable import OpenScepterCore

@Suite("WhisPrompt raw-input v1")
struct RawInputV1Tests {
    private typealias Edge = RawInputV1Parser.ButtonEdge
    private typealias Update = RawInputV1Parser.ParsedUpdate
    private typealias Synth = RawInputV1EventSynthesizer

    private func report(
        _ seq: UInt32, flags: UInt8 = 0, buttons: UInt8 = 0, session: UInt32 = 4, epoch: UInt32 = 7,
        x: Int32 = 0, y: Int32 = 0, wheel: Int16 = 0, edge: UInt32? = nil, edgeButtons: UInt8 = 0,
        touch: UInt8 = 0, edgeTouch: UInt8 = 0
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 64)
        func put<T: FixedWidthInteger>(_ value: T, at offset: Int) {
            for i in 0..<MemoryLayout<T>.size {
                bytes[offset + i] = UInt8(truncatingIfNeeded: value >> (8 * i))
            }
        }
        bytes[0...3] = [5, 1, flags, buttons]
        bytes[4] = touch
        put(session, at: 5)
        put(seq, at: 9)
        put(x, at: 17)
        put(y, at: 21)
        put(wheel, at: 25)
        if let edge {
            bytes[31] = 1
            put(edge, at: 32)
            bytes[54] = edgeButtons
            bytes[55] = edgeTouch
            put(edge, at: 56)
        }
        put(epoch, at: 60)
        return bytes
    }

    @Test func featureProbe() {
        #expect(RawInputV1.isSupportedFeatureResponse([6, 1]))
        #expect(RawInputV1.isSupportedFeatureResponse([6, 1] + Array(repeating: 0, count: 15)))
        for bytes: [UInt8] in [[], [6], [6, 0], [6, 2], [3, 2], [5, 1]] {
            #expect(!RawInputV1.isSupportedFeatureResponse(bytes))
        }
    }

    @Test func leaseBytes() {
        let token: UInt32 = 0xFEDCBA98
        let claim: [UInt8] = [6, 1, 1, 0, 0, 0x98, 0xBA, 0xDC, 0xFE, 0xB8, 0x0B, 0, 0, 0, 0, 0, 0]
        var renew = claim
        renew[2] = 2
        var release = claim
        release[2] = 3
        release[9...12] = [0, 0, 0, 0]
        #expect(RawInputV1.makeLeaseFeatureFrame(op: .claim, ownerToken: token) == claim)
        #expect(RawInputV1.makeLeaseFeatureFrame(op: .renew, ownerToken: token, leaseMs: 3000) == renew)
        #expect(RawInputV1.makeLeaseFeatureFrame(op: .release, ownerToken: token, leaseMs: .max) == release)
    }

    @Test func decodeWireLayout() throws {
        let bytes: [UInt8] = [
            5, 1, 0x10, 0x0B, 0x09,
            0x78, 0x56, 0x34, 0x12, 0x89, 0x67, 0x45, 0xF3, 0xAA, 0xBB, 0xCC, 0xDD,
            0xFE, 0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x12, 0x34, 0xFF, 0xFF, 0x34, 0x12, 0, 0x80,
            1, 1, 2, 3, 4, 5, 6, 7, 8,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 2,
            0x12, 0x34, 0x56, 0x78, 0xFE, 0xDC, 0xBA, 0x98
        ]
        let frame = try #require(RawInputV1Frame(reportID: 5, bytes: bytes))
        #expect(RawInputV1Frame(reportID: 0, bytes: bytes) == frame)
        #expect(RawInputV1Frame(reportID: 5, bytes: Array(bytes.dropFirst())) == frame)
        #expect(frame.flags == 0x10 && frame.buttonsPhysical == 11 && frame.buttonsTouch == 9)
        #expect(frame.session == 0x12345678 && frame.seq == 0xF3456789 && frame.timestampUs == 0xDDCCBBAA)
        #expect(frame.cumX == -2 && frame.cumY == 0x341200FF)
        #expect(frame.cumWheel == -1 && frame.cumPan == 0x1234 && frame.cumWheelRaw == .min)
        #expect(frame.edgeCount == 1 && frame.edgeSeq == 0x04030201 && frame.edgeTimestampUs == 0x08070605)
        #expect(frame.edgeButtonsPhysical == 4 && frame.edgeButtonsTouch == 2)
        #expect(frame.lastEdgeSeq == 0x78563412 && frame.epoch == 0x98BADCFE)
        var noEdge = bytes
        noEdge[31] = 0
        let empty = try #require(RawInputV1Frame(reportID: 5, bytes: noEdge))
        #expect(empty.edgeSeq == nil && empty.edgeButtonsPhysical == nil && empty.edgeTimestampUs == nil)
    }

    @Test func rejectInvalidReports() {
        let bytes = report(9)
        for invalid in [Array(bytes.dropLast()), Array(bytes.dropFirst(2)), bytes + [0], []] {
            #expect(RawInputV1Frame(reportID: 5, bytes: invalid) == nil)
        }
        #expect(RawInputV1Frame(reportID: 0, bytes: Array(bytes.dropFirst())) == nil)
        #expect(RawInputV1Frame(reportID: 4, bytes: bytes) == nil)
        for index in [0, 1, 31] {
            var invalid = bytes
            invalid[index] = 2
            #expect(RawInputV1Frame(reportID: 5, bytes: invalid) == nil)
        }
    }

    @Test func silentBaselinesAndResets() {
        var parser = RawInputV1Parser()
        func ingest(_ bytes: [UInt8]) -> Update? { parser.ingest(reportID: 5, bytes: bytes) }
        func silent(cancel: Bool = false, changed: Bool = false) -> Update {
            Update(buttonEdges: [], dx: 0, dy: 0, wheelDelta: 0,
                   isBaseline: !cancel, isCancelled: cancel, epochChanged: changed)
        }
        #expect(ingest(report(7, buttons: 3, x: 5, wheel: -3)) == silent())
        #expect(ingest(report(3, flags: 0x10, buttons: 4, x: 123, y: -8, wheel: 2, edge: 3)) == silent())
        let next = ingest(report(4, buttons: 4, x: 124, y: -9, wheel: 1, edge: 3, edgeButtons: 8))
        #expect(next == Update(buttonEdges: [], dx: 1, dy: -1, wheelDelta: -1,
                               isBaseline: false, isCancelled: false, epochChanged: false))
        #expect(ingest(report(0, buttons: 15, session: 9, x: 999)) == silent())
        #expect(ingest(report(0, buttons: 4, session: 9, epoch: 8, wheel: 12)) == silent(changed: true))
        #expect(ingest(report(1, flags: 0x18, epoch: 9)) == silent(cancel: true, changed: true))
        #expect(ingest(report(1, x: 12)) == silent())
        #expect(ingest(report(1, flags: 8)) == silent(cancel: true))
        #expect(ingest(report(2, epoch: 123)) == silent())
        parser.reset()
        #expect(ingest(report(0, buttons: 1, epoch: 8)) == silent())
    }

    @Test func buttonMasksAndFastTaps() {
        var parser = RawInputV1Parser()
        let buttons: [ScepterHardwareButton] = [.buttonC, .buttonB, .buttonA, .wheel]
        _ = parser.ingest(reportID: 5, bytes: report(0))
        for (index, button) in buttons.enumerated() {
            let seq = UInt32(index * 3 + 1)
            let mask = UInt8(1 << index)
            let down = Edge(button: button, isDown: true)
            let up = Edge(button: button, isDown: false)
            #expect(parser.ingest(reportID: 5, bytes: report(seq, buttons: mask))?.buttonEdges == [down])
            #expect(parser.ingest(reportID: 5, bytes: report(seq + 1))?.buttonEdges == [up])
            let tap = report(seq + 2, edge: seq, edgeButtons: mask)
            #expect(parser.ingest(reportID: 5, bytes: tap)?.buttonEdges == [down, up])
        }
        let all = parser.ingest(reportID: 5, bytes: report(15, buttons: 0xFF))
        #expect(all?.buttonEdges == buttons.map { Edge(button: $0, isDown: true) })
    }

    private typealias Touch = RawInputV1Parser.TouchButtonEdge

    @Test func touchMasksAndSharedEdgeSequence() {
        var parser = RawInputV1Parser()
        func ingest(_ bytes: [UInt8]) -> Update? { parser.ingest(reportID: 5, bytes: bytes) }
        let left = Touch(button: .left, isDown: true)
        let right = Touch(button: .right, isDown: true)
        let leftUp = Touch(button: .left, isDown: false)
        let rightUp = Touch(button: .right, isDown: false)
        #expect(ingest(report(0))?.touchButtonEdges == [])
        #expect(ingest(report(1, touch: 1))?.touchButtonEdges == [left])
        #expect(ingest(report(2, touch: 2))?.touchButtonEdges == [leftUp, right])
        #expect(ingest(report(3, touch: 0x80))?.touchButtonEdges == [rightUp])
        let tap = report(3, edge: 1, edgeTouch: 1)
        #expect(ingest(tap)?.touchButtonEdges == [left, leftUp])
        #expect(ingest(tap) == nil)
        #expect(ingest(report(4, edge: 1, edgeTouch: 1))?.touchButtonEdges == [])
        let shared = ingest(report(5, edge: 2, edgeButtons: 4, edgeTouch: 3))
        #expect(shared?.buttonEdges == [Edge(button: .buttonA, isDown: true), Edge(button: .buttonA, isDown: false)])
        #expect(shared?.touchButtonEdges == [left, right, leftUp, rightUp])
    }

    @Test func touchDiscontinuitiesAreSilent() {
        var parser = RawInputV1Parser()
        for bytes in [report(0, touch: 1), report(1, touch: 1), report(2, flags: 0x10, edge: 3, touch: 2, edgeTouch: 3),
                      report(3, touch: 2), report(4, session: 8, touch: 1), report(5, session: 8, epoch: 9, touch: 2),
                      report(6, flags: 8, session: 8, epoch: 9, touch: 3), report(7, touch: 1), report(8, touch: 1)] {
            #expect(parser.ingest(reportID: 5, bytes: bytes)?.touchButtonEdges == [])
        }
    }

    @Test func clickCountsDragPriorityAndRelease() {
        var state = RawInputV1TouchButtonState()
        func edge(_ button: RawInputV1Parser.TouchButton, _ down: Bool, _ now: Double, _ x: CGFloat = 0)
            -> RawInputV1TouchButtonState.Click? {
            state.handle(Touch(button: button, isDown: down), at: now, position: CGPoint(x: x, y: 0),
                         doubleClickInterval: 0.4)
        }
        #expect(state.moveEventType.type == .mouseMoved && state.moveEventType.button == .left)
        #expect(edge(.left, false, 0) == nil)
        for (i, expected) in [1, 2, 3, 1].enumerated() {
            let now = Double(i) * 0.1
            let click = edge(.left, true, now, CGFloat(i * 4))
            #expect(click?.clickState == Int64(expected))
            #expect(click?.downType == .leftMouseDown && click?.upType == .leftMouseUp)
            #expect(edge(.left, true, now) == nil)
            #expect(state.moveEventType.type == .leftMouseDragged && state.moveEventType.button == .left)
            #expect(edge(.left, false, now + 0.05, 50) == click)
        }
        #expect(edge(.left, true, 1, 12)?.clickState == 1)
        #expect(edge(.left, false, 1)?.clickState == 1)
        #expect(edge(.left, true, 1.1, 16.01)?.clickState == 1)
        #expect(edge(.left, false, 1.1)?.clickState == 1)
        let right = edge(.right, true, 1.2)
        #expect(right?.downType == .rightMouseDown && right?.upType == .rightMouseUp)
        #expect(state.moveEventType.type == .rightMouseDragged && state.moveEventType.button == .right)
        #expect(edge(.right, false, 1.25) == right)
        #expect(edge(.right, true, 1.3)?.clickState == 2)
        #expect(edge(.left, true, 1.4)?.clickState == 1)
        #expect(state.moveEventType.type == .leftMouseDragged)
        let releases = state.releaseAll()
        #expect(releases.map(\.button) == [.left, .right])
        #expect(releases.map(\.clickState) == [1, 2])
        #expect(state.moveEventType.type == .mouseMoved)
        #expect(state.releaseAll().isEmpty)
        #expect(edge(.left, true, 1.5)?.clickState == 1)
    }

    @MainActor @Test func touchDeliveryAndLeaseCleanup() {
        let monitor = DeviceTelemetryMonitor()
        monitor.updateOfficialClientStatus(false)
        monitor.configureRawInput(featureResponse: [6, 1]) { _ in true }
        var enabled = false
        var state = RawInputV1TouchButtonState()
        var batches: [[Touch]] = []
        var releases: [RawInputV1Parser.TouchButton] = []
        var movement: [Int] = []
        monitor.isTouchpadEnabled = { enabled }
        monitor.onRawTouchpadDelta = { dx, _ in movement.append(dx) }
        monitor.onRawTouchpadButtons = { edges in
            batches.append(edges)
            for edge in edges { _ = state.handle(edge, at: 0, position: .zero, doubleClickInterval: 0.5) }
        }
        monitor.onRawTouchpadReset = { releases += state.releaseAll().map(\.button) }
        func send(_ bytes: [UInt8]) { monitor.handleHIDInputReport(reportID: 5, bytes: bytes) }
        send(report(0))
        send(report(1, x: 1, edge: 1, edgeTouch: 1))
        #expect(batches.isEmpty && movement.isEmpty)
        enabled = true
        send(report(2, x: 1, edge: 2, edgeTouch: 2))
        #expect(batches == [[Touch(button: .right, isDown: true), Touch(button: .right, isDown: false)]])
        send(report(3, x: 3, touch: 1))
        #expect(movement == [2] && state.moveEventType.type == .leftMouseDragged)
        send(report(4, flags: 0x10))
        #expect(releases == [.left])
        send(report(5, touch: 2))
        send(report(6, session: 9))
        #expect(releases == [.left, .right])
        send(report(7, session: 9, touch: 3))
        monitor.setRawInputLeaseWanted(false)
        #expect(releases == [.left, .right, .left, .right])
        monitor.setRawInputLeaseWanted(true)
        send(report(8))
        send(report(9, touch: 1))
        monitor.stop()
        #expect(releases == [.left, .right, .left, .right, .left])
        #expect(state.moveEventType.type == .mouseMoved)
    }

    @MainActor @Test func cancelAndEpochRecoveryReleaseHeldTouch() {
        for interruption in [report(2, flags: 0x08), report(2, epoch: 8)] {
            let monitor = DeviceTelemetryMonitor()
            monitor.updateOfficialClientStatus(false)
            monitor.configureRawInput(featureResponse: [6, 1]) { _ in true }
            var state = RawInputV1TouchButtonState()
            var released: [RawInputV1Parser.TouchButton] = []
            monitor.onRawTouchpadButtons = { edges in
                for edge in edges { _ = state.handle(edge, at: 0, position: .zero, doubleClickInterval: 0.5) }
            }
            monitor.onRawTouchpadReset = { released += state.releaseAll().map(\.button) }
            monitor.handleHIDInputReport(reportID: 5, bytes: report(0))
            monitor.handleHIDInputReport(reportID: 5, bytes: report(1, touch: 3))
            monitor.handleHIDInputReport(reportID: 5, bytes: interruption)
            #expect(released == [.left, .right])
            #expect(state.moveEventType.type == .mouseMoved)
            monitor.stop()
            #expect(released == [.left, .right])
        }
    }

    private let display = CGRect(x: 0, y: 0, width: 2560, height: 1600)

    @Test func defaultGainCarriesSignedRemainders() {
        var scaler = RawInputV1PointerGainScaler()
        #expect(scaler.gain == RawInputV1PointerGain(gainX: 20_000, gainY: 12_500))
        for sign in [1, -1] {
            for step in 1...4 {
                let (x, y) = scaler.scale(dx: sign, dy: sign)
                #expect(x == 2 * sign)
                #expect(y == (step == 4 ? 2 : 1) * sign)
                #expect(scaler.remX == 0 && scaler.remY == Int64(step % 4 * sign * 2500))
            }
        }
        _ = scaler.scale(dx: 0, dy: -1)
        _ = scaler.scale(dx: 0, dy: 1)
        #expect(scaler.remY == 0)
        let (x, y) = scaler.scale(dx: 500, dy: -400)
        #expect(x == 1000 && y == -500)
    }

    @Test func calibratedGainChangesAndReset() {
        let custom = RawInputV1PointerGain(gainX: 5_000, gainY: 15_000)
        var scaler = RawInputV1PointerGainScaler(gain: custom)
        let first = scaler.scale(dx: 1, dy: -1)
        #expect(first.0 == 0 && first.1 == -1)
        scaler.updateGain(custom)
        #expect(scaler.remX == 5000 && scaler.remY == -5000)
        for bad in [RawInputV1PointerGain(gainX: 4999, gainY: 15_000),
                    RawInputV1PointerGain(gainX: 5000, gainY: 40_001)] {
            #expect(!bad.isValid)
            #expect(RawInputV1PointerGainScaler(gain: bad).gain == .default)
            scaler.updateGain(bad)
            #expect(scaler.gain == custom && scaler.remX == 5000 && scaler.remY == -5000)
        }
        let second = scaler.scale(dx: 1, dy: -1)
        #expect(second.0 == 1 && second.1 == -2)
        _ = scaler.scale(dx: 1, dy: -1)
        scaler.resetRemainders()
        #expect(scaler.gain == custom && scaler.remX == 0 && scaler.remY == 0)
        _ = scaler.scale(dx: 1, dy: -1)
        scaler.updateGain(.init(gainX: 40_000, gainY: 15_000))
        #expect(scaler.remX == 0 && scaler.remY == 0)
        let extreme = scaler.scale(dx: Int(Int32.min), dy: 2)
        #expect(extreme.0 == Int(Int32.min) * 4 && extreme.1 == 3)
    }

    private let gainResponse: [UInt8] = [
        3, 2, 1, 1, 0x15, 0xCD, 0xAB, 0, 5, 1, 2, 0x88, 0x13, 0x40, 0x9C, 0, 0, 0, 0
    ]

    @Test func pointerGainFeatureCodec() {
        let request = RawInputV1.makePointerGainGetRequest(sequence: 0xABCD)
        #expect(request == [3, 2, 1, 1, 0x15, 0xCD, 0xAB] + Array(repeating: 0, count: 57))
        let expected = RawInputV1PointerGain(gainX: 5000, gainY: 40_000)
        for mode: UInt8 in [1, 2] {
            var bytes = gainResponse
            bytes[9] = mode
            #expect(RawInputV1.parsePointerGainGetResponse(bytes, expectedSequence: 0xABCD) == .gain(expected))
            bytes += Array(repeating: 0, count: 45)
            #expect(RawInputV1.parsePointerGainGetResponse(bytes, expectedSequence: 0xABCD) == .gain(expected))
        }
    }

    @Test func pointerGainErrorsAndUnrelatedReplies() {
        func parse(_ bytes: [UInt8]) -> RawInputV1.PointerGainResponse {
            RawInputV1.parsePointerGainGetResponse(bytes, expectedSequence: 0xABCD)
        }
        for length in 0..<19 { #expect(parse(Array(gainResponse.prefix(length))) == .unmatched) }
        for index in [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 15, 16, 17, 18] {
            var bytes = gainResponse
            bytes[index] = 0xFF
            #expect(parse(bytes) == .unmatched)
        }
        for (index, value) in [(7, 3), (8, 4), (11, 0x87), (13, 0x41)] {
            var bytes = gainResponse
            bytes[index] = UInt8(value)
            #expect(parse(bytes) == .unsupported)
            bytes[5] = 0
            #expect(parse(bytes) == .unmatched)
        }
    }

    @Test func pointerGainQueryRetriesAndStopsEarly() {
        func run(_ responses: [[UInt8]], sendOK: Bool = true) -> (RawInputV1PointerGain?, [UInt32]) {
            var waits: [UInt32] = []
            var reads = 0
            let gain = RawPointerGainQuery().resolve(sequence: 0xABCD, send: { request in
                #expect(request == RawInputV1.makePointerGainGetRequest(sequence: 0xABCD))
                return sendOK
            }, read: {
                defer { reads += 1 }
                return reads < responses.count ? responses[reads] : []
            }, wait: { waits.append($0) })
            #expect(waits.count == reads)
            return (gain, waits)
        }
        var unrelated = gainResponse
        unrelated[6] = 0
        let success = run([[], unrelated, gainResponse])
        #expect(success.0 == RawInputV1PointerGain(gainX: 5000, gainY: 40_000))
        #expect(success.1 == [20_000, 25_000, 25_000])
        var unsupported = gainResponse
        unsupported[7] = 3
        let stopped = run([unsupported, gainResponse])
        #expect(stopped.0 == nil && stopped.1 == [20_000])
        let timeout = run([])
        #expect(timeout.0 == nil && timeout.1 == [20_000, 25_000, 25_000, 25_000])
        let failed = run([gainResponse], sendOK: false)
        #expect(failed.0 == nil && failed.1.isEmpty)
    }

    @Test func cancelledGainQueryStopsBeforeNextOperation() {
        for cancelAfter in 0...3 {
            let query = RawPointerGainQuery()
            var operations = 0
            func checkCancellation() {
                if operations == cancelAfter { query.cancel() }
            }
            checkCancellation()
            let result = query.resolve(sequence: 0xABCD, send: { _ in
                operations += 1
                checkCancellation()
                return true
            }, read: {
                operations += 1
                checkCancellation()
                return gainResponse
            }, wait: { _ in
                operations += 1
                checkCancellation()
            })
            #expect(operations == cancelAfter && result == nil)
        }
    }

    @Test func relativeMotionLeadAndTicks() {
        #expect(RawInputV1RelativeMotion.windowNs == 8_000_000)
        #expect(RawInputV1RelativeMotion.leadNs == 2_000_000)
        for sign in [1, -1] {
            var motion = RawInputV1RelativeMotion()
            let lead = motion.push(dx: 8 * sign, dy: 4 * sign, nowNs: 10)
            #expect(lead.0 == 2 * sign && lead.1 == sign)
            for offset: UInt64 in [2_000_000, 4_000_000, 6_000_000] {
                #expect(motion.hasPending)
                let step = motion.tick(nowNs: 10 + offset)
                #expect(step.0 == 2 * sign && step.1 == sign)
            }
            #expect(!motion.hasPending && motion.progressNs == 0)
            let idle = motion.tick(nowNs: 10_000_000)
            #expect(idle.0 == 0 && idle.1 == 0)
        }
    }

    @Test func relativeMotionSmallStepAndPointerAnchor() {
        var tracker = RawInputV1PointerTracker()
        let origin = CGPoint(x: 20, y: 15)
        tracker.syncPosition(at: 0, observedSystemLocation: origin)
        var motion = RawInputV1RelativeMotion()
        let lead = motion.push(dx: 1, dy: -1, nowNs: 0)
        #expect(lead.0 == 0 && lead.1 == 0 && motion.hasPending)
        #expect(tracker.position == origin && tracker.lastPostedPoint == nil)
        #expect(!tracker.needsSystemResync(at: 0.002))
        let partial = motion.tick(nowNs: 5_999_999)
        #expect(partial.0 == 0 && partial.1 == 0)
        let (x, y) = motion.tick(nowNs: 6_000_000)
        #expect(x == 1 && y == -1 && !motion.hasPending)
        let point = tracker.applyStep(dx: x, dy: y, at: 0.006, observedSystemLocation: nil, displayBounds: [display])
        #expect(point == CGPoint(x: 21, y: 14))
    }

    @Test func relativeMotionReplacesWindowAndFlushesExactly() {
        var motion = RawInputV1RelativeMotion()
        let first = motion.push(dx: -9, dy: 7, nowNs: 0)
        #expect(first.0 == -2 && first.1 == 1)
        let second = motion.push(dx: 2, dy: -15, nowNs: 1_000_000)
        #expect(second.0 == -1 && second.1 == -2)
        let tail = motion.flush()
        #expect(tail.0 == -4 && tail.1 == -7 && !motion.hasPending)
        #expect(first.0 + second.0 + tail.0 == -7 && first.1 + second.1 + tail.1 == -8)
        let empty = motion.flush()
        #expect(empty.0 == 0 && empty.1 == 0)
        _ = motion.push(dx: 8, dy: -4, nowNs: 0)
        let cancel = motion.push(dx: -6, dy: 3, nowNs: 200)
        #expect(cancel.0 == 0 && cancel.1 == 0 && !motion.hasPending)
        _ = motion.push(dx: 12, dy: 9, nowNs: 0)
        motion.reset()
        let dropped = motion.flush()
        #expect(dropped.0 == 0 && dropped.1 == 0 && !motion.hasPending)
    }

    @Test func relativeMotionRejectsBackwardProgressAndSaturates() {
        var motion = RawInputV1RelativeMotion()
        _ = motion.push(dx: 8, dy: -8, nowNs: 100)
        _ = motion.tick(nowNs: 4_000_100)
        for time: UInt64 in [2_000_100, 99, 4_000_100] {
            let step = motion.tick(nowNs: time)
            #expect(step.0 == 0 && step.1 == 0 && motion.progressNs == 6_000_000)
        }
        let end = motion.tick(nowNs: .max)
        #expect(end.0 == 2 && end.1 == -2 && !motion.hasPending)
    }

    @Test func pointerResyncAndButtonPlacement() throws {
        #expect(RawInputV1PointerTracker.idleResyncSeconds == 0.120)
        #expect(RawInputV1PointerTracker.externalMoveResyncDistance == 4)
        var tracker = RawInputV1PointerTracker()
        #expect(tracker.needsSystemResync(at: 0))
        let target = tracker.applyStep(dx: 20, dy: 0, at: 0, observedSystemLocation: .zero,
                                       displayBounds: [display])
        let first = try #require(target)
        #expect(first.x == 20 && tracker.lastPostedPoint == first)
        #expect(!tracker.needsSystemResync(at: 0.008))
        #expect(!tracker.needsSystemResync(at: 0.120))
        #expect(tracker.needsSystemResync(at: 0.121))
        #expect(tracker.buttonLocation(at: 0.010, observedSystemLocation: CGPoint(x: 24, y: 0)) == first)
        let moved = CGPoint(x: 24.1, y: 0)
        #expect(tracker.buttonLocation(at: 0.020, observedSystemLocation: moved) == moved)
        let external = tracker.applyStep(dx: 1, dy: 0, at: 0.028, observedSystemLocation: CGPoint(x: 10, y: 10),
                                         displayBounds: [display])
        #expect(external == CGPoint(x: 11, y: 10))
        let resumed = tracker.applyStep(dx: 1, dy: 0, at: 0.149, observedSystemLocation: .zero, displayBounds: [display])
        #expect(resumed == CGPoint(x: 1, y: 0))
        #expect(tracker.buttonLocation(at: 0.3, observedSystemLocation: .zero) == .zero)
        tracker.reset()
        #expect(tracker.position == nil && tracker.lastPostedPoint == nil && tracker.lastEventTimestamp == nil)
        #expect(tracker.needsSystemResync(at: 0.301))
    }

    @Test func pointerCrossesSeamAndClampsOuterEdges() {
        let bounds = [CGRect(x: -100, y: 0, width: 100, height: 100), display]
        var tracker = RawInputV1PointerTracker()
        _ = tracker.applyStep(dx: 1, dy: 0, at: 0, observedSystemLocation: CGPoint(x: -1, y: 5), displayBounds: bounds)
        _ = tracker.applyStep(dx: 1, dy: 0, at: 0.008, observedSystemLocation: nil, displayBounds: bounds)
        #expect(tracker.position == CGPoint(x: 1, y: 5))
        _ = tracker.applyStep(dx: -1, dy: 0, at: 0.016, observedSystemLocation: nil, displayBounds: bounds)
        #expect(tracker.position == CGPoint(x: 0, y: 5))
        _ = tracker.applyStep(dx: -1, dy: 0, at: 0.020, observedSystemLocation: nil, displayBounds: bounds)
        #expect(tracker.position == CGPoint(x: -1, y: 5))
        _ = tracker.applyStep(dx: -200, dy: -20, at: 0.024, observedSystemLocation: nil, displayBounds: bounds)
        #expect(tracker.position == CGPoint(x: -100, y: 0))
        _ = tracker.applyStep(dx: 1, dy: 1, at: 1, observedSystemLocation: CGPoint(x: 2559, y: 1599), displayBounds: bounds)
        #expect(tracker.position == CGPoint(x: 2559, y: 1599))
    }

    @Test func sequenceAndCounterWrap() {
        var parser = RawInputV1Parser()
        _ = parser.ingest(reportID: 5, bytes: report(.max, x: .max, y: .min, wheel: .max))
        let wrapped = report(0, x: .min, y: .max, wheel: .min)
        let next = parser.ingest(reportID: 5, bytes: Array(wrapped.dropFirst()))
        #expect(next?.dx == 1 && next?.dy == -1 && next?.wheelDelta == 1)
        #expect(parser.ingest(reportID: 5, bytes: wrapped) == nil)
        #expect(parser.ingest(reportID: 5, bytes: report(.max, buttons: 8)) == nil)
        let back = parser.ingest(reportID: 5, bytes: report(1, x: .max, y: .min, wheel: .max))
        #expect(back?.dx == -1 && back?.dy == 1 && back?.wheelDelta == -1)
    }

    @Test func newEdgeOverridesSequenceDedupeOnlyOnce() {
        var parser = RawInputV1Parser()
        _ = parser.ingest(reportID: 5, bytes: report(10, edge: .max))
        let tap = report(10, edge: 0, edgeButtons: 4)
        #expect(parser.ingest(reportID: 5, bytes: tap)?.buttonEdges.count == 2)
        #expect(parser.ingest(reportID: 5, bytes: tap) == nil)
        let repeated = report(11, buttons: 2, edge: 0, edgeButtons: 4)
        #expect(parser.ingest(reportID: 5, bytes: repeated)?.buttonEdges == [Edge(button: .buttonB, isDown: true)])
        let staleWithEdge = report(9, buttons: 2, edge: 1, edgeButtons: 0)
        #expect(parser.ingest(reportID: 5, bytes: staleWithEdge)?.buttonEdges.count == 2)
    }

    private final class Gestures {
        let clock = MockHotkeyScheduler()
        let classifier: RawInputV1GestureClassifier
        var events: [ScepterKeyGestureEvent] = []
        var gestures: [ScepterHardwareGesture] { events.map(\.gesture) }

        init() {
            classifier = RawInputV1GestureClassifier(scheduler: clock)
            classifier.onGesture = { [weak self] event in self?.events.append(event) }
        }

        func down(_ button: ScepterHardwareButton = .buttonA) { classifier.handle(button: button, isDown: true) }
        func up(_ button: ScepterHardwareButton = .buttonA) { classifier.handle(button: button, isDown: false) }
    }

    @Test func triggerHoldAndRelease() {
        let g = Gestures()
        g.up()
        g.down()
        g.down()
        #expect(g.gestures == [.trigger])
        g.clock.advance(byMs: 259)
        #expect(g.gestures == [.trigger])
        g.clock.advance(byMs: 1)
        #expect(g.gestures == [.trigger, .longStart])
        g.up()
        g.up()
        g.clock.advance(byMs: 500)
        #expect(g.gestures == [.trigger, .longStart, .longEnd])
        #expect(g.events.map(\.sequence) == [1, 2, 3])
        #expect(g.events.allSatisfy { $0.button == .buttonA && !$0.isSynthetic })
    }

    @Test func immediateTapEvaluatesGateAtRelease() {
        let g = Gestures()
        g.down()
        g.up()
        g.down()
        g.classifier.shouldEmitImmediateSingleTap = { $0 == .buttonA }
        g.up()
        #expect(g.gestures == [.trigger, .trigger, .single])
        g.clock.advance(byMs: 500)
        #expect(g.events.count == 3)
    }

    @Test func delayedSingleAndDouble() {
        let g = Gestures()
        g.down()
        g.up()
        g.clock.advance(byMs: 219)
        #expect(g.gestures == [.trigger])
        g.clock.advance(byMs: 1)
        #expect(g.gestures == [.trigger, .single])
        g.down()
        g.up()
        g.clock.advance(byMs: 219)
        g.down()
        g.up()
        #expect(g.gestures == [.trigger, .single, .trigger, .trigger, .double])
        g.clock.advance(byMs: 500)
        #expect(g.events.count == 5)
    }

    @Test func customHoldCancelsOnlyItsOwnPendingTap() {
        let g = Gestures()
        g.classifier.holdThresholdSeconds = 0.15
        g.down()
        g.up()
        g.down(.buttonB)
        g.up(.buttonB)
        g.down()
        g.clock.advance(byMs: 150)
        #expect(g.gestures == [.trigger, .trigger, .trigger, .longStart])
        g.clock.advance(byMs: 70)
        #expect(g.events.last?.button == .buttonB && g.events.last?.gesture == .single)
        #expect(g.events.count == 5)
    }

    @Test func cancellationDropsAllTimersAndPreservesSequence() {
        let g = Gestures()
        g.down()
        g.up()
        g.down(.wheel)
        g.classifier.cancelAll()
        g.up(.wheel)
        g.clock.advance(byMs: 1000)
        #expect(g.gestures == [.trigger, .trigger])
        g.down(.wheel)
        g.clock.advance(byMs: 260)
        g.classifier.cancelAll()
        g.up(.wheel)
        #expect(g.gestures == [.trigger, .trigger, .trigger, .longStart])
        #expect(g.events.last?.sequence == 4)
    }

    @Test func wheelPolarity() {
        for delta in [-1, 1, -2, 4, 0] {
            #expect(Synth.wheelScrollLines(delta: delta, invertNormalWheel: false) == Int32(delta))
            #expect(Synth.wheelScrollLines(delta: delta, invertNormalWheel: true) == Int32(-delta))
        }
    }

    @Test func cursorClampingAndCrossing() {
        let left = CGRect(x: -100, y: -20, width: 100, height: 90)
        let right = CGRect(x: 0, y: 0, width: 200, height: 160)
        func move(_ x: Int, _ y: Int, _ dx: Int, _ dy: Int) -> CGPoint {
            Synth.nextCursorPoint(current: CGPoint(x: x, y: y), dx: dx, dy: dy, displayBounds: [left, right])
        }
        #expect(move(2, 10, -5, -2) == CGPoint(x: -3, y: 8))
        #expect(move(-1, 10, 1, 2) == CGPoint(x: 0, y: 12))
        #expect(move(3, 100, -10, 100) == CGPoint(x: 0, y: 159))
        #expect(move(-95, -10, -30, -25) == CGPoint(x: -100, y: -20))
        #expect(move(180, 100, 30, 0) == CGPoint(x: 199, y: 100))
        #expect(move(230, 180, -20, -10) == CGPoint(x: 199, y: 159))
        #expect(Synth.nextCursorPoint(current: .zero, dx: 7, dy: 5, displayBounds: []) == .zero)
    }

    @Test func renewalRecoveryAndDisconnect() {
        let clock = MockHotkeyScheduler()
        var writes: [[UInt8]] = []
        var resets = 0
        let lease = RawInputV1Lease(scheduler: clock, uptime: { Double(clock.currentTimeMs) / 1000 },
                                    send: { writes.append($0); return true }, resetInput: { resets += 1 })
        lease.start()
        lease.start()
        clock.advance(byMs: 999)
        #expect(writes.map { $0[2] } == [1])
        clock.advance(byMs: 1001)
        #expect(writes.map { $0[2] } == [1, 2, 2])
        lease.recover()
        lease.recover()
        lease.recover()
        clock.advance(byMs: 499)
        #expect(writes.count == 4 && !lease.isClaimed)
        clock.advance(byMs: 1)
        #expect(lease.isClaimed)
        clock.advance(byMs: 1000)
        lease.stop()
        lease.stop()
        clock.advance(byMs: 5000)
        #expect(writes.map { $0[2] } == [1, 2, 2, 1, 1, 2, 3])
        #expect(resets == 3)
        let token = writes[0][5...8]
        #expect(token.contains { $0 != 0 })
        #expect(writes.allSatisfy { $0[5...8] == token })
        lease.start()
        lease.recover()
        lease.stop(disconnected: true)
        clock.advance(byMs: 5000)
        #expect(writes.count == 8 && !lease.isClaimed)
    }

    @Test func failedWritesRetryAndReleaseCancelsReclaim() {
        let clock = MockHotkeyScheduler()
        var ops: [UInt8] = []
        let lease = RawInputV1Lease(scheduler: clock, uptime: { Double(clock.currentTimeMs) / 1000 },
                                    send: { ops.append($0[2]); return ops.count > 1 && $0[2] != 2 },
                                    resetInput: {})
        lease.start()
        #expect(!lease.isClaimed)
        clock.advance(byMs: 1000)
        #expect(lease.isClaimed)
        clock.advance(byMs: 1000)
        #expect(ops == [1, 1, 2, 1])
        lease.recover()
        lease.stop()
        clock.advance(byMs: 3000)
        #expect(ops == [1, 1, 2, 1, 3])
    }

    @MainActor @Test func leaseGatesAndOverlappingSuspensions() {
        let monitor = DeviceTelemetryMonitor()
        monitor.updateOfficialClientStatus(false)
        monitor.setRawInputLeaseWanted(false)
        var ops: [UInt8] = []
        monitor.configureRawInput(featureResponse: [6, 1]) { ops.append($0[2]); return true }
        #expect(monitor.isRawInputV1Active && ops.isEmpty)
        monitor.setRawInputLeaseWanted(true)
        monitor.setRawInputLeaseWanted(true)
        monitor.updateOfficialClientStatus(true)
        monitor.setRawInputLeaseWanted(true)
        #expect(ops == [1, 3])
        monitor.updateOfficialClientStatus(false)
        monitor.suspend(.lock)
        monitor.suspend(.system)
        monitor.resume(.system)
        #expect(ops == [1, 3, 1, 3])
        monitor.resume(.lock)
        monitor.updateOfficialClientStatus(false)
        monitor.setRawInputLeaseWanted(false)
        #expect(ops == [1, 3, 1, 3, 1, 3])
        monitor.setRawInputLeaseWanted(true)
        monitor.releaseHostPowerLeases()
        monitor.setRawInputLeaseWanted(true)
        monitor.stop()
        #expect(ops == [1, 3, 1, 3, 1, 3, 1, 3, 1, 3])
        #expect(!monitor.isRawInputV1Active)
    }

    @MainActor @Test func dualFirmwareRouting() {
        let monitor = DeviceTelemetryMonitor()
        monitor.updateOfficialClientStatus(false)
        let gesture: [UInt8] = [4, 2, 2, 1, 7, 0, 0, 0, 0, 0, 0, 0, 0]
        let battery: [UInt8] = [3, 2, 8, 5, 1, 1, 0, 0, 9, 0, 2, 88, 1, 0, 0, 0, 0, 0x18, 0x10]
        var gestures: [ScepterHardwareGesture] = []
        monitor.onHardwareGesture = { gestures.append($0.gesture) }
        monitor.configureRawInput(featureResponse: [6, 0]) { _ in Issue.record("Unexpected feature write"); return false }
        #expect(!monitor.isRawInputV1Active)
        monitor.handleHIDInputReport(reportID: 5, bytes: report(1))
        monitor.handleHIDInputReport(reportID: 5, bytes: report(2, buttons: 4))
        monitor.handleHIDInputReport(reportID: 4, bytes: gesture)
        monitor.handleHIDInputReport(reportID: 3, bytes: battery)
        #expect(gestures == [.single] && monitor.telemetry.battery?.percent == 88)
        monitor.configureRawInput(featureResponse: [6, 1]) { _ in true }
        monitor.handleHIDInputReport(reportID: 4, bytes: gesture)
        var next = battery
        next[11] = 73
        monitor.handleHIDInputReport(reportID: 3, bytes: Array(next.dropFirst()))
        #expect(gestures == [.single] && monitor.telemetry.battery?.percent == 73)
        monitor.stop()
    }

    @MainActor @Test func legacyWheelIsExclusiveToProtocolV2() async {
        let monitor = DeviceTelemetryMonitor()
        monitor.updateOfficialClientStatus(false)
        var steps: [Int] = []
        monitor.isWheelCaptureActive = { true }
        monitor.onHardwareWheelStep = { steps.append($0) }
        monitor.handleHIDInputReport(reportID: 2, bytes: [2, 0, 0, 0, 0, 0, 255, 0])
        monitor.handleHIDInputReport(reportID: 2, bytes: [0, 0, 0, 0, 0, 1, 0])
        monitor.configureRawInput(featureResponse: [6, 1]) { _ in true }
        monitor.handleHIDInputReport(reportID: 2, bytes: [2, 0, 0, 0, 0, 0, 255, 0])
        // Legacy steps are delivered asynchronously on the main queue.
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        #expect(steps == [1, -1])
        monitor.stop()
    }

    @MainActor @Test func rawDiscontinuitiesClearPendingGestures() {
        let monitor = DeviceTelemetryMonitor()
        monitor.updateOfficialClientStatus(false)
        var resets = 0
        var gestures: [ScepterHardwareGesture] = []
        var writes: [UInt8] = []
        monitor.onRawInputReset = { resets += 1 }
        monitor.onHardwareGesture = { gestures.append($0.gesture) }
        monitor.configureRawInput(featureResponse: [6, 1]) { writes.append($0[2]); return true }
        monitor.handleHIDInputReport(reportID: 5, bytes: report(1))
        monitor.handleHIDInputReport(reportID: 5, bytes: report(2, buttons: 4))
        monitor.handleHIDInputReport(reportID: 5, bytes: report(1, session: 5))
        #expect(gestures == [.trigger] && resets == 1)
        monitor.handleHIDInputReport(reportID: 5, bytes: report(2, buttons: 4, session: 5))
        monitor.handleHIDInputReport(reportID: 5, bytes: report(3, flags: 8, session: 5))
        #expect(gestures == [.trigger, .trigger] && resets == 2)
        monitor.setRawInputLeaseWanted(false)
        monitor.setRawInputLeaseWanted(true)
        monitor.handleHIDInputReport(reportID: 5, bytes: report(1))
        monitor.handleHIDInputReport(reportID: 5, bytes: report(2, buttons: 2, epoch: 8))
        #expect(resets == 4 && gestures.count == 2)
        #expect(writes == [1, 3, 1])
        monitor.stop()
    }

    @MainActor @Test func motionFlushPrecedesBothWheelRoutes() {
        let monitor = DeviceTelemetryMonitor()
        monitor.updateOfficialClientStatus(false)
        monitor.configureRawInput(featureResponse: [6, 1]) { _ in true }
        defer { monitor.stop() }
        var motion = RawInputV1RelativeMotion()
        var order: [String] = []
        monitor.onBeforeRawWheelEvent = {
            let step = motion.flush()
            #expect(step.0 == 6 && step.1 == 3)
            order.append("flush")
        }
        monitor.onHardwareWheelStep = { _ in order.append("captured") }
        monitor.postRawWheelEvent = { _ in order.append("desktop") }
        monitor.handleHIDInputReport(reportID: 5, bytes: report(0))
        for seq: UInt32 in [1, 2] {
            monitor.isWheelCaptureActive = { seq == 1 }
            _ = motion.push(dx: 8, dy: 4, nowNs: 0)
            monitor.handleHIDInputReport(reportID: 5, bytes: report(seq, wheel: Int16(seq)))
            #expect(!motion.hasPending)
        }
        monitor.handleHIDInputReport(reportID: 5, bytes: report(3, x: 1, wheel: 2))
        #expect(order == ["flush", "captured", "flush", "desktop"])
    }

    @MainActor @Test func rawGesturesWheelTouchpadAndEventTap() throws {
        let monitor = DeviceTelemetryMonitor()
        defer { monitor.stop() }
        monitor.updateOfficialClientStatus(false)
        monitor.configureRawInput(featureResponse: [6, 1]) { _ in true }
        var events: [ScepterKeyGestureEvent] = []
        var captured: [Int] = []
        var movements: [CGPoint] = []
        var wheels: [CGEvent] = []
        monitor.shouldEmitImmediateSingleTap = { _ in true }
        monitor.onHardwareGesture = { events.append($0) }
        monitor.isWheelCaptureActive = { true }
        monitor.onHardwareWheelStep = { captured.append($0) }
        monitor.onRawTouchpadDelta = { movements.append(CGPoint(x: $0, y: $1)) }
        monitor.postRawWheelEvent = { wheels.append($0) }
        let token = monitor.lastGestureToken
        monitor.handleHIDInputReport(reportID: 0, bytes: report(0, flags: 0x10, x: 7, y: 4, wheel: 1))
        #expect(monitor.telemetry.isHandsetOnline == nil && movements.isEmpty && captured.isEmpty)
        let tap = report(1, x: 4, y: 10, wheel: -1, edge: 1, edgeButtons: 4)
        monitor.handleHIDInputReport(reportID: 5, bytes: Array(tap.dropFirst()))
        #expect(events.map(\.gesture) == [.trigger, .single])
        #expect(monitor.lastGestureEvent == events.last && monitor.lastGestureToken != token)
        #expect(monitor.telemetry.isReceiverConnected && monitor.telemetry.isHandsetOnline == true)
        #expect(monitor.shouldQueryHandsetBattery(at: Date()))
        #expect(captured == [-2] && wheels.isEmpty)
        monitor.isWheelCaptureActive = { false }
        monitor.shouldInvertNormalWheel = { true }
        monitor.isTouchpadEnabled = { false }
        monitor.handleHIDInputReport(reportID: 5, bytes: report(2))
        #expect(movements == [CGPoint(x: -3, y: 6)])
        let wheel = try #require(wheels.first)
        let sender = try #require(WhisPromptWheelSource.senderField)
        #expect(wheel.getIntegerValueField(sender) == 0)
        #expect(wheel.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -1)
        let interceptor = HotkeyInterceptor()
        interceptor.isReverseNormalWheelEnabled = { true }
        interceptor.normalWheelSource = WhisPromptWheelSource { _ in true }
        #expect(interceptor.handleCGEvent(type: .scrollWheel, event: wheel) != nil)
        #expect(wheel.getIntegerValueField(.scrollWheelEventDeltaAxis1) == -1)

        monitor.updateOfficialClientStatus(true)
        monitor.handleHIDInputReport(reportID: 5, bytes: report(3, buttons: 4, wheel: 1))
        monitor.updateOfficialClientStatus(false)
        monitor.handleHIDInputReport(reportID: 5, bytes: report(4, buttons: 4, wheel: 2))
        monitor.setRawInputLeaseWanted(false)
        monitor.handleHIDInputReport(reportID: 5, bytes: report(5, buttons: 1, wheel: 3))
        #expect(events.count == 2 && wheels.count == 1)
    }
}
