import Foundation
import Testing
import os
@testable import OpenScepterCore

struct RoutingCapture: Sendable {
    private let logs = OSAllocatedUnfairLock(initialState: [String]())
    private let results = OSAllocatedUnfairLock(initialState: [LLMExecutionMetadata]())

    var sink: @Sendable (String) -> Void { { line in logs.withLock { $0.append(line) } } }
    var observe: @Sendable (LLMExecutionMetadata) -> Void { { value in results.withLock { $0.append(value) } } }
    var lines: [String] { logs.withLock { $0 } }
    var executions: [LLMExecutionMetadata] { results.withLock { $0 } }
}

@Suite("Routing observability")
struct RoutingObservabilityTests {
    private let key = "sk-secret-do-not-log-99999"
    private let speech = "PRIVATE_SPEECH_SENTINEL_XYZ"
    private let rewrite = "PRIVATE_REWRITE_SENTINEL_XYZ"
    private let body = "RAW_BODY_SECRET_ABC"
    private let backup = MouthpieceConfiguration(baseURL: LLMProviderPreset.alibaba.baseURL,
                                                  apiKey: "backup-secret", model: "qwen4-max")
    private var primary: MouthpieceConfiguration {
        .init(baseURL: "https://api.deepseek.com/v1?token=\(key)#\(speech)", apiKey: key)
    }

    private func checkPrivacy(_ capture: RoutingCapture) {
        var fields = capture.lines
        for result in capture.executions {
            let record = HistoryRecord(kind: .dictation, appName: "Test", sourceText: speech,
                                       resultText: rewrite, execution: result)
            #expect(record.llmRoute == result.route.rawValue)
            #expect(record.llmModel == (result.route == .fallbackRaw ? nil : result.model))
            #expect(record.llmLatencyMs == result.latencyMs)
            #expect(record.llmFailoverReason == result.failoverReason)
            fields += [String(describing: result), record.llmRoute, record.llmModel, record.llmLatencyMs.map(String.init),
                       record.llmFailoverReason, record.llmAttributionDisplayText].compactMap { $0 }
        }
        for secret in [key, backup.apiKey, speech, rewrite, body, "Authorization", "Bearer", "token="] {
            #expect(!fields.contains { $0.contains(secret) })
        }
    }

