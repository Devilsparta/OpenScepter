import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation

public enum AudioCaptureError: LocalizedError {
    case microphonePermissionDenied
    case invalidHardwareFormat
    case converterCreationFailed
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在“系统设置 → 隐私与安全性 → 麦克风”中允许 OpenScepter。"
        case .invalidHardwareFormat:
            return "无法读取所选麦克风的音频输入格式。"
        case .converterCreationFailed:
            return "无法初始化 16kHz PCM 音频重采样转换器。"
        case .engineStartFailed(let reason):
            return "启动音频采集失败：\(reason)"
        }
    }
}

/// Captures microphone audio via `AVAudioEngine` + `AVAudioConverter`, outputting exact
/// `16000 Hz, 16-bit signed integer (PCM Int16), Mono (1ch)` frames of `100ms` (`3200 bytes`),
/// with a pre-roll ring buffer (to prevent clipping the first syllable) and normalized RMS metering.
public final class AudioCaptureService {
    public static let targetSampleRate: Double = 16_000
    public static let targetChannels: AVAudioChannelCount = 1
    public static let bytesPerSample: Int = 2
    /// 100ms @ 16kHz Int16 Mono = 1600 samples * 2 bytes = 3200 bytes.
    public static let frameByteCount: Int = 3_200

    private enum CaptureMode {
        case stopped
        case preRoll
        case streaming
    }

    private let stateLock = NSLock()
    private var mode: CaptureMode = .stopped
    private var engine: AVAudioEngine?
    private var converter: AVAudioConverter?
    private var activeDeviceID: AudioDeviceID?

    private var pendingPCM = Data()
    private var preRollFrames: [Data] = []
    private let maxPreRollFrames: Int

    private var frameHandler: ((Data) -> Void)?
    private var levelHandler: ((Float) -> Void)?

