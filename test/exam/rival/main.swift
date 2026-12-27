// Lets the exam talk to TerpPilot's own Mac engine (github.com/OnlyTerp/TerpPilot, Apache 2.0). None of its code is kept here:
// build.sh fetches it, and adds this file beside its own `terp-lab`. Everything is wired as in its app (Assistant.swift):
// the same engine, rules, picture reader and question before what can't be taken back. What differs:
//   it looks at one test window and no others, as terp-lab does, so nothing of the person's can be read or pressed;
//   the models are the ones named here, for the steps and for hard questions;
//   its picture reader may also see a window that lies past the edge of the screen, or it would be blind in a hidden exam.
// One JSON object a line. In: {"pid":1,"text":"..."}, then {"yes":true} to each {"may":"..."}. Out: {"done":"...","status":"done"}.
import AppKit
import ScreenCaptureKit
import TerpCore

setvbuf(stdout, nil, _IOLBF, 0)
// "steps" or "steps,hard questions". TerpPilot's own choice is claude-sonnet-5-6,claude-opus-5-6.
let named = (CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "claude-haiku-5-5").split(separator: ",").map(String.init), model = named[0], hard = named.last!, folder = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : NSTemporaryDirectory() + "rival"
let out = NSLock()
func tell(_ d: [String: Any]) { let s = String(data: try! JSONSerialization.data(withJSONObject: d), encoding: .utf8)!; out.withLock { print(s) } }

final class Answers: @unchecked Sendable {
    private let lock = NSLock(); private var waiting: CheckedContinuation<Bool, Never>?
    func wait() async -> Bool { await withCheckedContinuation { c in lock.withLock { waiting = c } } }
    func give(_ yes: Bool) { let w = lock.withLock { let w = waiting; waiting = nil; return w }; w?.resume(returning: yes) }
}
let answers = Answers()

func look(_ s: Screen) async -> Sight? {
    let at = s.place ?? s.frame
    guard !s.isClosed, CGPreflightScreenCaptureAccess(), at.width > 1, let all = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false) else { return nil }
    let hits = all.windows.filter { $0.owningApplication?.bundleIdentifier == s.bundle && abs($0.frame.width - at.width) < 4 && abs($0.frame.height - at.height) < 4 }
    guard !s.bundle.isEmpty, let w = hits.first(where: { $0.title == s.title }) ?? hits.first else { return nil }
    let c = SCStreamConfiguration(), scale = min(2, 1900 / max(w.frame.width, w.frame.height))
    c.width = Int(w.frame.width * scale); c.height = Int(w.frame.height * scale); c.showsCursor = false; c.ignoreShadowsSingleWindow = true
    guard let i = try? await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: w), configuration: c) else { return nil }
    return await Task.detached { Eyes.read(i, frame: w.frame, keep: true) }.value
}

func work(_ text: String, _ pid: pid_t, _ plans: Brain, _ thinks: Brain, _ webs: Brain) async {
    let services = MacServices(store: Store(folder: URL(fileURLWithPath: folder)), practice: true), desktop = MacDesktop(only: pid, closed: services.closed)
    let pilot = Pilot(desktop: desktop, services: services, planner: { plans }, thinker: { $0 ? webs : thinks })
    services.stopped = { [weak pilot] in pilot?.halted ?? true }; services.keep = { [weak pilot] in pilot?.keep($0) }
    pilot.sight = look
    pilot.approve = { tell(["may": $0]); return await answers.wait() }
    pilot.emit = { e in
        switch e {
        case .step(let s, let ok, let ms): tell(["step": s, "ok": ok, "ms": ms])
        case .repair(let s): tell(["step": "again: " + s, "ok": true, "ms": 0])
        case .watch: tell(["watch": true])
        default: break
        }
    }
    let o = await pilot.run(text)
    let said = o.map { $0.say.isEmpty ? $0.steps.last ?? "" : $0.say } ?? ""
    tell(["done": said, "status": o?.status.rawValue ?? "error", "model": o?.usedModel ?? false])
    for b in [plans, thinks, webs] { b.fresh() }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
AX.home = { f in
    let done = DispatchSemaphore(value: 0)
    CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue) { f(); done.signal() }
    CFRunLoopWakeUp(CFRunLoopGetMain()); done.wait()
}
MainActor.assumeIsolated { Keys.learn() }
let plans = ClaudeBrain(model: model, rules: Prompts.planner), thinks = ClaudeBrain(model: hard, rules: Prompts.thinker), webs = ClaudeBrain(model: hard, rules: Prompts.thinker, web: true)
Task.detached { try? await plans.warm(); tell(["ready": true, "trusted": AXIsProcessTrusted(), "sees": CGPreflightScreenCaptureAccess()]) }
Thread.detachNewThread {
    while let l = readLine() {
        guard let d = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? [String: Any] else { continue }
        if let yes = d["yes"] as? Bool { answers.give(yes) }
        else if let text = d["text"] as? String, let pid = d["pid"] as? Int { Task.detached { await work(text, pid_t(pid), plans, thinks, webs) } }
    }
    for b in [plans, thinks, webs] { b.close() }
    exit(0)
}
app.run()
