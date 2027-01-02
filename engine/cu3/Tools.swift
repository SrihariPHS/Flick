// The five tools: what each one does with its arguments and what it answers.
import AppKit
import ApplicationServices
import Foundation
import IOKit.pwr_mgt
import QuartzCore

struct Reply {
    var text: String
    var picture: Picture?
}

// MARK: - state

func state(_ args: [String: Any]) throws -> Reply {
    let app = try appFor(args)
    let pid = app.processIdentifier
    Session.current.host?.pid = pid
    guard AXIsProcessTrusted() else {
        throw CUError("cu-core has no Accessibility permission: System Settings > Privacy & Security > Accessibility > enable CuCore")
    }
    if let path = args["menu"] as? String { return Reply(text: try listMenu(pid, path)) }
    if let title = args["window"] as? String, !title.isEmpty { memory(pid).window = try withTurn(pid) { try window(titled: title, pid) } }
    if let id = args["read"] as? String, !id.isEmpty { return Reply(text: try fullText(pid, id, end: args["end"] as? Bool == true)) }
    let find = (args["find"] as? String ?? "").lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
    var options = ReadOptions(allWindows: (args["all"] as? Bool) ?? false, frames: (args["frames"] as? Bool) ?? false)
    options.followFocus = Session.current.host?.front == true && args["window"] == nil  // Flick
    // A first look for Flick's opening message. Don't queue a slow launch, OCR or
    // a loading page ahead of the model's own calls. Only a complete view will do.
    if args["initial"] as? Bool == true {
        guard sharedLock.withLock({ manualAXDone.contains(pid) }) || !isChromium(pid) else { return Reply(text: "") }
        let mem = memory(pid), previous = mem.latest, window = mem.window
        options.budget = 0.09
        let snap = snapshot(pid, options)
        let result = "\(app.localizedName ?? "?") pid=\(pid)\n" + snap.lines.joined(separator: "\n")
        guard !snap.busy, !snap.partial, !snap.unanswered, snap.windows.count == 1,
              snap.elementCount >= 3, snap.entries.first?.text.hasPrefix("# window \"") == true,
              !snap.entries.contains(where: { $0.text.contains("…\"") || $0.text.hasPrefix("# showing ") }),
              result.utf8.count <= 6000, neighbours(pid) == nil else {
            // act must never use a discarded partial view as its starting point.
            mem.latest = previous
            mem.window = window
            return Reply(text: "")
        }
        mem.initial = snap
        notePresence(pid)
        return Reply(text: args["prepare"] as? Bool == true ? "# Prepared\n" + result : result)
    }
    var snap = snapshot(pid, options)
    _ = watch(pid)
    // An app that is only just starting has no window yet.
    let starting = (app.launchDate ?? .distantPast).addingTimeInterval(3)
    while Date() < starting, snap.elementCount == 0 { Thread.sleep(forTimeInterval: 0.08); snap = snapshot(pid, options) }
    let loading = Date().addingTimeInterval(args["patience"] as? Double ?? 4)
    while snap.busy && Date() < loading { Thread.sleep(forTimeInterval: 0.15); snap = snapshot(pid, options) }
    func hits() -> [Entry] { snap.entries.filter { $0.id != nil && $0.text.lowercased().contains(find) } }
    // Words drawn in a picture are found much sooner than the end of a long table, so look there first.
    var spots: [Entry]?
    if !find.isEmpty && hits().isEmpty { spots = try? withTurn(pid) { try ocr(pid) } }
    let drawn = (spots ?? []).contains { $0.label.lowercased().contains(find) }
    // Text typed into a search field is not what was asked for.
    if !drawn, !find.isEmpty && hits().allSatisfy({ ["TextField", "SearchField"].contains($0.role) }) { options.search = find; options.budget = 7; snap = snapshot(pid, options) }

    let place = options.frames ? pixels(pid) : nil
    func line(_ e: Entry) -> String {
        guard let r = e.place.flatMap({ f in place.map { $0(f) } }) else { return e.line }
        return e.line + " @\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width))x\(Int(r.height))"
    }
    var lines = (find.isEmpty ? snap.entries : snap.entries.filter { $0.text.hasPrefix("# window") } + hits()).map(line)
    if (args["ocr"] as? Bool) == true || (find.isEmpty && snap.elementCount < 3 && !snap.entries.contains { $0.text.hasPrefix("# sheet") }) || (!find.isEmpty && hits().isEmpty) {
        if let spots = try? spots ?? withTurn(pid, { try ocr(pid) }) {
            let shown = find.isEmpty ? spots : spots.filter { $0.label.lowercased().contains(find) }
            if !shown.isEmpty { lines += ["# text read from the picture (click an id to press at that spot)"] + shown.map(line) }
        }
    }
    if find.isEmpty, snap.elementCount >= 3, let window = memory(pid).window, memory(pid).examined.insert(ElementKey(window)).inserted, let area = drawnArea(pid, snap) {
        let at = pixels(pid).map { $0(area) }.map { " within [\(Int($0.minX)),\(Int($0.minY))] to [\(Int($0.maxX)),\(Int($0.maxY))]" } ?? ""
        lines.append("# part of this window has no elements (a canvas or picture?)\(at): a screenshot shows it; words in it can be clicked by name")
    }
    var more = snap.partial ? "\n(app answered slowly: list may be partial; a dialog or busy app can cause this)" : ""
    if lines.count > maxLines {
        more = "\n(+\(lines.count - maxLines) more lines: pass find to narrow)"
        lines = Array(lines.prefix(maxLines))
    }
    if let context = Session.current.host?.context { lines += approvedContext(context, app, snap) }
    let head = "\(app.localizedName ?? "?") pid=\(pid)\(isFront(pid) ? " front" : "")"
    let warning = neighbours(pid).map { "\n" + $0 } ?? ""
    notePresence(pid)
    if !snap.partial && !snap.unanswered && !snap.busy { memory(pid).initial = nil }
    return Reply(text: head + warning + "\n" + lines.joined(separator: "\n") + more)
}

