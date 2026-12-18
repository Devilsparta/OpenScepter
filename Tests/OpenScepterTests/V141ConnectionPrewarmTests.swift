import Foundation
import Testing
import os
@testable import OpenScepterCore

private final class ProbeProtocol: URLProtocol {
    struct State {
        var requests: [URLRequest] = []
        var status: Int? = 200
        var onFirstRequest: (@Sendable () -> Void)?
    }

    static let state = OSAllocatedUnfairLock(initialState: State())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let (status, callback) = Self.state.withLock { [request] state in
            state.requests.append(request)
            return (state.status, state.requests.count == 1 ? state.onFirstRequest : nil)
        }
        callback?()
        guard let status else {
            client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            return
        }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/2", headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if request.httpMethod == "POST" {
            let stream = """
            data: {"choices":[{"delta":{"content":"OK"}}]}

            data: [DONE]

            """
            client?.urlProtocol(self, didLoad: Data(stream.utf8))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("v1.4.1 LLM connection prewarming", .serialized)
struct V141ConnectionPrewarmTests {
    private let base = "https://api.example.test"
    private let clock = OSAllocatedUnfairLock(initialState: TimeInterval.zero)
    private let session: URLSession
    private let warmer: LLMConnectionPrewarmer
    private var requests: [URLRequest] { ProbeProtocol.state.withLock { $0.requests } }

    init() {
        ProbeProtocol.state.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ProbeProtocol.self]
        session = URLSession(configuration: config)
        warmer = LLMConnectionPrewarmer(session: session) { [clock] in clock.withLock { $0 } }
    }

    @Test func sharedPoolConfiguration() {
        let session = LLMConnectionPool.sharedSession
        #expect(session === LLMConnectionPool.sharedSession)
        #expect(session.configuration.httpMaximumConnectionsPerHost == 4)
        #expect(session.configuration.urlCache == nil)
        #expect(session.configuration.httpCookieStorage == nil)
        #expect(!session.configuration.httpShouldSetCookies)
    }

    @Test(arguments: [200, 401, 404, 405])
    func anonymousBodylessHEADAndCooldown(status: Int) async throws {
        ProbeProtocol.state.withLock { $0.status = status }
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "sk-test")?.value
        clock.withLock { $0 = 14.999 }
        for _ in 0..<5 {
            await warmer.prewarmIfNeeded(baseURL: "https://API.example.test:443/v1", apiKey: "sk-test")?.value
        }
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.url?.absoluteString == "\(base)/v1/chat/completions")
        #expect(request.httpMethod == "HEAD")
        #expect(request.timeoutInterval == 4)
        #expect(request.httpBody == nil)
        #expect(request.httpBodyStream == nil)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == nil)
    }

    @Test func invalidInputsSendNothing() async {
        for key in ["", " \n\t"] {
            await warmer.prewarmIfNeeded(baseURL: base, apiKey: key)?.value
        }
        for url in ["", "not-a-url", "ftp://example.test", "https:///v1", "\(base):70000"] {
            await warmer.prewarmIfNeeded(baseURL: url, apiKey: "sk-test")?.value
        }
        #expect(requests.isEmpty)
    }

    @Test func cooldownIsPerOriginAndExpiresAtFifteenSeconds() async {
        for url in [base, "https://other.example.test", "\(base):8443", "http://api.example.test:443"] {
            await warmer.prewarmIfNeeded(baseURL: url, apiKey: "key")?.value
        }
        #expect(requests.count == 4)
        clock.withLock { $0 = 15 }
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "key")?.value
        #expect(requests.count == 5)
    }

    @Test func activeTrafficRestartsCooldown() async {
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "key")?.value
        clock.withLock { $0 = 12 }
        warmer.recordActiveTraffic(for: "\(base)/v1/chat/completions")
        clock.withLock { $0 = 25 }
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "key")?.value
        #expect(requests.count == 1)
        clock.withLock { $0 = 28 }
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "key")?.value
        #expect(requests.count == 2)
    }

    @Test func suppressReentryUntilFailureThenAllowRetry() async {
        ProbeProtocol.state.withLock { state in
            state.status = nil
            state.onFirstRequest = { [warmer, base] in
                let duplicate = warmer.prewarmIfNeeded(baseURL: "\(base)/v1", apiKey: "key")
                #expect(duplicate == nil)
            }
        }
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "key")?.value
        ProbeProtocol.state.withLock { $0.status = 200 }
        await warmer.prewarmIfNeeded(baseURL: base, apiKey: "key")?.value
        #expect(requests.count == 2)
    }

    @Test func bothStreamsRefreshSharedCooldown() async throws {
        let mouthpiece = MouthpieceConfiguration(baseURL: "https://mouthpiece.example.test", apiKey: "key")
        let skill = MouthpieceConfiguration(baseURL: "https://skill.example.test", apiKey: "key")
        let context = MouthpieceContext(appName: "Test", appBundleIdentifier: "test", voiceInstruction: "Hello")
        let first = try await MouthpieceService(configuration: mouthpiece, session: session)
            .streamRewrite(context: context) { _ in }
        let second = try await SkillRewriteService(configuration: skill, session: session).streamApply(
            skill: VoiceSkill(name: "Test", systemPrompt: "Test"),
            transcript: "Hello", appName: "Test", bundleID: "test", customVocabulary: []
        ) { _ in }
        #expect(first == "OK")
        #expect(second == "OK")
        #expect(requests.map(\.httpMethod) == ["POST", "POST"])
        for config in [mouthpiece, skill] {
            let probe = LLMConnectionPrewarmer.shared.prewarmIfNeeded(baseURL: config.baseURL, apiKey: config.apiKey)
            #expect(probe == nil)
        }
    }

    @Test func enabledByDefaultAndPreservesOptOut() throws {
        #expect(AppConfig().llmPrewarmEnabled)
        let old = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        #expect(old.llmPrewarmEnabled)
        let saved = try JSONEncoder().encode(AppConfig(llmPrewarmEnabled: false))
        let restored = try JSONDecoder().decode(AppConfig.self, from: saved)
        #expect(!restored.llmPrewarmEnabled)
    }
}
