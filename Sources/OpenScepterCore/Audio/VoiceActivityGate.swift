import Accelerate
import Foundation

public enum VADSensitivity: String, Codable, CaseIterable, Sendable {
    case sensitive, balanced, strict

    public var title: String {
        switch self {
        case .sensitive: return "高灵敏"
        case .balanced: return "均衡推荐"
        case .strict: return "严格降噪"
        }
    }

    fileprivate var thresholds: (rms: Float, snr: Float, band: Float, zcr: Float, peak: Float) {
        switch self {
        case .sensitive: return (0.002, 1.65, 0.21, 0.46, 7)
        case .balanced: return (0.004, 2.2, 0.30, 0.42, 6)
        case .strict: return (0.009, 3, 0.42, 0.34, 5)
        }
    }
}

/// One instance per utterance. Input is little-endian 16 kHz mono Int16 PCM.
/// Analysis uses 20 ms windows independently of the capture service's 100 ms packets.
public final class VoiceActivityGate {
    public private(set) var hasDetectedSpeech = false
    public private(set) var isOpen = false
    private let sensitivity: VADSensitivity
    private let fft = vDSP_DFT_zop_CreateSetup(nil, 512, .FORWARD)
    private let zero = [Float](repeating: 0, count: 512)
    private var input = [Float](repeating: 0, count: 512)
    private var real = [Float](repeating: 0, count: 512)
    private var imaginary = [Float](repeating: 0, count: 512)
    private var window = [Float](repeating: 0, count: 320)
    private var noiseFloor: Float = 0.0005
    private var minimum = Float.infinity
    private var windows = 0
    private var pending = Data()
    private var onset = Data()
    private var votes = [(window: Int, start: Int, end: Int)]()
    private var windowIndex = 0
    private static let maximumOnsetBytes = 30 * 16_000 * 2

    public init(sensitivity: VADSensitivity = .balanced) {
        self.sensitivity = sensitivity
        vDSP_hann_window(&window, 320, Int32(vDSP_HANN_NORM))
    }

    deinit {
        if let fft { vDSP_DFT_DestroySetup(fft) }
    }

    public func process(_ pcm: Data) -> Data {
        // A press defines the utterance. Never gate its pauses or trailing consonants.
        if isOpen { return pcm }
        pending.append(pcm)
        while pending.count >= 640 {
            let block = Data(pending.prefix(640))
            pending.removeFirst(640)
            onset.append(block)
            if onset.count > Self.maximumOnsetBytes {
                onset.removeFirst(onset.count - Self.maximumOnsetBytes)
            }

            windowIndex += 1
            votes.removeAll { windowIndex - $0.window >= 6 }
            guard let span = classify(block) else { continue }
            let base = windowIndex * 320
            votes.append((windowIndex, base + span.lowerBound, base + span.upperBound))
            // Measure actual support, not just window count. A brief click can straddle
            // three analysis windows without occupying 45 ms of the signal.
            guard votes.count >= 3, let first = votes.first, let last = votes.last,
                  last.end - first.start > 45 * 16 else { continue }
            isOpen = true
            hasDetectedSpeech = true
            var output = Data(onset)
            onset = Data()
            output.append(pending)
            pending = Data()
            return output
        }
        return Data()
    }

    public func finish() -> Data {
        onset = Data()
        pending = Data()
        votes.removeAll()
        return Data()
    }

    private func classify(_ data: Data) -> Range<Int>? {
        let limits = sensitivity.thresholds
        var power: Float = 0, firstHalf: Float = 0, peak: Float = 0
        var crossings = 0
        data.withUnsafeBytes { bytes in
            var previous: Float = 0
            for i in 0..<320 {
                let x = Float(bytes.loadUnaligned(fromByteOffset: i * 2, as: Int16.self)) / 32768
                if i > 0, (previous < 0) != (x < 0) { crossings += 1 }
                previous = x
                peak = max(peak, abs(x))
                power += x * x
                if i == 159 { firstHalf = power }
                input[i] = x * window[i]
            }
        }
        let rms = sqrt(power / 320)
        minimum = min(minimum, rms)
        windows += 1
        defer {
            // Minimum statistics over one second. Don't train on an open utterance.
            if windows == 50 {
                noiseFloor += 0.35 * (minimum - noiseFloor)
                minimum = .infinity
                windows = 0
            }
        }
        guard rms >= max(limits.rms, noiseFloor * limits.snr),
              peak / rms < limits.peak,
              min(firstHalf, power - firstHalf) > power * 0.07,
              crossings > 1, Float(crossings) / 319 < limits.zcr,
              let fft else { return nil }

        vDSP_DFT_Execute(fft, input, zero, &real, &imaginary)
        var total: Float = 0, speech: Float = 0
        for bin in 1...256 {
            let energy = real[bin] * real[bin] + imaginary[bin] * imaginary[bin]
            total += energy
            if (10...108).contains(bin) { // 31.25 Hz per bin
                speech += energy
            }
        }
        guard speech > total * limits.band else { return nil }
        let threshold = max(noiseFloor * 1.35, rms * 0.35)
        return data.withUnsafeBytes { bytes in
            let indices = 0..<320
            func active(_ index: Int) -> Bool {
                let value = bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)
                return abs(Float(value)) >= threshold * 32768
            }
            guard let start = indices.first(where: active), let end = indices.last(where: active) else { return nil }
            return start..<(end + 1)
        }
    }
}

/// Defers authentication, audio upload and final submission until voice is present.
/// Dictation and Mouthpiece share this path, including the last partial PCM packet.
public actor VoiceGatedASR: ASRProvider {
    private let engine: ASRProvider
    private let gate: VoiceActivityGate
    private var partial: (@Sendable (String) -> Void)?
    private var failure: (@Sendable (Error) -> Void)?
    private var started = false
    private var cancelled = false
    private var sendError: Error?

    public init(engine: ASRProvider, sensitivity: VADSensitivity) {
        self.engine = engine
        gate = VoiceActivityGate(sensitivity: sensitivity)
    }

    public func startSession(onPartial: @escaping @Sendable (String) -> Void,
                             onError: @escaping @Sendable (Error) -> Void) async throws {
        partial = onPartial
        failure = onError
    }

    public func sendAudioFrame(_ pcmData: Data) async throws {
        guard !cancelled, sendError == nil, let partial, let failure else { return }
        let audio = gate.process(pcmData)
        guard !audio.isEmpty else { return }
        do {
            if !started {
                try await engine.startSession(onPartial: partial, onError: failure)
                guard !cancelled, !Task.isCancelled else { await engine.cancelSession(); return }
                started = true
            }
            // Flush the pre-roll in the same packet sizes as live capture.
            for offset in stride(from: audio.startIndex, to: audio.endIndex, by: AudioCaptureService.frameByteCount) {
                try Task.checkCancellation()
                let end = min(offset + AudioCaptureService.frameByteCount, audio.endIndex)
                try await engine.sendAudioFrame(audio.subdata(in: offset..<end))
            }
        } catch {
            sendError = error
            await engine.cancelSession()
            if !cancelled { failure(error) }
            throw error
        }
    }

    public func finishSession() async throws -> String {
        if let sendError { throw sendError }
        _ = gate.finish()
        guard !cancelled, started else { return "" }
        return try await engine.finishSession()
    }

    public func cancelSession() async {
        cancelled = true
        if gate.hasDetectedSpeech { await engine.cancelSession() }
    }
}
