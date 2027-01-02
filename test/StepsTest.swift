#sourceLocation(file: "StepsTest.swift", line: 3)
// Compiled behind Act by steps-test.sh. The page is made up: every accessibility call and every input ends here.
final class El {
    static var all: [ElementKey: El] = [:]
    static var next: pid_t = 900_000
    let element: AXUIElement
    var role: String, label: String, value = "", children: [El] = [], gone = false
    weak var parent: El?
    var press: (() -> Void)?, selected: Bool?, help: String?, address: URL?
    var area = CGRect(x: 10, y: 10, width: 100, height: 20)
    init(_ role: String, _ label: String = "", value: String = "", _ children: [El] = []) {
        El.next += 1
        element = AXUIElementCreateApplication(El.next)  // only a token: nothing is asked of it
        self.role = role; self.label = label; self.value = value
        El.all[ElementKey(element)] = self
        children.forEach(add)
    }
    func add(_ n: El) { n.parent = self; children.append(n) }
    func remove() { parent?.children.removeAll { $0 === self }; forget() }
    private func forget() { gone = true; children.forEach { $0.forget() } }
    /// What a page that redraws does: another element in the same place.
    @discardableResult func replace(with n: El) -> El {
        let up = parent!, at = up.children.firstIndex { $0 === self }!
        n.parent = up; up.children[at] = n; forget()
        return n
    }
}

func AXUIElementCopyAttributeValue(_ e: AXUIElement, _ name: CFString, _ out: UnsafeMutablePointer<CFTypeRef?>) -> AXError {
    guard let n = El.all[ElementKey(e)] else {
        guard name as String == kAXFocusedUIElementAttribute, let holder else { return .noValue }
        out.pointee = holder.element
        return .success
    }
    if n.gone { return .invalidUIElement }
    var area = n.area
    switch name as String {
    case "AXURL" where n.address != nil: out.pointee = n.address! as CFURL
    case kAXHelpAttribute where n.help != nil: out.pointee = n.help! as CFString
    case kAXRoleAttribute: out.pointee = ("AX" + n.role) as CFString
    case kAXTitleAttribute: out.pointee = n.label as CFString
    case kAXValueAttribute: out.pointee = n.value as CFString
    case kAXEnabledAttribute: out.pointee = kCFBooleanTrue
    case kAXFocusedAttribute: out.pointee = (n.role == "TextField") as CFBoolean
    case kAXSelectedAttribute: guard let on = n.selected else { return .noValue }; out.pointee = on as CFBoolean
    case kAXWindowAttribute:
        var up = n.parent
        while let p = up, p.role != "Window" { up = p.parent }
        guard let up else { return .noValue }; out.pointee = up.element
    case kAXParentAttribute: guard let p = n.parent else { return .noValue }; out.pointee = p.element
    case kAXChildrenAttribute: out.pointee = n.children.map(\.element) as CFArray
    case kAXPositionAttribute: out.pointee = AXValueCreate(.cgPoint, &area.origin)!
    case kAXSizeAttribute: out.pointee = AXValueCreate(.cgSize, &area.size)!
    default: return .noValue
    }
    return .success
}
func AXUIElementPerformAction(_ e: AXUIElement, _ action: CFString) -> AXError {
    guard let n = El.all[ElementKey(e)], !n.gone else { return .invalidUIElement }
    n.press?()
    return .success
}
func AXUIElementCopyActionNames(_ e: AXUIElement, _ out: UnsafeMutablePointer<CFArray?>) -> AXError {
    out.pointee = (El.all[ElementKey(e)]?.press == nil ? [] : [kAXPressAction]) as CFArray
    return .success
}
func AXUIElementSetAttributeValue(_ e: AXUIElement, _ name: CFString, _ value: CFTypeRef) -> AXError {
    guard let n = El.all[ElementKey(e)], n.role == "TextField", name as String == kAXValueAttribute, let text = value as? String else { return .failure }
    n.value = text
    return .success
}
func AXUIElementIsAttributeSettable(_ e: AXUIElement, _ name: CFString, _ out: UnsafeMutablePointer<DarwinBoolean>) -> AXError { out.pointee = DarwinBoolean(El.all[ElementKey(e)]?.role == "Cell" && El.all[ElementKey(e)]?.press != nil); return .success }
func AXUIElementSetMessagingTimeout(_ e: AXUIElement, _ seconds: Float) -> AXError { .success }
func AXUIElementCopyElementAtPosition(_ app: AXUIElement, _ x: Float, _ y: Float, _ out: UnsafeMutablePointer<AXUIElement?>) -> AXError {
    func under(_ n: El) -> El? { n.children.lazy.compactMap(under).first ?? (n.role == "Cell" && n.area.contains(CGPoint(x: Double(x), y: Double(y))) ? n : nil) }
    guard let n = under(page) else { return .noValue }
    out.pointee = n.element
    return .success
}

