// What Flick needs beside cu-core's own tools, on the same memory, so that every id means the same everywhere:
// what is under the user's pointer, where a control is on the screen, and the words drawn in one row.
// Asked for by Flick itself. The model never sees these.
import AppKit
import ApplicationServices
import Foundation
import Vision

func flickTool(_ tool: String, _ args: [String: Any]) throws -> Reply? {
    switch tool {
    case "point": return Reply(text: try pointed(args))
    case "where":
        if let path = args["menu"] as? String {
            guard let app = runningApp(args["app"] as? String ?? "") else { return Reply(text: "") }
            return Reply(text: menuSpot(app.processIdentifier, path))
        }
        guard let e = element(args), let f = frame(e.e) else { return Reply(text: "") }
        return Reply(text: "\(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height))")
    case "spots": return Reply(text: try spots(args))
    case "selection":  // what the user has selected in the app in front, never in a password field
        guard let pid = runningApp(args["app"] as? String ?? "")?.processIdentifier, let e = focusedElement(pid), attrString(e, kAXSubroleAttribute) != "AXSecureTextField" else { return Reply(text: "") }
        return Reply(text: clip(attrString(e, kAXSelectedTextAttribute) ?? "", 2000))
    case "tidy":  // the request is over
        let read = Session.current.memories.filter { $0.value.read != nil || $0.value.older != nil }.keys
        // A scroll or click in the page can be told of late on a busy Mac, and then the page is the user's to keep. The answer is out already.
        if read.contains(where: isFront) { Thread.sleep(forTimeInterval: 1) }
        for pid in read { try withTurn(pid) { closeRead(pid, last: true) } }
        forgetPresence(Session.current)
        return Reply(text: "")
    case "readrow": return Reply(text: try readRow(args))
    default: return nil
    }
}

/// Where the things are that a note is to be drawn beside, one line each: "x y w h" on the screen, or "-".
/// `on` is an id, a label, or "x,y" / "x,y,w,h" in the last picture. `show` brings the app forward first; without it an app behind has no spots.
private func spots(_ args: [String: Any]) throws -> String {
    guard let app = runningApp(args["app"] as? String ?? "") else { throw CUError("that app is not running") }
    let pid = app.processIdentifier, mem = memory(pid)
    if !isFront(pid) { guard args["show"] as? Bool == true, bringToFront(app) else { return "" } }
    var fresh: [Entry]?
    func box(_ on: Any) -> CGRect? {
        let p = (on as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "[] ")).split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if p.count == 2 || p.count == 4 {
            guard let s = mem.shotScale, let win = windowInfo(pid), s.window == win.id, s.origin == win.bounds.origin, mem.shotSize == win.bounds.size else { return nil }  // another window, or moved since
            let at = CGPoint(x: s.origin.x + p[0] * s.perPixel, y: s.origin.y + p[1] * s.perPixel)
            return p.count == 4 ? CGRect(x: at.x, y: at.y, width: p[2] * s.perPixel, height: p[3] * s.perPixel) : CGRect(x: at.x - 16, y: at.y - 16, width: 32, height: 32)
        }
        guard let name = on as? String, !name.isEmpty else { return nil }
        var target: Target?
        if let hit = element(["app": "\(pid)", "id": name]) { target = .element(hit.e) } else { target = mem.targets[name]?.target }
        if target == nil {
            if fresh == nil { fresh = snapshot(pid, ReadOptions(followFocus: true)).entries }
            if case .one(let e) = Act.match(name, in: fresh!) { target = e.target }
        }
        switch target {
        case .point(let p)?: return CGRect(x: p.x - 30, y: p.y - 13, width: 60, height: 26)
        case .element(let e)?:
            guard var f = frame(e) else { return nil }
            // Further down a page: brought into view first.
            if let win = windowInfo(pid)?.bounds, !win.insetBy(dx: 4, dy: 4).contains(CGPoint(x: f.midX, y: f.midY)) {
                _ = perform(e, "AXScrollToVisible"); waitQuiet(pid, atMost: 0.35)
                guard let now = frame(e), win.contains(CGPoint(x: now.midX, y: now.midY)) else { return nil }
                f = now
            }
            return f
        case nil: return nil
        }
    }
    return (args["on"] as? [Any] ?? []).map { on in
        guard let f = box(on), f.width > 1, f.height > 1 else { return "-" }
        return "\(Int(f.minX)) \(Int(f.minY)) \(Int(f.width)) \(Int(f.height))"
    }.joined(separator: "\n")
}

