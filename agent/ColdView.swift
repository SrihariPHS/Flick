import AppKit

/// Experiment for the first typed Claude request. A control belongs to the
/// connection that read it. Move that connection once, never a table of IDs.
final class ColdView {
    private let listener: Int32
    private let dir: String
    private let lock = NSLock()
    private var claimed = false
    private var pending: (fd: Int32, target: Target)?

    struct Target: Codable {
        let pid: pid_t
        let request: String
        let started: UInt64

        static func start(_ pid: pid_t) -> UInt64? {
            guard let p = process(pid) else { return nil }
            return p.pbi_start_tvsec * 1_000_000 + p.pbi_start_tvusec
        }

        func current(_ dir: String) -> Bool {
            guard let data = try? String(contentsOfFile: dir + "/request", encoding: .utf8),
                  parse(data)?["request"] as? String == request,
                  !["added", "over", "askapps", "look", "behind"].contains(where: {
                      FileManager.default.fileExists(atPath: dir + "/" + $0)
                  }) else { return false }
            return Self.start(pid) == started
        }

        func accepts(_ app: String, in dir: String) -> Bool {
            guard current(dir), let running = NSRunningApplication(processIdentifier: pid),
                  !running.isTerminated, let name = running.localizedName, let bundle = running.bundleIdentifier,
                  NSRunningApplication.runningApplications(withBundleIdentifier: bundle).count == 1 else { return false }
            return [name.lowercased(), bundle.lowercased(), String(pid)].contains(app.lowercased())
        }
    }

