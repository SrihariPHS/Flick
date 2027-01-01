import AppKit

/// Codex, with Codex's own computer use. Flick starts `codex app-server`, hands it the request and answers its questions.
/// Codex stops before every step on the Mac and waits for Flick's yes, so the ask-first rule holds here too.
/// With FLICK_HANDS=flick it gets Flick's own engine instead, through the same relay as Claude, which does the asking itself.
final class Codex: Agent {
    /// Flick's own copy of Codex is only its server, without hands. And what Codex reads by itself can't have saved details taken out of it.
    private let own = ProcessInfo.processInfo.environment["FLICK_HANDS"] == "flick" || Codex.supplied != nil || !Codex.hands || Kit.secrets
    /// Codex's own computer use comes with its desktop app. The command alone has none.
    private static var hands: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["FLICK_HANDS"] != nil || FileManager.default.fileExists(atPath: (environment["CODEX_HOME"] ?? home + "/.codex") + "/plugins/cache/openai-bundled/unified-computer-use")
    }
    /// The copy Flick fetched for someone who has no Codex.
    private static let supplied = ProcessInfo.processInfo.environment["FLICK_CODEX"].flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil }
    private var starting = false, unmarked = false, thread = "", running = "", said = "", id = 10
    // A warm thread can be refused before the first request arrives.
    private var startFailure: String?
    private var early: [[String: Any]] = []  // asked before the thread was there
    private var code: [String: String] = [:], agreed: [String: Bool] = [:], apps = Set<String>(), at = ""
    private var labels: [String: [Int: String]] = [:]  // what each number on screen is called, by app
    private let cards = DispatchQueue(label: "cards")  // one question at a time, and never on the reading thread

    override var missing: String { "Codex stopped. Open Flick setup to try again." }

    override func launch() -> Process {
        let environment = ProcessInfo.processInfo.environment, p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        let off = ["shell_tool", "apps", "memories", "image_generation", "multi_agent", "hooks", "goals"].flatMap { ["-c", "features.\($0)=false"] }
        var hands: [String] = []
        if own {
            startEngine(socketPath)
            func quoted(_ s: String) -> String { String(decoding: (try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self) }
            let relay = here.appendingPathComponent("flick-agent").path
            hands = ["features.computer_use=false", "features.browser_use=false", "features.plugins=false", "mcp_servers.cu.command=" + quoted(relay), "mcp_servers.cu.args=[" + ["mcp", socketPath, dir, "\(getpid())"].map(quoted).joined(separator: ",") + "]",
                     "mcp_servers.cu.tool_timeout_sec=7500", "mcp_servers.cu.default_tools_approval_mode=\"approve\""].flatMap { ["-c", $0] }
        }
        p.arguments = [Codex.supplied ?? "codex"] + off + hands + ["-c", "web_search=\"disabled\"", "-c", "skills.include_instructions=false", "-c", "include_apps_instructions=false", "-c", "project_doc_max_bytes=0"] + (Codex.supplied == nil ? ["app-server"] : [])
        p.environment = environment
        return p
    }
    override func hello() {
        let environment = ProcessInfo.processInfo.environment
        send("initialize", ["capabilities": ["experimentalApi": true], "clientInfo": ["name": "flick", "title": "Flick", "version": "1.0"]], 1)
        put(["method": "initialized", "params": [:] as [String: Any]], to: input!)
        let open: [String: Any] = ["type": "function", "name": "open_item", "description": "Open an app, a file or a web address at once, behind the user's windows. Far quicker than doing it by hand. show: bring it to the front.",
                                   "inputSchema": ["type": "object", "required": ["item"], "properties": ["item": ["type": "string", "description": "app name, ~/path or https://…"], "app": ["type": "string"], "show": ["type": "boolean"]]] as [String: Any]]
        let more: [String: Any] = ["type": "function", "name": "new_flick", "description": "Start another Flick that does a task by itself, at the same time.",
                                   "inputSchema": ["type": "object", "required": ["task"], "properties": ["task": ["type": "string"]]] as [String: Any]]
        let quit: [String: Any] = ["type": "function", "name": "quit_app", "description": "Close an app, as its own Quit command does. It keeps unsaved work: then it stays open and says so.",
                                   "inputSchema": ["type": "object", "required": ["app"], "properties": ["app": ["type": "string"]]] as [String: Any]]
        var start: [String: Any] = ["model": environment["FLICK_MODEL"] ?? "gpt-6-luna", "ephemeral": true, "sandbox": "read-only", "approvalPolicy": "on-request", "cwd": dir,
                                    "developerInstructions": own ? prompt : Codex.rules, "dynamicTools": own ? [] : [Files.tool.merging(["type": "function"]) { $1 }, open, quit, more, Notes.tool.merging(["type": "function"]) { $1 }] + Kit.tools.map { $0.merging(["type": "function"]) { $1 } }]
        if let tier = environment["FLICK_TIER"], tier != "default" { start["serviceTier"] = tier }
        send("thread/start", start, 2)
    }
    private func send(_ method: String, _ params: [String: Any], _ id: Int) { put(["id": id, "method": method, "params": params], to: input!) }

    override func say(_ text: String, image: String = "") {
        if let startFailure { finish(startFailure, failed: true); return }
        var parts: [[String: Any]] = [["type": "text", "text": text, "text_elements": [] as [Any]]]
        if !image.isEmpty { parts.append(["type": "localImage", "path": image]) }
        if thread.isEmpty || starting { early += parts; return }  // goes along as soon as it can
        id += 1
        if running.isEmpty { said = ""; starting = true; send("turn/start", ["threadId": thread, "effort": effort, "input": parts], id) }
        else { send("turn/steer", ["threadId": thread, "expectedTurnId": running, "input": parts], id) }
    }

    override func heard(_ e: [String: Any]) {
        turn.lock(); defer { turn.unlock() }
        let method = e["method"] as? String ?? "", a = e["params"] as? [String: Any] ?? [:], item = a["item"] as? [String: Any] ?? [:]
        if method.isEmpty {
            if let result = e["result"] as? [String: Any], let t = (result["thread"] as? [String: Any])?["id"] as? String, thread.isEmpty {
                thread = t; startFailure = nil
                // Its controls take seconds to start: that need not wait for a request.
                if !own { send("mcpServer/tool/call", ["threadId": t, "server": "cua_repl", "tool": "js", "arguments": ["code": "await cua.listApps({ emit: false })", "title": "Getting ready"]], 3) }
                if !early.isEmpty { id += 1; starting = true; send("turn/start", ["threadId": thread, "effort": effort, "input": early], id); early = [] }
            } else if e["id"] as? Int == 3 {
                trace("ready")  // its manual came with that; what matters of it is in our own rules
            } else if let error = e["error"] as? [String: Any] {
                let reason = error["message"] as? String ?? missing
                if thread.isEmpty, let id = e["id"] as? Int, id == 1 || id == 2 { startFailure = reason; early = [] }
                if busy { starting = false; finish(reason, failed: true) }
            }
            return
        }
        if let ask = e["id"] { return question(method, a, ask) }
        switch method {
        case "turn/started":
            running = (a["turn"] as? [String: Any])?["id"] as? String ?? ""; starting = false
            if !early.isEmpty, !running.isEmpty { id += 1; send("turn/steer", ["threadId": thread, "expectedTurnId": running, "input": early], id); early = [] }
        case "item/started" where own && item["type"] as? String == "mcpToolCall":
            let name = item["tool"] as? String ?? "", input = item["arguments"] as? [String: Any] ?? [:], said = label(name, input)
            let changes = ["act", "open", "files"].contains(name)
            // Several calls in one go: none of them alone completes the request.
            for key in tools.keys { tools[key]!.last = false }
            tools[item["id"] as? String ?? ""] = (said, changes, tools.isEmpty && provesItself(name, input))
            watching = waits(name, input)
            used = true; calls += 1
            trace("→ \(name) " + String(decoding: json(input), as: UTF8.self))
            emit(["status": said, "tool": true])
        case "item/completed" where own && item["type"] as? String == "mcpToolCall":
            guard let (label, changes, last) = tools.removeValue(forKey: item["id"] as? String ?? "") else { return }
            let result = item["result"] as? [String: Any], came = (result?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            worked = item["status"] as? String != "failed" && result?["isError"] as? Bool != true
            trace("← \(came.count) chars " + came.prefix(700))
            if changes, worked { changed = true }
            if !worked { stumbled = true }
            watching = nil
            emit(["activity": label, "mutating": changes, "ok": worked])
            let mine = label == "Working on it"
            if mine, settled(last) { id += 1; if !running.isEmpty { send("turn/interrupt", ["threadId": thread, "turnId": running], id) }; return }
            if last, !mine, worked, busy, !steered, !stumbled, tools.isEmpty, plainlyWorked(came) {
                FileManager.default.createFile(atPath: dir + "/over", contents: nil)
                tail = true
                finish("Done.", failed: false)
                id += 1
                if !running.isEmpty { send("turn/interrupt", ["threadId": thread, "turnId": running], id) }
            }
        case "item/started" where item["type"] as? String == "mcpToolCall":
            let input = item["arguments"] as? [String: Any] ?? [:]
            code[item["id"] as? String ?? ""] = input["code"] as? String ?? ""
            used = true; calls += 1
            trace("→ js " + (input["code"] as? String ?? ""))
            emit(["status": input["title"] as? String ?? "Working", "tool": true])
        case "item/completed" where item["type"] as? String == "mcpToolCall":
            let came = ((item["result"] as? [String: Any])?["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            learn(came)
            worked = item["status"] as? String != "failed"
            if came.isEmpty { trace("← " + String(decoding: json(item), as: UTF8.self).suffix(600)) }
            trace("← \(came.count) chars " + came.suffix(500))
            code[item["id"] as? String ?? ""] = nil
            emit(["activity": (item["arguments"] as? [String: Any])?["title"] as? String ?? "Working", "mutating": true, "ok": worked])
        case "item/completed" where item["type"] as? String == "agentMessage":
            let text = (item["text"] as? String ?? "").replacingOccurrences(of: #"::[a-z-]+\{[^}]*\}"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { said = text }
        case "turn/completed":
            let t = a["turn"] as? [String: Any] ?? [:]
            running = ""; starting = false; code = [:]; agreed = [:]
            if waiting != nil {  // nobody needs that answer any more
                waiting = nil; try? FileManager.default.removeItem(atPath: dir + "/ask"); try? Data("no".utf8).write(to: URL(fileURLWithPath: dir + "/answer"), options: .atomic)
            }
            if tail {  // it was told "Done." already; what was asked meanwhile starts now
                tail = false; tools = [:]
                if let q = next { next = nil; take(q) }
                return
            }
            guard busy else { return }
            tools = [:]
            if unmarked, said.isEmpty || said == "Done." { worked = false }
            unmarked = false
            if t["status"] as? String == "completed" { finish(said.isEmpty ? "Done." : said, failed: false) }
            else { finish((t["error"] as? [String: Any])?["message"] as? String ?? "That did not work.", failed: true) }
        default: break
        }
    }

    // MARK: Asking first

    private func question(_ method: String, _ a: [String: Any], _ id: Any) {
        func reply(_ result: [String: Any]) { turn.withLock { put(["id": id, "result": result], to: input!) } }
        let look = FileManager.default.fileExists(atPath: dir + "/look")
        if method == "item/tool/call" {
            let name = a["tool"] as? String ?? "", input = a["arguments"] as? [String: Any] ?? [:]
            used = true; calls += 1
            watching = waits(name, input)
            emit(["status": name == "quit_app" ? "Closing \(input["app"] as? String ?? "it")" : label(name == "open_item" ? "open" : name, input), "tool": true])
            cards.async { [self] in
                let seen = name == "files" ? Files.look(input) : nil
                let (ok, text) = seen.map { ($0.0, $0.1.compactMap { $0["text"] as? String }.joined(separator: "\n")) } ?? run(name, input, look: look)
                trace("→ \(name) \(String(decoding: json(input), as: UTF8.self))"); trace("← \(text.prefix(300))")
                turn.withLock { watching = nil; worked = ok || name == "mark"; unmarked = name == "mark" && !ok }  // without a note, words are still an answer. A bare "Done." is not
                if name == "mark" { passOn() }
                emit(["activity": label(name, input), "mutating": !["mark", "guide"].contains(name), "ok": ok])
                if name == "use" { passOn() }
                let over = name == "use" && turn.withLock { settled(ok && input["last"] as? Bool == true) }
                let items = seen?.1.map { ["type": $0["data"] == nil ? "inputText" : "inputImage", $0["data"] == nil ? "text" : "imageUrl": ($0["data"] as? String).map { "data:image/jpeg;base64," + $0 } ?? $0["text"] as? String ?? ""] }
                reply(["contentItems": items ?? [["type": "inputText", "text": text]], "success": ok])
                if over { turn.withLock { self.id += 1; if !running.isEmpty { send("turn/interrupt", ["threadId": thread, "turnId": running], self.id) } } }
            }
            return
        }
        // Its relay has asked the user already where that is needed.
        if own, method == "mcpServer/elicitation/request", a["serverName"] as? String == "cu" { return reply(["action": "accept", "content": [:] as [String: Any]]) }
        guard method == "mcpServer/elicitation/request" else { put(["id": id, "error": ["code": -32601, "message": "Not available. Ask in your reply."]], to: input!); return }
        let meta = a["_meta"] as? [String: Any] ?? [:], params = meta["tool_params"] as? [String: Any] ?? [:]
        let app = ((meta["tool_params_display"] as? [[String: Any]])?.first { $0["name"] as? String == "app" })?["value"] as? String ?? params["app"] as? String ?? "this app"
        let tool = meta["tool_name"] as? String ?? "", call = meta["callId"] as? String ?? "", message = a["message"] as? String ?? "Allow this?"
        trace("?? \(tool) \(a["mode"] ?? "") \(meta["riskLevel"] ?? "no level") \(message.prefix(200))")
        let reads = tool.hasPrefix("get_") || tool.hasPrefix("list_"), low = meta["riskLevel"] as? String == "low"
        at = app
        let script = code[call], names = labels[app] ?? [:]
        cards.async { [self] in
            var yes = !(look && !reads) && a["mode"] as? String == "form"
            // "Allow Computer Use to use “Mail”?" is about the app, whatever its risk is said to be. Settings decides that.
            // What is done in the app is judged below, step by step.
            if yes, !low, !Codex.aboutTheApp(message) { yes = allowed(dir, String(message.prefix(110)), app) }
            if yes, !apps.contains(app), FileManager.default.fileExists(atPath: dir + "/askapps") {
                yes = allowed(dir, "Use \(app)", app, ordinary: true)
            }
            if yes { apps.insert(app) }
            if yes, !reads {
                // Once for each run of code: it has to be answered before its first step.
                if let before = agreed[call] { yes = before } else {
                    if let step = script.map({ Codex.consequence($0, app, names) }) ?? "Use the controls" { yes = allowed(dir, step, app) }
                    agreed[call] = yes
                }
            }
            trace("? \(tool) in \(app): \(yes)")
            reply(yes ? ["action": "accept", "content": [:] as [String: Any]] : ["action": "decline"])
        }
    }
    static func aboutTheApp(_ message: String) -> Bool {
        message.range(of: #"^Allow (?:Codex|ChatGPT|Computer Use) to (?:use|control|access) ["“'‘]?[^"”?\n]{1,80}["”'’]?\s*\??$"#, options: .regularExpression) != nil
    }
    private func run(_ name: String, _ a: [String: Any], look: Bool) -> (Bool, String) {
        if look, !["mark", "guide", "use"].contains(name), name != "files" || !["find", "list", "read", "look"].contains(a["do"] as? String) { return (false, "The user asked you only to look.") }
        switch name {
        case "files": return Files.run(a)
        case "use": return kit.run(a)
        case "guide":
            startEngine(socketPath)
            guard let fd = connectEngine(socketPath) else { return (false, "It could not be shown. Say it in words.") }
            defer { close(fd) }
            let from = Lines(fd), to = FileHandle(fileDescriptor: fd)
            return kit.walk(a) { tool, ask in
                put(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": tool, "arguments": ask]], to: to)
                let result = from.next().flatMap(parse)?["result"] as? [String: Any]
                return result?["isError"] as? Bool == true ? nil : (result?["content"] as? [[String: Any]])?.first?["text"] as? String
            }
        case "mark":
            let app = a["app"] as? String ?? "", names = turn.withLock { labels.first { $0.key.lowercased() == app.lowercased() }?.value ?? [:] }
            return Notes.draw(a, in: dir) { ask in
                // It may give the number it read. Those are its own, so the engine gets every name that number can stand for.
                let tries = (ask["on"] as? [Any] ?? []).map { on -> [String] in
                    let said = "\(on)".trimmingCharacters(in: CharacterSet(charactersIn: "[]# "))
                    guard let n = Int(said) else {  // "Preview", or as it read it: "button Preview"
                        let words = said.split(separator: " ", maxSplits: 1).map(String.init)
                        return words.count == 2 && words[0] == words[0].lowercased() ? [said, words[1]] : [said]
                    }
                    guard let line = names[n] else { return ["-"] }
                    let plain = line.components(separatedBy: ", Secondary Actions: ")[0].components(separatedBy: " Help: ")[0]
                    var all: [String] = []
                    for name in Codex.candidates(plain).prefix(4).dropFirst(plain.contains("Description: ") ? 0 : 2) + Codex.candidates(plain).prefix(1) where !name.isEmpty && !all.contains(name) { all.append(name) }
                    return all.isEmpty ? ["-"] : all
                }
                var ask = ask; ask["on"] = tries.flatMap { $0 }
                startEngine(socketPath)
                guard let fd = connectEngine(socketPath) else { return nil }
                defer { close(fd) }
                put(["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "spots", "arguments": ask]], to: FileHandle(fileDescriptor: fd))
                let result = Lines(fd).next().flatMap(parse)?["result"] as? [String: Any]
                guard result?["isError"] as? Bool != true, let text = (result?["content"] as? [[String: Any]])?.first?["text"] as? String, !text.isEmpty else { return nil }
                var places = text.components(separatedBy: "\n")[...]
                return tries.map { names in
                    let mine = places.prefix(names.count); places = places.dropFirst(names.count)
                    return mine.first { $0 != "-" } ?? "-"
                }.joined(separator: "\n")
            }
        case "new_flick": emit(["newFlick": a["task"] as? String ?? ""]); return (true, "Started. You will not hear back from it.")
        case "quit_app":
            let name = a["app"] as? String ?? ""
            guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName?.lowercased() == name.lowercased() || $0.bundleIdentifier == name }) else { return (true, "\(name) is not running.") }
            app.terminate()
            for _ in 0..<60 { if kill(app.processIdentifier, 0) != 0 { return (true, "\(name) has quit.") }; usleep(50_000) }
            return (false, "\(name) is still open: it may be asking about unsaved work. Leave that to the user.")
        default:
            let item = a["item"] as? String ?? "", show = a["show"] as? Bool ?? false
            let isPage = item.range(of: "^[A-Za-z][A-Za-z0-9+.-]*:", options: .regularExpression) != nil, isFile = item.hasPrefix("~") || item.hasPrefix("/")
            if let step = risky("open", ["url": item]), !allowed(dir, step, a["app"] as? String ?? "Finder") { return (false, "The user said no. Nothing was opened. Do not try another way.") }
            let p = Process(), errors = Pipe()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            p.arguments = (show ? [] : ["-g"]) + ((a["app"] as? String).map { ["-a", $0] } ?? []) + (isPage ? [item] : isFile ? [(item as NSString).expandingTildeInPath] : ["-a", item])
            p.standardError = errors
            guard (try? p.run()) != nil else { return (false, "It could not be opened.") }
            let why = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
            if p.terminationStatus == 0, isPage { settle(a["app"] as? String) }
            return p.terminationStatus == 0 ? (true, "Opened \(item).") : (false, String(why.prefix(300)))
        }
    }

    /// A browser shows its pages to others only when asked to, and a page needs a moment.
    private func settle(_ name: String?) {
        guard let url = URL(string: "https://example.com"), let home = NSWorkspace.shared.urlForApplication(toOpen: url),
              let app = NSWorkspace.shared.runningApplications.first(where: { name == nil ? $0.bundleURL == home : $0.localizedName == name }) else { return }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(app.processIdentifier), "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        usleep(1_200_000)
    }

    /// Remembers what each number on screen is called: Codex presses by number, and a yes needs a name.
    private func learn(_ text: String) {
        for (app, now) in Codex.names(in: text, now: at) {
            guard text.contains("diff from the previous") else { labels[app] = now; continue }
            for line in text.components(separatedBy: "\n") where line.hasPrefix("Removed element IDs:") {
                for part in line.dropFirst(20).split(separator: ",") {
                    let ends = part.split(separator: "-").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                    if let from = ends.first, let to = ends.last, from <= to, to - from < 100_000 { for n in from...to { labels[app]?[n] = nil } }
                }
            }
            labels[app, default: [:]].merge(now) { $1 }
        }
    }
    static func names(in text: String, now: String = "") -> [String: [Int: String]] {
        var app = "", found: [String: [Int: String]] = [:]
        for line in text.components(separatedBy: "\n") {
            if line.contains("Window: "), let hit = line.range(of: #"App: .+?\.$"#, options: .regularExpression) { app = String(line[hit].dropFirst(5).dropLast()); found[app] = [:] }
            else if line.contains("diff from the previous accessibility tree") { app = now }  // it names the window only
            let line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \t+~"))
            guard !app.isEmpty, let end = line.firstIndex(of: " "), let n = Int(line[..<end]) else { continue }
            found[app, default: [:]][n] = String(line[line.index(after: end)...])
        }
        return found
    }

    /// What in this code needs the user's yes, or nil. It looks at the names of the numbers it presses, at names it
    /// searches for itself, at keys that delete or send, and at commands for a terminal.
    static func consequence(_ code: String, _ app: String, _ names: [Int: String]) -> String? {
        func all(_ pattern: String) -> [String] {
            let r = try! NSRegularExpression(pattern: pattern), s = code as NSString
            return r.matches(in: code, range: NSRange(location: 0, length: s.length)).map { s.substring(with: $0.range(at: 1)) }
        }
        let asks = try! NSRegularExpression(pattern: asked, options: .caseInsensitive)
        func minds(_ s: String) -> Bool { asks.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil }
        var held: [String] = []  // a yes covers the whole run, so its card names everything in it
        func hold(_ name: String) { if !held.contains(name) { held.append(name) } }
        // What it reads halfway may be numbered anew: a number after that is one nobody has seen.
        let readAt = code.range(of: "getAXState")?.lowerBound, seen = readAt.map { String(code[..<$0]) } ?? code
        let presses = all(#"\.(?:click|performSecondaryAction)\(\s*([^,)]+)"#)
        for press in presses {
            guard let n = Int(press.trimmingCharacters(in: .whitespaces)) else { continue }
            guard let line = names[n], seen.range(of: #"\(\s*\#(n)\s*[,)]"#, options: .regularExpression) != nil else { hold("Press something it cannot name"); continue }
            // "button Description: Delete, Help: …", "menu item Move to Bin", "button Send"
            if let name = Codex.candidates(line).first(where: minds) { hold(name) }
        }
        // A number it works out itself, or a spot on a picture: then the words it looks for have to do.
        let words = all(#"["'`/]([^"'`/\n]{3,60})["'`/]"#)
        if presses.contains(where: { Int($0.trimmingCharacters(in: .whitespaces)) == nil }) {
            for word in words { let plain = word.replacingOccurrences(of: #"\\[a-zA-Z]|[^A-Za-z’' ]+"#, with: " ", options: .regularExpression)
                if let name = Codex.candidates(plain.trimmingCharacters(in: .whitespaces)).first(where: minds) { hold(name) } }
        }
        let keys = all(#"pressKey\([^"'`]*["'`]([^"'`]+)["'`]"#).map { $0.lowercased() }
        if app == "Finder", keys.contains(where: { $0.range(of: #"(super|cmd|command|meta).*(backspace|delete)"#, options: .regularExpression) != nil }) { hold("Move to Bin") }
        let chats = app.range(of: #"(?i)messages|whatsapp|slack|discord|telegram|signal|teams|messenger"#, options: .regularExpression) != nil
        let mails = app.range(of: #"(?i)mail|outlook|spark"#, options: .regularExpression) != nil
        if chats || mails, keys.contains(where: { ["super+return", "cmd+return", "command+return", "super+shift+d", "cmd+shift+d", "ctrl+return"].contains($0) || chats && ["return", "kp_enter", "enter"].contains($0) }) { hold("Send") }
        // On a web page Return presses the form's button.
        let browses = app.range(of: #"(?i)chrome|safari|firefox|edge|brave|arc|opera|vivaldi|dia"#, options: .regularExpression) != nil
        if browses, keys.contains(where: { ["return", "enter", "kp_enter"].contains($0) }), !keys.contains(where: { $0.hasSuffix("+l") }),
           let button = names.values.compactMap({ line -> String? in
               guard line.hasPrefix("button ") else { return nil }
               let name = Codex.candidates(line)[0].replacingOccurrences(of: "button ", with: "")
               return name.range(of: #"(?i)^(send|submit|post|publish|pay|place (your )?order|buy|purchase|book|reserve|complete|confirm|donate|transfer)\b"#, options: .regularExpression) != nil ? name : nil
           }).min() { hold(button) }
        // Typed text goes through the same rules as for Claude.
        if let line = risky("act", ["app": app, "steps": (words + all(#"["'`]([^"'`]+)["'`]"#)).map { ["type": $0] }]) { hold(line) }
        return held.isEmpty ? nil : held.joined(separator: ", then ")
    }
    private static func candidates(_ line: String) -> [String] {
        let words = line.components(separatedBy: " "), clean = line.components(separatedBy: "Description: ").last ?? line
        return [clean.components(separatedBy: ",").first ?? clean] + (0..<min(5, words.count)).map { words.dropFirst($0).joined(separator: " ") }
    }

    static let rules: String = {
        let (from, to) = (prompt.range(of: "\nActing\n")!, prompt.range(of: "\nBigger jobs\n")!)
        let rest = prompt[to.lowerBound...].replacingOccurrences(of: #" Put last:true on .*?see the result first\."#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "Just press the button: the Mac itself asks the user first, so never ask in words.", with: "Just press the button: Flick itself asks the user first, so never ask in words.")
        return prompt[..<from.lowerBound] + """

        Acting
        - Use as few calls as possible, and no commentary between them. Put every step you can predict into one cua_repl call, ending with getAXState(): that is your proof, so never look again just to check.
        - Open apps, files and web addresses with open_item (behind the user's windows; show:true only if they asked to open, show, play or go to something). Close them with quit_app. Plain file work goes through files.
        - Then use the computer. You already know the API, so the tool's advice to begin with a single lookup does not apply. When keys are enough, one call does it all, the first one too: `let calc = await cua.getApp("Calculator"); await calc.pressKey("Escape"); await calc.typeText("88*12"); await calc.pressKey("Return"); await calc.getAXState();`. getApp prints the numbered controls by itself: read again only after you did something.
        - Else press by the literal number you read: `await app.click(15); await app.setValue(4, "text"); await app.scroll(12, "down", 1);`. Numbers belong to the last reading you saw: press none after a getAXState() in the same call. Use keys (Return, Tab, Escape, BackSpace, Up, space, super+n, super+l) wherever they do. Never let the code work out what to press. Declare each app once with its own name; later calls reuse it.
        - Browser: never type an address into a tab that is already there, it is the user's. open_item opens a new tab by itself; read it with one `let chrome = await cua.getApp("Google Chrome")`.
        - What is only drawn (a game board, a canvas) has no numbers, or one for all of it. That is no reason to stop: `await app.getScreenshot();`, then in one call `await app.click([x, y]); await app.click([x2, y2]); await app.getScreenshot();` with places in that picture.
        - Clearing or erasing a canvas needs a screenshot before and after the clear action. Claim it is empty only when the after screenshot shows no drawing. A disabled Undo, a menu state or an accessibility tree never proves a canvas is clear.
        - If they name an app or a site, do it there, even when you already know the answer.
        - You have no web search: look things up the way a person does, in the browser named below. open_item with a full address such as https://www.google.com/search?q=weather+sydney+tomorrow, then getApp of the browser once.
        - Lasting facts you are sure of: just answer. Anything that changes (prices, weather, hours, news): look it up.
        - Where is, show me, how do I, what does this do, about something on their screen: read the app, then one call to the tool mark, with the name of each thing as you read it, in the order to use them. Press none of them. The notes are the explanation, so then answer in one short sentence without repeating them. Asked to do it: do it, and mark nothing.
        - Work that goes in rounds (a game, a queue): make your move, look, move again, until it is over or they stop you. "Play" and "keep playing" mean the whole game. Never stop after one move to report.

        """ + rest + "\n- Leave these to the user and say so: passwords and codes, payments, security warnings of the browser, captchas, accepting terms, giving anyone access."
    }()
}
