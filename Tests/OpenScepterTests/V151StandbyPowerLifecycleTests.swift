import Foundation
import Testing
@testable import OpenScepterCore

@Suite("v1.5.1 handset standby and power leases")
struct V151StandbyPowerLifecycleTests {
    private typealias Monitor = DeviceTelemetryMonitor

    @Test("Receiver keepalive and release use a reserved byte and never request wake")
    func keepaliveFrames() {
        let active: [UInt8] = [
            0x03, 0x02, 0x01, 0x02, 0x02, 0xCD, 0xAB, 0x00, 0x02, 0x00,
            0x01, 0x00, 0, 0, 0, 0, 0, 0, 0
        ]
        let release: [UInt8] = [
            0x03, 0x02, 0x01, 0x02, 0x02, 0xCD, 0xAB, 0x00, 0x02, 0x00,
            0x00, 0x00, 0, 0, 0, 0, 0, 0, 0
        ]
        #expect(Monitor.makeV2HostKeepaliveFrame(sequence: 0xABCD) == active)
        #expect(Monitor.makeV2HostKeepaliveFrame(active: true, sequence: 0xABCD) == active)
        #expect(Monitor.makeV2HostKeepaliveFrame(active: false, sequence: 0xABCD) == release)
        #expect(Monitor.makeV2HostKeepaliveReleaseFrame(sequence: 0xABCD) == release)
    }

