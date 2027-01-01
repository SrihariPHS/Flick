import Foundation

@main enum LabButtonTest {
    static func main() {
        func page(_ focused: Bool, _ name: String = "Details", role: String = "Button", suffix: String = "") -> Snapshot {
            let snap = Snapshot()
            let text = "\(role) \"\(name)\"" + (focused ? " *focused" : "") + suffix
            snap.entries = [Entry(id: "e8", text: text, role: role, label: name, focused: focused)]
            return snap
        }
        func clickDiff(_ a: Snapshot, _ b: Snapshot) -> String { diff(a, b, afterClick: true) }
        let before = page(false), focused = page(true)
        precondition(diff(before, focused).contains("*focused"), "keyboard navigation needs focus")
        precondition(clickDiff(before, focused).isEmpty)
        precondition(clickDiff(focused, before).isEmpty)
        precondition(clickDiff(before, page(true, "Collapse")).contains("Collapse"))
        precondition(clickDiff(before, page(true, suffix: " (disabled)")).contains("disabled"))
        precondition(clickDiff(before, page(true, suffix: " *selected")).contains("*selected"))
        precondition(clickDiff(page(false, role: "TextField"), page(true, role: "TextField")).contains("*focused"))
        precondition(clickDiff(page(false, "My *focused"), page(true, "My ")).contains("*focused"))
        precondition(clickDiff(before, Snapshot()).hasPrefix("- "))
        precondition(clickDiff(Snapshot(), focused).hasPrefix("+ "))
        print("10 checks passed. Button focus alone cannot confirm a click.")
    }
}
