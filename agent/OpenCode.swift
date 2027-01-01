import Foundation

/// OpenCode with the models you use there. It speaks the Agent Client Protocol; `flick-agent opencode` turns that into
/// the lines the claude command would write, so Stop, the questions and the early "Done." are the same code.
final class OpenCode: Agent {
    override var missing: String { "OpenCode stopped. Check that it’s installed and you’re signed in, then try again." }
    override func launch() -> Process {
        startEngine(socketPath)
        let p = Process()
        p.executableURL = here.appendingPathComponent("flick-agent")
        p.arguments = ["opencode", socketPath, dir, "\(getpid())"]
        p.environment = ProcessInfo.processInfo.environment
        return p
    }
    static var program: String? {
        [home + "/.opencode/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.local/bin"].map { $0 + "/opencode" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

/// One conversation with a running `opencode acp`.
final class Wire {
    private let p = Process(), to = Pipe(), from = Pipe(), gate = NSCondition()
    private var count = 0, answers: [Int: [String: Any]] = [:], over = false
    var update: ([String: Any]) -> Void = { _ in }

    init?(in folder: String, relay: [String] = []) {
        guard let program = OpenCode.program else { return nil }
        // Its own shell, files and web tools, and the servers set up in it, are not there for the model. Only Flick's are,
        // and those ask before what can't be undone. Everything not named is refused, also what a later version adds.
        // The last rule that fits counts, so they are written in order, "*" first.
        let rules: [String: Any] = ["*": "deny", "cu_*": "allow", "skill": "deny"]
        var settings: [String: Any] = ["permission": rules, "share": "disabled", "autoupdate": false, "default_agent": "flick",
                                       "agent": ["flick": ["mode": "primary", "prompt": prompt, "permission": rules]]]
        // Its own setup stays out: a plugin from there would run without asking. The sign-in is kept elsewhere, and which
        // models there are is taken along.
        let file = home + "/.config/opencode/opencode.json"
        let theirs = FileManager.default.contents(atPath: file).flatMap { (try? JSONSerialization.jsonObject(with: $0, options: .json5Allowed)) as? [String: Any] } ?? [:]
        for name in ["provider", "model", "small_model", "enabled_providers", "disabled_providers"] { settings[name] = theirs[name] }
        if !relay.isEmpty { settings["mcp"] = ["cu": ["type": "local", "command": relay, "enabled": true]] }
        var env = ProcessInfo.processInfo.environment
        env["XDG_CONFIG_HOME"] = folder + "/setup"
        env["OPENCODE_CONFIG_CONTENT"] = String(decoding: (try? JSONSerialization.data(withJSONObject: settings, options: .sortedKeys)) ?? Data(), as: UTF8.self)
        p.executableURL = URL(fileURLWithPath: program); p.arguments = ["acp"]; p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: folder)
        p.standardInput = to; p.standardOutput = from; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        Thread.detachNewThread { [self] in
            let lines = Lines(from.fileHandleForReading.fileDescriptor)
            while let line = lines.next() {
                guard let m = parse(line) else { continue }
                if m["method"] as? String == "session/request_permission" {
                    // Nothing of its own should come this far. If it does, no.
                    put(["jsonrpc": "2.0", "id": m["id"]!, "result": ["outcome": ["outcome": "cancelled"]]], to: to.fileHandleForWriting)
                } else if m["method"] != nil {
                    if let id = m["id"] { put(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not offered"]], to: to.fileHandleForWriting) }
                    else if let u = (m["params"] as? [String: Any])?["update"] as? [String: Any] { update(u) }
                } else if let id = m["id"] as? Int { gate.lock(); answers[id] = m; gate.broadcast(); gate.unlock() }
            }
            gate.lock(); over = true; gate.broadcast(); gate.unlock()
        }
    }
    func tell(_ method: String, _ params: [String: Any]) { put(["jsonrpc": "2.0", "method": method, "params": params], to: to.fileHandleForWriting) }
    func call(_ method: String, _ params: [String: Any]) -> (result: [String: Any]?, why: String) {
        gate.lock(); count += 1; let id = count; gate.unlock()
        put(["jsonrpc": "2.0", "id": id, "method": method, "params": params], to: to.fileHandleForWriting)
        gate.lock(); defer { gate.unlock() }
        while answers[id] == nil && !over { gate.wait() }
        guard let m = answers.removeValue(forKey: id) else { return (nil, "OpenCode stopped.") }
        if let r = m["result"] as? [String: Any] { return (r, "") }
        let said = (m["error"] as? [String: Any])?["message"] as? String ?? "That did not work."
        return (nil, said.replacingOccurrences(of: "Internal error: ", with: ""))
    }
    func greet() {
        _ = call("initialize", ["protocolVersion": 1, "clientCapabilities": [:] as [String: Any], "clientInfo": ["name": "flick", "version": "1"]])
    }
    func open(_ folder: String) -> (result: [String: Any]?, why: String) { call("session/new", ["cwd": folder, "mcpServers": [] as [Any]]) }
    /// Its server and what that started are groups of their own, so each is ended by name.
    func end() {
        let list = Process(), out = Pipe()
        list.executableURL = URL(fileURLWithPath: "/bin/ps"); list.arguments = ["-axo", "pid=,ppid="]; list.standardOutput = out
        var family: Set<pid_t> = [p.processIdentifier]
        if (try? list.run()) != nil {
            let rows = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n").map { $0.split(separator: " ").compactMap { pid_t($0) } }.filter { $0.count == 2 }
            var grew = true
            while grew { let was = family.count; for r in rows where family.contains(r[1]) { family.insert(r[0]) }; grew = family.count > was }
        }
        for pid in family { kill(pid, SIGKILL) }
    }
}

/// For Settings: the models it offers, one to a line, the one it would use first.
func openCodeModels() -> Never {
    let folder = NSTemporaryDirectory() + "flick-models-\(getpid())"
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    guard let wire = Wire(in: folder) else { exit(1) }
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) { wire.end(); exit(1) }
    wire.greet()
    let session = wire.open(folder).result
    let model = (session?["configOptions"] as? [[String: Any]] ?? []).first { $0["id"] as? String == "model" }
    let now = model?["currentValue"] as? String ?? "", all = (model?["options"] as? [[String: Any]] ?? []).compactMap { $0["value"] as? String }
    if let id = session?["sessionId"] { _ = wire.call("session/delete", ["sessionId": id]) }
    wire.end(); try? FileManager.default.removeItem(atPath: folder)
    print(([now] + all.filter { $0 != now }).filter { !$0.isEmpty }.joined(separator: "\n")); exit(all.isEmpty ? 1 : 0)
}

func openCode(_ socketPath: String, _ dir: String, _ agent: pid_t) -> Never {
    let out = FileHandle.standardOutput, folder = dir + "/work"
    try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    guard let wire = Wire(in: folder, relay: [here.appendingPathComponent("flick-agent").path, "mcp", socketPath, dir, "\(agent)"]) else { exit(1) }
    onExit(of: agent) { wire.end(); exit(0) }
    func linked() -> Bool { FileManager.default.fileExists(atPath: dir + "/linked") }
    wire.greet()
    var begun = wire.open(folder)
    // A chat keeps the tools there were when it began. Flick's can be a moment late: then it begins again.
    if begun.result != nil, !linked() {
        for _ in 0..<400 where !linked() { usleep(25_000) }
        usleep(200_000)
        if let id = begun.result?["sessionId"] { _ = wire.call("session/delete", ["sessionId": id]) }
        begun = linked() ? wire.open(folder) : (nil, "Flick couldn’t connect to it. Try again.")
    }
    let session = begun.result?["sessionId"] as? String ?? ""
    var wrong = begun.why
    if let model = ProcessInfo.processInfo.environment["FLICK_OPENCODE_MODEL"], !model.isEmpty, !session.isEmpty {
        wrong = wire.call("session/set_config_option", ["sessionId": session, "configId": "model", "value": model]).why
    }
    let gate = NSLock()
    var text = "", open: [String: (name: String, input: [String: Any], told: Bool)] = [:], turn = 0, early = false
    func tell(_ id: String) {
        guard let c = open[id], !c.told else { return }
        if open.values.filter({ $0.told }).isEmpty { turn += 1 }  // several at once are one message
        open[id]!.told = true
        put(["type": "assistant", "message": ["id": "turn-\(turn)", "content": [["type": "tool_use", "id": id, "name": "mcp__cu__" + c.name, "input": c.input] as [String: Any]]] as [String: Any]], to: out)
    }
    wire.update = { u in
        gate.lock(); defer { gate.unlock() }
        switch u["sessionUpdate"] as? String {
        case "agent_message_chunk": text += (u["content"] as? [String: Any])?["text"] as? String ?? ""
        case "tool_call", "tool_call_update":
            guard let id = u["toolCallId"] as? String else { return }
            if u["sessionUpdate"] as? String == "tool_call" { text = ""; open[id] = ((u["name"] as? String ?? u["title"] as? String ?? "").replacingOccurrences(of: "cu_", with: ""), [:], false) }
            if let input = u["rawInput"] as? [String: Any], !input.isEmpty { open[id]?.input = input }
            let status = u["status"] as? String
            if status == "in_progress" { tell(id) }
            guard status == "completed" || status == "failed", let c = open[id] else { return }
            tell(id); open[id] = nil
            let came = (u["content"] as? [[String: Any]] ?? []).compactMap { ($0["content"] as? [String: Any])?["text"] as? String }.joined(separator: "\n")
            put(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id, "is_error": status == "failed", "content": came] as [String: Any]]]], to: out)
            // Told "Done." already: the model need not say it too.
            if status == "completed", c.input["last"] as? Bool == true {
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
                    guard FileManager.default.fileExists(atPath: dir + "/over") else { return }
                    gate.lock(); early = true; gate.unlock()
                    wire.tell("session/cancel", ["sessionId": session])
                }
            }
        default: break
        }
    }
    // What the user adds on the way comes next, in the same request.
    let words = Words()
    while let first = words.wait() {
        var asked = first, failed = false
        while true {
            gate.lock(); text = ""; early = false; open = [:]; gate.unlock()
            if session.isEmpty || !wrong.isEmpty { text = "OpenCode said: " + (wrong.isEmpty ? "it could not start." : String(wrong.prefix(220))); failed = true; break }
            let r = wire.call("session/prompt", ["sessionId": session, "prompt": [["type": "text", "text": asked]]])
            if r.result == nil { text = "OpenCode said: " + r.why.prefix(220); failed = true; break }
            guard let more = words.now() else { break }
            asked = more
        }
        gate.lock(); let said = early && !failed ? "Done." : text.trimmingCharacters(in: .whitespacesAndNewlines); gate.unlock()
        put(["type": "result", "is_error": failed, "result": said] as [String: Any], to: out)
    }
    wire.end(); exit(0)
}
