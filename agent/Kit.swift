import Foundation

/// What Flick can do without driving an app: reminders, weather, tidying files, saved details, Undo and so on. They are
/// the Python files beside the app, and `kit_host.py` runs them. It starts with the first one that is wanted.
final class Kit {
    private let dir: String, gate = NSCondition(), writing = NSLock()
    private var into: FileHandle?, count = 0, came: [Int: [[String: Any]]] = [:], ended = false
    init(_ dir: String) { self.dir = dir }

    /// The list of them is written when the app is built. Without it there is nothing to offer.
    static let menu = (try? String(contentsOf: here.appendingPathComponent("menu.txt"), encoding: .utf8)) ?? ""
    static let use: [String: Any] = ["name": "use", "description": "One of Flick's own abilities, as listed in your instructions: reminders and later jobs, weather, saved details, tidying files, paper and PDFs, finding what is wrong with this Mac, its switches, small apps, Undo. Always before driving an app for the same thing.",
        "inputSchema": ["type": "object", "required": ["name"], "properties": ["name": ["type": "string"], "args": ["type": "object", "description": "its arguments by name", "additionalProperties": true],
            "last": ["type": "boolean", "description": "true if the request is complete once this works. Its own words are then the reply"]]]]
    static let guide: [String: Any] = ["name": "guide", "description": "Walk them through something they do themselves (\"show me how\", \"walk me through it\", \"teach me\"). Flick points at one thing at a time and waits until they did it. Read the app first. Give every step you are sure of, one for each click or field. It answers when they have done them all or need help: then guide them on from there, or finish. Only one thing to point at, or several to explain: use mark instead. Never do the steps for them.",
        "inputSchema": ["type": "object", "required": ["app", "steps"], "properties": ["app": ["type": "string"],
            "steps": ["type": "array", "description": "1 to 8, in order", "items": ["type": "object", "required": ["on", "text"], "properties": [
                "on": ["type": "string", "description": "id of the control, a menu path such as File > Export as PDF…, or the exact name of something an earlier step brings up"],
                "text": ["type": "string", "description": "starts with what to do, then why: \"Click Insert: charts are in here\". Under 120 characters"]]]]]]]
    static var tools: [[String: Any]] { menu.isEmpty ? [] : [use, guide] }