func hasQuit(_ app: NSRunningApplication) -> Bool { false }
func waitQuiet(_ pid: pid_t, atMost limit: Double) {}
func syncEvents() {}
func beforeMenu() throws {}
func post(_ event: CGEvent?, _ pid: pid_t) { fatalError("input from a test") }
func postKey(_ code: CGKeyCode, _ flags: CGEventFlags, _ to: (pid: pid_t, window: UInt32), chars: String? = nil) { fatalError("input from a test") }
func clickAt(_ p: CGPoint, _ pid: pid_t, right: Bool = false, count: Int = 1, flags: CGEventFlags = []) { fatalError("a click on the screen from a test") }
@discardableResult func pressKey(_ combo: String, _ pid: pid_t, keys: Bool) throws -> String? { guard let keyboard else { fatalError("a key from a test: \(combo)") }; keyboard(combo); return nil }
func typeText(_ s: String, _ pid: pid_t, keys: Bool) { typeKeys(s, pid) }
func typeKeys(_ s: String, _ pid: pid_t) { guard let keyboard else { fatalError("typing from a test") }; s.forEach { keyboard(String($0)) } }
var keyboard: ((String) -> Void)?, holder: El?

var page = El("WebArea")
var outer = El("Group")

extension Act {
    @discardableResult
    fileprivate func read(_ options: ReadOptions = ReadOptions()) -> Snapshot {
        let snap = Snapshot()
        func show(_ n: El) {
            if n.role == "Group", !n.label.isEmpty { snap.entries.append(Entry(id: "", text: "Group \"\(n.label)\"", role: "Group", label: n.label, target: .element(n.element))) }
            if n.role == "Row", !n.label.isEmpty { snap.entries.append(Entry(id: "", text: "Row[r\((n.parent?.children.firstIndex { $0 === n } ?? 0) + 1)] \"\(n.label)\"", role: "Row", label: n.label, target: .element(n.element), cells: n.children.map(\.element))) }
            if n.address != nil { snap.entries.append(Entry(id: "", text: "WebArea", role: "WebArea", target: .element(n.element))) }
            if !["Group", "WebArea", "Window", "Menu", "Row"].contains(n.role) {
                var line = "\(n.role) \"\(n.label)\""
                if toggles.contains(n.role) { line += n.value == "1" ? " on" : n.value == "0" ? " off" : "" }
                else if !n.value.isEmpty { line += " = \"\(n.value)\"" }
                snap.entries.append(Entry(id: "", text: line, role: n.role, label: n.label, target: .element(n.element), value: n.value))
            }
            n.children.forEach(show)
        }
        show(outer)
        assignIds(snap, memory(NSRunningApplication.current.processIdentifier))
        return snap
    }
}

var failures = 0, checks = 0
func check(_ name: String, _ ok: Bool, _ detail: String = "") {
    checks += 1
    if !ok { failures += 1 }
    print(ok ? "PASS" : "FAIL", name, ok ? "" : detail)
}

/// A fresh page under a window, and one act on it. `first` is read before, as a model does.
final class Run {
    let act = Act(.current)
    var error = "", held = ""
    init(_ build: (El) -> Void) {
        let mem = memory(NSRunningApplication.current.processIdentifier)
        mem.latest = nil; mem.targets = [:]; mem.idOf = [:]; mem.nextId = 0; mem.list = nil; mem.heldRow = nil; mem.window = nil
        page = El("WebArea"); outer = El("Group", "", [page])
        _ = El("Window", "", [outer])
        build(page)
        act.read()
    }
    func id(_ label: String, _ at: Int = 0) -> String { memory(NSRunningApplication.current.processIdentifier).latest!.entries.filter { $0.label == label }.dropFirst(at).first?.id ?? "e0" }
    @discardableResult
    func go(_ steps: [[String: Any]], guarded: Bool = true, allow: String? = nil) -> Bool {
        var meta: [String: Any] = ["data": true]
        if guarded { meta["stop_before"] = "^(delete|send|pay)" }
        if let allow { meta["allow"] = allow }
        Session.current.host = try! Host(["cu": meta])
        error = ""; held = ""
        do {
            let steps = try steps.map { try Step($0) }
            act.noteExpected(steps)
            for s in steps { try act.run(s); Session.current.host!.ran += 1 }
        } catch let e as NeedsYes { held = e.label } catch let e { error = "\(e)" }
        act.leave()
        return error.isEmpty && held.isEmpty
    }
}

