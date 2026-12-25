import AVFoundation
import Foundation
import Testing
@testable import OpenScepterCore

@Suite("v1.6.1 · Push-to-talk onset, microphone standby and MLX wake")
struct V161ZeroDropOnsetAndWarmStartupTests {
    private func tone(_ ms: Int, hz: Double = 550, amplitude: Double = 4000) -> Data {
        let samples = (0..<(ms * 16)).map { i in
            Int16(amplitude * sin(Double(i) * 2 * .pi * hz / 16000))
        }
        return samples.withUnsafeBytes { Data($0) }
    }

    private actor Recorder: ASRProvider {
        var starts = 0
        var bytes = Data()
        func startSession(onPartial: @escaping @Sendable (String) -> Void,
                          onError: @escaping @Sendable (Error) -> Void) async throws { starts += 1 }
        func sendAudioFrame(_ data: Data) async throws { bytes.append(data) }
        func finishSession() async throws -> String { "result" }
        func cancelSession() async {}
    }

    @Test("A 1.2 s unconfirmed onset reaches ASR byte-for-byte, including a partial final packet")
    func delayedOnset() async throws {
        // Alternating unvoiced frication and occasional soft vowels, never three votes per six.
        var onset = Data()
        for i in 0..<60 {
            onset.append(i % 4 == 0 ? tone(20, amplitude: 300) : tone(20, hz: 5100, amplitude: 800))
        }
        #expect(onset.count == 38_400)
        let vowel = tone(123)
        let gate = VoiceActivityGate()
        #expect(gate.process(onset).isEmpty)
        #expect(!gate.hasDetectedSpeech)
        #expect(gate.process(vowel) == onset + vowel)
        #expect(gate.hasDetectedSpeech)

        let engine = Recorder()
        let gated = VoiceGatedASR(engine: engine, sensitivity: .balanced)
        try await gated.startSession(onPartial: { _ in }, onError: { _ in })
        let all = onset + vowel + Data(count: 32 * 2200) + tone(83)
        for i in stride(from: 0, to: all.count, by: 1472) {
            try await gated.sendAudioFrame(all[i..<min(i + 1472, all.count)])
        }
        let result = try await gated.finishSession()
        #expect(result == "result")
        #expect(await engine.starts == 1)
        #expect(await engine.bytes == all)
    }

    @Test("Three nonconsecutive votes suffice. A click crossing three windows never starts recognition.")
    func voting() async throws {
        let gate = VoiceActivityGate()
        let soft = tone(20, hz: 2800, amplitude: 400)
        let hiss = tone(20, hz: 5200)
        let intermittent = soft + hiss + soft + hiss + soft
        #expect(gate.process(intermittent) == intermittent)
        for sensitivity in VADSensitivity.allCases {
            let engine = Recorder()
            let gated = VoiceGatedASR(engine: engine, sensitivity: sensitivity)
            try await gated.startSession(onPartial: { _ in }, onError: { _ in })
            for offset in [0, 4, 9, 14, 19] {
                try await gated.sendAudioFrame(Data(count: (200 + offset) * 32))
                try await gated.sendAudioFrame(tone(34, amplitude: 26000))
            }
            try await gated.sendAudioFrame(Data(count: 32_000))
            let result = try await gated.finishSession()
            #expect(result.isEmpty)
            #expect(await engine.starts == 0)
        }
    }

    private final class Hardware: AudioCaptureHardware {
        let started = DispatchSemaphore(value: 0)
        let stopped = DispatchSemaphore(value: 0)
        let startBarrier: DispatchSemaphore?
        init(startBarrier: DispatchSemaphore? = nil) { self.startBarrier = startBarrier }

        func start(uid: String?, levelsOnly: Bool, delegate: AVCaptureAudioDataOutputSampleBufferDelegate,
                   queue: DispatchQueue, bind: (AVCaptureAudioDataOutput, AVCaptureDevice) -> Bool) throws {
            #expect(!Thread.isMainThread)
            started.signal()
            if let startBarrier { #expect(startBarrier.wait(timeout: .now() + 3) == .success) }
        }

        func stop() {
            #expect(!Thread.isMainThread)
            stopped.signal()
        }
    }

    @Test("Only the last four idle frames survive, followed by every frame since key-down")
    func warmBuffer() throws {
        let hardware = Hardware()
        let mic = AudioCaptureService(hardware: hardware, authorized: { true })
        try mic.warmPreRoll(deviceUID: "usb")
        #expect(hardware.started.wait(timeout: .now() + 2) == .success)
        func feed(_ range: ClosedRange<UInt8>) -> Data {
            let frames = range.map { Data(repeating: $0, count: 3200) }
            mic.sampleQueue.sync { for frame in frames { mic.consumePCM(frame) } }
            return frames.reduce(Data(), +)
        }
        let idle = feed(1...9)
        try mic.startPreRoll(deviceUID: "usb")
        let gesture = feed(10...17)
        var first = Data()
        try mic.startStreaming(deviceUID: "usb", onFrame: { first.append($0) })
        let tail = tone(17)
        mic.sampleQueue.sync { mic.consumePCM(tail) }
        mic.finishStreamingAndCoast()
        #expect(first == Data(idle.suffix(4 * 3200)) + gesture + tail)
        let next = feed(18...23)
        var second = Data()
        try mic.startPreRoll(deviceUID: "usb")
        try mic.startStreaming(deviceUID: "usb", onFrame: { second.append($0) })
        #expect(second == Data(next.suffix(4 * 3200)))
        #expect(hardware.started.wait(timeout: .now()) == .timedOut)
        mic.stop()
        #expect(hardware.stopped.wait(timeout: .now() + 2) == .success)
    }