    @Test("An RF read needs recent evidence of activity and no offline indication")
    func awakeWindow() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        func allows(_ online: Bool?, age: TimeInterval?) -> Bool {
            Monitor.shouldAllowHandsetBatteryRead(
                isHandsetOnline: online,
                lastHandsetActivityAt: age.map { now.addingTimeInterval(-$0) },
                now: now
            )
        }
        #expect(Monitor.handheldAwakeWindowSeconds == 5.0)
        #expect(!allows(false, age: 0))
        #expect(!allows(true, age: nil))
        #expect(!allows(nil, age: nil))
        #expect(!allows(true, age: -0.001))
        #expect(allows(true, age: 0))
        #expect(allows(nil, age: 1))
        #expect(allows(true, age: 4.999))
        #expect(!allows(true, age: 5))
        #expect(!allows(true, age: 90))
        #expect(!Monitor.shouldAllowHandsetBatteryRead(
            isHandsetOnline: true, lastHandsetActivityAt: now, now: now, awakeWindow: 0
        ))
    }

    private func notify(_ target: UInt8, _ field: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let header: [UInt8] = [0x03, 0x02, target, 0x05, field, 0, 0, 0, UInt8(payload.count), 0]
        return header + payload + Array(repeating: 0, count: 9 - payload.count)
    }

    @Test("going_down preserves every firmware reason, including deep sleep (no keepalive)")
    func goingDown() {
        // Keep the raw reason byte independent of firmware-specific text labels.
        for reason in UInt8.min...UInt8.max {
            let frame = notify(0x01, 0x05, [reason])
            #expect(Monitor.parseV2Frame(frame) == .handsetGoingDown(reasonCode: reason))
        }
        let extended = notify(0x01, 0x05, [0x03, 0xAA])
        #expect(Monitor.parseV2Frame(Array(extended.dropFirst())) == .handsetGoingDown(reasonCode: 0x03))
    }

    @Test("booted and both imu_activity states parse with or without the report ID")
    func wakeNotifications() {
        let cases: [([UInt8], V2TelemetryEvent)] = [
            (notify(0x01, 0x06, Array(1...9)), .handsetBooted),
            (notify(0x09, 0x02, [0x01]), .handsetActivity(isActive: true)),
            (notify(0x09, 0x02, [0x02]), .handsetActivity(isActive: false))
        ]
        for (frame, expected) in cases {
            #expect(Monitor.parseV2Frame(frame) == expected)
            #expect(Monitor.parseV2Frame(Array(frame.dropFirst())) == expected)
        }
    }

    @Test("Malformed notifications and read replies cannot open the awake window")
    func invalidPowerEvents() {
        for frame in [
            notify(0x01, 0x05, []), notify(0x01, 0x06, Array(1...8)),
            notify(0x09, 0x02, [0]), notify(0x09, 0x02, [3]),
            notify(0x09, 0x02, [1, 2]), notify(0x01, 0x02, [1])
        ] {
            #expect(Monitor.parseV2Frame(frame) == nil)
        }
        for var frame in [notify(1, 5, [1]), notify(1, 6, Array(1...9)), notify(9, 2, [1])] {
            frame[3] = 0x01
            #expect(Monitor.parseV2Frame(frame) == nil)
        }
    }

    @MainActor @Test("Power transitions close and reopen the battery gate without polling")
    func telemetryLifecycle() {
        let monitor = Monitor()
        let now = Date(timeIntervalSinceReferenceDate: 100)
        #expect(!monitor.shouldQueryHandsetBattery(at: now))
        monitor.applyTelemetryEvent(.handsetBooted, now: now)
        #expect(monitor.telemetry.isHandsetOnline == true)
        #expect(monitor.shouldQueryHandsetBattery(at: now))
        monitor.applyTelemetryEvent(.handsetGoingDown(reasonCode: 3), now: now)
        #expect(monitor.telemetry.isHandsetOnline == false)
        #expect(!monitor.shouldQueryHandsetBattery(at: now))
        for active in [true, false] {
            monitor.applyTelemetryEvent(.handsetActivity(isActive: active), now: now)
            #expect(monitor.telemetry.isHandsetOnline == true)
            #expect(monitor.shouldQueryHandsetBattery(at: now))
            monitor.applyTelemetryEvent(.linkState(isOnline: false), now: now)
            #expect(!monitor.shouldQueryHandsetBattery(at: now))
        }
        monitor.applyTelemetryEvent(.linkState(isOnline: true), now: now)
        #expect(monitor.shouldQueryHandsetBattery(at: now))
        monitor.applyTelemetryEvent(.deviceString(field: 3, value: "version"), now: now.addingTimeInterval(4))
        #expect(!monitor.shouldQueryHandsetBattery(at: now.addingTimeInterval(5)))
    }

    @MainActor @Test("Fresh battery telemetry suppresses duplicate reads for three seconds")
    func batteryCooldown() {
        let monitor = Monitor()
        let now = Date(timeIntervalSinceReferenceDate: 100)
        let battery = BatteryTelemetry(percent: 65, isCharging: false, rawState: 1)
        monitor.applyTelemetryEvent(.battery(battery), now: now)
        #expect(monitor.telemetry.battery == battery)
        #expect(!monitor.shouldQueryHandsetBattery(at: now.addingTimeInterval(2.999)))
        #expect(monitor.shouldQueryHandsetBattery(at: now.addingTimeInterval(3)))
        #expect(!monitor.shouldQueryHandsetBattery(at: now.addingTimeInterval(5)))
    }

    @MainActor @Test("Waking the display while locked cannot reopen the RF window")
    func overlappingSuspensions() {
        let monitor = Monitor()
        let now = Date()
        var cancellations = 0
        monitor.onHostSessionSuspended = { cancellations += 1 }
        monitor.applyTelemetryEvent(.handsetBooted, now: now)
        monitor.suspend(.lock)
        monitor.suspend(.display)
        monitor.suspend(.system)
        #expect(cancellations == 1)
        monitor.applyTelemetryEvent(.handsetGoingDown(reasonCode: 3), now: now)
        #expect(monitor.telemetry.isHandsetOnline == false)
        monitor.resume(.system)
        monitor.resume(.display)
        monitor.applyTelemetryEvent(.linkState(isOnline: true), now: now)
        #expect(monitor.isHostSessionSuspended)
        #expect(!monitor.shouldQueryHandsetBattery(at: now))
        monitor.resume(.lock)
        #expect(!monitor.isHostSessionSuspended)
        #expect(!monitor.shouldQueryHandsetBattery(at: now))
        monitor.applyTelemetryEvent(.handsetActivity(isActive: true), now: now)
        #expect(monitor.shouldQueryHandsetBattery(at: now))
        monitor.suspend(.display)
        monitor.resume(.display)
        #expect(!monitor.shouldQueryHandsetBattery(at: now))
        #expect(cancellations == 2)
    }

    @Test("CDC diagnostics never renew a host lease")
    func readOnlyCommands() {
        let commands = Monitor.cdcReadOnlyCommands
        #expect(commands == ["STATUS\n", "PAIR INFO\n", "CHANNEL STATUS\n"])
        #expect(!commands.contains { $0.contains("KEEPALIVE") })
    }
}
