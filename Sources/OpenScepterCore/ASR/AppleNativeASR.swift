import AVFoundation
import Foundation
import Speech

public enum AppleNativeASRError: LocalizedError {
    case permissionDenied
    case recognizerUnavailable(String)
    case sessionNotStarted

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得 macOS 语音识别权限，请在“系统设置 → 隐私与安全性 → 语音识别”中允许 OpenScepter。"
        case .recognizerUnavailable(let locale):
            return "当前系统不支持或未启用语言为 \(locale) 的原生语音识别。"
        case .sessionNotStarted:
            return "原生语音识别会话尚未启动。"
        }
    }
}

/// Keyless fallback ASR provider powered by macOS `SFSpeechRecognizer`.
/// Accepts the same 16kHz Int16 Mono PCM frames produced by `AudioCaptureService`.
public final class AppleNativeASR: ASREngine {
    private let localeIdentifier: String
    private let contextualStrings: [String]

    private let lock = NSLock()
    private var recognizer: SFSpeechRecognizer?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var latestText: String = ""
    private var finalContinuation: CheckedContinuation<String, Error>?
    private var terminalResult: Result<String, Error>?

    public init(localeIdentifier: String = "zh-CN", contextualStrings: [String] = []) {
        self.localeIdentifier = localeIdentifier
        self.contextualStrings = contextualStrings
    }

    public static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    public func testConnection() async throws -> ASRConnectionTestResult {
        let start = Date()
        guard await Self.requestSpeechAuthorization() == .authorized else {
            throw AppleNativeASRError.permissionDenied
        }
        guard SFSpeechRecognizer(locale: Locale(identifier: localeIdentifier))?.isAvailable == true else {
            throw AppleNativeASRError.recognizerUnavailable(localeIdentifier)
        }
        return .init(successMessage: "系统识别可用", latencyMs: Int(-start.timeIntervalSinceNow * 1000))
    }

    public func startSession(
        onPartial: @escaping @Sendable (String) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async throws {
        await cancelSession()

        let authStatus = await Self.requestSpeechAuthorization()
        guard authStatus == .authorized else {
            throw AppleNativeASRError.permissionDenied
        }

        let locale = Locale(identifier: localeIdentifier)
        guard let speechRecognizer = SFSpeechRecognizer(locale: locale), speechRecognizer.isAvailable else {
            throw AppleNativeASRError.recognizerUnavailable(localeIdentifier)
        }

        let audioRequest = SFSpeechAudioBufferRecognitionRequest()
        audioRequest.shouldReportPartialResults = true
        if !contextualStrings.isEmpty {
            audioRequest.contextualStrings = contextualStrings
        }
        if #available(macOS 13.0, *) {
            audioRequest.addsPunctuation = true
        }

        lock.withLock {
            self.recognizer = speechRecognizer
            self.request = audioRequest
            self.latestText = ""
            self.terminalResult = nil
            self.finalContinuation = nil
        }

        let task = speechRecognizer.recognitionTask(with: audioRequest) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                if !text.isEmpty {
                    self.lock.withLock { self.latestText = text }
                    onPartial(text)
                }
                if result.isFinal {
                    self.resolveTerminal(.success(text))
                }
            }
            if let error {
                let fallback = self.lock.withLock { self.latestText }
                if !fallback.isEmpty {
                    self.resolveTerminal(.success(fallback))
                } else {
                    self.resolveTerminal(.failure(error))
                    onError(error)
                }
            }
        }

        lock.withLock {
            self.recognitionTask = task
        }
    }

    public func sendAudioFrame(_ pcmData: Data) async throws {
        let activeRequest: SFSpeechAudioBufferRecognitionRequest? = lock.withLock { request }
        guard let activeRequest else {
            throw AppleNativeASRError.sessionNotStarted
        }
        guard !pcmData.isEmpty else { return }

        let frameCount = pcmData.count / AudioCaptureService.bytesPerSample
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: AudioCaptureService.targetFormat,
                  frameCapacity: AVAudioFrameCount(frameCount)
              ),
              let dst = buffer.int16ChannelData?[0] else {
            return
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        pcmData.withUnsafeBytes { rawBuf in
            guard let src = rawBuf.bindMemory(to: Int16.self).baseAddress else { return }
            dst.update(from: src, count: frameCount)
        }
        activeRequest.append(buffer)
    }

    public func finishSession() async throws -> String {
        let activeRequest: SFSpeechAudioBufferRecognitionRequest? = lock.withLock { request }
        guard let activeRequest else {
            throw AppleNativeASRError.sessionNotStarted
        }

        defer { cleanup() }
        activeRequest.endAudio()

        let text: String = try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask { [weak self] in
                guard let self else { return "" }
                return try await self.waitForFinalResult()
            }
            group.addTask { [weak self] in
                try await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self else { return "" }
                let fallback = self.lock.withLock { self.latestText }
                // Cancelling the group alone cannot wake a suspended checked continuation.
                self.resolveTerminal(.success(fallback))
                return fallback
            }
            let first = try await group.next() ?? ""
            group.cancelAll()
            return first
        }

        return text
    }

    public func cancelSession() async {
        let (req, task, continuation) = lock.withLock {
            () -> (SFSpeechAudioBufferRecognitionRequest?, SFSpeechRecognitionTask?, CheckedContinuation<String, Error>?) in
            let r = request
            let t = recognitionTask
            let cont = finalContinuation
            request = nil
            recognitionTask = nil
            finalContinuation = nil
            return (r, t, cont)
        }

        req?.endAudio()
        task?.cancel()
        continuation?.resume(returning: "")
    }

    private func waitForFinalResult() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            let existing: Result<String, Error>? = lock.withLock {
                if let result = terminalResult {
                    return result
                }
                finalContinuation = continuation
                return nil
            }
            if let existing {
                continuation.resume(with: existing)
            }
        }
    }

    private func resolveTerminal(_ result: Result<String, Error>) {
        let continuation: CheckedContinuation<String, Error>? = lock.withLock {
            guard terminalResult == nil else {
                return nil
            }
            terminalResult = result
            let cont = finalContinuation
            finalContinuation = nil
            return cont
        }

        continuation?.resume(with: result)
    }

    private func cleanup() {
        let task: SFSpeechRecognitionTask? = lock.withLock {
            let t = recognitionTask
            request = nil
            recognitionTask = nil
            return t
        }
        task?.finish()
    }
}