// MARK: A page that draws its buttons again after every press

/// A basket as a shop draws it: a press puts new elements where the button and the count were. `then` changes the page after the first press.
final class Basket {
    var presses: [String] = [], count = 3, words = "Green tea", name = "One less Green tea"
    let list = El("Group")
    var then: ((Basket) -> Void)?
    var extra: [El] = []
    var first = false  // something else now stands before the button

    func draw() {
        list.children.forEach { $0.remove() }
        let less = El("Button", name)
        less.press = { [unowned self, unowned less] in
            presses.append(less.label); count -= 1
            if presses.count == 1 { then?(self) }
            draw()
        }
        if first { list.add(El("Button", "Undo")) }
        var all = [El("StaticText", words)]
        if !name.isEmpty { all.append(less) }
        (all + [El("StaticText", "\(count)"), El("Button", "One more")] + extra).forEach(list.add)
    }
}

func repeats() {
    func run(_ guarded: Bool = true, by: String? = nil, name: String = "One less Green tea", _ then: ((Basket) -> Void)? = nil) -> (Basket, Run, Bool) {
        let b = Basket()
        b.name = name
        b.then = then
        let r = Run { b.draw(); $0.add(El("List", "", [b.list])) }
        let ok = r.go([["click": by ?? r.id(name), "times": 2]], guarded: guarded)
        return (b, r, ok)
    }
    for (what, guarded, by) in [("asking", true, nil), ("free", false, nil), ("by name", true, "One less Green tea")] as [(String, Bool, String?)] {
        let (b, r, ok) = run(guarded, by: by)
        check("repeat: two presses on a button drawn again, \(what)", ok && b.presses.count == 2 && b.count == 1, "\(r.error) \(b.presses)")
    }
    let refusals: [(String, (Basket) -> Void)] = [
        ("it became another thing", { $0.name = "Pay now" }),
        ("only a longer name is left", { $0.name = "One less Green tea for good" }),
        ("it is gone", { $0.name = "" }),
        ("there are two of it", { $0.extra = [El("Button", "One less Green tea")] }),
        ("the row is about something else", { $0.words = "Black tea" }),
        ("it moved within its row", { $0.first = true }),
    ]
    for (what, change) in refusals {
        for guarded in [true, false] {
            let (b, r, ok) = run(guarded, change)
            check("repeat: one press only when \(what) (\(guarded ? "asking" : "free"))", !ok && b.presses.count == 1, "\(r.held) \(r.error) \(b.presses)")
        }
    }
    for name in ["Delete one", "Send one", "Post again", "Submit again", "Pay 5"] {
        let (b, r, _) = run(false, name: name)
        check("repeat: \"\(name)\" is never followed", b.presses.count == 1, "\(r.error) \(b.presses)")
    }
}

// MARK: Several rows with the same button

func rows() {
    var log: [String] = []
    func inbox(_ page: El) {
        var names = ["Prize", "Library", "Doctor", "Fortune"]
        let list = El("Group")
        func draw() {
            list.children.forEach { $0.remove() }
            for name in names {
                list.add(El("Heading", name))
                let b = El("Button", "Delete")
                b.press = { log.append(name); names.removeAll { $0 == name }; draw() }
                list.add(b)
            }
        }
        draw()
        page.add(list)
    }
    let r = Run(inbox)
    let first = r.id("Delete", 0), last = r.id("Delete", 3)
    let ok = r.go([["click": first], ["click": last]], allow: "Delete")
    check("rows: a second Delete among alike ones is refused after the redraw", !ok && log == ["Prize"], "\(r.held) \(r.error) \(log)")
}

// MARK: A select on a WebKit page: its menu opens beside the web view, and a second press closes it

