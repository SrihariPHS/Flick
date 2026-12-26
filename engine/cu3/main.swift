// cu-core: fast computer use for agents on macOS.
//
// One long-lived process keeps the Accessibility channel warm and answers MCP
// (JSON-RPC), one message per line, on the connection it was started with.
import AppKit
import ApplicationServices
import Darwin
import Foundation

signal(SIGPIPE, SIG_IGN)
let loopReady = DispatchSemaphore(value: 0)
Thread.detachNewThread {
    observerLoop = CFRunLoopGetCurrent()
    loopReady.signal()
    // Keep the loop alive with a port even before any observer is added.
    CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, CFMachPortCreate(nil, nil, nil, nil), 0), .defaultMode)
    CFRunLoopRun()
}
loopReady.wait()
// Flick: CU_FD is one end of a connected pair that only its parent holds the other end of. No path to connect to, so
// no other program can borrow this process's Accessibility permission, and it ends with the app that started it.
let connection = ProcessInfo.processInfo.environment["CU_FD"].flatMap(Int32.init)
func stop(_ why: String) -> Never { FileHandle.standardError.write(Data("cu-core: \(why)\n".utf8)); exit(1) }
guard let connection, fcntl(connection, F_SETFD, FD_CLOEXEC) == 0 else { stop("started without a connection of its own (CU_FD)") }

// Ask once (shows the system prompt naming CuCore when launched as the app).
// Every AX call anywhere gives up after 0.5 s instead of macOS's default 6 s.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
// CU_ASK=0: started by another app, whose name these questions would then carry, and which asks for itself.
let mayAsk = ProcessInfo.processInfo.environment["CU_ASK"] != "0"
_ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": mayAsk] as CFDictionary)
if mayAsk, !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }  // or CuCore is not even in that list

Thread.detachNewThread { serve(connection, 1) { exit(0) } }

// A real (invisible) app event loop: NSWorkspace only refreshes its running-app
// list, and AppleScript only works, when the main loop is an NSApplication's.
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