    init?(_ dir: String) {
        var address = sockaddr_un()
        let path = dir + "/early"
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutableBytes(of: &address.sun_path) { strlcpy($0.baseAddress!.assumingMemoryBound(to: CChar.self), path, $0.count) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let bound = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, listen(fd, 1) == 0 else { close(fd); return nil }
        self.dir = dir
        listener = fd
    }

    func prepare(_ read: FirstRead, words: String, request: String, engine: String) -> String? {
        guard case .state(let pid, false) = read,
              words.range(of: #"(?i)\b(?:no|background|behind|focus|front|wait|stop|pause|forget|correction|scratch|cancel)\b"#, options: .regularExpression) == nil else { return nil }
        return lock.withLock {
            guard !claimed, pending == nil, let start = Target.start(pid) else { return nil }
            let target = Target(pid: pid, request: request, started: start)
            guard target.current(dir), let fd = connectEngine(engine) else { return nil }
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
                  let view = FirstRead.readInitial(pid, from: fd, textOnly: false),
                  target.current(dir) else { close(fd); return nil }
            pending = (fd, target)
            DispatchQueue.global().asyncAfter(deadline: .now() + 10) { [self] in
                lock.withLock {
                    if let pending { close(pending.fd); self.pending = nil; claimed = true }
                }
            }
            return view
        }
    }

    private static func process(_ pid: pid_t) -> proc_bsdinfo? {
        var p = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &p, size) == size else { return nil }
        return p
    }

    /// Both peers must be this executable, with the expected parentage.
    private static func peer(_ socket: Int32) -> pid_t? {
        var id: pid_t = 0, size = socklen_t(MemoryLayout<pid_t>.size)
        var path = [CChar](repeating: 0, count: 4096), own = path
        guard getsockopt(socket, SOL_LOCAL, LOCAL_PEERPID, &id, &size) == 0, id > 1,
              process(id)?.pbi_uid == geteuid(), proc_pidpath(id, &path, UInt32(path.count)) > 0,
              proc_pidpath(getpid(), &own, UInt32(own.count)) > 0, path == own else { return nil }
        return id
    }

    func serve(_ provider: pid_t) {
        DispatchQueue.global().async { [self] in
            defer { close(listener); unlink(dir + "/early") }
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            defer {
                // Keep the rendezvous alive until the receiver has checked our PID.
                // Darwin can lose LOCAL_PEERPID when the peer has already closed.
                var watch = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
                _ = poll(&watch, 1, 500)
                close(client)
            }
            guard let relay = Self.peer(client), Self.process(relay)?.pbi_ppid == UInt32(provider) else { return }
            lock.withLock {
                guard !claimed else { return }
                claimed = true
                guard let pending else { _ = write(client, "-", 1); return }
                self.pending = nil
                guard pending.target.current(dir), let bytes = try? JSONEncoder().encode(pending.target) else {
                    close(pending.fd)
                    return
                }
                // A successful sendmsg only queues a descriptor. Keep it
                // alive until receipt, then close before the relay uses it.
                let sent = Self.transfer(client, sending: pending.fd, data: bytes) != nil
                let received = sent && Self.confirm(client, byte: 1)
                close(pending.fd)
                if received && pending.target.current(dir) {
                    var released: UInt8 = 2
                    _ = write(client, &released, 1)
                }
            }
        }
    }

    /// A '-' before any cold read permits the usual connection. No fallback
    /// after a failed transfer or reconnect, as IDs may already be in flight.
    static func receive(_ dir: String, agent: pid_t, engine: String) -> (Int32, Target?)? {
        guard let socket = connectEngine(dir + "/early") else { return nil }
        defer { close(socket) }
        var watch = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        guard peer(socket) == agent, poll(&watch, 1, 1500) > 0,
              let (fd, bytes) = transfer(socket, sending: nil, data: Data(count: 256)) else { return nil }
        if fd < 0 {
            guard bytes == Data("-".utf8), let fresh = connectEngine(engine) else { return nil }
            return (fresh, nil)
        }
        var received: UInt8 = 1
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              let target = try? JSONDecoder().decode(Target.self, from: bytes), target.current(dir),
              write(socket, &received, 1) == 1, confirm(socket, byte: 2) else {
            close(fd); return nil
        }
        return (fd, target)
    }

    private static func confirm(_ socket: Int32, byte: UInt8) -> Bool {
        var watch = pollfd(fd: socket, events: Int16(POLLIN), revents: 0)
        var reply: UInt8 = 0
        return poll(&watch, 1, 500) > 0 && recv(socket, &reply, 1, MSG_DONTWAIT) == 1 && reply == byte
    }

    // Darwin aligns cmsghdr fields to four bytes. One SCM_RIGHTS payload.
    private static func transfer(_ socket: Int32, sending fd: Int32?, data: Data) -> (Int32, Data)? {
        var bytes = data
        let header = MemoryLayout<cmsghdr>.stride
        let size = header + MemoryLayout<Int32>.size
        let control = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 4)
        defer { control.deallocate() }
        let c = control.bindMemory(to: cmsghdr.self, capacity: 1)
        if let fd {
            c.pointee = cmsghdr(cmsg_len: socklen_t(size), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS)
            control.storeBytes(of: fd, toByteOffset: header, as: Int32.self)
        }
        var message = msghdr()
        message.msg_control = control
        message.msg_controllen = socklen_t(size)
        let n = bytes.withUnsafeMutableBytes { raw -> Int in
            var io = iovec(iov_base: raw.baseAddress, iov_len: raw.count)
            return withUnsafeMutablePointer(to: &io) {
                message.msg_iov = $0; message.msg_iovlen = 1
                return fd == nil ? recvmsg(socket, &message, 0) : sendmsg(socket, &message, 0)
            }
        }
        if let fd { return n == data.count ? (fd, data) : nil }
        guard n > 0, message.msg_flags & MSG_CTRUNC == 0 else { return nil }
        if message.msg_controllen == 0 { return (-1, bytes.prefix(n)) }
        guard message.msg_controllen == size, c.pointee.cmsg_len == size,
              c.pointee.cmsg_level == SOL_SOCKET, c.pointee.cmsg_type == SCM_RIGHTS else { return nil }
        return (control.load(fromByteOffset: header, as: Int32.self), bytes.prefix(n))
    }
}
