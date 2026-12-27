// cu-core: fast computer use for agents on macOS.
//
// This copy is built into Flick and runs as `cu mcp` over stdio, one process per caller.
import AppKit
import ApplicationServices
import Foundation
import ScreenCaptureKit
import Vision
import Darwin

// MARK: - Small helpers

/// First, because this file's globals are set in the order they are written and others look things up in it.
let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)

struct CUError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

func json(_ object: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    return String(decoding: data, as: UTF8.self)
}

func attr(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

/// Fresh list of GUI apps. NSWorkspace.runningApplications is a cache that a
/// daemon never sees refreshed, so ask the kernel for pids instead.
func liveApps() -> [NSRunningApplication] {
    var pids = [pid_t](repeating: 0, count: 4096)
    let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
    return pids.prefix(max(0, Int(n))).compactMap { pid in
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid), app.bundleIdentifier != nil else { return nil }
        return app
    }
}

var appCache: [String: NSRunningApplication] = [:]

func runningApp(_ query: String) -> NSRunningApplication? {
    if let pid = Int32(query) { return NSRunningApplication(processIdentifier: pid) }
    // Same name again (the common case): ~0 ms instead of a ~15 ms pid scan.
    if let cached = appCache[query], !cached.isTerminated { return cached }
    let apps = liveApps()
    let q = query.lowercased()
    let found = apps.first { $0.bundleIdentifier?.lowercased() == q }
        ?? apps.first { ($0.localizedName ?? "").lowercased() == q }
        ?? apps.first { $0.bundleURL?.deletingPathExtension().lastPathComponent.lowercased() == q }  // "Visual Studio Code" -> Code
        ?? apps.first { $0.activationPolicy == .regular && ($0.localizedName ?? "").lowercased().contains(q) }
    appCache[query] = found
    return found
}

func appFor(_ args: [String: Any]) throws -> NSRunningApplication {
    let name = args["app"] as? String ?? ""
    guard !name.isEmpty else { throw CUError("which app? (see apps)") }
    if let app = runningApp(name) { return app }
    // Nowhere to open it from: it may be starting right now, and has no name yet for its first moments.
    if findApp(name) == nil, settled(within: 1, { runningApp(name) != nil }), let app = runningApp(name) { return app }
    // Not running: open it in the background rather than making the agent call open first.
    _ = try openApp(["app": name])
    guard let app = runningApp(name) else { throw CUError("\"\(name)\" did not start") }
    return app
}

func frame(_ element: AXUIElement) -> CGRect? {
    guard let p = attr(element, kAXPositionAttribute), let s = attr(element, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point)
    AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}

// MARK: - Snapshot

/// What an id points at: an AX element, or a screen point from text recognition.
enum Target { case element(AXUIElement), point(CGPoint) }

final class Snapshot {
    var lines: [String] = []        // printed lines, with ids
    var keys: [String] = []         // same lines without ids, for diffing
    var targets: [String: Target] = [:]
    var hidden = 0                  // elements past maxLines
    var partial = false             // app too slow to read in time
    var windowed = false            // a long table was read around the rows on screen
    var lists: [[AXUIElement]] = [] // all rows of such tables, to look a name up in
    var menu = false                // a menu hangs open somewhere in it
    var busy = false                // a spinner / indeterminate progress bar is showing
}

var latest: [pid_t: Snapshot] = [:]
var manualAXDone = Set<pid_t>()
// Stable ids: an element that looks the same as in the last read keeps its id,
// so an agent can keep acting on ids it already has after the screen changes.
var lastIds: [pid_t: [String: [(id: String, target: Target)]]] = [:]   // what a control is -> its ids (by occurrence) in the last read

/// What a control is, without the state it is in. A Save button that has just become available, or a field that has
/// been filled in, is still the same control and keeps its ID. Plain text is what it says, so that stays part of it.
func identity(_ key: String) -> String {
    var k = key
    for state in [" (off-screen)", " (disabled)", " *selected", " *focused"] { k = k.replacingOccurrences(of: state, with: "") }
    if let r = k.range(of: #" \(selected \d+ chars\)"#, options: .regularExpression) { k.removeSubrange(r) }
    let role = k.prefix { $0 != " " && $0 != "[" }
    guard stateful.contains(String(role)) else { return k }
    if let value = k.range(of: " = \"") { k.removeSubrange(value.lowerBound...) }
    // "Count 3" is the same stepper as "Count 0".
    if counting.contains(String(role)), let n = k.range(of: #"[\s:(]*-?\d[\d.,]*\s?[^\s"]{0,3}"$"#, options: .regularExpression) { k.replaceSubrange(n, with: "\"") }
    return k
}
let stateful: Set<String> = ["TextField", "TextArea", "SearchField", "ComboBox", "PopUpButton", "MenuButton", "CheckBox", "RadioButton", "Switch",
                             "Slider", "Incrementor", "Stepper", "DisclosureTriangle", "Button", "DateField", "TimeField"]
let counting: Set<String> = ["Slider", "Incrementor", "Stepper"]
let arrowNames = ["IncrementArrow": "increment", "DecrementArrow": "decrement"]
/// One count for all apps. What a number was read as is how a press on it is judged, so e5 must never mean two things.
var nextId = 0

let skipRoles: Set<String> = ["ScrollBar", "ValueIndicator", "MenuBar", "Splitter", "GrowArea", "Ruler", "RulerMarker"]
let layoutRoles: Set<String> = ["Group", "SplitGroup", "ScrollArea", "LayoutArea", "LayoutItem", "Unknown", "Image", "Matte", "Toolbar", "Window", "Column", "Grid"]
let actionable: Set<String> = [
    "Button", "TextField", "TextArea", "CheckBox", "RadioButton", "PopUpButton", "MenuButton", "MenuItem", "Link",
    "Tab", "Slider", "ComboBox", "SearchField", "Row", "Cell", "Incrementor", "DisclosureTriangle", "ColorWell",
    "DateField", "TimeField", "Stepper", "SegmentedControl", "Switch", "Toggle", "Heading",
]
let names: [String] = [
    kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute,
    kAXPlaceholderValueAttribute, kAXFocusedAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
    kAXMinValueAttribute, kAXMaxValueAttribute, kAXSelectedAttribute, "AXFrame",
]

func text(_ value: AnyObject?) -> String {
    switch value {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    default: return ""
    }
}

func clip(_ s: String, _ n: Int = 160) -> String {
    let flat = s.replacingOccurrences(of: "\n", with: "⏎")
    return flat.count > n ? String(flat.prefix(n)) + "…" : flat
}

/// Electron and Chromium apps ship "<Name> Framework.framework" (Electron Framework, Google Chrome Framework...).
func isChromium(_ pid: pid_t) -> Bool {
    guard let url = NSRunningApplication(processIdentifier: pid)?.bundleURL?.appendingPathComponent("Contents/Frameworks"),
          let items = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return false }
    return items.contains { $0.hasSuffix(" Framework.framework") }
}

let maxLines = 300
let fieldRoles: Set<String> = ["TextField", "ComboBox", "PopUpButton", "TextArea", "SearchField"]

func children(_ e: AXUIElement) -> [AXUIElement] { (attr(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func role(_ e: AXUIElement) -> String { (attr(e, kAXRoleAttribute) as? String) ?? "" }

/// An app lists no window at all while its windows are on another desktop, as they are whenever the user has a
/// full-screen app in front. It still says which one is its main one.
func windowList(_ app: AXUIElement) -> [AXUIElement] {
    if let list = attr(app, kAXWindowsAttribute) as? [AXUIElement], !list.isEmpty { return list }
    var out: [AXUIElement] = []
    for name in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        guard let v = attr(app, name), CFGetTypeID(v) == AXUIElementGetTypeID() else { continue }
        let w = v as! AXUIElement
        if role(w) == "AXWindow", !out.contains(where: { CFEqual($0, w) }) { out.append(w) }
    }
    return out
}

/// The innermost sheet open on a window (a Go To sheet on a Save sheet...), if any.
func topSheet(_ window: AXUIElement) -> AXUIElement? {
    var found: AXUIElement?
    var node = window
    while let s = children(node).first(where: { role($0) == "AXSheet" }) { found = s; node = s }
    return found
}

/// AXList descendants in order (the columns of a column-view browser).
func lists(_ e: AXUIElement, _ depth: Int = 0) -> [AXUIElement] {
    if role(e) == "AXList" { return [e] }
    if depth > 3 { return [] }
    return children(e).flatMap { lists($0, depth + 1) }
}

struct ElementKey: Hashable {
    let element: AXUIElement
    init(_ e: AXUIElement) { element = e }
    static func == (a: ElementKey, b: ElementKey) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}
struct Shared<T>: @unchecked Sendable { let base: UnsafeMutableBufferPointer<T>; init(_ b: UnsafeMutableBufferPointer<T>) { base = b } }

/// A window's elements with everything needed to print them. An app answers several questions asked at once much
/// sooner than the same ones in turn, so a whole level of the tree is asked for together before it is walked.
final class Reader {
    struct Rows { let all: [AXUIElement], picked: IndexSet, start: Int, end: Int, columns: [AXUIElement] }
    private var known: [ElementKey: [AnyObject]] = [:]
    private var tables: [ElementKey: Rows?] = [:]
    let everyRow: Bool, deadline: CFTimeInterval
    init(everyRow: Bool, deadline: CFTimeInterval) { self.everyRow = everyRow; self.deadline = deadline }

    static func ask(_ e: AXUIElement) -> [AnyObject]? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, names as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success,
              let v = raw as? [AnyObject], v.count == names.count else { return nil }
        return v
    }
    func values(_ e: AXUIElement) -> [AnyObject]? { known[ElementKey(e)] ?? Reader.ask(e) }
    func children(_ e: AXUIElement) -> [AXUIElement] { (values(e)?[8] as? [AXUIElement]) ?? [] }

    /// The words of a cell that has nothing else in it.
    func onlyText(_ cell: AXUIElement) -> String? {
        var e = cell
        for _ in 0..<4 {
            let kids = children(e)
            guard kids.count == 1, let v = values(kids[0]) else { return nil }
            e = kids[0]
            if text(v[0]) == "AXStaticText" { let s = text(v[4]).isEmpty ? text(v[2]) : text(v[4]); return s.isEmpty || !children(e).isEmpty ? nil : s }
            guard ["AXGroup", "AXCell", "AXUnknown"].contains(text(v[0])), text(v[2]).isEmpty, text(v[3]).isEmpty else { return nil }
        }
        return nil
    }

    /// The rows of a long list worth reading: where it is scrolled to, and the ones selected. Nil: read them all.
    func rows(_ table: AXUIElement, _ children: [AXUIElement]) -> Rows? {
        if let found = tables[ElementKey(table)] { return found }
        var out: Rows?
        if !everyRow, children.count > 45, let rows = attr(table, kAXRowsAttribute) as? [AXUIElement], rows.count > 40,
           let shown = attr(table, kAXVisibleRowsAttribute) as? [AXUIElement], let top = shown.first,
           let first = rows.firstIndex(where: { CFEqual($0, top) }) {
            let start = first < 10 ? 0 : first
            // What is in view and a little further. The app has to build every row beyond that just to be asked about it.
            let end = min(rows.count, max(start + 20, first + min(shown.count, 60) + 4))
            var picked = IndexSet(start..<end)
            for chosen in ((attr(table, kAXSelectedRowsAttribute) as? [AXUIElement]) ?? []).prefix(10) {
                if let i = rows.firstIndex(where: { CFEqual($0, chosen) }) { picked.insert(i) }
            }
            out = Rows(all: rows, picked: picked, start: start, end: end, columns: (attr(table, kAXColumnsAttribute) as? [AXUIElement]) ?? [])
        }
        tables[ElementKey(table)] = .some(out)
        return out
    }

    func load(_ root: AXUIElement) {
        var level = [root], depth = 0
        while !level.isEmpty, depth < 48, known.count < 6000, CACurrentMediaTime() < deadline {
            let asked = level, workers = min(6, asked.count), end = deadline
            var got = [[AnyObject]?](repeating: nil, count: asked.count)
            if asked.count == 1 { got[0] = Reader.ask(asked[0]) } else {
                got.withUnsafeMutableBufferPointer { buffer in
                    let out = Shared(buffer)
                    DispatchQueue.concurrentPerform(iterations: workers) { w in
                        for i in stride(from: w, to: asked.count, by: workers) where CACurrentMediaTime() < end { out.base[i] = Reader.ask(asked[i]) }
                    }
                }
            }
            level = []
            for (e, values) in zip(asked, got) {
                guard let v = values else { continue }
                known[ElementKey(e)] = v
                let role = text(v[0]).replacingOccurrences(of: "AX", with: ""), kids = (v[8] as? [AXUIElement]) ?? []
                if skipRoles.contains(role) || role == "Browser" { continue }
                if role == "Table" || role == "Outline" {
                    if let plan = rows(e, kids) { level += plan.picked.map { plan.all[$0] } } else { level += kids.prefix(400) }
                } else { level += kids.prefix(300) }
            }
            depth += 1
        }
    }
}

func area(_ value: AnyObject) -> CGRect? {
    var r = CGRect.zero
    guard CFGetTypeID(value) == AXValueGetTypeID(), AXValueGetValue(value as! AXValue, .cgRect, &r), r.width > 0, r.height > 0 else { return nil }
    return r
}

/// Controls that often come without a name of their own, next to a text that says what they are.
let captioned: Set<String> = ["PopUpButton", "MenuButton", "ComboBox", "Slider", "Incrementor", "Stepper", "DateField", "TimeField", "ColorWell", "TextField", "TextArea"]

/// The text beside a control, or right above it, as its name. A number at the end is what the control is set to.
func caption(_ words: String, _ at: CGRect, for role: String, _ box: CGRect) -> String {
    let beside = at.midY > box.minY - 4 && at.midY < box.maxY + 4 && at.maxX <= box.minX + 4 && box.minX - at.maxX < 160
    let above = at.maxY <= box.minY + 4 && box.minY - at.maxY < 14 && abs(at.minX - box.minX) < 24
    guard beside || above, words.count <= 40 else { return "" }
    var name = words.trimmingCharacters(in: CharacterSet(charactersIn: ":： "))
    if counting.contains(role), let r = name.range(of: #"[\s:(]*-?\d[\d.,]*\s?\S{0,3}$"#, options: .regularExpression) { name.removeSubrange(r) }
    return name
}

func snapshot(_ pid: pid_t, all: Bool = false, everyRow: Bool = false) -> Snapshot {
    let snap = Snapshot()
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.5)
    if !manualAXDone.contains(pid) {
        manualAXDone.insert(pid)
        if isChromium(pid) {
            // Chromium/Electron build their web tree only when asked, and a
            // moment later (the set call itself reports an error but works).
            for name in ["AXManualAccessibility", "AXEnhancedUserInterface"] {
                AXUIElementSetAttributeValue(app, name as CFString, kCFBooleanTrue)
            }
            Thread.sleep(forTimeInterval: 0.3)
        }
    }
    let deadline = CACurrentMediaTime() + 2.0
    let reader = Reader(everyRow: everyRow || all, deadline: deadline)
    var visited = 0
    var lastLabel = ""
    var lastText: (words: String, at: CGRect)?   // the text just before, if nothing has come in between
    var inPanel = false   // walking an open/save panel
    let previous = lastIds[pid] ?? [:]
    let focusedElement = attr(app, kAXFocusedUIElementAttribute)
    var seen: [String: Int] = [:]
    var current: [String: [(id: String, target: Target)]] = [:]
    var counter = nextId

    var view = CGRect.null  // the window being walked: elements outside it are scrolled out of view
    func emit(_ key: String, _ target: Target) {
        if snap.targets.count >= 4000 { snap.hidden += 1; return }
        let idKey = identity(key)
        let n = seen[idKey, default: 0]
        seen[idKey] = n + 1
        var id = ""
        if let old = previous[idKey] {
            // Several alike: the very same element first. By position only where the app has rebuilt that one,
            // or a removed row would hand its ID to the next.
            func same(_ i: Int) -> Bool { if case .element(let a) = old[i].target, case .element(let b) = target { return CFEqual(a, b) }; return false }
            func taken(_ i: Int) -> Bool { current[idKey]?.contains { $0.id == old[i].id } ?? false }
            func gone(_ i: Int) -> Bool { if case .element(let a) = old[i].target { return attr(a, kAXRoleAttribute) == nil }; return true }
            if n < old.count, same(n) { id = old[n].id } else if let i = old.indices.first(where: { same($0) && !taken($0) }) { id = old[i].id }
            else if n < old.count, !taken(n), gone(n) { id = old[n].id }
        }
        if id.isEmpty { counter += 1; id = "e\(counter)" }
        current[idKey, default: []].append((id, target))
        snap.targets[id] = target
        snap.lines.append("\(id) \(key)")
        snap.keys.append(key)
    }
    func note(_ line: String) { snap.lines.append(line); snap.keys.append(line) }

    func walk(_ element: AXUIElement, depth: Int, cell: String) {
        visited += 1
        if depth > 48 || visited > 6000 { return }
        // A busy app (open save panel, beachball) answers each call slowly: stop on time, every visit.
        if CACurrentMediaTime() > deadline { snap.partial = true; return }
        if depth == 0 { reader.load(element) }
        guard let v = reader.values(element) else { return }
        let role = text(v[0]).replacingOccurrences(of: "AX", with: "")
        if skipRoles.contains(role) { return }
        if role == "Menu" { snap.menu = true }
        if role == "BusyIndicator" || (role == "ProgressIndicator" && text(v[4]).isEmpty) { snap.busy = true }
        let subrole = text(v[1]).replacingOccurrences(of: "AX", with: "")
        var label = [text(v[2]), text(v[3]), text(v[5])].first { !$0.isEmpty } ?? ""
        // An unlabelled field right after "Save As:"-style text is that text's field.
        if label.isEmpty, fieldRoles.contains(role), lastLabel.hasSuffix(":") { label = lastLabel }
        if label.isEmpty { label = arrowNames[subrole] ?? "" }
        if label.isEmpty, cell.isEmpty, captioned.contains(role) {
            if let title = attr(element, kAXTitleUIElementAttribute), CFGetTypeID(title) == AXUIElementGetTypeID() {
                let t = title as! AXUIElement
                label = [attr(t, kAXValueAttribute) as? String, attr(t, kAXTitleAttribute) as? String].compactMap { $0 }.first { !$0.isEmpty && $0.count <= 80 } ?? ""
            }
            if label.isEmpty, let near = lastText, let box = area(v[12]) { label = caption(near.words, near.at, for: role, box) }
        }
        var value = text(v[4])
        if value == label { value = "" }
        let children = (v[8] as? [AXUIElement]) ?? []

        let shownRole = subrole == "Switch" || subrole == "SearchField" ? subrole : role
        let interesting = role != "Window" && (actionable.contains(role) || !label.isEmpty || !value.isEmpty)
        let duplicateText = !actionable.contains(role) && (label.isEmpty ? value : label) == lastLabel
        if interesting && !(layoutRoles.contains(role) && label.isEmpty && value.isEmpty) && !duplicateText && role != "Row" {
            var key = shownRole + cell
            if !label.isEmpty { key += " \"\(clip(label))\"" }
            // A document body shows enough to read and verify edits; other values stay short.
            if !value.isEmpty { key += " = \"\(clip(value, role == "TextArea" ? 1500 : 300))\"" }
            // A stepper without limits claims the two numbers either side of where it is, so its range is not shown.
            if role == "Slider" {
                let lo = text(v[9]), hi = text(v[10])
                if !lo.isEmpty || !hi.isEmpty { key += " [\(lo)..\(hi)]" }
            }
            // Only the one element that has focus: list cells report AXFocused for the whole list.
            if focusedElement.map({ CFEqual($0, element) }) ?? ((v[6] as? Bool) == true) {
                key += " *focused"
                // Show a text selection: it is otherwise invisible, and agents need it to verify select/replace.
                if let r = attr(element, kAXSelectedTextRangeAttribute) {
                    var range = CFRange()
                    if AXValueGetValue(r as! AXValue, .cfRange, &range), range.length > 0 { key += " (selected \(range.length) chars)" }
                }
            }
            if (v[11] as? Bool) == true { key += " *selected" }
            if (v[7] as? Bool) == false { key += " (disabled)" }
            if !view.isNull, let r = area(v[12]), !r.intersects(view) { key += " (off-screen)" }
            emit(key, .element(element))
            lastLabel = label.isEmpty ? value : label
            lastText = role == "StaticText" && cell.isEmpty ? area(v[12]).map { (lastLabel, $0) } : nil
        }
        // File panels: the sidebar and parent columns are noise; show only the open folder's items.
        if inPanel && role == "Outline" && label == "sidebar" { return }
        if role == "Browser" {
            if let list = lists(element).last(where: { !((attr($0, kAXChildrenAttribute) as? [AXUIElement]) ?? []).isEmpty }) {
                let items = (attr(list, kAXChildrenAttribute) as? [AXUIElement]) ?? [], shown = items.count > 60 ? inView(items, of: list) : items
                note("# folder contents" + (inPanel ? " (open a folder: set the name field to a full path instead)" : "") + (shown.count < items.count ? " \(shown.count) of \(items.count) shown: scroll for more, or name the one you want" : ""))
                for child in shown.prefix(120) { walk(child, depth: depth + 1, cell: cell) }
                snap.lists.append(items)
            }
            return
        }
        if role == "Table" || role == "Outline" {
            if let header = attr(element, "AXHeader") {
                let titles = ((attr(header as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement]) ?? []).map {
                    (attr($0, kAXTitleAttribute) as? String) ?? (attr($0, kAXDescriptionAttribute) as? String) ?? ""
                }
                if titles.contains(where: { !$0.isEmpty }) { note("# columns: " + titles.enumerated().map { "c\($0.offset + 1) \($0.element)" }.joined(separator: " | ")) }
            }
            func read(_ row: Int, _ child: AXUIElement) {
                // Selecting a row is how tables are driven: give the row an id too.
                if (reader.values(child)?[11] as? Bool) == true { emit("Row[r\(row)] *selected", .element(child)) }
                for (col, c) in reader.children(child).prefix(60).enumerated() {
                    let at = "[r\(row),c\(col + 1)]"
                    // A cell that only holds a text is that text: one line, so nobody has to match two.
                    if let v = reader.values(c), text(v[0]) == "AXCell", text(v[2]).isEmpty, text(v[3]).isEmpty, text(v[4]).isEmpty, let words = reader.onlyText(c) {
                        var key = "Cell" + at + " = \"\(clip(words, 300))\""
                        if focusedElement.map({ CFEqual($0, c) }) == true { key += " *focused" }
                        if (v[11] as? Bool) == true { key += " *selected" }
                        if (v[7] as? Bool) == false { key += " (disabled)" }
                        if !view.isNull, let r = area(v[12]), !r.intersects(view) { key += " (off-screen)" }
                        emit(key, .element(c)); lastLabel = words
                        continue
                    }
                    walk(c, depth: depth + 2, cell: at)
                }
            }
            // Every row costs several slow calls, so a long list is read where it is scrolled to.
            if let plan = reader.rows(element, children) {
                note("# table rows \(plan.start + 1)-\(plan.end) of \(plan.all.count) shown: scroll for more, or pass find to search them all")
                let known = NSSet(array: plan.all + plan.columns)
                for child in children.prefix(400) where !known.contains(child) { walk(child, depth: depth + 1, cell: "") }
                for i in plan.picked { read(i + 1, plan.all[i]) }
                snap.windowed = true
                snap.lists.append(plan.all)
                return
            }
            var row = 0
            for child in children.prefix(400) {
                guard let cr = reader.values(child)?[0] as? String else { continue }
                if cr == "AXRow" {
                    row += 1
                    read(row, child)
                } else if cr != "AXColumn" {
                    walk(child, depth: depth + 1, cell: "")
                }
            }
            return
        }
        for child in children.prefix(300) { walk(child, depth: depth + 1, cell: cell) }
    }

    // Main window first: helper windows (e.g. Writing Tools) must not come first.
    let allWindows = windowList(app)
        .sorted { ((attr($0, kAXMainAttribute) as? Bool) == true ? 0 : 1) < ((attr($1, kAXMainAttribute) as? Bool) == true ? 0 : 1) }
    // By default read only the window the user/agent is working in plus any dialogs: far fewer
    // tokens and AX calls than every window. Others are named so the agent can ask for them.
    let focusedWindow = userWindow(app)
    var windows = allWindows
    if !all, allWindows.count > 1 {
        let keep = allWindows.filter { w in
            (focusedWindow.map { CFEqual($0, w) } ?? false) || (attr(w, kAXModalAttribute) as? Bool) == true
                || ["AXDialog", "AXSystemDialog", "AXFloatingWindow"].contains((attr(w, kAXSubroleAttribute) as? String) ?? "")
        }
        if !keep.isEmpty {
            windows = keep
            let others = allWindows.filter { w in !keep.contains { CFEqual($0, w) } }.map { "\"" + clip((attr($0, kAXTitleAttribute) as? String) ?? "", 40) + "\"" }
            if !others.isEmpty { note("# other windows (state all:true to read): " + others.joined(separator: ", ")) }
        }
    }
    // A transient menu or popover can sit outside AXWindows even while the
    // document is open. Follow the focused branch only, never every hidden menu.
    var transient: AXUIElement?
    if !all, let focus = attr(app, kAXFocusedUIElementAttribute),
       CFGetTypeID(focus) == AXUIElementGetTypeID() {
        var node = focus as! AXUIElement
        let limit = min(deadline, CACurrentMediaTime() + 0.09)
        for _ in 0..<12 {
            if CACurrentMediaTime() > limit { break }
            let kind = role(node)
            if ["AXMenu", "AXPopover"].contains(kind) ||
                (kind == "AXWindow" && attr(node, kAXSubroleAttribute) as? String == "AXPopover") {
                transient = node
                break
            }
            if ["AXWindow", "AXApplication", "AXSheet"].contains(kind) { break }
            guard let parent = attr(node, kAXParentAttribute),
                  CFGetTypeID(parent) == AXUIElementGetTypeID(), !CFEqual(node, parent) else { break }
            node = parent as! AXUIElement
        }
    }
    if let overlay = transient {
        note("# focused popup (resolve this before using the window behind it)")
        view = frame(overlay) ?? .null
        walk(overlay, depth: 0, cell: "")
    }
    for window in (transient == nil ? windows : []) {
        let title = (attr(window, kAXTitleAttribute) as? String) ?? ""
        let modal = (attr(window, kAXModalAttribute) as? Bool) == true ? " (modal: answer it first)" : ""
        // A sheet blocks its window: show only the sheet, so the agent sees what to answer.
        if let sheet = topSheet(window) {
            note("# window \"\(clip(title, 80))\" has a sheet open (answer it first; the window is hidden until it closes)")
            inPanel = ((attr(sheet, kAXIdentifierAttribute) as? String) ?? "").contains("panel")
            view = frame(sheet) ?? .null
            walk(sheet, depth: 0, cell: "")
            inPanel = false
            continue
        }
        inPanel = ((attr(window, kAXIdentifierAttribute) as? String) ?? "").contains("panel")
        note("# window \"\(clip(title, 80))\"" + modal)
        view = frame(window) ?? .null
        walk(window, depth: 0, cell: "")
        inPanel = false
    }
    // Sheets/popovers/menus opened from the app hang off the app, not a window.
    if transient == nil, windows.isEmpty, let focused = attr(app, kAXFocusedUIElementAttribute) {
        walk(focused as! AXUIElement, depth: 0, cell: "")
    }
    // The name of a file being changed in Finder is a small field of its own, laid over the window.
    if transient == nil, !windows.isEmpty, !snap.lines.contains(where: { $0.contains(" *focused") }),
       let editing = attr(app, kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }), textRoles.contains(role(editing)) {
        view = .null
        walk(editing, depth: 0, cell: "")
    }
    if transient == nil, let open = children(app).first(where: { role($0) == "AXMenu" }) {
        note("# open menu (choose from it or press escape before using the window)")
        view = .null
        walk(open, depth: 0, cell: "")
    }
    if windows.isEmpty && snap.lines.isEmpty { note("(no windows)") }
    // What is out of sight for now, such as the window behind a dialog, keeps its IDs for when it is back.
    lastIds[pid] = previous.count > 5000 ? current : previous.merging(current) { old, new in new + old.filter { o in !new.contains { $0.id == o.id } }.prefix(40) }
    nextId = counter
    latest[pid] = snap
    return snap
}

// MARK: - Text recognition fallback (apps that expose no AX tree)

func windowInfo(_ pid: pid_t) -> (id: CGWindowID, bounds: CGRect)? {
    guard var list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    // On another desktop none of them is on screen, and they can be read and pictured all the same.
    if !list.contains(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }) {
        list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? list
    }
    // The largest of the app's normal windows: small helper windows (Writing Tools...) come first too.
    var best: (id: CGWindowID, bounds: CGRect)?
    for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
        guard let id = w[kCGWindowNumber as String] as? CGWindowID,
              let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { continue }
        let r = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
        if best == nil || r.width * r.height > best!.bounds.width * best!.bounds.height { best = (id, r) }
    }
    return best
}