func select(_ log: @escaping (String) -> Void, options: [String] = ["Standard", "Extra large", "Delete all"]) -> El {
    let button = El("PopUpButton", "Text size", value: options[0])
    var menu: El?
    button.press = {
        log("popup")
        if let open = menu, !open.gone { open.remove(); return }
        let items = options.map { title -> El in
            let item = El("MenuItem", title)
            item.press = { log(title); button.value = title; menu?.remove() }
            return item
        }
        menu = El("Menu", "", items)
        outer.add(menu!)
    }
    return button
}

func popups() {
    var log: [String] = []
    var field = El("Group")
    var r = Run { field = select({ log.append($0) }); $0.add(field) }
    var ok = r.go([["set": r.id("Text size"), "value": "Extra large"]])
    check("popup: set chooses from the menu beside the page", ok && field.value == "Extra large" && log == ["popup", "Extra large"], "\(r.error) \(log)")

    log = []
    r = Run { field = select({ log.append($0) }); $0.add(field) }
    ok = r.go([["click": r.id("Text size")], ["click": "Extra large"]])
    check("popup: click it and then the option in one act", ok && field.value == "Extra large" && log == ["popup", "Extra large"], "\(r.error) \(log)")

    log = []
    r = Run { field = select({ log.append($0) }); $0.add(field) }
    ok = r.go([["click": r.id("Text size")]])
    r.act.read()
    check("popup: a click leaves it open", ok && log == ["popup"], "\(r.error) \(log)")
    ok = r.go([["click": r.id("Extra large")]])
    check("popup: the option by id in the next act", ok && field.value == "Extra large" && log == ["popup", "Extra large"], "\(r.error) \(log)")

    let printers = ["Ask me", "Kitchen printer, ready", "Hall printer, ready", "Hall printer, old"]
    for (said, got) in [("Kitchen", "Kitchen printer, ready"), ("Kit", nil), ("Hall printer", nil)] as [(String, String?)] {
        log = []
        r = Run { field = select({ log.append($0) }, options: printers); $0.add(field) }
        ok = r.go([["set": r.id("Text size"), "value": said]])
        check("popup: the start of one option, \(said)", ok == (got != nil) && field.value == got ?? "Ask me", "\(r.error) \(log)")
    }

    log = []
    r = Run { field = select({ log.append($0) }); $0.add(field) }
    ok = r.go([["click": r.id("Text size")], ["click": "Delete all"]])
    check("popup: a risky option still asks first", !ok && r.held == "Delete all" && log == ["popup"] && field.value == "Standard", "\(r.held) \(r.error) \(log)")
    ok = r.go([["click": "Delete all"]], allow: "Delete all")
    check("popup: and is chosen after the yes", ok && field.value == "Delete all" && log == ["popup", "Delete all"], "\(r.held) \(r.error) \(log)")
}

// MARK: A checkbox that the page draws again

func toggle(_ log: @escaping () -> Void, shows: String = "1", label: String = "Joan", twin: Bool = false, away: Bool = false) -> El {
    let box = El("CheckBox", "Joan", value: "0")
    box.press = { [unowned box] in
        log()
        if away { box.remove(); return }
        let new = box.replace(with: El("CheckBox", label, value: shows))
        if twin { new.parent!.add(El("CheckBox", label, value: shows)) }
    }
    return box
}

func toggled() throws {
    var presses = 0
    var r = Run { $0.add(toggle({ presses += 1 })); $0.add(El("CheckBox", "Edith", value: "0")) }
    var id = r.id("Joan")
    var ok = r.go([["set": id, "value": true], ["expect": id, "value": "on", "timeout": 0]])
    check("checkbox: confirmed on the one drawn again, and the id stays", ok && presses == 1, r.error)
    check("checkbox: the final view confirms it", r.act.confirmsSettings([try Step(["set": id, "value": true])], in: r.act.read()))
    for (name, build) in [("still off", { toggle({ presses += 1 }, shows: "0") }), ("renamed", { toggle({ presses += 1 }, label: "Send to all") }),
                          ("two alike", { toggle({ presses += 1 }, twin: true) }), ("gone", { toggle({ presses += 1 }, away: true) })] {
        presses = 0
        r = Run { $0.add(build()) }
        id = r.id("Joan")
        ok = r.go([["set": id, "value": true]])
        check("checkbox: \(name) after the redraw is a failure, pressed once", !ok && presses == 1, "\(presses) \(r.error)")
    }
    r = Run { $0.add(El("CheckBox", "Joan", value: "1")) }
    ok = r.go([["expect": r.id("Joan"), "value": "on", "timeout": 0]])
    check("checkbox: \"on\" matches 1", ok, r.error)
}

