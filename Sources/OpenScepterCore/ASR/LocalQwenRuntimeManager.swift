import Combine
import Foundation

/// One worker per app. Serializing requests also bounds Metal memory when previews overlap a release.
public final class LocalQwenRuntimeManager: ObservableObject, @unchecked Sendable {
    public static let shared = LocalQwenRuntimeManager()
    @Published public private(set) var status = ""
    @Published public private(set) var installing = false
    private let queue = DispatchQueue(label: "OpenScepter.Qwen.MLX", qos: .userInitiated)
    private let root: URL
    private var worker: Process?
    private var loaded: LocalQwenModel?
    private var idle: DispatchWorkItem?
    private let now: @Sendable () -> ContinuousClock.Instant
    private var lastActivity: ContinuousClock.Instant?
    @MainActor private var selectedModel: LocalQwenModel?

    public static func managedModel(for config: AppConfig) -> LocalQwenModel? {
        config.asrProvider == .localQwenASR && config.localQwenMode == .managed ? config.localQwenModel : nil
    }

    /// Called at launch and on engine changes. Installation can complete after the
    /// user switches away, so recheck the current selection before warming.
    @MainActor public func select(_ model: LocalQwenModel?) {
        guard selectedModel != model else { return }
        if selectedModel != nil { release() }
        selectedModel = model
        prepareSelectedModel()
    }

    @MainActor public func prepareSelectedModel() {
        guard let model = selectedModel else { return }
        queue.async { [self] in
            guard isInstalled(model) else { return }
            do { try ensureLoaded(model) }
            catch { report(error.localizedDescription) }
        }
    }

    static func needsPing(elapsed: Duration) -> Bool { elapsed > .seconds(45) }

    public init(baseDirectory: URL? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
        self.now = now
        root = baseDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenScepter/local-qwen-asr")
    }

    private var resources: URL {
        if let url = Bundle.main.url(forResource: "QwenRuntime", withExtension: nil) { return url }
        #if SWIFT_PACKAGE
        return Bundle.module.resourceURL!.appendingPathComponent("QwenRuntime")
        #else
        return Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/QwenRuntime")
        #endif
    }

    public func isInstalled(_ model: LocalQwenModel) -> Bool {
        FileManager.default.isExecutableFile(atPath: root.appendingPathComponent("venv/bin/python").path)
            && FileManager.default.fileExists(atPath: root.appendingPathComponent("models/\(model.rawValue)/model.safetensors").path)
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { self.status = message }
    }

    private func perform<T>(_ action: @escaping () throws -> T) async throws -> T {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do { continuation.resume(returning: try action()) }
                catch {
                    if !(error is CancellationError) { self.report(error.localizedDescription) }
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func process(_ executable: URL, arguments: [String]) -> Process {
        let child = Process()
        child.currentDirectoryURL = root
        child.executableURL = executable
        child.arguments = arguments
        child.environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "TMPDIR", "PATH", "LANG", "USER"].contains($0.key)
        }
        child.standardOutput = Pipe()
        child.standardError = FileHandle.nullDevice
        return child
    }

    public func install(model: LocalQwenModel, source: LocalQwenSource) async throws {
        try await perform { [self] in
            shutdown()
            DispatchQueue.main.async { self.installing = true }
            defer { DispatchQueue.main.async { self.installing = false } }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let child = process(URL(fileURLWithPath: "/bin/bash"), arguments: [
                resources.appendingPathComponent("install.sh").path, resources.path, model.rawValue, source.rawValue
            ])
            let pipe = Pipe()
            child.standardOutput = pipe
            child.standardError = pipe
            try child.run()
            var buffer = Data()
            var last = ""
            while true {
                let bytes = pipe.fileHandleForReading.availableData
                if bytes.isEmpty { break }
                buffer.append(bytes)
                while let end = buffer.firstIndex(of: 10) {
                    last = String(decoding: buffer[..<end], as: UTF8.self)
                    buffer.removeSubrange(...end)
                    if !last.hasPrefix("Requirement already satisfied") { report(String(last.prefix(180))) }
                }
            }
            child.waitUntilExit()
            guard child.terminationStatus == 0, isInstalled(model) else {
                throw SpeechEngineError("安装失败 · \(last.prefix(180))")
            }
            report("\(model.label) 已安装，可离线使用")
        }
        await MainActor.run {
            if selectedModel == model { prepareSelectedModel() }
        }
    }

    public func warm(_ model: LocalQwenModel) async throws {
        try await perform { try self.ensureLoaded(model) }
    }

    public func transcribe(_ pcm: Data, model: LocalQwenModel) async throws -> String {
        try await perform {
            try self.ensureLoaded(model)
            return try self.call(pcm)
        }
    }

