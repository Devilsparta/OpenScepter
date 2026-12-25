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
