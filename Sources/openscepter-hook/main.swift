import Darwin

// No Foundation launch, logging or disk-based IPC. Connect before touching stdin so
// an absent app never holds the calling agent open, even with an unfinished pipe.
private func run() {
    let args = CommandLine.arguments
    guard args.count == 3, let home = getenv("HOME") else { return }
    // Obsolete GUI pre-execution hooks must exit silently, even with an older server.
    switch (args[1], args[2]) {
    case ("claude", "PermissionRequest"), ("codex", "PermissionRequest"),
         ("claude", "Stop"), ("codex", "Stop"), ("antigravity", "Stop"), ("cursor", "stop"): break
    default: return
    }
    let path = String(cString: home) + "/Library/Application Support/OpenScepter/run/agent-hook.sock"
    var addr = sockaddr_un()
    guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return }
    addr.sun_family = sa_family_t(AF_UNIX)
    addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return }
    defer { close(fd) }
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    var uid = uid_t(), gid = gid_t()
    guard connected == 0, getpeereid(fd, &uid, &gid) == 0, uid == geteuid() else { return }
    signal(SIGPIPE, SIG_IGN)
    var buffer = [UInt8](repeating: 0, count: 8192)
    var packet = Array("\(args[1])\n\(args[2])\n".utf8)
    while true {
        let count = read(STDIN_FILENO, &buffer, buffer.count)
        if count == 0 { break }
        guard count > 0, packet.count + count < 1_048_576 else { return }
        packet.append(contentsOf: buffer.prefix(count))
    }
    packet.append(0)
    let sent = packet.withUnsafeBytes { bytes -> Bool in
        var offset = 0
        while offset < bytes.count {
            let n = write(fd, bytes.baseAddress! + offset, bytes.count - offset)
            guard n > 0 else { return false }
            offset += n
        }
        return true
    }
    guard sent else { return }
    if args[2] == "stop" || args[2] == "Stop" {
        // On Darwin an immediate exit can invalidate peer credentials before accept().
        // Wait only for the listener to consume the packet, never for UI or a decision.
        var completion = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        _ = poll(&completion, 1, 50)
        if args[1] == "cursor" || args[1] == "antigravity" { print("{}") }
        return
    }
    // A full newline-terminated response is required. EOF/cancellation is native passthrough.
    var response = [UInt8]()
    while response.count < 1024 {
        let n = read(fd, &buffer, buffer.count)
        guard n > 0 else { return }
        response.append(contentsOf: buffer.prefix(n))
        if response.last == 10 {
            _ = response.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress!, $0.count) }
            return
        }
    }
}

run()
