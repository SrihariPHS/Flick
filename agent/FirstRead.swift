import AppKit

/// Reads what the model would ask for first anyway, so that its first turn can answer or act.
/// What is read goes to the AI, so the person's own words have to be about that window and not ask to leave it alone.
/// Nothing is launched, and the act still checks its target.
enum FirstRead {
    case state(pid_t), file(String)

    var tool: String { if case .file = self { return "files" }; return "state" }

    static func requested(_ q: [String: Any], resolve: (String, String?) -> pid_t? = runningApp) -> FirstRead? {
        guard q["direct"] as? Bool == true, let words = q["utterance"] as? String, words == q["text"] as? String,
              (q["authority"] as? String ?? words) == words, (q["image"] as? String ?? "").isEmpty,
              (q["shown"] as? [Any] ?? []).isEmpty,
              !["askApps", "private", "review", "recovery", "context"].contains(where: { q[$0] as? Bool == true }) else { return nil }
        // One literal file, requested for its contents. No search, glob or directory walk.
        if let match = words.wholeMatch(of: #/(?i)(?:please )?(?:read|summari[sz]e|(?:add up|sum|total|count) [\w ]{1,64} (?:in|from)) (~/(?:Desktop|Documents|Downloads)/(?:[\w-]+/)*[\w-]+\.(?:csv|tsv|txt|md))[.?!]?/#) {
            return .file(String(match.1))
        }
        guard q["background"] as? Bool != true, !withheld(words) else { return nil }
        let names = q["applications"] as? [String: String] ?? [:], front = q["focus"] as? String ?? ""
        guard Set(names.values).count <= 1 || names.contains(where: { $0.key.lowercased() == front.lowercased() }) else { return nil }
        let ahead = names.first { $0.key.lowercased() == front.lowercased() }?.value
        if let ahead, directed(words, at: names.filter { $0.value == ahead }.map(\.key)) { return resolve(front, ahead).map { .state($0) } }
        guard Set(names.values).count <= 1 else { return nil }
        if ahead != nil || names.isEmpty, pointsAtWindow(words) { return front.isEmpty ? nil : resolve(front, ahead).map { .state($0) } }
        guard ahead == nil, directed(words, at: Array(names.keys)) else { return nil }
        return names.compactMap { resolve($0.key, $0.value) }.first.map { .state($0) }
    }

