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
        case .sensitive: return (0.002, 1.65, 0.21, 0.35, 7)
        case .balanced: return (0.004, 2.2, 0.30, 0.29, 6)
        case .strict: return (0.009, 3, 0.42, 0.23, 5)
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
    private var consecutive = 0
    private var hangover = 0
    private var pending = Data()
    // 18 windows (360 ms) before the four-window onset, including leading consonants.
    private var history = [Data](repeating: Data(), count: 22)
    private var cursor = 0

    public init(sensitivity: VADSensitivity = .balanced) {
        self.sensitivity = sensitivity
        vDSP_hann_window(&window, 320, Int32(vDSP_HANN_NORM))
    }

    deinit {
        if let fft { vDSP_DFT_DestroySetup(fft) }
    }

    public func process(_ pcm: Data) -> Data {
        pending.append(pcm)
        var output = Data()
        while pending.count >= 640 {
            let block = Data(pending.prefix(640))
            pending.removeFirst(640)
            let voiced = classify(block)
            consecutive = voiced ? consecutive + 1 : 0
            if isOpen {
                output.append(block)
                if consecutive >= 2 { hangover = 90 } else { hangover -= 1 }
                if hangover == 0 { isOpen = false }
            } else {
                history[cursor] = block
                cursor = (cursor + 1) % history.count
                // A <45 ms impulse can straddle as many as four windows. Require
                // sustained energy in both halves of each candidate window.
                if consecutive >= 4 {
                    hasDetectedSpeech = true
                    isOpen = true
                    hangover = 90
                    for i in history.indices {
                        let index = (cursor + i) % history.count
                        output.append(history[index])
                        history[index] = Data()
                    }
                }
            }
        }
        return output
    }

    public func finish() -> Data {
        defer { pending.removeAll() }
        return isOpen ? Data(pending.prefix(pending.count & ~1)) : Data()
    }

    private func classify(_ data: Data) -> Bool {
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
                if !isOpen { noiseFloor += 0.35 * (minimum - noiseFloor) }
                minimum = .infinity
                windows = 0
            }
        }
        guard rms >= max(limits.rms, noiseFloor * limits.snr),
              peak / rms < limits.peak,
              min(firstHalf, power - firstHalf) > power * 0.07,
              crossings > 1, Float(crossings) / 319 < limits.zcr,
              let fft else { return false }

        vDSP_DFT_Execute(fft, input, zero, &real, &imaginary)
        var total: Float = 0, speech: Float = 0, strongest: Float = 0
        for bin in 1...256 {
            let energy = real[bin] * real[bin] + imaginary[bin] * imaginary[bin]
            total += energy
            if (10...108).contains(bin) { // 31.25 Hz per bin
                speech += energy
                strongest = max(strongest, energy)
            }
        }
        // Reject diffuse breath and broadband noise even when gain is high.
        return speech > total * limits.band && strongest > speech * 0.055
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
            for offset in stride(from: 0, to: audio.count, by: AudioCaptureService.frameByteCount) {
                try Task.checkCancellation()
                let end = min(offset + AudioCaptureService.frameByteCount, audio.count)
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
        guard !cancelled, started else { return "" }
        let tail = gate.finish()
        if !tail.isEmpty { try await engine.sendAudioFrame(tail) }
        return try await engine.finishSession()
    }

    public func cancelSession() async {
        cancelled = true
        if gate.hasDetectedSpeech { await engine.cancelSession() }
    }
}
