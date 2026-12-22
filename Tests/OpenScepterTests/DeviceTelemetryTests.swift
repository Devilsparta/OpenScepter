import Foundation
import Testing
@testable import OpenScepterCore

@Suite("DeviceTelemetry & Real Hardware Matching")
struct DeviceTelemetryTests {
    // MARK: - HID Protocol v2 Frame Parsing

    @Test("Parse valid Notify battery frame with percent, charging bit, and millivolts")
    func parseBatteryNotifyFrameWithVoltage() {
        // 4120 mV = 0x1018 -> little-endian [0x18, 0x10]
        let bytes: [UInt8] = [
            0x03, // Report ID
            0x02, // Protocol v2
            0x08, // target: battery
            0x05, // op: async Notify
            0x01, // field: battery state
            0x01, 0x00, // seq
            0x00, // status
            0x09, // payloadLen = 9
            0x00, // reserved
            0x02, // bytes[10]: rawState = 2
            88,   // bytes[11]: percent = 88%
            0x01, // bytes[12]: isCharging = true
            0x00, 0x00, 0x00, 0x00, // bytes[13..16]
            0x18, 0x10 // bytes[17..18]: 4120 mV (LE)
        ]

        let event = DeviceTelemetryMonitor.parseV2Frame(bytes)
        #expect(
            event == .battery(
                BatteryTelemetry(percent: 88, isCharging: true, rawState: 2, voltageMillivolts: 4120)
            )
        )
    }

    @Test("Parse Read Reply battery frame with 0xFFFF voltage omitted and reject non-zero status")
    func parseBatteryReadReplyAndRejectErrorStatus() {
        var bytes: [UInt8] = [
            0x03, 0x02, 0x08, 0x01, 0x01,
            0x02, 0x00,
            0x00, // status OK
            0x09, 0x00,
            0x01, // rawState
            64,   // percent = 64%
            0x00, // not charging
            0x00, 0x00, 0x00, 0x00,
            0xFF, 0xFF // voltage unavailable
        ]

        let okEvent = DeviceTelemetryMonitor.parseV2Frame(bytes)
        #expect(
            okEvent == .battery(
                BatteryTelemetry(percent: 64, isCharging: false, rawState: 1, voltageMillivolts: nil)
            )
        )

        // Non-zero status in Read Reply must be rejected
        bytes[7] = 0x02
        #expect(DeviceTelemetryMonitor.parseV2Frame(bytes) == nil)
    }

    @Test("Reject out-of-range battery frames (percent > 100, charging > 1, rawState > 3)")
    func rejectOutOfRangeBatteryFrames() {
        let base: [UInt8] = [
            0x03, 0x02, 0x08, 0x05, 0x01, 0x00, 0x00, 0x00, 0x09, 0x00,
            0x01, 50, 0x00, 0, 0, 0, 0, 0x80, 0x0F
        ]

        var badPercent = base
        badPercent[11] = 101
        #expect(DeviceTelemetryMonitor.parseV2Frame(badPercent) == nil)

        var badCharging = base
        badCharging[12] = 2
        #expect(DeviceTelemetryMonitor.parseV2Frame(badCharging) == nil)

        var badState = base
        badState[10] = 4
        #expect(DeviceTelemetryMonitor.parseV2Frame(badState) == nil)
    }

    @Test("Parse wireless link_state frames (online & sleep) including 18-byte report without prefix")
    func parseLinkStateFrames() {
        let onlineFrame: [UInt8] = [
            0x03, 0x02, 0x01, 0x05, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00,
            0x01, 0, 0, 0, 0, 0, 0, 0, 0
        ]
        #expect(DeviceTelemetryMonitor.parseV2Frame(onlineFrame) == .linkState(isOnline: true))

        // 18-byte buffer without leading 0x03 report ID
        let sleepNoPrefix: [UInt8] = [
            0x02, 0x01, 0x01, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00,
            0x00, 0, 0, 0, 0, 0, 0, 0, 0
        ]
        #expect(DeviceTelemetryMonitor.parseV2Frame(sleepNoPrefix) == .linkState(isOnline: false))
    }

    @Test("Parse handset ASCII identifier string frame and build 19-byte read request")
    func parseDeviceStringAndBuildReadRequest() {
        let asciiBytes = Array("v0.5.13".utf8)
        var frame = [UInt8](repeating: 0, count: 19)
        frame[0] = 0x03
        frame[1] = 0x02
        frame[2] = 0x01
        frame[3] = 0x01
        frame[4] = 0x03
        frame[7] = 0x00
        frame[8] = UInt8(asciiBytes.count)
        for (i, b) in asciiBytes.enumerated() {
            frame[10 + i] = b
        }

        #expect(DeviceTelemetryMonitor.parseV2Frame(frame) == .deviceString(field: 0x03, value: "v0.5.13"))

        let req = DeviceTelemetryMonitor.makeV2ReadRequest(target: 0x08, field: 0x01, sequence: 0x0102)
        #expect(req.count == 19)
        #expect(Array(req[0...8]) == [0x03, 0x02, 0x08, 0x01, 0x01, 0x02, 0x01, 0x00, 0x00])
    }

    // MARK: - CDC Serial Read-Only Key-Value Parsing

    @Test("Parse OK STATUS, OK PAIR INFO, and OK CHANNEL STATUS responses")
    func parseCDCSerialResponses() throws {
        let statusRaw = "OK STATUS role=dongle version=app-0.5.13 mac=84:c7:bb:52:d6:50 health=ready uptime=4821\r\n"
        let status = try #require(DeviceTelemetryMonitor.parseStatusResponse(statusRaw))
        #expect(status.role == "dongle")
        #expect(status.version == "app-0.5.13")
        #expect(status.mac == "84:c7:bb:52:d6:50")
        #expect(status.health == "ready")
        #expect(status.uptimeSeconds == 4821)
        #expect(DeviceTelemetryMonitor.formatFirmwareDisplayVersion(status.version) == "v0.5.13")

        let pairRaw = "OK PAIR INFO serial=DONGLE-84C7BB52D650 paired=1 peer=7c:0c:5f:5e:1a:50 link=1\r\n"
        let pair = try #require(DeviceTelemetryMonitor.parsePairInfoResponse(pairRaw))
        #expect(pair.serial == "DONGLE-84C7BB52D650")
        #expect(pair.paired == true)
        #expect(pair.peerMAC == "7c:0c:5f:5e:1a:50")
        #expect(pair.linkOnline == true)

        let channelRaw = "OK CHANNEL STATUS current=6 connected=1\r\n"
        let channel = try #require(DeviceTelemetryMonitor.parseChannelStatusResponse(channelRaw))
        #expect(channel.currentChannel == 6)
        #expect(channel.connected == true)
    }

    // MARK: - Real Hardware Microphone Matching & Legacy Config Migration

    @Test("Real WhisPrompt Mic Stream matches both name and UID with default keyword")
    func realHardwareMicNameAndUIDMatching() {
        let config = AppConfig()
        #expect(config.preferredMicrophoneKeyword == "WhisPrompt")

        let realName = "WhisPrompt Mic Stream"
        let realUID = "AppleUSBAudioEngine:WhisPrompt:WhisPrompt:DONGLE-84C7BB52D650:4"
        #expect(AudioDeviceManager.matchesPreferredKeyword(name: realName, uid: realUID, keyword: config.preferredMicrophoneKeyword))

        // Also matches via UID even if OS localizes or alters display name
        #expect(AudioDeviceManager.matchesPreferredKeyword(name: "USB Audio Device", uid: realUID, keyword: "WhisPrompt"))

        // Non-matching built-in mic returns false
        #expect(!AudioDeviceManager.matchesPreferredKeyword(name: "MacBook Pro Microphone", uid: "BuiltInMicrophoneDevice", keyword: "WhisPrompt"))
    }

    @Test("ConfigStore smoothly migrates legacy 'WhisPrompt Microphone' keyword to 'WhisPrompt'")
    func configStoreMigratesLegacyMicrophoneKeyword() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterMigration-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "preferredMicrophoneKeyword": "WhisPrompt Microphone",
          "triggerKeyCode": 64
        }
        """
        let configURL = tempDir.appendingPathComponent("config.json")
        try legacyJSON.data(using: .utf8)!.write(to: configURL)

        let store = ConfigStore(baseDirectory: tempDir)
        #expect(store.config.preferredMicrophoneKeyword == "WhisPrompt")

        // Verify migrated value was persisted cleanly
        let reloaded = ConfigStore(baseDirectory: tempDir)
        #expect(reloaded.config.preferredMicrophoneKeyword == "WhisPrompt")
    }

    @Test("Compound macOS HID device matches 0xFF00/0x01 inside DeviceUsagePairs even when primary usage is Keyboard")
    func compoundHIDDeviceUsagePairsMatching() {
        // Real hardware: PrimaryUsagePage=0x01 (Generic Desktop), PrimaryUsage=0x06 (Keyboard),
        // while Vendor 0xFF00/0x01 is exposed inside kIOHIDDeviceUsagePairsKey!
        let compoundPairs: [[String: Any]] = [
            ["DeviceUsagePage": 0x01, "DeviceUsage": 0x06],
            ["DeviceUsagePage": 0x0C, "DeviceUsage": 0x01],
            ["DeviceUsagePage": 0xFF00, "DeviceUsage": 0x01]
        ]
        #expect(
            DeviceTelemetryMonitor.matchesVendorUsage(
                primaryUsagePage: 0x01,
                primaryUsage: 0x06,
                usagePairs: compoundPairs
            ) == true
        )

        // Standalone vendor HID also matches
        #expect(
            DeviceTelemetryMonitor.matchesVendorUsage(
                primaryUsagePage: 0xFF00,
                primaryUsage: 0x01,
                usagePairs: nil
            ) == true
        )

        // Plain keyboard without 0xFF00 must NOT match
        let plainKeyboardPairs: [[String: Any]] = [
            ["DeviceUsagePage": 0x01, "DeviceUsage": 0x06]
        ]
        #expect(
            DeviceTelemetryMonitor.matchesVendorUsage(
                primaryUsagePage: 0x01,
                primaryUsage: 0x06,
                usagePairs: plainKeyboardPairs
            ) == false
        )
    }

    // MARK: - Protocol v2 Report ID 0x04 Hardware Button Gestures & Host Keepalive

    @Test("Parse 13-byte and 19-byte Report ID 0x04 frames across all buttons and gestures")
    func parseV2KeyGestureFramesAllButtonsAndGestures() {
        let cases: [(ScepterHardwareButton, ScepterHardwareGesture, UInt64, Bool, Int)] = [
            (.buttonC, .single, 1, false, 13),
            (.buttonB, .double, 42, false, 19),
            (.buttonA, .longStart, 0x0102_0304_0506_0708, false, 13),
            (.buttonA, .longEnd, 999, true, 19),
            (.wheel, .trigger, 7, false, 13)
        ]

        for (btn, gest, seq, synth, frameLen) in cases {
            var frame = [UInt8](repeating: 0, count: frameLen)
            frame[0] = 0x04
            frame[1] = 0x02
            frame[2] = btn.rawValue
            frame[3] = gest.rawValue
            for i in 0..<8 {
                frame[4 + i] = UInt8((seq >> UInt64(i * 8)) & 0xFF)
            }
            frame[12] = synth ? 1 : 0

            let parsed = DeviceTelemetryMonitor.parseV2KeyGestureFrame(frame)
            #expect(
                parsed == ScepterKeyGestureEvent(
                    button: btn,
                    gesture: gest,
                    sequence: seq,
                    isSynthetic: synth
                )
            )
        }

        // Prefix-stripped 12-byte frame (protocol v2 byte first) is also accepted
        let stripped: [UInt8] = [
            0x02, 0x02, 0x01, // proto v2, buttonA, single
            0x05, 0, 0, 0, 0, 0, 0, 0, // seq = 5
            0x00 // not synthetic
        ]
        #expect(
            DeviceTelemetryMonitor.parseV2KeyGestureFrame(stripped)
                == ScepterKeyGestureEvent(button: .buttonA, gesture: .single, sequence: 5, isSynthetic: false)
        )
    }

    @Test("Reject invalid or out-of-range Report ID 0x04 gesture frames")
    func rejectInvalidV2KeyGestureFrames() {
        let validBase: [UInt8] = [
            0x04, 0x02, 0x02, 0x01,
            0x01, 0, 0, 0, 0, 0, 0, 0,
            0x00
        ]

        // Too short (< 13 bytes)
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(Array(validBase.prefix(11))) == nil)

        // Wrong report ID
        var wrongReport = validBase
        wrongReport[0] = 0x03
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(wrongReport) == nil)

        // Wrong protocol version
        var wrongProto = validBase
        wrongProto[1] = 0x01
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(wrongProto) == nil)

        // Out-of-range button (> 3)
        var badButton = validBase
        badButton[2] = 4
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(badButton) == nil)

        // Out-of-range gesture (0 or 6)
        var zeroGesture = validBase
        zeroGesture[3] = 0
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(zeroGesture) == nil)

        var highGesture = validBase
        highGesture[3] = 6
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(highGesture) == nil)

        // Invalid synthetic flag (> 1)
        var badSynth = validBase
        badSynth[12] = 2
        #expect(DeviceTelemetryMonitor.parseV2KeyGestureFrame(badSynth) == nil)
    }

    @Test("Build exact 19-byte Protocol v2 Host Keepalive frame")
    func buildHostKeepaliveFrame() {
        let frame = DeviceTelemetryMonitor.makeV2HostKeepaliveFrame(sequence: 0x0304)
        #expect(frame.count == 19)
        #expect(
            frame == [
                0x03, 0x02, 0x01, 0x02, 0x02,
                0x04, 0x03, 0x00, 0x02, 0x00, 0x01, 0x00,
                0, 0, 0, 0, 0, 0, 0
            ]
        )
    }
}
