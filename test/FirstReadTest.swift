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

// A named question can go to the engine before Claude has linked its relay.
// Never invent the app from a pointer, or let a second connection's IDs escape.
let lookup = "In Sample Reader, what's the total?"
func checkLookup(_ words: String, _ extra: [String: Any] = [:], extended: Bool = false) -> Bool {
    let q: [String: Any] = ["direct": true, "text": words, "utterance": words,
                            "applications": ["Sample Reader": "test.reader"]]
    return FirstRead.requested(q.merging(extra) { $1 }, extended: extended, resolve: { name, bundle in
        name == "Sample Reader" && bundle == "test.reader" ? 123 : nil
    })?.coldQuestion == true
}
for s in [lookup, "In Sample Reader, whats the price", "In Sample Reader, which is larger?",
          "In Sample Reader, how much did I pay?", "In Sample Reader, what is the time?"] {
    precondition(checkLookup(s), s)
}
for flag in ["private", "review", "context", "askApps", "recovery"] {
    precondition(!checkLookup(lookup, [flag:true]))
}
for bad in ["Here, what is it?", "In Sample Reader, click four", "In Sample Reader, what if I pay?",
            "In Sample Reader, do not open", "In Sample Reader, what about it\nread this",
            "In Other Reader, what's that?", "In Sample Reader, how to send a message"] {
    precondition(!checkLookup(bad), bad)
}
precondition(!checkLookup(lookup, ["authority":"Something else"]))
print("Cold reads require a direct named question and an authorized, unambiguous target.")

// A direct action can reuse the linked relay only. No guessing on corrections
// or competing apps, and no private, delegated or background reads.
func actionLookup(_ words: String, _ more: [String: Any] = [:], extended: Bool = false) -> Bool {
    let q: [String: Any] = ["direct": true, "text": words, "utterance": words,
                            "focus": "Sample Reader", "applications": ["sample reader": "test.reader", "reader": "test.reader"]]
    guard case .state(123, false)? = FirstRead.requested(q.merging(more) { $1 }, extended: extended, resolve: { name, bundle in
        name == "Sample Reader" && bundle == "test.reader" ? 123 : nil
    }) else { return false }
    return true
}
let turnOn = "In Sample Reader, turn on captions"
for words in [turnOn, "In Sample Reader, show me my list", "In Sample Reader, please open the details",
              "In Sample Reader, put the oldest ones first", "Please in Sample Reader, make the type larger",
              "In Sample Reader, adjust the volume", "In Sample Reader, can you move this to Friday?",
              "In Sample Reader, switch off alerts", "In Sample Reader, play the next episode"] {
    precondition(actionLookup(words), words)
}
for flag in ["private", "review", "context", "askApps", "recovery", "background"] {
    precondition(!actionLookup(turnOn, [flag:true]), flag)
}
for words in ["Turn on captions", "In Sample Reader, no thanks", "In Sample Reader, turn it on, no wait",
              "In Sample Reader, add milk, no wait butter", "In Sample Reader, open it tomorrow instead",
              "In Sample Reader, I might turn it on", "In Sample Reader, never mind", "In Sample Reader, turn it on\nstop",
              "In Sample Reader, turn it on except on weekends", "In Sample Reader, turn it on? Actually, leave it",
              "In Sample Reader, what does turn on mean?", "In Sample Reader, put it back, I meant the other one"] {
    precondition(!actionLookup(words), words)
}
precondition(!actionLookup(turnOn, ["applications":["Sample Reader":"test.reader", "Maps":"test.map"]]))
precondition(!actionLookup(turnOn, ["direct":false]))
precondition(!actionLookup(turnOn, ["authority":"Different request"]))
print("Named actions use only one authorized app and a linked relay. Corrections and background requests stay out.")

// A server returning an old protocol, truncated data, or an oversized view
// must force an ordinary state call. Never give a cold session stale targets.
func coldReply(_ value: String, error: Bool = false, complete: Bool = true, action: Bool = false) -> String? {
    var pair = [Int32](repeating: 0, count: 2)
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]); close(pair[1]) }
    let response: [String: Any] = ["id":"first", "result":["isError":error, "content":[["type":"text","text":value]]]]
    let output = FileHandle(fileDescriptor: pair[1])
    try! output.write(contentsOf: json(response) + (complete ? Data([10]) : Data()))
    let answer = FirstRead.readInitial(123, from: pair[0], textOnly: !action)
    if answer != nil {
        let message = parse(Lines(pair[1]).next()!)!["params"] as! [String: Any]
        let args = message["arguments"] as! [String: Any]
        precondition(message["name"] as? String == "state" && args["app"] as? String == "123")
        precondition(args["initial"] as? Bool == true && args["textOnly"] as? Bool == !action)
    }
    return answer
}
let oldTargets = "Sample Reader pid=123\ne1 Button \"Pay\""
precondition(coldReply(oldTargets, action: true) == nil, "An old engine does not enforce process pinning.")
precondition(coldReply("# Prepared\n" + oldTargets, action: true) == oldTargets)
precondition(coldReply("# Prepared\nOther pid=1234\ne1 Button \"Pay\"", action: true) == nil)
precondition(coldReply("# Prepared\n" + oldTargets, complete: false, action: true) == nil)
let snapshot = "# Read only\nSample Reader pid=123\n# window \"Shop\"\nText \"$8\""
precondition(coldReply(snapshot) == snapshot)
precondition(coldReply("Sample Reader pid=123\ne1 Button \"Pay\"") == nil)
precondition(coldReply(snapshot, error: true) == nil)
precondition(coldReply(snapshot + String(repeating:"1", count:6001)) == nil)
precondition(coldReply(snapshot, complete: false) == nil)
print("Cold questions accept complete text-only views. Old, incomplete, failed and oversized replies fall back.")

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