func capture(_ windowID: CGWindowID?) throws -> String {
    let path = NSTemporaryDirectory() + "cu-\(UInt32.random(in: 0...UInt32.max)).png"
    // posix_spawn + waitpid: Foundation's Process.waitUntilExit hangs on a GCD thread with no run loop.
    let args = ["screencapture"] + (windowID.map { ["-x", "-o", "-l", "\($0)", path] } ?? ["-x", path])
    var cargs = args.map { strdup($0) } + [nil]
    defer { cargs.forEach { free($0) } }
    var child: pid_t = 0
    guard posix_spawn(&child, "/usr/sbin/screencapture", nil, nil, &cargs, environ) == 0 else { throw CUError("cannot run screencapture") }
    var status: Int32 = 0
    waitpid(child, &status, 0)
    guard FileManager.default.fileExists(atPath: path) else {
        if screenLocked() { throw CUError("the screen is locked: pictures and OCR are unavailable until it is unlocked (state and act still work)") }
        throw CUError("screen capture failed: grant Screen Recording to Flick")
    }
    return path
}

func screenLocked() -> Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

/// Reads with the fast model (about 0.1 s). The accurate one is compiled by macOS on a build's first
/// use, which took 23 s and blocks every other read in the process meanwhile.
func ocr(_ pid: pid_t, into snap: Snapshot) throws {
    guard let win = windowInfo(pid) else { throw CUError("no on-screen window to read") }
    let path = try capture(win.id)
    defer { try? FileManager.default.removeItem(atPath: path) }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .fast
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(url: URL(fileURLWithPath: path)).perform([request])
    snap.lines.append("# text recognized on screen (click ids to press at that spot)")
    snap.keys.append("# ocr")
    for obs in request.results ?? [] {
        guard let s = obs.topCandidates(1).first?.string else { continue }
        let b = obs.boundingBox  // normalized, origin bottom-left
        let point = CGPoint(x: win.bounds.minX + b.midX * win.bounds.width, y: win.bounds.minY + (1 - b.midY) * win.bounds.height)
        let id = "t\(snap.targets.count + 1)"  // t = text spot, clicked by position
        snap.targets[id] = .point(point)
        snap.lines.append("\(id) Text \"\(clip(s))\"")
        snap.keys.append("Text \"\(clip(s))\"")
    }
}

// MARK: - Menus

func menuChildren(_ element: AXUIElement) -> [AXUIElement] {
    let kids = (attr(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    // A menu bar item / menu item with a submenu holds one AXMenu whose children are the items.
    if kids.count == 1, (attr(kids[0], kAXRoleAttribute) as? String) == "AXMenu" {
        return (attr(kids[0], kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }
    return kids
}

func shortcut(_ item: AXUIElement) -> String {
    guard let char = attr(item, "AXMenuItemCmdChar") as? String, !char.isEmpty else { return "" }
    let mods = (attr(item, "AXMenuItemCmdModifiers") as? Int) ?? 0
    var s = ""
    if mods & 4 != 0 { s += "ctrl+" }
    if mods & 2 != 0 { s += "alt+" }
    if mods & 1 != 0 { s += "shift+" }
    if mods & 8 == 0 { s += "cmd+" }
    return s + char.lowercased()
}

func resolveMenu(_ pid: pid_t, _ path: String) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    guard let bar = attr(app, kAXMenuBarAttribute) else { throw CUError("app has no menu bar") }
    var node = bar as! AXUIElement
    // Accept items as the menu listing prints them: "Close  (cmd+w)", "Open..." for "Open…".
    func norm(_ t: String) -> String {
        var t = t.lowercased().replacingOccurrences(of: "…", with: "...")
        if let r = t.range(of: #"\s+\([^()]*\)$"#, options: .regularExpression), t[r].contains("+") { t.removeSubrange(r) }
        return t.trimmingCharacters(in: .whitespaces)
    }
    for part in path.split(separator: ">").map({ norm(String($0)) }) where !part.isEmpty {
        let items = menuChildren(node)
        let titles = items.map { norm((attr($0, kAXTitleAttribute) as? String) ?? "") }
        guard let i = titles.firstIndex(of: part) ?? titles.firstIndex(where: { $0.hasPrefix(part) }) ?? titles.firstIndex(where: { $0.contains(part) }) else {
            throw CUError("no menu item \"\(part)\"; have: \(titles.filter { !$0.isEmpty }.prefix(30).joined(separator: ", "))")
        }
        node = items[i]
    }
    return node
}

func listMenu(_ pid: pid_t, _ path: String) throws -> String {
    let node = try resolveMenu(pid, path)
    // A background app's menus say "disabled" until it is active (stale): don't mislead the agent.
    let live = isFront(pid)
    var out: [String] = live ? [] : ["# app is in the background: enabled/disabled is unknown here; menu steps still work"]
    for item in menuChildren(node) {
        let title = (attr(item, kAXTitleAttribute) as? String) ?? ""
        if title.isEmpty { continue }
        var line = title
        let key = shortcut(item)
        if !key.isEmpty { line += "  (\(key))" }
        if live && (attr(item, kAXEnabledAttribute) as? Bool) == false { line += " (disabled)" }
        if !menuChildren(item).isEmpty && (attr(item, kAXRoleAttribute) as? String) == "AXMenuItem" { line += " >" }
        out.append(line)
    }
    return out.joined(separator: "\n")
}

// MARK: - Input (never the global stream unless the app is in front)

let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
    "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
    "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38,
    "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
    "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "f5": 96, "f6": 97, "f7": 98, "f3": 99, "f8": 100, "f9": 101,
    "f11": 103, "f10": 109, "f12": 111, "home": 115, "pageup": 116, "forwarddelete": 117, "f4": 118, "end": 119,
    "f2": 120, "pagedown": 121, "f1": 122, "left": 123, "right": 124, "down": 125, "up": 126,
]

typealias FrontProcessFn = @convention(c) (UnsafeMutableRawPointer) -> Int32
typealias PIDForPSNFn = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<pid_t>) -> Int32
let frontProcess = dlsym(skyLight, "_SLPSGetFrontProcess").map { unsafeBitCast($0, to: FrontProcessFn.self) }
let pidForPSN = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessPID").map { unsafeBitCast($0, to: PIDForPSNFn.self) }

/// The app in front, from the window server: NSWorkspace can keep an old answer after key focus has been lent out.
func frontPid() -> pid_t? {
    var psn = [UInt32](repeating: 0, count: 2), pid: pid_t = 0
    if let frontProcess, let pidForPSN, frontProcess(&psn) == 0, pidForPSN(psn, &pid) == 0, pid > 0 { return pid }
    return NSWorkspace.shared.frontmostApplication?.processIdentifier
}
func isFront(_ pid: pid_t) -> Bool { frontPid() == pid }

/// All synthetic input is addressed to the target app's process only, never the global HID
/// stream: it works with the app in the background and never touches the user's mouse or keyboard.
func post(_ event: CGEvent?, _ pid: pid_t, window: CGWindowID? = nil) {
    guard let event else { return }
    if let window {
        // Route mouse events to that window even though it is not under the real pointer.
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
    }
    event.postToPid(pid)
    postedEvents = true
}

/// Posted events are delivered asynchronously while AX calls run at once; before the next
/// step, let the app drain them so steps always happen in the order given.
var postedEvents = false
func syncEvents() {
    if postedEvents { Thread.sleep(forTimeInterval: 0.03); postedEvents = false }
}

func parseCombo(_ combo: String) -> (flags: CGEventFlags, key: String) {
    var flags: CGEventFlags = []
    var keyName = ""
    for part in combo.lowercased().split(separator: "+").map(String.init) {
        switch part {
        case "cmd", "command", "super_l": flags.insert(.maskCommand)
        case "shift", "shift_l": flags.insert(.maskShift)
        case "alt", "opt", "option", "alt_l": flags.insert(.maskAlternate)
        case "ctrl", "control", "control_l": flags.insert(.maskControl)
        case "fn": flags.insert(.maskSecondaryFn)
        default: keyName = part
        }
    }
    return (flags, keyName)
}

/// Where the next part of a menu path is, with its depth and how many parts there are. An item only has a real place
/// while the menu it is in hangs open, so until then this is the part that opens it.
func menuSpot(_ pid: pid_t, _ path: String) -> String {
    let parts = path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    // Never the way to an item that isn't there.
    guard !parts.isEmpty, (try? resolveMenu(pid, parts.joined(separator: ">"))) != nil else { return "" }
    for n in stride(from: parts.count, through: 1, by: -1) {
        guard let item = try? resolveMenu(pid, parts.prefix(n).joined(separator: ">")), let f = frame(item), f.width > 1, f.height > 1 else { continue }
        if n > 1 {
            guard let opener = try? resolveMenu(pid, parts.prefix(n - 1).joined(separator: ">")), attr(opener, kAXSelectedAttribute) as? Bool == true else { continue }
        }
        return "\(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height)) \(n - 1) \(parts.count)"
    }
    return ""
}

/// The app's own menu item for a shortcut (cmd+s -> File > Save), found by walking its menu bar.
func menuItemFor(_ combo: String, _ pid: pid_t) -> AXUIElement? {
    let (flags, key) = parseCombo(combo)
    guard flags.contains(.maskCommand) || flags.contains(.maskControl), key.count == 1 else { return nil }
    var want = flags.contains(.maskCommand) ? 0 : 8
    if flags.contains(.maskShift) { want |= 1 }
    if flags.contains(.maskAlternate) { want |= 2 }
    if flags.contains(.maskControl) { want |= 4 }
    let app = AXUIElementCreateApplication(pid)
    guard let bar = attr(app, kAXMenuBarAttribute) else { return nil }
    var found: AXUIElement?
    func scan(_ node: AXUIElement, _ depth: Int) {
        if found != nil || depth > 4 { return }
        for item in menuChildren(node) {
            if let ch = attr(item, "AXMenuItemCmdChar") as? String, ch.lowercased() == key,
               ((attr(item, "AXMenuItemCmdModifiers") as? Int) ?? 0) == want {
                found = item; return
            }
            scan(item, depth + 1)
        }
    }
    scan(bar as! AXUIElement, 0)
    return found
}

func pressKey(_ combo: String, _ pid: pid_t) throws {
    let (flags, keyName) = parseCombo(combo)
    if skipReturn, flags.isEmpty, ["return", "enter"].contains(keyName) { skipReturn = false; actNotes.append("note: that return was not needed, so it was not pressed"); return }
    // On a Mac, Home and End only scroll. Asked for in a text, they mean what they do elsewhere: move the caret.
    if ["home", "end"].contains(keyName), let e = attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute), textRoles.contains(role(e as! AXUIElement)) {
        let all = flags.contains(.maskCommand) || flags.contains(.maskControl), start = keyName == "home"
        return try pressKey((flags.contains(.maskShift) ? "shift+" : "") + "cmd+" + (all ? (start ? "up" : "down") : (start ? "left" : "right")), pid)
    }
    // 1. A menu shortcut: press the menu item itself (works in the background, any app). Not while a panel has
    //    the keys: cmd+shift+g there means "Go to folder", not the app's Find Previous.
    if panelTarget(pid) == nil, let item = menuItemFor(combo, pid) {
        // Enabled state is stale while the app is in the background: press it unless it is really off.
        if !isFront(pid) || (attr(item, kAXEnabledAttribute) as? Bool) != false,
           AXUIElementPerformAction(item, kAXPressAction as CFString) == .success { return }
    }
    let focusedEl = attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
    // 2. Return/Escape in a sheet or dialog: press its default/cancel button (panels ignore posted keys).
    if flags.isEmpty, ["return", "enter", "escape", "esc"].contains(keyName),
       !(keyName == "return" && focusedEl.map { role($0) == "AXTextArea" } == true),  // Return in a text area is a newline
       let button = dialogButton(pid, cancel: keyName.hasPrefix("esc")),
       AXUIElementPerformAction(button, kAXPressAction as CFString) == .success { return }
    // 3. Return/Escape on the focused element: its own confirm/cancel action, unless real keys reach the
    // app (in front or its window made key), which is what SwiftUI fields listen for.
    if flags.isEmpty, !(preferKeyEvents || isFront(pid)) || focusedEl.map(inPanel) == true, let focused = focusedEl {
        let action: String? = ["return": "AXConfirm", "enter": "AXConfirm", "escape": "AXCancel", "esc": "AXCancel"][keyName]
        if let action {
            var names: CFArray?
            AXUIElementCopyActionNames(focused, &names)
            if ((names as? [String]) ?? []).contains(action),
               AXUIElementPerformAction(focused, action as CFString) == .success { return }
        }
    }
    // 4. Otherwise a key event addressed to the app's process.
    guard let code = keyCodes[keyName] else { throw CUError("unknown key \"\(keyName)\"") }
    let chars: String? = ["return": "\r", "enter": "\r", "tab": "\t", "space": " ", "escape": "\u{1b}", "esc": "\u{1b}",
                          "delete": "\u{7f}", "backspace": "\u{7f}"][keyName] ?? (keyName.count == 1 ? keyName : nil)
    postKey(code, flags, pid, chars: chars)
}

let textRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

var preferKeyEvents = false  // set while an act runs with the app's window key: real keystrokes then work

/// Never mix keystrokes with the user's own: wait for a short gap in their typing.
/// If they keep typing, or move to another field meanwhile, the keyboard stays theirs.
func yieldKeyboard(_ pid: pid_t) throws {
    guard isFront(pid) else { return }
    func focus() -> AXUIElement? { attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement } }
    let before = focus()
    if !typingPause(within: 4, sure: 1.2) { throw CUError("you are typing, so nothing was typed") }
    if let before, let now = focus(), !CFEqual(before, now) { throw CUError("the focus moved while you were typing, so nothing was typed") }
    if !isFront(pid) { throw CUError("another app came to the front, so nothing was typed") }
}

