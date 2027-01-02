import AppKit

/// Do a read the request already specifies, so the first model turn can answer or act.
/// No guesses from the pointer, history or attached material. Never launch anything here.
enum FirstRead {
    case state(pid_t, question: Bool = false), file(String)

    var tool: String { if case .file = self { return "files" }; return "state" }

    var coldQuestion: Bool {
        if case .state(_, let question) = self { return question }
        return false
    }

    static func requested(_ q: [String: Any], extended: Bool = false, resolve: (String, String) -> pid_t? = runningApp) -> FirstRead? {
        guard q["direct"] as? Bool == true, let words = q["utterance"] as? String, words == q["text"] as? String,
              (q["authority"] as? String ?? words) == words, (q["image"] as? String ?? "").isEmpty,
              (q["shown"] as? [Any] ?? []).isEmpty, words.count <= 500, !words.contains(where: \.isNewline),
              !["askApps", "private", "review", "recovery", "context"].contains(where: { q[$0] as? Bool == true }),
              words.range(of: #"(?i)\b(?:don.?t|do not|not|never|without|instead|actually|unless|later|if|before|after|when|ignore|except|cancel)\b"#, options: .regularExpression) == nil else { return nil }

        // One literal file, requested for its contents. No search, glob or directory walk.
        if let match = words.wholeMatch(of: #/(?i)(?:please )?(?:read|summari[sz]e|(?:add up|sum|total|count) [\w ]{1,64} (?:in|from)) (~/(?:Desktop|Documents|Downloads)/(?:[\w-]+/)*[\w-]+\.(?:csv|tsv|txt|md))[.?!]?/#) {
            return .file(String(match.1))
        }
        // Read only a single named app. Different aliases of one bundle are fine.
        guard q["background"] as? Bool != true,
              let names = q["applications"] as? [String: String], Set(names.values).count == 1,
              words.range(of: #"(?i)\b(?:no wait|wait no|scratch that|never mind|nevermind|i meant|hold on|on second thought)\b"#, options: .regularExpression) == nil else { return nil }
        if extended {
            // A named app is not enough when the user corrected, deferred
            // or qualified the request. Approval remains a separate step.
            guard words.range(of: #"(?i)\b(?:no|background|behind|focus|front|wait|stop|forget|correction|scratch|tomorrow|while i|tell me how|how to|how do i)\b"#, options: .regularExpression) == nil else { return nil }
        }
        if let direct = named(words, extended: extended, names: names, resolve: resolve) { return direct }
        guard extended, let focus = q["focus"] as? String,
              let match = words.prefixMatch(of: #/(?i)^(?:please )?in ([\w .+-]{1,48}), +([\w ’'-]{3,120}), +/#),
              match.1.lowercased() == focus.lowercased(),
              match.2.range(of: #"(?i)\b(?:told|says?|said|reads?|wrote|asked|maybe|might|perhaps|quote|example|imagine|suppose|should|would|could|may|then)\b"#, options: .regularExpression) == nil else { return nil }
        return named("In \(match.1), " + words[match.range.upperBound...], extended: true, names: names, resolve: resolve)
    }

    private static func named(_ words: String, extended: Bool, names: [String: String], resolve: (String, String) -> pid_t?) -> FirstRead? {
        if extended {
            if let match = words.prefixMatch(of: #/(?i)^(?:please )?in ([\w .+-]{1,48}?),? +(?:(?:can|could|would) you )?(?:please )?(?:(am i|have i|do i|is there|are there|who(?:['’]?s)?|where(?:['’]?s)?)|activate|enable|disable|deactivate|toggle|uncheck|press|tap|take|send|order|renew|tell|download|upload|get rid of|stick|wake|call|book|finish|delete|remove|pay|submit|post|publish|pin|archive|restore|mark|clear|create|copy|edit|update|search|navigate|resize|close|mute|unmute|increase|decrease|raise|lower|fix|undo|redo|straighten)\b/#),
               let bundle = names.first(where: { $0.key.lowercased() == match.1.lowercased() })?.value,
               let pid = resolve(String(match.1), bundle) {
                return .state(pid, question: match.2 != nil)
            }
        }
        guard let match = words.prefixMatch(of: #/(?i)^(?:please )?in ([\w .+-]{1,48}?),? +(?:(?:can|could|would) you )?(?:please )?(what(?:['’]?s)?|which|how many|how much|read|find|fill|set|type|change|replace|select|click|check|summari[sz]e|add|put|move|turn|switch|adjust|make|sort|filter|choose|tick|untick|show me|open|expand|hide|scroll|play|pause|rename|save)\b/#),
              let bundle = names.first(where: { $0.key.lowercased() == match.1.lowercased() })?.value,
              let pid = resolve(String(match.1), bundle) else { return nil }
        let verb = match.2.lowercased()
        return .state(pid, question: verb.hasPrefix("what") || verb == "which" || verb.hasPrefix("how "))
    }

    private static func runningApp(_ name: String, _ bundle: String) -> pid_t? {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        guard running.count == 1, let target = running.first, target.localizedName?.lowercased() == name.lowercased(),
              target.isFinishedLaunching, !target.isTerminated, target.activationPolicy == .regular else { return nil }
        return target.processIdentifier
    }

    func read(in dir: String, engine: String? = nil) -> String? {
        switch self {
        case .file(let path):
            guard let full = try? Files.within(path), full == (path as NSString).expandingTildeInPath,
                  let attrs = try? URL(fileURLWithPath: full).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .volumeIsLocalKey, .isUbiquitousItemKey]),
                  attrs.volumeIsLocal == true, attrs.isUbiquitousItem != true, attrs.isRegularFile == true,
                  let size = attrs.fileSize, (1...6000).contains(size) else { return nil }
            let (ok, text) = Files.run(["do": "read", "path": path])
            return ok ? text : nil
        case .state(let pid, _):
            // Only the already-connected relay has the right element ids. A per-request pipe
            // keeps screen text off disk and a late reply out of the next request.
            guard FileManager.default.fileExists(atPath: dir + "/linked") else {
                guard coldQuestion, let engine, !FileManager.default.fileExists(atPath: dir + "/askapps"),
                      let fd = connectEngine(engine) else { return nil }
                defer { close(fd) }
                return Self.readQuestion(pid, from: fd)
            }
            let id = UUID().uuidString, pipe = dir + "/read-" + id
            guard mkfifo(pipe, 0o600) == 0 else { return nil }
            defer { unlink(pipe) }
            let fd = open(pipe, O_RDWR | O_NONBLOCK)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            guard (try? Data("\(pid) \(id)".utf8).write(to: URL(fileURLWithPath: dir + "/first"), options: .atomic)) != nil else { return nil }
            var watch = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            guard poll(&watch, 1, 160) > 0 else { return nil }
            var bytes = [UInt8](repeating: 0, count: 6001)
            let n = Darwin.read(fd, &bytes, bytes.count)
            guard n > 1, bytes[n - 1] == 0 else { return nil }
            return String(decoding: bytes.prefix(n - 1), as: UTF8.self)
        }
    }

    /// A cold question can be answered while Claude starts. This temporary connection
    /// must never supply action targets. Use the same completeness checks as a warm read.
    static func readQuestion(_ pid: pid_t, from fd: Int32) -> String? {
        readInitial(pid, from: fd, textOnly: true)
    }

    static func readInitial(_ pid: pid_t, from fd: Int32, textOnly: Bool) -> String? {
        var args: [String: Any] = ["app": "\(pid)", "initial": true, "textOnly": textOnly]
        if !textOnly { args["prepare"] = true }
        put(["jsonrpc": "2.0", "id": "first", "method": "tools/call",
             "params": ["name": "state", "arguments": args]], to: FileHandle(fileDescriptor: fd))
        let deadline = ProcessInfo.processInfo.systemUptime + 0.16
        var bytes = Data(), chunk = [UInt8](repeating: 0, count: 8192)
        while bytes.count < 40_000 {
            var watch = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let left = Int32(1000 * (deadline - ProcessInfo.processInfo.systemUptime))
            guard left > 0, poll(&watch, 1, left) > 0 else { return nil }
            let count = recv(fd, &chunk, chunk.count, MSG_DONTWAIT)
            guard count > 0 else { return nil }
            bytes.append(chunk, count: count)
            guard bytes.last == 10 else { continue }
            guard let reply = parse(String(decoding: bytes, as: UTF8.self)), reply["id"] as? String == "first",
                  let result = reply["result"] as? [String: Any], result["isError"] as? Bool == false,
                  let content = result["content"] as? [[String: Any]], let text = content.first?["text"] as? String,
                  !text.isEmpty else { return nil }
            if textOnly {
                return text.hasPrefix("# Read only\n") && text.utf8.count <= 6000 ? text : nil
            }
            return preparedView(text, pid: pid)
        }
        return nil
    }

    static func preparedView(_ text: String, pid: pid_t) -> String? {
        // A previous engine accepts unknown arguments. Require explicit
        // support for the pinned act path before supplying its targets.
        let prefix = "# Prepared\n"
        guard text.hasPrefix(prefix) else { return nil }
        let view = text.dropFirst(prefix.count)
        guard view.utf8.count <= 6000, view.prefix(while: { $0 != "\n" }).hasSuffix(" pid=\(pid)") else { return nil }
        return String(view)
    }

    /// Called by the relay's existing directory observer, on the same connection as act.
    static func respond(in dir: String, ask: (String, [String: Any]) -> String?) {
        let path = dir + "/first"
        guard let note = try? String(contentsOfFile: path, encoding: .utf8), (try? FileManager.default.removeItem(atPath: path)) != nil else { return }
        let fields = note.split(separator: " ")
        guard fields.count == 2, let pid = pid_t(fields[0]), let id = UUID(uuidString: String(fields[1])),
              !FileManager.default.fileExists(atPath: dir + "/askapps") else { return }
        let fd = open(dir + "/read-" + id.uuidString, O_WRONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else { return }
        defer { close(fd) }
        let state = ask("state", ["app": "\(pid)", "initial": true]) ?? ""
        let answer = state.utf8.count <= 6000 ? state : ""
        answer.withCString { _ = write(fd, $0, answer.utf8.count + 1) }
    }
}
