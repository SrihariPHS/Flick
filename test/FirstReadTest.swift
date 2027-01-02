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

// Whatever the words are, the model would look first. So the window it will look at goes along with them.
func window(_ words: String, _ more: [String: Any] = [:]) -> pid_t? {
    let q: [String: Any] = ["direct": true, "text": words, "utterance": words,
                            "focus": "Sample Reader", "applications": ["sample reader": "test.reader", "reader": "test.reader"]]
    guard case .state(let pid)? = FirstRead.requested(q.merging(more) { $1 }, resolve: { name, bundle in
        ["Sample Reader": 123, "sample reader": 123, "Notes": 7, "notes": 7][name]
    }) else { return nil }
    return pid
}
let nothingNamed: [String: Any] = ["applications": [String: String]()]
let notes: [String: Any] = ["applications": ["notes": "test.notes"]]
for words in ["In Sample Reader, turn on captions", "In Sample Reader, what's the total?", "In Sample Reader, tom's eating all our data, take him off it",
              "sample reader: bin the old ones", "could you straighten out my list in Sample Reader", "In Sample Reader, add milk, no wait butter",
              "In Sample Reader, don't send it, only save it", "In Sample Reader, turn it on\nand close the help"] {
    precondition(window(words) == 123, words)
}
precondition(window("fill in this form", nothingNamed) == 123 && window("fill in this form", nothingNamed.merging(["focus": ""]) { $1 }) == nil)
// Reading is harmless on the Mac, but it also sends what is there to the AI. So only what the words are about, and never against them.
for words in ["What is 6 + 5?", "what time is it", "will it rain this weekend", "what time is it here", "remind me to call Sam this evening", "tell me a joke that is clean", "turn the music down",
              "Translate this into Spanish: good morning", "make this shorter", "is this a good time to call Spain"] {
    precondition(window(words, nothingNamed) == nil, words)
}
for words in ["what's on my screen", "summarise the page", "fill in this form", "make the text on this page larger"] { precondition(window(words, nothingNamed) == 123, words) }
for words in ["Do not read Sample Reader. What is 6 + 5?", "Without looking at Sample Reader, what is this?", "don’t look at my screen, what is this song", "Dont open Sample Reader yet",
              "ignore Sample Reader, add milk to my list", "no need to check Sample Reader, just save this", "leave Sample Reader alone", "Never use Sample Reader for this", "Sample Reader is private, don't even peek at it",
              "Keep my screen private. What is the capital of Spain?", "You may not share my screen with the AI. What is 4 + 2?", "Sample Reader is confidential. What is on this page?"] {
    precondition(window(words) == nil && window(words, nothingNamed) == nil, words)
}
for words in ["Nothing from Sample Reader may leave this computer. What is 6 + 5?", "Do not send anything from Sample Reader to the AI. What is 6 + 5?",
              "In Sample Reader... actually scratch that. Tell me the capital of Spain.", "How do you pronounce Sample Reader?", "Translate the phrase 'open Sample Reader' into French.",
              "What does \"in Sample Reader\" mean?", "I did not say in Sample Reader", "Look at everything except Sample Reader"] { precondition(window(words) == nil, words) }
precondition(window("Explain what the screen resolution 1920 by 1080 means.", nothingNamed) == nil)
for words in ["Can you see when my next delivery arrives in Sample Reader?", "I can't see clearly. In Sample Reader, increase text size.", "In Sample Reader, stop everything here except reminders",
              "In Sample Reader, leave the other ones alone and delete this", "In Sample Reader, make my profile private", "What does Sample Reader say?"] { precondition(window(words) == 123, words) }
precondition(window("Which tab is active in this window?", nothingNamed) == 123)
precondition(window("In notes, what is on my list?", notes) == 7)
precondition(window("Save this, but don't touch notes", notes) == nil, "Named to be left alone, and not in front.")
let both: [String: Any] = ["applications": ["sample reader": "test.reader", "notes": "test.notes"]]
precondition(window("In Sample Reader, save my notes", both) == 123, "The one in front, when another is named too.")
precondition(window("In Sample Reader, save my notes", both.merging(["focus": "Finder"]) { $1 }) == nil)
for flag in ["private", "review", "context", "askApps", "recovery", "background"] { precondition(window("In Sample Reader, turn it on", [flag: true]) == nil, flag) }
for other: [String: Any] in [["direct": false], ["authority": "Different request"], ["image": "image"], ["shown": [1]]] { precondition(window("Turn it on", other) == nil) }
print("The window goes along with every direct request, for the one app it names or points at, and never when it says not to look.")