/// Everything written in one element (a document, a message list, a web page), not clipped to a line.
func fullText(_ pid: pid_t, _ id: String, end: Bool = false) throws -> String {
    if memory(pid).latest == nil { _ = snapshot(pid) }
    guard case .element(let e) = try Act(NSRunningApplication(processIdentifier: pid)!).resolve(.name(id)) else { throw CUError("\(id) is a spot on screen") }
    var out: [String] = []
    if let s = attrString(e, kAXValueAttribute), !s.isEmpty { out = [s] } else {
        let stop = CACurrentMediaTime() + 4
        func walk(_ n: AXUIElement, _ depth: Int) {
            if depth > 40 || CACurrentMediaTime() > stop { return }
            let s = attrString(n, kAXValueAttribute) ?? ""
            if !s.isEmpty { if out.last != s { out.append(s) }; return }
            let kids = attrList(n, kAXChildrenAttribute)
            if kids.isEmpty { let t = attrString(n, kAXTitleAttribute) ?? attrString(n, kAXDescriptionAttribute) ?? ""; if !t.isEmpty { out.append(t) } }
            kids.forEach { walk($0, depth + 1) }
        }
        walk(e, 0)
    }
    let all = out.joined(separator: "\n")
    if end { return String(all.suffix(40000)) }  // a log or a terminal: what is new is at the end
    return all.isEmpty ? "(no text in \(id))" : (all.count > 40000 ? String(all.prefix(40000)) + "\n(cut at 40000 of \(all.count) characters)" : all)
}

// MARK: - act

let tracing = ProcessInfo.processInfo.environment["CU_TRACE"] != nil  // step times on stderr

func describe(_ step: Step, _ mem: AppMemory) -> String {
    func name(_ r: Ref) -> String {
        guard case .name(let s) = r else { return r.description }
        guard let e = mem.targets[s] else { return "\"\(clip(s, 40))\"" }
        return "\(s) \(e.role)" + (e.label.isEmpty ? "" : " \"\(clip(e.label, 40))\"")
    }
    switch step {
    case .click(let r, let right, let count, let times, _): return (right ? "right-click " : count > 1 ? "double-click " : "click ") + name(r) + (times > 1 ? " x\(times)" : "")
    case .hover(let r): return "hover " + name(r)
    case .drag(let a, let b, _): return "drag \(name(a)) to \(name(b))"
    // Not what was typed: it can be a password, and this line ends up in logs. What a field reads now is in the change.
    case .set(let r, _): return "set " + name(r)
    case .type(let s, let into): return "type \(s.count) character\(s.count == 1 ? "" : "s")" + (into.map { " into " + name($0) } ?? "")
    case .key(let k, let n): return "key \(k)" + (n > 1 ? " x\(n)" : "")
    case .replace(let r, _, _, _): return "replace in " + name(r)
    case .select(let r, let f): return "select " + (f.map { "\"\(clip($0, 40))\" in " } ?? "") + name(r)
    case .menu(let m): return "menu " + m
    case .scroll: return "scroll"
    case .scrollTo(let r): return "scroll to " + name(r)
    case .waitFor(let t, let gone, _): return (gone ? "wait until gone " : "wait for ") + "\"\(t)\""
    case .wait: return "wait"
    case .expect(let r, let v, let gone, _): return "expect " + name(r) + (gone ? " gone" : v.map { " = \"\($0)\"" } ?? "")
    case .window(let w): return "window " + w
    case .app(let a): return "app " + a
    case .move: return "move"
    case .size: return "size"
    case .focus: return "focus"
    case .quit: return "quit"
    }
}

func act(_ args: [String: Any]) throws -> Reply {
    let steps = try Step.parse(args["steps"])
    let app: NSRunningApplication
    if let pid = Session.current.host?.preparedPID {
        // A prepared target must never implicitly launch a replacement or
        // move its IDs to another app in the same batch.
        guard let running = NSRunningApplication(processIdentifier: pid), !hasQuit(running),
              !steps.contains(where: { if case .app = $0 { return true }; return false }) else {
            throw CUError("the opening view no longer applies; read the intended app with state first")
        }
        app = running
    } else {
        app = try launch(args["app"] as? String ?? "", nil)
    }
    for case .app(let name) in steps { if let other = runningApp(name) { memory(other.processIdentifier).keepPages() } }
    let looks = steps.allSatisfy { switch $0 { case .wait, .waitFor, .expect, .scroll, .scrollTo, .window: true; default: false } }
    if !looks { memory(app.processIdentifier).keepPages() }  // it is being worked in or shown now
    return (args["foreground"] as? Bool) == true ? try inFront(app) { try act(app, steps, args) } : try act(app, steps, args)
}

/// Would these keys go to whatever document is there? Not after a step that opens or picks one (cmd+n, a menu, a window).
private func typesFirst(_ steps: [Step]) -> Bool {
    for step in steps {
        switch step {
        case .type(_, into: nil): return true
        case .key(let key, _): return !key.lowercased().hasPrefix("cmd+") || ["cmd+a", "cmd+v", "cmd+x", "cmd+z"].contains(key.lowercased())
        case .menu, .window: return false
        default: continue
        }
    }
    return false
}

