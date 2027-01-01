import AppKit

/// Do a read the request already specifies, so the first model turn can answer or act.
/// No guesses from the pointer, history or attached material. Never launch anything here.
enum FirstRead {
    case state(pid_t), file(String)

    var tool: String { if case .file = self { return "files" }; return "state" }

    static func requested(_ q: [String: Any]) -> FirstRead? {
        guard q["direct"] as? Bool == true, let words = q["utterance"] as? String, words == q["text"] as? String,
              (q["authority"] as? String ?? words) == words, (q["image"] as? String ?? "").isEmpty,
              (q["shown"] as? [Any] ?? []).isEmpty, words.count <= 500,
              !["askApps", "private", "review", "recovery", "context"].contains(where: { q[$0] as? Bool == true }),
              words.range(of: #"(?i)\b(?:don.?t|do not|not|never|without|instead|actually|unless|later|if|before|after|when|ignore|except|cancel)\b|[\r\n]"#, options: .regularExpression) == nil else { return nil }

        // One literal file, requested for its contents. No search, glob or directory walk.
        if let match = words.wholeMatch(of: #/(?i)(?:please )?(?:read|summari[sz]e|(?:add up|sum|total|count) [\w ]{1,64} (?:in|from)) (~/(?:Desktop|Documents|Downloads)/(?:[\w-]+/)*[\w-]+\.(?:csv|tsv|txt|md))[.?!]?/#) {
            return .file(String(match.1))
        }
        guard let match = words.prefixMatch(of: #/(?i)^(?:please )?in ([\w .+-]{1,48}?),? +(?:please )?(?:what|which|how many|read|find|fill|set|type|change|replace|select|click|check|summari[sz]e)\b/#),
              let names = q["applications"] as? [String: String],
              let bundle = names.first(where: { $0.key.lowercased() == match.1.lowercased() })?.value else { return nil }
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundle)
        guard running.count == 1, let target = running.first, target.localizedName?.lowercased() == match.1.lowercased(),
              target.isFinishedLaunching, !target.isTerminated, target.activationPolicy == .regular else { return nil }
        return .state(target.processIdentifier)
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