    @Test("Key-down disarms expiry. Only a new key-up starts the next 25 s idle window.")
    func expires() throws {
        #expect(AudioCaptureService.warmIdleSeconds == 25)
        let hardware = Hardware()
        let mic = AudioCaptureService(hardware: hardware, warmDuration: 0.15, authorized: { true })
        try mic.warmPreRoll(deviceUID: "usb")
        try mic.startPreRoll(deviceUID: "usb")
        #expect(hardware.started.wait(timeout: .now() + 2) == .success)
        #expect(hardware.stopped.wait(timeout: .now() + 0.25) == .timedOut)
        try mic.startStreaming(deviceUID: "usb", onFrame: { _ in })
        mic.finishStreamingAndCoast()
        #expect(hardware.stopped.wait(timeout: .now() + 2) == .success)
    }

    @MainActor @Test("Sleep cancels an in-flight cold start. Only boot and active pickup warm the mic.")
    func suspension() throws {
        let monitor = DeviceTelemetryMonitor()
        let barrier = DispatchSemaphore(value: 0)
        let hardware = Hardware(startBarrier: barrier)
        let mic = AudioCaptureService(hardware: hardware, authorized: { true })
        var pickups = 0
        monitor.onHandsetWake = {
            pickups += 1
            try? mic.warmPreRoll(deviceUID: "usb")
        }
        monitor.onHandsetGoingDown = { mic.stop(flushRemaining: true) }
        monitor.onHostSessionSuspended = { mic.stop() }
        monitor.applyTelemetryEvent(.handsetActivity(isActive: false))
        #expect(pickups == 0)
        monitor.applyTelemetryEvent(.handsetBooted)
        #expect(hardware.started.wait(timeout: .now() + 2) == .success)
        monitor.suspend(.lock)
        barrier.signal()
        #expect(hardware.stopped.wait(timeout: .now() + 2) == .success)
        monitor.applyTelemetryEvent(.handsetActivity(isActive: true))
        monitor.applyTelemetryEvent(.handsetBooted)
        #expect(pickups == 1)
        monitor.resume(.lock)
        monitor.applyTelemetryEvent(.handsetActivity(isActive: true))
        #expect(hardware.started.wait(timeout: .now() + 2) == .success)
        barrier.signal()
        monitor.applyTelemetryEvent(.handsetGoingDown(reasonCode: 3))
        #expect(hardware.stopped.wait(timeout: .now() + 2) == .success)
        #expect(pickups == 2)
    }

    @Test("Standby respects microphone authorization")
    func unauthorized() {
        let hardware = Hardware()
        let mic = AudioCaptureService(hardware: hardware, authorized: { false })
        #expect(throws: AudioCaptureError.self) { try mic.warmPreRoll(deviceUID: nil) }
        #expect(hardware.started.wait(timeout: .now()) == .timedOut)
    }

    private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = ContinuousClock.now
        func read() -> ContinuousClock.Instant { lock.withLock { time } }
        func advance(_ seconds: Int) { lock.withLock { time += .seconds(seconds) } }
    }

    @MainActor @Test("Only installed managed models warm. Wake touches weights once after 45 s idle.")
    func modelLifecycle() async throws {
        var config = AppConfig()
        for provider in ASRProviderType.allCases {
            config.asrProvider = provider
            #expect(LocalQwenRuntimeManager.managedModel(for: config) == (provider == .localQwenASR ? .small : nil))
        }
        config.asrProvider = .localQwenASR
        config.localQwenMode = .endpoint
        #expect(LocalQwenRuntimeManager.managedModel(for: config) == nil)

        // Exercise the real subprocess and pipe path without downloading MLX or model weights.
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let python = root.appendingPathComponent("venv/bin/python")
        try fm.createDirectory(at: python.deletingLastPathComponent(), withIntermediateDirectories: true)
        let script = #"""
        #!/bin/bash
        while IFS= read -r line; do
            id=$(echo "$line" | sed -E 's/.*"id":"([^"]+)".*/\1/')
            case "$line" in
                *warm*) echo warm >> events; reply=ready ;;
                *ping*) echo ping >> events; reply=pong ;;
                *) exit 1 ;;
            esac
            printf '{"jsonrpc":"2.0","id":"%s","result":"%s"}\n' "$id" "$reply"
        done
        """#
        try script.write(to: python, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: python.path)
        for model in LocalQwenModel.allCases {
            let file = root.appendingPathComponent("models/\(model.rawValue)/model.safetensors")
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: file)
        }

        let clock = Clock()
        let runtime = LocalQwenRuntimeManager(baseDirectory: root, now: { clock.read() })
        defer { runtime.select(nil) }
        func events() -> String {
            (try? String(contentsOf: root.appendingPathComponent("events"), encoding: .utf8)) ?? ""
        }
        runtime.select(.small)
        for _ in 0..<200 where events().isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(events() == "warm\n")
        try await runtime.warm(.small)
        clock.advance(45)
        runtime.prepareSelectedModel()
        try await runtime.warm(.small)
        #expect(events() == "warm\n")
        clock.advance(1)
        runtime.prepareSelectedModel()
        try await runtime.warm(.small)
        #expect(events() == "warm\nping\n")
        runtime.select(.large)
        for _ in 0..<200 where events() != "warm\nping\nwarm\n" { try await Task.sleep(for: .milliseconds(10)) }
        #expect(events() == "warm\nping\nwarm\n")
        try await runtime.warm(.large)
    }
}