/// A path given to an Open dialog. False when it is not a path.
func openPanelGo(_ string: String, _ pid: pid_t) throws -> Bool {
    let path = string.trimmingCharacters(in: .whitespacesAndNewlines)
    guard path.hasPrefix("/") || path.hasPrefix("~/"), let name = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { return false }
    var folder: ObjCBool = false
    guard FileManager.default.fileExists(atPath: (path as NSString).expandingTildeInPath, isDirectory: &folder) else { throw CUError("no file at \(path)") }
    if folder.boolValue, !NSWorkspace.shared.isFilePackage(atPath: (path as NSString).expandingTildeInPath) { throw CUError("\(path) is a folder: give the full path of the file in it") }
    if let cancel = dialogButton(pid, cancel: true) { AXUIElementPerformAction(cancel, kAXPressAction as CFString) }
    try openFile(path, in: name)
    actNotes.append("note: opened \(path) directly (the Open dialog is closed); a following return is not needed")
    skipReturn = true
    return true
}

func typeText(_ string: String, _ pid: pid_t) throws {
    try yieldKeyboard(pid)
    let focusedEl = attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
    // A path typed into a save panel's name field: save there (typing "/" can't open Go To here).
    if let f = focusedEl, isSaveNameField(f), string.contains("/") { return try savePanelGo(f, string, pid) }
    // A path typed into an Open dialog: close the dialog and have the app open that file directly
    // (the dialog runs in another process that posted keys never reach).
    if let f = focusedEl, inPanel(f), try openPanelGo(string, pid) { return }
    guard let focused = focusedEl else { return typeKeys(string, pid) }
    takeWholeName(focused, string)
    let r = role(focused)
    var settable = DarwinBoolean(false)
    let axOK = textRoles.contains(r)
        && AXUIElementIsAttributeSettable(focused, kAXSelectedTextAttribute as CFString, &settable) == .success && settable.boolValue
    func axInsert() -> Bool { AXUIElementSetAttributeValue(focused, kAXSelectedTextAttribute as CFString, string as CFString) == .success }
    // Text areas (TextEdit, Notes, Mail...) and panels: insert at the caret through accessibility. Instant,
    // any length, background-safe; posted keys don't reach some of them (Notes) in the background.
    if axOK && (!(preferKeyEvents || isFront(pid)) || inPanel(focused)), axInsert() { return }
    // Real keystrokes when they reach the app: SwiftUI bindings, autocomplete, and Return starting a new
    // paragraph or list item (Notes). If none land, insert through accessibility instead.
    let before = attr(focused, kAXValueAttribute) as? String
    typeKeys(string, pid)
    guard axOK else { return }
    func landed(within: Double) -> Bool {
        let stop = CACurrentMediaTime() + within
        while CACurrentMediaTime() < stop {
            Thread.sleep(forTimeInterval: 0.02)
            if attr(focused, kAXValueAttribute) as? String != before { return true }
        }
        return false
    }
    if landed(within: 0.2) { return }
    _ = axInsert()
}

/// Keystrokes addressed to the app's process (apps see real typing: SwiftUI bindings, autocomplete...).
typealias ConnectionFn = @convention(c) () -> Int32
typealias WindowOwnerFn = @convention(c) (Int32, UInt32, UnsafeMutablePointer<Int32>) -> Int32
typealias ConnectionPIDFn = @convention(c) (Int32, UnsafeMutablePointer<pid_t>) -> Int32
let serverConnection = dlsym(skyLight, "SLSMainConnectionID").map { unsafeBitCast($0, to: ConnectionFn.self) }
let windowOwner = dlsym(skyLight, "SLSGetWindowOwner").map { unsafeBitCast($0, to: WindowOwnerFn.self) }
let connectionPID = dlsym(skyLight, "SLSConnectionGetPID").map { unsafeBitCast($0, to: ConnectionPIDFn.self) }

/// The process and window that take the keys while an Open or Save panel is up. A system process draws those,
/// accessibility hides that, and keys sent to the app itself never reach them, so ask the window server who
/// really owns the window. Nil when the app's own window has the keyboard.
func panelTarget(_ pid: pid_t) -> (pid: pid_t, window: Int)? {
    guard let serverConnection, let windowOwner, let connectionPID, let focus = attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute) else { return nil }
    func foreign(_ e: AXUIElement) -> (pid: pid_t, window: Int)? {
        var window: UInt32 = 0, connection: Int32 = 0, owner: pid_t = 0
        guard axGetWindow?(e, &window) == 0, window != 0, windowOwner(serverConnection(), window, &connection) == 0,
              connectionPID(connection, &owner) == 0, owner > 0, owner != pid else { return nil }
        return (owner, Int(window))
    }
    let focused = focus as! AXUIElement
    if let hit = foreign(focused) { return hit }
    // A sheet on top of the panel ("Go to folder") does not say which window it is in: ask its neighbours, then the panel.
    var node = attr(focused, kAXParentAttribute).map { $0 as! AXUIElement }
    while let n = node, !["AXWindow", "AXApplication"].contains(role(n)) {
        if role(n) == "AXSheet" { for child in children(n).prefix(12) { if let hit = foreign(child) { return hit } } }
        node = attr(n, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return nil
}

func typeKeys(_ string: String, _ app: pid_t) {
    let panel = panelTarget(app), pid = panel?.pid ?? app
    let window = panel?.window ?? Int(focusedWindowID(app))
    for ch in string {
        let s = String(ch)
        if s == "\n" { postKey(36, [], pid, chars: "\r", window: window); continue }
        postKey(0, [], pid, chars: s, window: window)
    }
}

/// A key event stamped with the app's focused window number (as AppKit's own events are), sent to the
/// app's process only: AppKit then delivers it to that window even while the app is in the background.
var lastKeyAt: CFTimeInterval = 0

func postKey(_ code: CGKeyCode, _ flags: CGEventFlags, _ pid: pid_t, chars: String? = nil, window known: Int? = nil) {
    lastKeyAt = CACurrentMediaTime()
    let panel = known == nil ? panelTarget(pid) : nil, pid = panel?.pid ?? pid
    let window = known ?? panel?.window ?? Int(focusedWindowID(pid))
    for type in [NSEvent.EventType.keyDown, .keyUp] {
        var mods: NSEvent.ModifierFlags = []
        if flags.contains(.maskCommand) { mods.insert(.command) }
        if flags.contains(.maskShift) { mods.insert(.shift) }
        if flags.contains(.maskAlternate) { mods.insert(.option) }
        if flags.contains(.maskControl) { mods.insert(.control) }
        let c = chars ?? ""
        if let ns = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window, context: nil, characters: c, charactersIgnoringModifiers: c,
                                     isARepeat: false, keyCode: UInt16(code)), let cg = ns.cgEvent {
            if chars == nil { cg.flags = flags }
            post(cg, pid)
        }
    }
}

typealias SetWindowLocationFn = @convention(c) (CGEvent, CGPoint) -> Void
typealias EventPostToPidFn = @convention(c) (pid_t, CGEvent) -> Void
let setWindowLocation: SetWindowLocationFn? = dlsym(skyLight, "SLEventSetWindowLocation").map { unsafeBitCast($0, to: SetWindowLocationFn.self) }
let slPostToPid: EventPostToPidFn? = dlsym(skyLight, "SLEventPostToPid").map { unsafeBitCast($0, to: EventPostToPidFn.self) }

var pressNumber: Int64 = 1000

/// A background click: hover, press, release, addressed to the app's window with its window-local point
/// (through the window server, as a real click is), so views that hit-test by window location get it.
func clickAt(_ point: CGPoint, _ pid: pid_t, count: Int = 1, right: Bool = false) {
    let src = CGEventSource(stateID: .privateState)
    let window = windowAt(point, pid)
    let origin = window.flatMap { windowFrame($0)?.origin }
    let types: [CGEventType] = [.mouseMoved] + Array(repeating: right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp], count: max(1, count)).flatMap { $0 }
    var n = 0
    for type in types {
        guard let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left) else { continue }
        // A press says how hard, and shares a number with its release: AppKit's double clicks and menus look for both.
        if type == .leftMouseDown || type == .rightMouseDown { n += 1; pressNumber += 1; e.setDoubleValueField(.mouseEventPressure, value: 1) }
        e.setIntegerValueField(.mouseEventNumber, value: pressNumber)
        e.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, n)))
        if let window {
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
            e.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(window))
        }
        if let origin, let setWindowLocation, let slPostToPid {
            setWindowLocation(e, CGPoint(x: point.x - origin.x, y: point.y - origin.y))
            slPostToPid(pid, e)
            postedEvents = true
        } else {
            post(e, pid, window: window)
        }
    }
}

/// A scroll-wheel turn at a point of the app's window, routed like a background click.
func scrollAt(_ point: CGPoint, dy: Double, _ pid: pid_t) {
    guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-dy), wheel2: 0, wheel3: 0) else { return }
    e.location = point
    let window = windowAt(point, pid)
    if let window, let origin = windowFrame(window)?.origin, let setWindowLocation, let slPostToPid {
        e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        setWindowLocation(e, CGPoint(x: point.x - origin.x, y: point.y - origin.y))
        slPostToPid(pid, e)
        postedEvents = true
    } else {
        post(e, pid, window: window)
    }
}

/// The element or its nearest ancestor offering an accessibility action.
func ancestor(_ e: AXUIElement, withAction action: String) -> AXUIElement? {
    var node: AXUIElement? = e
    for _ in 0..<12 {
        guard let n = node else { return nil }
        var names: CFArray?
        AXUIElementCopyActionNames(n, &names)
        if ((names as? [String]) ?? []).contains(action) { return n }
        node = attr(n, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return nil
}

/// The vertical scroll bar of the scroll area an element is in (or is).
func scrollBar(of e: AXUIElement) -> AXUIElement? {
    var node: AXUIElement? = e
    for _ in 0..<12 {
        guard let n = node else { return nil }
        if role(n) == "AXScrollArea", let bar = attr(n, kAXVerticalScrollBarAttribute) { return (bar as! AXUIElement) }
        node = attr(n, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return nil
}

func windowFrame(_ id: CGWindowID) -> CGRect? {
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
          let b = list.first?[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
    return CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
}

/// Notes for the agent gathered while an act runs (appended to its result).
var actNotes: [String] = []
/// Set when a typed path opened a file directly: the Return that would have confirmed the dialog is skipped.
var skipReturn = false

/// A click where no accessibility action exists, without taking the front: a mouse click sent to the app's
/// window. Only when the app is already in front (the agent asked with {focus:true}) is it clicked like a
/// real mouse, pointer put back. (No keyboard fallback: Space opens Quick Look in Finder.)
func mouseClick(_ point: CGPoint, _ app: NSRunningApplication, element: AXUIElement? = nil, count: Int = 1, right: Bool = false) {
    let pid = app.processIdentifier
    // Focus moving to the clicked element is not a reaction: compare without focus marks.
    func look() -> [String] { snapshot(pid).keys.map { $0.components(separatedBy: " *focused")[0] } }
    let before = look()
    func reacted() -> Bool {
        let stop = CACurrentMediaTime() + 0.35
        while CACurrentMediaTime() < stop {
            Thread.sleep(forTimeInterval: 0.07)
            if look() != before { return true }
        }
        return false
    }
    // A spot in a picture, video or game shows no reaction in the text, and would be pressed again below. In front it gets one real click.
    if element != nil || !isFront(pid) || topWindowOwner(at: point) != pid {
        clickAt(point, pid, count: count, right: right)
        if reacted() { return }
    }
    // In front (the agent asked with {focus:true}): a real click, once the app's window is on top there.
    if isFront(pid) {
        let w = element.flatMap { attr($0, kAXWindowAttribute) }.map { $0 as! AXUIElement } ?? userWindow(AXUIElementCreateApplication(pid))
        if let w { AXUIElementPerformAction(w, kAXRaiseAction as CFString) }
        let stop = CACurrentMediaTime() + 1
        while topWindowOwner(at: point) != pid && CACurrentMediaTime() < stop { Thread.sleep(forTimeInterval: 0.02) }
    }
    guard isFront(pid), topWindowOwner(at: point) == pid else {
        actNotes.append("note: \(app.localizedName ?? "the app") ignored that click in the background (it only takes real clicks). To click it anyway, run the act again starting with {focus:true}: that brings the app to the front.")
        return
    }
    let saved = CGEvent(source: nil)?.location
    // Like a hand: move there, press, release (SwiftUI wants the hover and a real press duration).
    let presses: [CGEventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
    for (i, type) in ([.mouseMoved] + Array(repeating: presses, count: max(1, count)).flatMap { $0 }).enumerated() {
        let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: right ? .right : .left)
        e?.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, (i + 1) / 2)))
        e?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.04)
    }
    Thread.sleep(forTimeInterval: 0.15)  // the app checks the pointer is still there when it handles the release
    if let saved { CGWarpMouseCursorPosition(saved); CGAssociateMouseAndMouseCursorPosition(1) }
}

/// Owner of the frontmost normal window at a screen point.
func topWindowOwner(at point: CGPoint) -> pid_t? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
        if let b = w[kCGWindowBounds as String] as? [String: CGFloat],
           CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(point) {
            return w[kCGWindowOwnerPID as String] as? pid_t
        }
    }
    return nil
}

/// The app's on-screen window containing a point (for routing background clicks).
func windowAt(_ point: CGPoint, _ pid: pid_t) -> CGWindowID? {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
    for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid {
        if let b = w[kCGWindowBounds as String] as? [String: CGFloat],
           CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(point) {
            return w[kCGWindowNumber as String] as? CGWindowID
        }
    }
    return nil
}

// MARK: - act

func target(_ id: Any?, _ pid: pid_t) throws -> Target {
    let found = try lookUp(id, pid)
    // The app may have rebuilt that part since the last read. A control that is gone would take a press without a word.
    guard case .element(let e) = found, attr(e, kAXRoleAttribute) == nil else { return found }
    _ = snapshot(pid)
    let again = try lookUp(id, pid)
    if case .element(let e) = again, attr(e, kAXRoleAttribute) == nil { throw CUError("\(id ?? "") is gone: call state") }
    return again
}

/// What a label is being looked up for: to be given a value.
var setting = false
let holdsValue: Set<String> = ["TextField", "TextArea", "ComboBox", "SearchField", "PopUpButton", "Slider", "Incrementor", "Stepper", "CheckBox", "DateField", "Image"]

