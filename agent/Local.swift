import Foundation

/// A model behind an address of its own: Ollama or LM Studio on this Mac, or any server that speaks the same language.
/// Everything but the model is the Claude side's. `flick-agent local` stands in for the claude command, so the relay with
/// its questions, Stop, what is added on the way and the early "Done." are the same code.
final class Local: Agent {
    override var missing: String { "The AI stopped. Try again." }
    override func launch() -> Process {
        startEngine(socketPath)
        let p = Process()
        p.executableURL = here.appendingPathComponent("flick-agent")
        p.arguments = ["local", socketPath, dir, "\(getpid())"]
        p.environment = ProcessInfo.processInfo.environment
        return p
    }
    override func take(_ q: [String: Any]) {
        // The key comes this way, not in arguments or the environment, where other programs could read it.
        if let key = q["serverKey"] as? String { put(["type": "key", "key": key], to: input!); return }
        super.take(q)
    }
}

/// Never follows a server to another address: the chat and the key are for the one that was chosen.
private final class Stay: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

/// What the agent sends, kept in order until it is wanted.
final class Words {
    private let gate = NSCondition()
    private var came: [String] = [], ended = false, secret = ""
    var key: String { gate.lock(); defer { gate.unlock() }; return secret }
    init() {
        Thread.detachNewThread { [self] in
            let lines = Lines(0)
            while let line = lines.next() {
                guard let m = parse(line) else { continue }
                gate.lock()
                if m["type"] as? String == "key" { secret = m["key"] as? String ?? "" }
                else if let parts = (m["message"] as? [String: Any])?["content"] as? [[String: Any]] { came.append(parts.compactMap { $0["text"] as? String }.joined(separator: "\n")) }
                gate.signal(); gate.unlock()
            }
            gate.lock(); ended = true; gate.signal(); gate.unlock()
        }
    }
    func now() -> String? { gate.lock(); defer { came = []; gate.unlock() }; return came.isEmpty ? nil : came.joined(separator: "\n") }
    /// Nil once the agent has gone.
    func wait() -> String? {
        gate.lock(); while came.isEmpty && !ended { gate.wait() }; gate.unlock()
        return now()
    }
}

/// What the big models do without being told.
let plainRules = """


Tools, exactly: `app` is always the name of an app, such as "Finder", never empty; call apps if you don't know it. Look with state before you answer about something on the screen, and before act. Write paths as "Documents/name", "Desktop/name" or "Downloads/name", never with a user name. If a tool says no or finds nothing, correct the call and try once more before you give up.
"""

func onThisMac(_ url: URL) -> Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "") }

