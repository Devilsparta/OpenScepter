import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v1.2.0 HID 1:1 Wheel Detent & 3D Drum Physics")
struct V120WheelPrecisionAndPhysicsTests {
    // MARK: - 1. DeviceTelemetryMonitor.parseV2WheelDetent

    @Test("parseV2WheelDetent parses Form A (8-byte 0x02 prefix), Form B (7-byte stripped prefix), and blocks 0x03/0x04 crosstalk")
    func parseV2WheelDetentAllFormsAndAntiCrosstalk() {
        // Form A: 8-byte report with leading 0x02 [0x02, buttons, xLo, xHi, yLo, yHi, wheelInt8, panInt8]
        let rollDown1: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x00, UInt8(bitPattern: Int8(-1)), 0x00]
        let rollDown3: [UInt8] = [0x02, 0x00, 0x00, 0x00, 0x00, 0x00, UInt8(bitPattern: Int8(-3)), 0x00]
        let rollUp1: [UInt8]   = [0x02, 0x00, 0x00, 0x00, 0x00, 0x00, UInt8(bitPattern: Int8(1)), 0x00]
        let rollUp5: [UInt8]   = [0x02, 0x00, 0x00, 0x00, 0x00, 0x00, UInt8(bitPattern: Int8(5)), 0x00]
        let touchpadMove: [UInt8] = [0x02, 0x00, 0x12, 0x00, 0xF8, 0xFF, 0x00, 0x00]

        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: rollDown1) == 1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: rollDown3) == 1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x00, rawBytes: rollDown1) == 1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: rollUp1) == -1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: rollUp5) == -1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: touchpadMove) == nil)

        // Form B: 7-byte report with leading 0x02 stripped by macOS IOHID [buttons, xLo, xHi, yLo, yHi, wheelInt8, panInt8]
        let strippedDown: [UInt8] = [0x00, 0x00, 0x00, 0x00, 0x00, UInt8(bitPattern: Int8(-1)), 0x00]
        let strippedUp: [UInt8]   = [0x00, 0x00, 0x00, 0x00, 0x00, UInt8(bitPattern: Int8(2)), 0x00]
        let strippedZero: [UInt8] = [0x01, 0x04, 0x00, 0x02, 0x00, 0x00, 0x00]

        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: strippedDown) == 1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: strippedUp) == -1)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: strippedZero) == nil)

        // Anti-crosstalk: Report ID 0x03 (telemetry) and 0x04 (button gestures) MUST always return nil
        let batteryReport: [UInt8] = [0x03, 0x02, 0x08, 0x05, 0x01, 0x09, 0xFF, 0x00, 0x09, 0x00]
        let gestureReport: [UInt8] = [0x04, 0x02, 0x01, 0x01, 0x01, 0x01, 0xFE, 0x00, 0x00]
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x03, rawBytes: batteryReport) == nil)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x04, rawBytes: gestureReport) == nil)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x00, rawBytes: batteryReport) == nil)
        #expect(DeviceTelemetryMonitor.parseV2WheelDetent(reportID: 0x02, rawBytes: [0x02, 0x00, 0x00]) == nil)
    }

    // MARK: - 2. SwitcherScrollQuantizer

    @Test("SwitcherScrollQuantizer deduplicates CGEvent echoes after HID 0x02, keeps 0-drop rapid detents, filters momentum, and preserves trackpad remainder")
    func scrollQuantizerDedupMomentumRemainderAndReverse() {
        var q = SwitcherScrollQuantizer()

        // 1. Five rapid HID detents only 10ms apart -> strictly 5 steps, zero dropping
        var totalHIDSteps = 0
        for i in 0..<5 {
            totalHIDSteps += q.handleHIDWheelStep(1, now: 10.0 + Double(i) * 0.010, reverseDirection: false)
        }
        #expect(totalHIDSteps == 5)

        // 2. CGEvent echoes within 160ms of the last HID detent (t = 10.04) are 100% suppressed
        #expect(q.handleCGScrollEvent(delta: -1.0, isContinuous: false, now: 10.05) == 0)
        #expect(q.handleCGScrollEvent(delta: -18.0, isContinuous: true, now: 10.19) == 0)

        // After 160ms window expires (t = 10.25), CGEvent discrete wheel works 1:1
        #expect(q.handleCGScrollEvent(delta: -3.0, isContinuous: false, now: 10.25) == 1)
        #expect(q.handleCGScrollEvent(delta: 2.0, isContinuous: false, now: 10.26) == -1)

        // 3. Trackpad momentum coasting (momentumPhase != 0) is strictly ignored
        #expect(q.handleCGScrollEvent(delta: -25.0, isContinuous: true, scrollPhase: 0, momentumPhase: 4, now: 11.0) == 0)

        // 4. Continuous trackpad small increments (5pt + 5pt + 5pt = 15pt) cross 12pt threshold and keep 3pt remainder
        #expect(q.handleCGScrollEvent(delta: -5.0, isContinuous: true, scrollPhase: 1, momentumPhase: 0, now: 12.00) == 0)
        #expect(q.handleCGScrollEvent(delta: -5.0, isContinuous: true, scrollPhase: 4, momentumPhase: 0, now: 12.02) == 0)
        #expect(q.handleCGScrollEvent(delta: -5.0, isContinuous: true, scrollPhase: 4, momentumPhase: 0, now: 12.04) == 1)
        #expect(abs(q.scrollAccumulator - (-3.0)) < 0.0001)

        // Next -9pt adds to preserved -3pt remainder -> exact -12pt -> immediately advances +1
        #expect(q.handleCGScrollEvent(delta: -9.0, isContinuous: true, scrollPhase: 4, momentumPhase: 0, now: 12.06) == 1)
        #expect(abs(q.scrollAccumulator) < 0.0001)

        // 5. reverseSwitcherWheelDirection == true strictly flips direction across HID, discrete, and continuous
        #expect(q.handleHIDWheelStep(1, now: 15.0, reverseDirection: true) == -1)
        #expect(q.handleHIDWheelStep(-1, now: 15.01, reverseDirection: true) == 1)
        #expect(q.handleCGScrollEvent(delta: -1.0, isContinuous: false, now: 15.30, reverseDirection: true) == -1)
        #expect(q.handleCGScrollEvent(delta: -14.0, isContinuous: true, scrollPhase: 1, momentumPhase: 0, now: 16.0, reverseDirection: true) == -1)
    }

    // MARK: - 3. SwitcherViewModel 120Hz Drum Physics Engine

    @Test("SwitcherViewModel drum physics smoothly converges entrance, scrollPosition/velocity, and boundary spring bump then auto-sleeps")
    @MainActor
    func switcherViewModelContinuousPhysicsAndAutoSleep() {
        let vm = SwitcherViewModel()
        let now = Date()
        let sessions = [
            AgentSessionItem(sessionId: "s0", platform: .antigravity, title: "S0", lastModified: now, isRunning: true),
            AgentSessionItem(sessionId: "s1", platform: .codex, title: "S1", lastModified: now.addingTimeInterval(-10), isRunning: false),
            AgentSessionItem(sessionId: "s2", platform: .claudeCode, title: "S2", lastModified: now.addingTimeInterval(-20), isRunning: false)
        ]

        // 1. Entrance starts at 0.0 and smoothly converges to 1.0
        vm.present(mode: .aiSessions, initialSessions: sessions, animateEntrance: true)
        #expect(vm.entranceProgress == 0.0)
        #expect(vm.scrollPosition == 0.0)

        let dt = 1.0 / 120.0
        for _ in 0..<180 {
            vm.stepPhysics(dt: dt)
        }
        #expect(vm.entranceProgress == 1.0)
        #expect(vm.isPhysicsRunning == false)

        // 2. moveSelection(by: 1) smoothly monotonically transitions scrollPosition 0 -> 1 with positive mid-flight velocity
        vm.moveSelection(by: 1)
        #expect(vm.selectedIndex == 1)
        var prevPos = vm.scrollPosition
        var observedPositiveVelocity = false
        for _ in 0..<150 {
            vm.stepPhysics(dt: dt)
            #expect(vm.scrollPosition >= prevPos - 1e-9)
            if vm.scrollVelocity > 0.1 {
                observedPositiveVelocity = true
            }
            prevPos = vm.scrollPosition
        }
        #expect(observedPositiveVelocity == true)
        #expect(vm.scrollPosition == 1.0)
        #expect(vm.scrollVelocity == 0.0)
        #expect(vm.isPhysicsRunning == false)

        // 3. Boundary bump at top edge (index 0, moving -1) injects positive downward bump and decays cleanly to 0
        vm.moveSelection(by: -1)
        for _ in 0..<150 { vm.stepPhysics(dt: dt) }
        #expect(vm.selectedIndex == 0)

        vm.moveSelection(by: -1)
        var peakTopBump = 0.0
        for _ in 0..<180 {
            vm.stepPhysics(dt: dt)
            if vm.boundaryBumpOffset > peakTopBump {
                peakTopBump = vm.boundaryBumpOffset
            }
        }
        #expect(peakTopBump > 1.0)
        #expect(vm.boundaryBumpOffset == 0.0)
        #expect(vm.isPhysicsRunning == false)

        vm.dismiss()
        #expect(vm.isPhysicsRunning == false)
    }

    // MARK: - 4. AppConfig reverseSwitcherWheelDirection Persistence & Backward Compatibility

    @Test("AppConfig defaults reverseSwitcherWheelDirection to false, round-trips true, and decodes legacy JSON safely")
    func appConfigReverseWheelDirectionCompatibility() throws {
        let defaultCfg = AppConfig()
        #expect(defaultCfg.reverseSwitcherWheelDirection == false)

        var reversedCfg = AppConfig()
        reversedCfg.reverseSwitcherWheelDirection = true
        let encoded = try JSONEncoder().encode(reversedCfg)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: encoded)
        #expect(decoded.reverseSwitcherWheelDirection == true)

        let legacyJSON = """
        {
          "isEnabled": true,
          "triggerKeyCode": 64
        }
        """
        let decodedLegacy = try JSONDecoder().decode(AppConfig.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.reverseSwitcherWheelDirection == false)
    }
}
