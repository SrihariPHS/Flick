// Running a batch of steps. Labels are looked up when their step runs, so one batch can open a dialog and
// fill it in. A step that turns out to have done nothing is reported, never passed over in silence.
import AppKit
import ApplicationServices
import Foundation

let actBudget = 26.0  // seconds; the caller gives up at 30

/// Symbols on keys and buttons, and the names accessibility gives them.
private let sameName: [Set<String>] = [
    ["×", "✕", "*", "x", "multiply", "multiply by", "times"], ["÷", "/", "divide", "divide by"],
    ["−", "–", "-", "subtract", "minus"], ["+", "add", "plus"], ["=", "equals", "equal"],
    ["%", "per cent", "percent", "percentage"], ["±", "+/-", "+/−", "⁺⁄₋", "change sign", "plus minus", "positive negative", "negate"],
    ["(", "open bracket", "open parenthesis", "left parenthesis"], [")", "close bracket", "close parenthesis", "right parenthesis"],
    [".", "decimal", "point", "decimal point", "decimal separator"], ["√", "square root"], ["c", "ac", "clear", "all clear"],
    ["×", "✕", "x", "close"], ["…", "⋯", "•••", "more", "more options"], ["←", "‹", "back"], ["save as", "save as:", "export as", "export as:"], ["→", "›", "forward"],
]

/// The view supplied with a request was out of date. Thrown before any step of ours touched the app.
struct ViewChanged: Error, CustomStringConvertible {
    let now: String
    var description: String { "the view changed since the request; read it with state before acting" }
}

/// What does something when it is pressed; a row or a field is only chosen.
private let presses: Set<String> = ["Button", "MenuItem", "MenuButton", "Link", "PopUpButton", "RadioButton", "CheckBox", "Tab", "MenuBarItem", "Switch", "Toggle"]

final class Act {
    private(set) var app: NSRunningApplication
    private var pid: pid_t { app.processIdentifier }
    private var mem: AppMemory { memory(pid) }
    private let focus = KeyFocus()
    private let deadline = CACurrentMediaTime() + actBudget
    private let session = Session.current
    private var turn: Turn?           // this app's input, while we have it
    private var focusedBefore: AXUIElement?  // to notice that our own steps moved the app to another window
    private let start: [String: String]      // what was on screen before the first step: id and line
    private var stepped = CFTimeInterval(0)  // when the last step that is not a wait began
    private var acted = false                // a step that can change the screen has run
    private var wereAway = false             // the app does not list its windows, because they are on another desktop
    private var known: Set<ElementKey>?      // the app's windows so far, to notice the ones our steps open
    private var mayOpen = false              // a step has run that can open or switch windows; others appear by themselves
    private var handovers = 0
    private var userTab: AXUIElement?  // the tab the user was looking at, put back afterwards
    private var commanded = false     // the last step gave a command that should show, by its shortcut or in the menu
    private var waitedInVain = false  // a wait ran out, so there is no point in giving the app still more time
    private var menuPressed = false
    private(set) var afterClick = false
    private var stale = false      // a step ran since the last read
    private var opener: (step: String, focus: AXUIElement?, sure: Bool)?  // the step just before this one, if it may open a place to type
    private(set) var notes: [String] = []
    var behind = false  // stay behind whatever happens
    var asked: Double?  // when the user asked
    private(set) var lookBefore: [UInt8]?  // the window's picture before the first step that may only show in pixels

    init(_ app: NSRunningApplication, before: Snapshot? = nil) {
        self.app = app
        start = Dictionary((before?.entries ?? []).compactMap { e in e.id.map { ($0, e.text) } }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Finding things

    @discardableResult
    private func read(_ options: ReadOptions = ReadOptions()) -> Snapshot {
        stale = false
        var options = options
        followNewWindow()
        // Our own step switched to another window: follow it. Changes made by others are ignored.
        let now = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute))
        if turn != nil, mayOpen, let now, !sameWindow(now, focusedBefore), !isOverlay(now) { options.followFocus = true; focusedBefore = now }
        return snapshot(pid, options)
    }

    /// A window that appears while our steps run, even during a wait, is where we work next (cmd+n, an Open panel).
    /// Unless another agent used the app in between: then it may be theirs. Or nothing we did can have opened it: an app
    /// that was just started goes on bringing back its old windows for a while.
    private func followNewWindow() {
        let all = windowList(appElement(pid)).filter { !isOverlay($0) }
        // The user came back from a full-screen app, or went to one: that shows and hides windows, and opens none.
        let away = !all.isEmpty && attrList(appElement(pid), kAXWindowsAttribute).isEmpty
        if away != wereAway { wereAway = away; known = (known ?? []).union(all.map(ElementKey.init)) }
        let new = known == nil ? [] : all.filter { !known!.contains(ElementKey($0)) }
        known = (known ?? []).union(all.map(ElementKey.init))
        let passed = appTurn(pid).handovers
        defer { handovers = passed }
        guard mayOpen, let mine = new.first, passed == handovers else { return }
        mem.window = mine
        if focus.reaches(pid) { focus.release(); focus.take(pid, mine) }
        stale = true
    }

    /// A supplied view can predate the model's first call by seconds. Check it
    /// under the app's input lock. A redraw can reuse an ID for a new control.
    /// The same window, read whole, goes back with the refusal: that is the read the model would ask for next.
    private func verifyInitialView() throws {
        guard let first = mem.initial else { return }
        var options = ReadOptions()
        options.budget = 0.09
        options.followFocus = true
        let now = snapshot(pid, options)
        let whole = !now.busy && !now.partial && !now.unanswered && neighbours(pid) == nil
            && now.windows == first.windows && sameWindow(now.focusedWindow, first.focusedWindow)
        guard whole, now.lines == first.lines, zip(first.entries, now.entries).allSatisfy({ a, b in
                  guard a.isControl else { return true }
                  guard case .element(let old)? = a.target, case .element(let new)? = b.target else { return false }
                  return same(old, new)
              }) else {
            let shown = now.lines.joined(separator: "\n")
            guard whole, shown.utf8.count <= 6000, !now.entries.contains(where: { $0.text.contains("…\"") || $0.text.hasPrefix("# showing ") }) else {
                throw CUError("the view changed since the request; read it with state before acting")
            }
            throw ViewChanged(now: shown)
        }
        mem.initial = nil
    }

