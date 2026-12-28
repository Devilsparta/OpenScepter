import Darwin
import Foundation
import Testing
@testable import OpenScepterCore
@testable import OpenScepter

private final class HookFixture {
    let home = URL(fileURLWithPath: "/tmp/os-hook-" + UUID().uuidString.prefix(12))
    var manager: AgentHookSetupManager {
        AgentHookSetupManager(home: home, helper: home.appendingPathComponent("App's Home/openscepter-hook"), applications: home)
    }
    var toml: URL { home.appendingPathComponent(".codex/config.toml") }
    var socket: URL { home.appendingPathComponent("Library/Application Support/OpenScepter/run/agent-hook.sock") }

    init() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(at: home) }

    func put(_ string: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(string.utf8).write(to: url)
    }

    var helper: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/openscepter-hook")
    }

    func launch(_ agent: AgentPlatform, stop: Bool = false,
                input: String = #"{"session_id":"turn42","cwd":"/tmp/project","transcript_path":"log","toolCall":{"args":{"CommandLine":"sudo echo hi"}}}"#)
        throws -> Process {
        let process = Process()
        process.executableURL = helper
        process.environment = ["HOME": home.path]
        process.arguments = [agent.hookName, stop ? agent.stopEvent : agent.approvalEvent]
        let pipe = Pipe()
        process.standardInput = pipe
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        pipe.fileHandleForWriting.write(Data(input.utf8))
        try pipe.fileHandleForWriting.close()
        return process
    }

    func result(_ process: Process) throws -> String {
        let deadline = Date() + 3
        while process.isRunning && Date() < deadline { usleep(1000) }
        if process.isRunning { process.terminate(); Issue.record("Hook client timed out") }
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        func text(_ value: Any?) throws -> String {
            let pipe = try #require(value as? Pipe)
            return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        #expect(try text(process.standardError).isEmpty)
        return try text(process.standardOutput)
    }
}

@Suite("Agent hook setup and wire protocols", .serialized)
struct AgentHookTests {
    @Test func explicitInstallOnlyAndRestore() throws {
        let fixture = try HookFixture()
        let manager = fixture.manager
        let toml = "# original\n[features]\nfoo = true # keep\n[projects.test]\ntrusted = false\n"
        try fixture.put(toml, at: fixture.toml)
        for agent in AgentPlatform.allCases {
            let original: String
            switch agent {
            case .antigravity: original = #"{"WhisPrompt":{"Stop":[{"command":"user"}]}}"#
            case .cursor: original = #"{"version":1,"hooks":{"stop":[{"command":"WhisPrompt"}]}}"#
            default: original = #"{"other":42,"hooks":{"Stop":[{"hooks":[{"command":"WhisPrompt"}]}]}}"#
            }
            try fixture.put(original, at: manager.file(for: agent))
        }
        #expect(!manager.hasAnyHookInstalled)
        try manager.refreshExistingPaths()
        #expect(try String(contentsOf: fixture.toml, encoding: .utf8) == toml)
        for agent in AgentPlatform.allCases {
            #expect(!FileManager.default.fileExists(atPath: manager.file(for: agent).path + ".openscepter.bak"))
        }
        try manager.enableAllDetected()
        #expect(manager.installed == Set(AgentPlatform.allCases))
        let after = try String(contentsOf: fixture.toml, encoding: .utf8)
        #expect(after.contains("hooks = true") && after.contains("foo = true # keep"))
        #expect(try String(contentsOf: fixture.toml.appendingPathExtension("openscepter.bak"), encoding: .utf8) == toml)
        for agent in AgentPlatform.allCases {
            let url = manager.file(for: agent)
            let first = try Data(contentsOf: url)
            try manager.setEnabled(true, for: agent)
            #expect(try Data(contentsOf: url) == first)
            let json = String(decoding: first, as: UTF8.self)
            #expect(json.contains("WhisPrompt") && json.contains(agent.approvalEvent) && json.contains(agent.stopEvent))
            #expect(json.contains("openscepter-hook") && json.contains("App'"))
            if agent == .antigravity { #expect(json.contains("run_command")) }
        }
        try manager.setEnabled(false, for: .cursor)
        #expect(!manager.installed.contains(.cursor))
        let moved = AgentHookSetupManager(home: fixture.home, helper: fixture.home.appendingPathComponent("moved/openscepter-hook"))
        try moved.refreshExistingPaths()
        #expect(!moved.installed.contains(.cursor))
        #expect(try String(contentsOf: moved.file(for: .codex), encoding: .utf8).contains("moved/openscepter-hook"))
        try manager.disableAllAndRestore()
        #expect(!manager.hasAnyHookInstalled)
        for agent in AgentPlatform.allCases {
            let file = manager.file(for: agent)
            let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: file.appendingPathExtension("openscepter.bak"))) as? NSDictionary
            let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
            #expect(saved == restored)
        }
        // A pre-existing Codex handler still needs the features switch.
        #expect(try String(contentsOf: fixture.toml, encoding: .utf8) == after)
    }

    @Test(arguments: ["# user\n", "[features]\n# keep\nhooks = false # disabled\nx = 1\n",
                      "[features]\nhooks=true # original\n", "[features]\r\nother = true\r\n"])
    func restoreOnlyOurTOMLFlag(text: String) throws {
        let fixture = try HookFixture()
        try fixture.put(text, at: fixture.toml)
        try fixture.manager.setEnabled(true, for: .codex)
        try fixture.manager.disableAllAndRestore()
        #expect(try String(contentsOf: fixture.toml, encoding: .utf8) == text)
    }

    @Test func malformedInputRemainsUntouched() throws {
        let fixture = try HookFixture()
        let url = fixture.manager.file(for: .claudeCode)
        for text in ["{", #"{"hooks":"unknown"}"#, #"{"hooks":{"PermissionRequest":[{}]}}"#] {
            try fixture.put(text, at: url)
            #expect(throws: (any Error).self) { try fixture.manager.setEnabled(true, for: .claudeCode) }
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
        }
    }

    @Test func riskFilterAndPreview() {
        for command in ["sudo ls", "rm -rf dir", "rm -fr dir", "git push origin --force", "git push -f",
                        "git reset --hard", "git clean -fd", "launchctl list", "pmset -g", "tccutil reset",
                        "diskutil list", "kill -9 123", "pkill -9 x", "dd if=test", "mkfs disk",
                        "chmod -R 777 folder", "chown -R me folder", "ls && /bin/rm -r -f folder"] {
            #expect(AgentHookRequest.highRisk(command), "\(command)")
        }
        for command in ["swift test", "git status", "git push", "ls -la", "git add .", "echo ok"] {
            #expect(!AgentHookRequest.highRisk(command))
        }
        let input = "Bearer private sk-private ghp_private AKIAprivate --password 'private value' \n" +
            #"{"password":"private"}"# + String(repeating: "x", count: 500)
        let clean = AgentHookRequest.sanitize(input)
        #expect(clean.count <= 160 && !clean.contains("private") && !clean.contains("\n"))
    }

    @Test func codexStrictDecisionSchema() throws {
        for decision in [HookDecision.allow, .deny] {
            let output = decision.response(for: .codex)
            let expected = decision == .allow
                ? #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"allow"}}}"#
                : #"{"hookSpecificOutput":{"hookEventName":"PermissionRequest","decision":{"behavior":"deny","message":"Denied via OpenScepter"}}}"#
            #expect(output == expected && output == decision.response(for: .claudeCode))
        }
        #expect(HookDecision.jump.response(for: .codex).isEmpty)
    }

    @Test func absentAppAndPrivateSocket() throws {
        let fixture = try HookFixture()
        for platform in AgentPlatform.allCases {
            let process = try fixture.launch(platform)
            #expect(try fixture.result(process).isEmpty)
        }
        #expect(!FileManager.default.fileExists(atPath: fixture.socket.path))
    }

    @Test func offlineLaunchLatency() throws {
        // Measure actual process lifetime. Process.waitUntilExit adds run-loop polling delay.
        let fixture = try HookFixture()
        let path = fixture.helper.path
        var args = [strdup(path), strdup("claude"), strdup("PermissionRequest"), nil]
        var env = [strdup("HOME=" + fixture.home.path), nil]
        defer { (args + env).forEach { free($0) } }
        var samples = [Duration]()
        for _ in 0..<13 {
            var pid: pid_t = 0, status: Int32 = 0
            let start = ContinuousClock.now
            let rc = posix_spawn(&pid, path, nil, nil, &args, &env)
            try #require(rc == 0)
            let finished = waitpid(pid, &status, 0)
            samples.append(start.duration(to: .now))
            try #require(finished == pid && status == 0)
        }
        let median = samples.dropFirst().sorted()[6]
        // Enforce the timing budget on an idle target Mac, never assume a shared CI runner is idle.
        if ProcessInfo.processInfo.environment["OPENSCEPTER_CHECK_HOOK_LATENCY"] == "1" {
            print("Offline hook warm median: \(median)")
            #expect(median < .milliseconds(5))
        }
    }

    @Test @MainActor func peerEOFRemovesPinnedCard() async throws {
        let fixture = try HookFixture()
        let model = CompletionToastViewModel()
        let server = AgentHookServer(home: fixture.home, receive: { request in
            DispatchQueue.main.async { model.enqueue(request.notice(matching: nil)) }
        }, cancel: { id in
            DispatchQueue.main.async { model.remove(id: id) }
        })
        try server.start()
        defer { server.stop() }
        let client = try fixture.launch(.codex)
        defer { if client.isRunning { client.terminate() } }
        for _ in 0..<200 where model.current == nil { try await Task.sleep(for: .milliseconds(10)) }
        try #require(model.current?.kind == .directApproval)
        client.terminate()
        for _ in 0..<200 where model.current != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.current == nil)
    }

    @Test func nativeFallbackOnServerShutdown() throws {
        let fixture = try HookFixture()
        let inbox = HookInbox()
        let server = AgentHookServer(home: fixture.home, receive: { inbox.receive($0) }, cancel: { _ in })
        try server.start()
        defer { server.stop() }
        let second = AgentHookServer(home: fixture.home, receive: { _ in }, cancel: { _ in })
        #expect(throws: (any Error).self) { try second.start() }
        let client = try fixture.launch(.claudeCode)
        let pending = try inbox.next("before shutdown")
        server.stop()
        server.resolve(pending.id, decision: .allow)
        #expect(try fixture.result(client).isEmpty)
    }

    @Test func realHelperRoundTripsAndEOF() throws {
        let fixture = try HookFixture()
        let inbox = HookInbox()
        let server = AgentHookServer(home: fixture.home, receive: { inbox.receive($0) }, cancel: { inbox.cancel($0) })
        try server.start()
        defer { server.stop() }
        let fm = FileManager.default
        for (url, mode) in [(fixture.socket, 0o600), (fixture.socket.deletingLastPathComponent(), 0o700)] {
            let attrs = try fm.attributesOfItem(atPath: url.path)
            #expect(attrs[.posixPermissions] as? Int == mode)
        }
        for agent in AgentPlatform.allCases {
            for decision in HookDecision.allCases {
                let process = try fixture.launch(agent)
                let request = try inbox.next("\(agent) \(decision)")
                #expect(request.platform == agent && request.sessionID == "turn42")
                #expect(request.cwd == "/tmp/project" && request.transcriptPath == "log")
                server.resolve(request.id, decision: decision)
                server.resolve(request.id, decision: .deny)
                #expect(try fixture.result(process) == decision.response(for: agent))
            }
            let stop = try fixture.launch(agent, stop: true)
            #expect(try inbox.next("\(agent) stop").isStop)
            #expect(try fixture.result(stop) == (agent == .cursor || agent == .antigravity ? "{}" : ""))
        }
        let safe = #"{"toolCall":{"name":"run_command","args":{"CommandLine":"swift test"}}}"#
        let fast = try fixture.launch(.antigravity, input: safe)
        #expect(try fixture.result(fast) == #"{"decision":"allow"}"#)
        server.setMode(.allCommands)
        let process = try fixture.launch(.antigravity, input: safe)
        let pending = try inbox.next("all commands")
        process.terminate()
        process.waitUntilExit()
        #expect(inbox.cancelled.wait(timeout: .now() + 2) == .success)
        #expect(inbox.cancelledID == pending.id)
        server.resolve(pending.id, decision: .allow)
        server.stop()
        #expect(!fm.fileExists(atPath: fixture.socket.path))
    }
}

private final class HookInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [AgentHookRequest] = []
    private let ready = DispatchSemaphore(value: 0)
    let cancelled = DispatchSemaphore(value: 0)
    private var id: String?
    var cancelledID: String? { lock.withLock { id } }
    func receive(_ request: AgentHookRequest) {
        lock.withLock { queue.append(request) }
        ready.signal()
    }
    func next(_ context: String) throws -> AgentHookRequest {
        try #require(ready.wait(timeout: .now() + 3) == .success, "\(context)")
        return lock.withLock { queue.removeFirst() }
    }
    func cancel(_ id: String) {
        lock.withLock { self.id = id }
        cancelled.signal()
    }
}
