// cu-core: fast computer use for agents on macOS.
//
// One long-lived daemon keeps the Accessibility channel warm and answers on a
// Unix socket. It speaks MCP (JSON-RPC) directly, so `cu mcp` is a ~1 ms pipe,
// plus a tab-separated line protocol for the `cu` CLI. See DESIGN.md.
import AppKit
import ApplicationServices
import Darwin
import Foundation

signal(SIGPIPE, SIG_IGN)
if CommandLine.arguments.dropFirst().first == "learn-to-read" { learnToRead() }
let loopReady = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    observerLoop = CFRunLoopGetCurrent()
    loopReady.signal()
    // Keep the loop alive with a port even before any observer is added.
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, CFMachPortCreate(nil, nil, nil, nil), 0), .defaultMode)
    CFRunLoopRun()
}
loopReady.wait()
let sockPath = ProcessInfo.processInfo.environment["CU_SOCK"] ?? NSHomeDirectory() + "/.cu/core.sock"
func stop(_ why: String) -> Never { FileHandle.standardError.write(Data("cu-core: \(why)\n".utf8)); exit(1) }
try? FileManager.default.createDirectory(atPath: (sockPath as NSString).deletingLastPathComponent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
var addr = sockaddr_un()
addr.sun_family = sa_family_t(AF_UNIX)
// Cut short it would be another path, and anybody could be there.
guard sockPath.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { stop("the socket path is too long: \(sockPath)") }
_ = withUnsafeMutableBytes(of: &addr.sun_path) { strlcpy($0.baseAddress!.assumingMemoryBound(to: CChar.self), sockPath, $0.count) }
func atSocket(_ call: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32, _ fd: Int32) -> Int32 {
    withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
}
// One at a time. Two that started together each took the other's new socket for an old one and removed it, and both stayed.
let folder = open((sockPath as NSString).deletingLastPathComponent, O_RDONLY | O_CLOEXEC)
for _ in 0..<400 { if flock(folder, LOCK_EX | LOCK_NB) == 0 || errno != EWOULDBLOCK { break }; usleep(5_000) }
let server = socket(AF_UNIX, SOCK_STREAM, 0)
var there = stat()
if lstat(sockPath, &there) == 0 {
    // Only a socket of ours that nobody answers on is left over from before.
    guard there.st_mode & S_IFMT == S_IFSOCK, there.st_uid == getuid() else { stop("\(sockPath) is there already and is not a socket of mine") }
    let probe = socket(AF_UNIX, SOCK_STREAM, 0)
    guard atSocket(connect, probe) != 0 else { stop("already running at \(sockPath)") }
    close(probe)
    unlink(sockPath)
}
let mask = umask(0o177)  // nobody else's from the start
let bound = atSocket(bind, server)
umask(mask)
guard bound == 0, listen(server, 32) == 0 else { stop("cannot bind \(sockPath)") }
func socketFile() -> [UInt64]? { var s = stat(); return lstat(sockPath, &s) == 0 ? [UInt64(s.st_ino), UInt64(s.st_birthtimespec.tv_sec), UInt64(s.st_birthtimespec.tv_nsec)] : errno == ENOENT || errno == ENOTDIR ? [] : nil }
let ownSocket = socketFile()
flock(folder, LOCK_UN)
prepareReading()

// Ask once (shows the system prompt naming CuCore when launched as the app).
// Every AX call anywhere gives up after 0.5 s instead of macOS's default 6 s.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
// CU_ASK=0: started by another app, whose name these questions would then carry, and which asks for itself.
let mayAsk = ProcessInfo.processInfo.environment["CU_ASK"] != "0"
_ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": mayAsk] as CFDictionary)
if mayAsk, !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }  // or CuCore is not even in that list

// An update puts another file in this one's place. macOS then turns away what runs from the old one, which went on asking
// for the screen for ever, at a sixth of a processor. The next Flick starts the new one.
let serving = NSLock()
var callers = 0
/// Nobody can reach one whose socket is gone or is another's by now, so it goes as soon as its last caller has. macOS tells
/// programs that take pictures apart by their file: two engines of one file keep throwing each other out, for ever.
func leaveIfLost() {
    serving.lock(); defer { serving.unlock() }
    if callers == 0, let now = socketFile(), now != ownSocket { exit(0) }  // another's socket is left alone
}
let socketFolder = folder < 0 ? nil : DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: [.write, .delete, .rename, .revoke], queue: .global())
socketFolder?.setEventHandler { leaveIfLost() }
socketFolder?.resume()
leaveIfLost()  // it may have gone before anyone watched
Thread.detachNewThread {
    func file() -> [Int] { var s = stat(); return stat(Bundle.main.executablePath ?? CommandLine.arguments[0], &s) == 0 ? [Int(s.st_ino), s.st_mtimespec.tv_sec] : [] }
    let mine = file()
    while true {
        sleep(20)
        leaveIfLost()
        serving.lock()
        if callers == 0, file() != mine { unlink(sockPath); exit(0) }
        serving.unlock()
    }
}

Thread.detachNewThread {
    var number = 0
    while true {
        let client = accept(server, nil, nil)
        if client < 0 { usleep(10000); continue }
        number += 1
        let n = number
        serving.lock(); callers += 1; serving.unlock()
        Thread.detachNewThread { serve(client, n); serving.lock(); callers -= 1; serving.unlock(); leaveIfLost() }
    }
}

// A real (invisible) app event loop: NSWorkspace only refreshes its running-app
// list, and AppleScript only works, when the main loop is an NSApplication's.
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
