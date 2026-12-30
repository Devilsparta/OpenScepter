import Foundation
import Testing
import os
@testable import OpenScepterCore

private final class CloudProtocol: URLProtocol {
    struct State {
        var requests: [URLRequest] = []
        var stalled = false
        var stopped = false
        var primaryStatus = 503
    }
    static let state = OSAllocatedUnfairLock(initialState: State())
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let primary = request.url?.host == "primary.test"
        var captured = request
        if let input = request.httpBodyStream {
            input.open()
            defer { input.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while input.hasBytesAvailable {
                let count = input.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                data.append(buffer, count: count)
            }
            captured.httpBody = data
        }
        let state = Self.state.withLock { [captured] in
            $0.requests.append(captured)
            return $0
        }
        let status = primary && !state.stalled ? state.primaryStatus : 200
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if primary && state.stalled {
            // Flush URLSession's byte buffer without completing the SSE response.
            let partial = "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n:" + String(repeating: " ", count: 65536)
            client?.urlProtocol(self, didLoad: Data(partial.utf8))
            return
        }
        let json = """
        data: {"choices":[{"delta":{"content":"<thi"}}]}

        data: {"choices":[{"delta":{"content":"nk>internal</think>OK"}}]}

        data: [DONE]

        """
        let test = #"{"choices":[{"message":{"content":"<think>internal</think>OK"}}]}"#
        let body = String(decoding: captured.httpBody ?? Data(), as: UTF8.self)
        let payload = status != 200 ? "invalid credentials" : body.contains(#""stream":false"#) ? test : json
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url?.host == "primary.test" { Self.state.withLock { $0.stopped = true } }
    }
}

@Suite("Dual cloud", .serialized)
struct DualCloudTests {
    private let primary = MouthpieceConfiguration(baseURL: "https://primary.test", apiKey: "first")
    private let backup = MouthpieceConfiguration(baseURL: LLMProviderPreset.alibaba.baseURL,
                                                   apiKey: "second", model: "deepseek-v3.2")
    private let context = MouthpieceContext(appName: "Test", appBundleIdentifier: "test", voiceInstruction: "dictated")
    private let session: URLSession
    private var calls: [URLRequest] { CloudProtocol.state.withLock { $0.requests } }

    init() {
        CloudProtocol.state.withLock { $0 = .init() }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CloudProtocol.self]
        session = URLSession(configuration: config)
    }

