
#sourceLocation(file: "LabCheckboxTest.swift", line: 3)
// Compiled alongside Act in lab-checkbox-test.sh. Supply only the snapshots, never a live AX read.
extension Act {
    private func read(_ options: ReadOptions = ReadOptions()) -> Snapshot { mem.latest! }

    func checkFinalSettings() {
        // References to the test and its runner are identity tokens only. No AX attributes are read.
        let a = AXUIElementCreateApplication(getpid()), b = AXUIElementCreateApplication(getppid())
        let steps: [Step] = [.set(.name("e1"), true), .set(.name("e2"), false)]
        let view = Snapshot()
        let first = Entry(id: "e1", text: "CheckBox on", role: "CheckBox", target: .element(a), value: "1")
        let last = Entry(id: "e2", text: "CheckBox off", role: "CheckBox", target: .element(b), value: "0")
        requested = [ElementKey(a): Setting(role: "CheckBox", value: "1", near: nil), ElementKey(b): Setting(role: "CheckBox", value: "0", near: nil)]
        view.entries = [first, last]
        precondition(confirmsSettings(steps, in: view))
        view.entries[0].value = "0"
        precondition(!confirmsSettings(steps, in: view))
        view.entries[0].value = "2"
        precondition(!confirmsSettings(steps, in: view))
        view.entries = [first]
        precondition(!confirmsSettings(steps, in: view))
        view.entries = [first, last]
        view.entries[0].target = .element(b)
        precondition(!confirmsSettings(steps, in: view))
        view.entries = [first, last]
        view.unanswered = true
        precondition(!confirmsSettings(steps, in: view))
        precondition(confirmsSettings(steps + [.key("cmd+s", times: 1)], in: nil))
        let field: [Step] = [.set(.name("e1"), "x")]
        func holds(_ sent: String, _ shown: String, role: String = "TextField") -> Bool {
            requested = [ElementKey(a): Setting(role: "TextField", value: sent, near: nil)]
            view.unanswered = false
            view.entries = [Entry(id: "e1", text: "", role: role, target: .element(a), value: shown)]
            return confirmsSettings(field, in: view)
        }
        let same = [("new", "new"), ("", ""), ("new ", "new"), ("1000", "1,000"), ("1000", "€1 000"), ("••••", "••••"), ("a\nb", "a\nb")]
        for (sent, shown) in same { precondition(took(shown, sent) && holds(sent, shown), "\(sent) then \(shown)") }
        let changed = [("new", "old"), ("new", ""), ("", "old"), ("new", "newest"), ("1", "10"), ("1.5", "15"), ("1,5", "15"), ("12,50", "1250"), ("1 2", "12"), ("-5", "5"), ("bob", "Bob"), ("a b", "ab"), ("••••", "•••"), ("v1,2", "v12")]
        for (sent, shown) in changed { precondition(!took(shown, sent) && !holds(sent, shown), "\(sent) then \(shown)") }
        precondition(!holds("new", "new", role: "PopUpButton"))
        print("\(8 + same.count + changed.count) checks passed for final setting evidence.")
    }

    func check(_ step: Step, entries: [Entry]) throws {
        guard case let .expect(ref, value?, gone, timeout) = step else { fatalError("expected a value assertion") }
        let snap = Snapshot()
        snap.entries = entries
        mem.latest = snap
        try expect(ref, value, gone: gone, timeout: timeout)
    }
}

@main
enum LabCheckboxTest {
    static func main() throws {
        let act = Act(.current)
        var count = 0, failures = 0
        func entry(_ value: String, role: String = "CheckBox", id: String = "e20", label: String = "Alerts") -> Entry {
            Entry(id: id, text: "\(role) \"\(label)\"", role: role, label: label, target: .point(.zero), value: value)
        }
        func check(_ entries: [Entry], _ wanted: Any, _ passes: Bool, name: String = "e20", line: Int = #line) throws {
            let request = json(["expect": name, "value": wanted, "timeout": 0])
            let step = try Step(JSONSerialization.jsonObject(with: Data(request.utf8)) as! [String: Any])
            count += 1
            do {
                try act.check(step, entries: entries)
                if passes { return }
                print("FAIL line \(line) unexpectedly passed \(request) for \(entries.map(\.value))")
            } catch let error as CUError {
                if !passes { return }
                print("FAIL line \(line) \(request) — \(error)")
            }
            failures += 1
        }

        try check([entry("1")], "on", true)
        try check([entry("0")], "OFF", true, name: "Alerts")
        try check([entry("1", role: "Switch")], "true", true)
        try check([entry("0", role: "Toggle")], "False", true)
        try check([entry("1", role: "RadioButton")], "on", true)
        try check([entry("1")], true, true)
        try check([entry("0")], false, true)
        try check([entry("1")], 1, true)
        try check([entry("0")], "0", true)
        try check([entry("2")], 2, true)
        try check([entry("0")], "on", false)
        try check([entry("1")], "off", false)
        for raw in ["2", "-1", "", "mixed", "unknown", "0.0000001", "0.9999999"] {
            try check([entry(raw)], true, false)
            try check([entry(raw)], false, false)
            try check([entry(raw)], "off", false)
            try check([entry(raw)], "on", false)
        }
        try check([entry("", role: "RadioButton", label: "On")], "on", false)
        var missing = entry("1")
        missing.target = nil
        try check([missing], "on", false)
        try check([entry("1")], "on", false, name: "e15")
        try check([entry("1", label: "e15")], true, false, name: "e15")
        try check([entry("1", label: "old e15")], "on", false, name: "e15")
        try check([entry("0"), entry("1", id: "e21")], "on", false)
        try check([entry("0"), entry("1", id: "e21")], "on", false, name: "Alerts")
        try check([entry("1"), entry("0", id: "e21")], "on", true)
        try check([entry("1", role: "TextField")], "true", false)
        try check([entry("1", role: "Slider")], "on", false)
        try check([entry("0", role: "PopUpButton")], "off", false)
        try check([entry("On", role: "TextField")], "on", true)
        try check([entry("0.0000001", role: "Slider")], 0, true)
        try check([entry("", role: "Button", label: "On")], "on", true)
        try check([entry("", role: "TextField", label: "On")], "on", false)
        print("\(count - failures)/\(count) value assertions passed")
        if failures > 0 { exit(1) }
        act.checkFinalSettings()
    }
}
