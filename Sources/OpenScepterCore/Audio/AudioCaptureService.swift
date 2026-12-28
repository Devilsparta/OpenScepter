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

// Only the session queue talks to the device. The sample queue can keep accepting
// a trigger, a cancellation or a device change while CoreAudio is starting up.
protocol AudioCaptureHardware: AnyObject {
    func start(uid: String?, levelsOnly: Bool, delegate: AVCaptureAudioDataOutputSampleBufferDelegate,
               queue: DispatchQueue, bind: (AVCaptureAudioDataOutput, AVCaptureDevice) -> Bool) throws
    func stop()
}

private final class MacCaptureHardware: AudioCaptureHardware {
    private var session: AVCaptureSession?
    private var output: AVCaptureAudioDataOutput?

    func start(uid deviceUID: String?, levelsOnly: Bool, delegate: AVCaptureAudioDataOutputSampleBufferDelegate,
               queue: DispatchQueue, bind: (AVCaptureAudioDataOutput, AVCaptureDevice) -> Bool) throws {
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
        output.setSampleBufferDelegate(delegate, queue: queue)

        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw AudioCaptureError.sessionStartFailed("无法添加音频采集输出通道。")
        }
        session.addOutput(output)
        session.commitConfiguration()

        guard bind(output, resolvedDevice) else { return }
        self.session = session
        self.output = output
        session.startRunning()
        if !session.isRunning {
            throw AudioCaptureError.sessionStartFailed("AVCaptureSession 启动失败。")
        }
    }

    func stop() {
        output?.setSampleBufferDelegate(nil, queue: nil)
        session?.stopRunning()
        output = nil
        session = nil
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

    public static let warmIdleSeconds: TimeInterval = 25
    private enum CaptureMode { case stopped, coasting, preRoll, streaming, preview }
    private let sessionQueue = DispatchQueue(label: "com.openscepter.audio.session", qos: .userInitiated)
    let sampleQueue = DispatchQueue(label: "com.openscepter.audio.avcapture", qos: .userInteractive)
    private let hardware: AudioCaptureHardware
    private let warmDuration: TimeInterval
    private let maxIdleBytes: Int
    private let authorized: () -> Bool
    private let sampleKey = DispatchSpecificKey<Bool>()

    // Confined to sampleQueue, including the resampler and all transitions.
    private var generation = 0
    private var timeout: DispatchWorkItem?
    private var mode: CaptureMode = .stopped
    private var audioOutput: AVCaptureAudioDataOutput?
    private var activeDeviceUID: String?
    private var activeDigitalGain: Float = standardDigitalGain
    private var resampler: AVAudioConverter?
    private var resamplerInputSampleRate: Double = 0
    private var pendingPCM = Data()
    private var frameHandler: ((Data) -> Void)?
    private var levelHandler: ((Float) -> Void)?
    /// Startup runs asynchronously. Notify UI only for the still-current capture.
    public var onStartFailure: ((Error) -> Void)?

    public convenience init(maxPreRollFrames: Int = 4) {
        self.init(hardware: MacCaptureHardware(), maxPreRollFrames: maxPreRollFrames,
                  warmDuration: Self.warmIdleSeconds, authorized: { Self.authorizationStatus() == .authorized })
    }

    init(hardware: AudioCaptureHardware, maxPreRollFrames: Int = 4, warmDuration: TimeInterval = AudioCaptureService.warmIdleSeconds,
         authorized: @escaping () -> Bool) {
        self.hardware = hardware
        self.warmDuration = warmDuration
        self.authorized = authorized
        maxIdleBytes = max(1, maxPreRollFrames) * Self.frameByteCount
        super.init()
        sampleQueue.setSpecific(key: sampleKey, value: true)
    }

    deinit {
        timeout?.cancel()
        sessionQueue.async { [hardware] in hardware.stop() }
    }

    private func withSamples<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: sampleKey) != nil { return try block() }
        return try sampleQueue.sync(execute: block)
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

    public var isCaptureActive: Bool { withSamples { mode != .stopped } }

    /// Pickup and key-up share this short-lived standby. Neither path acquires a HID lease.
    public func warmPreRoll(deviceUID: String?, deviceName: String? = nil) throws {
        try withSamples {
            guard mode == .stopped || mode == .coasting else { return }
            try ensureCapture(deviceUID, deviceName, preview: false)
            coast()
        }
    }

    /// Freeze the rolling cutoff at key-down. The gesture decision itself can take
    /// longer than 400 ms, so frames from here to startStreaming must not roll off.
    public func startPreRoll(deviceUID: String?, deviceName: String? = nil,
                             onLevel: ((Float) -> Void)? = nil) throws {
        try withSamples {
            try ensureCapture(deviceUID, deviceName, preview: false)
            timeout?.cancel()
            mode = .preRoll
            levelHandler = onLevel
        }
    }

    public func startLevelPreview(_ device: AudioInputDevice, level: @escaping (Float) -> Void) throws {
        try withSamples {
            try ensureCapture(device.uid, device.name, preview: true)
            mode = .preview
            levelHandler = level
        }
    }

    private func ensureCapture(_ uid: String?, _ name: String?, preview: Bool) throws {
        guard authorized() else { throw AudioCaptureError.microphonePermissionDenied }
        if mode != .stopped, activeDeviceUID == uid, (mode == .preview) == preview { return }
        stopCapture()
        activeDeviceUID = uid
        generation &+= 1
        let id = generation
        sessionQueue.async { [weak self] in
            guard let self, self.withSamples({ self.generation == id }) else { return }
            do {
                try self.hardware.start(uid: uid, levelsOnly: preview, delegate: self, queue: self.sampleQueue) { output, device in
                    self.withSamples {
                        guard self.generation == id else { return false }
                        self.audioOutput = output
                        self.activeDigitalGain = Self.recommendedDigitalGain(
                            deviceName: name ?? device.localizedName, deviceUID: device.uniqueID)
                        return true
                    }
                }
            } catch {
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let report = self.withSamples {
                        guard self.generation == id else { return false }
                        let visible = self.mode == .streaming || self.mode == .preview
                        self.stopCapture()
                        return visible
                    }
                    if report { self.onStartFailure?(error) }
                }
            }
        }
    }

    public func startStreaming(
        deviceUID: String?, deviceName: String? = nil, includePreRoll: Bool = true,
        onFrame: @escaping (Data) -> Void, onLevel: ((Float) -> Void)? = nil
    ) throws {
        try withSamples {
            try ensureCapture(deviceUID, deviceName, preview: false)
            timeout?.cancel()
            if !includePreRoll && mode != .coasting { pendingPCM = Data() }
            frameHandler = onFrame
            levelHandler = onLevel ?? levelHandler
            mode = .streaming
            drainFrames()
        }
    }

    /// Do not silently transfer a warm microphone to a different device.
    public func switchDeviceIfActive(to deviceUID: String?, deviceName: String? = nil) {
        withSamples {
            guard mode != .stopped, activeDeviceUID != deviceUID else { return }
            let prior = mode
            let frame = frameHandler
            let level = levelHandler
            stopCapture()
            do {
                if prior == .streaming, let frame {
                    try startStreaming(deviceUID: deviceUID, deviceName: deviceName, includePreRoll: false,
                                       onFrame: frame, onLevel: level)
                } else if prior == .preRoll {
                    try startPreRoll(deviceUID: deviceUID, deviceName: deviceName, onLevel: level)
                }
            } catch {
                let id = generation
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.withSamples({ self.generation == id }) else { return }
                    self.onStartFailure?(error)
                }
            }
        }
    }

    public func finishStreamingAndCoast() {
        withSamples {
            guard mode == .streaming else { return }
            let tail = pendingPCM
            let handler = frameHandler
            pendingPCM = Data()
            coast()
            if !tail.isEmpty { handler?(tail) }
        }
    }

    private func coast() {
        timeout?.cancel()
        mode = .coasting
        levelHandler = nil
        frameHandler = nil
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .coasting else { return }
            self.stopCapture()
        }
        timeout = work
        sampleQueue.asyncAfter(deadline: .now() + warmDuration, execute: work)
    }

    public func stop(flushRemaining: Bool = false) {
        withSamples {
            let tail = pendingPCM
            let handler = frameHandler
            stopCapture()
            if flushRemaining, !tail.isEmpty { handler?(tail) }
        }
    }

    private func stopCapture() {
        timeout?.cancel()
        timeout = nil
        guard mode != .stopped else { return }
        generation &+= 1
        mode = .stopped
        audioOutput = nil
        activeDeviceUID = nil
        resampler = nil
        resamplerInputSampleRate = 0
        frameHandler = nil
        levelHandler = nil
        pendingPCM = Data()
        sessionQueue.async { [hardware] in hardware.stop() }
    }

    // MARK: - AVCaptureAudioDataOutputSampleBufferDelegate

    public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard output === audioOutput, mode != .stopped else { return }
        let gain = activeDigitalGain
        let meter = mode == .preview ? levelHandler : nil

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

        consumePCM(chunkData)
        levelHandler?(normalizedRMS)
    }

    func consumePCM(_ data: Data) {
        dispatchPrecondition(condition: .onQueue(sampleQueue))
        guard mode != .stopped, mode != .preview else { return }
        pendingPCM.append(data)
        if mode == .coasting, pendingPCM.count > maxIdleBytes {
            pendingPCM.removeFirst(pendingPCM.count - maxIdleBytes)
        }
        drainFrames()
    }

    private func drainFrames() {
        while mode == .streaming, pendingPCM.count >= Self.frameByteCount {
            let frame = Data(pendingPCM.prefix(Self.frameByteCount))
            pendingPCM.removeFirst(Self.frameByteCount)
            frameHandler?(frame)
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