    public static let targetFormat: AVAudioFormat = {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: targetChannels,
            interleaved: true
        )!
    }()

    public init(maxPreRollFrames: Int = 6) {
        self.maxPreRollFrames = max(1, maxPreRollFrames)
    }

    deinit {
        stop()
    }

    public static func authorizationStatus() -> AVAuthorizationStatus {
        AVCaptureDevice.authorizationStatus(for: .audio)
    }

    public static func requestMicrophonePermission() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { continuation in
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    continuation.resume(returning: granted)
                }
            }
        case .denied, .restricted:
            return false
        @unknown default:
            return false
        }
    }

    /// Starts pre-roll recording into the ring buffer immediately on keyDown so the beginning
    /// of speech is never clipped while waiting for the 240ms hold threshold.
    public func startPreRoll(
        deviceID: AudioDeviceID?,
        onLevel: ((Float) -> Void)? = nil
    ) throws {
        stateLock.lock()
        let alreadyRunning = (mode != .stopped && activeDeviceID == deviceID && engine?.isRunning == true)
        if alreadyRunning {
            levelHandler = onLevel
            mode = .preRoll
            preRollFrames.removeAll(keepingCapacity: true)
            pendingPCM.removeAll(keepingCapacity: true)
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        stop()

        guard Self.authorizationStatus() != .denied && Self.authorizationStatus() != .restricted else {
            throw AudioCaptureError.microphonePermissionDenied
        }

        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode

        // Bind specific CoreAudio input device (e.g., WhisPrompt Microphone) if specified.
        if let targetID = deviceID, let audioUnit = inputNode.audioUnit {
            var mutableDeviceID = targetID
            let status = AudioUnitSetProperty(
                audioUnit,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &mutableDeviceID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                // Fall back silently to system default input if binding fails (e.g. device just unplugged).
                activeDeviceID = nil
            } else {
                activeDeviceID = targetID
            }
        } else {
            activeDeviceID = nil
        }

        let hardwareFormat = inputNode.inputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw AudioCaptureError.invalidHardwareFormat
        }

        guard let newConverter = AVAudioConverter(from: hardwareFormat, to: Self.targetFormat) else {
            throw AudioCaptureError.converterCreationFailed
        }

        stateLock.lock()
        self.engine = newEngine
        self.converter = newConverter
        self.levelHandler = onLevel
        self.frameHandler = nil
        self.preRollFrames.removeAll(keepingCapacity: true)
        self.pendingPCM.removeAll(keepingCapacity: true)
        self.mode = .preRoll
        stateLock.unlock()

        // Tap size ~50ms of hardware audio for responsive metering & low latency.
        let tapFrameCount = AVAudioFrameCount(max(512, hardwareFormat.sampleRate * 0.05))
        inputNode.installTap(onBus: 0, bufferSize: tapFrameCount, format: hardwareFormat) { [weak self] buffer, _ in
            self?.processHardwareBuffer(buffer)
        }

        do {
            newEngine.prepare()
            try newEngine.start()
        } catch {
            stop()
            throw AudioCaptureError.engineStartFailed(error.localizedDescription)
        }
    }

    /// Transitions from pre-roll to live streaming, flushing buffered pre-roll frames first.
    /// If pre-roll was not active, starts capturing immediately.
    public func startStreaming(
        deviceID: AudioDeviceID?,
        includePreRoll: Bool = true,
        onFrame: @escaping (Data) -> Void,
        onLevel: ((Float) -> Void)? = nil
    ) throws {
        stateLock.lock()
        let needsStart = (engine == nil || engine?.isRunning == false || mode == .stopped)
        stateLock.unlock()

        if needsStart {
            try startPreRoll(deviceID: deviceID, onLevel: onLevel)
        }

        stateLock.lock()
        let bufferedToFlush: [Data] = includePreRoll ? preRollFrames : []
        preRollFrames.removeAll(keepingCapacity: true)
        if !includePreRoll {
            pendingPCM.removeAll(keepingCapacity: true)
        }
        frameHandler = onFrame
        if let onLevel {
            levelHandler = onLevel
        }
        mode = .streaming
        stateLock.unlock()

        for frame in bufferedToFlush {
            onFrame(frame)
        }
    }

    /// Hot-switches microphone seamlessly if currently recording.
    public func switchDeviceIfActive(to deviceID: AudioDeviceID?) {
        stateLock.lock()
        let currentMode = mode
        let currentFrameHandler = frameHandler
        let currentLevelHandler = levelHandler
        let currentDevice = activeDeviceID
        stateLock.unlock()

        guard currentMode != .stopped, currentDevice != deviceID else { return }

        stop()
        do {
            switch currentMode {
            case .preRoll:
                try startPreRoll(deviceID: deviceID, onLevel: currentLevelHandler)
            case .streaming:
                if let currentFrameHandler {
                    try startStreaming(
                        deviceID: deviceID,
                        includePreRoll: false,
                        onFrame: currentFrameHandler,
                        onLevel: currentLevelHandler
                    )
                }
            case .stopped:
                break
            }
        } catch {
            // Leave cleanly stopped on unexpected hot-plug failure.
        }
    }

    /// Stops capturing and flushes any remaining partial PCM frame if `flushRemaining` is true.
    public func stop(flushRemaining: Bool = false) {
        stateLock.lock()
        let currentEngine = engine
        let remaining = (flushRemaining && mode == .streaming && !pendingPCM.isEmpty) ? pendingPCM : nil
        let handler = frameHandler

        mode = .stopped
        engine = nil
        converter = nil
        activeDeviceID = nil
        frameHandler = nil
        levelHandler = nil
        pendingPCM.removeAll(keepingCapacity: false)
        preRollFrames.removeAll(keepingCapacity: false)
        stateLock.unlock()

        if let currentEngine {
            currentEngine.inputNode.removeTap(onBus: 0)
            currentEngine.stop()
        }

        if let remaining, let handler {
            handler(remaining)
        }
    }

    // MARK: - Resampling & RMS Metering

    private func processHardwareBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        stateLock.lock()
        guard mode != .stopped, let converter else {
            stateLock.unlock()
            return
        }
        stateLock.unlock()

        let ratio = Self.targetSampleRate / inputBuffer.format.sampleRate
        let outputCapacity = AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 32
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: Self.targetFormat,
            frameCapacity: outputCapacity
        ) else {
            return
        }

        var error: NSError?
        var hasProvidedInput = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if hasProvidedInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            hasProvidedInput = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0,
              let int16Channel = outputBuffer.int16ChannelData else {
            return
        }

        let sampleCount = Int(outputBuffer.frameLength)
        let samplesPtr = int16Channel[0]
        let byteCount = sampleCount * Self.bytesPerSample
        let chunkData = Data(bytes: samplesPtr, count: byteCount)

        let normalizedRMS = Self.computeNormalizedRMS(samples: samplesPtr, count: sampleCount)

        var framesToEmit: [Data] = []
        var activeFrameHandler: ((Data) -> Void)?
        var activeLevelHandler: ((Float) -> Void)?

        stateLock.lock()
        guard mode != .stopped else {
            stateLock.unlock()
            return
        }

        activeLevelHandler = levelHandler
        pendingPCM.append(chunkData)

        while pendingPCM.count >= Self.frameByteCount {
            let frame = Data(pendingPCM.prefix(Self.frameByteCount))
            pendingPCM.removeFirst(Self.frameByteCount)

            switch mode {
            case .preRoll:
                preRollFrames.append(frame)
                if preRollFrames.count > maxPreRollFrames {
                    preRollFrames.removeFirst(preRollFrames.count - maxPreRollFrames)
                }
            case .streaming:
                framesToEmit.append(frame)
                activeFrameHandler = frameHandler
            case .stopped:
                break
            }
        }
        stateLock.unlock()

        if let activeLevelHandler {
            activeLevelHandler(normalizedRMS)
        }
        if let activeFrameHandler {
            for frame in framesToEmit {
                activeFrameHandler(frame)
            }
        }
    }

    /// Computes a smooth perceptually scaled 0.0...1.0 RMS level from Int16 PCM samples.
    public static func computeNormalizedRMS(samples: UnsafePointer<Int16>, count: Int) -> Float {
        guard count > 0 else { return 0 }
        var sumSquares: Double = 0
        for i in 0..<count {
            let normalized = Double(samples[i]) / Double(Int16.max)
            sumSquares += normalized * normalized
        }
        let rms = sqrt(sumSquares / Double(count))
        if rms <= 1e-6 { return 0 }
        // Map roughly -55 dB ... -6 dB into 0.0 ... 1.0 for responsive HUD waveforms.
        let db = 20.0 * log10(rms)
        let scaled = (db + 55.0) / 49.0
        return Float(min(1.0, max(0.0, scaled)))
    }
}
