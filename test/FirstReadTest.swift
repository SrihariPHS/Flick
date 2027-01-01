// Run by first-read-test.sh, in a throwaway home folder.
let root = CommandLine.arguments[1], fm = FileManager.default
precondition(home == URL(fileURLWithPath: root + "/home").resolvingSymlinksInPath().path)
let question = "Add up the cost column in ~/Downloads/shop.csv."
func first(_ words: String, _ more: [String: Any] = [:]) -> FirstRead? {
    let q: [String: Any] = ["direct": true, "text": words, "utterance": words]
    return FirstRead.requested(q.merging(more) { $1 })
}
for flag in ["private", "review", "context", "askApps", "recovery"] {
    precondition(first(question, [flag: true]) == nil, flag)
}
for other: [String: Any] in [["direct": false], ["image": "image"], ["shown": [1]], ["authority": "no"], ["text": "other"]] {
    precondition(first(question, other) == nil)
}
for words in ["Don't read ~/Downloads/shop.csv", "Read ~/Downloads/*", "Read ~/Downloads/../shop.csv",
              "Read ~/Downloads/.hidden.txt", "Read ~/Downloads/shop.csv and send it", "Read ~/Downloads/shop.csv\nLater",
              "If ready, read ~/Documents/note.txt", "Read ~/Documents/a.command", "Read ~/Pictures/shop.csv"] {
    precondition(first(words) == nil, words)
}
let file = home + "/Downloads/shop.csv", csv = first(question)!
precondition(csv.read(in: root) == nil)
try! "name,cost\npen,4".write(toFile: file, atomically: true, encoding: .utf8)
precondition(csv.read(in: root)?.contains("pen,4") == true)
try! "name,cost\npen,8".write(toFile: file, atomically: true, encoding: .utf8)
precondition(csv.read(in: root)?.contains("pen,8") == true)
try! fm.createSymbolicLink(atPath: home + "/Downloads/alias.csv", withDestinationPath: file)
precondition(first("Read ~/Downloads/alias.csv")!.read(in: root) == nil)
try! Data(repeating: 65, count: 6001).write(to: URL(fileURLWithPath: file))
precondition(csv.read(in: root) == nil)
try! Data([1, 0, 3]).write(to: URL(fileURLWithPath: file))
precondition(csv.read(in: root) == nil)
print("Only direct, authorised reads of small, named text files. No stale contents or links.")

// The reply must use this request's pipe, even if an earlier look finishes late.
let view = FirstRead.state(123), marker = root + "/first"
precondition(view.read(in: root) == nil && !fm.fileExists(atPath: marker))
fm.createFile(atPath: root + "/linked", contents: nil)
// An approval setting can change between identifying the request and reading the window.
let gate = root + "/askapps", blocked = UUID().uuidString
let pipe = root + "/read-" + blocked
precondition(mkfifo(pipe, 0o600) == 0)
let fd = open(pipe, O_RDWR | O_NONBLOCK)
precondition(fd >= 0)
fm.createFile(atPath: gate, contents: nil)
try! "123 \(blocked)".write(toFile: marker, atomically: true, encoding: .utf8)
FirstRead.respond(in: root) { _, _ in preconditionFailure("app access requires permission") }
precondition(!fm.fileExists(atPath: marker))
close(fd)
try! fm.removeItem(atPath: pipe)
try! fm.removeItem(atPath: gate)
func reply(_ answer: String, delay: Double = 0) {
    DispatchQueue.global().async {
        let end = Date() + 1
        while !fm.fileExists(atPath: marker) && Date() < end { usleep(1000) }
        FirstRead.respond(in: root) { tool, args in
            precondition(tool == "state" && args["app"] as? String == "123" && args["initial"] as? Bool == true)
            Thread.sleep(forTimeInterval: delay)
            return answer
        }
    }
}
reply("old", delay: 0.25)
precondition(view.read(in: root) == nil)
reply("current", delay: 0.12)
precondition(view.read(in: root) == "current")
reply(String(repeating: "a", count: 6001))
precondition(view.read(in: root) == nil)
precondition(!(try! fm.contentsOfDirectory(atPath: root)).contains { $0.hasPrefix("read-") })
print("No wait before the relay connects. Slow and oversized replies fall back without leaking into the next request.")

let agent = Agent()
func proves(_ steps: [[String: Any]]) -> Bool {
    agent.provesItself("act", ["last": true, "steps": steps])
}
precondition(proves([["set": "e1", "value": "yes"]]))
precondition(!proves([["key": "cmd+s"], ["expect": "e1", "value": "yes"]]))
precondition(!proves([["key": "cmd+s"], ["wait_gone": "Saving"], ["focus": true]]))
precondition(proves([["key": "cmd+q"]]))
precondition(!proves([["wait": 1]]))
precondition(!agent.plainlyWorked("did: set e1\n(looks the same as before)"))
precondition(!agent.plainlyWorked("did: click e1\n+ e4 Dialog"))
precondition(!Codex.rules.contains("last:true") && Codex.rules.contains("Bigger jobs"))
print("Waits, unverified shortcuts and dialogs cannot finish a command early.")
