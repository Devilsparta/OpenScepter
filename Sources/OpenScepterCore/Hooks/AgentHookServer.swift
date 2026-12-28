import Darwin
import Foundation

/// One serial queue owns all descriptors. A request ID, never the reusable fd,
/// identifies a decision. Stop events are one-way and don't occupy an approval slot.
public final class AgentHookServer: @unchecked Sendable {
    private final class Peer {
        let source: DispatchSourceRead
        var bytes = Data()
        var request: AgentHookRequest?
        init(_ source: DispatchSourceRead) { self.source = source }
    }

    private let queue = DispatchQueue(label: "com.openscepter.hooks")
    private let path: String
    private var listener: DispatchSourceRead?
    private var peers: [Int32: Peer] = [:]
    private var mode = AntigravityHookGateMode.highRiskOnly
    private let receive: @Sendable (AgentHookRequest) -> Void
    private let cancel: @Sendable (String) -> Void

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                receive: @escaping @Sendable (AgentHookRequest) -> Void,
                cancel: @escaping @Sendable (String) -> Void) {
        path = home.appendingPathComponent("Library/Application Support/OpenScepter/run/agent-hook.sock").path
        self.receive = receive
        self.cancel = cancel
    }

    public func setMode(_ value: AntigravityHookGateMode) { queue.async { self.mode = value } }

    public func start() throws {
        try queue.sync {
            guard listener == nil else { return }
            let dir = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var info = stat()
            guard lstat(dir, &info) == 0, info.st_uid == geteuid(), info.st_mode & S_IFMT == S_IFDIR,
                  chmod(dir, 0o700) == 0 else { throw POSIXError(.EACCES) }
            var addr = sockaddr_un()
            guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
            addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
            addr.sun_family = sa_family_t(AF_UNIX)
            withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw POSIXError(.EMFILE) }
            var bound = false
            defer {
                if listener == nil {
                    close(fd)
                    if bound { unlink(path) }
                }
            }
            try withUnsafePointer(to: &addr) { pointer in
                try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
                    if lstat(path, &info) == 0 {
                        guard info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid(),
                              connect(fd, address, size) < 0, errno == ECONNREFUSED,
                              unlink(path) == 0 else { throw POSIXError(.EADDRINUSE) }
                    }
                    guard bind(fd, address, size) == 0 else { throw POSIXError(.EADDRINUSE) }
                    bound = true
                }
            }
            guard chmod(path, 0o600) == 0, listen(fd, 32) == 0,
                  fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EACCES) }
            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
            source.setEventHandler { [weak self] in self?.acceptPeer(fd) }
            source.setCancelHandler { close(fd) }
            listener = source
            source.resume()
        }
    }

    private func acceptPeer(_ listenerFD: Int32) {
        let fd = accept(listenerFD, nil, nil)
        guard fd >= 0 else { return }
        var uid = uid_t(), gid = gid_t(), one: Int32 = 1
        guard peers.count < 32, getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout.size(ofValue: one))) == 0,
              fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { close(fd); return }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        let peer = Peer(source)
        peers[fd] = peer
        source.setEventHandler { [weak self] in self?.readPeer(fd) }
        source.setCancelHandler { close(fd) }
        source.resume()
        queue.asyncAfter(deadline: .now() + 5) { [weak self, weak peer] in
            if let peer, peer.request == nil, self?.peers[fd] === peer { self?.finish(fd) }
        }
    }

    private func readPeer(_ fd: Int32) {
        guard let peer = peers[fd] else { return }
        var bytes = [UInt8](repeating: 0, count: 16384)
        let n = read(fd, &bytes, bytes.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard n > 0, peer.request == nil, peer.bytes.count + n <= 1_048_576 else { finish(fd); return }
        peer.bytes.append(contentsOf: bytes.prefix(n))
        guard peer.bytes.last == 0 else { return }
        peer.bytes.removeLast()
        guard let request = AgentHookRequest(packet: peer.bytes, mode: mode) else { finish(fd); return }
        peer.bytes = Data()
        if request.isStop {
            receive(request)
            finish(fd)
        } else {
            peer.request = request
            if request.needsApproval { receive(request) }
            else { finish(fd, decision: .allow) }
        }
    }

    public func resolve(_ id: String, decision: HookDecision) {
        queue.async {
            guard let fd = self.peers.first(where: { $0.value.request?.id == id })?.key else { return }
            self.finish(fd, decision: decision)
        }
    }

    private func finish(_ fd: Int32, decision: HookDecision? = nil) {
        guard let peer = peers.removeValue(forKey: fd) else { return }
        defer { peer.source.cancel() }
        guard let request = peer.request else { return }
        guard let decision else { cancel(request.id); return }
        let response = decision.response(for: request.platform)
        if !response.isEmpty {
            let bytes = Array((response + "\n").utf8)
            _ = bytes.withUnsafeBytes { write(fd, $0.baseAddress!, $0.count) }
        }
    }

    public func stop() {
        queue.sync {
            guard let listener else { return }
            listener.cancel()
            self.listener = nil
            unlink(path)
            for fd in Array(peers.keys) { finish(fd) }
        }
    }
}