/// Reads and writes the lines the claude command would.
func local(_ socketPath: String, _ dir: String, _ agent: pid_t) -> Never {
    let environment = ProcessInfo.processInfo.environment, out = FileHandle.standardOutput
    let model = environment["FLICK_LOCAL_MODEL"] ?? "", base = URL(string: environment["FLICK_LOCAL_URL"] ?? "")
    onExit(of: agent) { exit(0) }

    let words = Words()

    // The relay Claude has too.
    let relay = Process(), to = Pipe(), from = Pipe()
    relay.executableURL = here.appendingPathComponent("flick-agent")
    relay.arguments = ["mcp", socketPath, dir, "\(agent)"]
    relay.standardInput = to; relay.standardOutput = from; relay.standardError = FileHandle.nullDevice
    do { try relay.run() } catch { exit(1) }
    let replies = Lines(from.fileHandleForReading.fileDescriptor)
    var count = 0
    func call(_ method: String, _ params: [String: Any]) -> [String: Any]? {
        count += 1
        put(["jsonrpc": "2.0", "id": "local-\(count)", "method": method, "params": params], to: to.fileHandleForWriting)
        while let line = replies.next() {
            if let r = parse(line), r["method"] == nil, "\(r["id"] ?? "")" == "local-\(count)" { return r["result"] as? [String: Any] ?? ["isError": true, "content": [["type": "text", "text": "That did not work."]]] }
        }
        return nil
    }
    _ = call("initialize", ["protocolVersion": "2025-06-18", "capabilities": [:] as [String: Any], "clientInfo": ["name": "flick", "version": "1"]])
    put(["jsonrpc": "2.0", "method": "notifications/initialized"], to: to.fileHandleForWriting)
    let tools: [[String: Any]] = (call("tools/list", [:])?["tools"] as? [[String: Any]] ?? []).map {
        ["type": "function", "function": ["name": $0["name"] ?? "", "description": $0["description"] ?? "", "parameters": $0["inputSchema"] ?? ["type": "object"]]]
    }

    let settings = URLSessionConfiguration.ephemeral
    settings.timeoutIntervalForRequest = 300  // a model that is not in memory yet is loaded first
    if let base, onThisMac(base) { settings.connectionProxyDictionary = [:] }
    let session = URLSession(configuration: settings, delegate: Stay(), delegateQueue: nil)
    // Thinking before every step takes a model on this Mac most of a minute. Not every server knows how to be asked to leave it.
    var plain = base.map(onThisMac) ?? false
    /// The model's next message, or in words why there is none.
    func next(_ chat: [[String: Any]]) -> (message: [String: Any]?, why: String) {
        guard let base, base.scheme == "https" || base.scheme == "http" && onThisMac(base) else { return (nil, "Pick where your AI runs in Settings. An address on another computer must start with https://.") }
        guard !model.isEmpty else { return (nil, "Pick an AI in Settings first.") }
        var r = URLRequest(url: base.appendingPathComponent("chat/completions"))
        r.httpMethod = "POST"; r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = words.key
        if !key.isEmpty { r.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        var body: [String: Any] = ["model": model, "messages": [["role": "system", "content": prompt + plainRules]] + chat, "tools": tools, "stream": false]
        if plain { body["reasoning_effort"] = "none" }
        r.httpBody = json(body)
        let done = DispatchSemaphore(value: 0)
        var got: (Data?, URLResponse?, Error?)
        session.dataTask(with: r) { got = ($0, $1, $2); done.signal() }.resume()
        done.wait()
        let place = onThisMac(base) ? "on this Mac" : "at " + (base.host ?? "that address")
        guard let status = (got.1 as? HTTPURLResponse)?.statusCode else {
            return (nil, (got.2 as? URLError)?.code == .timedOut ? "The AI took too long to answer. Try again." : "No AI answers \(place). \(onThisMac(base) ? "Open Ollama or LM Studio, then try again." : "Check the address in Settings.")")
        }
        if status == 400, plain { plain = false; return next(chat) }
        let reply = got.0.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        if status == 200, let message = (reply?["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any] { return (message, "") }
        if status == 401 || status == 403 { return (nil, "That key didn’t work. Check it in Settings.") }
        let said = (reply?["error"] as? [String: Any])?["message"] as? String ?? reply?["error"] as? String ?? "error \(status)"
        return (nil, "The model server said: " + said.prefix(200))
    }

    var chat: [[String: Any]] = []
    /// Whole requests are left out from the front, and what the screen showed a while ago: a small model holds little.
    func trim() {
        let shown = chat.indices.filter { chat[$0]["role"] as? String == "tool" }
        for i in shown.dropLast(4) where (chat[i]["content"] as? String ?? "").count > 400 { chat[i]["content"] = "(an earlier look, left out)" }
        while json(chat).count > 60_000, let second = chat.indices.dropFirst().first(where: { chat[$0]["role"] as? String == "user" }) { chat.removeSubrange(0..<second) }
    }
    func result(_ text: String, _ failed: Bool = false) { put(["type": "result", "is_error": failed, "result": text] as [String: Any], to: out) }

    while let first = words.wait() {
        chat.append(["role": "user", "content": first])
        var said = "", failed = false, steps = 0
        work: while true {
            if let more = words.now() { chat.append(["role": "user", "content": more]) }
            trim()
            let (message, why) = next(chat)
            guard var message else { said = why; failed = true; break }
            // Some think aloud in the answer.
            var text = (message["content"] as? String ?? "").replacingOccurrences(of: #"(?s)<think>.*?</think>"#, with: "", options: .regularExpression)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var calls = message["tool_calls"] as? [[String: Any]] ?? []
            for i in calls.indices where (calls[i]["id"] as? String ?? "").isEmpty { calls[i]["id"] = "call-\(count)-\(i)" }
            message = ["role": "assistant", "content": text]
            if !calls.isEmpty { message["tool_calls"] = calls }
            chat.append(message)
            if calls.isEmpty {
                if let more = words.now() { chat.append(["role": "user", "content": more]); continue }
                said = text; break
            }
            func input(_ c: [String: Any]) -> [String: Any]? {
                let given = (c["function"] as? [String: Any])?["arguments"]
                return given as? [String: Any] ?? parse(given as? String ?? "{}")
            }
            // All of them first: only a call that comes alone can complete the request.
            put(["type": "assistant", "message": ["id": "turn-\(count)", "content": calls.map { c in
                ["type": "tool_use", "id": c["id"] ?? "", "name": "mcp__cu__" + ((c["function"] as? [String: Any])?["name"] as? String ?? ""), "input": input(c) ?? [:]] as [String: Any]
            }] as [String: Any]], to: out)
            var last = false
            for c in calls {
                let f = c["function"] as? [String: Any] ?? [:], id = c["id"] as? String ?? "", input = input(c)
                steps += 1
                var answer = "Those arguments are not valid JSON. Nothing was done.", bad = true
                if steps > 60 { answer = "Too many steps for one request. Say what is done and what is not." }
                else if let input {
                    guard let r = call("tools/call", ["name": f["name"] ?? "", "arguments": input]) else { exit(1) }
                    bad = r["isError"] as? Bool ?? false
                    answer = (r["content"] as? [[String: Any]] ?? []).map { $0["text"] as? String ?? "(a picture, which this model is not shown)" }.joined(separator: "\n")
                }
                put(["type": "user", "message": ["content": [["type": "tool_result", "tool_use_id": id, "is_error": bad, "content": answer] as [String: Any]]]], to: out)
                chat.append(["role": "tool", "tool_call_id": id, "content": answer])
                last = !bad && calls.count == 1 && input?["last"] as? Bool == true
            }
            // The agent says "Done." by itself when the last step shows that it worked. Then the model need not be asked again.
            if last {
                for _ in 0..<10 where !FileManager.default.fileExists(atPath: dir + "/over") { usleep(15_000) }
                if FileManager.default.fileExists(atPath: dir + "/over") { chat.append(["role": "assistant", "content": "Done."]); said = "Done."; break }
            }
            if steps > 70 { said = "That took too many steps, so I stopped. Check what was done."; failed = true; break work }
        }
        if failed { chat.append(["role": "assistant", "content": "(That did not work: \(said))"]) }
        result(said, failed)
    }
    exit(0)
}