private func act(_ app: NSRunningApplication, _ steps: [Step], _ args: [String: Any]) throws -> Reply {
    let first = app.processIdentifier
    if Session.current.host?.front == true, let now = topWindow(attrElement(appElement(first), kAXFocusedWindowAttribute)) { memory(first).window = now }  // Flick
    // The window this agent worked in was closed. With a new request, in the app the user has in front, it goes on with
    // what they look at. Otherwise what shows now may be the user's own document: nothing is typed before it was read.
    let mem = memory(first), asked = args["asked"] as? Double
    if let own = mem.window, !windowList(appElement(first)).contains(where: { same($0, own) }), !isBehindTab(own, first) {
        if asked != nil, asked != mem.asked, isFront(first) { mem.window = nil; mem.latest = nil }
        else if roleOf(own) != "Window" || title(own).isEmpty, !windowList(appElement(first)).isEmpty,
                typesFirst(steps) {
            mem.window = nil
            throw CUError("the window you worked in was closed, and another one is open now. Nothing was done: read it with state first")
        }
    }
    mem.asked = asked ?? mem.asked
    let before = memory(first).latest.flatMap { $0.narrowed ? nil : $0 } ?? snapshot(first)
    let opening = mem.initial
    let run = Act(app, before: before)
    run.behind = args["quiet"] as? Bool ?? false
    run.asked = args["asked"] as? Double
    run.noteExpected(steps)
    var done: [String] = []
    var failure = "", fresh: String?
    let host = Session.current.host
    host?.of = steps.count; host?.pid = first
    for (i, step) in steps.enumerated() {
        let began = CACurrentMediaTime()
        defer { if tracing { fputs("\(Int((CACurrentMediaTime() - began) * 1000)) ms  \(describe(step, memory(run.app.processIdentifier)))\n", stderr) } }
        do { try run.run(step); done.append(describe(step, memory(run.app.processIdentifier))); host?.ran = done.count } catch {
            if let changed = error as? ViewChanged, done.isEmpty { fresh = changed.now }
            if let stop = error as? NeedsYes {
                host?.held = (i + 1, stop.label)
                // enter() checked and consumed the opening view, but this
                // first press is still pending. The recipient can change
                // while the card is open, even outside a table row.
                if i == 0, host?.clicksDone == 0, let opening {
                    mem.initial = opening
                }
            }
            let left = steps.count - i - 1
            failure = "step \(i + 1) (\(describe(step, memory(run.app.processIdentifier)))) failed: \(error)" + (left > 0 ? "\n\(left) later step\(left == 1 ? "" : "s") not run" : "") + "\n"
            break
        }
    }
    defer { run.leave(); notePresence(run.app.processIdentifier) }
    if let fresh {
        // Nothing ran, so there is nothing to wait for. Its ids are current: it counts as the read that was asked for.
        mem.initial = nil
        throw CUError("The view changed since the request, so nothing was done. Plan again from how it is now:\n\(app.localizedName ?? "?") pid=\(first)\n" + fresh)
    }
    let pid = run.app.processIdentifier
    host?.pid = pid
    // A picture instead of the state was asked for, and pictures are not allowed: then what changed has to do.
    let blind = args["screenshot"] as? Bool == true && !CGPreflightScreenCaptureAccess()
    let showState = args["return_state"] as? Bool != false || blind
    let readState = showState || host?.data == true
    let after = readState && !hasQuit(run.app) ? run.settle(comparedTo: pid == first || !showState ? before : Snapshot()) : nil
    if readState, failure.isEmpty, !run.confirmsSettings(steps, in: after) {
        failure = "The steps ran, but the final view did not confirm every value that was set. Read state before trying again.\n"
    }
    if !showState {
        let notes = run.notes.map { "note: \($0)\n" }.joined()
        if failure.isEmpty {
            guard args["screenshot"] as? Bool == true else { return Reply(text: notes.isEmpty ? "ok" : "ok\n" + notes) }
            waitForPicture(pid, since: run.lookBefore)
            let shot = try withTurn(pid) { try picture(pid, longest: 1024) }
            return Reply(text: "ok\n" + notes, picture: shot)
        } else { throw CUError(failure + notes) }
    }
    var out = failure
    if done.count > 6 { out += "did: \(done.count) steps (\(done.prefix(2).joined(separator: "; ")); ... \(done.last!))\n" }
    else if !done.isEmpty { out += "did: " + done.joined(separator: "; ") + "\n" }
    if let warning = neighbours(pid) { out += warning + "\n" }
    out += run.notes.map { "note: \($0)\n" }.joined()
    var wantsPicture = (args["screenshot"] as? Bool) ?? false
    if let after {
        var change = pid == first ? diff(before, after, afterClick: run.afterClick) : "(now in \(run.app.localizedName ?? "?"))\n" + after.lines.prefix(120).joined(separator: "\n")
        // A card that was carried, a list that was sorted: the same lines, elsewhere.
        if change.isEmpty {
            let ids = { (s: Snapshot) in s.entries.compactMap(\.id) }
            if ids(before) != ids(after), Set(ids(before)) == Set(ids(after)) { change = "(the same things in a new order:)\n" + after.lines.prefix(80).joined(separator: "\n") }
        }
        // Changes that carry no content ("the field area moved") do not answer what the agent wants to know.
        let says = change.split(separator: "\n").contains { l in !l.hasPrefix("~ ") || [" = \"", "Text", " on", " off", "*", "expanded", "disabled"].contains { l.contains($0) } }
        if !change.isEmpty { out += change }
        // A next page can keep its controls and change only what they are for. They have not changed, so they would go
        // unsaid, and asking for them costs a turn of the model.
        if pid == first, change.hasPrefix("+ ") || change.contains("\n+ "), after.entries.contains(where: { e in e.isControl && e.id.map { !change.contains($0 + " ") } == true }) {
            let all = after.lines.joined(separator: "\n")
            if all.utf8.count <= 2500 { out += "\n" + nowOnScreen + "\n" + all }
        }
        let drew = run.lookBefore.flatMap { was in thumbnail(pid).map { looksDifferent(was, $0) } }
        if change.isEmpty, drew == true {
            out += "(the UI tree did not change but the picture did: see it below)"
            wantsPicture = true
        } else if !says {
            // The steps may well have worked and ended where they began (the same sum again), so show what is there.
            let there = after.entries.filter { $0.role == "Text" || $0.focused }.prefix(8).map(\.line)
            out += (change.isEmpty ? "(looks the same as before" + (drew == false ? ", the picture too" : "") : "\n(nothing else changed") + (there.isEmpty ? ")" : "; now on screen:)\n" + there.joined(separator: "\n"))
        }
        // TextEdit exposes the unsaved dot on the close button. Include that fact
        // for the model to judge without reading the file or treating Cmd-S as proof.
        if failure.isEmpty, case .key(let key, 1)? = steps.last, key.lowercased() == "cmd+s",
           run.app.bundleIdentifier == "com.apple.TextEdit",
           !after.busy, !after.partial, !after.unanswered, let window = memory(pid).window,
           after.windows == [ElementKey(window)], let document = attrString(window, kAXDocumentAttribute),
           !document.isEmpty, let button = attrElement(window, kAXCloseButtonAttribute),
           let edited = attr(button, kAXEditedAttribute) as? Bool {
            out += edited ? "\nnote: TextEdit still shows unsaved changes" : "\nTextEdit reports no unsaved changes."
        }
    } else { out += "\(run.app.localizedName ?? "app") has quit" }
    var shot: Picture?
    if wantsPicture { if run.lookBefore != nil { waitForPicture(pid, since: run.lookBefore) }; do { shot = try withTurn(pid) { try picture(pid, longest: 1024) } } catch { out += "\n(no picture: \(error))" } }
    if !failure.isEmpty { throw CUError(out) }
    return Reply(text: out, picture: shot)
}

