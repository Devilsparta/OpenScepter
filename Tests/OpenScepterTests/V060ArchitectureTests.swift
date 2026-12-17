import Foundation
import Testing
@testable import OpenScepterCore

@Suite("OpenScepter v0.6.0 Architecture Alignment")
struct V060ArchitectureTests {
    // MARK: - 1. Voice Sleep Inhibit Frame (19 bytes)

    @Test("Build exact 19-byte Protocol v2 voice_inhibit frames for active true and false")
    func buildV2VoiceInhibitFrames() {
        let onFrame = DeviceTelemetryMonitor.makeV2VoiceInhibitFrame(active: true, sequence: 0x0506)
        #expect(onFrame.count == 19)
        #expect(
            onFrame == [
                0x03, 0x02, 0x01, 0x02, 0x0A,
                0x06, 0x05, 0x00, 0x01, 0x00, 0x01,
                0, 0, 0, 0, 0, 0, 0, 0
            ]
        )

        let offFrame = DeviceTelemetryMonitor.makeV2VoiceInhibitFrame(active: false, sequence: 0x0507)
        #expect(offFrame.count == 19)
        #expect(
            offFrame == [
                0x03, 0x02, 0x01, 0x02, 0x0A,
                0x07, 0x05, 0x00, 0x01, 0x00, 0x00,
                0, 0, 0, 0, 0, 0, 0, 0
            ]
        )
    }

    // MARK: - 2. Protocol v2 Gesture State Machine (trigger vs longStart vs single vs double)

    @Test("Hold dictation sequence: trigger(5) -> longStart(3) -> longEnd(4) without false tapMouthpiece")
    func holdDictationSequenceDoesNotMisrouteTrigger() {
        let router = ProtocolV2GestureRouter()

        // 0ms: physical press emits .trigger(5) -> ONLY arms pre-roll + 2.0s watchdog
        let c1 = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 1),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(c1 == [.armPreRoll(timeoutSeconds: 2.0)])
        #expect(router.activeOrigin == .none)
        #expect(router.isPreRollArmed == true)

        // Hold threshold passed -> .longStart(3) seamlessly promotes pre-roll to holdDictation
        let c2 = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .longStart, sequence: 2),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(c2 == [.cancelPreRollTimeout, .startHoldDictation(includePreRoll: true)])
        #expect(router.activeOrigin == .holdDictation)
        #expect(router.isPreRollArmed == false)

        // Release -> .longEnd(4) finishes dictation
        let c3 = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .longEnd, sequence: 3),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(c3 == [.cancelPreRollTimeout, .finishDictation])
        #expect(router.activeOrigin == .none)
    }

    @Test("Tap mouthpiece toggle sequence: trigger -> single starts, second trigger ignored, second single finishes")
    func tapMouthpieceToggleSequence() {
        let router = ProtocolV2GestureRouter()

        // First tap: trigger(5) -> single(1)
        let startTrigger = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 10),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(startTrigger == [.armPreRoll(timeoutSeconds: 2.0)])
        #expect(router.activeOrigin == .none)

        let startSingle = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .single, sequence: 11),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(startSingle == [.cancelPreRollTimeout, .startTapMouthpiece(includePreRoll: true)])
        #expect(router.activeOrigin == .tapMouthpiece)

        // Second press edge while in tapMouthpiece: trigger(5) must NOT end session prematurely!
        let endTrigger = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 12),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(endTrigger.isEmpty)
        #expect(router.activeOrigin == .tapMouthpiece)

        // Release emits single(1) -> cleanly finishes mouthpiece session
        let endSingle = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .single, sequence: 13),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(endSingle == [.cancelPreRollTimeout, .finishMouthpiece])
        #expect(router.activeOrigin == .none)
    }

    @Test("Orphan trigger(5) timeout cancels pre-roll silently, and double(2) cancels pre-roll + sends ⌘A")
    func orphanTriggerTimeoutAndDoubleTapSelectAll() {
        let router = ProtocolV2GestureRouter()

        _ = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 20),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(router.isPreRollArmed == true)

        let timeoutCmds = router.handlePreRollTimeout()
        #expect(timeoutCmds == [.cancelPreRollSilently])
        #expect(router.isPreRollArmed == false)
        #expect(router.handlePreRollTimeout().isEmpty)

        // Double tap path: trigger -> double
        _ = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 21),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        let doubleCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .double, sequence: 22),
            primaryButton: .buttonA,
            swapHoldAndTapActions: false,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(doubleCmds == [.cancelPreRollTimeout, .cancelPreRollSilently, .postDoubleTapSelectAll])
        #expect(router.activeOrigin == .none)
    }

    @Test("Swapped hold/tap actions route trigger->longStart to holdMouthpiece and trigger->single to tapDictation")
    func swappedHoldAndTapActions() {
        let router = ProtocolV2GestureRouter()
        _ = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .trigger, sequence: 30),
            primaryButton: .buttonA,
            swapHoldAndTapActions: true,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        let holdCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .longStart, sequence: 31),
            primaryButton: .buttonA,
            swapHoldAndTapActions: true,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(holdCmds == [.cancelPreRollTimeout, .startHoldMouthpiece(includePreRoll: true)])

        let endCmds = router.handle(
            event: ScepterKeyGestureEvent(button: .buttonA, gesture: .longEnd, sequence: 32),
            primaryButton: .buttonA,
            swapHoldAndTapActions: true,
            doubleTapAvoidanceEnabled: true,
            enableCompanionButtons: true
        )
        #expect(endCmds == [.cancelPreRollTimeout, .finishMouthpiece])
    }

    // MARK: - 3. Multi-Channel Downmix & Soft-Limiter Digital Gain (AGC)

    @Test("Stereo-to-mono downmix preserves active ch1 when ch0 is silent and averages dual active channels")
    func stereoDownmixPreservesActiveChannel() {
        // Case A: ch0 completely silent, ch1 carries speech -> mono must equal ch1 (not halved or zeroed!)
        let ch0Silent: [Float] = [0, 0, 0, 0]
        let ch1Speech: [Float] = [0.2, -0.4, 0.3, -0.1]
        let monoFromCh1 = AudioCaptureService.downmixPlanarToMono(channels: [ch0Silent, ch1Speech])
        #expect(monoFromCh1.count == 4)
        for i in 0..<4 {
            #expect(abs(monoFromCh1[i] - ch1Speech[i]) < 1e-5)
        }

        // Case B: both channels carry active signal -> equal mean
        let chL: [Float] = [0.2, 0.4, -0.2, -0.6]
        let chR: [Float] = [0.4, 0.2, -0.4, -0.2]
        let monoAvg = AudioCaptureService.downmixPlanarToMono(channels: [chL, chR])
        let expected: [Float] = [0.3, 0.3, -0.3, -0.4]
        for i in 0..<4 {
            #expect(abs(monoAvg[i] - expected[i]) < 1e-5)
        }
    }

    @Test("Soft-limiter AGC selects 4.8x for WhisPrompt mic, amplifies quiet speech, and prevents Int16 clipping")
    func softLimiterDigitalGainBehavior() {
        let wpGain = AudioCaptureService.recommendedDigitalGain(
            deviceName: "WhisPrompt Mic Stream",
            deviceUID: "AppleUSBAudioEngine:WhisPrompt:DONGLE:4"
        )
        #expect(wpGain == AudioCaptureService.whisPromptDigitalGain)
        #expect(abs(wpGain - 4.8) < 1e-5)

        let stdGain = AudioCaptureService.recommendedDigitalGain(
            deviceName: "MacBook Pro Microphone",
            deviceUID: "BuiltInMicrophoneDevice"
        )
        #expect(stdGain == AudioCaptureService.standardDigitalGain)
        #expect(abs(stdGain - 1.6) < 1e-5)

        // Quiet wireless speech (~0.6% amplitude) boosted ~4.8x linearly; loud 1.0 peak softly limited inside Int16 bounds
        let input: [Float] = [0.006, -0.006, 1.0, -1.0, 5.0, -5.0]
        let output = AudioCaptureService.applySoftLimitedGain(samples: input, gain: wpGain)
        #expect(output.count == input.count)
        // 0.006 * 4.8 = 0.0288 -> tanh(0.0288) * 32767 ≈ 943
        #expect(output[0] > 900 && output[0] < 980)
        #expect(output[1] < -900 && output[1] > -980)
        // Soft limiter never overflows or wraps around
        #expect(output[2] > 32000 && output[2] <= Int16.max)
        #expect(output[3] < -32000 && output[3] >= Int16.min)
        #expect(output[4] == Int16.max)
        #expect(output[5] == -32767)
    }

    // MARK: - 4. OfficialModelAssetLoader Brotli Stream Decoding & GLB Validation

    @Test("OfficialModelAssetLoader extracts and validates Brotli-compressed GLB embedded after marker")
    func brotliEmbeddedGLBExtractionRoundTrip() throws {
        // Build a synthetic valid minimal glTF 2.0 binary (.glb)
        let jsonBody = Data("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[]}".utf8)
        let paddedJsonLen = (jsonBody.count + 3) & ~3
        var glb = Data()
        let totalLen = UInt32(12 + 8 + paddedJsonLen)

        func appendLE(_ value: UInt32) {
            var v = value.littleEndian
            withUnsafeBytes(of: &v) { glb.append(contentsOf: $0) }
        }
        glb.append(contentsOf: OfficialModelAssetLoader.gltfMagic) // "glTF"
        appendLE(2) // version 2
        appendLE(totalLen)
        appendLE(UInt32(paddedJsonLen))
        appendLE(0x4E4F534A) // "JSON"
        glb.append(jsonBody)
        while glb.count < Int(totalLen) {
            glb.append(0x20) // glTF JSON chunk space padding
        }

        let compressed = try #require(OfficialModelAssetLoader.encodeBrotli(glb))

        // Embed surrounded by arbitrary binary prefix & trailing bytes (simulating Tauri executable layout)
        var fakeBinary = Data([0xCF, 0xFA, 0xED, 0xFE, 0x00, 0x11, 0x22, 0x33])
        fakeBinary.append(Data(OfficialModelAssetLoader.assetMarkerPath.utf8))
        fakeBinary.append(compressed)
        fakeBinary.append(Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x02, 0x03, 0x04]))

        let extracted = try #require(OfficialModelAssetLoader.extractGLBFromEmbeddedContainer(fakeBinary))
        #expect(extracted == glb)

        // Reject invalid magic or truncated GLB
        var corrupted = glb
        corrupted[0] = 0x00
        #expect(OfficialModelAssetLoader.validatedGLBData(corrupted) == nil)
        #expect(OfficialModelAssetLoader.validatedGLBData(glb.prefix(8)) == nil)

        // When official binary is installed on this Mac, verify live read-only Brotli extraction succeeds
        if FileManager.default.isReadableFile(atPath: OfficialModelAssetLoader.defaultOfficialBinaryPath) {
            let liveGLB = try #require(OfficialModelAssetLoader().loadDeviceGLB(fromBinaryAt: OfficialModelAssetLoader.defaultOfficialBinaryPath))
            #expect(liveGLB.count > 1_000_000)
            #expect(Array(liveGLB.prefix(4)) == OfficialModelAssetLoader.gltfMagic)
        }
    }

    // MARK: - 5. DeepSeek-Chat Migration & FocusCaptureScope Helpers

    @Test("AppConfig defaults to deepseek-chat and ConfigStore migrates legacy deepseek-flash smoothly")
    func configStoreMigratesDeepSeekFlashToChat() throws {
        #expect(AppConfig().llmModel == "deepseek-chat")

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterLLMCheck-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let legacyJSON = """
        {
          "llmBaseURL": "https://api.deepseek.com",
          "llmModel": "deepseek-flash",
          "llmDisableThinking": true
        }
        """
        try legacyJSON.data(using: .utf8)!.write(to: tempDir.appendingPathComponent("config.json"))

        let store = ConfigStore(baseDirectory: tempDir)
        #expect(store.config.llmModel == "deepseek-chat")
        #expect(store.config.llmDisableThinking == true)

        let reloaded = ConfigStore(baseDirectory: tempDir)
        #expect(reloaded.config.llmModel == "deepseek-chat")
    }

    @Test("FocusTextBridge detects Electron/Antigravity apps and whole-field replacement scopes")
    func focusBridgeElectronDetectionAndCaptureScope() {
        #expect(FocusTextBridge.isElectronOrChromiumApp(bundleIdentifier: "com.google.antigravity") == true)
        #expect(FocusTextBridge.isElectronOrChromiumApp(bundleIdentifier: "com.microsoft.VSCode") == true)
        #expect(FocusTextBridge.isElectronOrChromiumApp(bundleIdentifier: "com.apple.Notes") == false)

        #expect(FocusCaptureScope.wholeField.shouldReplaceWholeFieldOnWriteBack == true)
        #expect(FocusCaptureScope.selectAllCopy.shouldReplaceWholeFieldOnWriteBack == true)
        #expect(FocusCaptureScope.selection.shouldReplaceWholeFieldOnWriteBack == false)
        #expect(FocusCaptureScope.none.shouldReplaceWholeFieldOnWriteBack == false)
    }
}
