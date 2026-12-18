import AVFoundation
import AudioToolbox
import CoreAudio
import CoreMedia
import Foundation

public enum AudioCaptureError: LocalizedError {
    case microphonePermissionDenied
    case noInputDeviceAvailable
    case invalidHardwareFormat
    case converterCreationFailed
    case sessionStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "未获得麦克风权限，请在“系统设置 → 隐私与安全性 → 麦克风”中允许 OpenScepter。"
        case .noInputDeviceAvailable:
            return "未找到可用的音频输入设备。"
        case .invalidHardwareFormat:
            return "无法读取所选麦克风的音频输入格式。"
        case .converterCreationFailed:
            return "无法初始化 16kHz PCM 音频重采样转换器。"
        case .sessionStartFailed(let reason):
            return "启动音频采集失败：\(reason)"
        }
    }
}

/// Captures microphone audio via `AVCaptureSession` + `AVCaptureDeviceInput` + `AVCaptureAudioDataOutput`
/// (aligned with official `ScepterAvCaptureRecorder`), avoiding `AVAudioEngine` non-default device
/// sample-rate/channel negotiation bugs that can yield silent all-zero buffers.
///
/// Pipeline:
/// 1. Bind exact microphone via `AVCaptureDevice(uniqueID:)` (falling back to `.default(for: .audio)`).
/// 2. Multi-channel Stereo -> Mono active-energy downmix (never discards ch1 when ch0 is silent).
/// 3. Anti-aliased resampling to `16000 Hz` Mono Float32 via `AVAudioConverter`.
/// 4. Smooth `tanh` soft-limiter digital gain (`4.8x` for WhisPrompt wireless mic, `1.6x` for standard mics).
/// 5. Output exact `100ms` (`1600 samples × 2 bytes = 3200 bytes`) `16kHz Int16 Mono` PCM frames
///    with a pre-roll ring buffer and normalized perceptual RMS metering.
public final class AudioCaptureService: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    public static let targetSampleRate: Double = 16_000
    public static let targetChannels: AVAudioChannelCount = 1
    public static let bytesPerSample: Int = 2
    /// 100ms @ 16kHz Int16 Mono = 1600 samples * 2 bytes = 3200 bytes.
    public static let frameByteCount: Int = 3_200

    /// Default soft-limited digital gain for WhisPrompt wireless mic (~0.6% raw RMS).
    public static let whisPromptDigitalGain: Float = 4.8
    /// Default gentle digital gain for built-in / standard microphones.
    public static let standardDigitalGain: Float = 1.6

    public static let targetFormat: AVAudioFormat = {
        AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: targetSampleRate,
            channels: targetChannels,
            interleaved: true
        )!
    }()

    private static let targetMonoFloatFormat: AVAudioFormat = {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: targetChannels,
            interleaved: false
        )!
    }()

    private enum CaptureMode {
        case stopped
        case preRoll
        case streaming
    }

    private let stateLock = NSLock()
    private let sampleQueue = DispatchQueue(label: "com.openscepter.audio.avcapture", qos: .userInteractive)

    private var mode: CaptureMode = .stopped
    private var captureSession: AVCaptureSession?
    private var audioOutput: AVCaptureAudioDataOutput?
    private var activeDeviceUID: String?
    private var activeDeviceName: String?
    private var activeDigitalGain: Float = standardDigitalGain
    private var levelsOnly = false

    private var resampler: AVAudioConverter?
    private var resamplerInputSampleRate: Double = 0

    private var pendingPCM = Data()
    private var preRollFrames: [Data] = []
    private let maxPreRollFrames: Int

    private var frameHandler: ((Data) -> Void)?
    private var levelHandler: ((Float) -> Void)?

    public init(maxPreRollFrames: Int = 8) {
        self.maxPreRollFrames = max(1, maxPreRollFrames)
        super.init()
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

    /// Selects the digital gain factor based on device name / UID.
    public static func recommendedDigitalGain(deviceName: String?, deviceUID: String?) -> Float {
        let nameMatch = deviceName?.localizedCaseInsensitiveContains("WhisPrompt") == true
        let uidMatch = deviceUID?.localizedCaseInsensitiveContains("WhisPrompt") == true
        return (nameMatch || uidMatch) ? whisPromptDigitalGain : standardDigitalGain
    }

    /// Starts pre-roll recording into the ring buffer immediately on `.trigger` / keyDown so
    /// the first syllable is never clipped while awaiting gesture confirmation.
    public func startPreRoll(
        deviceUID: String?,
        deviceName: String? = nil,
        onLevel: ((Float) -> Void)? = nil
    ) throws {
        try startCapture(deviceUID: deviceUID, deviceName: deviceName, levelsOnly: false, onLevel: onLevel)
    }

    public func startLevelPreview(_ device: AudioInputDevice, level: @escaping (Float) -> Void) throws {
        try startCapture(deviceUID: device.uid, deviceName: device.name, levelsOnly: true, onLevel: level)
    }

    private func startCapture(
        deviceUID: String?,
        deviceName: String?,
        levelsOnly: Bool,
        onLevel: ((Float) -> Void)?
    ) throws {
        stateLock.lock()
        let alreadyRunning = (
            mode != .stopped
                && self.levelsOnly == levelsOnly
                && activeDeviceUID == deviceUID
                && captureSession?.isRunning == true
        )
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

        let resolvedDevice: AVCaptureDevice
        if let uid = deviceUID, !uid.isEmpty, let matched = AVCaptureDevice(uniqueID: uid) {
            resolvedDevice = matched
        } else if !levelsOnly, let fallback = AVCaptureDevice.default(for: .audio) {
            resolvedDevice = fallback
        } else {
            throw AudioCaptureError.noInputDeviceAvailable
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: resolvedDevice)
        } catch {
            throw AudioCaptureError.sessionStartFailed(error.localizedDescription)
        }

        let session = AVCaptureSession()
        session.beginConfiguration()

        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw AudioCaptureError.sessionStartFailed("无法绑定麦克风输入设备：\(resolvedDevice.localizedName)")
        }
        session.addInput(input)

        let output = AVCaptureAudioDataOutput()
        // Keep nil audioSettings so macOS delivers raw native multi-channel buffers without
        // silently dropping channel 1 on stereo USB microphones like WhisPrompt Mic Stream.
        output.audioSettings = nil
        output.setSampleBufferDelegate(self, queue: sampleQueue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw AudioCaptureError.sessionStartFailed("无法添加音频采集输出通道。")
        }
        session.addOutput(output)
        session.commitConfiguration()

        let resolvedName = deviceName ?? resolvedDevice.localizedName
        let resolvedUID = resolvedDevice.uniqueID
        let gain = Self.recommendedDigitalGain(deviceName: resolvedName, deviceUID: resolvedUID)

        stateLock.lock()
        self.captureSession = session
        self.levelsOnly = levelsOnly
        self.audioOutput = output
        self.activeDeviceUID = deviceUID ?? resolvedUID
        self.activeDeviceName = resolvedName
        self.activeDigitalGain = gain
        self.resampler = nil
        self.resamplerInputSampleRate = 0
        self.levelHandler = onLevel
        self.frameHandler = nil
        self.preRollFrames.removeAll(keepingCapacity: true)
        self.pendingPCM.removeAll(keepingCapacity: true)
        self.mode = .preRoll
        stateLock.unlock()

        session.startRunning()
        if !session.isRunning {
            stop()
            throw AudioCaptureError.sessionStartFailed("AVCaptureSession 启动失败。")
        }
    }

    /// Transitions from pre-roll to live streaming, flushing buffered pre-roll frames first.
    /// If pre-roll was not active, starts capturing immediately.
    public func startStreaming(
        deviceUID: String?,
        deviceName: String? = nil,
        includePreRoll: Bool = true,
        onFrame: @escaping (Data) -> Void,
        onLevel: ((Float) -> Void)? = nil
    ) throws {
        stateLock.lock()
        let needsStart = (
            captureSession == nil
                || levelsOnly
                || captureSession?.isRunning == false
                || mode == .stopped
                || (deviceUID != nil && activeDeviceUID != deviceUID)
        )
        stateLock.unlock()

        if needsStart {
            try startPreRoll(deviceUID: deviceUID, deviceName: deviceName, onLevel: onLevel)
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
    public func switchDeviceIfActive(to deviceUID: String?, deviceName: String? = nil) {
        stateLock.lock()
        let currentMode = mode
        let currentFrameHandler = frameHandler
        let currentLevelHandler = levelHandler
        let currentUID = activeDeviceUID
        let previewing = levelsOnly
        stateLock.unlock()

        guard currentMode != .stopped, currentUID != deviceUID else { return }

        stop()
        guard !previewing else { return }
        do {
            switch currentMode {
            case .preRoll:
                try startPreRoll(deviceUID: deviceUID, deviceName: deviceName, onLevel: currentLevelHandler)
            case .streaming:
                if let currentFrameHandler {
                    try startStreaming(
                        deviceUID: deviceUID,
                        deviceName: deviceName,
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
        let session = captureSession
        let output = audioOutput
        let remaining = (flushRemaining && mode == .streaming && !pendingPCM.isEmpty) ? pendingPCM : nil
        let handler = frameHandler

        mode = .stopped
        captureSession = nil
        audioOutput = nil
        activeDeviceUID = nil
        activeDeviceName = nil
        resampler = nil
        resamplerInputSampleRate = 0
        frameHandler = nil
        levelHandler = nil
        pendingPCM.removeAll(keepingCapacity: false)
        preRollFrames.removeAll(keepingCapacity: false)
        stateLock.unlock()

        output?.setSampleBufferDelegate(nil, queue: nil)
        if let session, session.isRunning {
            session.stopRunning()
        }

        if let remaining, let handler {
            handler(remaining)
        }
    }

    // MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        stateLock.lock()
        let currentMode = mode
        let gain = activeDigitalGain
        let meter = levelsOnly ? levelHandler : nil
        stateLock.unlock()
        guard currentMode != .stopped else { return }

        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return
        }
        let asbd = asbdPtr.pointee
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0, asbd.mSampleRate > 0, asbd.mChannelsPerFrame > 0 else { return }

        guard let monoFloat = extractDownmixedMonoFloat(sampleBuffer: sampleBuffer, asbd: asbd, frameCount: frameCount),
              !monoFloat.isEmpty else {
            return
        }

        // Preview uses the selected device's native rate. Never buffer or forward its PCM.
        if let meter {
            let samples = Self.applySoftLimitedGain(samples: monoFloat, gain: gain)
            samples.withUnsafeBufferPointer { buffer in
                if let base = buffer.baseAddress { meter(Self.computeNormalizedRMS(samples: base, count: buffer.count)) }
            }
            return
        }
        let resampled16k = resampleMonoFloatTo16k(monoFloat, inputSampleRate: asbd.mSampleRate)
        guard !resampled16k.isEmpty else { return }

        let gainedInt16 = Self.applySoftLimitedGain(samples: resampled16k, gain: gain)
        guard !gainedInt16.isEmpty else { return }

        let normalizedRMS: Float = gainedInt16.withUnsafeBufferPointer { buf in
            guard let base = buf.baseAddress else { return 0 }
            return Self.computeNormalizedRMS(samples: base, count: buf.count)
        }
        let chunkData = gainedInt16.withUnsafeBufferPointer { buf in
            Data(buffer: buf)
        }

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

    // MARK: - PCM Extraction, Stereo->Mono Downmix, Resampling & Soft-Limiter AGC

    private func extractDownmixedMonoFloat(
        sampleBuffer: CMSampleBuffer,
        asbd: AudioStreamBasicDescription,
        frameCount: Int
    ) -> [Float]? {
        var blockBuffer: CMBlockBuffer?
        var neededSize = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &neededSize,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: 0,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr || neededSize > 0 else { return nil }

        let rawABL = UnsafeMutableRawPointer.allocate(
            byteCount: max(neededSize, MemoryLayout<AudioBufferList>.size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawABL.deallocate() }

        let ablPtr = rawABL.assumingMemoryBound(to: AudioBufferList.self)
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: ablPtr,
            bufferListSize: max(neededSize, MemoryLayout<AudioBufferList>.size),
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
        guard !buffers.isEmpty else { return nil }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bits = Int(asbd.mBitsPerChannel)
        let channels = Int(asbd.mChannelsPerFrame)

        // Extract into planar [channel][frame] normalized Float32 arrays.
        var planar = [[Float]](repeating: [Float](repeating: 0, count: frameCount), count: channels)

        if isNonInterleaved {
            let count = min(channels, buffers.count)
            for ch in 0..<count {
                guard let mData = buffers[ch].mData else { continue }
                let byteLen = Int(buffers[ch].mDataByteSize)
                if isFloat && bits == 32 {
                    let avail = min(frameCount, byteLen / MemoryLayout<Float>.size)
                    let ptr = mData.assumingMemoryBound(to: Float.self)
                    for i in 0..<avail { planar[ch][i] = ptr[i] }
                } else if isSignedInt && bits == 16 {
                    let avail = min(frameCount, byteLen / MemoryLayout<Int16>.size)
                    let ptr = mData.assumingMemoryBound(to: Int16.self)
                    for i in 0..<avail { planar[ch][i] = Float(ptr[i]) / 32768.0 }
                } else if isSignedInt && bits == 32 {
                    let avail = min(frameCount, byteLen / MemoryLayout<Int32>.size)
                    let ptr = mData.assumingMemoryBound(to: Int32.self)
                    for i in 0..<avail { planar[ch][i] = Float(Double(ptr[i]) / 2_147_483_648.0) }
                } else {
                    return nil
                }
            }
        } else {
            guard let mData = buffers[0].mData else { return nil }
            let byteLen = Int(buffers[0].mDataByteSize)
            if isFloat && bits == 32 {
                let avail = min(frameCount, byteLen / (MemoryLayout<Float>.size * channels))
                let ptr = mData.assumingMemoryBound(to: Float.self)
                for i in 0..<avail {
                    let base = i * channels
                    for ch in 0..<channels {
                        planar[ch][i] = ptr[base + ch]
                    }
                }
            } else if isSignedInt && bits == 16 {
                let avail = min(frameCount, byteLen / (MemoryLayout<Int16>.size * channels))
                let ptr = mData.assumingMemoryBound(to: Int16.self)
                for i in 0..<avail {
                    let base = i * channels
                    for ch in 0..<channels {
                        planar[ch][i] = Float(ptr[base + ch]) / 32768.0
                    }
                }
            } else if isSignedInt && bits == 32 {
                let avail = min(frameCount, byteLen / (MemoryLayout<Int32>.size * channels))
                let ptr = mData.assumingMemoryBound(to: Int32.self)
                for i in 0..<avail {
                    let base = i * channels
                    for ch in 0..<channels {
                        planar[ch][i] = Float(Double(ptr[base + ch]) / 2_147_483_648.0)
                    }
                }
            } else {
                return nil
            }
        }

        return Self.downmixPlanarToMono(channels: planar)
    }

    /// Mixes multi-channel planar Float32 audio into mono without losing signal when one channel
    /// is silent (e.g. mono microphone routed onto only ch1 of a 2-channel USB audio stream).
    public static func downmixPlanarToMono(channels: [[Float]]) -> [Float] {
        guard !channels.isEmpty else { return [] }
        if channels.count == 1 {
            return channels[0]
        }
        let frameCount = channels.map(\.count).min() ?? 0
        guard frameCount > 0 else { return [] }

        // Measure per-channel RMS energy to detect dead/silent channels.
        var rmsPerChannel = [Double](repeating: 0, count: channels.count)
        var maxRMS: Double = 0
        for (idx, ch) in channels.enumerated() {
            var sumSq: Double = 0
            for i in 0..<frameCount {
                let v = Double(ch[i])
                sumSq += v * v
            }
            let rms = sqrt(sumSq / Double(frameCount))
            rmsPerChannel[idx] = rms
            if rms > maxRMS { maxRMS = rms }
        }

        // Include all channels whose energy is at least 5% of the loudest channel.
        // If all channels are effectively silent, average all of them normally.
        let activeIndices: [Int]
        if maxRMS > 1e-6 {
            let threshold = maxRMS * 0.05
            let filtered = rmsPerChannel.enumerated().compactMap { $0.element >= threshold ? $0.offset : nil }
            activeIndices = filtered.isEmpty ? Array(0..<channels.count) : filtered
        } else {
            activeIndices = Array(0..<channels.count)
        }

        let invCount = 1.0 / Float(activeIndices.count)
        var mono = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            var sum: Float = 0
            for chIdx in activeIndices {
                sum += channels[chIdx][i]
            }
            mono[i] = sum * invCount
        }
        return mono
    }

    /// Applies smooth `tanh` soft-limiting digital gain and quantizes into `Int16` (`[-32768, 32767]`).
    /// Quiet/normal wireless speech (`~0.6% RMS`) stays linear while loud peaks smoothly saturate without clipping.
    public static func applySoftLimitedGain(samples: [Float], gain: Float) -> [Int16] {
        guard !samples.isEmpty else { return [] }
        let safeGain = Double(max(0.0, gain))
        var out = [Int16](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let amplified = Double(samples[i]) * safeGain
            let softLimited = tanh(amplified)
            let scaled = (softLimited * 32767.0).rounded()
            let clamped = max(-32768.0, min(32767.0, scaled))
            out[i] = Int16(clamped)
        }
        return out
    }

    private func resampleMonoFloatTo16k(_ samples: [Float], inputSampleRate: Double) -> [Float] {
        guard !samples.isEmpty else { return [] }
        if abs(inputSampleRate - Self.targetSampleRate) < 1.0 {
            return samples
        }

        let converter: AVAudioConverter?
        if let existing = resampler, abs(resamplerInputSampleRate - inputSampleRate) < 1.0 {
            converter = existing
        } else if let inputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: inputSampleRate,
            channels: 1,
            interleaved: false
        ), let newConverter = AVAudioConverter(from: inputFormat, to: Self.targetMonoFloatFormat) {
            self.resampler = newConverter
            self.resamplerInputSampleRate = inputSampleRate
            converter = newConverter
        } else {
            converter = nil
        }

        guard let converter,
              let inputBuffer = AVAudioPCMBuffer(
                pcmFormat: converter.inputFormat,
                frameCapacity: AVAudioFrameCount(samples.count)
              ),
              let inData = inputBuffer.floatChannelData?[0] else {
            return Self.linearResampleMono(samples, fromRate: inputSampleRate, toRate: Self.targetSampleRate)
        }

        inputBuffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                inData.update(from: base, count: samples.count)
            }
        }

        let ratio = Self.targetSampleRate / inputSampleRate
        let outCap = AVAudioFrameCount(ceil(Double(samples.count) * ratio)) + 32
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: Self.targetMonoFloatFormat,
            frameCapacity: outCap
        ) else {
            return []
        }

        var error: NSError?
        var provided = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return inputBuffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0,
              let outData = outputBuffer.floatChannelData?[0] else {
            return []
        }

        let count = Int(outputBuffer.frameLength)
        return Array(UnsafeBufferPointer(start: outData, count: count))
    }

    /// Lightweight fallback resampler if `AVAudioConverter` initialization is unavailable.
    public static func linearResampleMono(_ samples: [Float], fromRate: Double, toRate: Double) -> [Float] {
        guard !samples.isEmpty, fromRate > 0, toRate > 0 else { return [] }
        let outCount = max(1, Int((Double(samples.count) * toRate / fromRate).rounded()))
        let step = fromRate / toRate
        var result = [Float](repeating: 0, count: outCount)
        let lastIdx = samples.count - 1
        for i in 0..<outCount {
            let srcPos = Double(i) * step
            let idx0 = min(lastIdx, Int(srcPos))
            let idx1 = min(lastIdx, idx0 + 1)
            let frac = Float(srcPos - Double(idx0))
            result[i] = samples[idx0] * (1.0 - frac) + samples[idx1] * frac
        }
        return result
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