/// What comes after this line in a reply was there before too, or has been said above it.
let nowOnScreen = "now on screen:"

// MARK: - open (LaunchServices and the app's own menu: no Apple Events, so no "wants to control <App>" prompts)

func findApp(_ name: String) -> URL? {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
    if name.hasPrefix("/"), FileManager.default.fileExists(atPath: name) { return URL(fileURLWithPath: name) }
    let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
    let q = name.lowercased().replacingOccurrences(of: ".app", with: "")
    var prefixHit: URL?
    for dir in dirs {
        for item in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
            let base = String(item.dropLast(4)).lowercased()
            if base == q { return URL(fileURLWithPath: dir + "/" + item) }
            if prefixHit == nil && base.hasPrefix(q) { prefixHit = URL(fileURLWithPath: dir + "/" + item) }
        }
    }
    return prefixHit
}

/// The running app, started first if needed. `document` is a file path or URL to open in it. Never takes the front.
func launch(_ name: String, _ document: String?, show: Bool = false) throws -> NSRunningApplication {
    guard !name.isEmpty else { throw CUError("which app? pass app (name, bundle id or pid)") }
    let running = runningApp(name)
    if let running, document == nil {
        // Only an app that says it has no window is asked for one: one that is too busy to say may have many.
        var windows: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(appElement(running.processIdentifier), kAXWindowsAttribute as CFString, &windows)
        if answer == .cannotComplete || !orMain((windows as? [AXUIElement]) ?? [], appElement(running.processIdentifier)).isEmpty || running.activationPolicy != .regular { return running }
    }
    guard let url = running?.bundleURL ?? findApp(name) else { throw CUError("no installed app matching \"\(name)\" (see apps for running ones)") }
    // Flick working in front wants the app in front: holding it behind made its own front check refuse the open.
    let forFront = show || Session.current.host?.front == true
    if !forFront { frontGuard.keepBehind(url, 20, start: true) }
    defer { if !forFront { frontGuard.keepBehind(url, 4, start: false) } }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = forFront
    let done = DispatchSemaphore(value: 0)
    var app: NSRunningApplication?, failure: Error?
    let finish = { (a: NSRunningApplication?, e: Error?) in app = a; failure = e; done.signal() }
    if let document {
        let item: URL
        if document.contains("://") || document.hasPrefix("data:") || document.hasPrefix("x-apple.systempreferences:") { guard let u = URL(string: document) else { throw CUError("bad url \(document)") }; item = u }
        else {
            item = URL(fileURLWithPath: (document as NSString).expandingTildeInPath)
            guard FileManager.default.fileExists(atPath: item.path) else { throw CUError("no file at \(item.path)") }
        }
        NSWorkspace.shared.open([item], withApplicationAt: url, configuration: config, completionHandler: finish)
    } else {
        // Also right for a running app with no window: it is asked to reopen one, like clicking its Dock icon.
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: finish)
    }
    _ = done.wait(timeout: .now() + 10)
    if let failure { throw CUError("could not open: \(failure.localizedDescription)") }
    guard let app = app ?? runningApp(name) else { throw CUError("\(name) did not start") }
    sharedLock.withLock { appCache[name] = app }
    let stop = Date().addingTimeInterval(running == nil ? 6 : 1.5)
    while Date() < stop, windowList(appElement(app.processIdentifier)).isEmpty { Thread.sleep(forTimeInterval: 0.03) }
    return app
}