// MARK: A table cell

func cells() {
    let field = El("TextField", "", value: "old")
    let r = Run { $0.add(El("Row", "", [El("Cell", "", [field])])) }
    let mem = memory(NSRunningApplication.current.processIdentifier)
    mem.targets["e99"] = Entry(id: "e99", text: "Row", role: "Row", target: .element(field.parent!.parent!.element), cells: [field.parent!.element])
    let ok = r.go([["set": "e99c1", "value": "new"]])
    check("cell: a cell with a field in it takes the field's value", ok && field.value == "new", r.error)
    for (name, kind, want) in [("fills two", "sheet", ["48", "62.50"]), ("a page that says what it was before", "note", ["148", "26.50"]), ("a page that keeps another number", "clamp", ["148", "26.50"]), ("a list of mail gets no keys", "mail", ["", "26.50"]), ("a grid that does nothing gets one key", "deaf", ["", "26.50"])] {
        var values = ["", "26.50"], chosen = -1, editing: String?, keys: [String] = []
        let holder0 = El("Group"); var grid = El("Table")
        func draw() {
            grid.remove(); grid = El("Table")
            for i in 0..<2 {
                let shown = i == chosen && editing != nil ? editing! + "|" : values[i]
                let cell = El("Cell", "C\(i + 3), \(shown.isEmpty ? "empty" : shown)")
                cell.area.origin.y = Double(10 + 40 * i); cell.area.size.width += Double(10 * shown.count)
                if kind != "mail" { cell.selected = i == chosen }
                if kind == "note" { cell.add(El("StaticText", "Previous value: 48")); cell.add(El("StaticText", "48")) }
                cell.press = { chosen = i; draw() }
                grid.add(El("Row", "", [cell]))
            }
            holder0.add(grid)
        }
        let r = Run { outer.add(El("Group", "", ["Back", "Forward", "Reload page"].map { El("Button", $0) })); draw(); $0.add(holder0) }
        holder = page
        keyboard = { k in
            keys.append(k)
            if kind == "deaf" { return }
            if k == "return" { values[chosen] = kind == "clamp" || kind == "note" ? "148" : editing ?? values[chosen]; editing = nil; chosen += 1 } else { editing = (editing ?? "") + k }
            draw()
        }
        let steps = [["set": r.id("C3, empty"), "value": "48"], ["set": r.id("C4, 26.50"), "value": "62.50"]]
        if kind == "clamp" || kind == "note" {
            let went = r.go([steps[0]])
            check("grid: \(name) is told", went && values == want && r.act.notes.contains { $0.contains("148") }, "\(r.error) \(r.act.notes)")
            keyboard = nil; holder = nil
            continue
        }
        let ok = r.go(steps)
        if kind == "sheet" {
            let asked = try! steps.map { try Step($0) }
            check("grid: the final view confirms it", r.act.confirmsSettings(asked, in: r.act.read()))
            values[0] = "148"; draw()
            check("grid: and not once the page changed it", !r.act.confirmsSettings(asked, in: r.act.read()))
            values[0] = "48"
        }
        keyboard = nil; holder = nil
        check("grid: \(name)", values == want && ok == (kind == "sheet") && keys.count == ["sheet": 9, "mail": 0, "deaf": 1][kind]! && r.held.isEmpty, "\(r.error) \(r.held) \(values) \(keys)")
    }
    let bare = El("Cell")
    let s = Run { $0.add(bare) }
    mem.targets["e99"] = Entry(id: "e99", text: "Row", role: "Row", target: .element(bare.element), cells: [bare.element])
    s.go([["set": "e99c1", "value": "48"]])
    check("cell: a drawn grid cell with no field is still refused", s.error == "value not settable; try click + type", s.error)
}

/// The number beside a button, drawn again by every press. It is the expected one only in its own place.
func counted() {
    for (name, then, want) in [
        ("the number drawn in its place", { _ in }, true),
        ("another product stands there", { $0.words = "Coffee" }, false),
        ("the number stays wrong", { $0.count += 5 }, false),
    ] as [(String, (Basket) -> Void, Bool)] {
        let b = Basket()
        b.name = "One less"
        b.then = then
        let r = Run { b.draw(); $0.add(El("List", "", [b.list])); $0.add(El("StaticText", "1")) }
        let ok = r.go([["click": r.id("One less")], ["expect": r.id("3"), "value": "2", "timeout": 0.2]])
        check("expect: \(name)", ok == want && b.presses.count == 1, "\(r.error) \(b.count)")
    }
}