func lookUp(_ id: Any?, _ pid: pid_t) throws -> Target {
    if let xy = id as? [Any], xy.count == 2, let x = (xy[0] as? NSNumber)?.doubleValue, let y = (xy[1] as? NSNumber)?.doubleValue {
        return .point(CGPoint(x: x, y: y))
    }
    let key = id as? String ?? ""
    if let t = latest[pid]?.targets[key] { return t }
    guard !key.isEmpty, key.range(of: #"^[et]\d+$"#, options: .regularExpression) == nil else { throw CUError("unknown id \(key): call state again") }
    // Not an id: a label ("All Clear", "Save"). First what says exactly this, then likelier and likelier guesses.
    let quoted = "\"\(key)\"", low = key.lowercased()
    func lines() -> [String] { (latest[pid]?.lines ?? []).filter { !$0.hasPrefix("#") } }
    // Prefer controls over text that merely mentions the label (a note titled "New Note" vs the New Note button).
    func control(_ l: String) -> Bool { let r = l.split(separator: " ").dropFirst().first.map(String.init) ?? ""; return actionable.contains(r.components(separatedBy: "[").first ?? r) && !r.hasPrefix("Row") && !r.hasPrefix("Cell") }
    func at(_ line: String?) -> Target? { line.flatMap { l in l.firstIndex(of: " ").flatMap { latest[pid]?.targets[String(l[..<$0])] } } }
    func exact() -> Target? {
        let all = lines(), same = all.filter { $0.contains(quoted) }
        // In Finder a name means the file, not a tab or the path along the bottom that says the same.
        if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder",
           let file = same.last(where: { l in if ["TextField", "Image"].contains(where: { l.contains(" \($0)") }), case .element(let e)? = at(l) { return attr(e, kAXFilenameAttribute) != nil }; return false }) { return at(file) }
        // Something to be set is something that holds a value: a file called "Old", not the tab called "Old".
        if setting, let hit = at(same.first { l in holdsValue.contains((l.split(separator: " ").dropFirst().first.map(String.init) ?? "").components(separatedBy: "[")[0]) }) { return hit }
        if let hit = at(same.first(where: control) ?? same.first) { return hit }
        for names in sameName where names.contains(low) {
            let found = all.filter { control($0) && names.contains(($0.components(separatedBy: "\"").dropFirst().first ?? "").lowercased()) }
            if found.count == 1 { return at(found[0]) }
        }
        // A row out of view may say exactly this.
        for rows in latest[pid]?.lists ?? [] { if let row = likelyRow(key, in: rows) { return .element(asFile(row)) } }
        return nil
    }
    func like() -> [String] { lines().filter { $0.lowercased().contains(low) } }
    /// Read again until it is there, for as long as something may still be on its way.
    func appears(within limit: Double) -> Target? {
        let stop = CACurrentMediaTime() + limit
        repeat { _ = snapshot(pid); if let hit = exact() { return hit }; Thread.sleep(forTimeInterval: 0.05) } while CACurrentMediaTime() < stop
        return nil
    }
    if let hit = exact() { return hit }
    // The last read may be from before the step that brought it up, or cut short by a busy app, and only have something
    // like it: "Save" is not the "Save As:" field of a panel that is still opening.
    let coming = stepping || latest[pid]?.partial == true
    if coming || like().isEmpty, let hit = appears(within: coming ? 0.4 : 0) { return hit }
    if like().isEmpty {
        // Words that are only drawn: reading the picture is much quicker than looking through a long list.
        if let spot = drawn(key, pid) { return spot }
        if coming, let hit = appears(within: 1) { return hit }
    }
    for rows in latest[pid]?.lists ?? [] { if let row = findRow(key, in: rows) { return .element(asFile(row)) } }
    // Something you can use, whose name contains it, before a text that does.
    let near = like()
    if let hit = at(near.first { control($0) && $0.components(separatedBy: " = \"")[0].lowercased().contains(low) } ?? near.first) { return hit }
    throw CUError("nothing labelled \"\(key)\": call state")
}

/// Where the picture of the window says this, if it does so in one place. A letter may have been missed at the end.
func drawn(_ words: String, _ pid: pid_t) -> Target? {
    let seen = Snapshot(), q = words.lowercased().trimmingCharacters(in: .whitespaces)
    guard (try? ocr(pid, into: seen)) != nil else { return nil }
    let texts = seen.lines.compactMap { line -> (id: String, words: String)? in
        let parts = line.components(separatedBy: " Text \"")
        return parts.count == 2 ? (parts[0], String(parts[1].dropLast()).lowercased().trimmingCharacters(in: .whitespaces)) : nil
    }
    var hits = texts.filter { $0.words == q }
    if hits.isEmpty, q.count >= 6 { hits = texts.filter { q.hasPrefix($0.words) && q.count - $0.words.count == 1 } }
    guard hits.count == 1, let spot = seen.targets[hits[0].id] else { return nil }
    actNotes.append("note: \"\(clip(words, 40))\" was found by reading the picture")
    return spot
}

/// The part of a long column that is scrolled into view, worked out from the height of one item, and what is chosen in it.
func inView(_ items: [AXUIElement], of list: AXUIElement) -> [AXUIElement] {
    let all = Array(items.prefix(60))
    guard let port = attr(list, kAXParentAttribute).flatMap({ frame($0 as! AXUIElement) }), let a = frame(items[0]), let b = frame(items[1]), a.minX == b.minX, b.minY - a.minY > 4 else { return all }
    let pitch = b.minY - a.minY, from = max(0, Int((port.minY - a.minY) / pitch)), to = min(items.count, Int(((port.maxY - a.minY) / pitch).rounded(.up)))
    guard from < to else { return all }
    let chosen = (attr(list, kAXSelectedChildrenAttribute) as? [AXUIElement]) ?? []
    return Array(items[from..<to]) + chosen.filter { c in !items[from..<to].contains { CFEqual($0, c) } }
}

/// An item of a column stands for the file named in it.
func asFile(_ item: AXUIElement) -> AXUIElement {
    role(item) == "AXRow" ? item : children(item).first { attr($0, kAXFilenameAttribute) != nil } ?? item
}

/// How well a row says this. 2: a cell says exactly this. 1: one contains it.
func rowScore(_ e: AXUIElement, _ q: String, _ depth: Int = 0) -> Int {
    var raw: CFArray?
    guard AXUIElementCopyMultipleAttributeValues(e, [kAXValueAttribute, kAXTitleAttribute, kAXChildrenAttribute] as CFArray, AXCopyMultipleAttributeOptions(rawValue: 0), &raw) == .success, let v = raw as? [AnyObject], v.count == 3 else { return 0 }
    if let s = [v[0], v[1]].lazy.compactMap({ $0 as? String }).first(where: { !$0.isEmpty })?.lowercased() { return s == q ? 2 : (s.contains(q) ? 1 : 0) }
    return depth > 4 ? 0 : (((v[2] as? [AXUIElement]) ?? []).map { rowScore($0, q, depth + 1) }.max() ?? 0)
}

/// "Item 640" is most often row 640: look there first.
func likelyRow(_ wanted: String, in rows: [AXUIElement]) -> AXUIElement? {
    let q = wanted.lowercased()
    guard let n = q.components(separatedBy: CharacterSet.decimalDigits.inverted).last(where: { !$0.isEmpty }).flatMap({ Int($0) }), n < rows.count + 3 else { return nil }
    return [n - 1, n, n + 1, n - 2].first { rows.indices.contains($0) && rowScore(rows[$0], q) == 2 }.map { rows[$0] }
}

/// The row of a long list that says exactly this, wherever the list is scrolled to; else the only one that contains it.
func findRow(_ wanted: String, in rows: [AXUIElement]) -> AXUIElement? {
    let q = wanted.lowercased(), stop = CACurrentMediaTime() + 5
    var near: [AXUIElement] = []
    for start in stride(from: 0, to: rows.count, by: 60) where CACurrentMediaTime() < stop {
        let batch = Array(rows[start..<min(rows.count, start + 60)])
        var got = [Int](repeating: 0, count: batch.count)
        got.withUnsafeMutableBufferPointer { let out = Shared($0); DispatchQueue.concurrentPerform(iterations: batch.count) { out.base[$0] = rowScore(batch[$0], q) } }
        if let i = got.firstIndex(of: 2) { return batch[i] }
        near += zip(batch, got).filter { $0.1 == 1 }.map(\.0)
    }
    return near.count == 1 ? near[0] : nil
}

func element(_ id: Any?, _ pid: pid_t) throws -> AXUIElement {
    guard case .element(let e) = try target(id, pid) else { throw CUError("\(id ?? "") is a screen spot, not an element") }
    return e
}

func replaceText(_ e: AXUIElement, find: String, with: String, _ pid: pid_t) throws {
    guard let whole = attr(e, kAXValueAttribute) as? String else { throw CUError("element has no text") }
    let range = (whole as NSString).range(of: find)
    guard range.location != NSNotFound else { throw CUError("\"\(clip(find, 60))\" not found in text") }
    var cf = CFRange(location: range.location, length: range.length)
    guard let value = AXValueCreate(.cfRange, &cf) else { throw CUError("bad range") }
    AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    guard AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, value) == .success else {
        throw CUError("text range is not selectable here")
    }
    // Replacing the selection keeps the surrounding formatting; typing is the fallback.
    if AXUIElementSetAttributeValue(e, kAXSelectedTextAttribute as CFString, with as CFString) != .success {
        try typeText(with, pid)
    }
}

/// Open/save panels run in another process: posted keystrokes never reach them, so they are driven
/// through accessibility only.
func inPanel(_ e: AXUIElement) -> Bool {
    var node: AXUIElement? = e
    for _ in 0..<20 {
        guard let n = node else { return false }
        if ((attr(n, kAXIdentifierAttribute) as? String) ?? "").hasSuffix("-panel") { return true }
        node = attr(n, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return false
}

func isSaveNameField(_ e: AXUIElement) -> Bool { (attr(e, kAXIdentifierAttribute) as? String) == "saveAsNameTextField" }

/// Point an Open or Save panel at a folder through its own "Go to folder" sheet.
func goToFolder(_ dir: String, _ pid: pid_t) throws {
    func focus() -> AXUIElement? { attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement } }
    postKey(keyCodes["g"]!, [.maskCommand, .maskShift], pid, chars: "G")
    syncEvents()
    guard settled(within: 2, { focus().map { (attr($0, kAXIdentifierAttribute) as? String) == "PathTextField" } ?? false }), let field = focus() else {
        throw CUError("the panel did not open its Go to folder sheet: switch the panel to columns")
    }
    AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, dir as CFString)
    Thread.sleep(forTimeInterval: 0.15)  // it looks the path up as it is entered
    postKey(36, [], pid, chars: "\r")
    syncEvents()
    guard settled(within: 2, { attr(field, kAXRoleAttribute) == nil || (focus().map { !CFEqual($0, field) } ?? true) }) else { throw CUError("the panel did not accept the folder \(dir)") }
    Thread.sleep(forTimeInterval: 0.4)
}

/// The name field of the save panel this control is in. Beside the files, never among them: a full folder has thousands.
func saveNameField(near e: AXUIElement) -> AXUIElement? {
    var top = e
    while !["AXSheet", "AXWindow"].contains(role(top)) { guard let up = attr(top, kAXParentAttribute) else { return nil }; top = up as! AXUIElement }
    func find(_ e: AXUIElement, _ d: Int) -> AXUIElement? {
        if isSaveNameField(e) { return e }
        if d > 8 || ["AXBrowser", "AXOutline", "AXTable", "AXList"].contains(role(e)) { return nil }
        return children(e).lazy.compactMap { find($0, d + 1) }.first
    }
    return find(top, 0)
}

/// Save to a full path from a save panel's name field: go to the folder, then set the file name.
func savePanelGo(_ field: AXUIElement, _ path: String, _ pid: pid_t) throws {
    let full = (path as NSString).expandingTildeInPath
    let name = (full as NSString).lastPathComponent
    // realpath, not URL.resolvingSymlinksInPath: that strips "/private", and the panel shows /tmp as private > tmp.
    let parent = (full as NSString).deletingLastPathComponent
    let dir = realpath(parent, nil).map { found in defer { free(found) }; return String(cString: found) } ?? parent
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue else { throw CUError("folder \(dir) does not exist") }
    var sheet: AXUIElement? = field
    while let s = sheet, role(s) != "AXSheet" && role(s) != "AXWindow" { sheet = attr(s, kAXParentAttribute).map { $0 as! AXUIElement } }
    guard let sheet else { throw CUError("save panel not found") }
    func first(_ e: AXUIElement, _ d: Int = 0, _ pred: (AXUIElement) -> Bool) -> AXUIElement? {
        if pred(e) { return e }
        if d > 14 { return nil }
        for c in children(e) { if let f = first(c, d + 1, pred) { return f } }
        return nil
    }
    func named() -> Bool {
        var found: AXUIElement?
        // The panel rebuilds itself when the folder changes, and may put the old name back while it does.
        for _ in 0..<3 {
            guard settled(within: 1.5, { found = saveNameField(near: sheet); return found != nil }), let again = found else { return false }
            AXUIElementSetAttributeValue(again, kAXValueAttribute as CFString, name as CFString)
            AXUIElementSetAttributeValue(again, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            Thread.sleep(forTimeInterval: 0.15)
            if let now = saveNameField(near: sheet), CFEqual(now, again), (attr(now, kAXValueAttribute) as? String) == name { return true }
        }
        return true
    }
    // The panel's own way takes the same time in every view and however full the folders are.
    do {
        try goToFolder(dir, pid)
        if named() { return }
        throw CUError("the save panel closed")
    } catch { if first(sheet, 0, { role($0) == "AXBrowser" }) == nil { throw error } }
    // Otherwise walk there, which only the column view allows.
    // 1. Root: the boot volume in the sidebar.
    let volume = FileManager.default.displayName(atPath: "/")
    guard let sidebar = first(sheet, 0, { role($0) == "AXOutline" }),
          let row = children(sidebar).first(where: { r in role(r) == "AXRow" && first(r, 0, { (attr($0, kAXValueAttribute) as? String) == volume }) != nil }),
          AXUIElementSetAttributeValue(row, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success
    else { throw CUError("cannot reach \(volume) in the panel sidebar") }
    // 2. Each folder: AXOpen its entry in column i once the column shows it.
    guard let browser = first(sheet, 0, { role($0) == "AXBrowser" }) else { throw CUError("panel has no column view: switch it to columns") }
    for (i, part) in dir.split(separator: "/").map(String.init).enumerated() {
        var entry: AXUIElement?
        let stop = CACurrentMediaTime() + 2
        while entry == nil && CACurrentMediaTime() < stop {
            let cols = lists(browser)
            if cols.count > i {
                entry = children(cols[i]).first { g in children(g).contains { role($0) == "AXTextField" && (attr($0, kAXValueAttribute) as? String) == part } }
            }
            if entry == nil { Thread.sleep(forTimeInterval: 0.03) }
        }
        guard let entry else {
            let seen = lists(browser).map { children($0).compactMap { g in children(g).first { role($0) == "AXTextField" }.flatMap { attr($0, kAXValueAttribute) as? String } }.prefix(8).joined(separator: ",") }
            throw CUError("folder \"\(part)\" not shown in the panel (columns: \(seen.joined(separator: " | ")))")
        }
        AXUIElementPerformAction(entry, "AXOpen" as CFString)  // reports an error but opens
    }
    Thread.sleep(forTimeInterval: 0.1)
    AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, name as CFString)
    AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue)
}

/// The default (Return) or cancel (Escape) button of the sheet or dialog in front, if there is one.
func dialogButton(_ pid: pid_t, cancel: Bool) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    guard let w = userWindow(app) else { return nil }
    let host: AXUIElement
    if let sheet = topSheet(w) { host = sheet }
    else if role(w) == "AXSheet" { host = w }
    else if ["AXDialog", "AXSystemDialog"].contains((attr(w, kAXSubroleAttribute) as? String) ?? "") || (attr(w, kAXModalAttribute) as? Bool) == true { host = w }
    else { return nil }
    if let b = attr(host, (cancel ? kAXCancelButtonAttribute : kAXDefaultButtonAttribute)) { return (b as! AXUIElement) }
    // Open/save panels (another process) don't report one: Cancel, or the last enabled button (Save, Open).
    guard inPanel(host) || ((attr(host, kAXIdentifierAttribute) as? String) ?? "").hasSuffix("-panel") else { return nil }
    var buttons: [AXUIElement] = []
    func scan(_ e: AXUIElement, _ d: Int) {
        if role(e) == "AXButton", (attr(e, kAXEnabledAttribute) as? Bool) != false { buttons.append(e) }
        if d < 12, !["AXBrowser", "AXOutline"].contains(role(e)) { children(e).forEach { scan($0, d + 1) } }
    }
    scan(host, 0)
    return cancel ? buttons.first { (attr($0, kAXTitleAttribute) as? String) == "Cancel" } : buttons.last
}

/// Activate the way `open -a` does (LaunchServices): unlike NSRunningApplication.activate() from a
/// background daemon, this also brings the app's windows forward.
func launchActivate(_ app: NSRunningApplication) {
    guard let url = app.bundleURL else { app.activate(); return }
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = true
    cfg.addsToRecentItems = false
    NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
}

/// Only for the explicit {focus:true} step: cu-core otherwise never takes the screen.
func bringToFront(_ app: NSRunningApplication) {
    // Activation from a background daemon doesn't raise windows: raise the working window too.
    if let w = userWindow(AXUIElementCreateApplication(app.processIdentifier)) { AXUIElementPerformAction(w, kAXRaiseAction as CFString) }
    if isFront(app.processIdentifier) { return }
    launchActivate(app)
    let stop = Date().addingTimeInterval(1.5)
    while !isFront(app.processIdentifier) && Date() < stop { Thread.sleep(forTimeInterval: 0.01) }
}

