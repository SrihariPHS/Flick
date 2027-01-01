import AppKit
import ApplicationServices

/// WebKit shows a select's native menu beside its web view, outside the page.
/// Only follow the button's own ancestors. Other windows can have menus too.
struct WebPopup {
    private let button: AXUIElement, page: AXUIElement, groups: [AXUIElement]
    private let area: CGRect, identifier: String?

    init?(_ button: AXUIElement) {
        guard roleOf(button) == "PopUpButton", let area = frame(button), !area.isEmpty else { return nil }
        var node = attrElement(button, kAXParentAttribute), page: AXUIElement?, groups: [AXUIElement] = []
        for _ in 0..<60 {
            guard let n = node else { break }
            let role = roleOf(n)
            if role == "Window" || role == "Application" { break }
            if page != nil && role == "Group" { groups.append(n) }
            if role == "WebArea" && page == nil { page = n }
            node = attrElement(n, kAXParentAttribute)
        }
        guard let page, !groups.isEmpty else { return nil }
        self.button = button; self.groups = groups; self.page = page
        self.area = area; identifier = attrString(button, "AXDOMIdentifier")
    }

    var menus: [AXUIElement] {
        groups.flatMap { attrList($0, kAXChildrenAttribute) }.filter {
            roleOf($0) == "Menu" && frame($0)?.intersects(area) == true
        }
    }

    /// Some change handlers redraw the field. A replacement must have the same
    /// DOM id on the same page at the same position. Never press it again.
    func shows(_ value: String, hit: (CGPoint) -> AXUIElement?) -> Bool {
        if roleOf(button) == "PopUpButton" { return text(attr(button, kAXValueAttribute)) == value }
        guard let identifier, !identifier.isEmpty,
              let other = hit(CGPoint(x: area.midX, y: area.midY)),
              let field = WebPopup(other), same(field.page, page), identifier == field.identifier else { return false }
        return text(attr(other, kAXValueAttribute)) == value
    }
}