    /// Wait for our turn in this app (agents sharing an app alternate) and hold it until a wait or the end.
    private func enter(key: Bool) throws {
        if turn == nil {
            let t = appTurn(pid)
            guard t.take(session, within: max(0.1, deadline - CACurrentMediaTime())) else {
                throw CUError(session.isCancelled ? "stopped" : "another agent kept this app busy; try again")
            }
            turn = t
            try verifyInitialView()
            if known == nil { handovers = t.handovers }
            followNewWindow()
            if let own = mem.window, isBehindTab(own, pid) {
                // Another agent's document, or the user's, is in front of ours in the same window.
                let front = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute))
                guard showTab(own, pid) else { throw CUError("could not switch to the tab \"\(attrString(own, kAXTitleAttribute) ?? "")\"") }
                if isFront(pid) { userTab = userTab ?? front }
                known = (known ?? []).union(windowList(appElement(pid)).map(ElementKey.init))
                stale = true
            }
            focusedBefore = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute))
        }
        if key {
            // A step of ours just opened or switched to this window (cmd+n, a dialog): that is where keys go now.
            let now = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute))
            if let now, !sameWindow(now, focusedBefore) {
                focusedBefore = now
                if isOverlay(now) { return }
                if mayOpen { mem.window = now }
            }
            // While Finder edits a file name it reports no focused window at all: taking the key again would end the edit.
            if now.map(isOverlay) ?? true, focus.reaches(pid) { return }
            focus.take(pid, memory(pid).window)
            focusedBefore = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute))
        }
    }

    /// Keys go wherever the app's caret is, and after switching windows it takes the app a moment to move it.
    /// So before any key: the caret must be in this agent's window. Typing into someone else's is never acceptable.
    private func confirmCaret() throws {
        guard let own = mem.window, windowList(appElement(pid)).count > 1 else { return }
        func here() -> Bool {
            let window = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute))
            if window.map(isOverlay) ?? true { return true }
            guard same(window, own) else { return false }
            guard let f = focusedElement(pid), let top = topWindow(attrElement(f, kAXWindowAttribute)) else { return true }
            return same(top, own)
        }
        if settledFor(0.4, here) { return }
        _ = setAttr(own, kAXMainAttribute, kCFBooleanTrue)
        focus.release(); focus.take(pid, own)
        guard settledFor(0.6, here) else { throw CUError("the app did not move its caret to your window \"\(attrString(own, kAXTitleAttribute) ?? "")\"; nothing was typed") }
    }

    /// Let others use the app; anything we still need is taken again by the next step.
    func leave() {
        syncEvents(); focus.release()
        if turn != nil, let userTab, isFront(pid), !same(userTab, mem.window), isBehindTab(userTab, pid) { _ = showTab(userTab, pid) }
        userTab = nil
        turn?.give(session); turn = nil
    }

    private func current() -> Snapshot { mem.latest ?? read() }

    /// The last read still describes the screen well enough to press `e`: same windows, and `e` still exists.
    private func stillValid(_ e: AXUIElement, _ snap: Snapshot) -> Bool {
        guard stale else { return true }
        let windows = windowList(appElement(pid))
        guard windows.count <= snap.windows.count + 1, snap.windows.isEmpty || windows.contains(where: { w in snap.windows.contains(ElementKey(w)) }),
              sameWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute), snap.focusedWindow) else { return false }
        return attr(e, kAXRoleAttribute) != nil
    }

    private func sameWindow(_ a: AXUIElement?, _ b: AXUIElement?) -> Bool { a == nil && b == nil || same(a, b) }

    static let valueRoles = textRoles.union(["PopUpButton", "Slider", "Incrementor", "Stepper", "CheckBox", "Switch", "Toggle", "DateField", "Image"])

    enum Match { case none, one(Entry), many([Entry]) }

    /// Exact label first (controls before plain text), then a unique partial match. Two different partial
    /// matches are an error with the choices listed: pressing the wrong button is worse than asking.
    /// To set something, what can hold a value comes first: the file called "Old", not the tab called "Old".
    static func match(_ name: String, in entries: [Entry], setting: Bool = false) -> Match {
        let q = name.lowercased()
        let named = entries.filter { $0.id != nil }
        func holds(_ e: Entry) -> Bool {
            e.role == "Image" ? e.label.lowercased() == q : e.role == "Row" ? e.label.lowercased().components(separatedBy: " | ").first == q
                : e.label.isEmpty && textRoles.contains(e.role) && e.text.lowercased().hasPrefix("\(e.role.lowercased()) = \"\(q)\"")
        }
        // Finder's columns can show the same name twice: in the open folder, which comes last, and in one it lies in.
        func deepest(_ list: [Entry]) -> Entry? {
            list.count == 1 ? list[0] : list.allSatisfy({ e in if case .element(let f)? = e.target, e.role == "TextField" { return attrString(f, kAXFilenameAttribute) != nil }; return false }) ? list.last : nil
        }
        if setting {
            let settable = named.filter { $0.enabled && ($0.label.lowercased() == q && valueRoles.contains($0.role) || holds($0)) }
            if let hit = settable.first(where: { $0.focused }) ?? deepest(settable) { return .one(hit) }
        }
        func best(_ list: [Entry]) -> [Entry] {
            let controls = list.filter { $0.isControl && $0.role != "Row" && $0.role != "Heading" }
            let usable = controls.filter(\.enabled)
            if !controls.isEmpty { return usable.isEmpty ? controls : usable }
            // A file's icon, not its name repeated in the path along the bottom.
            let pictures = list.filter { $0.role == "Image" }
            return pictures.count == 1 ? pictures : list
        }
        let exact = best(named.filter { $0.label.lowercased() == q || $0.text.lowercased() == q })
        // The same words can also stand somewhere as plain text, as a file's name does in the path along the bottom. What
        // holds them comes first: the row, or the field without a name of its own.
        // Nor is it a document's tab, which often has the name of what was chosen in it.
        func isTab(_ e: Entry) -> Bool {
            guard e.role == "RadioButton", let at = named.firstIndex(where: { $0.id == e.id }) else { return false }
            return named[..<at].last { !["RadioButton", "Button"].contains($0.role) }?.role == "TabGroup"
        }
        if exact.allSatisfy({ $0.role == "Text" || $0.role == "StaticText" || isTab($0) }) {
            if let hit = deepest(named.filter(holds)) { return .one(hit) }
        }
        if exact.count == 1 { return .one(exact[0]) }
        // "Venom" in the contents and "venom" in a sentence: the one spelt as asked, if it is the only one.
        let spelt = exact.filter { $0.label == name || $0.text == name }
        if exact.count > 1, spelt.count == 1 { return .one(spelt[0]) }
        if exact.count > 1 { return .many(exact) }
        // A key drawn as "×" is often called "Multiply", and the other way round.
        for names in sameName where names.contains(q) {
            let renamed = best(named.filter { $0.isControl && names.contains($0.label.lowercased()) })
            if renamed.count == 1 { return .one(renamed[0]) }
        }
        // A row is known by any of its columns.
        let rows = named.filter { $0.role == "Row" && $0.label.lowercased().components(separatedBy: " | ").contains(q) }
        if rows.count == 1 { return .one(rows[0]) }
        let partial = best(named.filter { $0.label.lowercased().contains(q) })
        return partial.isEmpty ? (rows.first.map { .one($0) } ?? .none) : (partial.count == 1 ? .one(partial[0]) : .many(partial))
    }

    private static func isId(_ name: String) -> Bool {
        name.range(of: #"^[et]\d+(c\d+)?$"#, options: .regularExpression) != nil
    }

    func resolve(_ ref: Ref) throws -> Target {
        switch ref {
        case .point(let p):
            if session.host?.front == true { return .point(p) }  // Flick
            if mem.shotScale == nil { _ = pixels(pid) }  // the pixels of the picture that would be taken now
            guard let s = mem.shotScale else { return .point(p) }
            // The window may have moved since the picture, or be gone.
            let windows = appWindows(pid)
            guard let origin = windows.first(where: { $0.id == s.window })?.bounds.origin else { throw CUError("the window in the last picture is no longer on screen: take a new screenshot") }
            let at = CGPoint(x: origin.x + p.x * s.perPixel, y: origin.y + p.y * s.perPixel)
            guard windows.contains(where: { $0.bounds.contains(at) }) else { throw CUError("\(ref) is outside the window") }
            return .point(at)
        case .name(let name):
            if Act.isId(name) { return try resolveId(name) }
            return try resolveLabel(name)
        }
    }

    private func resolveId(_ id: String) throws -> Target {
        let parts = id.split(separator: "c")
        guard let entry = mem.targets[String(parts[0])], let target = entry.target else { throw CUError("unknown id \(id): call state again") }
        if parts.count == 2, let c = Int(parts[1]) {
            guard c >= 1, c <= entry.cells.count else { throw CUError("\(parts[0]) has \(entry.cells.count) columns") }
            guard isGone(entry.cells[c - 1]) else { return .element(entry.cells[c - 1]) }
            // A page draws its sheet again after every cell. The row is the one with the same words, if no other has them.
            func alike(_ s: Snapshot?) -> [Entry] { (s?.entries ?? []).filter { $0.role == "Row" && $0.label == entry.label } }
            _ = read(); let are = alike(mem.latest)
            guard !entry.label.isEmpty, !entry.twin, are.count == 1, are[0].cells.count == entry.cells.count else { throw CUError("\(id) (\(entry.text)) is gone from the screen") }
            return .element(are[0].cells[c - 1])
        }
        if case .element(let e) = target {
            if isGone(e) {
                // The app rebuilt this part of its UI: find the element that took its place. One of several with that name
                // may be the wrong one, also when it is the only one left.
                func alike(_ s: Snapshot?) -> [Entry] { (s?.entries ?? []).filter { $0.id != nil && $0.role == entry.role && $0.label == entry.label } }
                let now = read().entries, are = alike(mem.latest)
                if let again = now.first(where: { $0.id == String(parts[0]) }), let t = again.target { return t }
                if !entry.label.isEmpty, !entry.twin, are.count == 1, let t = are[0].target { return t }
                throw CUError("\(id) (\(entry.text)) is gone from the screen")
            }
        }
        return target
    }

    private func isGone(_ e: AXUIElement) -> Bool {
        var role: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role) == .invalidUIElement
    }

    // MARK: A button that is drawn again between two presses

    /// A control among everything else that is on screen with it. `item`: the words of its row or list item, if it is in one.
    fileprivate struct Spot { let title: String?, role: String, label: String, window: AXUIElement?, page: [Entry], at: Int, item: [String]?, path: [String], only: Bool, risky: Bool }

    private func spot(_ e: AXUIElement, in snap: Snapshot?) -> Spot? {
        guard let snap, !snap.narrowed, !snap.partial, !snap.unanswered else { return nil }
        let page = snap.entries.filter { $0.id != nil }
        guard let at = page.firstIndex(where: { if case .element(let x)? = $0.target { return same(x, e) }; return false }) else { return nil }
        let entry = page[at], (path, item) = place(of: e)
        // Each of these is pressed by itself, with its own yes.
        let risky = (names(e) + [entry.label]).contains { name in
            name.range(of: #"\b(delete|pay|send|post|submit)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
                || session.host?.stopBefore?.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
        return Spot(title: snap.entries.first { $0.text.hasPrefix("# window") }?.text, role: entry.role, label: entry.label, window: topWindow(attrElement(e, kAXWindowAttribute)), page: page, at: at, item: item, path: path,
                    only: page.filter { $0.role == entry.role && $0.label == entry.label }.count == 1, risky: risky)
    }

    private static let money = #"[+\-−]?\s*(?:\p{Sc}\s*\d[\d.,]*|\d[\d.,]*\s*\p{Sc})"#
    private static let prices = try! NSRegularExpression(pattern: #"^\W*(?:(total|subtotal|amount)\W*)?"# + money + #"\W*$"#, options: .caseInsensitive)
    private static let counts = try! NSRegularExpression(pattern: #"^\W*(?:(qty|quantity|count|total|items|basket|cart)\W*)?([+\-−]?\d+(?:[.,:]\d+)?)\s*(%|°[CF]?|items)?\W*$"#, options: .caseInsensitive)
    private static let months = [DateFormatter(), { let f = DateFormatter(); f.locale = Locale(identifier: "en"); return f }()]
        .flatMap { $0.monthSymbols + $0.standaloneMonthSymbols + $0.shortMonthSymbols }.map(NSRegularExpression.escapedPattern).joined(separator: "|")

    /// Do two texts name the same thing? A price may change. A count may move as far as `steps` say, one press at a time:
    /// 3 to 2 is a count, 128 to 256 is another thing. "Order 123" is a name. A calendar's own button changes the month.
    private static func namesMatch(_ a: String, _ b: String, steps: [Double], calendar: Bool = false) -> Bool {
        if a == b { return true }
        let a = a.components(separatedBy: " | "), b = b.components(separatedBy: " | ")
        func found(_ r: NSRegularExpression, _ t: String) -> [String]? {
            r.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)).map { m in (1..<m.numberOfRanges).map { Range(m.range(at: $0), in: t).map { String(t[$0]) } ?? "" } }
        }
        func number(_ s: String) -> Double? {
            let parts = s.replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".").split(separator: ":").compactMap { Double($0) }
            return parts.count == 2 ? parts[0] * 60 + parts[1] : parts.first
        }
        return a.count == b.count && zip(a, b).allSatisfy { x, y in
            if x == y { return true }
            if calendar, [x, y].allSatisfy({ $0.range(of: "(?i)^(?:" + months + #")\b\W*(?:\d{4})?$"#, options: .regularExpression) != nil }) { return true }
            if let p = found(prices, x), let q = found(prices, y) { return p == q }
            guard let p = found(counts, x), let q = found(counts, y), p[0] == q[0], p[2] == q[2], let n = number(p[1]), let m = number(q[1]) else { return false }
            return steps.contains { abs(abs(n - m) - $0) < 1e-6 }
        }
    }

    /// How far `presses` can move a count: by one each, or by the number the button says, like "+15 min".
    private static func steps(_ label: String, _ presses: Int) -> [Double] {
        let own = label.range(of: #"\d+(?:\.\d+)?"#, options: .regularExpression).flatMap { Double(label[$0]) }
        var all: [Double] = []
        for n in 1...max(1, presses) {
            let times = Double(n)
            all.append(times)
            all.append(times / 2)
            if let own { all.append(own * times) }
        }
        return all
    }

    private static func isCalendar(_ label: String) -> Bool { label.range(of: #"(?i)\b(?:next|previous|prev)\W+(?:month|year)\b"#, options: .regularExpression) != nil }

    /// What a page reports about itself, with the role made for that.
    private func isStatus(_ e: Entry) -> Bool {
        guard ["Text", "StaticText"].contains(e.role), case .element(let x)? = e.target else { return false }
        var node: AXUIElement? = x
        for _ in 0..<3 {
            guard let n = node, roleOf(n) != "WebArea" else { return false }
            if attrString(n, kAXSubroleAttribute) == "AXApplicationStatus" { return true }
            node = attrElement(n, kAXParentAttribute)
        }
        return false
    }

    /// Is this what stood there before? Either its row or list item still has the same words, in the same list, or it
    /// stands in the same place on a page where nothing else has changed but prices, counts and the page's own status.
    private func isSame(_ was: Spot, _ now: Spot, presses: Int, toggled: Bool = false) -> Bool {
        guard was.role == now.role, was.title == now.title, sameWindow(was.window, now.window) else { return false }
        let steps = presses > 0 ? Act.steps(was.label, presses) : [], calendar = Act.isCalendar(was.label)
        func named(_ a: String, _ b: String) -> Bool {
            let states: Set<String> = ["on", "off"]
            if toggled, states.contains(a.lowercased()), states.contains(b.lowercased()) { return true }
            return Act.namesMatch(a, b, steps: steps, calendar: calendar)
        }
        if let a = was.item, let b = now.item { return a.count == b.count && zip(a, b).allSatisfy(named) && was.path == now.path }
        guard was.item == nil, now.item == nil else { return false }
        // Only a field these steps filled may hold something else.
        let filled = Set(requested.values.compactMap { $0.home?.label })
        func fits(_ page: [Entry], _ at: Int) -> Bool {
            guard page.count == was.page.count, at == was.at else { return false }
            for (i, b) in page.enumerated() where i != at {
                let a = was.page[i]
                guard a.role == b.role, named(a.label, b.label) || isStatus(b) else { return false }
                if toggles.contains(a.role) || filled.contains(b.label) || a.value == a.label && b.value == b.label { continue }
                guard named(a.value, b.value) else { return false }
            }
            return true
        }
        if fits(now.page, now.at) { return true }
        // "Saved" may have come.
        guard now.page.count > was.page.count else { return false }
        let known = Set(was.page.map(\.label)), me = now.page[now.at].id
        let rest = now.page.filter { $0.id == me || known.contains($0.label) || !isStatus($0) }
        return rest.firstIndex { $0.id == me }.map { fits(rest, $0) } ?? false
    }

    /// Where a control is in its row or list item and all the words there, or nil for those if it is in none or there are too many to read.
    private func place(of e: AXUIElement) -> (path: [String], item: [String]?) {
        var node = e, path: [String] = [], item: [String]?, inItem = false
        for _ in 0..<60 {
            guard let up = attrElement(node, kAXParentAttribute) else { break }
            let role = roleOf(node)
            if !inItem, role == "Row" || roleOf(up) == "List" {
                inItem = true
                var left = 200, words: [String] = []
                func add(_ n: AXUIElement) {
                    left -= 1
                    guard left > 0, !same(n, e) else { return }
                    let name = nameOf(n), value = textRoles.contains(roleOf(n)) ? attrString(n, kAXValueAttribute) ?? "" : ""
                    words += [name, value == name ? "" : value].filter { !$0.isEmpty }
                    attrList(n, kAXChildrenAttribute).forEach(add)
                }
                attrList(node, kAXChildrenAttribute).forEach(add)
                item = left > 0 && !words.isEmpty ? words : nil
                path.append("item")  // it may have moved within its list
            } else {
                path.append("\(role) \(attrList(up, kAXChildrenAttribute).filter { roleOf($0) == role }.firstIndex { same($0, node) } ?? -1)")
            }
            if roleOf(up) == "Window" { break }
            node = up
        }
        return (path, item)
    }

    /// Buttons that are there to bring something else on.
    private static func leadsOn(_ label: String) -> Bool { label.range(of: #"(?i)^\s*(?:[‹›<>←→↑↓«»◀▶▲▼]+|(?:next|previous|prev|back)(?: (?:page|month|week|day|year|slide|photo|picture|image|track))?|scroll (?:up|down|left|right)|page (?:up|down))\s*$"#, options: .regularExpression) != nil }

    /// The next of several presses. A page may have drawn the button again, or put something else beside it.
    private func follow(_ was: Spot, _ t: Target, done: Int) throws -> Target {
        waitQuiet(pid, atMost: 0.3)
        guard case .element(let old) = t else { return t }
        let gone = isGone(old)
        if !gone, Act.leadsOn(was.label) { return t }
        func refuse(_ why: String) -> CUError { CUError("pressed \(done) time\(done == 1 ? "" : "s"), then the page drew it again and \(why): look before pressing on") }
        if gone, was.risky { throw refuse("\"\(clip(was.label, 60))\" is pressed one at a time") }
        var found: [Entry] = []
        _ = settledFor(0.5) {
            let now = read()
            found = now.partial || now.unanswered ? [] : now.entries.filter { $0.role == was.role && $0.label == was.label && $0.target != nil }
            return !found.isEmpty || session.isCancelled
        }
        guard !session.isCancelled else { throw CUError("stopped") }
        if !gone { found = found.filter { if case .element(let x)? = $0.target { return same(x, old) }; return false } }
        guard was.only || !gone, found.count == 1, case .element(let new)? = found[0].target else { throw refuse(found.isEmpty ? "it is gone" : "more than one is called that") }
        guard let now = spot(new, in: mem.latest), isSame(was, now, presses: done) else { throw refuse("something around it has changed") }
        return .element(new)
    }

    private var setting = false  // a label is being looked up to be given a value

    private func resolveLabel(_ name: String) throws -> Target {
        if stale { followNewWindow() }
        if let snap = mem.latest, snap.windows.isEmpty || mem.window.map({ snap.windows.contains(ElementKey($0)) }) ?? true,
           // Plain text is seldom what is meant: look again first, something better may have come since.
           case .one(let hit) = Act.match(name, in: snap.entries, setting: setting), !["Text", "StaticText"].contains(hit.role), let t = hit.target {
            if case .element(let e) = t { if stillValid(e, snap) { return t } } else { return t }
        }
        // Not there yet: the previous step may still be opening it.
        let stop = min(deadline, CACurrentMediaTime() + (stale ? 2.5 : 0.6))
        repeat {
            waitQuiet(pid, atMost: 0.3)
            switch Act.match(name, in: read().entries, setting: setting) {
            case .one(let hit): return hit.target!
            case .many(let all):
                if let one = oneSpot(all) { return one }
                throw CUError("\"\(name)\" fits \(all.count) things, use the id of the one you mean: " + choices(all))
            case .none: break
            }
            napUntilChange(pid, since: mem.latest?.takenAt ?? 0, atMost: 0.05)
        } while CACurrentMediaTime() < stop
        // Drawn without an accessibility element, or scrolled out of view in a long table. Reading the picture takes a
        // quarter of a second, looking through a long table several, so the picture goes first.
        var hint = ""
        do {
            if case .one(let spot) = Act.match(name, in: try ocr(pid)), let t = spot.target {
                notes.append("\"\(name)\" found by reading the picture")
                return t
            }
        } catch { hint = " (\(error))" }
        if case .one(let hit) = Act.match(name, in: read(ReadOptions(search: name, first: true, budget: 7)).entries, setting: setting), let t = hit.target { return t }
        if hasMenu(pid, name) {
            throw CUError("\"\(name)\" is a menu of the app: use {menu:\"\(name) > ...\"} in one step; state with menu:\"\(name)\" lists what is in it")
        }
        let near = read().entries.filter { $0.id != nil && $0.isControl && !$0.label.isEmpty }.prefix(40).map { "\($0.id!) \($0.label.prefix(30))" }
        throw CUError("nothing labelled \"\(name)\" on screen. Controls here: " + near.joined(separator: ", ") + hint)
    }

    /// A link and the words in it, both of the same name: whichever is pressed, it is the same press.
    private func oneSpot(_ all: [Entry]) -> Target? {
        let places = all.map { e -> CGRect? in if case .element(let x)? = e.target { return frame(x) }; return nil }
        guard let big = places.compactMap({ $0 }).max(by: { $0.width * $0.height < $1.width * $1.height }), big.width > 0,
              places.allSatisfy({ $0.map { $0.width > 0 && big.insetBy(dx: -2, dy: -2).contains($0) } ?? false }),
              places.allSatisfy({ abs($0!.midX - big.midX) < 3 && abs($0!.midY - big.midY) < 3 || Set(all.map(\.role)).count > 1 }) else { return nil }
        return all[0].target
    }

    /// What several things of one name are next to, which is how a person tells them apart.
    private func choices(_ all: [Entry]) -> String {
        let entries = mem.latest?.entries ?? []
        return all.prefix(8).map { e in
            guard Set(all.map(\.label)).count == 1, let i = entries.firstIndex(where: { $0.id == e.id }) else { return e.line }
            let before = entries[..<i].last { $0.id != nil && !$0.label.isEmpty && $0.label != e.label }
            return e.line + (before.map { " (after \"\(clip($0.label, 40))\")" } ?? "")
        }.joined(separator: "; ") + (all.count > 8 ? " and \(all.count - 8) more" : "")
    }

    private func element(_ ref: Ref) throws -> AXUIElement {
        guard case .element(let e) = try resolve(ref) else { throw CUError("\(ref) is a spot on screen, not an element: click it instead") }
        return e
    }

    /// A clickable screen point for a target, scrolled into view first.
    private func point(_ target: Target) throws -> CGPoint {
        switch target {
        case .point(let p): return p
        case .element(let e):
            if actions(e).contains("AXScrollToVisible") { _ = perform(e, "AXScrollToVisible") }
            guard let f = frame(e), f.width > 0, f.height > 0 else { throw CUError("it is not on screen any more. A list, menu or calendar closes when an act ends: open it and choose in the same act") }
            return CGPoint(x: f.midX, y: f.midY)
        }
    }

    // MARK: Asking first

    // Every press goes past here right before it is made: a click each time it is repeated, and keys by what they would press
    // now. Where it cannot be known what a key presses, everything it could be counts.

    private var guarded: Bool { session.host?.stopBefore != nil }

    /// Stops before a press that the program behind this agent wants a yes for, by all that one control is called now.
    /// The answer can take minutes. In a list the same button may by then belong to another row: that needs a yes of its own.
    private func ask(_ labels: [String], of e: AXUIElement? = nil) throws {
        guard guarded, let host = session.host else { return }
        if host.ran == 0, let was = mem.heldRow, let l = labels.first(where: host.allow.contains), rowWords(e) != was {
            mem.heldRow = rowWords(e)
            throw NeedsYes(label: l)
        }
        guard let l = host.minds(labels) else { return }
        mem.heldRow = rowWords(e)
        throw NeedsYes(label: l)
    }

    private func rowWords(_ e: AXUIElement?) -> String? {
        guard let e else { return nil }
        guard let row = row(of: e) else { return cardWords(e) }
        var words: [String] = [], left = 80
        func add(_ n: AXUIElement, _ depth: Int) {
            guard left > 0 else { return }
            left -= 1
            if ["StaticText", "TextField", "Link"].contains(roleOf(n)) { words.append(nameOf(n)) }
            if depth > 0 { for child in attrList(n, kAXChildrenAttribute) { add(child, depth - 1) } }
        }
        add(row, 4)
        return words.joined(separator: "\n")
    }

    /// Many lists are plain blocks: a name, then the same button again. What stands between two of those belongs to the
    /// second. The first has no button before it, so it gets as many texts as the others have, and a clock above is left out.
    private func cardWords(_ e: AXUIElement) -> String? {
        let kept = mem.latest, fresh = session.host?.ran == 0 && mem.heldRow != nil
        let entries = (kept == nil || stale || fresh || kept!.narrowed ? read() : kept!).entries
        func isIt(_ x: Entry) -> Bool { if case .element(let y)? = x.target { return same(e, y) }; return false }
        guard let at = entries.firstIndex(where: isIt) else { return nil }
        let twins = entries.indices.filter { entries[$0].role == entries[at].role && entries[$0].label == entries[at].label }
        guard twins.count > 1 else { return nil }
        let texts = { (r: Range<Int>) in entries[r].filter { $0.id != nil && ["Text", "Heading", "Link"].contains($0.role) }.map(\.label) }
        if let last = twins.last(where: { $0 < at }) { return texts(last + 1..<at).joined(separator: "\n") }
        let each = zip(twins, twins.dropFirst()).map { texts($0 + 1..<$1).count }.min() ?? 0
        return texts(0..<at).suffix(each).joined(separator: "\n")
    }

    /// What is on screen, or nothing is pressed: a button that was not read cannot be asked about.
    private func seen() throws -> [Entry] {
        let snap = read()
        guard !snap.unanswered else { throw CUError("the app answers too slowly to tell what this would press; nothing was pressed. Wait and try again") }
        return snap.entries
    }

    /// The press before this one may just be renaming the button.
    private func calm() {
        session.host?.nextPress()
        syncEvents()
        waitQuiet(pid, atMost: 0.3)
    }

    /// All the names a control goes by, with the words inside it if it has none itself.
    private func names(_ e: AXUIElement) -> [String] {
        var all = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute].compactMap { attrString(e, $0) }
        if let t = attrElement(e, kAXTitleUIElementAttribute) { all.append(nameOf(t)) }
        if roleOf(e) == "StaticText" { all.append(attrString(e, kAXValueAttribute) ?? "") }
        if all.allSatisfy(\.isEmpty) {
            func words(_ n: AXUIElement, _ depth: Int) -> [String] { attrList(n, kAXChildrenAttribute).prefix(8).flatMap { [nameOf($0)] + (depth > 0 ? words($0, depth - 1) : []) } }
            all += words(e, 2)
            if let seen = mem.latest?.entries.first(where: { if case .element(let x)? = $0.target { return same(x, e) }; return false }) { all.append(seen.label) }
        }
        // Delete > All Messages: a command goes by the name of the menu inside a menu too.
        var node = roleOf(e) == "MenuItem" ? attrElement(e, kAXParentAttribute) : nil
        for _ in 0..<8 { guard let n = node, ["Menu", "MenuItem"].contains(roleOf(n)) else { break }; if roleOf(n) == "MenuItem" { all.append(nameOf(n)) }; node = attrElement(n, kAXParentAttribute) }
        return all.filter { !$0.isEmpty }
    }

    /// The button that takes a press on `e`: itself, or what it lies in.
    private func pressed(_ e: AXUIElement) -> AXUIElement? {
        var node: AXUIElement? = e
        for _ in 0..<5 {
            guard let n = node, !["Window", "Sheet", "WebArea", "Application", "Row", "Table", "Outline"].contains(roleOf(n)) else { return nil }
            if presses.contains(roleOf(n)) { return n }
            node = attrElement(n, kAXParentAttribute)
        }
        return nil
    }

    private func top(at p: CGPoint) -> AXUIElement? {
        var hit: AXUIElement?
        AXUIElementCopyElementAtPosition(appElement(pid), Float(p.x), Float(p.y), &hit)
        return hit
    }

    private func at(_ p: CGPoint) throws -> [AXUIElement] {
        let hit = top(at: p)
        // An app does not say what is at a spot while Stage Manager has it parked: go by where its buttons are.
        return try [hit].compactMap { $0 } + seen().compactMap { b in
            guard presses.contains(b.role), case .element(let e)? = b.target, frame(e)?.contains(p) == true else { return nil }
            return e
        }
    }

    private func askBeforePressing(_ t: Target, _ ref: Ref, dropping: Bool = false) throws {
        guard guarded else { return }
        calm()
        switch t {
        case .point(let p):
            if case .name(let said) = ref { try ask([mem.targets[said]?.label ?? said]) }  // words read from the picture
            for e in try at(p) { try askAbout(e) }
        case .element(let e):
            if dropping { try ask(names(e)) }
            try askAbout(e)
            // What cannot be pressed by itself gets a click, which goes to whatever lies over it.
            if !textRoles.contains(roleOf(e)), !actions(e).contains(kAXPressAction), let p = try? point(t), let over = top(at: p), !same(over, e), same(attrElement(over, kAXWindowAttribute), attrElement(e, kAXWindowAttribute)) { try askAbout(over) }
        }
    }

    /// A row, a file or a field is only chosen by a press; anything else may do something.
    private func askAbout(_ e: AXUIElement) throws {
        let role = roleOf(e)
        if let b = pressed(e) { return try ask(names(b) + (same(b, e) ? [] : names(e)), of: b) }
        // A choice in a list of commands on a page: pressing it does it. In an app's own list it only becomes the chosen one.
        if ["Row", "Cell", "ListItem"].contains(role), isWeb(e), actions(e).contains(kAXPressAction) { try ask(names(e)) }
        if textRoles.contains(role) || attrString(e, kAXFilenameAttribute) != nil { return }
        if !["Row", "Cell", "Window", "Sheet", "WebArea", "Application", "ScrollArea", "Table", "Outline", "List", "Browser", "SplitGroup", "TabGroup"].contains(role) { try ask(names(e)) }
    }

    private func askAboutAll(_ roles: Set<String>, in entries: [Entry]) throws {
        for b in entries where roles.contains(b.role) { if case .element(let e)? = b.target { try ask([b.label] + names(e)) } else { try ask([b.label]) } }
    }

    /// `naming`: Return only ends the editing of a name in a list.
    private func askBeforeKey(_ combo: String, naming: Bool = false) throws {
        guard guarded else { return }
        calm()
        let (flags, key) = parseCombo(combo)
        let isReturn = ["return", "enter"].contains(key), commands = !flags.isDisjoint(with: [.maskCommand, .maskControl])
        for item in menuItems(for: combo, pid) { try ask(names(item)) }
        let focused = focusedElement(pid), role = focused.map(roleOf) ?? ""
        let windows = [mem.window, attrElement(appElement(pid), kAXFocusedWindowAttribute)].compactMap { $0 }
        let all = windows + windows.flatMap { attrList($0, kAXChildrenAttribute).filter { roleOf($0) == "Sheet" } }
        let dialog = all.contains { roleOf($0) == "Sheet" || attrBool($0, kAXModalAttribute) || attrString($0, kAXSubroleAttribute) == "AXDialog" }
        if ["escape", "esc"].contains(key) { for w in all { if let b = attrElement(w, kAXCancelButtonAttribute) { try ask(names(b)) } } }
        guard isReturn || key == "space" || commands && dialog else { return }

        let entries = try seen()
        // An open menu or drop-down takes the key first, for the item that is lit up in it.
        let items = entries.filter { $0.role == "MenuItem" }
        if !items.isEmpty, isReturn || key == "space" {
            let lit = items.filter(\.selected), web = items.contains { if case .element(let e)? = $0.target { return isWeb(e) }; return false }
            try askAboutAll(["MenuItem"], in: lit.isEmpty || web ? items : lit)
        }
        // Space, and Return on a web page, press what has the keys.
        if let focused, !textRoles.contains(role) { try askAbout(focused) } else if focused == nil, key == "space" { try askAboutAll(presses, in: entries) }
        // While a page's list of commands is searched, the keys stay in the text and Return does what is lit up in the list.
        if let focused, isReturn || !textRoles.contains(role), isWeb(focused) {
            for x in entries where x.selected && !["Tab", "RadioButton"].contains(x.role) && !textRoles.contains(x.role) { if case .element(let e)? = x.target, isWeb(e) { try ask([x.label] + names(e)) } }
        }
        if key == "space" { return }
        // A button can have a shortcut of its own, and does not say so.
        if commands { return try askAboutAll(presses, in: entries) }
        let lit = all.compactMap { attrElement($0, kAXDefaultButtonAttribute) }
        for b in lit { try ask(names(b)) }
        guard lit.isEmpty, role != "TextArea", dialog || !inGoogleCells(focused) && !inGoogleText(focused) else { return }  // a new, empty document has a "Submit" for Gemini on it
        // Many dialogs do not say which button Return presses, and a form on a page sends itself off.
        // Return in a browser's own address bar only goes there. A page cannot set this identifier on its own fields.
        // Chrome's has no identifier, but lies outside the page; "Remove suggestion" in its list is not what Return presses.
        let address = focused.map { attrString($0, kAXIdentifierAttribute) == "WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" || isChromium(pid) && !isWeb($0) && names($0).contains { $0.hasPrefix("Address and search bar") } } ?? false
        let search = address || role == "SearchField" || focused.flatMap { attrString($0, kAXSubroleAttribute) } == "AXSearchField"
        if dialog || !naming && !search && !["Outline", "Table", "List", "Row", "Cell", "Browser", "Image"].contains(role) {
            // The browser's own Forward is not what Return in a page presses.
            let inPage = !dialog && focused.map(isWeb) == true
            try askAboutAll(["Button"], in: !inPage ? entries : entries.filter {
                guard $0.label == "Forward", case .element(let e)? = $0.target else { return true }
                return !isBrowsersForward(e)
            })
        }
    }

    /// In a bar that holds the buttons of a browser and nothing else, or in a browser itself, and called nothing else.
    private func isBrowsersForward(_ e: AXUIElement) -> Bool {
        let own = names(e).filter { !$0.isEmpty }
        guard !isWeb(e), own.allSatisfy({ $0 == "Forward" || session.host?.stops($0) != true }), let bar = attrElement(e, kAXParentAttribute) else { return false }
        let beside = Set(attrList(bar, kAXChildrenAttribute).filter { roleOf($0) == "Button" }.map(nameOf))
        guard beside.contains("Back"), !beside.isDisjoint(with: ["Reload", "Reload page", "Reload this page"]) else { return false }
        return beside.isSubset(of: ["Back", "Forward", "Reload", "Reload page", "Reload this page", "Stop", "Home"])
            || NSRunningApplication(processIdentifier: pid)?.bundleURL.map { NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!).contains($0) } == true
    }

    /// Type text in which a line end, a tab or a space could press something: those one at a time, each looked at first.
    private func typeGuarded(_ s: String) throws {
        let keys = focus.reaches(pid)
        guard guarded else { return typeText(s, pid, keys: keys) }
        func inText() -> String? { focusedElement(pid).map(roleOf).flatMap { textRoles.contains($0) ? $0 : nil } }
        var place = inText(), run = "", asked = false
        // In a page that draws its own text (Google Docs) no field has the caret, and every space could press something.
        // What it would press was looked at once; it is looked at again when the keys go somewhere else.
        func holder() -> (AXUIElement?, [String]) {
            let e = focusedElement(pid) ?? attrElement(appElement(pid), kAXFocusedWindowAttribute)
            return (e, e.map(names) ?? [])
        }
        var cleared: (AXUIElement?, [String])?
        for ch in s {
            guard let key = keyOf(ch), !(key == "space" && place != nil), !(place == "TextArea" && (key == "return" && asked || key == "tab" && !isChromium(pid))) else { run.append(ch); continue }
            if place == "TextArea", key == "return" { try askBeforeKey(key); asked = true; run.append(ch); continue }
            if !run.isEmpty { typeText(run, pid, keys: keys); run = "" }
            if key == "space", let was = cleared, let e = was.0 {
                let now = holder()
                if same(e, now.0), was.1 == now.1 { typeKeys(String(ch), pid); continue }
            }
            try askBeforeKey(key)
            let at = holder()
            typeKeys(String(ch), pid)
            calm()
            cleared = key == "space" && inGoogleText(at.0) ? at : nil
            place = inText(); asked = false
        }
        if !run.isEmpty { typeText(run, pid, keys: keys) }
    }
    /// The same for a field that is typed over because it cannot be written to.
    private func typeOver(_ s: String) throws { if guarded, s.contains(where: { $0.isNewline || $0 == "\t" }) { try typeGuarded(s) } else { typeKeys(s, pid) } }

    // MARK: Doing things

    func run(_ step: Step) throws {
        guard CACurrentMediaTime() < deadline else { throw CUError("out of time (\(Int(actBudget)) s per act)") }
        guard !session.isCancelled else { throw CUError("stopped") }
        if session.host?.front == true, !hasQuit(app), !isFront(pid) { throw CUError("the app is not in front any more") }  // Flick
        if hasQuit(app), !step.worksWithoutApp { throw CUError("\(app.localizedName ?? "the app") has quit") }
        // {click:"File > Export…"} is a menu command, unless something on screen is called that.
        if case .click(.name(let name), false, 1, _, let mods) = step, mods.isEmpty, name.contains(">"), mem.targets[name] == nil,
           hasMenu(pid, String(name.split(separator: ">").first ?? "")), case .none = Act.match(name, in: current().entries) { return try run(.menu(name)) }
        // However it is asked to quit, it is waited for in the same way.
        if case .key(let k, 1) = step, k.lowercased() == "cmd+q" { return try run(.quit) }
        if case .menu(let path) = step, path.split(separator: ">").last.map({ $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("quit ") }) == true { return try run(.quit) }
        if !step.isWait { stepped = CACurrentMediaTime(); afterClick = false }
        if step.isWait { leave() } else { try enter(key: step.needsKeyWindow) }
        var onText = false  // aimed at a text, which opens nothing
        session.host?.clicksDone = 0
        var mayHaveActed = !step.isWait
        defer { syncEvents(); if step.changesUI { stale = true }; if mayHaveActed { acted = true }; if !onText && !step.staysInWindow { mayOpen = true } }
        let opened = opener
        opener = nil
        switch step {
        case .key(let k, _): commanded = parseCombo(k).flags.contains(.maskCommand) && !["cmd+c", "cmd+s", "cmd+a"].contains(k.lowercased())
        case .menu: commanded = true
        case .wait: break
        default: commanded = false
        }
        if case .click = step {} else if !step.isWait { mem.list = nil }
        if let opened, case .set(let ref, _) = step, case .name(let name) = ref {
            // A new folder's name box is about to take the keys meant for this item, which may not even be listed yet.
            var known = mem.targets[name]
            if known == nil, case .one(let e) = Act.match(name, in: current().entries, setting: true) { known = e }
            if known.map({ ["Row", "Image", "TextField", "RadioButton", "Text"].contains($0.role) }) ?? true { awaitField(opened, quietly: true) }
        }
        if step.mayOnlyShowInPixels && lookBefore == nil { lookBefore = thumbnail(pid) }
        switch step {
        case .click(let ref, let right, let count, let times, let mods):
            afterClick = !right
            if !right, count == 1, mods.isEmpty, let list = mem.list, let option = option(ref, of: list.options) { calm(); try ask([option]); mem.list = nil; return try pick(option, from: list.of) }
            var t = try resolve(ref)
            if case .element(let e) = t { workIn(e); onText = !right && count == 1 && textRoles.contains(roleOf(e)) && attrString(e, kAXFilenameAttribute) == nil }
            let host = session.host
            let resume = host?.ran == 0 ? host?.resumeClicks ?? 0 : 0
            guard (0..<(times * count)).contains(resume) else { throw CUError("invalid click continuation") }
            let first = resume / count
            // The same button named again in a later step is another press of it.
            var id: String?
            if case .name(let n) = ref, again.contains(n) { id = n }
            if let id, let was = pressedBefore[id] { t = try follow(was, t, done: timesPressed[id] ?? 1) }
            var was: Spot?
            if times > 1 || id != nil, case .element(let e) = t { was = id.flatMap { pressedBefore[$0] } ?? spot(e, in: mem.latest) }
            let before = id.flatMap { timesPressed[$0] } ?? 0
            if let id { pressedBefore[id] = was; timesPressed[id] = before + times }
            for i in first..<times {
                if i > first {
                    syncEvents()
                    guard !session.isCancelled else { throw CUError("stopped") }
                    if let was { t = try follow(was, t, done: before + i) }
                }
                guard guarded, !right else { try click(t, right: right, count: count, mods: mods); continue }  // a right click only opens a menu
                // A held first press has no late effect to wait for. Earlier steps
                // and earlier presses in this step still get their settling time.
                let start = i == first ? resume % count : 0
                host?.clicksDone = i * count + start
                mayHaveActed = i > first
                try askBeforePressing(t, ref)
                mayHaveActed = true
                var button: AXUIElement?
                switch t { case .element(let e): button = pressed(e); case .point(let p): if count > 1 { button = try at(p).lazy.compactMap(pressed).first } }
                // A double click on a button is two presses, and the first can change what the second one does.
                guard count > 1, let button else {
                    guard start == 0 else { throw CUError("the button changed during approval") }
                    try click(t, right: false, count: count, mods: mods)
                    continue
                }
                for n in start..<count {
                    if n > start {
                        host?.clicksDone = i * count + n
                        try askBeforePressing(t, ref)
                        if frame(button) == nil { break }
                    }
                    try click(t, right: false, count: 1, mods: mods)
                }
            }
            if !right, case .element(let e) = t, roleOf(e) == "PopUpButton", isWeb(e) {
                var names: [String] = []
                let beside = WebPopup(e)
                // One that was still open is closed by a click: open it again.
                func open() -> Bool {
                    guard let menu = beside?.menus.first else { names = webOptions(e).map(nameOf); return names.contains { !$0.isEmpty } }
                    // Two of one name can only be told apart by pressing the item itself.
                    let all = attrList(menu, kAXChildrenAttribute).filter { roleOf($0) == "MenuItem" }.map(nameOf)
                    names = all.filter { name in all.filter { $0 == name }.count == 1 }
                    return all.contains { !$0.isEmpty }
                }
                if !settledFor(0.5, open) || settledFor(0.12, { !open() }) { try click(t, right: false, count: 1, mods: []); _ = settledFor(0.5, open) }
                if open() { mem.list = (e, names) }
            }
        case .hover(let ref): hoverAt(try point(try resolve(ref)), pid)
        case .drag(let a, let b, let mods):
            let start = try resolve(a), end = try resolve(b), from = try point(start), to = try point(end)
            // Pressed and let go on the same button is a click, and what is dropped on something is given to it.
            try askBeforePressing(start, a); try askBeforePressing(end, b, dropping: true)
            var inText = false, thing: (e: AXUIElement, was: CGRect?, value: String)?
            if case .element(let e) = start {
                inText = textRoles.contains(roleOf(e))
                // Something with a name of its own has to move or change; in a drawing the picture tells.
                if !inText, ["StaticText", "Link", "Heading", "ListItem", "Row", "Cell", "Button"].contains(roleOf(e)) { thing = (e, frame(e), text(attr(e, kAXValueAttribute))) }
            }
            let order = { self.read().entries.map { $0.role + $0.label } }, before = order()
            let picture = thumbnail(pid), place = windowInfo(pid)?.bounds, began = CACurrentMediaTime()
            let words = { attrString(focusedElement(self.pid) ?? appElement(self.pid), kAXSelectedTextAttribute) ?? "" }, chosen = words()
            let moved = { (t: (e: AXUIElement, was: CGRect?, value: String)) in frame(t.e) != t.was || text(attr(t.e, kAXValueAttribute)) != t.value || order() != before || windowInfo(self.pid)?.bounds != place }
            if session.asked {
                try dragPointer(from, to, pid, flags: mods)
                if let thing, !settledFor(0.7, { moved(thing) }) { try dragPointer(from, to, pid, flags: mods) }  // nothing moved, so again is safe
            } else { dragMouse(from, to, pid, flags: mods) }
            syncEvents()
            // Models report a drag as done whatever they are shown, so one that moved nothing is a failure.
            let selected = !inText && words() != chosen && !words().isEmpty && !settledFor(0.4) { order() != before }
            let stayed = thing.map { t in !settledFor(0.6) { moved(t) } } ?? false
            // Without a picture (Stage Manager has it parked) only what has a name can be judged.
            if selected || stayed || picture != nil && !settledFor(0.6, { lastChange(pid) > began || windowInfo(pid)?.bounds != place || thumbnail(pid).map { looksDifferent(picture!, $0) } ?? true }) {
                throw CUError((selected ? "it selected text and moved nothing." : "nothing moved.") + (session.asked ? "" : " A card on a web page or a file is carried by the system, which follows the real pointer only: send the drag again with foreground:true (it borrows the pointer for a second)"))
            }
        case .set(let ref, let value):
            // The name box that the step before opened, still holding the name it was given.
            if opened != nil, case .name(let name) = ref, let box = focusedElement(pid), textRoles.contains(roleOf(box)), attrString(box, kAXValueAttribute) == name {
                return try finishName(box, "\(value)")
            }
            setting = true
            defer { setting = false }
            let e = try element(ref)
            workIn(e)
            onText = textRoles.contains(roleOf(e)) && attrString(e, kAXFilenameAttribute) == nil
            try set(e, value)
        case .type(let s, let into):
            if let into {
                let t = try resolve(into), was = focusedElement(pid)
                try askBeforePressing(t, into)
                if case .element(let e) = t { workIn(e) }
                try click(t, right: false, count: 1, mods: [])
                syncEvents()
                try confirmMoved(to: t, from: was)
            }
            try confirmCaret()
            if into == nil, let opened { awaitField(opened) }
            takeWholeName(s)
            try typeGuarded(s)
        case .key(let combo, let times):
            try confirmCaret()
            noteOpener(combo)
            var greyed: [String: String] = [:]
            for _ in 0..<times { for part in combo.count > 1 ? combo.split(separator: " ").map(String.init) : [combo] { try askBeforeKey(part); if let item = try pressKey(part, pid, keys: focus.reaches(pid)) { let sent = CACurrentMediaTime(); if !settledFor(1, { lastChange(pid) > sent }) { greyed[part] = item } } } }
            for (key, item) in greyed { notes.append("\(key) is \"\(item)\" in the menu, which is greyed out, and nothing changed: it most likely did nothing") }
        case .replace(let ref, let find, let with, let all):
            let e = try holder(of: find, ref)
            workIn(e)
            try replaceText(e, find: find, with: with, all: all)
        case .select(let ref, let find): try select(ref, find)
        case .menu(let path):
            try confirmCaret()
            opener = (path, focusedElement(pid), true)
            let press = { try pressMenuItem({ let item = try resolveMenu(self.pid, path); try self.ask(self.names(item)); return item }) }
            // Some apps only offer it while they are in front.
            guard try press() || mayShow && inFront(app, within: 0.5, { focus.release(); let shown = CACurrentMediaTime(); Thread.sleep(forTimeInterval: 0.05); return sinceInput() < CACurrentMediaTime() - shown ? false : try press() }) else { throw CUError("that menu item is disabled now") }
        case .scroll(let ref, let move): try scroll(ref, move)
        case .scrollTo(let ref):
            let e = try element(ref)
            if !perform(e, "AXScrollToVisible") { throw CUError("this element cannot scroll into view by itself: use scroll") }
        case .waitFor(let text, let gone, let timeout): try waitFor(text, gone: gone, timeout: timeout, new: acted)
        case .expect(let ref, let value, let gone, let timeout): try expect(ref, value, gone: gone, timeout: timeout)
        case .wait(let s):
            // A few seconds after a click mean "until it has reacted": over once it has, and has come to rest.
            let began = CACurrentMediaTime(), stop = min(began + s, deadline)
            while CACurrentMediaTime() < stop, !session.isCancelled {
                Thread.sleep(forTimeInterval: min(0.05, max(0.001, stop - CACurrentMediaTime())))
                let now = CACurrentMediaTime()
                if acted, s <= 5, now - began > 0.4, lastChange(pid) > stepped, now - lastChange(pid) > 0.5 { break }
            }
        case .window(let title):
            let w = try window(titled: title, pid)
            focus.release()
            mem.window = w  // this agent's window from now on; nothing on screen has to move
        case .app(let name):
            leave()
            app = try launch(name, nil)
            known = nil
        case .move(let p): _ = setAttr(try frontWindow(), kAXPositionAttribute, withUnsafePointer(to: p) { AXValueCreate(.cgPoint, $0)! })
        case .size(let z): _ = setAttr(try frontWindow(), kAXSizeAttribute, withUnsafePointer(to: z) { AXValueCreate(.cgSize, $0)! })
        case .focus:
            focus.release()
            guard bringToFront(app) else { throw CUError("macOS did not bring it to the front") }
        case .quit:
            let item = try quitItem(pid)
            try ask(names(item))
            guard perform(item, kAXPressAction) else { throw CUError("Quit did not press") }
            // An app on its way out answers nothing, and reading it would take seconds. One with unsaved work stays and asks.
            let stop = CACurrentMediaTime() + 4, began = CACurrentMediaTime()
            while CACurrentMediaTime() < stop, !hasQuit(app), !session.isCancelled {
                Thread.sleep(forTimeInterval: 0.02)
                if CACurrentMediaTime() - began > 0.8, windowList(appElement(pid)).contains(where: { attrList($0, kAXChildrenAttribute).contains { roleOf($0) == "Sheet" } || attrString($0, kAXSubroleAttribute) == "AXDialog" }) { break }
            }
            if !hasQuit(app) { notes.append("it has not quit: it may be asking something") }
        }
    }


    /// The app may come forward for a moment: the user is only waiting, and did not ask for this to stay behind.
    private var mayShow: Bool { !isFront(pid) && !behind && isWaiting(since: asked) && !watching() }

    /// An element of another document window was named: that window is where this agent works now, and where keys go.
    private func workIn(_ e: AXUIElement) {
        guard let w = topWindow(attrElement(e, kAXWindowAttribute)), !same(w, mem.window), attrString(w, kAXSubroleAttribute) == "AXStandardWindow" else { return }
        mem.window = w
        if focus.reaches(pid) { focus.release(); focus.take(pid, w); focusedBefore = topWindow(attrElement(appElement(pid), kAXFocusedWindowAttribute)) }
    }

    private func frontWindow() throws -> AXUIElement {
        guard let w = mem.window ?? attrElement(appElement(pid), kAXFocusedWindowAttribute) ?? windowList(appElement(pid)).first else { throw CUError("no window") }
        return w
    }

    /// Put the caret in a text field. Pressing one does not do that, so without this the next text lands in
    /// whichever field had the caret before.
    private func focusField(_ e: AXUIElement) throws {
        if same(focusedElement(pid), e) { return }
        _ = setAttr(e, kAXFocusedAttribute, kCFBooleanTrue)
        if holdsFocus(e) { return }
        let was = focusedElement(pid)
        // Google Docs takes its typing in a field one pixel high above the page it draws: the page is what to click.
        // Only there: the middle of any other page could be a button.
        if let f = frame(e), f.height < 4, roleOf(e) == "TextArea", isWeb(e), let page = googlePage(e) {
            if inGoogleText(was) { return }
            let middle = CGPoint(x: page.midX, y: page.midY)
            var under: AXUIElement?
            if AXUIElementCopyElementAtPosition(appElement(pid), Float(middle.x), Float(middle.y), &under) == .success, let under { try askAbout(under) }
            clickAt(middle, pid)
            if settledFor(0.6, { inGoogleText(focusedElement(pid)) }) { return }
            throw CUError("the page did not take the caret; nothing was typed. Click a spot in the text with [x,y] from a screenshot")
        }
        clickAt(try point(.element(e)), pid)
        syncEvents()
        if holdsFocus(e) { return }
        try confirmMoved(to: .element(e), from: was)
        notes.append("could not confirm the caret moved to this field: check the text below")
    }

    /// The caret is still in another field than the one that was clicked: what is typed next would go there.
    private func confirmMoved(to t: Target, from was: AXUIElement?) throws {
        func stuck() -> Bool {
            guard let f = focusedElement(pid), textRoles.contains(roleOf(f)), same(f, was), let there = frame(f) else { return false }
            switch t {
            case .point(let p): return !there.contains(p)
            case .element(let e):
                if same(e, f) { return false }
                guard let place = frame(e) else { return true }
                return !place.contains(CGPoint(x: there.midX, y: there.midY)) && !there.contains(CGPoint(x: place.midX, y: place.midY))
            }
        }
        if stuck(), !settledFor(0.4, { !stuck() }) { throw CUError("this did not take the caret, which is still in \"\(clip(focusedElement(pid).map(nameOf) ?? "", 40))\"; nothing was typed") }
    }

    /// File names in lists are "text fields" too, but clicking one means selecting the item.
    private func isEditable(_ e: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(e, kAXValueAttribute as CFString, &settable) == .success && settable.boolValue
    }

    /// Where the page around this element is, if it is one of Google's editors.
    private func googlePage(_ e: AXUIElement) -> CGRect? {
        var node: AXUIElement? = e, page: AXUIElement?
        for _ in 0..<60 { guard let n = node, roleOf(n) != "Window" else { break }; if roleOf(n) == "WebArea" { page = n }; node = attrElement(n, kAXParentAttribute) }
        return page.flatMap { (attr($0, "AXURL") as? URL)?.host == "docs.google.com" ? frame($0) : nil }
    }
    /// The caret is in the text of a Google document, where a space is only a space.
    private func inGoogleText(_ e: AXUIElement?) -> Bool {
        guard let e, (attrString(e, "AXDOMIdentifier") ?? "").hasPrefix("docs-texteventtarget") else { return false }
        return googlePage(e) != nil
    }

    /// The keys are in the cells of a Google spreadsheet, where Return only goes down one. Comments, sharing and Gemini
    /// beside them have fields of their own.
    private func inGoogleCells(_ e: AXUIElement?) -> Bool {
        guard let e, googlePage(e) != nil else { return false }
        if (attrString(e, "AXDOMIdentifier") ?? "").hasPrefix("waffle-rich-text-editor") { return true }
        return roleOf(e) == "WebArea" && (attr(e, "AXURL") as? URL)?.path.hasPrefix("/spreadsheets/") == true
    }

    private func holdsFocus(_ e: AXUIElement) -> Bool {
        for _ in 0..<8 {
            if attrBool(e, kAXFocusedAttribute) || same(focusedElement(pid), e) { return true }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return false
    }

    private func click(_ target: Target, right: Bool, count: Int, mods: CGEventFlags) throws {
        guard case .element(let e) = target else { if right { try beforeMenu() }; return clickAt(try point(target), pid, right: right, count: count, flags: mods) }
        if right {
            try beforeMenu()
            if mods.isEmpty, actions(e).contains(kAXShowMenuAction), perform(e, kAXShowMenuAction) { return }
            return clickAt(try point(target), pid, right: true, flags: mods)
        }
        if count > 1 {
            // Opening is what a double click on a file or row means; do it directly where the app offers it.
            // A folder that opens in its own window is gone before it can say that it opened.
            if mods.isEmpty, actions(e).contains("AXOpen"), perform(e, "AXOpen") || frame(e) == nil { return }
            return clickAt(try point(target), pid, count: count, flags: mods)
        }
        if !mods.isEmpty { if mods == .maskShift || mods == .maskCommand, chooseToo(e, upTo: mods == .maskShift) { return }; return clickAt(try point(target), pid, flags: mods) }
        // Save, Next, OK... often enable a moment after the field before them is filled in.
        let enabled = { (attr(e, kAXEnabledAttribute) as? Bool) != false }
        let waited = !enabled()
        if waited, !settledFor(0.4, enabled) {
            // A system Save or Open panel can keep its buttons greyed out for as long as its app is behind another one.
            guard inSheet(e), keyTarget(pid).pid != pid else { throw CUError("it is disabled (greyed out)") }
            if chooseAgain(), settledFor(0.6, enabled) { try askAbout(e); if perform(e, kAXPressAction) { return } }
            focus.release()
            // Not with the app in hand: the agent that has the front may be waiting for this very app.
            if !frontTurn.take(session, within: 0) {
                leave()
                guard frontTurn.take(session, within: 20) else { throw CUError("another agent is using the foreground; try again") }
                do { try enter(key: false) } catch { frontTurn.give(session); throw error }
            }
            defer { frontTurn.give(session) }
            let took = CACurrentMediaTime(), name = nameOf(e)
            try inFront(app) {
                guard settledFor(1, enabled) else { throw CUError("it is disabled (greyed out)") }
                try askAbout(e)
                _ = perform(e, kAXPressAction)
                _ = settledFor(0.5) { attr(e, kAXRoleAttribute) == nil }
            }
            notes.append("this system panel only accepts \"\(name)\" in front, so the app was in front for \(String(format: "%.1f", CACurrentMediaTime() - took)) s")
            return
        }
        if waited { try askAbout(e) }  // Working… can have become Send
        if selectFile(e) { return }
        if roleOf(e) == "Incrementor", isWeb(e) { return try focusField(e) }  // a part of a date: it takes keys, and has nothing to press
        if textRoles.contains(roleOf(e)), isEditable(e) { return try focusField(e) }
        if roleOf(e) == "Row", setAttr(e, kAXSelectedAttribute, kCFBooleanTrue) { return }
        menuPressed = roleOf(e) == "MenuItem"
        if ["PopUpButton", "MenuButton"].contains(roleOf(e)) { try beforeMenu() }
        if perform(e, kAXPressAction) || selectRow(e) { return }
        clickAt(try point(target), pid)
    }

    /// A file in Finder's icon or column view is chosen through the list around it, with nothing pressed: Finder does
    /// not take every click in the background. Not a name that is open for editing.
    private func selectFile(_ e: AXUIElement) -> Bool {
        guard ["Image", "TextField"].contains(roleOf(e)), attrString(e, kAXFilenameAttribute) != nil, !same(focusedElement(pid), e), let item = attrElement(e, kAXParentAttribute) else { return false }
        var list: AXUIElement? = item
        for _ in 0..<4 {
            list = list.flatMap { attrElement($0, kAXParentAttribute) }
            guard let l = list else { return false }
            guard canSet(l, kAXSelectedChildrenAttribute) else { continue }
            _ = setAttr(l, kAXFocusedAttribute, kCFBooleanTrue)
            // It can answer with an error and do it all the same, so ask the list. Not the file: that can say it is not chosen when it is.
            _ = setAttr(l, kAXSelectedChildrenAttribute, [item] as CFArray)
            return settledFor(0.4) { let now = attrList(l, kAXSelectedChildrenAttribute); return now.count == 1 && same(now[0], item) }
        }
        return false
    }

    /// A click with cmd or shift held adds a row or file to what is chosen, or takes in everything up to it. Said to the
    /// list itself, because an app can still be busy with one such click when the next arrives.
    private func chooseToo(_ e: AXUIElement, upTo: Bool) -> Bool {
        guard ["Row", "Cell", "StaticText", "TextField", "Image", "Group"].contains(roleOf(e)), !isWeb(e), !same(focusedElement(pid), e) else { return false }
        var item = e
        for _ in 0..<6 {
            guard let list = attrElement(item, kAXParentAttribute) else { return false }
            for (chosen, all) in [(kAXSelectedRowsAttribute, kAXRowsAttribute), (kAXSelectedChildrenAttribute, kAXChildrenAttribute)] where canSet(list, chosen) {
                let items = attrList(list, all), now = attrList(list, chosen)
                let place = Dictionary(items.enumerated().map { (ElementKey($0.element), $0.offset) }, uniquingKeysWith: { a, _ in a })
                let places = now.compactMap { place[ElementKey($0)] }
                guard let at = place[ElementKey(item)], places.count == now.count else { continue }
                var want = Set(places)
                if !upTo { if want.remove(at) == nil { want.insert(at) } }
                else if let first = places.min(), let last = places.max() { want = Set(at >= first ? first...at : at...last) }
                else { want = [at] }
                _ = setAttr(list, chosen, want.sorted().map { items[$0] } as CFArray)
                if settledFor(0.4, { Set(attrList(list, chosen).compactMap { place[ElementKey($0)] }) == want }) { return true }
                // Back to how it was, or the click that follows could undo what did get chosen.
                _ = setAttr(list, chosen, now as CFArray)
                return false
            }
            item = list
        }
        return false
    }

    /// A list/table/outline row (or something inside one) is selected the accessibility way, which works
    /// in the background; a click is only the fallback.
    private func selectRow(_ element: AXUIElement) -> Bool {
        var node: AXUIElement? = element
        for _ in 0..<4 {
            guard let n = node else { return false }
            if roleOf(n) == "Row" { return setAttr(n, kAXSelectedAttribute, kCFBooleanTrue) }
            node = attrElement(n, kAXParentAttribute)
        }
        return false
    }

    // MARK: Typing into something that is only just opening

    /// A shortcut can open a field (a new folder's name, a search bar), and Return on a list item opens its name.
    private func noteOpener(_ combo: String) {
        let (flags, key) = parseCombo(combo), at = focusedElement(pid)
        if !flags.isDisjoint(with: [.maskCommand, .maskControl]) { opener = (combo, at, true) }
        else if ["return", "enter", "f2"].contains(key), at.map({ ["Outline", "Table", "List", "Row", "Cell", "Browser", "Group"].contains(roleOf($0)) }) ?? false { opener = (combo, at, false) }
    }

    private static let styling = Set((0...6).flatMap { ["cmd+alt+\($0)", "alt+cmd+\($0)"] } + ["cmd+b", "cmd+i", "cmd+u", "cmd+shift+7", "cmd+shift+8", "cmd+shift+e", "cmd+shift+r", "cmd+shift+j", "cmd+down", "cmd+up", "cmd+right", "cmd+left"])

    /// Text typed before that field is there goes nowhere, or loses its first letters. So give it a moment; where
    /// the caret was in a text already, the shortcut most likely acted on that text and there is nothing to wait for.
    private func awaitField(_ o: (step: String, focus: AXUIElement?, sure: Bool), quietly: Bool = false) {
        syncEvents()
        let inText = { (e: AXUIElement?) in e.map { textRoles.contains(roleOf($0)) } ?? false }
        if inText(o.focus) { waitQuiet(pid, atMost: 0.25); return }
        // A page that draws its own text, as Google Docs does, never shows a caret. Styling there opens no field.
        if Act.styling.contains(o.step.lowercased().replacingOccurrences(of: "option", with: "alt").replacingOccurrences(of: "opt+", with: "alt+")), let page = o.focus, isWeb(page) { waitQuiet(pid, atMost: 0.15); return }
        guard settledFor(o.sure ? 1.2 : 0.6, { inText(focusedElement(pid)) }), let field = focusedElement(pid) else {
            if o.sure && !quietly { notes.append("after \(o.step) no text field had the caret, so what was typed may not have landed: check below") }
            return
        }
        // A name opens with its text selected, a moment after the field itself.
        if !(attrString(field, kAXValueAttribute) ?? "").isEmpty { _ = settledFor(0.2) { !(attrString(field, kAXSelectedTextAttribute) ?? "").isEmpty } }
    }

    /// A file's name opens with only the part before ".txt" selected. Typing "new.txt" there would give "new.txt.txt".
    private func takeWholeName(_ typed: String) {
        guard let f = focusedElement(pid), textRoles.contains(roleOf(f)), let now = attrString(f, kAXValueAttribute) as NSString?, now.length < 256,
              let picked = attr(f, kAXSelectedTextRangeAttribute), CFGetTypeID(picked) == AXValueGetTypeID() else { return }
        var range = CFRange()
        guard AXValueGetValue(picked as! AXValue, .cfRange, &range), range.location == 0, range.length > 0, range.length < now.length else { return }
        let rest = now.substring(from: range.length), name = typed.trimmingCharacters(in: .newlines)
        guard rest.hasPrefix("."), rest.count > 1, !rest.dropFirst().contains(where: { !$0.isLetter && !$0.isNumber }), !name.contains("\n") else { return }
        if name.lowercased().hasSuffix(rest.lowercased()) {
            var all = CFRange(location: 0, length: now.length)
            _ = setAttr(f, kAXSelectedTextRangeAttribute, AXValueCreate(.cfRange, &all)!)
        } else if !(name as NSString).pathExtension.isEmpty {
            notes.append("only the part before \"\(rest)\" was selected, so the name now ends in \"\(rest)\"")
        }
    }

    // MARK: Setting values

    // A later setting can undo an earlier one. Keep the last request for the
    // actual element, even when it was already correct or named another way.
    struct Setting { let role: String?, value: String, near: Double?; var home: Home? = nil }
    /// Where a text field stands, when its name is the only one of its kind there.
    struct Home { let label: String, titles: [String?], page: AXUIElement?, address: URL?; fileprivate let spot: Spot }
    private var requested: [ElementKey: Setting] = [:]

    private var heldValues: [ElementKey: () -> Bool] = [:]  // a date or a drawn cell has no plain value in the view, so each is asked itself

    private func remember(_ e: AXUIElement, _ value: String, near: Double? = nil) {
        // An app can reuse an element for another kind of control.
        let all = mem.latest?.entries ?? [], entry = all.first { if case .element(let x)? = $0.target { return same(x, e) }; return false }
        let named = entry.map { it in textRoles.contains(it.role) && !it.label.isEmpty && all.filter { $0.role == it.role && $0.label == it.label }.count == 1 } ?? false
        requested[ElementKey(e)] = Setting(role: entry?.role, value: value, near: near, home: named ? home(e, entry!.label, all) : nil)
    }

    private func home(_ e: AXUIElement, _ label: String, _ all: [Entry]) -> Home? {
        var node = attrElement(e, kAXParentAttribute), page: AXUIElement?
        for _ in 0..<60 {
            guard let n = node else { break }
            let role = roleOf(n)
            if role == "Row" { return nil }  // rows move: the same words elsewhere prove nothing
            if role == "WebArea" { page = n; break }
            if role == "Window" { break }
            node = attrElement(n, kAXParentAttribute)
        }
        guard let spot = spot(e, in: mem.latest) else { return nil }
        // A window can keep its own name while the page in it takes another.
        let titles = [all.first { $0.text.hasPrefix("# window") }?.text] + [kAXTitleAttribute, kAXDescriptionAttribute].map { a in page.flatMap { attrString($0, a) } }
        return Home(label: label, titles: titles, page: page, address: page.flatMap { attr($0, "AXURL") as? URL }, spot: spot)
    }
    private func alike(_ a: Home, _ b: Home) -> Bool {
        guard a.label == b.label, a.titles == b.titles, a.address == b.address, isSame(a.spot, b.spot, presses: 0) else { return false }
        guard let x = a.page, let y = b.page else { return false }  // outside a page there is too little to compare
        return same(x, y)
    }

    /// A page can draw a control again when it is pressed. It is the same one only if it was and is the one control of
    /// its role and name, and it keeps the id, so that a following step still finds it. It is never pressed again.
    private func drawnAgain(_ e: AXUIElement, in before: Snapshot, from stood: Spot, showing want: String) -> AXUIElement? {
        guard let was = before.entries.first(where: { if case .element(let x)? = $0.target { return same(x, e) }; return false }),
              let id = was.id, !was.label.isEmpty else { return nil }
        func alike(_ s: Snapshot) -> [Entry] { s.entries.filter { $0.id != nil && $0.role == was.role && $0.label == was.label } }
        guard alike(before).count == 1 else { return nil }
        var found: AXUIElement?
        _ = settledFor(0.5) {
            let now = read(), all = alike(now)
            guard !now.partial, !now.unanswered, all.count == 1, case .element(let new)? = all[0].target, !same(new, e),
                  spot(new, in: now).map({ isSame(stood, $0, presses: 1, toggled: true) }) == true,
                  all[0].value == want, let at = now.entries.firstIndex(where: { $0.id == all[0].id }) else { return session.isCancelled }
            found = new
            now.entries[at].id = id
            mem.idOf[ElementKey(new)] = id
            mem.targets[id] = now.entries[at]
            return true
        }
        return found
    }

    /// A field may tidy what it was given once it is left: spaces around it, 1000 as $1,000. Nothing looser counts,
    /// because 1.5 and 15, or bob and Bob, can also be the old text coming back.
    private func tidied(_ s: String) -> String {
        let s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // A comma may be a decimal separator. Only strip groups of three
        // digits and currency at the edges of an otherwise numeric field.
        guard s.range(of: #"^\p{Sc}?\h*[+-]?(?:[0-9]+|[0-9]{1,3}(?:,[0-9]{3})+|[0-9]{1,3}(?:\h[0-9]{3})+)(?:\.[0-9]+)?\h*\p{Sc}?$"#, options: .regularExpression) != nil else { return s }
        return s.filter { !$0.isWhitespace && $0 != "," && !$0.isCurrencySymbol }
    }

    func confirmsSettings(_ steps: [Step], in final: Snapshot?) -> Bool {
        // A click or navigation may deliberately close the form.
        guard !requested.isEmpty || !heldValues.isEmpty, steps.allSatisfy({
            if case .set = $0 { return true }
            return $0.isWait
        }) else { return true }
        guard !session.isCancelled, let final, !final.partial, !final.unanswered, !final.busy else { return false }
        var confirmed = Set<ElementKey>()
        for entry in final.entries {
            guard case .element(let element)? = entry.target else { continue }
            let key = ElementKey(element)
            guard let want = requested[key] else { continue }
            guard want.role == nil || entry.role == want.role else { return false }
            guard holds(entry.value, want, toggle: toggles.contains(entry.role)) else { return false }
            confirmed.insert(key)
        }
        // A table row swallows the line of a field in it. Ask that field itself. Anything else that had a line and lost it is gone.
        guard heldValues.values.allSatisfy({ $0() }) else { return false }
        return requested.allSatisfy { key, want in
            if confirmed.contains(key) { return true }
            // A page may draw a field anew once it is filled. The only one of that name on the same page, showing exactly the text asked for, is it.
            if let was = want.home, !tidied(want.value).isEmpty, attr(key.element, kAXRoleAttribute) == nil {
                let now = final.entries.filter { $0.role == want.role && $0.label == was.label }
                guard now.count == 1, case .element(let new)? = now[0].target, let at = home(new, was.label, final.entries) else { return false }
                return alike(was, at) && holds(now[0].value, want, toggle: false)
            }
            guard want.role == nil || textRoles.contains(want.role!), inRow(key.element) else { return false }
            return attr(key.element, kAXValueAttribute).map { holds(text($0), want, toggle: toggles.contains(roleOf(key.element))) } ?? false
        }
    }

    private func holds(_ now: String, _ want: Setting, toggle: Bool) -> Bool {
        if toggle { return now == want.value }
        if let near = want.near { return Double(now).flatMap { n in Double(want.value).map { abs(n - $0) <= near } } ?? false }
        return tidied(now) == tidied(want.value)
    }

    /// The table or list row that `e` lies in.
    private func row(of e: AXUIElement) -> AXUIElement? {
        var node = attrElement(e, kAXParentAttribute)
        for _ in 0..<6 { guard let n = node else { return nil }; if roleOf(n) == "Row" { return n }; node = attrElement(n, kAXParentAttribute) }
        return nil
    }
    private func inRow(_ e: AXUIElement) -> Bool { row(of: e) != nil }

    private func number(_ v: Any) -> Double? {
        let n = (v as? NSNumber)?.doubleValue ?? (v as? String).flatMap { Double($0.trimmingCharacters(in: CharacterSet(charactersIn: " %"))) }
        return n.flatMap { $0.isFinite && abs($0) < 1e15 ? $0 : nil }  // no control goes further, and an Int could not hold it
    }

    /// The read used for evidence can already differ from the one that settled.
    private func took(_ now: String, _ want: String) -> Bool {
        now == want || tidied(now) == tidied(want)
    }

    private func set(_ e: AXUIElement, _ value: Any) throws {
        // e12c2 names the cell. What takes a value is the one field in it.
        // A page's cell can say that it takes one and then ignore it.
        if roleOf(e) == "Cell", isWeb(e) || !canSet(e, kAXValueAttribute) {
            let fields = attrList(e, kAXChildrenAttribute).filter { textRoles.contains(roleOf($0)) }
            if fields.count == 1, attrString(fields[0], kAXFilenameAttribute) == nil { return try set(fields[0], value) }
        }
        let role = roleOf(e), subrole = (attrString(e, kAXSubroleAttribute) ?? "")
        switch role {
        case "Cell" where isWeb(e): try fillCell(e, "\(value)")
        case "CheckBox", "RadioButton", "Switch", "Toggle":
            let word = "\(value)".lowercased(), on = ["1", "true", "on", "yes", "checked"].contains(word)
            guard on || ["0", "false", "off", "no", "unchecked", ""].contains(word) else { throw CUError("needs true or false") }
            let want = on ? "1" : "0"
            remember(e, want)
            func state() throws -> String {
                var raw: CFTypeRef?
                let result = AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &raw)
                if result == .invalidUIElement { throw CUError("the control disappeared; check the new state before pressing again") }
                return result == .success ? text(raw) : ""
            }
            let before = try state()
            if before == want { return }
            // Mixed is not off. A press can select all, so do not use it to clear a mixed group.
            guard before == (on ? "0" : "1") || (on && before == "2") else {
                throw CUError("the control is mixed or unreadable; nothing was pressed")
            }
            let shown = mem.latest, stood = spot(e, in: shown)
            calm()
            try ask(names(e), of: e)
            let ready = try state()
            if ready == want { return }
            guard !session.isCancelled, ready == before, perform(e, kAXPressAction) else { throw CUError("could not press it") }
            if (try? settled({ try state() == want })) != true {
                guard let shown, let stood, let new = drawnAgain(e, in: shown, from: stood, showing: want) else {
                    _ = try state()
                    throw CUError("pressed, but could not confirm it is \(on ? "on" : "off")")
                }
                requested[ElementKey(e)] = nil
                remember(new, want)
            }
        case "PopUpButton", "MenuButton":
            try choose(e, "\(value)")
            // A menu of commands shows no choice, and a slow one not yet: nothing to hold it to.
            if let now = attrString(e, kAXValueAttribute), now.lowercased().contains("\(value)".lowercased()), !"\(value)".isEmpty { remember(e, now) }
        case "Row": try rename(e, "\(value)")
        // A file in Finder's icon or column view.
        case _ where ["Image", "TextField"].contains(role) && attrString(e, kAXFilenameAttribute) != nil && beingEdited(e) != nil: try finishName(beingEdited(e)!, "\(value)")
        case _ where ["Image", "TextField"].contains(role) && attrString(e, kAXFilenameAttribute) != nil && !same(focusedElement(pid), e): try rename(e, "\(value)")
        case "StaticText" where beingEdited(e) != nil: try finishName(beingEdited(e)!, "\(value)")
        case "DateField", "TimeField", "DateTimeArea": try setDate(e, "\(value)")
        // Only a date's own parts: beside a plain stepper there may be another one, or a table with thousands of rows.
        case "Incrementor" where attrElement(e, kAXParentAttribute).map { (isWeb(e) || ["DateField", "TimeField", "DateTimeArea"].contains(roleOf($0))) && dateParts($0).count > 1 } ?? false:
            guard let n = number(value), (0...9999).contains(n) else { throw CUError("needs a number from 0 to 9999") }
            try typePart(e, String(format: nameOf(e).lowercased().hasPrefix("year") ? "%04d" : "%02d", Int(n)))
        case "Slider", "Incrementor", "Stepper", "ValueIndicator", "ScrollBar":
            guard let want = number(value) else { throw CUError("needs a number") }
            try setNumber(e, want)
            // Where a scroll bar stands follows from the content, and it has no line of its own.
            if role != "ScrollBar", role != "ValueIndicator", let now = (attr(e, kAXValueAttribute) as? NSNumber) {
                let lo = (attr(e, kAXMinValueAttribute) as? NSNumber)?.doubleValue ?? 0, hi = (attr(e, kAXMaxValueAttribute) as? NSNumber)?.doubleValue ?? 1
                remember(e, now.stringValue, near: role == "Slider" ? max((hi - lo) * 0.01, 1e-6) : 1e-6)  // a knob may snap, a count may not
            }
        default:
            var s = value as? String ?? "\(value)"
            // A full path as the name in a Save panel: go to the folder, then set the name.
            let isName = { (x: AXUIElement) in attrString(x, kAXIdentifierAttribute) == "saveAsNameTextField" }  // "Save As:", "Export As:", in any language
            if isName(e), inSheet(e), !s.hasPrefix("/"), !s.hasPrefix("~") { notes.append("saves into the folder this panel shows; for another one give the full path as the name") }
            if s.hasPrefix("/") || s.hasPrefix("~"), inSheet(e), isName(e) {
                let path = (s as NSString).expandingTildeInPath as NSString
                try goToFolder(path.deletingLastPathComponent)
                s = path.lastPathComponent
                // The panel rebuilds itself when the folder changes.
                var field: AXUIElement?
                _ = settledFor(1) { field = read().entries.lazy.compactMap { x -> AXUIElement? in if x.role == "TextField", case .element(let f)? = x.target, isName(f) { return f }; return nil }.first; return field != nil }
                guard let field else { throw CUError("the Save panel closed") }
                return try set(field, s)
            }
            if textRoles.contains(role) { try focusField(e) }
            // A field that shows 1000 as $1,000 has taken it: waiting for the bare number and typing it again adds nothing.
            // One that still reads as before may not have, even if the old text looks alike.
            let old = attrString(e, kAXValueAttribute)
            func holds() -> Bool { let now = attrString(e, kAXValueAttribute); return now == s || now != old && now.map { took($0, s) } ?? false }
            let done = setAttr(e, kAXValueAttribute, s as CFString) && settled(holds)
            if !done {
                // The app ignores set values: select everything and type over it.
                guard textRoles.contains(role) else { throw CUError("value not settable; try click + type") }
                var all = CFRange(location: 0, length: ((attrString(e, kAXValueAttribute) ?? "") as NSString).length)
                if !setAttr(e, kAXSelectedTextRangeAttribute, AXValueCreate(.cfRange, &all)!) { try pressKey("cmd+a", pid, keys: true) }
                syncEvents()
                if s.isEmpty { try pressKey("delete", pid, keys: true) } else { try typeOver(s) }
                syncEvents()
                if !settled(holds) {
                    guard let raw = attr(e, kAXValueAttribute) else { throw CUError("the field value could not be checked") }
                    let now = text(raw)
                    if subrole == "AXSecureTextField" {
                        guard now.count == s.count else { throw CUError("the secure field did not take the value") }
                        remember(e, now)
                        break
                    }
                    guard took(now, s) else { throw CUError("the field did not keep the requested value; check it before continuing") }
                    notes.append("the field now reads \"\(clip(now, 60))\"")
                }
            }
            // Do not record a reverted value as the new goal, or press a
            // following button after a field has already rejected the edit.
            guard let raw = attr(e, kAXValueAttribute) else { throw CUError("the field value could not be checked") }
            let observed = text(raw)
            guard subrole == "AXSecureTextField" ? observed.count == s.count : took(observed, s) else {
                throw CUError("the field did not keep the requested value; check it before continuing")
            }
            remember(e, observed)
            // A search field searches when confirmed, as if Return was pressed.
            if subrole == "AXSearchField" || role == "SearchField" { _ = perform(e, "AXConfirm") }
            // A box such as the font size shows the new value and applies it only when confirmed.
            if role == "ComboBox", !isWeb(e), !inSheet(e) { _ = perform(e, "AXConfirm") }  // in a dialog that might press its button
        }
    }

    /// A cell of a spreadsheet that a page draws itself: choose it, type over it, Return. The page draws it again each time, so it is
    /// known by its place. A list of mail is a grid too, and a letter there is a command: only a cell that says it is the chosen one
    /// takes keys, and only one that shows the first of them gets the rest.
    private func fillCell(_ e: AXUIElement, _ s: String) throws {
        let refused = CUError("value not settable; try click + type")
        func rows(_ table: AXUIElement) -> [AXUIElement] { attrList(table, kAXChildrenAttribute).filter { roleOf($0) == "Row" } }
        guard let area = frame(e), !area.isEmpty, !s.isEmpty, !s.contains(where: \.isNewline), !s.contains("\t"),
              let row = attrElement(e, kAXParentAttribute), let table = attrElement(row, kAXParentAttribute),
              let r = rows(table).firstIndex(where: { same($0, row) }), let c = attrList(row, kAXChildrenAttribute).firstIndex(where: { same($0, e) }) else { throw refused }
        let kind = roleOf(table)
        // Columns get wider while something is typed, so not by the cell's own edges.
        func here() -> AXUIElement? {
            var n = isGone(table) ? top(at: CGPoint(x: area.midX, y: area.midY)) : table
            for _ in 0..<8 { guard let x = n, roleOf(x) != kind else { break }; n = attrElement(x, kAXParentAttribute) }
            guard let now = n, roleOf(now) == kind, case let all = rows(now), all.indices.contains(r), case let cells = attrList(all[r], kAXChildrenAttribute), cells.indices.contains(c) else { return nil }
            return cells[c]
        }
        func words() -> String? {
            guard let cell = here() else { return nil }
            return ([cell] + attrList(cell, kAXChildrenAttribute)).flatMap { names($0) + [text(attr($0, kAXValueAttribute))] }.joined(separator: "\n")
        }
        // A cell reads "48" or "C3, 48". 148 is another value.
        let wanted = tidied(s)
        func kept() -> Bool {
            guard let cell = here() else { return false }
            // What the cell says it holds. Else its name without "C3, ", or the one text in it.
            let value = text(attr(cell, kAXValueAttribute))
            if !value.isEmpty { return tidied(value) == wanted }
            let name = nameOf(cell).replacingOccurrences(of: #"^[A-Z]{1,3}\d+[,:]?\s+"#, with: "", options: .regularExpression), inside = attrList(cell, kAXChildrenAttribute)
            return tidied(name.isEmpty && inside.count == 1 ? nameOf(inside[0]) : name) == wanted
        }
        try askAbout(e)
        try click(.element(e), right: false, count: 1, mods: [])
        guard settledFor(0.4, { here().map { attrBool($0, kAXSelectedAttribute) } == true }) else { throw refused }
        guard let before = words() else { throw refused }
        let first = String(s.prefix(1))
        try typeGuarded(first)
        syncEvents()
        guard settledFor(0.4, { words().map { $0 != before } == true || focusedElement(pid).map { textRoles.contains(roleOf($0)) && attrString($0, kAXValueAttribute) == first } == true }) else {
            throw CUError("the cell did not take what was typed; look before going on")
        }
        if s.count > 1 { try typeGuarded(String(s.dropFirst())) }
        try askBeforeKey("return")
        try pressKey("return", pid, keys: focus.reaches(pid))
        syncEvents()
        if settledFor(0.5, { kept() && here().map { attrBool($0, kAXSelectedAttribute) } != true }) || kept() { heldValues[ElementKey(e)] = kept; return }
        guard let now = words(), now != before else { throw CUError("the cell did not keep the value; look before going on") }
        notes.append("the cell now reads \"\(clip(now.split(separator: "\n").first.map(String.init) ?? "", 60))\"")
    }

    /// Rename a row in place, as a person does: select it, Return, type, Return. Its value can also be set directly, but
    /// Finder then shows the new name and keeps the old one on disk.
    private func rename(_ row: AXUIElement, _ name: String) throws {
        // Another item's name still open for editing would swallow the Return: close it first.
        if let open = focusedElement(pid), textRoles.contains(roleOf(open)), inList(open) {
            try pressKey("escape", pid, keys: focus.reaches(pid))
            syncEvents()
            _ = settledFor(0.6) { !same(focusedElement(pid), open) }
        }
        // A second try: the app may still have been busy with what came before.
        for _ in 0..<2 {
            try click(.element(row), right: false, count: 1, mods: [])
            syncEvents()
            waitQuiet(pid, atMost: 0.25)
            let was = focusedElement(pid)
            try confirmCaret()
            try askBeforeKey("return", naming: true)
            try pressKey("return", pid, keys: focus.reaches(pid))
            var field: AXUIElement?
            if settledFor(0.8, { field = focusedElement(pid); return field.map { textRoles.contains(roleOf($0)) && !same($0, was) } ?? false }), let field { return try finishName(field, name) }
        }
        throw CUError("this row cannot be renamed in place; open it or use its menu")
    }

    private func inList(_ e: AXUIElement) -> Bool {
        var node = attrElement(e, kAXParentAttribute)
        for _ in 0..<6 { guard let n = node else { return false }; if ["Outline", "Table", "List", "Browser", "Collection"].contains(roleOf(n)) { return true }; node = attrElement(n, kAXParentAttribute) }
        return false
    }

    /// The text field that is open over a name on screen (a new folder is born with one).
    private func beingEdited(_ e: AXUIElement) -> AXUIElement? {
        guard let f = focusedElement(pid), textRoles.contains(roleOf(f)), let now = attrString(f, kAXValueAttribute), !now.isEmpty, now == attrString(e, kAXValueAttribute) else { return nil }
        return f
    }

    /// Replace all of it: such a field opens with only the part before the extension selected.
    private func finishName(_ field: AXUIElement, _ name: String) throws {
        let name = name.trimmingCharacters(in: .newlines), naming = inList(field)
        guard !name.contains(where: { $0.isNewline || $0 == "\t" }) else { throw CUError("a name is one line without tabs") }
        var all = CFRange(location: 0, length: ((attrString(field, kAXValueAttribute) ?? "") as NSString).length)
        _ = setAttr(field, kAXSelectedTextRangeAttribute, AXValueCreate(.cfRange, &all)!)
        typeKeys(name, pid)
        syncEvents()
        guard settled({ attrString(field, kAXValueAttribute) == name }) else { try pressKey("escape", pid, keys: true); throw CUError("the name did not take the new text") }
        try askBeforeKey("return", naming: naming)
        try pressKey("return", pid, keys: focus.reaches(pid))
    }

    private func inSheet(_ e: AXUIElement) -> Bool {
        var node = attrElement(e, kAXParentAttribute)
        for _ in 0..<60 { guard let n = node else { break }; let r = roleOf(n); if r == "Sheet" { return true }; if r == "Window" { return attrString(n, kAXSubroleAttribute) == "AXDialog" || ["open-panel", "save-panel"].contains(attrString(n, kAXIdentifierAttribute) ?? "") }; node = attrElement(n, kAXParentAttribute) }
        return false
    }

    /// Point an Open or Save panel at a folder through its own "Go to folder" sheet.
    private func goToFolder(_ path: String, orFile: Bool = false) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue || orFile else { throw CUError("no folder at \(path)") }
        for item in menuItems(for: "cmd+shift+g", pid) where guarded { try ask(names(item)) }
        try pressKey("cmd+shift+g", pid, keys: true)
        syncEvents()
        var field: AXUIElement?
        guard settledFor(2, { field = focusedElement(pid); return field.map { (attrString($0, kAXIdentifierAttribute) ?? "") == "PathTextField" } ?? false }), let field else {
            throw CUError("the panel did not open its Go to folder sheet")
        }
        _ = setAttr(field, kAXValueAttribute, path as CFString)
        Thread.sleep(forTimeInterval: 0.15)  // it looks the path up as it is entered
        try pressKey("return", pid, keys: true)
        syncEvents()
        guard settledFor(2, { attr(field, kAXRoleAttribute) == nil || (focusedElement(pid).map { !same($0, field) } ?? true) }) else { throw CUError("the panel did not accept the folder \(path)") }
        waitQuiet(pid, atMost: 0.4)
        stale = true
    }

    /// An Open panel that comes up in the folder it was in last shows the file it is sent to, but goes on taking it for
    /// not chosen. Going elsewhere and back makes it look again.
    private func chooseAgain() -> Bool {
        var node = focusedElement(pid), file: URL?
        func url(_ e: AXUIElement, _ depth: Int) -> URL? {
            if let u = attr(e, kAXURLAttribute) as? NSURL, u.isFileURL { return u.filePathURL }
            return depth == 0 ? nil : attrList(e, kAXChildrenAttribute).prefix(6).lazy.compactMap { url($0, depth - 1) }.first
        }
        for _ in 0..<5 {
            guard let n = node, file == nil else { break }
            let chosen = attrList(n, kAXSelectedChildrenAttribute) + attrList(n, kAXSelectedRowsAttribute)
            if let one = chosen.first, chosen.allSatisfy({ same($0, one) }) { file = url(one, 3) }
            node = attrElement(n, kAXParentAttribute)
        }
        guard let file else { return false }
        return (try? goToFolder(file.pathComponents.count > 2 ? "/" : NSHomeDirectory())) != nil && (try? goToFolder(file.path, orFile: true)) != nil
    }

    private func settled(within seconds: Double = 0.3, _ ok: () throws -> Bool) rethrows -> Bool {
        // Most answers are there within a few milliseconds. As many looks and as long as ever before giving up.
        let stop = CACurrentMediaTime() + seconds
        var looks = 0
        while looks < Int(seconds / 0.015) || CACurrentMediaTime() < stop {
            if try ok() { return true }
            looks += 1
            Thread.sleep(forTimeInterval: min(0.015, 0.002 * Double(looks)))
        }
        return false
    }

    private func setNumber(_ e: AXUIElement, _ want: Double) throws {
        // One set can require many separate AX presses. Stop applies between
        // those presses too, including the optional reversal of a trial step.
        func checkStop() throws {
            guard !session.isCancelled else { throw CUError("stopped") }
        }
        let read = { (attr(e, kAXValueAttribute) as? NSNumber)?.doubleValue ?? 0 }
        let lo = (attr(e, kAXMinValueAttribute) as? NSNumber)?.doubleValue ?? 0, hi = (attr(e, kAXMaxValueAttribute) as? NSNumber)?.doubleValue ?? 1
        let isSlider = roleOf(e) == "Slider"
        // A knob lands near enough. A count is the number asked for: on a stepper to 10000, 10 is not 14.
        let near = isSlider ? max((hi - lo) * 0.004, 1e-6) : max(abs(want) * 1e-9, 1e-6)
        if isSlider && (want < lo || want > hi) { throw CUError("range is \(lo)..\(hi)") }
        try checkStop()
        // A native stepper accepts a value and ignores it. It answers only when it is done with it, so there is little to wait for.
        if setAttr(e, kAXValueAttribute, want as CFNumber), settled(within: isSlider || isWeb(e) ? 0.3 : 0.09, { abs(read() - want) <= near }) { return }
        // One step up or down shows how far a step goes: if whole steps land on the value, step there.
        func nudge() throws -> Double {
            let was = read()
            try checkStop()
            guard perform(e, was < want ? kAXIncrementAction : kAXDecrementAction) else { return 0 }
            try checkStop()
            _ = settled { read() != was }
            try checkStop()
            return abs(read() - was)
        }
        if abs(read() - want) > near {
            let step = try nudge(), left = step > 0 ? abs(read() - want) / step : .infinity
            if left <= 100, abs(left - left.rounded()) < 0.02 {
                for _ in 0..<Int(left.rounded()) { if try nudge() == 0 { break } }
            } else if !isSlider, left > 100, left.isFinite {
                let reverse = read() < want ? kAXDecrementAction : kAXIncrementAction
                try checkStop()
                _ = perform(e, reverse)
                throw CUError("it moves by \(step) at a time and is too far from \(want); it was left at \(read()). Set the field beside it instead")
            }
        }
        if abs(read() - want) <= near { return }
        guard isSlider, let f = frame(e), hi > lo else { notes.append("closest reachable value is \(read())"); return }
        // Click the track where the value sits (the knob jumps there), then correct for the knob's own width.
        let vertical = f.height > f.width
        func spot(_ v: Double) -> CGPoint {
            let t = CGFloat((v - lo) / (hi - lo)), inset: CGFloat = min(f.width, f.height) / 2
            return vertical ? CGPoint(x: f.midX, y: f.maxY - inset - t * (f.height - 2 * inset)) : CGPoint(x: f.minX + inset + t * (f.width - 2 * inset), y: f.midY)
        }
        var aim = want
        for _ in 0..<4 {
            let start = read()
            let target = spot(min(hi, max(lo, aim)))
            try checkStop()
            clickAt(target, pid)
            syncEvents()
            guard settled({ read() != start }) else { break }
            if abs(read() - want) <= near * 2 { return }
            aim += want - read()
        }
        if abs(read() - want) > near * 2 { notes.append("closest reachable value is \(read())") }
    }

    /// Open a popup and press the item with this title.
    private func choose(_ e: AXUIElement, _ title: String) throws {
        if text(attr(e, kAXValueAttribute)).lowercased() == title.lowercased() { return }
        if title.hasPrefix("/") || title.hasPrefix("~"), inSheet(e) { return try goToFolder((title as NSString).expandingTildeInPath) }
        if roleOf(e) == "MenuButton" { calm(); try ask(names(e)) }  // it can do something itself when pressed, like Send with a menu of ways to
        try beforeMenu()
        AXUIElementSetMessagingTimeout(e, 0.06)  // the app answers only once its menu has closed again: don't wait for that
        defer { AXUIElementSetMessagingTimeout(e, 0) }
        let web = WebPopup(e)
        guard web?.menus.isEmpty != false else { throw CUError("a menu is already open over this field") }
        let opened = perform(e, kAXPressAction) || perform(e, kAXShowMenuAction)
        guard opened else { throw CUError("popup did not open") }
        func menu() -> AXUIElement? {
            (attrList(e, kAXChildrenAttribute) + attrList(appElement(pid), kAXChildrenAttribute)).first { roleOf($0) == "Menu" }
        }
        // Web pages list a popup's options directly under it, native menus inside an AXMenu; names can arrive late.
        // So wait for the one wanted, or until the list has stopped growing.
        var items: [AXUIElement] = [], titles: [String] = [], since = CACurrentMediaTime()
        var overlay: AXUIElement?
        let q = title.lowercased()
        func wanted() -> Int? { let low = titles.map { $0.lowercased() }; return low.firstIndex(of: q) ?? low.firstIndex { $0.hasPrefix(q) } ?? low.firstIndex { $0.contains(q) } }
        _ = settledFor(1.2) {
            if let found = web?.menus.first { overlay = found; return true }
            for list in [menu().map { attrList($0, kAXChildrenAttribute) } ?? [], attrList(e, kAXChildrenAttribute).filter { roleOf($0) == "MenuItem" }] {
                let names = list.map(nameOf)
                guard names.contains(where: { !$0.isEmpty }) else { continue }
                if names != titles { since = CACurrentMediaTime() }
                items = list; titles = names
                return wanted() != nil || CACurrentMediaTime() - since > 0.3
            }
            return false
        }
        if let overlay, let web {
            return try chooseWebOption(title, in: overlay, for: web)
        }
        guard let i = wanted() else {
            if let m = menu() { _ = perform(m, kAXCancelAction) }
            if items.isEmpty { try ask([title]); if setAttr(e, kAXValueAttribute, title as CFString), settledFor(0.5, { text(attr(e, kAXValueAttribute)).lowercased() == q }) { return } }
            throw CUError(items.isEmpty ? "its menu has no readable items: click it, then state" : "no option \"\(title)\"; options: " + titles.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))
        }
        do { try ask([titles[i]]) } catch { if let m = menu() { _ = perform(m, kAXCancelAction) }; throw error }
        guard perform(items[i], kAXPressAction) else { throw CUError("option did not press") }
        _ = settledFor(0.5) { menu() == nil && text(attr(e, kAXValueAttribute)).lowercased() == titles[i].lowercased() }
    }

    private func chooseWebOption(_ title: String, in menu: AXUIElement, for field: WebPopup) throws {
        var pressed = false
        defer { if !pressed { _ = perform(menu, kAXCancelAction) } }
        let options = attrList(menu, kAXChildrenAttribute).filter { roleOf($0) == "MenuItem" }
        let labels = options.map(nameOf)
        let wanted = title.lowercased()
        var matches = labels.indices.filter { labels[$0].lowercased() == wanted }
        // "Kitchen" for "Kitchen printer, ready": the start of one option only, up to the end of a word.
        if matches.isEmpty { matches = labels.indices.filter { let l = labels[$0].lowercased(); return l.hasPrefix(wanted) && l.dropFirst(wanted.count).first.map { !$0.isLetter && !$0.isNumber } == true } }
        guard !title.isEmpty, matches.count == 1, let i = matches.first else {
            throw CUError("no unique option \"\(title)\"; options: " + labels.prefix(40).joined(separator: ", "))
        }
        let item = options[i]
        try ask([labels[i]])
        let open = field.menus
        guard !session.isCancelled, open.count == 1, same(open.first, menu),
              nameOf(item) == labels[i], attr(item, kAXEnabledAttribute) as? Bool != false,
              perform(item, kAXPressAction) else { throw CUError("option did not press") }
        pressed = true
        guard settledFor(0.8, { field.menus.isEmpty && field.shows(labels[i], hit: top) }) else {
            throw CUError("could not confirm the selection")
        }
    }

    // MARK: What web pages have of their own

    private func isWeb(_ e: AXUIElement) -> Bool {
        var node: AXUIElement? = e
        for _ in 0..<60 { guard let n = node else { break }; let r = roleOf(n); if r == "WebArea" { return true }; if r == "Window" { break }; node = attrElement(n, kAXParentAttribute) }
        return false
    }
    private func webOptions(_ e: AXUIElement, _ depth: Int = 3) -> [AXUIElement] {
        attrList(e, kAXChildrenAttribute).flatMap { roleOf($0) == "MenuItem" ? [$0] : depth > 0 ? webOptions($0, depth - 1) : [] }
    }
    private func option(_ ref: Ref, of options: [String]) -> String? {
        guard case .name(let name) = ref else { return nil }
        if let known = mem.targets[name] { return known.role == "MenuItem" ? options.first { $0 == known.label } : nil }
        return options.first { !$0.isEmpty && $0.lowercased() == name.lowercased() }
    }

    /// Click an option of a list that a step before opened. The browser closes the list when the act that opened it ends, and
    /// can be told to press an option without doing so: look, and open it again if need be.
    private func pick(_ option: String, from e: AXUIElement) throws {
        let shows = { text(attr(e, kAXValueAttribute)).lowercased() == option.lowercased() }
        if let web = WebPopup(e), let menu = web.menus.first { return try chooseWebOption(option, in: menu, for: web) }
        if let item = webOptions(e).first(where: { nameOf($0) == option }), perform(item, kAXPressAction), settledFor(0.5, shows) { return try closeList(e) }
        if !shows() {
            try closeList(e)
            try choose(e, option)
        }
        try closeList(e)
        guard settledFor(0.5, shows) else { throw CUError("it still shows \"\(text(attr(e, kAXValueAttribute)))\"") }
    }

    /// The value can change with the list still open, and then the next click on it would close it.
    private func closeList(_ e: AXUIElement) throws {
        if settledFor(0.25, { self.webOptions(e).isEmpty }) { return }
        try pressKey("escape", pid, keys: true)
        syncEvents()
        _ = settledFor(0.4) { self.webOptions(e).isEmpty }
    }

    private func dateParts(_ e: AXUIElement, _ depth: Int = 4) -> [AXUIElement] {
        let kids = attrList(e, kAXChildrenAttribute)
        if kids.count > 30 || ["Table", "Outline", "List", "Browser"].contains(roleOf(e)) { return [] }  // no date looks like that
        return kids.flatMap { roleOf($0) == "Incrementor" ? [$0] : depth > 0 ? dateParts($0, depth - 1) : [] }
    }
    private func typePart(_ e: AXUIElement, _ digits: String) throws {
        try focusField(e)
        typeKeys(digits, pid)
        syncEvents()
    }

    /// Set a date or time field from the usual ways to write one.
    private func setDate(_ e: AXUIElement, _ said: String) throws {
        let s = said.trimmingCharacters(in: .whitespaces)
        func read(_ format: String) -> Date? { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.isLenient = false; f.dateFormat = format; return f.date(from: s) }
        let local = DateFormatter(); local.dateStyle = .short; local.timeStyle = .none; local.isLenient = false
        let whole = NSRange(location: 0, length: (s as NSString).length)
        guard let date = ["yyyy-MM-dd", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "HH:mm", "HH:mm:ss", "h:mm a", "h:mma"].lazy.compactMap(read).first ?? local.date(from: s)
            ?? (try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue))?.firstMatch(in: s, range: whole).flatMap({ $0.range == whole ? $0.date : nil })
        else { throw CUError("cannot read \"\(s)\" as a date or time: write 2027-03-14 or 14:30") }
        let held = { attr(e, kAXValueAttribute) as? Date }
        let parts = dateParts(e)
        // A web page says yes to a whole date and ignores it. Its parts take keys.
        if held() != nil, parts.count < 2 || !isWeb(e), setAttr(e, kAXValueAttribute, date as CFDate) {
            // It may round to the day or the minute, or refuse a day outside its range.
            let near = { (d: Date?) in d.map { abs($0.timeIntervalSince(date)) < 60 || s.count == 10 && Calendar.current.isDate($0, inSameDayAs: date) } ?? false }
            guard settled({ near(held()) }) else { throw CUError("the date field did not take \(s); check what it shows") }
            heldValues[ElementKey(e)] = { near(held()) }
            return
        }
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard !parts.isEmpty else { throw CUError("this date field cannot be set; click it and type") }
        let half = parts.contains { nameOf($0).uppercased().hasPrefix("AM") }
        // In a language we cannot read, the parts of a date are at least in the order that is usual there.
        let order = (DateFormatter.dateFormat(fromTemplate: "yMd", options: 0, locale: .current) ?? "dMy").reduce(into: "") { if "yMd".contains($1), !$0.contains($1) { $0.append($1) } }
        var typed: [(part: AXUIElement, number: Int)] = []
        func put(_ part: AXUIElement, _ n: Int, _ format: String = "%02d") throws { try typePart(part, String(format: format, n)); typed.append((part, n)) }
        for (i, part) in parts.enumerated() {
            let name = nameOf(part).lowercased(), known = ["year", "month", "day", "hour", "minute", "second", "am"].first { name.hasPrefix($0) }
            let kind = known ?? (parts.count == 3 && i < order.count ? ["y": "year", "M": "month", "d": "day"][String(Array(order)[i])] : nil)
            switch kind {
            case "year": try put(part, c.year!, "%04d")
            case "month": try put(part, c.month!)
            case "day": try put(part, c.day!)
            case "hour": try put(part, half ? (c.hour! + 11) % 12 + 1 : c.hour!)
            case "minute": try put(part, c.minute!)
            case "second": try put(part, c.second!)
            case "am": try typePart(part, c.hour! < 12 ? "a" : "p")
            default: break
            }
        }
        // Not every page gives the value of the whole field, but its parts say what they hold.
        let took = { typed.allSatisfy { Int(text(attr($0.part, kAXValueAttribute))) == $0.number } }
        if typed.isEmpty || !settledFor(0.6, took) { throw CUError("the field did not take it: it reads " + parts.map { "\(nameOf($0)) \"\(text(attr($0, kAXValueAttribute)))\"" }.joined(separator: ", ")) }
        heldValues[ElementKey(e)] = took
    }

    private func settledFor(_ seconds: Double, _ ok: () -> Bool) -> Bool {
        let stop = CACurrentMediaTime() + seconds
        var pause = 0.003
        repeat { if ok() { return true }; Thread.sleep(forTimeInterval: pause); pause = min(0.02, pause * 1.6) } while CACurrentMediaTime() < stop
        return false
    }

    /// The field to edit: the one named, or the one that has the text when the text itself was given as the name.
    private func holder(of find: String, _ ref: Ref) throws -> AXUIElement {
        guard case .name(let name) = ref, name == find || find.contains(name) || name.contains(find), memory(pid).targets[name] == nil else { return try element(ref) }
        let fields = read().entries.compactMap { e -> AXUIElement? in
            guard ["TextArea", "TextField", "SearchField", "ComboBox"].contains(e.role), case .element(let x)? = e.target else { return nil }
            return attrString(x, kAXValueAttribute)?.contains(find) == true ? x : nil
        }
        let focused = attrElement(appElement(pid), kAXFocusedUIElementAttribute)
        if let e = fields.first(where: { same($0, focused) }) ?? (fields.count == 1 ? fields[0] : nil) { return e }
        return try element(ref)
    }

    private func places(of find: String, in text: NSString) -> [NSRange] {
        var found: [NSRange] = [], from = 0
        while from < text.length {
            let r = text.range(of: find, options: [], range: NSRange(location: from, length: text.length - from))
            guard r.location != NSNotFound, r.length > 0 else { break }
            found.append(r)
            from = r.location + r.length
        }
        return found
    }

    private func setSelection(_ e: AXUIElement, _ r: NSRange) throws {
        var cf = CFRange(location: r.location, length: r.length)
        guard setAttr(e, kAXSelectedTextRangeAttribute, AXValueCreate(.cfRange, &cf)!) else { throw CUError("text range is not selectable here") }
    }

    private func replaceText(_ e: AXUIElement, find: String, with: String, all: Bool) throws {
        guard let whole = attrString(e, kAXValueAttribute) as NSString? else { throw CUError("element has no text") }
        let found = places(of: find, in: whole)
        guard !found.isEmpty else { throw CUError("\"\(clip(find, 60))\" not found in text") }
        try focusField(e)
        // From the last to the first, so the places still ahead stay where they were.
        for (done, r) in (all ? found.reversed() : [found[0]]).enumerated() {
            guard CACurrentMediaTime() < deadline, !session.isCancelled else { throw CUError("stopped after the last \(done) of \(found.count) places; read the text before going on") }
            try setSelection(e, r)
            // Replacing the selection keeps the surrounding formatting; typing is the fallback.
            let before = attrString(e, kAXValueAttribute)
            if insertText(with, into: e) {
                // A page may say yes and change nothing. The words are then still selected, so they are typed over.
                if with == find || settledFor(0.3, { attrString(e, kAXValueAttribute) != before }) { continue }
                guard attrString(e, kAXSelectedTextAttribute) == find else { throw CUError("the app did not take it: the text is as before") }
            }
            if with.isEmpty { try pressKey("delete", pid, keys: true) } else { try typeOver(with) }
            if all { syncEvents(); _ = settledFor(0.3) { attrString(e, kAXValueAttribute) != before } }
        }
        guard with == find || settledFor(0.5, { attrString(e, kAXValueAttribute) != whole as String }) else { throw CUError("the app did not take it: the text is as before") }
        if all { notes.append("replaced \"\(clip(find, 40))\" in \(found.count) place\(found.count == 1 ? "" : "s")") }
        else if found.count > 1 { notes.append("\"\(clip(find, 40))\" occurs \(found.count) times; replaced the first (all:true replaces every one)") }
    }

    /// Choose words in a text, a whole text, or a row.
    private func select(_ ref: Ref, _ find: String?) throws {
        var words = find
        if words == nil, case .name(let name) = ref, mem.targets[name] == nil { words = name }
        let e = try words.map { try holder(of: $0, ref) } ?? element(ref)
        guard textRoles.contains(roleOf(e)), let whole = attrString(e, kAXValueAttribute) as NSString? else {
            if find != nil { throw CUError("this is not a text field, so no words can be selected in it") }
            try askBeforePressing(.element(e), ref)
            return try click(.element(e), right: false, count: 1, mods: [])
        }
        workIn(e)
        let found = words.map { places(of: $0, in: whole) } ?? []
        if let find, found.isEmpty { throw CUError("\"\(clip(find, 60))\" not found in text") }
        try focusField(e)
        let want = found.first ?? NSRange(location: 0, length: whole.length)
        try setSelection(e, want)
        guard settledFor(0.4, { (attrString(e, kAXSelectedTextAttribute) as NSString?)?.length == want.length }) else { throw CUError("the app did not select it") }
        if found.count > 1 { notes.append("\"\(clip(words!, 40))\" occurs \(found.count) times; selected the first (a longer piece of the text picks another)") }
    }

    // MARK: Scrolling and waiting

    private func scroll(_ ref: Ref?, _ move: ScrollMove) throws {
        let t: Target
        if let ref { t = try resolve(ref) } else { t = .element(try frontWindow()) }
        switch move {
        case .by(let dx, let dy): scrollAt(try point(t), pid, dx: dx, dy: dy)
        case .to(let fraction):
            guard case .element(var e) = t else { throw CUError("scroll to needs an element") }
            for _ in 0..<12 {
                if let bar = attrElement(e, kAXVerticalScrollBarAttribute) {
                    if setAttr(bar, kAXValueAttribute, fraction as CFNumber) { return }
                    break
                }
                guard let up = attrElement(e, kAXParentAttribute) else { break }
                e = up
            }
            let p = try point(t)
            for _ in 0..<12 { scrollAt(p, pid, dx: 0, dy: fraction < 0.5 ? 100 : -100) }
        }
    }

    private func pause(_ seconds: Double) {
        let stop = CACurrentMediaTime() + seconds
        while CACurrentMediaTime() < stop && !session.isCancelled { Thread.sleep(forTimeInterval: min(0.05, max(0.001, stop - CACurrentMediaTime()))) }
    }

    /// A check: true now or within `timeout`, else the act stops here and says what was there instead.
    /// Where a text stands that a later step expects to change, as a page that counts draws the number again and its id is gone.
    private var expected: [String: Spot] = [:]
    private var again: Set<String> = [], pressedBefore: [String: Spot] = [:], timesPressed: [String: Int] = [:], pressCount = 0

    func noteExpected(_ steps: [Step]) {
        guard let snap = mem.latest else { return }
        var once: Set<String> = []
        for case .click(_, false, _, let times, _) in steps { pressCount += times }
        for case .click(.name(let id), false, 1, _, _) in steps where Act.isId(id) && !once.insert(id).inserted { again.insert(id) }
        for case .expect(.name(let id), _?, _, _) in steps where Act.isId(id) {
            guard let entry = snap.entries.first(where: { $0.id == id }), ["Text", "StaticText"].contains(entry.role), case .element(let e)? = entry.target, isWeb(e) else { continue }
            expected[id] = spot(e, in: snap)
        }
    }

    /// The one text that now stands where the expected one stood.
    private func successor(_ id: String) -> Entry? {
        guard let was = expected[id], case .element(let old)? = mem.targets[id]?.target, isGone(old), let snap = mem.latest else { return nil }
        let found = snap.entries.filter { it in
            guard it.role == was.role, was.item != nil || snap.entries.filter({ $0.id != nil }).count >= was.page.count, case .element(let e)? = it.target, let now = spot(e, in: snap) else { return false }
            return isSame(was, now, presses: pressCount)
        }
        return found.count == 1 ? found[0] : nil
    }

    private func expect(_ ref: Ref, _ value: Any?, gone: Bool, timeout: Double) throws {
        guard case .name(let name) = ref else { throw CUError("expect takes an id, a label or text") }
        guard let value else { return try waitFor(name, gone: gone, timeout: timeout) }
        let want = (value as? NSNumber)?.stringValue ?? "\(value)"
        let byId = Act.isId(name)
        let stop = min(deadline, CACurrentMediaTime() + timeout)
        var was = "", found = false, several: [Entry] = []
        repeat {
            let entries = read().entries
            several = []
            var entry = entries.first { $0.id == name }
            if entry == nil, byId { entry = successor(name) }
            if entry == nil, !byId { switch Act.match(name, in: entries) { case .one(let e): entry = e; case .many(let all): several = all; case .none: break } }
            if let entry, entry.target != nil {
                found = true
                was = entry.value
                if toggles.contains(entry.role) {
                    // Use the same exact states as the snapshot. A label, mixed value or near-zero number proves neither.
                    switch want.lowercased() {
                    case "on", "true", "1": if was == "1" { return }
                    case "off", "false", "0": if was == "0" { return }
                    default: if was.lowercased() == want.lowercased() { return }
                    }
                } else {
                    if was.isEmpty, !Act.valueRoles.contains(entry.role) || entry.role == "Image" { was = entry.label }  // an empty field is empty, whatever it is called
                    if was.lowercased() == want.lowercased() { return }
                    if let a = Double(was), let b = Double(want), abs(a - b) < 1e-6 { return }
                }
            }
            napUntilChange(pid, since: mem.latest?.takenAt ?? 0, atMost: 0.05, atLeast: 0.015)
        } while CACurrentMediaTime() < stop && !session.isCancelled
        if !several.isEmpty { throw CUError("\"\(name)\" fits \(several.count) things, use the id of the one you mean: " + choices(several)) }
        throw CUError(found ? "expected \(name) to be \"\(want)\" but it is \(was.isEmpty ? "empty" : "\"\(clip(was, 120))\"")" : "expected \(name) to be \"\(want)\" but it is not on screen")
    }

    /// Is this in a row that a long table or list has scrolled out of view?
    private func inTable(_ q: String, within limit: Double) -> Bool {
        guard mem.latest?.entries.contains(where: { $0.text.hasPrefix("# rows ") || $0.text.hasPrefix("# showing ") }) == true else { return false }
        return read(ReadOptions(search: q, first: true, searchLimit: limit, budget: limit + 1)).entries.contains { $0.id != nil && $0.text.lowercased().contains(q) }
    }

    /// `new`: something was just pressed, so text that was there all along ("Open Sheet" while waiting for "Sheet")
    /// is most likely not what it should bring. Look a little longer for something new, then settle for it and say so.
    private func waitFor(_ wanted: String, gone: Bool, timeout: Double, new: Bool = false) throws {
        let q = wanted.lowercased(), began = CACurrentMediaTime()
        let stop = min(deadline, began + timeout)
        var searched = CFTimeInterval(0), shown = false
        // An id is that element, not text that happens to read "e1".
        let known = mem.targets[wanted]
        let hit = { (e: Entry) in known != nil ? e.id == wanted : e.text.lowercased().contains(q) }
        repeat {
            let snap = read(), hits = snap.entries.filter(hit)
            // A row can be scrolled out of view and still be there.
            if gone, hits.isEmpty, known?.role == "Row", case .element(let e)? = known?.target, attr(e, kAXRoleAttribute) != nil { Thread.sleep(forTimeInterval: 0.05); continue }
            // An app that is too busy to answer shows nothing, which does not mean that it is gone.
            if gone != hits.isEmpty || gone && snap.unanswered && !hasQuit(app) { /* not yet */ } else if gone || !new { return } else {
                guard let old = hits.first, hits.allSatisfy({ e in e.id.map { start[$0] == e.text } ?? false }) else { return }
                if CACurrentMediaTime() - began > min(1, timeout * 0.8) { notes.append("\"\(wanted)\" was already on screen before these steps: \(old.line)"); return }
            }
            let seen = CACurrentMediaTime()
            // In a long table it may have arrived out of view: look at the likeliest rows now, at all of them before giving up.
            if hits.isEmpty, !gone, known == nil, seen - began > 0.4, lastChange(pid) > searched || searched == 0 { searched = seen; if inTable(q, within: 0) { return } }
            // Shops load their goods only while they can be seen. If the user is only waiting, the page is shown for that long.
            if !gone, !shown, known == nil, seen - began > 1, mayShow, webArea(pid) != nil {
                let came = try? inFront(app, within: 0.5, { () -> Bool in
                    shown = true  // not when another agent has the front: then it tries again
                    let from = CACurrentMediaTime(), until = min(deadline, max(stop, from + 2), from + 4)
                    while CACurrentMediaTime() < until, !session.isCancelled, sinceInput() >= CACurrentMediaTime() - from {
                        if read().entries.contains(where: { e in hit(e) && !(e.id.map { start[$0] == e.text } ?? false) }) { return true }
                        Thread.sleep(forTimeInterval: 0.15)
                    }
                    return false
                })
                if came == true { return }
            }
            while CACurrentMediaTime() < min(stop, seen + 0.25) && lastChange(pid) < seen { Thread.sleep(forTimeInterval: 0.004) }
        } while CACurrentMediaTime() < stop && !session.isCancelled
        guard !session.isCancelled else { throw CUError("stopped") }
        if !gone, known == nil, inTable(q, within: min(2, timeout * 0.4)) { return }
        waitedInVain = true
        throw CUError("\"\(wanted)\" \(gone ? "is still" : "did not appear") on screen after \(Int(timeout)) s")
    }

    /// Wait until the app has finished reacting, then read it once (waits out spinners and page loads up to 4 s).
    /// If nothing changed at first, give a slow app a little longer before saying so.
    func settle(comparedTo before: Snapshot) -> Snapshot {
        syncEvents()
        waitQuiet(pid, atMost: 0.4)
        var snap = read()
        leave()
        let start = CACurrentMediaTime()
        // A new page whose title came before its content.
        let title = { let d = diff(before, snap, afterClick: self.afterClick); return !d.isEmpty && d.split(separator: "\n").allSatisfy { $0.hasPrefix("#") } }
        while title() && CACurrentMediaTime() - start < 1.2 && CACurrentMediaTime() < deadline { napUntilChange(pid, since: snap.takenAt, atMost: 0.05, quiet: 0.025); snap = read() }
        // Adverts can keep a page loading for ever: one that was at it before these steps, and is still the same page, is not waited for.
        let page = { (s: Snapshot) in s.entries.first { $0.text.hasPrefix("# window") }?.text }
        let patience = before.busy && page(before) == page(snap) ? 0.3 : 4
        while snap.busy && CACurrentMediaTime() - start < patience && CACurrentMediaTime() < deadline { napUntilChange(pid, since: snap.takenAt, atMost: 0.15, atLeast: 0.05, quiet: 0.025); snap = read() }
        // A new file or folder is listed a moment before its name is.
        while snap.entries.contains(where: { $0.role == "Row" && $0.label.isEmpty && $0.text.hasSuffix("*selected") }) && CACurrentMediaTime() - start < 1 { Thread.sleep(forTimeInterval: 0.05); snap = read() }
        // A menu that was just used takes a moment to fade out.
        while snap.entries.contains(where: { $0.text == "# open menu" }) && menuPressed && CACurrentMediaTime() - start < 0.6 { Thread.sleep(forTimeInterval: 0.05); snap = read() }
        // Only input can have a late effect, like a file turning up after a paste.
        // A wait or assertion has already waited for its own condition.
        let giveUp = start + (commanded ? 1.6 : 0.5)
        while acted && !waitedInVain && diff(before, snap, afterClick: afterClick).isEmpty && CACurrentMediaTime() < giveUp {
            napUntilChange(pid, since: snap.takenAt, atMost: min(0.05, max(0.001, giveUp - CACurrentMediaTime())), quiet: 0.025)
            if lastChange(pid) > snap.takenAt || CACurrentMediaTime() - start > 0.4 { snap = read() }
        }
        return snap
    }
}

/// Returns once the app has been quiet for 25 ms (or right away-ish if it sends no notifications).
func waitQuiet(_ pid: pid_t, atMost limit: Double) {
    guard watch(pid) else { Thread.sleep(forTimeInterval: 0.05); return }
    let start = CACurrentMediaTime()
    while true {
        // Sleep to the moment that can be the answer, not past it.
        let due = max(start + 0.016, lastChange(pid) + 0.0255), now = CACurrentMediaTime()
        if now >= due || now - start >= limit { return }
        Thread.sleep(forTimeInterval: max(0.0005, min(due, start + limit) - now))
    }
}

/// A pause between two reads that ends early once the app reports a change after `since`.
/// `quiet`: and has then been still for that long, so a change that is half done is not read.
func napUntilChange(_ pid: pid_t, since: CFTimeInterval, atMost limit: Double, atLeast least: Double = 0, quiet: Double = 0) {
    let start = CACurrentMediaTime()
    while true {
        let now = CACurrentMediaTime(), last = lastChange(pid)
        if now - start >= limit || now - start >= least && last > since && now - last >= quiet { return }
        Thread.sleep(forTimeInterval: max(0.0005, min(0.004, start + limit - now)))
    }
}