/// A file in Finder's icon or column view is chosen through the list around it, with nothing pressed.
func selectInList(_ e: AXUIElement) -> Bool {
    guard attr(e, kAXFilenameAttribute) != nil, let item = attr(e, kAXParentAttribute).map({ $0 as! AXUIElement }) else { return false }
    var list: AXUIElement? = item
    for _ in 0..<4 {
        list = list.flatMap { attr($0, kAXParentAttribute) }.map { $0 as! AXUIElement }
        var settable = DarwinBoolean(false)
        guard let l = list else { return false }
        guard AXUIElementIsAttributeSettable(l, kAXSelectedChildrenAttribute as CFString, &settable) == .success, settable.boolValue else { continue }
        AXUIElementSetAttributeValue(l, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        // It can answer with an error and do it all the same, so ask the file.
        AXUIElementSetAttributeValue(l, kAXSelectedChildrenAttribute as CFString, [item] as CFArray)
        return settled(within: 0.4) { (attr(e, kAXSelectedAttribute) as? Bool) == true && ((attr(l, kAXSelectedChildrenAttribute) as? [AXUIElement])?.count ?? 1) == 1 }
    }
    return false
}

/// Otherwise type its name: Finder's type-to-select works in the background, where it ignores clicks.
func selectFileItem(_ e: AXUIElement, _ pid: pid_t) -> Bool {
    if selectInList(e) { return true }
    guard attr(e, kAXURLAttribute) != nil, let name = attr(e, kAXTitleAttribute) as? String ?? attr(e, kAXFilenameAttribute) as? String, !name.isEmpty else { return false }
    // The icons sit in a section, and only the list around that takes the keyboard.
    func takesKeys(_ e: AXUIElement) -> Bool {
        var settable = DarwinBoolean(false)
        return ["AXList", "AXOutline"].contains(role(e)) && AXUIElementIsAttributeSettable(e, kAXFocusedAttribute as CFString, &settable) == .success && settable.boolValue
    }
    var list: AXUIElement? = attr(e, kAXParentAttribute).map { $0 as! AXUIElement }
    for _ in 0..<4 where list.map(takesKeys) != true { list = list.flatMap { attr($0, kAXParentAttribute) }.map { $0 as! AXUIElement } }
    guard let list, takesKeys(list) else { return false }
    AXUIElementSetAttributeValue(list, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    // Type-select restarts after a ~1 s pause: wait out any recent typing so this is a fresh search.
    let quiet = 1.1 - (CACurrentMediaTime() - lastKeyAt)
    if quiet > 0 { Thread.sleep(forTimeInterval: quiet) }
    typeKeys(name, pid)
    return true
}

/// The file a name in a Finder window stands for.
func fileItem(_ e: AXUIElement) -> (item: AXUIElement, url: URL)? {
    guard let window = attr(e, kAXWindowAttribute), !inPanel(e), !CFEqual(window, e) else { return nil }
    var pid: pid_t = 0
    guard AXUIElementGetPid(e, &pid) == .success, NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == "com.apple.finder" else { return nil }
    // A row, a cell and the name in it all stand for the file.
    func named(_ e: AXUIElement, _ depth: Int) -> (AXUIElement, URL)? {
        if ["AXTextField", "AXImage"].contains(role(e)), let url = (attr(e, kAXURLAttribute) as? URL)?.standardizedFileURL, url.isFileURL, attr(e, kAXFilenameAttribute) != nil { return (e, url) }
        return depth == 0 || !["AXRow", "AXCell", "AXGroup"].contains(role(e)) ? nil : children(e).prefix(4).lazy.compactMap { named($0, depth - 1) }.first
    }
    return named(e, 2).map { (item: $0.0, url: $0.1) }
}

/// Rename a file the way a person does: select it, Return, the new name, Return. Finder shows a name written straight
/// into its list without changing the file, so the file itself is asked afterwards.
func renameFile(_ e: AXUIElement, _ url: URL, _ name: String, _ app: NSRunningApplication) throws {
    let pid = app.processIdentifier, old = url.lastPathComponent, new = url.deletingLastPathComponent().appendingPathComponent(name)
    if name == old { return }
    guard !name.isEmpty, !name.contains("/"), !name.contains(":") else { throw CUError("a file name cannot be empty or contain / or :") }
    guard name.lowercased() == old.lowercased() || !FileManager.default.fileExists(atPath: new.path) else { throw CUError("there is already a \"\(name)\" in that folder: nothing was renamed") }
    guard selectRow(e) || selectFileItem(e, pid) || selectChild(e) else { throw CUError("could not select \"\(old)\"") }
    func field() -> AXUIElement? {
        attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }.flatMap { textRoles.contains(role($0)) ? $0 : nil }
    }
    Thread.sleep(forTimeInterval: 0.05)
    postKey(36, [], pid, chars: "\r")
    guard settled(within: 1, { field() != nil }), let editing = field() else { throw CUError("Finder did not let \"\(old)\" be renamed") }
    // Finder leaves the ending out when it is hidden.
    let shown = attr(editing, kAXValueAttribute) as? String ?? old
    let same = shown == old || (shown == url.deletingPathExtension().lastPathComponent && !FileManager.default.fileExists(atPath: url.deletingPathExtension().path))
    let typed = shown != old && old.hasPrefix(shown) && name.hasSuffix(old.dropFirst(shown.count)) ? String(name.dropLast(old.count - shown.count)) : name
    guard same, AXUIElementSetAttributeValue(editing, kAXValueAttribute as CFString, typed as CFString) == .success else {
        postKey(53, [], pid)
        throw CUError("Finder did not let \"\(old)\" be renamed")
    }
    postKey(36, [], pid, chars: "\r")
    guard settled(within: 1.5, { FileManager.default.fileExists(atPath: new.path) }) else { throw CUError("\"\(old)\" is not renamed yet: Finder may be asking something, look at its window") }
    actNotes.append("note: the file is now called \"\(name)\"")
}

/// An item in a collection (a Finder icon) is selected through its container's selection, in the background.
func selectChild(_ e: AXUIElement) -> Bool {
    var child = e
    for _ in 0..<3 {
        guard let parent = attr(child, kAXParentAttribute).map({ $0 as! AXUIElement }) else { return false }
        var settable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(parent, kAXSelectedChildrenAttribute as CFString, &settable) == .success, settable.boolValue {
            guard AXUIElementSetAttributeValue(parent, kAXSelectedChildrenAttribute as CFString, [child] as CFArray) == .success else { return false }
            AXUIElementSetAttributeValue(parent, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            return true
        }
        child = parent
    }
    return false
}

/// A list/table/outline row (or something inside one) is selected the accessibility way, which works
/// in the background; a click is only the fallback.
func selectRow(_ element: AXUIElement) -> Bool {
    var node: AXUIElement? = element
    for _ in 0..<4 {
        guard let n = node else { return false }
        if (attr(n, kAXRoleAttribute) as? String) == "AXRow" {
            guard AXUIElementSetAttributeValue(n, kAXSelectedAttribute as CFString, kCFBooleanTrue) == .success else { return false }
            // Like a click: the list takes keyboard focus, so a following Delete/Return acts on the row.
            if let list = attr(n, kAXParentAttribute) { AXUIElementSetAttributeValue(list as! AXUIElement, kAXFocusedAttribute as CFString, kCFBooleanTrue) }
            return true
        }
        node = attr(n, kAXParentAttribute).map { $0 as! AXUIElement }
    }
    return false
}

/// Perform an action. "Cannot complete" means the app took it and is now busy inside it (an open menu or a
/// modal dialog does exactly this), so it counts as done: repeating it would press twice and close the menu.
func perform(_ e: AXUIElement, _ action: String) -> Bool {
    let r = AXUIElementPerformAction(e, action as CFString)
    return r == .success || r == .cannotComplete
}

func actionNames(_ e: AXUIElement) -> [String] {
    var names: CFArray?
    AXUIElementCopyActionNames(e, &names)
    return (names as? [String]) ?? []
}

func settled(within seconds: Double, _ ok: () -> Bool) -> Bool {
    let stop = CACurrentMediaTime() + seconds
    repeat { if ok() { return true }; Thread.sleep(forTimeInterval: 0.02) } while CACurrentMediaTime() < stop
    return false
}

/// Wait for a pause in the person's typing. macOS brings its record of the last key press up to date only now and then,
/// so one look can call someone who is mid-word quiet for a second: the pause has to hold while we watch.
/// False if there was none in time. `sure`: quiet for this long needs no watching.
func typingPause(within limit: Double, sure: Double) -> Bool {
    let stop = CACurrentMediaTime() + limit
    var calm: CFTimeInterval?
    while true {
        let quiet = CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .keyDown), now = CACurrentMediaTime()
        if quiet > sure { return true }
        if quiet < 0.6 { calm = nil } else if let since = calm { if now - since > 0.7 { return true } } else { calm = now }
        if now > stop { return false }
        Thread.sleep(forTimeInterval: 0.03)
    }
}

/// Work behind leaves a person's typing alone, with one exception: an open menu takes the whole keyboard, whoever
/// opened it, and what they type meanwhile goes to its app. So open one only in a pause.
func beforeMenu() throws {
    if !typingPause(within: 10, sure: 3) { throw CUError("you are typing, and opening a menu now would take your keys, so it was not opened") }
}

/// A double click or a right click. Where the app offers "open" or "show menu" itself, that is used: it needs no pointer.
func pressOnce(_ target: Target, _ app: NSRunningApplication, right: Bool) throws {
    if right { try beforeMenu() }
    switch target {
    case .point(let p):
        // What lies there can show its menu itself. A right click sent to a window behind others often shows none.
        var hit: AXUIElement?
        if right, AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(app.processIdentifier), Float(p.x), Float(p.y), &hit) == .success,
           let e = hit.flatMap({ ancestor($0, withAction: kAXShowMenuAction) }), perform(e, kAXShowMenuAction) { return }
        mouseClick(p, app, count: right ? 1 : 2, right: right)
    case .element(let e):
        if actionNames(e).contains(right ? kAXShowMenuAction : "AXOpen"), perform(e, right ? kAXShowMenuAction : "AXOpen") { return }
        if actionNames(e).contains("AXScrollToVisible") { _ = perform(e, "AXScrollToVisible") }
        guard let f = frame(e), f.width > 0, f.height > 0 else { throw CUError("cannot locate that control") }
        mouseClick(CGPoint(x: f.midX, y: f.midY), app, element: e, count: right ? 1 : 2, right: right)
    }
}

/// Open a pop-up and press the option with this title. A missing option is an error that lists the real ones.
func choose(_ e: AXUIElement, _ title: String, _ pid: pid_t) throws {
    let q = title.lowercased()
    if text(attr(e, kAXValueAttribute)).lowercased() == q { return }
    try beforeMenu()
    AXUIElementSetMessagingTimeout(e, 0.06)  // the app answers only once its menu has closed again: don't wait for that
    defer { AXUIElementSetMessagingTimeout(e, 0) }
    guard perform(e, kAXPressAction) || perform(e, kAXShowMenuAction) else { throw CUError("the pop-up did not open") }
    let app = AXUIElementCreateApplication(pid)
    func menu() -> AXUIElement? { (children(e) + children(app)).first { role($0) == "AXMenu" } }
    func called(_ item: AXUIElement) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].lazy.compactMap { attr(item, $0) as? String }.first { !$0.isEmpty } ?? ""
    }
    // Web pages list the options directly under the pop-up, native menus inside a menu; names can arrive late.
    var items: [AXUIElement] = [], titles: [String] = [], since = CACurrentMediaTime()
    func wanted() -> Int? { let low = titles.map { $0.lowercased() }; return low.firstIndex(of: q) ?? low.firstIndex { $0.hasPrefix(q) } }
    _ = settled(within: 1.2) {
        for list in [menu().map(children) ?? [], children(e).filter { role($0) == "AXMenuItem" }] {
            let names = list.map(called)
            guard names.contains(where: { !$0.isEmpty }) else { continue }
            if names != titles { since = CACurrentMediaTime() }
            items = list; titles = names
            return wanted() != nil || CACurrentMediaTime() - since > 0.3
        }
        return false
    }
    guard let i = wanted() else {
        if let m = menu() { _ = perform(m, kAXCancelAction) }
        throw CUError(items.isEmpty ? "its menu has no readable options: click it, then read again"
            : "no option \"\(clip(title, 60))\"; options: " + titles.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))
    }
    guard perform(items[i], kAXPressAction) else { throw CUError("the option did not press") }
    _ = settled(within: 0.5) { menu() == nil && text(attr(e, kAXValueAttribute)).lowercased() == titles[i].lowercased() }
}

func setSwitch(_ e: AXUIElement, _ value: Any) throws {
    let word = "\(value)".lowercased(), on = ["1", "true", "on", "yes", "checked", "selected"].contains(word)
    guard on || ["0", "false", "off", "no", "unchecked", "unselected", ""].contains(word) else { throw CUError("this control only takes true or false") }
    let now = { text(attr(e, kAXValueAttribute)) == "1" }
    if now() == on { return }
    guard perform(e, kAXPressAction) else { throw CUError("could not press it") }
    if !settled(within: 0.4, { now() == on }) { throw CUError("pressed, but it is still \(on ? "off" : "on")") }
}

/// A slider or stepper: set it, else step there, else press the track where the value sits.
func setNumber(_ e: AXUIElement, _ value: Any, _ pid: pid_t) throws {
    guard let want = (value as? NSNumber)?.doubleValue ?? (value as? String).flatMap({ Double($0.trimmingCharacters(in: CharacterSet(charactersIn: " %"))) }) else { throw CUError("this control needs a number") }
    func bound(_ name: String, _ other: Double) -> Double { (attr(e, name) as? NSNumber)?.doubleValue ?? other }
    let read = { (attr(e, kAXValueAttribute) as? NSNumber)?.doubleValue ?? (attr(e, kAXValueAttribute) as? String).flatMap(Double.init) ?? 0 }
    let lo = bound(kAXMinValueAttribute, 0), hi = bound(kAXMaxValueAttribute, 1), slider = role(e) == "AXSlider"
    let near = max((hi - lo) * 0.004, 1e-6)
    if slider, want < lo || want > hi { throw CUError("range is \(lo)..\(hi)") }
    if AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, want as CFNumber) == .success, settled(within: 0.3, { abs(read() - want) <= near }) { return }
    func nudge() -> Double {
        let was = read()
        guard perform(e, was < want ? kAXIncrementAction : kAXDecrementAction) else { return 0 }
        _ = settled(within: 0.3) { read() != was }
        return abs(read() - was)
    }
    if abs(read() - want) > near {
        let step = nudge(), left = step > 0 ? abs(read() - want) / step : .infinity
        if left <= 100, abs(left - left.rounded()) < 0.02 { for _ in 0..<Int(left.rounded()) where nudge() == 0 { break } }
    }
    if abs(read() - want) <= near { return }
    if slider, let f = frame(e), hi > lo {
        let vertical = f.height > f.width, inset = min(f.width, f.height) / 2
        var aim = want
        for _ in 0..<4 {
            let t = CGFloat((min(hi, max(lo, aim)) - lo) / (hi - lo)), start = read()
            clickAt(vertical ? CGPoint(x: f.midX, y: f.maxY - inset - t * (f.height - 2 * inset)) : CGPoint(x: f.minX + inset + t * (f.width - 2 * inset), y: f.midY), pid)
            syncEvents()
            guard settled(within: 0.3, { read() != start }) else { break }
            if abs(read() - want) <= near * 2 { return }
            aim += want - read()
        }
    }
    if abs(read() - want) > near * 2 { actNotes.append("note: the closest it went to \(want) is \(read())") }
}

/// Symbols on keys and buttons, and the names accessibility gives them.
let sameName: [Set<String>] = [
    ["×", "✕", "*", "x", "multiply", "multiply by", "times"], ["÷", "/", "divide", "divide by"],
    ["−", "–", "-", "subtract", "minus"], ["+", "add", "plus"], ["=", "equals", "equal"],
    ["%", "per cent", "percent", "percentage"], ["±", "+/-", "+/−", "⁺⁄₋", "change sign", "plus minus", "positive negative", "negate"],
    ["(", "open bracket", "open parenthesis", "left parenthesis"], [")", "close bracket", "close parenthesis", "right parenthesis"],
    [".", "decimal", "point", "decimal point", "decimal separator"], ["√", "square root"], ["c", "ac", "clear", "all clear"],
    ["×", "✕", "x", "close"], ["…", "⋯", "•••", "more", "more options"], ["←", "‹", "back"], ["→", "›", "forward"],
]

/// A file's name opens with only the part before ".txt" selected. Typing "new.txt" there would give "new.txt.txt".
func takeWholeName(_ f: AXUIElement, _ typed: String) {
    guard textRoles.contains(role(f)), let now = attr(f, kAXValueAttribute) as? NSString, now.length < 256,
          let picked = attr(f, kAXSelectedTextRangeAttribute), CFGetTypeID(picked) == AXValueGetTypeID() else { return }
    var range = CFRange()
    guard AXValueGetValue(picked as! AXValue, .cfRange, &range), range.location == 0, range.length > 0, range.length < now.length else { return }
    let rest = now.substring(from: range.length), name = typed.trimmingCharacters(in: .newlines)
    guard rest.hasPrefix("."), rest.count > 1, !rest.dropFirst().contains(where: { !$0.isLetter && !$0.isNumber }), !name.contains("\n") else { return }
    if name.lowercased().hasSuffix(rest.lowercased()) {
        var all = CFRange(location: 0, length: now.length)
        AXUIElementSetAttributeValue(f, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &all)!)
    } else if !(name as NSString).pathExtension.isEmpty {
        actNotes.append("note: only the part before \"\(rest)\" was selected, so the name now ends in \"\(rest)\"")
    }
}

/// What is drawn on a canvas never reaches the accessibility tree, so a drag is judged by its pixels.
struct Picture { let window: CGWindowID, gray: [UInt8], width: Int, height: Int }
var lastPicture: (Picture, at: CFTimeInterval)?

func picture(_ window: (id: CGWindowID, bounds: CGRect), _ app: NSRunningApplication) -> Picture? {
    guard CGPreflightScreenCaptureAccess() else {
        // Without Screen Recording, the separately installed cu that has it takes the picture.
        guard FileManager.default.isExecutableFile(atPath: otherEngine), let name = app.localizedName,
              let path = (try? screenshot(["app": name]))?.split(separator: " ").first.map(String.init) else { return nil }
        defer { try? FileManager.default.removeItem(atPath: path) }
        return CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
            .flatMap { grayed($0, window, Int(window.bounds.width), Int(window.bounds.height)) }
    }
    let done = DispatchSemaphore(value: 0)
    final class Box { var image: CGImage? }
    let box = Box()
    SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: true) { content, _ in
        guard let target = content?.windows.first(where: { $0.windowID == window.id }) else { done.signal(); return }
        let setup = SCStreamConfiguration()
        setup.width = Int(window.bounds.width); setup.height = Int(window.bounds.height)
        setup.showsCursor = false; setup.ignoreShadowsSingleWindow = true
        SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: target), configuration: setup) { image, _ in
            box.image = image; done.signal()
        }
    }
    guard done.wait(timeout: .now() + 1.2) == .success, let image = box.image else { return nil }
    return grayed(image, window, image.width, image.height)
}

func grayed(_ image: CGImage, _ window: (id: CGWindowID, bounds: CGRect), _ width: Int, _ height: Int) -> Picture? {
    guard width > 0, height > 0 else { return nil }
    var gray = [UInt8](repeating: 0, count: width * height)
    let drawn = gray.withUnsafeMutableBytes { bytes -> Bool in
        guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height)); return true
    }
    return drawn ? Picture(window: window.id, gray: gray, width: width, height: height) : nil
}

/// Whether the area a drag covered looks different afterwards. A few stray pixels do not count.
func marked(_ a: Picture, _ b: Picture, _ area: CGRect) -> Bool? {
    guard a.window == b.window, a.width == b.width, a.height == b.height else { return nil }
    let r = area.insetBy(dx: -10, dy: -10).intersection(CGRect(x: 0, y: 0, width: a.width, height: a.height))
    guard !r.isNull else { return nil }
    var changed = 0
    for y in Int(r.minY)..<Int(r.maxY) { for x in Int(r.minX)..<Int(r.maxX) {
        if abs(Int(a.gray[y * a.width + x]) - Int(b.gray[y * a.width + x])) > 20 { changed += 1; if changed >= 20 { return true } }
    } }
    return false
}