    /// A queued preview can be discarded outright. A running one yields at the
    /// next decoded token. Only its own request may receive the interrupt.
    private final class Preview: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var cancelled = false

        func begin() throws {
            try lock.withLock { if cancelled { throw CancellationError() } }
        }

        func sent(to child: Process) {
            lock.withLock {
                process = child
                if cancelled && child.isRunning { kill(child.processIdentifier, SIGUSR1) }
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if let process, process.isRunning { kill(process.processIdentifier, SIGUSR1) }
            }
        }

        func end() { lock.withLock { process = nil } }
    }

    func preview(_ pcm: Data, model: LocalQwenModel) async throws -> String {
        let ticket = Preview()
        return try await withTaskCancellationHandler {
            try await perform {
                try ticket.begin()
                try self.ensureLoaded(model)
                try ticket.begin()
                return try self.call(pcm, preview: ticket)
            }
        } onCancel: { ticket.cancel() }
    }

    public func release() {
        queue.async {
            self.shutdown()
            self.report("已释放本地模型")
        }
    }

    private func shutdown() {
        idle?.cancel()
        idle = nil
        if let worker, worker.isRunning { worker.terminate(); worker.waitUntilExit() }
        worker = nil
        loaded = nil
        lastActivity = nil
    }

    private func ensureLoaded(_ model: LocalQwenModel) throws {
        idle?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            self?.shutdown()
            self?.report("空闲 30 分钟，已释放本地模型")
        }
        if loaded != model || worker?.isRunning != true {
            shutdown()
            guard isInstalled(model) else { throw SpeechEngineError("请在「语音引擎」安装 \(model.label) 本地模型。") }
            report("正在加载 \(model.label) 并预热 Metal…")
            let child = process(root.appendingPathComponent("venv/bin/python"), arguments: [
                "-I", "-u", resources.appendingPathComponent("worker.py").path, model.rawValue
            ])
            child.standardInput = Pipe()
            try child.run()
            worker = child
            guard try call(nil) == "ready" else { shutdown(); throw SpeechEngineError("模型未就绪。") }
            loaded = model
            report("\(model.label) 已预热 · 空闲 30 分钟后释放")
        } else if let lastActivity, Self.needsPing(elapsed: lastActivity.duration(to: now())) {
            guard try call(nil, ping: true) == "pong" else {
                shutdown()
                throw SpeechEngineError("本地模型唤醒失败。")
            }
        }
        idle = timeout
        queue.asyncAfter(deadline: .now() + 1800, execute: timeout)
    }

    static func request(id: String, pcm: Data?, ping: Bool = false, preview: Bool = false) throws -> Data {
        let method = pcm == nil ? (ping ? "ping" : "warm") : (preview ? "preview" : "transcribe")
        let fields: [String: Any] = [
            "jsonrpc": "2.0", "id": id, "method": method,
            "params": pcm.map { ["pcm": $0.base64EncodedString()] } ?? [:]
        ]
        var data = try JSONSerialization.data(withJSONObject: fields)
        data.append(10)
        return data
    }

    private func call(_ pcm: Data?, ping: Bool = false, preview: Preview? = nil) throws -> String {
        guard let worker, let input = worker.standardInput as? Pipe, let output = worker.standardOutput as? Pipe else {
            throw SpeechEngineError("本地引擎未启动。")
        }
        let watchdog = DispatchWorkItem { if worker.isRunning { worker.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: watchdog)
        defer { watchdog.cancel() }
        do {
            let id = UUID().uuidString
            let request = try Self.request(id: id, pcm: pcm, ping: ping, preview: preview != nil)
            try input.fileHandleForWriting.write(contentsOf: request)
            preview?.sent(to: worker)
            defer { preview?.end() }
            var buffer = Data()
            repeat {
                let bytes = output.fileHandleForReading.availableData
                guard !bytes.isEmpty else { throw SpeechEngineError("本地推理进程退出或超时，请重新安装并测试。") }
                buffer.append(bytes)
            } while buffer.last != 10
            guard let reply = try JSONSerialization.jsonObject(with: buffer) as? [String: Any],
                  reply["id"] as? String == id, reply["jsonrpc"] as? String == "2.0" else {
                throw SpeechEngineError("本地引擎响应无效。")
            }
            if let result = reply["result"] as? String {
                // A no-op pickup must not postpone the next real page touch.
                lastActivity = now()
                return result
            }
            let error = reply["error"] as? [String: Any]
            throw SpeechEngineError(error?["message"] as? String ?? "本地推理失败。")
        } catch {
            shutdown()
            throw error
        }
    }
}