// MARK: The same words on something else

func others() throws {
    func row(_ value: String) -> (El, El) { let f = El("TextField", "", value: value); return (El("Row", "Sam | 10", [El("Cell", "", [f])]), f) }
    for twin in [true, false] {
        let (a, first) = row("10"), (b, second) = row("10")
        var r = Run { $0.add(a); if twin { $0.add(b) } }
        let id = r.id("Sam | 10")
        if twin { a.remove() } else { a.replace(with: b) }
        _ = r.act.read()
        let ok = r.go([["set": id + "c1", "value": "90"]])
        check(twin ? "rows: one of two alike is gone, the other is left alone" : "rows: the only one of its words is found again", ok != twin && first.value == "10" && second.value == (twin ? "10" : "90"), r.error)
        _ = r; r = Run { _ in }
    }
    for (what, then, count) in [("another product, in no list", { $0.words = "Coffee"; $0.count = 10 }, 1), ("the same product, in no list", { _ in }, 2), ("another order", { $0.words = "Order 456" }, 1)] as [(String, (Basket) -> Void, Int)] {
        let b = Basket()
        b.name = "One less"; b.then = then
        if what == "another order" { b.words = "Order 123" }
        let r = Run { b.draw(); $0.add(b.list) }
        r.go([["click": r.id("One less"), "times": 2]])
        check("repeat: \(what)", b.presses.count == count, "\(r.error) \(b.presses)")
    }
    for (what, words, want) in [("another order", "Order 456", false), ("the same order", "Order 123", true)] {
        let b = Basket()
        b.name = "One less"; b.words = "Order 123"
        b.then = { $0.words = words; $0.count = 2 }
        let r = Run { b.draw(); $0.add(El("List", "", [b.list])) }
        let ok = r.go([["click": r.id("One less")], ["expect": r.id("3"), "value": "2", "timeout": 0.2]])
        check("expect: the number of \(what)", ok == want, r.error)
    }
    for (was, now, want) in [("Alice", "Bob", false), ("May", "June", false), ("Order 123", "Order 456", false), ("Alice", "Alice", true), ("Off", "On", false)] {
        let title = El("Heading", was), box = El("CheckBox", "Notifications", value: "0")
        box.press = { title.label = now; box.replace(with: El("CheckBox", "Notifications", value: "1")) }
        let r = Run { $0.add(title); $0.add(box) }
        check("checkbox: drawn again, \(was) then \(now)", r.go([["set": r.id("Notifications"), "value": true]]) == want, r.error)
    }
    // What the press may change beside itself, and what means it is another thing by now.
    let (group, row1, row2) = (El("Group"), row("10"), row("10"))
    let three = row("10")
    let r = Run { $0.add(group); $0.add(row1.0); $0.add(row2.0) }
    let id = r.id("Sam | 10")
    row1.0.remove(); row2.0.replace(with: three.0); r.act.read()
    check("rows: one of two alike is gone and the other drawn again", !r.go([["set": id + "c1", "value": "90"]]) && three.1.value == "10", r.error)
    // A button that is drawn again is followed past numbers only. One that stays is itself, whatever changes beside it.
    for (mode, was, now, presses) in [("plain", "Green tea", "Coffee", 1), ("link", "Green tea", "Coffee", 1), ("nested", "Green tea", "Coffee", 1), ("long page", "Green tea", "Coffee", 1), ("group", "Green tea", "Coffee", 1),
                                      ("separate", "Green tea", "Coffee", 1), ("item", "Item 123", "Item 456", 1), ("size", "128 GB", "256 GB", 1), ("value", "Alice", "Bob", 1), ("month", "January", "February", 1), ("sign", "+", "−", 1),
                                      ("count", "3", "2", 2), ("price", "$9.00", "$6.00", 2), ("degrees", "20.5°", "21", 2), ("separate count", "3", "2", 2), ("stays", "Green tea", "Coffee", 2), ("stays, separate", "January", "February", 2)] {
        var log = [String]()
        let name = mode == "value" ? El("TextField", "Name", value: was) : El(mode == "link" ? "Link" : "Heading", was), all = El("Group", mode == "group" ? was : ""), inner = El("Group")
        if mode == "long page" { for _ in 0..<300 { all.add(El("StaticText", "x")) } }
        if mode != "group" { all.add(name) }
        if mode == "nested" { inner.add(El("StaticText", "Quantity")); all.add(inner) }
        func button() -> El {
            let b = El("Button", "One less")
            b.press = { log.append(name.label); if mode == "value" { name.value = now } else { name.label = now }; if mode == "group" { all.label = now }; if !mode.hasPrefix("stays") { b.replace(with: button()) } }
            return b
        }
        (mode == "nested" ? inner : all).add(button())
        let r = Run { $0.add(all) }, id = r.id("One less")
        r.go(mode.contains("separate") ? [["click": id], ["click": id]] : [["click": id, "times": 2]])
        check("repeat: \(was) then \(now), \(mode)", log.count == presses, "\(r.error) \(log)")
    }
    for (other, want) in [("Bob", false), ("Alice", true)] {
        let who = El("TextField", "Name", value: "Alice"), limit = El("TextField", "Limit", value: "10"), note = El("TextField", "Note", value: "")
        let r = Run { $0.add(who); $0.add(limit); $0.add(note) }
        let steps: [[String: Any]] = [["set": r.id("Limit"), "value": "90"], ["set": r.id("Note"), "value": "hi"]]
        r.go(steps)
        who.value = other; limit.replace(with: El("TextField", "Limit", value: "90"))
        check("field: drawn again for \(other)", r.act.confirmsSettings(try steps.map { try Step($0) }, in: r.act.read()) == want, r.error)
        let name = El("TextField", "Name", value: "Alice"), count = El("StaticText", "3"), less = El("Button", "Decrease")
        less.press = { name.value = other; count.replace(with: El("StaticText", "2")) }
        let e = Run { $0.add(name); $0.add(count); $0.add(less) }
        check("expect: with \(other) in the name field", e.go([["click": e.id("Decrease")], ["expect": e.id("3"), "value": "2", "timeout": 0.2]]) == want, e.error)
    }
    var moves = 0
    let cart = El("List"), saved = El("List")
    func item() -> El { let b = El("Button", "Move"); let g = El("Group", "", [El("StaticText", "Green tea"), b]); b.press = { moves += 1; g.remove(); (moves % 2 == 1 ? saved : cart).add(item()) }; return g }
    let l = Run { cart.add(item()); $0.add(cart); $0.add(saved) }
    l.go([["click": l.id("Move"), "times": 2]])
    check("repeat: not followed into another list", moves == 1, l.error)
    let (x, y, z, w) = (row("10"), row("10"), row("10"), row("10"))
    let q = Run { $0.add(x.0); $0.add(y.0) }, old = q.id("Sam | 10")
    x.0.remove(); y.0.replace(with: z.0); page.add(w.0); q.act.read()
    check("rows: two alike, one gone, one new", !q.go([["set": old + "c1", "value": "90"]]) && z.1.value == "10" && w.1.value == "10", q.error)
    for (what, build, asks) in [("Send beside the page", { outer.add(El("Button", "Send")) }, true), ("the browser's own Forward", { outer.add(El("Group", "", ["Back", "Forward", "Reload page"].map { El("Button", $0) })) }, false),
                                ("the browser's own Forward in a window with other buttons", { outer.add(El("Group", "", ["Back", "Forward", "Reload page", "close button", ""].map { El("Button", $0) })) }, false),
                                ("Forward among a mail's buttons", { outer.add(El("Group", "", ["Back", "Reply", "Forward", "Reload"].map { El("Button", $0) })) }, true),
                                ("Forward with help that says it sends", { let f = El("Button", "Forward"); f.help = "Send message to another recipient"; outer.add(El("Group", "", [El("Button", "Back"), f, El("Button", "Reload")])) }, true),
                                ("Forward for a message", { outer.add(El("Group", "", ["Reply", "Forward"].map { El("Button", $0) })) }, true)] as [(String, () -> Void, Bool)] {
        let field = El("TextField", "Message")
        let r = Run { $0.add(field); build() }
        Session.current.host = try! Host(["cu": ["data": true, "stop_before": "^(delete|send|pay|forward)"]])
        holder = field
        var asked = false
        do { try r.act.beforeReturn() } catch is NeedsYes { asked = true }
        holder = nil
        check("return: \(what)", asked == asks)
    }
}
extension Act { func beforeReturn() throws { try askBeforeKey("return") } }