/// A continuous drag is one bounded gesture on the front window. Never leave
/// the mouse down on cancellation or continue onto another app.
func dragPath(_ points:[[Double]], _ app:NSRunningApplication) throws {
    let pid=app.processIdentifier
    guard isFront(pid),let window=windowInfo(pid),(2...128).contains(points.count),
          !CGEventSource.buttonState(.hidSystemState,button:.left) else {throw CUError("Bring the target window forward and release the mouse first")}
    var path=[CGPoint]()
    for pair in points {
        guard pair.count==2 else {throw CUError("Expected [x,y]")}
        let end=CGPoint(x:pair[0],y:pair[1])
        guard window.bounds.contains(end),topWindowOwner(at:end)==pid else {throw CUError("Drag must stay inside the visible target window")}
        if let start=path.last {
            let dx=end.x-start.x,dy=end.y-start.y
            let n=max(1,Int(ceil(hypot(dx,dy)/6)))
            guard path.count+n<=800 else {throw CUError("Split this long path into smaller gestures")}
            for i in 1...n {path.append(CGPoint(x:start.x+dx*Double(i)/Double(n),y:start.y+dy*Double(i)/Double(n)))}
        } else {path.append(end)}
    }
    func postMouse(_ type:CGEventType,_ p:CGPoint) {
        let event=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:p,mouseButton:.left)
        event?.setIntegerValueField(.mouseEventClickState,value:1)
        event?.post(tap:.cghidEventTap)
    }
    // Strokes follow each other, so the picture after one is the picture before the next.
    let recent=lastPicture.flatMap{$0.0.window==window.id && CACurrentMediaTime()-$0.at<3 ? $0.0:nil}
    let before=recent ?? picture(window,app)
    lastPicture=nil
    var last=path[0]
    postMouse(.mouseMoved,last);postMouse(.leftMouseDown,last)
    do {
        defer {postMouse(.leftMouseUp,last)}
        try follow()
    }
    guard let before else {return}
    usleep(90000)
    guard let after=picture(window,app) else {return}
    lastPicture=(after,CACurrentMediaTime())
    let xs=path.map(\.x),ys=path.map(\.y)
    let area=CGRect(x:xs.min()!-window.bounds.minX,y:ys.min()!-window.bounds.minY,width:xs.max()!-xs.min()!,height:ys.max()!-ys.min()!)
    if let ink=marked(before,after,area) {
        actNotes.append(ink ? "# drawn: the picture changed along this drag":"# drawn: nothing appeared along this drag. If it was meant to draw, choose the drawing tool again. Many boards go back to Selection after one shape unless the tool is locked.")
    }
    func follow() throws {
    usleep(65000)
    for (i,p) in path.dropFirst().enumerated() {
        guard isFront(pid),CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.mouseMoved)>0.04,
              i%6 != 0 || (windowInfo(pid)?.id==window.id && topWindowOwner(at:p)==pid) else {throw CUError("Drag interrupted. Inspect the result before continuing.")}
        postMouse(.leftMouseDragged,p);last=p;usleep(6000)
    }
    }
}

func runStep(_ step: [String: Any], _ app: NSRunningApplication) throws {
    let pid = app.processIdentifier
    defer { syncEvents() }
    if let path=step["drag"] as? [[Double]] {try dragPath(path,app);return}
    lastPicture=nil
    if let id = step["double_click"] ?? step["right_click"] {
        try pressOnce(try target(id, pid), app, right: step["double_click"] == nil)
    } else if let id = step["click"] {
        switch try target(id, pid) {
        case .point(let p): mouseClick(p, app)
        case .element(let e):
            // A link or button inside a list row means "open/press it", not "select the row".
            let opens = ["AXLink", "AXButton"].contains(role(e))
            if ["AXPopUpButton", "AXMenuButton"].contains(role(e)) { try beforeMenu() }
            // Save, Next, OK: often enabled a moment after the field before them is filled in.
            let enabled = { (attr(e, kAXEnabledAttribute) as? Bool) != false }
            if role(e) == "AXButton", !settled(within: 0.5, enabled) {
                // An Open or Save panel can keep its buttons greyed out for as long as its app is behind another one.
                guard !isFront(pid), inPanel(e), let user = frontPid().flatMap({ NSRunningApplication(processIdentifier: $0) }) else { throw CUError("\(id) is greyed out: something before it is still missing") }
                takeKeyBack()
                bringToFront(app)
                defer { if isFront(pid) { bringToFront(user) } }
                guard settled(within: 1.2, enabled) else { throw CUError("\(id) is greyed out: something before it is still missing") }
                AXUIElementPerformAction(e, kAXPressAction as CFString)
                _ = settled(within: 0.6) { attr(e, kAXRoleAttribute) == nil }
                actNotes.append("note: this panel only takes that button in front, so the app came forward for a moment")
                return
            }
            // SwiftUI elements with no actions still answer AXPress with success and do nothing.
            var acts: CFArray?
            AXUIElementCopyActionNames(e, &acts)
            let pressable = ((acts as? [String]) ?? [kAXPressAction]).contains(kAXPressAction)
            // A button that closes its own sheet or window is gone by the time the press returns: it worked.
            let pressed = pressable && (perform(e, kAXPressAction) || attr(e, kAXRoleAttribute) == nil)
            // Save and Open close their panel. One still loading a full folder drops the press: once more when it is ready.
            if pressed, role(e) == "AXButton", inPanel(e), let main = dialogButton(pid, cancel: false), CFEqual(main, e) {
                func through() -> Bool { attr(e, kAXRoleAttribute) == nil || dialogButton(pid, cancel: false).map { !CFEqual($0, e) } ?? true }
                for _ in 0..<2 where !settled(within: 1, through) && enabled() { _ = perform(e, kAXPressAction) }
            }
            // Clicking a text field means putting the caret in it. The name of a file in a list says yes to that and
            // stays as it was: there a click selects the row.
            if !pressed && textRoles.contains(role(e)),
               AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success {
                if !settled(within: 0.15, { (attr(e, kAXFocusedAttribute) as? Bool) == true }) { _ = selectRow(e) || selectInList(e) }
                return
            }
            if !pressed && (opens || !selectRow(e)) && (opens || !selectFileItem(e, pid)) && (opens || !selectChild(e)) {
                guard let f = frame(e) else { throw CUError("cannot press or locate \(id)") }
                // A tall tile (an App Store result with its preview image): click its title area, top left,
                // where a person would; the middle is often a picture with its own action.
                let p = f.height > 120 ? CGPoint(x: f.minX + min(f.width / 2, 60), y: f.minY + 30) : CGPoint(x: f.midX, y: f.midY)
                mouseClick(p, app, element: e)
            }
        }
    } else if let id = step["set"] {
        setting = true
        defer { setting = false }
        let e = try element(id, pid)
        if isSaveNameField(e), let path = step["value"] as? String, path.contains("/") { return try savePanelGo(e, path, pid) }
        if let path = step["value"] as? String, path.hasPrefix("/") || path.hasPrefix("~/"), textRoles.contains(role(e)), inPanel(e), try openPanelGo(path, pid) { return }
        // The pop-up with the folder to save in only lists a few: any other goes in as a path.
        if role(e) == "AXPopUpButton", inPanel(e), let path = step["value"] as? String, path.hasPrefix("/") || path.hasPrefix("~/"), let field = saveNameField(near: e) {
            return try savePanelGo(field, (path as NSString).appendingPathComponent(attr(field, kAXValueAttribute) as? String ?? "Untitled"), pid)
        }
        if let name = step["value"] as? String, let file = fileItem(e) { return try renameFile(file.item, file.url, name, app) }
        let given = step["value"] ?? ""
        switch role(e) {
        case "AXPopUpButton", "AXMenuButton": return try choose(e, "\(given)", pid)
        case "AXCheckBox", "AXRadioButton": return try setSwitch(e, given)
        case "AXSlider", "AXIncrementor", "AXStepper": return try setNumber(e, given, pid)
        case "AXStaticText": throw CUError("that is only a text: set the control next to it")
        default: break
        }
        let v: CFTypeRef = (step["value"] as? NSNumber) ?? ((step["value"] as? String ?? "") as CFString)
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)  // so a following Return goes here
        let r = AXUIElementSetAttributeValue(e, kAXValueAttribute as CFString, v)
        guard r == .success else { throw CUError("value not settable (\(r.rawValue)); try click + type") }
        // A search field searches when confirmed, as if Return was pressed. SwiftUI fields only
        // listen for the real key, so send that when it can reach the app; else the AX confirm.
        if (attr(e, kAXSubroleAttribute) as? String) == "AXSearchField" || role(e) == "AXSearchField" {
            if (preferKeyEvents || isFront(pid)) && !inPanel(e) { postKey(36, [], pid, chars: "\r") }
            else { AXUIElementPerformAction(e, "AXConfirm" as CFString) }
        }
    } else if let id = step["select"] {
        // Select text (to format it with a menu, or replace it by typing).
        let e = try element(id, pid)
        guard let whole = attr(e, kAXValueAttribute) as? String else { throw CUError("element has no text") }
        let find = step["find"] as? String ?? ""
        let range = find.isEmpty ? NSRange(location: 0, length: (whole as NSString).length) : (whole as NSString).range(of: find)
        guard range.location != NSNotFound else { throw CUError("\"\(clip(find, 60))\" not found in text") }
        var cf = CFRange(location: range.location, length: range.length)
        AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        guard AXUIElementSetAttributeValue(e, kAXSelectedTextRangeAttribute as CFString, AXValueCreate(.cfRange, &cf)!) == .success else {
            throw CUError("text range is not selectable here")
        }
    } else if let s = step["type"] as? String {
        try typeText(s, pid)
    } else if let k = step["key"] as? String {
        try pressKey(k, pid)
    } else if let id = step["replace"] {
        try replaceText(try element(id, pid), find: step["find"] as? String ?? "", with: step["with"] as? String ?? "", pid)
    } else if let path = step["menu"] as? String {
        let item = try resolveMenu(pid, path)
        // A background app's menus report "disabled" until it is active (stale validation): press anyway
        // and let the diff tell. In front, disabled is real.
        guard !isFront(pid) || (attr(item, kAXEnabledAttribute) as? Bool) != false else {
            throw CUError("menu item \"\(path)\" is disabled (select or focus what it applies to first)")
        }
        let r = AXUIElementPerformAction(item, kAXPressAction as CFString)
        guard r == .success else { throw CUError("menu item did not press (\(r.rawValue))") }
    } else if let id = step["scroll"] {
        var point = CGPoint.zero
        var el: AXUIElement?
        switch try target(id, pid) {
        case .point(let p): point = p
        case .element(let e): el = e; if let f = frame(e) { point = CGPoint(x: f.midX, y: f.midY) }
        }
        // No dy: bring that element into view (its scroll view moves, in the background).
        guard let dyNum = step["dy"] as? NSNumber else {
            guard let e = el, AXUIElementPerformAction(e, "AXScrollToVisible" as CFString) == .success else {
                throw CUError("this element can't scroll itself into view: give dy (points, + down)")
            }
            return
        }
        // dy in points, positive = further down the page (like reading on).
        let dy = dyNum.doubleValue
        // In front with nothing covering the spot: scroll as a hand would. Web views ignore scroll events
        // addressed to their process, and a page's text does not always show that it moved.
        if isFront(pid), topWindowOwner(at: point) == pid {
            var left = Int(dy)
            while left != 0 {
                let part = max(-120, min(120, left)); left -= part
                let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-part), wheel2: 0, wheel3: 0)
                e?.location = point
                e?.post(tap: .cgSessionEventTap)
                Thread.sleep(forTimeInterval: 0.008)
            }
            Thread.sleep(forTimeInterval: 0.1)
            return
        }
        let before = snapshot(pid).keys
        func moved() -> Bool { Thread.sleep(forTimeInterval: 0.12); return snapshot(pid).keys != before }
        // 1. The scroll view's own page actions: background-safe wherever offered.
        if let e = el, let host = ancestor(e, withAction: dy > 0 ? "AXScrollDownByPage" : "AXScrollUpByPage") {
            let pages = max(1, Int((abs(dy) / 400).rounded()))
            for _ in 0..<pages { AXUIElementPerformAction(host, (dy > 0 ? "AXScrollDownByPage" : "AXScrollUpByPage") as CFString) }
            if moved() { return }
        }
        // 2. A wheel turn at that spot.
        scrollAt(point, dy: dy, pid)
        // 3. No movement (a view that ignores background wheel events): move its scroll bar instead.
        if !moved(), let e = el, let bar = scrollBar(of: e),
           let v = (attr(bar, kAXValueAttribute) as? NSNumber)?.doubleValue,
           let area = attr(bar, kAXParentAttribute).map({ $0 as! AXUIElement }), let f = frame(area) {
            let content = (attr(area, kAXContentsAttribute) as? [AXUIElement])?.first.flatMap(frame)?.height ?? f.height * 3
            let next = max(0, min(1, v + dy / max(1, content - f.height)))
            AXUIElementSetAttributeValue(bar, kAXValueAttribute as CFString, NSNumber(value: next))
        }
    } else if let ms = (step["wait"] as? NSNumber)?.doubleValue {
        Thread.sleep(forTimeInterval: min(ms, 10000) / 1000)
    } else if step["quit"] != nil {
        let r = AXUIElementPerformAction(try quitItem(pid), kAXPressAction as CFString)
        guard r == .success else { throw CUError("Quit did not press (\(r.rawValue))") }
    } else if step["focus"] != nil {
        bringToFront(app)
    } else if step["move"] != nil || step["size"] != nil {
        let ax = AXUIElementCreateApplication(pid)
        guard let window = userWindow(ax) else { throw CUError("no window") }
        if let m = step["move"] as? [NSNumber], m.count == 2 {
            var p = CGPoint(x: m[0].doubleValue, y: m[1].doubleValue)
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, AXValueCreate(.cgPoint, &p)!)
        }
        if let s = step["size"] as? [NSNumber], s.count == 2 {
            var z = CGSize(width: s[0].doubleValue, height: s[1].doubleValue)
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, AXValueCreate(.cgSize, &z)!)
        }
    } else {
        throw CUError("unknown step \(json(step))")
    }
}

/// Lines that changed between two snapshots, compared without ids.
func diff(_ before: Snapshot, _ after: Snapshot) -> String {
    var old: [String: Int] = [:]
    for k in before.keys { old[k, default: 0] += 1 }
    var added: [String] = []
    for (i, k) in after.keys.enumerated() {
        if let n = old[k], n > 0 { old[k] = n - 1 } else { added.append("+ " + after.lines[i]) }
    }
    var removed = before.keys.filter { k in
        if let n = old[k], n > 0 { old[k] = n - 1; return true }
        return false
    }.map { "- " + $0 }
    if added.isEmpty && removed.isEmpty { return "(no visible change)" }
    // A closed sheet or page: name a few gone lines, not all of them.
    if removed.count > 12 { removed = Array(removed.prefix(4)) + ["- (and \(removed.count - 4) more lines gone)"] }
    if added.count + removed.count > 80 {
        let shown = after.lines.prefix(120)
        let rest = after.lines.count > shown.count ? "\n(+\(after.lines.count - shown.count) more lines: state with find to narrow)" : ""
        return "(large change: new state)\n" + shown.joined(separator: "\n") + rest
    }
    return (removed + added).joined(separator: "\n")
}

/// One line naming what each step acted on, so the agent can verify without cross-referencing ids.
func describe(_ steps: [[String: Any]], _ snap: Snapshot) -> String {
    var byId: [String: String] = [:]
    for line in snap.lines { if let sp = line.firstIndex(of: " ") { byId[String(line[..<sp])] = String(line[line.index(after: sp)...]) } }
    func name(_ id: Any?) -> String {
        if let s = id as? String { return byId[s].map { String($0.prefix(60)) } ?? s }
        if let xy = id as? [NSNumber] { return "[" + xy.map { "\(Int($0.doubleValue))" }.joined(separator: ",") + "]" }
        return "\(id ?? "")"
    }
    let parts: [String] = steps.map { st in
        if st["drag"] != nil {return "drag"}
        if let id = st["click"] { return "click " + name(id) }
        if let id = st["double_click"] { return "double-click " + name(id) }
        if let id = st["right_click"] { return "right-click " + name(id) }
        if let id = st["set"] { return "set " + name(id) }
        if let id = st["replace"] { return "replace in " + name(id) }
        if let id = st["select"] { return "select in " + name(id) }
        if let t = st["type"] as? String { return "type \"" + clip(t, 40) + "\"" }
        if let k = st["key"] as? String { return "key " + k }
        if let m = st["menu"] as? String { return "menu " + m }
        if let id = st["scroll"] { return (st["dy"] as? NSNumber).map { "scroll " + name(id) + " by \($0.intValue)" } ?? "scroll to " + name(id) }
        if let ms = st["wait"] as? NSNumber { return "wait \(ms.intValue) ms" }
        return st.keys.sorted().joined(separator: ",")
    }
    if parts.count > 6 { return "did: \(parts.count) steps (\(parts.prefix(2).joined(separator: "; ")); ... \(parts.last!))\n" }
    return "did: " + parts.joined(separator: "; ") + "\n"
}

/// Wait until the app's UI has been still for 40 ms (max 400 ms).
func quiesce(_ pid: pid_t) {
    guard watch(pid) else { return Thread.sleep(forTimeInterval: 0.1) }
    let start = CACurrentMediaTime()
    Thread.sleep(forTimeInterval: 0.02)
    while CACurrentMediaTime() - start < 0.4 && CACurrentMediaTime() - lastChange(pid) < 0.04 { Thread.sleep(forTimeInterval: 0.01) }
}

/// Wait until the app has finished reacting, then read it once (waits out spinners up to 4 s).
func settle(_ pid: pid_t) -> Snapshot {
    if watch(pid) {
        let start = CACurrentMediaTime()
        while CACurrentMediaTime() - start < 0.4 {
            Thread.sleep(forTimeInterval: 0.01)
            let now = CACurrentMediaTime()
            if now - start > 0.01 && now - lastChange(pid) > 0.025 { break }
        }
        var snap = snapshot(pid)
        let spin = CACurrentMediaTime()
        while snap.busy && CACurrentMediaTime() - spin < 4 {
            Thread.sleep(forTimeInterval: 0.15)
            snap = snapshot(pid)
        }
        return snap
    }
    // No notifications: re-read until two reads agree, max ~300 ms.
    var prev = snapshot(pid)
    let stop = Date().addingTimeInterval(0.3)
    while Date() < stop {
        Thread.sleep(forTimeInterval: 0.015)
        let next = snapshot(pid)
        if next.keys == prev.keys { return next }
        prev = next
    }
    return prev
}

// MARK: - Focus without raise (SkyLight window-server records, as used by yabai)
// Tells an app one of its windows is now key, without activating the app or moving any window:
// window commands (Save, Close, Select All...) then run while the user's app stays in front.

typealias PostRecordFn = @convention(c) (UnsafeRawPointer, UnsafeRawPointer) -> Int32
typealias PSNForPIDFn = @convention(c) (pid_t, UnsafeMutableRawPointer) -> Int32
typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> Int32
let postRecord: PostRecordFn? = dlsym(skyLight, "SLPSPostEventRecordTo").map { unsafeBitCast($0, to: PostRecordFn.self) }
let psnForPID: PSNForPIDFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "GetProcessForPID").map { unsafeBitCast($0, to: PSNForPIDFn.self) }
let axGetWindow: AXGetWindowFn? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map { unsafeBitCast($0, to: AXGetWindowFn.self) }