    /// They asked not to look, or took it back. Too many words here cost a moment. One too few sends what must not go.
    static func withheld(_ words: String) -> Bool { found(#"(?i)\b(?:don.?t|do not|never|not|no|nothing|none|nobody|without|avoid|stop)\b[^.;!?]{0,30}\b(?:look|read|see|view|peek|glance|open|touch|us(?:e|ing)|check|access|inspect|scan|screenshot|capture|includ|shar(?:e|ing)|upload|transmit|process|send(?:ing)? (?:my|the|any|anything|what|(?:this|that|these) (?:page|window|screen|tab|form|website|site)))|\b(?:don.?t|do not|never|not|no|nothing|nobody|without|avoid|stop)\b[^.;!?]{0,40}\b(?:my|the|this) (?:(?:whole|entire|current|web) )*(?:screen|window|page|tab|webpage|website|site)\b|\bcan.?(?:t|not) (?:share|send|upload)\b|\b(?:leav(?:e|es|ing) (?:this|my|the) (?:computer|mac|pc|machine|device|laptop)|to (?:the |an |any )?(?:ai|cloud|model|internet))\b|\b(?:keep|keeps|stay|stays|is|are)\b[^.;!?]{0,40}\b(?:private|secret|confidential|offline|local|to yourself|on (?:my|this|the) (?:computer|mac|pc|machine|device|laptop))\b|(?:^|[.;,!?]\s*|\b(?:and|but|please|just|then) )(?:ignor(?:e|ing)|disregard(?:ing)?) |\b(?:ignor(?:e|ing)|disregard(?:ing)?) (?:my|the|this|that|it|all|any|every|what)|\bskip (?:my|the|this) (?:screen|window|page|tab|app)\b|\b(?:except|leave)(?: for)? (?:my|the|this) (?:screen|window|page|tab|app)\b|\b(?:privately|keep out|stay out|hands off|eyes off)\b|\b(?:scratch that|never ?mind|forget (?:it|that|this)|cancel that|strike that)\b"#, words) }

    /// "In Notes, add milk" or "the total in Notes". A bare mention can be about the name, and a refusal can hold the same words.
    private static func directed(_ words: String, at apps: [String]) -> Bool {
        let said = unquoted(words), app = apps.map(NSRegularExpression.escapedPattern).joined(separator: "|")
        return found(#"(?i)(?:^|[.!?;\n])\s*(?:(?:please|hey|ok|okay|so|now|and|then)[, ]+)?(?:(?:over )?(?:in|on|from|at|with|using) (?:the |my )?(?:"# + app + #")\b|(?:"# + app + #")\s*[:,])"#, said)
            || found(#"(?i)\b(?:in|on|from|inside|within) (?:the |my )?(?:"# + app + #")\b|\b(?:does|is) (?:the |my )?(?:"# + app + #") (?:say|show|have|showing)\b"#, said) && !found(#"(?i)\b(?:not|no|nothing|never|none|nobody|without|cannot|\w+n.t|dont|cant)\b"#, said)
    }

    private static func pointsAtWindow(_ words: String) -> Bool { found(#"(?i)\b(?:(?:this|current)(?: whole| entire| web)? (?:page|window|tab|form|screen|app|website|site)|(?:the|my)(?: current| whole| entire| web)? (?:page|window|tab|form|screen))(?:\s*(?:$|[.,;:!?)\n])|\s+(?:is|are|says?|and|to|for|in|on|as|with|that|i|please|aloud|loud|out|back|again|first|before|after|but|because|if|when|while|where|what|can|should|from|about|does|do|did|has|shows?|looks?|into|down|up|so|then|by|at|or|right|here|now|larger|bigger|smaller)\b)|\bon ?screen(?:\s*(?:$|[.,;:!?)\n])|\s+(?:now|right|and|is|are|says?|means?|to|please|at|that|then)\b)"#, unquoted(words)) }

    private static func unquoted(_ words: String) -> String {
        words.replacingOccurrences(of: #"(?i)"[^"]*"|“[^”]*”|(?:^|\s)['‘][^'’]*['’](?:[\s.,;:!?]|$)|\b(?:turn|turned|turning|switch) on screen\b|\bscreen (?:in|at|on|of) (?:an? |(?:my |the |your )?(?:i?phone|ipad|tablet|tv|watch|android|kindle|car)\b)|\bhow (?:do|can|to|would|should)\b[^.;!?]*\b(?:the|my) screen\b|\b(?:record|shar|mirror|cast|lock|split|rotat|dimm?|clean)(?:e|ing)? (?:the|my|your) screen\b"#, with: " ", options: .regularExpression)
    }

    private static func found(_ pattern: String, _ words: String) -> Bool { words.range(of: pattern, options: .regularExpression) != nil }

    private static func runningApp(_ name: String, _ bundle: String?) -> pid_t? {
        let running = bundle.map(NSRunningApplication.runningApplications)
            ?? NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.localizedName == name }
        guard running.count == 1, let target = running.first, target.localizedName?.lowercased() == name.lowercased(),
              target.isFinishedLaunching, !target.isTerminated, target.activationPolicy == .regular else { return nil }
        return target.processIdentifier
    }

    func read(in dir: String) -> String? {
        switch self {
        case .file(let path):
            guard let full = try? Files.within(path), full == (path as NSString).expandingTildeInPath,
                  let attrs = try? URL(fileURLWithPath: full).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .volumeIsLocalKey, .isUbiquitousItemKey]),
                  attrs.volumeIsLocal == true, attrs.isUbiquitousItem != true, attrs.isRegularFile == true,
                  let size = attrs.fileSize, (1...6000).contains(size) else { return nil }
            let (ok, text) = Files.run(["do": "read", "path": path])
            return ok ? text : nil
        case .state(let pid):
            // Only the already-connected relay has the right element ids. A per-request pipe
            // keeps screen text off disk and a late reply out of the next request.
            guard FileManager.default.fileExists(atPath: dir + "/linked") else { return nil }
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

    static func readInitial(_ pid: pid_t, from fd: Int32) -> String? {
        let args: [String: Any] = ["app": "\(pid)", "initial": true, "prepare": true]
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