func openApp(_ args: [String: Any]) throws -> Reply {
    let document = (args["file"] as? String) ?? (args["url"] as? String)
    let name = args["app"] as? String ?? "", show = args["show"] as? Bool ?? false
    let web = document?.hasPrefix("http") == true, keep = show || args["keep"] as? Bool ?? false
    var page: String?, tabs: [AXUIElement] = []
    // It is this agent's turn in the app until its document is there: another one waiting for a window of its own would
    // take this one for it, and type there.
    let (app, note) = if document != nil, let app = runningApp(name) { try withTurn(app.processIdentifier) {
        let pid = app.processIdentifier, mem = memory(pid)
        guard web else { return try open(name, document, windowList(appElement(pid)), show) }
        if keep { mem.keepPages() } else {
            if mem.read == nil, mem.usersTab == nil { mem.usersTab = frontTab(pid) }
            closeRead(pid, last: false)
        }
        let own = !show && windowOfItsOwn(pid), window = browserWindow(pid), before = inputs()
        page = webArea(pid).flatMap { (attr($0, "AXURL") as? URL)?.absoluteString }
        tabs = browserTabs(pid)
        let opened = try open(name, document, windowList(appElement(pid)), show)
        if !show, mem.window == nil || own { mem.window = window }
        notePresence(pid)
        // Only a tab seen to come is Flick's to close. A link can also start a download or another app, a browser that
        // showed no tabs yet brings back the user's, and one the user opens while the page loads is theirs.
        if !keep, !tabs.isEmpty {
            let stop = CACurrentMediaTime() + 1.5  // a busy Mac shows it late
            repeat {
                if let tab = frontTab(pid), own || !tabs.contains(where: { same($0, tab) }) { mem.read = (tab, ""); keepIfUsed(pid, before); break }
                Thread.sleep(forTimeInterval: 0.02)
            } while CACurrentMediaTime() < stop
        }
        return opened
    } } else { try open(name, document, [], show) }
    let pid = app.processIdentifier
    if show { guard bringToFront(app) else { throw CUError("it is open, but macOS did not bring it to the front") } }
    var reply = try web ? loadedPage(pid, document!, page, tabs, quiet: args["quiet"] as? Bool ?? false || !isWaiting(since: args["asked"] as? Double)) : state(["app": "\(pid)", "patience": args["patience"] as? Double ?? 2.0])
    memory(pid).nameRead(title)  // a page that goes elsewhere later has another title, and stays
    // Not every browser shows the address where it can be read.
    if web, let at = webArea(pid).flatMap({ attr($0, "AXURL") as? URL })?.absoluteString { reply.text = "# page \(at.prefix(120))\n" + reply.text }
    reply.text = note + reply.text
    return reply
}

/// Agents that look things up at the same time each get a window: in one they would hide each other's page, which then
/// neither loads nor can be read. True if this made a new one, whose empty tab the link will use.
private func windowOfItsOwn(_ pid: pid_t) -> Bool {
    let app = appElement(pid), mem = memory(pid)
    if isFront(pid), sinceInput() < 3 { return false }  // the user is in it: no window under their hands
    guard let front = topWindow(attrElement(app, kAXFocusedWindowAttribute)) ?? windowList(app).first else { return false }
    // Chrome lists only the tabs that fit on its bar. With more than that a page could be neither found nor closed again.
    let full = browserTabs(pid).count > 20 && frontTab(pid) == nil
    if !full, let mine = mem.window, !isTaken(mine, pid), windowList(app).contains(where: { same($0, mine) }) {
        if !same(mine, front) { AXUIElementSetAttributeValue(mine, kAXMainAttribute as CFString, kCFBooleanTrue) }  // links go to the last used one
        return false
    }
    guard full || isTaken(front, pid) else { return false }
    let before = windowList(app)
    guard (try? pressKey("cmd+n", pid, keys: false)) != nil else { return false }
    let stop = CACurrentMediaTime() + 1.5
    while CACurrentMediaTime() < stop {
        if let new = windowList(app).first(where: { w in !before.contains { same($0, w) } }) { mem.window = new; return true }
        Thread.sleep(forTimeInterval: 0.02)
    }
    return false
}

/// A link opens in the window that was used last, which need not be the first one listed.
private func browserWindow(_ pid: pid_t) -> AXUIElement? {
    let mem = memory(pid)
    if let mine = mem.window, windowList(appElement(pid)).contains(where: { same($0, mine) }) { return mine }
    return topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute)) ?? windowList(appElement(pid)).first
}

/// The tabs of the browser window this agent works in. They lie deeper than a document window's, and beside the page.
private func browserTabs(_ pid: pid_t) -> [AXUIElement] {
    guard let window = browserWindow(pid) else { return [] }
    var level = [window], seen = 0
    while !level.isEmpty, seen < 400 {
        if let group = level.first(where: { roleOf($0) == "TabGroup" }) { return attrList(group, kAXChildrenAttribute).filter { roleOf($0) == "RadioButton" } }
        seen += level.count
        level = level.flatMap { roleOf($0) == "WebArea" ? [] : attrList($0, kAXChildrenAttribute) }
    }
    return []
}
private func frontTab(_ pid: pid_t) -> AXUIElement? { browserTabs(pid).first { (attr($0, kAXValueAttribute) as? NSNumber)?.intValue == 1 } }