/// The window the user works in: the focused one unless that is a helper panel (Notes reports its tiny
/// Writing Tools window as focused), then the main window.
func userWindow(_ app: AXUIElement) -> AXUIElement? {
    let real: Set<String> = ["AXStandardWindow", "AXDialog", "AXSystemDialog"]
    func ok(_ w: AXUIElement) -> Bool { real.contains((attr(w, kAXSubroleAttribute) as? String) ?? "") }
    let focused = attr(app, kAXFocusedWindowAttribute).map { $0 as! AXUIElement }
    if let f = focused, ok(f) { return f }
    let main = attr(app, kAXMainWindowAttribute).map { $0 as! AXUIElement }
    if let m = main, ok(m) { return m }
    return focused ?? main ?? (attr(app, kAXWindowsAttribute) as? [AXUIElement])?.first
}

func focusedWindowID(_ pid: pid_t) -> UInt32 {
    let a = AXUIElementCreateApplication(pid)
    var w: UInt32 = 0
    if let f = userWindow(a) { _ = axGetWindow?(f, &w) }
    return w
}

func record(_ pid: pid_t, _ window: UInt32, type: UInt8, focus: UInt8) {
    guard let postRecord, let psnForPID else { return }
    var psn = [UInt32](repeating: 0, count: 2)
    guard psnForPID(pid, &psn) == 0 else { return }
    var b = [UInt8](repeating: 0, count: 0xf8)
    b[0x04] = 0xf8; b[0x08] = type
    if focus != 0 { b[0x8a] = focus }
    if type == 0x01 || type == 0x02 { b[0x3a] = 0x10; for i in 0x20..<0x30 { b[i] = 0xff } }
    withUnsafeBytes(of: window) { for i in 0..<4 { b[0x3c + i] = $0[i] } }
    _ = postRecord(psn, b)
}

/// The app behind that has been told its window is key. The person's app is told nothing, so it keeps their keyboard.
var keyHolder: pid_t?

func giveKey(_ pid: pid_t) {
    if keyHolder == pid { return }
    takeKeyBack()
    let window = focusedWindowID(pid)
    record(pid, window, type: 0x0d, focus: 0x01)
    record(pid, window, type: 0x01, focus: 0)
    record(pid, window, type: 0x02, focus: 0)
    keyHolder = pid
    Thread.sleep(forTimeInterval: 0.02)
}

func takeKeyBack() {
    guard let pid = keyHolder else { return }
    keyHolder = nil
    if !isFront(pid) { record(pid, focusedWindowID(pid), type: 0x0d, focus: 0x02) }
}

/// Run steps with the app's window key and the person's app still in front. An open menu closes when its app loses
/// the key, so with one open the app keeps it until the next steps have used the menu.
func withKeyWindow(_ app: NSRunningApplication, _ body: () throws -> Void) throws {
    guard postRecord != nil, !isFront(app.processIdentifier) else { return try body() }
    giveKey(app.processIdentifier)
    preferKeyEvents = true
    defer { preferKeyEvents = false }
    try body()
}

var lastActAt: CFTimeInterval = -100
var stepping = false   // another step ran just before this one, so what it names may still be on its way

func act(_ args: [String: Any]) throws -> String {
    // Quitting an app that isn't running is already done: don't launch it just to quit.
    if let steps = args["steps"] as? [[String: Any]], steps.first?["quit"] != nil, runningApp(args["app"] as? String ?? "") == nil {
        return "did: quit (it was not running)"
    }
    let app = try appFor(args)
    let pid = app.processIdentifier
    let steps: [[String: Any]]
    if let list = args["steps"] as? [[String: Any]] {
        steps = list
    } else if let s = args["steps"] as? String, let data = s.data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
        steps = list
    } else {
        throw CUError("steps must be a list like [{\"click\":\"e3\"}]")
    }
    let returnState = (args["return_state"] as? Bool) ?? true
    let user = NSWorkspace.shared.frontmostApplication, start = CACurrentMediaTime()
    defer { stayBehind(args, user, since: start) }
    actNotes = []
    if CACurrentMediaTime() - lastActAt > 10 { skipReturn = false }
    let before = latest[pid] ?? snapshot(pid)
    // A menu closes when its app loses the keyboard. Some apps list closed menus as well: those were there before.
    let holding = keyHolder == pid || !before.menu
    defer { if !holding || latest[pid]?.menu != true { takeKeyBack() } }
    var failure = ""
    var ran = steps.count
    // Keys, Return, window commands (Save, Select All...) and clicks only reach a window that is key, and
    // macOS gives a key window only to the active app. So the whole act runs with the app's window made key
    // without activating or raising it (SkyLight focus-without-raise): the user's app stays in front and no
    // window moves. cu-core never takes the front by itself; {focus:true} does, if a step asks for it.
    let run = { (body: () throws -> Void) throws in
        if isFront(pid) || steps.allSatisfy({ $0["wait"] != nil }) { try body() } else { try withKeyWindow(app, body) }
    }
    try run {
        for (i, step) in steps.enumerated() {
            if step["key"] == nil, step["wait"] == nil { skipReturn = false }
            stepping = i > 0 || CACurrentMediaTime() - lastActAt < 1.5
            defer { lastActAt = CACurrentMediaTime(); stepping = false }
            do { try runStep(step, app) } catch {
                failure = "step \(i + 1) failed: \(error)\n"
                ran = i  // only the steps that ran are reported as done
                break
            }
            // A click that opens a note, field or sheet moves focus a moment later: let it land before typing.
            // Menu items (and shortcuts, which press them) run when the app gets to them: let that happen
            // before the next step, which may change the selection they act on.
            if i + 1 < steps.count, step["type"] == nil, step["wait"] == nil,
               steps[i + 1]["type"] != nil || step["menu"] != nil || step["key"] != nil { quiesce(pid) }
        }
    }
    if !returnState { if failure.isEmpty { return "ok" } else { throw CUError(failure) } }
    var after = settle(pid)
    // A menu that was open fades out for a moment after a choice or Escape, and nothing else can be opened until then.
    let faded = CACurrentMediaTime() + 0.6
    while before.menu, holding, after.menu, CACurrentMediaTime() < faded { Thread.sleep(forTimeInterval: 0.06); after = snapshot(pid) }
    // A page that emptied and hasn't filled in yet (search results loading): wait for its content, max 2 s.
    func counts(_ a: Snapshot) -> (gone: Int, new: Int) {
        var old: [String: Int] = [:]
        for k in before.keys { old[k, default: 0] += 1 }
        var new = 0
        for k in a.keys { if let n = old[k], n > 0 { old[k] = n - 1 } else { new += 1 } }
        return (old.values.reduce(0, +), new)
    }
    let loadStop = CACurrentMediaTime() + 2
    while counts(after).gone > 8 && counts(after).new < 3 && CACurrentMediaTime() < loadStop {
        Thread.sleep(forTimeInterval: 0.1)
        after = snapshot(pid)
    }
    var change = (ran > 0 ? describe(Array(steps.prefix(ran)), before) : "did: nothing (the first step failed)\n")
        + (ran + 1 < steps.count ? "not run: step\(ran + 2 == steps.count ? "" : "s") \(ran + 2)\(ran + 2 == steps.count ? "" : "-\(steps.count)")\n" : "") + diff(before, after)
    if change.hasSuffix("(no visible change)") && actNotes.isEmpty && failure.isEmpty {
        change += steps.contains(where: { $0["key"] != nil || $0["type"] != nil })
            ? " (keys go to the focused element: check the # focus line of state)"
            : " (the app may still be working: state again shortly; otherwise try another element)"
    }
    if !actNotes.isEmpty { change += "\n" + actNotes.joined(separator: "\n") }
    if !failure.isEmpty { throw CUError(failure + change) }
    return change
}

// MARK: - Change notifications (AXObserver on a run-loop thread)

let changeLock = NSLock()
var changedAt: [pid_t: CFTimeInterval] = [:]
var observers: [pid_t: AXObserver] = [:]
var observerLoop: CFRunLoop?

func lastChange(_ pid: pid_t) -> CFTimeInterval {
    changeLock.lock(); defer { changeLock.unlock() }
    return changedAt[pid] ?? 0
}

let onChange: AXObserverCallback = { _, _, _, refcon in
    let pid = pid_t(Int(bitPattern: refcon))
    changeLock.lock(); changedAt[pid] = CACurrentMediaTime(); changeLock.unlock()
}

/// Subscribe to the app's UI-change notifications once. Returns false if the app does not support them.
func watch(_ pid: pid_t) -> Bool {
    if observers[pid] != nil { return true }
    guard let loop = observerLoop else { return false }
    var observer: AXObserver?
    guard AXObserverCreate(pid, onChange, &observer) == .success, let observer else { return false }
    let app = AXUIElementCreateApplication(pid)
    let refcon = UnsafeMutableRawPointer(bitPattern: Int(pid))
    var any = false
    for n in [kAXValueChangedNotification, kAXUIElementDestroyedNotification, kAXCreatedNotification,
              kAXFocusedUIElementChangedNotification, kAXTitleChangedNotification, kAXSelectedChildrenChangedNotification,
              kAXSelectedTextChangedNotification, kAXLayoutChangedNotification, kAXWindowCreatedNotification,
              kAXSelectedRowsChangedNotification, kAXRowCountChangedNotification, kAXMenuOpenedNotification] {
        if AXObserverAddNotification(observer, app, n as CFString, refcon) == .success { any = true }
    }
    guard any else { return false }
    CFRunLoopAddSource(loop, AXObserverGetRunLoopSource(observer), .defaultMode)
    CFRunLoopWakeUp(loop)
    observers[pid] = observer
    return true
}

func state(_ args: [String: Any]) throws -> String {
    let app = try appFor(args)
    let pid = app.processIdentifier
    if let path = args["menu"] as? String { return try listMenu(pid, path) }
    guard AXIsProcessTrusted() else {
        throw CUError("No Accessibility permission: System Settings > Privacy & Security > Accessibility > enable Flick")
    }
    let firstLook = !manualAXDone.contains(pid)
    let all = (args["all"] as? Bool) ?? false
    let every = !((args["find"] as? String) ?? "").isEmpty
    var snap = snapshot(pid, all: all, everyRow: every)
    _ = watch(pid)
    // Window buttons and the title are there before any content is: they don't count as a reading.
    func real() -> Int {
        let titles = Set(snap.lines.filter { $0.hasPrefix("# window \"") }.map { "StaticText = " + String($0.dropFirst(9)) })
        return snap.lines.filter { l in
            if l.hasPrefix("#") { return false }
            let body = l.drop { $0 != " " }.dropFirst()
            return body.contains("\"") && !titles.contains(String(body))
        }.count
    }
    // A named native control can be resolved without waiting for eight
    // elements or running OCR. Keep the full read when the tree is empty.
    let quickRead = args["quickRead"] as? Bool == true && real() > 0
    if !quickRead && (firstLook || real() == 0) {
        // Web views build their tree only once asked, over the first moments: an empty window is not yet an answer.
        let stop = Date().addingTimeInterval(isChromium(pid) ? 2 : 1.2)
        var last = -1
        while real() < 8 && (real() < 5 || real() != last) && Date() < stop {
            last = real()
            Thread.sleep(forTimeInterval: 0.1); snap = snapshot(pid, all: all, everyRow: every)
        }
    }
    let find = (args["find"] as? String ?? "").lowercased()
    if (args["ocr"] as? Bool) == true || (!quickRead && find.isEmpty && real() < 3 && !(real() > 0 && snap.lines.contains { $0.hasPrefix("# window") && $0.contains("has a sheet open") })) { try? ocr(pid, into: snap) }
    let wanted = find.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }  // "save|cancel"
    var lines = wanted.isEmpty ? snap.lines : snap.lines.filter { l in l.hasPrefix("# window") || wanted.contains { l.lowercased().contains($0) } }
    // A long table would push the rest of the window out of view: show its first rows only, unless searching.
    if wanted.isEmpty, !snap.windowed {
        var hiddenRows = 0, lastRow = 0
        lines = lines.filter { l in
            guard let r = l.range(of: #"\[r(\d+)"#, options: .regularExpression), let n = Int(l[r].dropFirst(2)), n > 40 else { return true }
            hiddenRows += 1; lastRow = max(lastRow, n); return false
        }
        if hiddenRows > 0 { lines.append("# table rows 41-\(lastRow) not shown: pass find to search them") }
    }
    var more = snap.partial ? "\n(app answered slowly: list may be partial; a dialog or busy app can cause this)" : ""
    if lines.count > maxLines {
        more = "\n(+\(lines.count - maxLines) more lines: pass find to narrow)"
        lines = Array(lines.prefix(maxLines))
    }
    let name = app.localizedName ?? "?"
    let focus = snap.lines.first { $0.hasSuffix("*focused") || $0.contains("*focused ") }.map { "\n# focus: " + $0.replacingOccurrences(of: " *focused", with: "") } ?? ""
    let locked = screenLocked() ? "\n# the screen is locked: apps don't show their windows (or take clicks) until the user unlocks it" : ""
    return "\(name) pid=\(pid)\(isFront(pid) ? " front" : "")" + locked + focus + "\n" + lines.joined(separator: "\n") + more
}

// MARK: - Pointing (Flick)

/// What is at a screen point: the app, its window, the control there with its state id, the labels
/// around it and any selected text. Resolves against the same ids state and act use.
func pointed(_ args: [String: Any]) throws -> String {
    guard AXIsProcessTrusted() else { throw CUError("no Accessibility permission") }
    guard let x = (args["x"] as? NSNumber)?.doubleValue, let y = (args["y"] as? NSNumber)?.doubleValue else { throw CUError("point needs x and y") }
    let point = CGPoint(x: x, y: y)
    // Ordinary windows only: floating layers are Flick itself, the Dock and menus.
    let rows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    guard let row = rows.first(where: { row in
        guard (row[kCGWindowLayer as String] as? Int) == 0, (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let b = row[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return false }
        return r.contains(point)
    }), let pid = row[kCGWindowOwnerPID as String] as? pid_t, let app = NSRunningApplication(processIdentifier: pid) else { return "" }
    if !manualAXDone.contains(pid) { _ = try? state(["app": "\(pid)"]) }  // let a web view build its tree first
    var snap = snapshot(pid)
    var raw: AXUIElement?
    guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(x), Float(y), &raw) == .success, let hit = raw else {
        return "app: \(app.localizedName ?? "?")"
    }
    var chain = [hit]
    while chain.count < 14, let parent = attr(chain.last!, kAXParentAttribute) { chain.append(parent as! AXUIElement) }
    if chain.contains(where: { (attr($0, kAXSubroleAttribute) as? String) == "AXSecureTextField" }) { return "" }
    func label(_ e: AXUIElement) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute].lazy
            .map { text(attr(e, $0)) }.first { !$0.isEmpty } ?? ""
    }
    func ids() -> [CFHashCode: [(String, AXUIElement)]] {
        var found: [CFHashCode: [(String, AXUIElement)]] = [:]
        for (id, target) in snap.targets { if case .element(let e) = target { found[CFHash(e), default: []].append((id, e)) } }
        return found
    }
    func match(_ e: AXUIElement, _ table: [CFHashCode: [(String, AXUIElement)]]) -> String? {
        guard let id = table[CFHash(e)]?.first(where: { CFEqual($0.1, e) })?.0 else { return nil }
        return snap.lines.first { $0.hasPrefix(id + " ") }
    }
    let window = chain.first { role($0) == "AXWindow" }
    var table = ids()
    var line = chain.lazy.compactMap { match($0, table) }.first
    // Pointing at a window behind the app's current one: read that one too.
    if line == nil, let w = window, userWindow(AXUIElementCreateApplication(pid)).map({ !CFEqual($0, w) }) ?? false {
        snap = snapshot(pid, all: true); table = ids()
        line = chain.lazy.compactMap { match($0, table) }.first
    }
    var out = ["app: \(app.localizedName ?? "?")\(isFront(pid) ? " (in front)" : "")"]
    if let w = window { out.append("window: \"\(clip(text(attr(w, kAXTitleAttribute)), 100))\"") }
    if let line { out.append("control: " + clip(line, 400)) }
    let own = label(hit)
    if !own.isEmpty, !(line ?? "").contains(clip(own, 60)) { out.append("exactly under it: \(role(hit).dropFirst(2)) \"\(clip(own, 300))\"") }
    // The nearest labelled surroundings tell two identical controls apart.
    var around: [String] = []
    func gather(_ e: AXUIElement, _ depth: Int) {
        if around.count >= 14 || depth > 5 { return }
        let t = label(e)
        if !t.isEmpty, !around.contains(clip(t, 90)) { around.append(clip(t, 90)) }
        for c in children(e).prefix(24) { gather(c, depth + 1) }
    }
    if line == nil, own.isEmpty { out.append("control: no readable control at this spot"); return out.joined(separator: "\n") }
    for e in chain.dropFirst() where !["AXWindow", "AXApplication", "AXWebArea", "AXScrollArea"].contains(role(e)) {
        around = []; gather(e, 0)
        if around.count >= 3 { break }
    }
    if around.count > 1 { out.append("beside it: " + around.joined(separator: " | ")) }
    return out.joined(separator: "\n")
}

/// Text the user has selected in an app, or "" (never from a password field).
func selectedText(_ args: [String: Any]) throws -> String {
    let pid = try appFor(args).processIdentifier
    guard let f = attr(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute).map({ $0 as! AXUIElement }),
          (attr(f, kAXSubroleAttribute) as? String) != "AXSecureTextField" else { return "" }
    return clip(text(attr(f, kAXSelectedTextAttribute)).trimmingCharacters(in: .whitespacesAndNewlines), 1500)
}

// MARK: - Open / quit (LaunchServices and the app's own menu: no Apple Events, so no
// "wants to control <App>" prompts)

func findApp(_ name: String) -> URL? {
    if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: name) { return url }
    let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                NSHomeDirectory() + "/Applications"]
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

/// Launch an installed app behind the user's app (cu-core works in the background).
func launch(_ name: String) throws {
    guard let url = findApp(name) else { throw CUError("no installed app matching \"\(name)\" (see apps)") }
    let done = DispatchSemaphore(value: 0)
    var failure: Error?
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = false
    NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, error in
        failure = error
        done.signal()
    }
    _ = done.wait(timeout: .now() + 10)
    if let failure { throw CUError("could not open: \(failure.localizedDescription)") }
    appCache.removeValue(forKey: name)
}

/// Open a file in an app, behind the user's app: what an Open dialog would do, in every app.
func openFile(_ raw: String, in name: String) throws {
    let path = realpathOrSelf((raw as NSString).expandingTildeInPath)
    guard FileManager.default.fileExists(atPath: path) else { throw CUError("no file at \(raw)") }
    guard let appURL = runningApp(name)?.bundleURL ?? findApp(name) else { throw CUError("no installed app matching \"\(name)\"") }
    let done = DispatchSemaphore(value: 0)
    var failure: Error?
    let cfg = NSWorkspace.OpenConfiguration()
    cfg.activates = false
    NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: appURL, configuration: cfg) { _, error in
        failure = error
        done.signal()
    }
    _ = done.wait(timeout: .now() + 10)
    if let failure { throw CUError("could not open \(raw): \(failure.localizedDescription)") }
    appCache.removeValue(forKey: name)
}

func realpathOrSelf(_ p: String) -> String {
    guard let r = realpath(p, nil) else { return p }
    defer { free(r) }
    return String(cString: r)
}