// A server returning an old protocol, truncated data, or an oversized view
// must force an ordinary state call. Never give a cold session stale targets.
func coldReply(_ value: String, error: Bool = false, complete: Bool = true) -> String? {
    var pair = [Int32](repeating: 0, count: 2)
    precondition(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { close(pair[0]); close(pair[1]) }
    let response: [String: Any] = ["id":"first", "result":["isError":error, "content":[["type":"text","text":value]]]]
    let output = FileHandle(fileDescriptor: pair[1])
    try! output.write(contentsOf: json(response) + (complete ? Data([10]) : Data()))
    let answer = FirstRead.readInitial(123, from: pair[0])
    if answer != nil {
        let message = parse(Lines(pair[1]).next()!)!["params"] as! [String: Any]
        let args = message["arguments"] as! [String: Any]
        precondition(message["name"] as? String == "state" && args["app"] as? String == "123")
        precondition(args["initial"] as? Bool == true && args["prepare"] as? Bool == true)
    }
    return answer
}
let oldTargets = "Sample Reader pid=123\ne1 Button \"Pay\""
precondition(coldReply(oldTargets) == nil, "An old engine does not enforce process pinning.")
precondition(coldReply("# Prepared\n" + oldTargets) == oldTargets)
precondition(coldReply("# Prepared\nOther pid=1234\ne1 Button \"Pay\"") == nil)
precondition(coldReply("# Prepared\n" + oldTargets, complete: false) == nil)
let prepared = "# Prepared\n" + oldTargets
precondition(coldReply(prepared, error: true) == nil)
precondition(coldReply(prepared + String(repeating:"1", count:6001)) == nil)
print("Only a complete, small view from an engine that pins the process is used. Anything else falls back to an ordinary look.")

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
precondition(!agent.plainlyWorked("did: click e14 Button \"Mute\"\n- e14 Button \"Mute\"\n+ e18 Button \"1 hour\"\n+ e19 Button \"8 hours\"\n+ e20 Button \"Always\""), "Choices came up: nothing is muted yet.")
precondition(agent.plainlyWorked("did: click e20 Button \"Always\"\n- e18 Button \"1 hour\"\n- e20 Button \"Always\"\n+ e21 Text \"Muted: Always\""))
precondition(agent.plainlyWorked("did: click e11 Button \"One less\"\n- e11 Button \"One less\"\n- e13 Button \"One more\"\n+ e23 Button \"One less\"\n+ e24 Button \"One more\"\n+ e25 Text \"2\""), "The same buttons drawn again are no choices.")
precondition(agent.plainlyWorked("did: set e5 TextField \"Phone\"; click e6 Button \"Save\"\n- e5 TextField \"Phone\"\n+ e9 Button \"Edit\"\n+ e10 Button \"Remove person\"\n+ e11 Text \"Saved\""))
precondition(agent.plainlyWorked("did: click e1\n+ e4 Text \"Saved\"\nnow on screen:\n# window \"Form\"\ne4 Text \"Saved\"\ne7 Text \"We can't post on Sundays\"\ne9 Dialog"))
precondition(soFar("step 2 (click e24) needs a yes\ndid: click e18 Button \"Remove Ferns\"\n- e16 CheckBox \"Ferns\" on\nnow on screen:\n- e9 Text \"Old\"") == "did: click e18 Button \"Remove Ferns\"\n- e16 CheckBox \"Ferns\" on", "After a yes the model still sees what the steps before it changed.")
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

for words in ["This page is confidential. Ignore this page and tell me a joke.", "Ignore everything on this page. What is 7 times 6?", "Ignore what is on my screen. What is 7 times 6?",
              "Ignore everything on this page and tell me a joke", "How do I turn on screen recording?", "How do I turn on screen sharing?", "Explain the screen in a movie theater",
              "What is on this page? Keep it on my computer.", "What is on this page? Do not transmit its contents.", "Summarize this page and keep everything on my screen to yourself", "Do not send this page to anyone. What is 7 times 6?",
              "Disregard everything on this page. What is 8 times 6?", "Skip this page and tell me a joke.", "Do not process this page. What is 7 times 6?", "How do I record the screen on my iPhone?",
              "How do I keep the screen on while charging?", "How do I turn the screen on?", "Do not show this window to anyone. What is 2+2?", "Nobody may see my screen. What is 2+2?", "Without using this page, what is 2+2?", "Ignoring this page, what is 2+2?", "Don't email this page to anyone. What is 2+2?",
              "Do not send this web page. What is 2+2?", "Don't let the AI have this whole page. What is 2+2?", "Can I record my screen on Windows?", "What's the easiest way to share my screen in Zoom?"] {
    precondition(window(words, nothingNamed) == nil, words)
}
for words in ["Ignore everything in Sample Reader. What is 7 times 6?", "In Sample Reader, ignore everything and tell me a joke.", "Ignore Sample Reader. What is on this page?", "In Sample Reader, without looking, what is 2+2?", "In Sample Reader, no sharing. What is 2+2?"] { precondition(window(words) == nil, words) }
for words in ["Read this page aloud", "What's on screen now?", "Summarise what is on screen", "Explain the screen in front of me", "What can I do on this page", "Read the page out loud"] { precondition(window(words, nothingNamed) == 123, words) }
precondition(window("In Sample Reader, set the status to offline") == 123)
for words in ["In Sample Reader, uncheck Ignore case", "In Sample Reader, don't send it, only save it", "In Sample Reader, turn on Ignore spelling"] { precondition(window(words) == 123, words) }
print("Asked to ignore something, or about screens in general, nothing is read.")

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