/// Looking ten things up would leave ten tabs, and the last one in front of the user's own. So a page that was only read
/// is closed before the next one opens, and at the end of the request, when the user's tab comes back too. One that was
/// shown, was worked in or went elsewhere stays.
func closeRead(_ pid: pid_t, last: Bool) {
    let mem = memory(pid)
    if last, let older = mem.older { closeTab(pid, older, last: true) }
    if let read = mem.read, closeTab(pid, read, last: last) == .alone { mem.older = read }
    mem.read = nil
    if last { mem.older = nil; mem.usersTab = nil }
}

/// Chrome adds to a tab's name what goes on in it ("… – Permission requested, press …", "… - High memory usage - 800 MB").
private func pageName(_ tab: String) -> String {
    tab.replacingOccurrences(of: #"( [–-] (Permission requested|High memory usage|Memory usage|Audio playing|Audio muted|Inactive tab|Network error)\b.*)$"#, with: "", options: .regularExpression)
}

private enum Closed { case yes, no, alone }

/// `last`: nothing follows, so its window may close with it.
@discardableResult private func closeTab(_ pid: pid_t, _ read: (tab: AXUIElement, title: String), last: Bool) -> Closed {
    let mem = memory(pid)
    guard !read.title.isEmpty, pageName(title(read.tab)) == pageName(read.title), let group = attrElement(read.tab, kAXParentAttribute) else { return .no }
    let all = attrList(group, kAXChildrenAttribute).filter { roleOf($0) == "RadioButton" }
    guard all.contains(where: { same($0, read.tab) }) else { return .no }
    guard last || all.count > 1 else { return .alone }
    func front() -> AXUIElement? { all.first { (attr($0, kAXValueAttribute) as? NSNumber)?.intValue == 1 } }
    // Its own button closes this page and no other, whatever is in front by now: several agents may share the window.
    // A tab that plays something has a button for the sound as well, before this one.
    func button() -> AXUIElement? { attrList(read.tab, kAXChildrenAttribute).last { roleOf($0) == "Button" } }
    var back = mem.usersTab
    if let now = front(), !same(now, read.tab) {
        back = nil
        if button() == nil {  // many tabs: only the one in front has a button
            if isFront(pid), sinceInput() < 3 { return .no }
            guard perform(read.tab, kAXPressAction) else { return .no }
            let stop = CACurrentMediaTime() + 0.5
            while button() == nil, CACurrentMediaTime() < stop { Thread.sleep(forTimeInterval: 0.02) }
            guard let button = button(), perform(button, kAXPressAction) else { _ = perform(now, kAXPressAction); return .no }
            waitQuiet(pid, atMost: 0.3)
            _ = perform(now, kAXPressAction)
            return .yes
        }
    }
    if let button = button() { guard perform(button, kAXPressAction) else { return .no } } else {
        // The menu command closes the tab in front of the window that has the keys: only when that is this one.
        guard front().map({ same($0, read.tab) }) == true, same(attrElement(appElement(pid), kAXFocusedWindowAttribute), browserWindow(pid)),
              (try? pressKey("cmd+w", pid, keys: false)) != nil else { return .no }
    }
    guard last, let back, all.contains(where: { same($0, back) }), !same(back, read.tab) else { return .yes }
    waitQuiet(pid, atMost: 0.3)
    _ = perform(back, kAXPressAction)
    return .yes
}

/// As soon as the user does something in the browser while such a page is open, it is theirs and stays.
private func keepIfUsed(_ pid: pid_t, _ before: UInt64) {
    let mem = memory(pid)
    guard let page = mem.read else { return }
    var seen = before
    Thread.detachNewThread {
        while [mem.read, mem.older].contains(where: { $0.map { same($0.tab, page.tab) } ?? false }) {
            // Counted, not timed: macOS tells of a single scroll or click up to half a second late.
            let count = inputs()
            if count != seen, isFront(pid) { return mem.keepPages() }
            seen = count
            Thread.sleep(forTimeInterval: 0.1)
        }
    }
}

/// The page in this agent's window, once there is one. It lies deep, but there are few elements on the way to it.
func webArea(_ pid: pid_t) -> AXUIElement? {
    guard let window = browserWindow(pid) else { return nil }
    var level = [window], seen = 0
    while !level.isEmpty, seen < 400 {
        if let hit = level.first(where: { roleOf($0) == "WebArea" }) { return hit }
        seen += level.count
        level = level.flatMap { attrList($0, kAXChildrenAttribute) }
    }
    return nil
}

private let inputKinds: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel, .leftMouseDragged, .flagsChanged, .mouseMoved]
/// Seconds since the user last touched the keyboard, mouse or trackpad.
func sinceInput() -> Double { inputKinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 0 }
/// The user asked and has not touched anything since: they are waiting for this, and something may be shown for a moment.
/// After ten seconds without a touch they may be reading, but then a moment does no harm either.
func isWaiting(since asked: Double?) -> Bool { sinceInput() > max(1.5, min(10, Date().timeIntervalSince1970 - (asked ?? 0) - 1)) }
/// How often they have so far. Moving the mouse across a page is not using it.
private func inputs() -> UInt64 { inputKinds.dropLast(2).reduce(0) { $0 + UInt64(CGEventSource.counterForEventType(.hidSystemState, eventType: $1)) } }