    @Test func configCompatibilityAndPermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        store.config = try JSONDecoder().decode(AppConfig.self, from: Data("{}".utf8))
        store.credentials = try JSONDecoder().decode(CredentialsConfig.self, from: Data("{}".utf8))
        #expect(store.config.backupLLMEnabled)
        #expect(store.config.backupLLMBaseURL == LLMProviderPreset.alibaba.baseURL)
        #expect(store.config.backupLLMModel == "qwen-flash")
        #expect(store.config.backupLLMDisableThinking)
        #expect(store.config.llmPrimaryTimeoutSeconds == 6)
        #expect(store.credentials.backupLLMAPIKey.isEmpty)
        store.credentials = CredentialsConfig(llmAPIKey: "first", backupLLMAPIKey: "second", dashscopeAPIKey: "speech")
        store.config.backupLLMEnabled = true
        store.config.backupLLMModel = "custom"
        store.config.backupLLMBaseURL = "https://custom.test"
        store.config.backupLLMDisableThinking = false
        store.config.llmPrimaryTimeoutSeconds = 9
        try store.save()
        let attrs = try FileManager.default.attributesOfItem(atPath: store.credentialsFileURL.path)
        #expect(attrs[.posixPermissions] as? Int == 0o600)
        let restored = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(restored.credentials == store.credentials)
        #expect(restored.config.backupLLMEnabled)
        #expect(restored.config.backupLLMBaseURL == "https://custom.test")
        #expect(restored.config.backupLLMModel == "custom")
        #expect(!restored.config.backupLLMDisableThinking)
        #expect(restored.config.llmPrimaryTimeoutSeconds == 9)
        #expect(try !String(contentsOf: store.configFileURL, encoding: .utf8).contains("backupLLMAPIKey"))
    }

    @Test func backupKeyArmsStandbyUnlessExplicitlyDisabled() throws {
        var config = AppConfig()
        var credentials = CredentialsConfig(llmAPIKey: "first")
        func router() -> DualCloudLLMRouter { .init(config: config, credentials: credentials) }

        #expect(config.backupLLMEnabled)
        #expect(router().backup == nil)
        #expect(router().primaryTimeout == 12)
        credentials.backupLLMAPIKey = "second"
        #expect(router().backup?.model == "qwen-flash")
        #expect(router().backup?.baseURL == LLMProviderPreset.alibaba.baseURL)
        #expect(router().primaryTimeout == 6)
        config.backupLLMEnabled = false
        config = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(config))
        #expect(!config.backupLLMEnabled)
        #expect(router().backup == nil)
        #expect(router().primaryTimeout == 12)
        config.backupLLMEnabled = true
        credentials.backupLLMAPIKey = "  "
        #expect(router().backup == nil)
        #expect(router().primaryTimeout == 12)
    }

    @Test func endpointAndThinkingStyles() throws {
        typealias Builder = MouthpieceRequestBuilder
        for path in ["/v1", "/compatible-mode/v1", "/api/v3", "/api/paas/v4", "/v123"] {
            let base = "https://gateway.test" + path
            #expect(Builder.normalizeChatCompletionsURL(base + "/")?.absoluteString == base + "/chat/completions")
            #expect(Builder.normalizeChatCompletionsURL(base + "/chat/completions")?.absoluteString == base + "/chat/completions")
        }
        #expect(Builder.normalizeChatCompletionsURL("https://gateway.test/api?x=1")?.absoluteString ==
                "https://gateway.test/api/v1/chat/completions?x=1")
        for host in ["dashscope.aliyuncs.com", "dashscope-intl.aliyuncs.com", "dashscope-us.aliyuncs.com", "dashscope.test"] {
            #expect(Builder.thinkingDisableStyle(baseURL: "https://\(host)", model: "deepseek-v3.2", disableThinking: true) == .enableThinkingFalse)
        }
        for preset in [LLMProviderPreset.ark, .zhipu, .deepSeek] {
            #expect(Builder.thinkingDisableStyle(baseURL: preset.baseURL, model: "other", disableThinking: true) == .thinkingDisabledObject)
        }
        #expect(Builder.thinkingDisableStyle(baseURL: "https://x.volcengine.com", model: "m", disableThinking: true) == .thinkingDisabledObject)
        #expect(Builder.thinkingDisableStyle(baseURL: primary.baseURL, model: "DeepSeek-X", disableThinking: true) == .thinkingDisabledObject)
        for config in [MouthpieceConfiguration(baseURL: backup.baseURL, apiKey: "", disableThinking: false),
                       MouthpieceConfiguration(baseURL: primary.baseURL, apiKey: "", model: "generic")] {
            let body = Builder.buildRequestBody(configuration: config, context: context)
            let json = try JSONSerialization.jsonObject(with: Builder.encodeRequestBody(body)) as? [String: Any]
            #expect(json?["thinking"] == nil && json?["enable_thinking"] == nil)
        }
        #expect(Builder.visibleContent("A<THINK>\ninternal\n</THINK>B<think>open") == "AB")
    }

    @Test func timeoutsAndReadiness() {
        for invalid in [MouthpieceConfiguration?.none, .some(MouthpieceConfiguration(apiKey: " ")),
                        .some(MouthpieceConfiguration(baseURL: "bad", apiKey: "x")),
                        .some(MouthpieceConfiguration(apiKey: "x", model: "\n"))] {
            let router = DualCloudLLMRouter(primary: primary, backup: invalid)
            #expect(router.backup == nil)
            #expect(router.primaryTimeout == 12)
        }
        for (input, expected) in [(0.0, 2.0), (40, 30), (.nan, 6)] {
            #expect(DualCloudLLMRouter(primary: primary, backup: backup, primaryTimeout: input).primaryTimeout == expected)
        }
    }

    @Test func retryableErrors() async throws {
        let errors: [Error] = [URLError(.timedOut), URLError(.dnsLookupFailed), URLError(.secureConnectionFailed),
                               URLError(.networkConnectionLost), MouthpieceError.emptyResponse] +
            [401, 403, 429, 500, 503, 599].map { MouthpieceError.httpError(statusCode: $0, message: "") }
        for error in errors {
            let router = DualCloudLLMRouter(primary: primary, backup: backup)
            let result = try await router.route(reset: {}) { [primary] config, _ in
                if config == primary { throw error }
                return "fallback"
            }
            #expect(result == "fallback")
            #expect(router.breaker.consecutiveFailures == 1)
        }
        #expect(!DualCloudLLMRouter.eligible(URLError(.cancelled)))
        #expect(!DualCloudLLMRouter.eligible(MouthpieceError.httpError(statusCode: 400, message: "")))
    }

    @Test func sharedBreakerAndProbe() async throws {
        let initial = Date(timeIntervalSince1970: 500)
        let clock = OSAllocatedUnfairLock(initialState: initial)
        let breaker = LLMCircuitBreaker { clock.withLock { $0 } }
        let router = DualCloudLLMRouter(primary: primary, backup: backup, breaker: breaker)
        let mouthpiece = MouthpieceService(router: router, session: session)
        let skill = SkillRewriteService(router: router, session: session)
        func rewrite() async throws {
            let result = try await mouthpiece.streamRewrite(context: context) { _ in }
            #expect(result == "OK")
        }
        try await rewrite()
        #expect(breaker.state == .closed)
        let result = try await skill.streamApply(skill: VoiceSkill(name: "Test", systemPrompt: "Test"),
            transcript: "dictated", appName: "test", bundleID: "test", customVocabulary: []) { _ in }
        #expect(result == "OK")
        #expect(breaker.state == .open(until: initial + 300))
        #expect(router.activeEndpoint == backup)
        clock.withLock { $0 = initial + 299 }
        try await rewrite()
        #expect(calls.map(\.timeoutInterval) == [6, 12, 6, 12, 12])
        clock.withLock { $0 = initial + 300 }
        try await rewrite()
        #expect(breaker.state == .open(until: initial + 600))
        clock.withLock { $0 = initial + 600 }
        CloudProtocol.state.withLock { $0.primaryStatus = 200 }
        try await rewrite()
        #expect(calls.map(\.timeoutInterval) == [6, 12, 6, 12, 12, 6, 12, 6])
        #expect(breaker.state == .closed)
        #expect(breaker.consecutiveFailures == 0)
        #expect(router.activeEndpoint == primary)
        let probe = try await MouthpieceService(configuration: backup, session: session).testConnection()
        #expect(probe.preview == "OK")
        for call in calls where call.url?.host == "dashscope.aliyuncs.com" {
            let data = try #require(call.httpBody)
            let root = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(root["enable_thinking"] as? Bool == false)
            #expect(root["thinking"] == nil)
            #expect(call.value(forHTTPHeaderField: "Authorization") == "Bearer second")
        }
    }

    @Test func probeExclusivityAndReset() async throws {
        let clock = OSAllocatedUnfairLock(initialState: Date())
        let breaker = LLMCircuitBreaker { clock.withLock { $0 } }
        let router = DualCloudLLMRouter(primary: primary, backup: backup, breaker: breaker)
        for _ in 0..<2 { breaker.finish(try #require(breaker.acquire()), success: false) }
        clock.withLock { $0 += 300 }
        let probe = try #require(breaker.acquire())
        #expect(breaker.state == .halfOpen)
        #expect(breaker.acquire() == nil)
        breaker.finish(probe, success: false)
        let service = MouthpieceService(router: router, session: session)
        CloudProtocol.state.withLock { $0.primaryStatus = 401 }
        await #expect(throws: MouthpieceError.httpError(statusCode: 401, message: "invalid credentials")) {
            _ = try await service.testConnection()
        }
        #expect(breaker.acquire() == nil)
        CloudProtocol.state.withLock { $0.primaryStatus = 200 }
        _ = try await service.testConnection()
        #expect(breaker.state == .closed)
        #expect(calls.count == 2)
        for _ in 0..<2 { breaker.finish(try #require(breaker.acquire()), success: false) }
        breaker.configure(.init(baseURL: primary.baseURL, apiKey: "changed"))
        #expect(breaker.state == .closed)
        #expect(breaker.consecutiveFailures == 0)
    }

    @Test func stalledStreamIsCancelledBeforeRetry() async throws {
        CloudProtocol.state.withLock { $0.stalled = true }
        let router = DualCloudLLMRouter(primary: primary, backup: backup, primaryTimeout: 2)
        let previews = OSAllocatedUnfairLock(initialState: [String]())
        let start = ContinuousClock.now
        let result = try await MouthpieceService(router: router, session: session).streamRewrite(context: context) { text in
            previews.withLock { $0.append(text) }
        }
        let elapsed = start.duration(to: .now)
        #expect(elapsed >= .milliseconds(1900) && elapsed < .seconds(4))
        #expect(result == "OK")
        #expect(CloudProtocol.state.withLock { $0.stopped })
        #expect(calls.map(\.timeoutInterval) == [2, 12])
        #expect(previews.withLock { $0 } == ["partial", "", "", "OK"])
    }

    @Test func deadlineDoesNotWaitForUncooperativeTransport() async {
        let (gate, release) = AsyncStream<Void>.makeStream()
        let stalled = Task { for await _ in gate {} }
        defer { release.finish() }
        let start = ContinuousClock.now
        do {
            try await DualCloudLLMRouter.withDeadline(0.05) { await stalled.value }
            Issue.record("Deadline did not fire")
        } catch {
            #expect((error as? URLError)?.code == .timedOut)
            #expect(start.duration(to: .now) < .seconds(1))
        }
    }

    @Test func callerCancellationDoesNotRetry() async {
        let router = DualCloudLLMRouter(primary: primary, backup: backup)
        let (events, signal) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await router.route(reset: { Issue.record("Unexpected retry") }) { [primary] config, _ in
                #expect(config == primary)
                signal.yield()
                try await Task.sleep(for: .seconds(5))
                return "unexpected"
            }
        }
        var iterator = events.makeAsyncIterator()
        _ = await iterator.next()
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(router.breaker.consecutiveFailures == 0)
    }

    @Test func verbatimFallback() {
        let raw = "  语音\n保留  "
        let insert = CloudRewriteFallback(mode: .generate, transcript: raw)
        #expect(insert == .insert(raw))
        #expect(insert.toast == "云端润色超时，已原样上屏")
        let modify = CloudRewriteFallback(mode: .modify(sourceText: "draft"), transcript: "delete")
        #expect(modify == .preserve)
        #expect(modify.toast == "云端润色超时，已保留原文")
    }
}