/// Work asked to stay behind: if the app pulled itself forward, give the front back. Not when the user clicked there.
func stayBehind(_ args: [String: Any], _ user: NSRunningApplication?, since start: CFTimeInterval) {
    guard args["behind"] as? Bool == true, let user, let app = runningApp(args["app"] as? String ?? ""),
          user.processIdentifier != app.processIdentifier, isFront(app.processIdentifier),
          CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDown) > CACurrentMediaTime() - start else { return }
    user.activate()
    Thread.sleep(forTimeInterval: 0.15)
    if isFront(app.processIdentifier) { launchActivate(user) }
}

func openApp(_ args: [String: Any]) throws -> String {
    let user = NSWorkspace.shared.frontmostApplication, start = CACurrentMediaTime()
    defer { stayBehind(args, user, since: start) }
    let name = args["app"] as? String ?? ""
    if let path = args["path"] as? String, !path.isEmpty {
        let windows = runningApp(name).map { windowList(AXUIElementCreateApplication($0.processIdentifier)).count } ?? 0
        try openFile(path, in: name)
        // Wait for the document's window: one more than before, or one with its name where it opened as a tab.
        let stop = Date().addingTimeInterval(5), file = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        func shown() -> Bool { runningApp(name).flatMap { userWindow(AXUIElementCreateApplication($0.processIdentifier)) }.flatMap { attr($0, kAXTitleAttribute) as? String }?.contains(file) ?? false }
        while Date() < stop, !shown(), (runningApp(name).map { windowList(AXUIElementCreateApplication($0.processIdentifier)).count } ?? 0) <= windows {
            Thread.sleep(forTimeInterval: 0.05)
        }
    } else if runningApp(name) == nil { try launch(name) }
    // Return the first useful state once the window has content (not an empty frame): saves the agent a call.
    let stop = Date().addingTimeInterval(6)
    while Date() < stop {
        if let app = runningApp(name), windowList(AXUIElementCreateApplication(app.processIdentifier)).count > 0 {
            let filled = Date().addingTimeInterval(3)
            while Date() < filled && snapshot(app.processIdentifier).lines.filter({ !$0.hasPrefix("#") }).count < 8 { Thread.sleep(forTimeInterval: 0.1) }
            break
        }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return try state(args)
}

func quitItem(_ pid: pid_t) throws -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    guard let bar = attr(app, kAXMenuBarAttribute) else { throw CUError("app has no menu bar") }
    let top = menuChildren(bar as! AXUIElement)
    guard top.count > 1 else { throw CUError("app menu not found") }
    // Index 0 is the Apple menu, 1 is the app's own menu.
    guard let item = menuChildren(top[1]).first(where: { ((attr($0, kAXTitleAttribute) as? String) ?? "").hasPrefix("Quit") }) else {
        throw CUError("no Quit item")
    }
    return item
}

// MARK: - Dispatch

func apps() -> String {
    let now = DateFormatter.localizedString(from: Date(), dateStyle: .full, timeStyle: .short)
    return "now: \(now)\n" + liveApps().filter { $0.activationPolicy == .regular }
        .map { "\($0.localizedName ?? "?") [\($0.bundleIdentifier ?? "?")]\(isFront($0.processIdentifier) ? " front" : "")" }
        .joined(separator: "\n")
}

let otherEngine = NSHomeDirectory() + "/.local/bin/cu"
func screenshot(_ args: [String: Any]) throws -> String {
    // Without Screen Recording, a separately installed cu-core that already has it can take the picture.
    let other = otherEngine
    if !CGPreflightScreenCaptureAccess(), FileManager.default.isExecutableFile(atPath: other) {
        let child = Process(), pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: other)
        child.arguments = ["shot"] + ((args["app"] as? String).map { [$0] } ?? [])
        child.standardOutput = pipe; child.standardError = FileHandle.nullDevice
        if (try? child.run()) != nil {
            let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if out.contains(".png") { return out }
        }
    }
    if let name = args["app"] as? String, !name.isEmpty {
        let app = try appFor(args)
        guard let win = windowInfo(app.processIdentifier) else { throw CUError("no on-screen window") }
        let path = try capture(win.id)
        let x = Int(win.bounds.minX), y = Int(win.bounds.minY)
        return "\(path) origin=\(x),\(y) size=\(Int(win.bounds.width))x\(Int(win.bounds.height))\n"
            + "To act on a spot you see at image (x,y), use screen point [\(x)+x, \(y)+y], e.g. {click:[\(x + 100),\(y + 50)]} for image (100,50). Prefer ids from state where they exist."
    }
    return try capture(nil)
}

/// The screenshot as an MCP image block, scaled to window points (image pixel x,y = origin + x,y on
/// screen, so a spot seen can be clicked as [x,y]) and JPEG-compressed to keep it cheap to look at.
func imageBlock(_ out: String) -> [String: Any]? {
    let path = String(out.split(separator: " ")[0])
    let size = out.range(of: #"size=(\d+)x(\d+)"#, options: .regularExpression).map { String(out[$0].dropFirst(5)) }
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    var w = img.width, h = img.height
    if let size, let pw = Int(size.split(separator: "x")[0]), let ph = Int(size.split(separator: "x")[1]) { w = pw; h = ph }
    let scale = min(1, 1600 / Double(max(w, h)))  // the whole screen on a big display: keep it readable but small
    w = Int(Double(w) * scale); h = Int(Double(h) * scale)
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    ctx.interpolationQuality = .high
    ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let small = ctx.makeImage(),
          let jpeg = NSBitmapImageRep(cgImage: small).representation(using: .jpeg, properties: [.compressionFactor: 0.75]) else { return nil }
    return ["type": "image", "data": jpeg.base64EncodedString(), "mimeType": "image/jpeg"]
}

/// Every tool and CLI op lands here. Returns text or throws.
func call(_ tool: String, _ args: [String: Any]) throws -> String {
    switch tool {
    case "ping": return "pong"
    case "apps", "ax.apps": return apps()
    case "point": return try pointed(args)
    case "selection": return try selectedText(args)
    case "readrow":
        // Read only the requested visible control. Never fall back to the whole display.
        guard let id = args["id"] as? String, let app = runningApp(args["app"] as? String ?? ""),
              isFront(app.processIdentifier), !screenLocked(), let win = windowInfo(app.processIdentifier),
              case .element(let e)? = latest[app.processIdentifier]?.targets[id],
              var f = frame(e), f.width > 30, f.height > 10, f.height < 220 else { return "" }
        if args["reveal"] as? Bool == true, app.bundleIdentifier == "com.apple.Maps",
           attr(e,kAXIdentifierAttribute) as? String == "LabeledValueActionRow" {
            // A Maps card is a clipped group, not an AXScrollArea. Its
            // AXScrollToVisible may report success without moving anything.
            var parent = e
            for _ in 0..<8 {
                guard let next = attr(parent,kAXParentAttribute) else { break }
                parent = next as! AXUIElement
                guard let clip = frame(parent), clip.height > 240, win.bounds.contains(clip),
                      clip.width < 600, clip.contains(CGPoint(x:f.midX,y:clip.midY)) else { continue }
                let p = CGPoint(x:f.midX,y:clip.midY)
                for _ in 0..<2 where !clip.contains(f) {
                    guard isFront(app.processIdentifier), windowAt(p,app.processIdentifier)==win.id else {return ""}
                    var distance = Int(max(-2500,min(2500,f.midY-p.y)))
                    while distance != 0 {
                        guard isFront(app.processIdentifier),topWindowOwner(at:p)==app.processIdentifier else {return ""}
                        let step = max(-120,min(120,distance))
                        distance -= step
                        let event = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:Int32(-step),wheel2:0,wheel3:0)
                        event?.location = p
                        event?.post(tap:.cgSessionEventTap)
                        Thread.sleep(forTimeInterval:0.008)
                    }
                    Thread.sleep(forTimeInterval:0.18)
                    guard let updated = frame(e), updated != f else { return "" }
                    f = updated
                }
                guard clip.contains(f) else {return ""}
                break
            }
        }
        guard win.bounds.contains(f) else {return ""}
        let file = try capture(win.id)
        defer { try? FileManager.default.removeItem(atPath: file) }
        guard isFront(app.processIdentifier), frame(e) == f, windowInfo(app.processIdentifier)?.id == win.id,
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath:file) as CFURL,nil),
              let image = CGImageSourceCreateImageAtIndex(source,0,nil) else { return "" }
        let rect = f.offsetBy(dx:-win.bounds.minX,dy:-win.bounds.minY)
            .applying(CGAffineTransform(scaleX:CGFloat(image.width)/win.bounds.width,y:CGFloat(image.height)/win.bounds.height))
        guard let crop = image.cropping(to:rect) else { return "" }
        let read = VNRecognizeTextRequest()
        read.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage:crop).perform([read])
        return (read.results ?? []).compactMap { item -> String? in
            guard let t = item.topCandidates(1).first,t.confidence > 0.6 else { return nil }
            return t.string
        }.joined(separator:" | ")
    case "where":
        if let path = args["menu"] as? String {
            guard let app = runningApp(args["app"] as? String ?? "") else { return "" }
            return menuSpot(app.processIdentifier, path)
        }
        // The frame of a control from the last read, for showing where a step lands.
        guard let id = args["id"] as? String, let app = runningApp(args["app"] as? String ?? ""),
              case .element(let e)? = latest[app.processIdentifier]?.targets[id], let f = frame(e) else { return "" }
        return "\(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height))"
    case "state", "ax.state": return try state(args)
    case "act": return try act(args)
    case "screenshot", "shot", "screen.shot": return try screenshot(args)
    case "open": return try openApp(args)
    case "quit": return try act(["app": args["app"] ?? "", "steps": [["quit": true]]])
    // v1 single-action ops, kept for existing scripts.
    case "ax.click":
        guard let pid = latest.first(where: { $0.value.targets[args["id"] as? String ?? ""] != nil })?.key,
              let app = NSRunningApplication(processIdentifier: pid) else { throw CUError("unknown id \(args["id"] ?? ""): call state again") }
        try runStep(["click": args["id"] as Any], app)
        return "pressed"
    case "ax.key":
        guard let app = NSWorkspace.shared.frontmostApplication else { throw CUError("no front app") }
        try pressKey(args["key"] as? String ?? "return", app.processIdentifier)
        return "pressed"
    case "ax.type":
        let app = try appFor(args)
        try typeText(args["text"] as? String ?? "", app.processIdentifier)
        return "typed"
    case "window.bounds":
        let app = try appFor(args)
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        guard let w = attr(ax, kAXFocusedWindowAttribute) ?? (attr(ax, kAXWindowsAttribute) as? [AnyObject])?.first,
              let f = frame(w as! AXUIElement) else { throw CUError("no window") }
        return "\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))"
    case "window.set":
        let app = try appFor(args)
        var step: [String: Any] = [:]
        if let x = args["x"], let y = args["y"] { step["move"] = [x, y] }
        if let w = args["w"], let h = args["h"] { step["size"] = [w, h] }
        try runStep(step, app)
        return "ok"
    default: throw CUError("unknown tool \(tool)")
    }
}

// MARK: - MCP

let tools: [[String: Any]] = [
    ["name": "apps", "description": "List running apps (and today's date and time).", "inputSchema": ["type": "object", "properties": [:]]],
    ["name": "state", "description": "Read an app's UI. One line per element: `id Role \"label\" = \"value\"`; table cells carry [row,col]. Ids stay valid until the next state/act. Use find to filter, menu to list a menu (\"\" = top level, \"Format > Table\"), ocr:true to read on-screen text of apps with no UI tree.",
     "inputSchema": ["type": "object", "required": ["app"], "properties": [
        "app": ["type": "string", "description": "name, bundle id or pid"], "find": ["type": "string", "description": "only lines containing this (case-insensitive; a|b for either)"],
        "menu": ["type": "string"], "ocr": ["type": "boolean"], "all": ["type": "boolean"]]]],
    ["name": "act", "description": "Run steps on an app in order, in the background (the user keeps their mouse, keyboard and screen), then return `did:` plus only what changed on screen (+ new line, - gone line); that is your verification, so batch every step you can predict into one act. Steps: {drag:[[x,y],[x,y],...]} for continuous foreground selection, moving and drawing with screen points in one visible window, {click:id, label or [x,y]}, {double_click:id or [x,y]} (opens a file or row), {right_click:id or [x,y]} (opens its context menu; click the item next), {set:id,value} (text; a pop-up menu takes the option's name, a checkbox true/false, a slider or stepper a number; a search field also searches; a Save panel's name field takes a full path like /tmp/a/b.txt and goes there), {type:text} (inserted into the focused field), {key:\"cmd+s\"} (menu shortcuts run the menu item; return/escape press a dialog's default/cancel button), {replace:id,find,with} (edit text in place), {select:id,find} (select text, e.g. before a Format menu item), {menu:\"Format > Bold\"}, {scroll:id} (bring an (off-screen) element into view), {scroll:id,dy} (dy in points, + down), {wait:ms}, {move:[x,y]}, {size:[w,h]}, {quit:true}, {focus:true} (bring to front, only if a step truly needs it).",
     "inputSchema": ["type": "object", "required": ["app", "steps"], "properties": [
        "app": ["type": "string"], "steps": ["type": "array", "items": ["type": "object"]], "return_state": ["type": "boolean"]]]],
    ["name": "screenshot", "description": "Picture of an app's front window (or the whole screen), returned as an image you can see. Image pixel (x,y) is screen point (origin.x+x, origin.y+y): click a spot with {click:[x,y]} in screen points. Prefer state: use this only for what state can't show (images, maps, canvases).",
     "inputSchema": ["type": "object", "properties": ["app": ["type": "string"]]]],
    ["name": "open", "description": "Launch an app (in the background, behind the user's app) by name or bundle id; with path, open that file in it (no Open dialog needed). Returns its state, the same as state would (find narrows it; no need to call state next).",
     "inputSchema": ["type": "object", "required": ["app"], "properties": ["app": ["type": "string"], "path": ["type": "string"], "find": ["type": "string"]]]],
]

func mcp(_ msg: [String: Any]) -> String? {
    let id = msg["id"]
    let method = msg["method"] as? String ?? ""
    guard id != nil else { return nil }  // notification
    var result: Any = [:] as [String: Any]
    switch method {
    case "initialize":
        let version = (msg["params"] as? [String: Any])?["protocolVersion"] as? String ?? "2025-06-18"
        result = ["protocolVersion": version, "capabilities": ["tools": [:] as [String: Any]],
                  "serverInfo": ["name": "cu-core", "version": "2.0.0"]]
    case "tools/list":
        result = ["tools": tools]
    case "tools/call":
        let params = msg["params"] as? [String: Any] ?? [:]
        let (ok, out) = perform(params["name"] as? String ?? "", params["arguments"] as? [String: Any] ?? [:])
        var content: [[String: Any]] = [["type": "text", "text": out]]
        if ok, (params["name"] as? String) == "screenshot", let image = imageBlock(out) {
            content.append(image)
            // The picture is in the reply now. Don't leave the screen lying around as a file.
            if let path = out.split(separator: " ").first, path.hasSuffix(".png") { try? FileManager.default.removeItem(atPath: String(path)) }
        }
        result = ["content": content, "isError": !ok]
    case "ping":
        break
    default:
        return json(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "unknown method \(method)"]])
    }
    return json(["jsonrpc": "2.0", "id": id!, "result": result])
}

// MARK: - Execution lanes

let engine = DispatchQueue(label: "cu-core.engine")  // AX state is not thread-safe: one lane

func perform(_ tool: String, _ args: [String: Any]) -> (Bool, String) {
    // No AX involved: answer at once even while the engine is busy with a slow app.
    if tool == "ping" { return (true, "pong") }
    if tool == "apps" || tool == "ax.apps" { return (true, apps()) }
    let done = DispatchSemaphore(value: 0)
    var outcome: (Bool, String) = (false, "timed out")
    engine.async {
        do { outcome = (true, try call(tool, args)) } catch { outcome = (false, "\(error)") }
        done.signal()
    }
    let limit: Double = tool == "act" ? 30 : 10
    if done.wait(timeout: .now() + limit) == .timedOut { return (false, "timed out after \(Int(limit)) s (native call still running)") }
    return outcome
}

/// Legacy line protocol: `op\targ\targ`.
func legacy(_ line: String) -> String {
    let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
    let op = p[0]
    let rest = Array(p.dropFirst())
    var args: [String: Any] = [:]
    switch op {
    case "state", "ax.state": args["app"] = rest.first ?? ""; if rest.count > 1 { args["find"] = rest[1] }
    case "menu": args = ["app": rest.first ?? "", "menu": rest.count > 1 ? rest[1] : ""]
    case "act": args = ["app": rest.first ?? "", "steps": rest.dropFirst().joined(separator: "\t")]
    case "ax.click": args["id"] = rest.first ?? ""
    case "ax.key": args["key"] = rest.first ?? "return"
    case "ax.type": args = ["app": rest.first ?? "", "text": rest.dropFirst().joined(separator: " ")]
    case "shot", "screen.shot", "screenshot", "window.bounds", "open", "quit": args["app"] = rest.first ?? ""
    case "window.set":
        args["app"] = rest.first ?? ""
        let nums = rest.dropFirst().flatMap { $0.split(whereSeparator: { $0 == "," || $0 == " " }) }.compactMap { Double($0) }
        if nums.count >= 2 { args["x"] = nums[0]; args["y"] = nums[1] }
        if nums.count >= 4 { args["w"] = nums[2]; args["h"] = nums[3] }
    default: break
    }
    let (ok, out) = perform(op == "menu" ? "state" : op, args)
    return ok ? out : "ERROR: " + out
}

func handle(_ line: String) -> String? {
    guard line.hasPrefix("{") else { return legacy(line).replacingOccurrences(of: "\n", with: "\u{1e}") }
    guard let msg = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else {
        return json(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "parse error"]])
    }
    return mcp(msg)
}

// MARK: - Socket server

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
// Every AX call anywhere gives up after 0.5 s instead of macOS's default 6 s.
AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.5)
let words = Array(CommandLine.arguments.dropFirst())
if words == ["trusted"] { exit(AXIsProcessTrusted() ? 0 : 1) }
if words == ["sees"] { exit(CGPreflightScreenCaptureAccess() ? 0 : 1) }
guard let first = words.first else { FileHandle.standardError.write(Data("usage: cu mcp | cu trusted | cu <op> args...\n".utf8)); exit(2) }

// Runs inside Flick as `cu mcp` over stdio (or one call per process) so it shares Flick's permission
// and version. It ends with its caller: no separate daemon can be left running out of date.
Thread.detachNewThread {
    func out(_ s: String, _ to: FileHandle = .standardOutput) { try? to.write(contentsOf: Data((s + "\n").utf8)) }
    if first == "mcp" {
        while let line = readLine(strippingNewline: true) {
            if !line.isEmpty, let reply = handle(line) { out(reply) }
        }
        exit(0)
    }
    let reply = legacy(words.map { $0.replacingOccurrences(of: "\n", with: " ") }.joined(separator: "\t"))
    let failed = reply.hasPrefix("ERROR: ")
    out(reply, failed ? .standardError : .standardOutput)
    exit(failed ? 1 : 0)
}

// A real (invisible) app event loop: NSWorkspace only refreshes its running-app
// list, and AppleScript only works, when the main loop is an NSApplication's.
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