/// Last, as a stopped run stays stopped.
func stopped() {
    let b = Basket()
    b.then = { _ in Session.current.cancel("run") }
    let r = Run { b.draw(); $0.add(b.list) }
    let ok = r.go([["click": r.id("One less Green tea"), "times": 2]])
    check("repeat: Stop between two presses stops", !ok && b.presses.count == 1, "\(r.error) \(b.presses)")
}

/// Found by an independent reader of the rule.
func swapped() throws {
    do {
        let old = El("Button","→"), next = El("Button","→")
        old.help = "Next page"; next.help = "Submit application"
        var log = [String]()
        old.press = { log.append("next"); old.replace(with: next) }; next.press = { log.append("submit") }
        let r = Run { $0.add(old) }
        r.go([["click": r.id("→"), "times": 2]])
        check("repeat: not into a Submit", log == ["next"], "\(log) \(r.error)")
    }
    do {
        let go = El("Button", "Update"), field = El("TextField","Billing",value:"Pending")
        go.press = { field.replace(with: El("TextField","Shipping",value:"Approved")) }
        let r = Run { $0.add(go); $0.add(field) }
        check("expect: not of another field", !r.go([["click":r.id("Update")],["expect":r.id("Billing"),"value":"Approved","timeout":0]]))
    }
    for numeric in [true, false] {
        let first = El("Button", numeric ? "10:00" : "Reserve", value: numeric ? "" : "Morning")
        let next = El("Button", numeric ? "14:00" : "Reserve", value: numeric ? "" : "Evening")
        var log = [String]()
        first.press = { log.append("morning"); first.replace(with: next) }
        next.press = { log.append("evening") }
        let r = Run { $0.add(first) }
        r.go([["click": r.id(first.label), "times": 2]])
        check(numeric ? "repeat: 10:00 is not 14:00" : "repeat: another value on the button", log == ["morning"], "\(log) \(r.error)")
    }
    let first = El("StaticText", "#4521"), second = El("StaticText", "#9999")
    let limit = El("TextField", "Limit", value: "10"), other = El("TextField", "Limit", value: "90")
    let r = Run { $0.add(first); $0.add(limit); $0.add(second); $0.add(other) }
    let steps: [[String: Any]] = [["set": r.id("Limit"), "value": "90"]]
    let ok = r.go(steps)
    check("field: takes the value", ok && limit.value == "90", r.error)
    first.replace(with: El("StaticText", "#9999")); limit.replace(with: El("TextField", "Limit", value: "90"))
    second.replace(with: El("StaticText", "#4521")); other.replace(with: El("TextField", "Limit", value: "10"))
    check("field: another order has that value", !r.act.confirmsSettings(try steps.map { try Step($0) }, in: r.act.read()))
    for (other, outer) in [("record/1", ""), ("record/2", ""), ("record/1", "https://a.test/"), ("record/2", "https://a.test/")] {
        let limit = El("TextField", "Limit", value: "10")
        let form = El("WebArea", "", [limit])
        form.address = URL(string: "https://a.test/record/1")
        let r = Run { $0.address = URL(string: outer); $0.add(form) }
        let steps: [[String: Any]] = [["set": r.id("Limit"), "value": "90"]]
        r.go(steps)
        let now = El("WebArea", "", [El("TextField", "Limit", value: "90")])
        now.address = URL(string: "https://a.test/" + other); form.replace(with: now)
        check("field: drawn again on \(other)\(outer.isEmpty ? "" : ", within a page")", r.act.confirmsSettings(try steps.map { try Step($0) }, in: r.act.read()) == (other == "record/1"), r.error)
    }
    let field = El("TextField", "Recipient")
    let mail = Run { $0.add(field); outer.add(El("Toolbar", "Message", [El("Button","Back"), El("MenuButton","Reply"), El("Button","Forward"), El("Button","Reload"), El("Button","Archive")])) }
    Session.current.host = try! Host(["cu": ["data": true, "stop_before": "^(delete|send|pay|forward)"]])
    holder = field
    var asked = false
    do { try mail.act.beforeReturn() } catch is NeedsYes { asked = true }
    holder = nil
    check("return: Forward beside a mail's Reply menu", asked)
}

@main
enum StepsTest {
    static func main() throws {
        setbuf(stdout, nil)
        let session = Session(id: 1, name: "offline")
        try session.use {
            session.begin("run")
            defer { session.end() }
            popups(); try toggled(); cells(); repeats(); counted(); rows(); try others(); try swapped(); stopped()
        }
        print("\(checks - failures)/\(checks) step checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