    @Test func hostAndReasonUseStructuredValuesOnly() {
        typealias Router = DualCloudLLMRouter
        #expect(Router.sanitizedHost(for: "https://user:\(key)@API.DeepSeek.com:8080/v1?token=\(body)#\(speech)") == "api.deepseek.com")
        #expect(Router.sanitizedHost(for: "bad \(key)") == "unknown")
        #expect(Router.sanitizedHost(for: "https://api.test%0A\(speech)") == "unknown")
        let cases: [(Error, String)] = [
            (URLError(.timedOut), "timeout"), (URLError(.notConnectedToInternet), "network_error"),
            (MouthpieceError.httpError(statusCode: 502, message: body), "http_502"),
            (MouthpieceError.emptyResponse, "empty_response"), (MouthpieceError.missingAPIKey, "missing_api_key"),
            (MouthpieceError.invalidBaseURL(key), "invalid_base_url"),
            (NSError(domain: speech, code: 42, userInfo: [NSLocalizedDescriptionKey: body]), "unknown_error")
        ]
        for (error, expected) in cases { #expect(Router.sanitizedReason(for: error) == expected) }
    }

    @Test func cleanPrimaryAndUnconfiguredBypass() async throws {
        let capture = RoutingCapture()
        let router = DualCloudLLMRouter(primary: primary, backup: backup, logSink: capture.sink)
        let text = try await router.route(reset: {}, onExecutionMetadata: capture.observe) { [rewrite] _, _ in rewrite }
        #expect(text == rewrite)
        let result = try #require(capture.executions.first)
        #expect(result.route == .primary && result.circuitState == "closed")
        #expect(result.host == "api.deepseek.com" && result.model == "deepseek-flash")
        #expect(result.latencyMs >= 0 && result.failoverReason == nil)
        #expect(capture.lines == [
            "event=success route=primary host=api.deepseek.com model=deepseek-flash latencyMs=\(result.latencyMs) breaker=closed"
        ])
        let unconfigured = DualCloudLLMRouter(primary: .init(apiKey: ""), backup: backup, logSink: capture.sink)
        _ = try await unconfigured.route(reset: {}, onExecutionMetadata: capture.observe) { [backup, rewrite] endpoint, _ in
            #expect(endpoint == backup)
            return rewrite
        }
        #expect(capture.executions.count == 2)
        #expect(capture.executions.last?.failoverReason == "primary_unconfigured")
        #expect(capture.lines.contains("event=bypass route=primary latencyMs=0 reason=primary_unconfigured breaker=closed next=backup"))
        checkPrivacy(capture)
    }

    @Test func immediateFailoverBypassReopenAndRecovery() async throws {
        let initial = Date(timeIntervalSince1970: 500)
        let clock = OSAllocatedUnfairLock(initialState: initial)
        let breaker = LLMCircuitBreaker { clock.withLock { $0 } }
        let capture = RoutingCapture()
        let router = DualCloudLLMRouter(primary: primary, backup: backup, breaker: breaker, logSink: capture.sink)
        let attempts = OSAllocatedUnfairLock(initialState: [String]())
        func turn(_ error: Error?) async throws -> LLMExecutionMetadata {
            let count = capture.executions.count
            _ = try await router.route(reset: { attempts.withLock { $0.append("reset") } },
                                       onExecutionMetadata: capture.observe) { [primary, rewrite] endpoint, _ in
                attempts.withLock { $0.append(endpoint == primary ? "primary" : "backup") }
                if endpoint == primary, let error { throw error }
                return rewrite
            }
            #expect(capture.executions.count == count + 1)
            return try #require(capture.executions.last)
        }

        let timeout = try await turn(URLError(.timedOut))
        #expect(timeout.route == .backup && timeout.failoverReason == "timeout")
        #expect(timeout.model == backup.model && timeout.host == "dashscope.aliyuncs.com")
        #expect(timeout.circuitState == "closed")
        #expect(capture.lines.last == "event=success route=backup host=dashscope.aliyuncs.com model=qwen4-max latencyMs=\(timeout.latencyMs) breaker=closed failoverReason=timeout")
        let limited = try await turn(MouthpieceError.httpError(statusCode: 429, message: body))
        #expect(limited.route == .backup && limited.failoverReason == "http_429")
        #expect(limited.circuitState == "open" && breaker.state == .open(until: initial + 300))
        #expect(capture.lines.contains { $0.hasSuffix("breaker=open reason=http_429 consecutiveFailures=2 next=backup") })
        #expect(capture.lines.contains("event=circuit_open breaker=open cooldownSeconds=300 consecutiveFailures=2"))
        clock.withLock { $0 += 299 }
        let bypass = try await turn(nil)
        #expect(bypass.route == .backup && bypass.failoverReason == "circuit_open")
        #expect(attempts.withLock { $0 } == ["primary", "reset", "backup", "primary", "reset", "backup", "backup"])
        #expect(capture.lines.contains("event=bypass route=primary latencyMs=0 reason=circuit_open breaker=open next=backup"))
        clock.withLock { $0 += 1 }
        let failedProbe = try await turn(MouthpieceError.emptyResponse)
        #expect(failedProbe.failoverReason == "empty_response" && breaker.state == .open(until: initial + 600))
        #expect(capture.lines.contains("event=circuit_open breaker=open cooldownSeconds=300 consecutiveFailures=3"))
        clock.withLock { $0 += 300 }
        let recovered = try await turn(nil)
        #expect(recovered.route == .primary && recovered.failoverReason == nil)
        #expect(recovered.circuitState == "closed" && breaker.consecutiveFailures == 0)
        #expect(capture.lines.filter { $0 == "event=probe route=primary breaker=half_open" }.count == 2)
        #expect(capture.lines.contains("event=recovery route=primary breaker=closed"))
        let events = capture.lines.map { $0.prefix { $0 != " " } }
        #expect(events == [
            "event=failover", "event=success",
            "event=failover", "event=circuit_open", "event=success",
            "event=bypass", "event=success",
            "event=probe", "event=failover", "event=circuit_open", "event=success",
            "event=probe", "event=recovery", "event=success"
        ])
        checkPrivacy(capture)
    }

    @Test(arguments: [true, false])
    func exhaustedRoutesReportTerminalErrorAndTotalTime(dual: Bool) async throws {
        let capture = RoutingCapture()
        let router = DualCloudLLMRouter(primary: primary, backup: dual ? backup : nil, logSink: capture.sink)
        let error = MouthpieceError.httpError(statusCode: 502, message: "\(body) \(speech) Authorization: Bearer \(key)")
        await #expect(throws: error) {
            _ = try await router.route(reset: {}, onExecutionMetadata: capture.observe) { [primary] endpoint, _ in
                if endpoint == primary {
                    try await Task.sleep(for: .milliseconds(15))
                    if dual { throw URLError(.timedOut) }
                }
                throw error
            }
        }
        try #require(capture.executions.count == 1)
        let result = try #require(capture.executions.first)
        #expect(result.route == .fallbackRaw && result.latencyMs >= 15)
        #expect(result.failoverReason == "http_502")
        #expect(result.host == (dual ? "dashscope.aliyuncs.com" : "api.deepseek.com"))
        #expect(capture.lines.last == "event=exhausted route=fallback_raw host=\(result.host) model=\(result.model) latencyMs=\(result.latencyMs) breaker=closed reason=http_502")
        checkPrivacy(capture)
    }

    @Test func untrustedFieldsCannotInjectFallbackLogLines() {
        let capture = RoutingCapture()
        let router = DualCloudLLMRouter(primary: .init(apiKey: key, model: key), logSink: capture.sink)
        capture.observe(router.recordFallbackRaw(reason: "http_429\n\(body)", host: primary.baseURL,
                                                  model: key, latencyMs: 42))
        capture.observe(router.recordFallbackRaw(reason: speech, host: body, model: rewrite, latencyMs: 10))
        #expect(capture.executions.allSatisfy { $0.failoverReason == "unknown_error" && $0.model == "unknown" })
        checkPrivacy(capture)
    }
}
