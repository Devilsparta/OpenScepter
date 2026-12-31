import Foundation

public struct ASRConnectionTestResult: Sendable {
    public let successMessage: String
    public let latencyMs: Int

    public init(successMessage: String, latencyMs: Int) {
        self.successMessage = successMessage
        self.latencyMs = latencyMs
    }
}

public protocol ASRProvider: AnyObject {
    func startSession(
        onPartial: @escaping @Sendable (String) -> Void,
        onError: @escaping @Sendable (Error) -> Void
    ) async throws

    func sendAudioFrame(_ pcmData: Data) async throws

    func finishSession() async throws -> String

    func cancelSession() async
}

public protocol ASREngine: ASRProvider {
    func testConnection() async throws -> ASRConnectionTestResult
}

/// Only explicit silence can stand in for an empty instruction. Transport, authorization
/// and cancellation failures must never trigger a silent replacement of the user's draft.
public enum MouthpieceSpeech {
    public static func isNoSpeech(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == "kAFAssistantErrorDomain" && nsError.code == 1110 { return true }
        let message = nsError.localizedDescription.lowercased()
        return ["no speech detected", "no speech recognized", "no_speech", "empty speech",
                "未检测到语音", "未识别到语音"].contains { message.contains($0) }
    }

    public static func finish(_ provider: ASRProvider?) async throws -> String {
        do {
            return try await provider?.finishSession() ?? ""
        } catch where isNoSpeech(error) {
            await provider?.cancelSession()
            return ""
        }
    }
}