/// Nothing may come in front of a film, a call or a presentation: the front app fills the screen, or keeps it awake.
func watching() -> Bool {
    guard let front = frontPid() else { return true }
    if windowList(appElement(front)).contains(where: { attrBool($0, "AXFullScreen") }) { return true }
    var held: Unmanaged<CFDictionary>?
    guard IOPMCopyAssertionsByProcess(&held) == kIOReturnSuccess, let all = held?.takeRetainedValue() as? [Int: [[String: Any]]] else { return false }
    return all.contains { pid, list in
        list.contains { ["PreventUserIdleDisplaySleep", "NoDisplaySleepAssertion"].contains($0["AssertType"] as? String ?? $0["AssertionType"] as? String ?? "") }
            && NSRunningApplication(processIdentifier: pid_t(pid))?.activationPolicy == .regular
    }
}

/// A new tab is empty at first, and answering then costs the model another turn or two of waiting. So the answer is
/// read once the page says it has loaded and has come to rest, and again while there is hardly anything in it.
private func loadedPage(_ pid: pid_t, _ asked: String, _ before: String?, _ tabs: [AXUIElement], quiet: Bool) throws -> Reply {
    _ = watch(pid)
    let start = CACurrentMediaTime()
    func address(_ page: AXUIElement) -> String { (attr(page, "AXURL") as? URL)?.absoluteString ?? "" }
    var loaded: CFTimeInterval?, came = false, stalled = false
    while CACurrentMediaTime() - start < 6 {
        let now = CACurrentMediaTime()
        // Until the new tab is there, the page that was in front before still answers.
        if let page = webArea(pid), !attrList(page, kAXChildrenAttribute).isEmpty, now - start > 5 || !["", "about:blank"].contains(address(page)), address(page) != before || now - start > 5 || frontTab(pid).map({ tab in !tabs.contains { same($0, tab) } }) == true {
            came = true
            // Adverts and players can go on loading long after everything worth reading is there.
            if attr(page, "AXLoaded") as? Bool != false || now - start > 3 { loaded = loaded ?? now }
        }
        if loaded == nil, now - start > 2.5, webArea(pid) == nil { break }  // not a browser
        // Some browsers are set to open links in a window of their own.
        if !came, now - start > 0.4, let w = windowList(appElement(pid)).first(where: { shows($0, asked, local: false) == true }), !same(w, memory(pid).window) { memory(pid).window = w }
        if let loaded, now - max(loaded, lastChange(pid)) > 0.25 || now - loaded > 1 { break }
        // Behind other windows a browser may never say that it has loaded. What is there after a pause is all there will be.
        if loaded == nil, came, now - start > 0.8, now - lastChange(pid) > 0.5 { loaded = now; stalled = true; break }
        Thread.sleep(forTimeInterval: 0.05)
    }
    var reply = try state(["app": "\(pid)", "patience": stalled ? 0.0 : 1.0])
    /// Hardly anything there, or only the frame around what it says it is still loading.
    func bare() -> Bool {
        let lines = reply.text.components(separatedBy: " WebArea ").dropFirst().joined().split(separator: "\n")
        return lines.count < (stalled ? 45 : 25) || lines.count < 80 && lines.contains { $0.range(of: #"(Text|Group|Heading) "(Loading|Fetching)\b"#, options: .regularExpression) != nil }
    }
    func fill(_ seconds: Double, unless: () -> Bool = { false }) throws {
        let stop = CACurrentMediaTime() + seconds
        while bare(), !unless(), CACurrentMediaTime() < stop { Thread.sleep(forTimeInterval: 0.2); reply = try state(["app": "\(pid)", "patience": 0.0]) }
    }
    guard loaded != nil else { return reply }
    if memory(pid).window == nil { memory(pid).window = browserWindow(pid) }
    try fill(stalled ? 0.4 : 1.2)
    guard bare(), !isFront(pid), let app = NSRunningApplication(processIdentifier: pid) else { return reply }
    // Some pages (Google Flights, Amazon) load nothing while their window is covered. If the user is only waiting, it is
    // shown for the moment that takes, and the screen given back.
    // A page with next to no buttons or links is simply a short one.
    let controls = reply.text.components(separatedBy: " WebArea ").dropFirst().joined().components(separatedBy: "\n").filter { $0.contains(" Link ") || $0.contains(" Button ") || $0.contains("Button \"") }.count
    guard stalled || controls > 3 else { return reply }
    if !quiet, !watching() {
        let shown = CACurrentMediaTime()
        // The moment the user does something, they get their screen back.
        try? inFront(app, within: 0.5) { try fill(3) {
            let now = CACurrentMediaTime()
            // A page that has loaded by now, has something to read and stays short is simply short.
            return sinceInput() < now - shown || now - shown > 0.7 && now - lastChange(pid) > 0.4 && reply.text.range(of: #"Text "[^"]{25,}"#, options: .regularExpression) != nil && webArea(pid).map { attr($0, "AXLoaded") as? Bool ?? true } == true
        }; Thread.sleep(forTimeInterval: 0.2); reply = try state(["app": "\(pid)"]) }
    }
    if bare() { reply.text += "\n(hardly anything is on this page yet. Some pages load only while they can be seen: act with foreground:true shows it for a moment)" }
    return reply
}

/// Is this what the window shows? The app says it as a file url; the same name in another folder is another document.
private func shows(_ w: AXUIElement, _ document: String, local: Bool) -> Bool? {
    guard let said = attrString(w, kAXDocumentAttribute), !said.isEmpty else { return nil }
    guard local else { return said == document || said == document + "/" }
    guard let url = URL(string: said), url.isFileURL else { return said.hasPrefix("/") ? said == document : nil }
    let path = { (p: String) in URL(fileURLWithPath: p).resolvingSymlinksInPath().standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased() }
    return path(url.path) == path((document as NSString).expandingTildeInPath)
}

private func open(_ app: String, _ document: String?, _ before: [AXUIElement], _ show: Bool) throws -> (NSRunningApplication, note: String) {
    let app = try launch(app, document, show: show), pid = app.processIdentifier
    if let document {
        // The document's own window becomes this agent's, even if the app was busy with others.
        // A web page is waited for where it is read, and not every browser says which address a window shows.
        let page = document.hasPrefix("http") && !before.isEmpty
        waitQuiet(pid, atMost: page ? 0.1 : 1)
        let name = URL(fileURLWithPath: document).lastPathComponent.lowercased(), bare = (name as NSString).deletingPathExtension
        // An app that is only starting first brings back every window it had when it was last closed.
        let starting = app.launchDate.map { Date().timeIntervalSince($0) < 10 } ?? false, local = !document.contains("://") && !document.hasPrefix("data:") && !document.hasPrefix("x-apple.")
        let stop = Date().addingTimeInterval(starting ? 8 : page ? 0.15 : 1.5)
        var found: AXUIElement?, note = ""
        // Not every app says which document a window shows: stop looking once it has a window and nothing happens any more.
        var opened = CACurrentMediaTime()
        while found == nil && Date() < stop {
            let windows = windowList(appElement(pid))
            // A window that does not say what it shows goes by its title: the new ones first, an old one only if there is no other like it.
            let mute = windows.filter { !bare.isEmpty && shows($0, document, local: local) == nil && title($0).lowercased().hasPrefix(bare) }
            let new = mute.filter { w in !before.contains { same($0, w) } }
            found = windows.first { shows($0, document, local: local) == true } ?? new.first ?? (mute.count == 1 && !local ? mute[0] : nil)
            // It was open already, in an app that does not say so.
            if found == nil, mute.count == 1, CACurrentMediaTime() - max(opened, lastChange(pid)) > 0.7 { found = mute[0]; note = "note: \"\(title(mute[0]))\" was open already and is taken for this file by its name: check that it is\n" }
            // It may have come as a tab behind another.
            if found == nil, local, let tab = windows.flatMap({ tabButtons($0) }).first(where: { title($0).lowercased() == name }) { _ = perform(tab, kAXPressAction) }
            if found != nil { break }
            if windows.isEmpty { opened = CACurrentMediaTime() } else if CACurrentMediaTime() - max(opened, lastChange(pid)) > (local ? 2 : 0.7) { break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        memory(pid).window = found
        if !note.isEmpty { return (app, note) }
        if found == nil, local {
            return (app, "note: no window shows \(URL(fileURLWithPath: document).lastPathComponent) yet, and what follows is another one: call state again\n")
        }
    }
    return (app, "")
}

// MARK: - apps, screenshot, dispatch

func apps() -> String {
    let front = frontPid()
    return liveApps().filter { $0.activationPolicy == .regular }
        .map { "\($0.localizedName ?? "?") [\($0.bundleIdentifier ?? "?")]\($0.processIdentifier == front ? " front" : "")" }
        .joined(separator: "\n")
}

func screenshot(_ args: [String: Any]) throws -> Reply {
    let named = (args["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    let pid = try named == nil ? nil : appFor(args).processIdentifier
    let p = try pid.map { pid in try withTurn(pid) { try picture(pid) } } ?? picture(nil)
    return Reply(text: "\(p.width)x\(p.height)" + (named == nil ? " whole screen" : "; act on this app with [x,y] = pixels of this picture"), picture: p)
}

/// Every tool and CLI op lands here. Returns an answer or throws.
func call(_ tool: String, _ args: [String: Any]) throws -> Reply {
    switch tool {
    case "state", "ax.state": return try state(args)
    case "act": return try act(args)
    case "screenshot", "shot", "screen.shot": return try screenshot(args)
    case "open": return try openApp(args)
    case "test": return try runTests(args["file"] as? String ?? "")
    case "quit": return try act(["app": args["app"] ?? "", "steps": [["quit": true]]])
    // v1 single-action ops, kept for existing scripts.
    case "ax.click":
        guard let id = args["id"] as? String, let pid = Session.current.memories.first(where: { $0.value.targets[id] != nil })?.key else { throw CUError("unknown id \(args["id"] ?? ""): call state again") }
        return try act(["app": "\(pid)", "steps": [["click": id]], "return_state": false])
    case "ax.key":
        guard let app = frontPid().flatMap(NSRunningApplication.init(processIdentifier:)) else { throw CUError("no front app") }
        return try act(["app": "\(app.processIdentifier)", "steps": [["key": args["key"] ?? "return"]], "return_state": false])
    case "ax.type": return try act(["app": args["app"] ?? "", "steps": [["type": args["text"] ?? ""]], "return_state": false])
    case "window.bounds":
        let ax = appElement(try appFor(args).processIdentifier)
        guard let w = attrElement(ax, kAXFocusedWindowAttribute) ?? windowList(ax).first, let f = frame(w) else { throw CUError("no window") }
        return Reply(text: "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
    case "window.set":
        var steps: [[String: Any]] = []
        if let x = args["x"], let y = args["y"] { steps.append(["move": [x, y]]) }
        if let w = args["w"], let h = args["h"] { steps.append(["size": [w, h]]) }
        return try act(["app": args["app"] ?? "", "steps": steps, "return_state": false])
    default:
        if let mine = try flickTool(tool, args) { return mine }  // Flick
        throw CUError("unknown tool \(tool)")
    }
}