    /// Flick's private folder, where the details they saved are. Nothing there, nothing to keep from a model.
    static let support = ProcessInfo.processInfo.environment["FLICK_DATA"] ?? home + "/Library/Application Support/Flick"
    static var secrets: Bool { !menu.isEmpty && ((try? FileManager.default.attributesOfItem(atPath: support + "/details"))?[.size] as? Int ?? 0) > 2 }
    /// Names of what they saved, made and taught, for every request.
    static var standing: String { menu.isEmpty ? "" : (try? String(contentsOfFile: support + "/standing.txt", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

    /// For the instructions. Claude reads only the first 2000 letters of what a tool says about itself.
    static var about: String { menu.isEmpty ? "" : "\n\nFlick's own abilities (the tool use)\n" + menu }

    private func start() -> Bool {
        if into != nil, !ended { return true }
        let p = Process(), i = Pipe(), o = Pipe(), own = here.appendingPathComponent("python/bin/python3")
        p.executableURL = FileManager.default.isExecutableFile(atPath: own.path) ? own : URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = [here.appendingPathComponent("kit_host.py").path]
        p.environment = ProcessInfo.processInfo.environment.merging(["PYTHONDONTWRITEBYTECODE": "1"]) { $1 }
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        p.standardInput = i; p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        into = i.fileHandleForWriting; ended = false
        Thread.detachNewThread { [self] in
            let lines = Lines(o.fileHandleForReading.fileDescriptor)
            while let line = lines.next() {
                guard let d = parse(line), let id = d["id"] as? Int else { continue }
                gate.lock(); came[id, default: []].append(d); gate.broadcast(); gate.unlock()
            }
            gate.lock(); ended = true; gate.broadcast(); gate.unlock()
        }
        return true
    }
    private func tell(_ d: [String: Any]) { writing.lock(); defer { writing.unlock() }; if let into { put(d, to: into) } }
    private var asked: [String: Any] { FileManager.default.contents(atPath: dir + "/request").flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:] }

    /// One question to the host, and everything it wants to know on the way.
    private func call(_ q: [String: Any], limit: Double? = nil, each: () -> Void = {}, need: ([String: Any]) -> String? = { _ in nil }, app: String = "Flick") -> [String: Any] {
        writing.lock(); let up = start(); writing.unlock()
        guard up else { return ["ok": false, "text": "Part of Flick is missing."] }
        gate.lock(); count += 1; let id = count; gate.unlock()
        current = id
        tell(asked.merging(q) { $1 }.merging(["id": id]) { $1 })
        let end = limit.map { Date().addingTimeInterval($0) }, fm = FileManager.default
        while true {
            gate.lock()
            if came[id]?.isEmpty ?? true, !ended { gate.wait(until: Date().addingTimeInterval(0.06)) }
            let d = came[id]?.isEmpty == false ? came[id]!.removeFirst() : nil, over = ended
            gate.unlock()
            guard let d else {
                if over { return ["ok": false, "text": "That stopped before it finished."] }
                if let end, Date() > end { tell(["id": id, "stop": true]); return ["ok": false, "text": "That took too long."] }
                // What only the app knows comes back as a note beside us.
                for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("hosted-h\(id)-") {
                    let data = fm.contents(atPath: dir + "/" + name); try? fm.removeItem(atPath: dir + "/" + name)
                    tell(["id": id, "hosted": Int(name.split(separator: "-").last ?? "") ?? 0, "result": data.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]])
                }
                each(); continue
            }
            if let line = d["tell"] as? String { Notes.leave([["status": line, "tool": true]], in: dir) }
            else if let q = d["app"] as? [String: Any] { Notes.leave([["host": q.merging(["id": "h\(id)-\(d["key"] ?? 0)"]) { $1 }]], in: dir) }
            else if let question = d["ask"] as? String { tell(["id": id, "agree": allowed(dir, question, app, lines: d["lines"] as? [String] ?? [])]) }
            else if let q = d["need"] as? [String: Any] { tell(["id": id, "key": d["key"] ?? 0, "got": need(q) ?? NSNull()]) }
            else if let show = d["show"] as? [String: Any] {
                if let hint = show["hint"] { Notes.leave([["coachHint": hint]], in: dir) }
                else { Notes.leave([["coach": show.merging(["app": app]) { $1 }, "status": "Your turn", "steerable": true]], in: dir) }
            } else { gate.lock(); came[id] = nil; gate.unlock(); return d }
        }
    }
    private var current = 0

    /// Runs one. What it came to is left in `said`, for the side that tells the user.
    func run(_ a: [String: Any]) -> (Bool, String) {
        let look = FileManager.default.fileExists(atPath: dir + "/look"), name = a["name"] as? String ?? ""
        let r = call(["do": "use", "name": name, "args": a["args"] ?? [:] as [String: Any], "look": look])
        if let line = r["undoable"] as? String, !line.isEmpty { Notes.leave([["undoable": line, "undo": r["undo"] ?? ""]], in: dir) }
        try? json(r).write(to: URL(fileURLWithPath: dir + "/said"), options: .atomic)
        let ok = r["ok"] as? Bool ?? false, text = r["text"] as? String ?? ""
        return (ok, r["over"] as? Bool == true ? text + "\n(They have been told this. Reply just Done.)" : text)
    }

    private var walked = 0, walking = ""
    /// Points at one step after the other. `engine` asks the engine: the name of its tool and the arguments.
    func walk(_ a: [String: Any], engine: (String, [String: Any]) -> String?) -> (Bool, String) {
        let fm = FileManager.default, app = a["app"] as? String ?? "", request = asked["request"] as? String ?? ""
        if fm.fileExists(atPath: dir + "/nonotes") { return (false, "The user has notes on the screen switched off. Say it in words.") }
        if fm.fileExists(atPath: dir + "/behind") { return (false, "The app stays behind the user's windows for this. Say it in words.") }
        if walking != request { walking = request; walked = 0 }
        _ = engine("spots", ["app": app, "on": [] as [Any], "show": true])
        for name in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where name.hasPrefix("touch-") { try? fm.removeItem(atPath: dir + "/" + name) }
        var stopped = false
        let r = call(["do": "guide", "app": app, "steps": a["steps"] ?? [], "before": walked], each: {
            for name in ((try? fm.contentsOfDirectory(atPath: dir)) ?? []).filter({ $0.hasPrefix("touch-") }).sorted() {
                let data = fm.contents(atPath: dir + "/" + name); try? fm.removeItem(atPath: dir + "/" + name)
                tell(["id": current, "touch": data.flatMap { try? JSONSerialization.jsonObject(with: $0) } ?? [:]])
            }
            if !stopped, (try? fm.removeItem(atPath: dir + "/added")) != nil { stopped = true; tell(["id": current, "stop": true]) }
        }, need: { q in
            if q["what"] as? String == "read" { return engine("state", ["app": app, "patience": 0.0]) }
            if let menu = q["menu"] { return engine("where", ["app": app, "menu": menu]) }
            let box = engine("spots", ["app": app, "on": [q["id"] ?? ""], "show": true])
            return box == "-" ? "" : box
        }, app: app)
        walked += r["walked"] as? Int ?? 0
        Notes.leave([["coachEnd": true, "status": "Thinking"]], in: dir)
        return (r["ok"] as? Bool ?? false, r["text"] as? String ?? "")
    }

    /// Saved details in place of their names, or why not.
    func filled(_ a: [String: Any]) -> ([String: Any]?, String) {
        guard !Kit.menu.isEmpty, String(decoding: json(a), as: UTF8.self).range(of: #"\{me\.[\w -]{1,40}\}"#, options: [.regularExpression, .caseInsensitive]) != nil else { return (a, "") }
        let app = a["app"] as? String ?? "", r = call(["do": "fill", "args": a, "app": app], app: app)
        return (r["args"] as? [String: Any], r["text"] as? String ?? "")
    }
    /// The details taken out again of what a model is about to read. When that can't be done, it gets nothing.
    func clean(_ item: Any) -> Any? { Kit.secrets ? call(["do": "clean", "item": item], limit: 15)["item"] : item }
    /// "Save my phone number, it's 0412…": kept here and now, without a model hearing it.
    func told(_ words: String) -> [String: Any]? {
        guard !Kit.menu.isEmpty, words.range(of: #"(?i)\b(?:save|remember|store|keep|note|update|change)\b.{0,12}\bmy\b.*[\d@]"#, options: .regularExpression) != nil else { return nil }
        let r = call(["do": "told", "words": words], limit: 8)
        return (r["text"] as? String ?? "").isEmpty ? nil : r
    }
    func shown(_ rows: Any) -> String { call(["do": "shown", "rows": rows], limit: 8)["text"] as? String ?? "" }
}