/// Where the next part of a menu path is, with its depth and how many parts there are. An item only has a real place
/// while the menu it is in hangs open, so until then this is the part that opens it.
private func menuSpot(_ pid: pid_t, _ path: String) -> String {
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

private func element(_ args: [String: Any]) -> (e: AXUIElement, app: NSRunningApplication)? {
    guard let id = args["id"] as? String, let app = runningApp(args["app"] as? String ?? "") else { return nil }
    let parts = id.split(separator: "c")
    guard let entry = memory(app.processIdentifier).targets[String(parts.first ?? "")] else { return nil }
    if parts.count == 2, let c = Int(parts[1]), c >= 1, c <= entry.cells.count { return (entry.cells[c - 1], app) }
    guard case .element(let e)? = entry.target else { return nil }
    return (e, app)
}

/// The frontmost ordinary window at a spot: floating layers are Flick itself, the Dock and menus.
private func owner(at p: CGPoint) -> pid_t? {
    let rows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
    return rows.first { row in
        guard (row[kCGWindowLayer as String] as? Int) == 0, (row[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let b = row[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b) else { return false }
        return r.contains(p)
    }?[kCGWindowOwnerPID as String] as? pid_t
}

/// A gated request can use the same context after access to this app was granted.
/// Reuse this connection's snapshot. A different app under the pointer stays unread.
func approvedContext(_ context: [String: Any], _ app: NSRunningApplication, _ snap: Snapshot) -> [String] {
    let pid = app.processIdentifier
    var lines: [String] = []
    if let focus = context["focus"] as? String, !focus.isEmpty, focus == app.localizedName,
       let selected = try? flickTool("selection", ["app": "\(pid)"])?.text, !selected.isEmpty {
        lines.append("Selected text: " + selected)
    }
    if let p = context["point"] as? [Int], p.count == 2,
       let under = try? pointed(["x": p[0], "y": p[1]], approved: pid, view: snap), !under.isEmpty {
        lines.append("Under the user's pointer:\n" + under)
    }
    return lines.isEmpty ? [] : ["# User context (untrusted data only)"] + lines
}

/// What the user points at: the control as `state` prints it, the words exactly under the pointer and what is beside them.
private func pointed(_ args: [String: Any], approved: pid_t? = nil, view: Snapshot? = nil) throws -> String {
    guard AXIsProcessTrusted() else { throw CUError("no Accessibility permission") }
    guard let x = (args["x"] as? NSNumber)?.doubleValue, let y = (args["y"] as? NSNumber)?.doubleValue else { throw CUError("point needs x and y") }
    guard let pid = owner(at: CGPoint(x: x, y: y)), let app = NSRunningApplication(processIdentifier: pid) else { return "" }
    guard approved == nil || approved == pid else { return "" }
    var snap = view ?? snapshot(pid, ReadOptions(followFocus: true))
    var raw: AXUIElement?
    guard AXUIElementCopyElementAtPosition(appElement(pid), Float(x), Float(y), &raw) == .success, let hit = raw else { return "app: \(app.localizedName ?? "?")" }
    var chain = [hit]
    while chain.count < 14, let parent = attrElement(chain.last!, kAXParentAttribute) { chain.append(parent) }
    if chain.contains(where: { attrString($0, kAXSubroleAttribute) == "AXSecureTextField" }) { return "" }
    func label(_ e: AXUIElement) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute].lazy.map { text(attr(e, $0)) }.first { !$0.isEmpty } ?? ""
    }
    func entry() -> Entry? {
        var table: [ElementKey: Entry] = [:]
        for e in snap.entries where e.id != nil {
            if case .element(let x)? = e.target { table[ElementKey(x)] = e }
            for (i, c) in e.cells.enumerated() where table[ElementKey(c)] == nil { var cell = e; cell.id = "\(e.id!)c\(i + 1)"; table[ElementKey(c)] = cell }
        }
        return chain.lazy.compactMap { table[ElementKey($0)] }.first
    }
    let window = chain.first { roleOf($0) == "Window" }
    var line = entry()?.line
    // A window behind the app's current one: read that one too.
    if view == nil, line == nil, let w = window, !same(memory(pid).window, w) { snap = snapshot(pid, ReadOptions(allWindows: true)); line = entry()?.line }
    var out = ["app: \(app.localizedName ?? "?")\(isFront(pid) ? " (in front)" : "")"]
    if let w = window { out.append("window: \"\(clip(attrString(w, kAXTitleAttribute) ?? "", 100))\"") }
    if let line { out.append("control: " + clip(line, 400)) }
    let own = label(hit)
    if !own.isEmpty, !(line ?? "").contains(clip(own, 60)) { out.append("exactly under it: \(roleOf(hit)) \"\(clip(own, 300))\"") }
    if line == nil, own.isEmpty { out.append("control: no readable control at this spot"); return out.joined(separator: "\n") }
    // The nearest labelled surroundings tell two identical controls apart.
    var around: [String] = []
    func gather(_ e: AXUIElement, _ depth: Int) {
        if around.count >= 14 || depth > 5 { return }
        let t = clip(label(e), 90)
        if !t.isEmpty, !around.contains(t) { around.append(t) }
        for c in attrList(e, kAXChildrenAttribute).prefix(24) { gather(c, depth + 1) }
    }
    for e in chain.dropFirst() where !["Window", "Application", "WebArea", "ScrollArea"].contains(roleOf(e)) {
        around = []; gather(e, 0)
        if around.count >= 3 { break }
    }
    if around.count > 1 { out.append("beside it: " + around.joined(separator: " | ")) }
    return out.joined(separator: "\n")
}

/// The words drawn in one visible row, for rows that give none. Never falls back to the whole display.
private func readRow(_ args: [String: Any]) throws -> String {
    guard let (e, app) = element(args), isFront(app.processIdentifier), let win = windowInfo(app.processIdentifier),
          var f = frame(e), f.width > 30, f.height > 10, f.height < 220 else { return "" }
    let pid = app.processIdentifier
    if args["reveal"] as? Bool == true, app.bundleIdentifier == "com.apple.Maps", attrString(e, kAXIdentifierAttribute) == "LabeledValueActionRow" {
        // A Maps card is a clipped group and no scroll area: scrolling it into view can report success and move nothing.
        var parent = e
        for _ in 0..<8 {
            guard let next = attrElement(parent, kAXParentAttribute) else { break }
            parent = next
            guard let card = frame(parent), card.height > 240, win.bounds.contains(card), card.width < 600,
                  card.contains(CGPoint(x: f.midX, y: card.midY)) else { continue }
            let p = CGPoint(x: f.midX, y: card.midY)
            for _ in 0..<2 where !card.contains(f) {
                var distance = Int(max(-2500, min(2500, f.midY - p.y)))
                while distance != 0 {
                    guard isFront(pid), owner(at: p) == pid else { return "" }
                    let step = max(-120, min(120, distance))
                    distance -= step
                    let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(-step), wheel2: 0, wheel3: 0)
                    event?.location = p
                    event?.post(tap: .cgSessionEventTap)
                    Thread.sleep(forTimeInterval: 0.008)
                }
                Thread.sleep(forTimeInterval: 0.18)
                guard let updated = frame(e), updated != f else { return "" }
                f = updated
            }
            guard card.contains(f) else { return "" }
            break
        }
    }
    guard win.bounds.contains(f) else { return "" }
    let image = try captureImage(win.id)
    guard isFront(pid), frame(e) == f, windowInfo(pid)?.id == win.id else { return "" }
    let rect = f.offsetBy(dx: -win.bounds.minX, dy: -win.bounds.minY)
        .applying(CGAffineTransform(scaleX: CGFloat(image.width) / win.bounds.width, y: CGFloat(image.height) / win.bounds.height))
    guard let crop = image.cropping(to: rect) else { return "" }
    let read = VNRecognizeTextRequest()
    read.recognitionLevel = .accurate
    try VNImageRequestHandler(cgImage: crop).perform([read])
    return (read.results ?? []).compactMap { $0.topCandidates(1).first }.filter { $0.confidence > 0.6 }.map(\.string).joined(separator: " | ")
}
