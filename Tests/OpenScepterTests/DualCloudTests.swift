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
        var backupStatus = 200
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
        let status = primary ? (state.stalled ? 200 : state.primaryStatus) : state.backupStatus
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
        #expect(store.config.backupLLMModel == "qwen4-max")
        #expect(store.credentials.llmAPIKeysByBaseURL.isEmpty)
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
        #expect(router().backup?.model == "qwen4-max")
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

    @Test func vaultNormalizesURLsAndIgnoresEmptyWrites() throws {
        let normalize = CredentialsConfig.normalizedBaseURLKey
        let raw = " \nHTTPS://Gateway.TEST:8443/Api/V1///\t"
        let canonical = "https://gateway.test:8443/Api/V1"
        #expect(normalize(raw) == canonical)
        #expect(normalize("HTTP://LOCALHOST:8080///") == "http://localhost:8080")
        #expect(normalize("https://A.test/Foo%2FBar/?X=Y") == "https://a.test/Foo%2FBar?X=Y")
        for invalid in ["", " \n", "host.test", "https://", "https:///path", "ftp://host.test", "https://x.test:99999"] {
            #expect(normalize(invalid).isEmpty)
        }
        let data = Data(#"""
        {"llmAPIKeysByBaseURL":{" HTTPS://Gateway.TEST:8443/Api/V1/ ":" first "," Legacy ":" old "," ":"skip","https://blank.test":" "}}
        """#.utf8)
        var credentials = try JSONDecoder().decode(CredentialsConfig.self, from: data)
        #expect(credentials.llmAPIKeysByBaseURL == [canonical: "first", "legacy": "old"])
        #expect(credentials.storedLLMAPIKey(forBaseURL: "legacy") == nil)
        #expect(credentials.storedLLMAPIKey(forBaseURL: canonical.lowercased()) == nil)
        credentials.storeLLMAPIKey(" second \n", forBaseURL: raw)
        credentials.storeLLMAPIKey("", forBaseURL: canonical)
        credentials.storeLLMAPIKey(" \t\n", forBaseURL: raw)
        credentials.storeLLMAPIKey("ignored", forBaseURL: "https://")
        #expect(credentials.storedLLMAPIKey(forBaseURL: raw) == "second")
        #expect(credentials.llmAPIKeysByBaseURL == [canonical: "second", "legacy": "old"])
    }

    @Test func legacyKeysAreVaultedOnLoadBeforeAnySave() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let config = AppConfig(llmBaseURL: "https://A.test/V2/", backupLLMModel: "qwen-flash")
        try JSONEncoder().encode(config).write(to: root.appendingPathComponent("config.json"))
        let url = root.appendingPathComponent("credentials.json")
        try Data(#"{"llmAPIKey":"first","backupLLMAPIKey":"second"}"#.utf8).write(to: url)
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(store.config.backupLLMModel == "qwen-flash")
        let disk = try JSONDecoder().decode(CredentialsConfig.self, from: Data(contentsOf: url))
        #expect(disk.llmAPIKeysByBaseURL == ["https://a.test/V2": "first", config.backupLLMBaseURL: "second"])
        #expect(disk == store.credentials)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
    }

    @Test func presetSwitchSurvivesRestartAndSharesKeysAcrossRoutes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        let original = UUID().uuidString
        store.credentials.llmAPIKey = original
        store.credentials.backupLLMAPIKey = "second"
        try store.save()
        store.selectLLMPreset(.alibaba, backup: false)
        #expect(store.credentials.llmAPIKey == "second")
        #expect(store.config.llmModel == "qwen4-max" && store.config.llmDisableThinking)
        store.saveSilently()

        let restarted = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(restarted.config.llmBaseURL == LLMProviderPreset.alibaba.baseURL)
        #expect(restarted.credentials.llmAPIKey == "second")
        restarted.selectLLMPreset(.deepSeek, backup: false)
        #expect(restarted.credentials.llmAPIKey == original)
        restarted.disableBackupLLM()
        restarted.selectLLMPreset(.deepSeek, backup: true)
        #expect(restarted.credentials.backupLLMAPIKey == original)
        #expect(restarted.config.backupLLMEnabled)
        restarted.selectLLMPreset(.ark, backup: false)
        #expect(restarted.credentials.llmAPIKey.isEmpty)
        #expect(restarted.credentials.storedLLMAPIKey(forBaseURL: LLMProviderPreset.deepSeek.baseURL) == original)
        let json = try String(contentsOf: store.configFileURL, encoding: .utf8)
        #expect(!json.contains(original) && !json.contains("llmAPIKeysByBaseURL"))
    }

    @Test func manualEditsNeverCarryKeysToOtherURLs() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        store.credentials.llmAPIKey = "first"
        for edit in ["", "http", "https://", "https://new.test/Api"] {
            store.editLLMBaseURL(edit, backup: false)
            #expect(store.credentials.llmAPIKey.isEmpty)
        }
        #expect(store.credentials.llmAPIKeysByBaseURL == [LLMProviderPreset.deepSeek.baseURL: "first"])
        store.setLLMAPIKey("custom", backup: false)
        store.setLLMAPIKey("", backup: false)
        store.disableBackupLLM()
        store.editLLMBaseURL(" HTTPS://NEW.test/Api/// ", backup: true)
        #expect(store.credentials.backupLLMAPIKey == "custom" && store.config.backupLLMEnabled)
        store.editLLMBaseURL("https://new.test/api", backup: true)
        #expect(store.credentials.backupLLMAPIKey.isEmpty)
        store.editLLMBaseURL(LLMProviderPreset.deepSeek.baseURL, backup: false)
        #expect(store.credentials.llmAPIKey == "first")
    }

    @Test func disablingBackupRetainsKeyForExplicitRestoreAfterRestart() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        store.credentials.backupLLMAPIKey = "second"
        store.disableBackupLLM()
        try store.save()
        let restarted = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(!restarted.config.backupLLMEnabled && restarted.credentials.backupLLMAPIKey.isEmpty)
        let saved = try #require(restarted.credentials.storedLLMAPIKey(forBaseURL: restarted.config.backupLLMBaseURL))
        #expect(saved == "second")
        restarted.setLLMAPIKey(saved, backup: true)
        try restarted.save()
        let restored = ConfigStore(baseDirectory: root, whisPromptSupportDirectory: root)
        #expect(restored.config.backupLLMEnabled && restored.credentials.backupLLMAPIKey == "second")
    }

    @Test func bailianModelsUseDashScopeThinkingProtocol() throws {
        typealias Builder = MouthpieceRequestBuilder
        let preset = LLMProviderPreset.alibaba
        #expect(preset.model == "qwen4-max")
        #expect(preset.recommendedModels == ["qwen4-max", "qwen4-35b-a3b", "qwen3.8-max", "qwen3.8-flash", "deepseek-v4.1-flash"])
        #expect(URL(string: preset.baseURL)?.host == "dashscope.aliyuncs.com")
        #expect(AppConfig().backupLLMModel == "qwen4-max")
        let saved = Data(#"{"backupLLMModel":"qwen3.8-flash"}"#.utf8)
        #expect(try JSONDecoder().decode(AppConfig.self, from: saved).backupLLMModel == "qwen3.8-flash")
        for model in preset.recommendedModels {
            #expect(Builder.thinkingDisableStyle(baseURL: preset.baseURL, model: model, disableThinking: true) == .enableThinkingFalse)
            let config = MouthpieceConfiguration(baseURL: preset.baseURL, apiKey: "", model: model, disableThinking: true)
            let body = Builder.buildRequestBody(configuration: config, context: context)
            let json = try #require(JSONSerialization.jsonObject(with: Builder.encodeRequestBody(body)) as? [String: Any])
            #expect(json["enable_thinking"] as? Bool == false)
            #expect(json["thinking"] == nil)
        }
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
        let capture = RoutingCapture()
        let start = ContinuousClock.now
        let result = try await MouthpieceService(router: router, session: session).streamRewrite(
            context: context, onExecutionMetadata: capture.observe
        ) { text in
            previews.withLock { $0.append(text) }
        }
        let elapsed = start.duration(to: .now)
        #expect(elapsed >= .milliseconds(1900) && elapsed < .seconds(4))
        #expect(result == "OK")
        let metadata = try #require(capture.executions.first)
        #expect(metadata.route == .backup && metadata.failoverReason == "timeout")
        #expect(metadata.latencyMs >= 1900 && metadata.model == backup.model)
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
        let capture = RoutingCapture()
        let task = Task {
            try await router.route(reset: { Issue.record("Unexpected retry") }, onExecutionMetadata: capture.observe) { [primary] config, _ in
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
        #expect(capture.executions.isEmpty)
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

extension DualCloudTests {
    @Test func skillAndMouthpieceSharePrivateAttributionOnSuccessAndExhaustion() async throws {
        let speech = "PRIVATE_SPEECH_SENTINEL_XYZ"
        let key = "sk-secret-do-not-log-99999"
        let primary = MouthpieceConfiguration(baseURL: self.primary.baseURL, apiKey: key)
        let capture = RoutingCapture()
        let router = DualCloudLLMRouter(primary: primary, backup: backup, logSink: capture.sink)
        let skill = VoiceSkill(name: "Test", systemPrompt: "Translate")
        let service = SkillRewriteService(router: router, session: session)
        func dictate() async throws -> String {
            try await service.streamApply(skill: skill, transcript: speech, appName: "Test", bundleID: "test",
                                          customVocabulary: [], onExecutionMetadata: capture.observe) { _ in }
        }
        let result = try await dictate()
        #expect(result == "OK")
        #expect(capture.executions.first?.route == .backup && capture.executions.first?.failoverReason == "http_503")
        CloudProtocol.state.withLock { $0.backupStatus = 502 }
        await #expect(throws: MouthpieceError.self) { _ = try await dictate() }

        let mouthpiece = MouthpieceService(router: router, session: session)
        for source in [nil, "original"] {
            router.breaker.reset()
            let plan = MouthpieceExecutionPlan.freeformMouthpiece(sourceText: source, instruction: speech)
            await #expect(throws: MouthpieceError.self) {
                _ = try await mouthpiece.execute(plan, appName: "Test", bundleID: "test", customVocabulary: [],
                                                  globalExtraRule: "", onExecutionMetadata: capture.observe) { _ in }
            }
            #expect(plan.fallback(rawInstruction: speech) == (source == nil ? .insert(speech) : .preserve))
        }
        #expect(calls.count == 8)
        #expect(capture.executions.count == 4)
        #expect(capture.executions.dropFirst().allSatisfy { $0.route == .fallbackRaw && $0.failoverReason == "http_502" })
        #expect(capture.lines.filter { $0.contains("route=fallback_raw") }.count == 3)
        for value in [speech, key, backup.apiKey, "Authorization", "Bearer", "invalid credentials", "original", "OK"] {
            #expect(!capture.lines.contains { $0.contains(value) })
            #expect(!String(describing: capture.executions).contains(value))
        }
    }

    @Test func mouthpiecePlansRouteShortTextAndSkipSilentRequests() async throws {
        let service = MouthpieceService(configuration: backup, session: session)
        let skill = VoiceSkill(name: "Test", systemPrompt: "Skill persona", minCharacterCountForRewrite: 50)
        let capture = RoutingCapture()
        func run(_ plan: MouthpieceExecutionPlan) async throws -> String? {
            try await service.execute(plan, appName: "Test", bundleID: "test", customVocabulary: ["Acme"],
                                      globalExtraRule: "Extra rule", onExecutionMetadata: capture.observe) { _ in }
        }
        let dismissal = try await run(.dismissSilently)
        #expect(dismissal == nil && calls.isEmpty && capture.executions.isEmpty)
        for plan in [MouthpieceExecutionPlan.applySkillToSource(skill: skill, sourceText: "A"),
                     .applySkillToSpeech(skill: skill, transcript: "B"),
                     .modifySourceWithSkill(skill: skill, sourceText: "C", instruction: "D"),
                     .freeformMouthpiece(sourceText: nil, instruction: "E"),
                     .freeformMouthpiece(sourceText: "F", instruction: "G")] {
            let text = try await run(plan)
            #expect(text == "OK")
        }
        #expect(capture.executions.count == 5)
        #expect(capture.executions.allSatisfy { $0.route == .primary && $0.model == backup.model })
        let bodies = try calls.map { request in
            try JSONDecoder().decode(MouthpieceRequestBuilder.ChatCompletionBody.self, from: #require(request.httpBody))
        }
        try #require(bodies.count == 5)
        for body in bodies.prefix(3) {
            #expect(body.messages.first?.content.contains("Skill persona") == true)
            #expect(body.messages.first?.content.contains("Extra rule") == true)
            #expect(body.messages.last?.content.contains("Acme") == true)
        }
        #expect(bodies[0].messages.last?.content.contains("<dictated_speech>\nA\n") == true)
        #expect(bodies[1].messages.last?.content.contains("<dictated_speech>\nB\n") == true)
        #expect(bodies[2].messages.last?.content.contains("<source_text>\nC\n") == true)
        #expect(bodies[2].messages.last?.content.contains("<voice_instruction>\nD\n") == true)
        #expect(bodies[3].messages.first?.content == backup.prompts.generateSystemPrompt)
        #expect(bodies[4].messages.first?.content == backup.prompts.modifySystemPrompt)
    }
}