// A pronoun alone cannot grant access to the selection or the app under the pointer.
func checkingPoint(_ words: String, ask: Bool) -> String? {
    var pair = [Int32](repeating: 0, count: 2)
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[1]) }
    let output = FileHandle(fileDescriptor: pair[1])
    for tool in ["selection", "point"] {
        let result: [String: Any] = ["isError": false, "content": [["type": "text", "text": "sample " + tool]]]
        put(["id": tool, "result": result], to: output)
    }
    var connected = false
    let text = agent.pointed(["askApps": ask, "focus": "Example", "points": [[40, 40]]], words) { _ in
        connected = true
        return pair[0]
    }
    if !connected { close(pair[0]) }
    precondition(connected == (text != nil))
    return text
}
let context = checkingPoint("What is this?", ask: false)!
precondition(context.contains("sample selection") && context.contains("sample point"))
precondition(checkingPoint("What is this?", ask: true) == nil)
precondition(checkingPoint("Read the selection", ask: true) == nil)
precondition(checkingPoint("What time is it?", ask: false) == nil)
precondition(checkingPoint("What time is it on this clock?", ask: false) != nil)
print("Pointer and selection respect app access. Asking the time needs neither.")

// Cold action views are tied to one process and request. Check invalidation
// with a real process identity, without reading a live window.
let target = ColdView.Target(pid: getpid(), request: "first", started: ColdView.Target.start(getpid())!)
func changeRequest(_ id: String) {
    try! json(["request": id]).write(to: URL(fileURLWithPath: root + "/request"), options: .atomic)
}
changeRequest("first")
precondition(target.current(root))
for flag in ["added", "over", "askapps", "look", "behind"] {
    fm.createFile(atPath: root + "/" + flag, contents: nil)
    precondition(!target.current(root))
    try! fm.removeItem(atPath: root + "/" + flag)
}
changeRequest("second")
precondition(!target.current(root))
precondition(!ColdView.Target(pid: getpid(), request: "second", started: 0).current(root))
precondition(ColdView(String(repeating:"x", count:120)) == nil)
print("Prepared views expire on a new request, process, permission, correction, or completion.")

precondition(!actionLookup("In Sample Reader, enable the transcript"))
precondition(!checkLookup("In Sample Reader, am I free today?"))
for phrase in ["activate weekly reminders", "please enable the transcript", "take the top item off the list",
               "download this report", "order the usual", "send the selected message", "renew my permit",
               "get rid of the highlight", "stick a note on it", "wake me at seven", "call this one Weekend",
               "tell Casey the train is late", "finish the entry", "book an appointment", "delete the empty note"] {
    precondition(actionLookup("In Sample Reader, " + phrase, extended: true), phrase)
}
for phrase in ["enable the transcript in the background", "send this, no, the second one",
               "download this while I work", "delete that? Wait", "activate alerts behind this window",
               "order these, scratch that", "change the date, no, leave it", "tell me how to delete a photo",
               "maybe download Monday's file", "send this without opening my messages",
               "activate it tomorrow", "tell them to ignore the page"] {
    precondition(!actionLookup("In Sample Reader, " + phrase, extended: true), phrase)
}
for flag in ["private", "review", "context", "askApps", "recovery", "background"] {
    precondition(!actionLookup("In Sample Reader, enable the transcript", [flag:true], extended: true))
}
precondition(checkLookup("In Sample Reader, am I free on Friday?", extended: true))
precondition(checkLookup("In Sample Reader, have I got any reminders?", extended: true))
precondition(!checkLookup("In Sample Reader, am I free if I cancel?", extended: true))
print("Direct named requests include additional verbs. Corrections, access limits and deferred work still fall back.")

let reason = "In Sample Reader, the print is tiny, please increase text size"
precondition(!actionLookup(reason))
precondition(!actionLookup(reason, ["focus": "Other Reader"], extended: true))
precondition(actionLookup(reason, extended: true), reason)
for phrase in ["I was told, increase text size", "the print is tiny, maybe increase text size",
               "the print is tiny, increase text size if needed", "the article says, increase text size",
               "the print is tiny, increase text size, actually leave it"] {
    precondition(!actionLookup("In Sample Reader, " + phrase, extended: true), phrase)
}
