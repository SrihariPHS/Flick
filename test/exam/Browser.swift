// A plain browser window for the exam. The page itself tells the exam's server what really happened to it.
// EXAM_UNSEEN=1 keeps the window past the edge of the screen, so nobody's work is disturbed.
import AppKit
import WebKit

final class App: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKUIDelegate {
    var awake: NSObjectProtocol?
    var window: NSWindow!, web: WKWebView!, address: NSTextField!
    let unseen = ProcessInfo.processInfo.environment["EXAM_UNSEEN"] == "1"
    func applicationDidFinishLaunching(_ n: Notification) {
        let name = ProcessInfo.processInfo.processName
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 720), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        web = WKWebView(frame: .zero); web.navigationDelegate = self; web.uiDelegate = self
        address = NSTextField(string: ""); address.isEditable = false; address.setAccessibilityLabel("Address")
        func button(_ t: String, _ a: Selector) -> NSButton { let b = NSButton(title: t, target: web, action: a); b.setAccessibilityLabel(t); return b }
        let bar = NSStackView(views: [button("Back", #selector(WKWebView.goBack(_:))), button("Forward", #selector(WKWebView.goForward(_:))), button("Reload page", #selector(WKWebView.reload(_:))), address])
        let all = NSStackView(views: [bar, web]); all.orientation = .vertical; all.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 0, right: 8)
        for v in [bar, web!] { v.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        window.contentView = all; window.title = name; window.isReleasedWhenClosed = false
        let menu = NSMenu(), app = NSMenuItem(), edit = NSMenuItem(), view = NSMenuItem()
        app.submenu = NSMenu(); app.submenu!.addItem(withTitle: "Quit " + name, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.submenu = NSMenu(title: "Edit")
        for (t, a, k) in [("Undo", "undo:", "z"), ("Cut", "cut:", "x"), ("Copy", "copy:", "c"), ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")] { edit.submenu!.addItem(withTitle: t, action: Selector(a), keyEquivalent: k) }
        view.submenu = NSMenu(title: "View"); view.submenu!.addItem(withTitle: "Reload Page", action: #selector(WKWebView.reload(_:)), keyEquivalent: "r").target = web
        for i in [app, edit, view] { menu.addItem(i) }
        NSApp.mainMenu = menu
        window.center(); if unseen { window.setFrameOrigin(NSPoint(x: -10000, y: 200)); window.orderFrontRegardless() } else { window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true) }
        // What the page holds, straight from the page, several times a second. A hidden window may put off its own reports.
        if let out = ProcessInfo.processInfo.environment["EXAM_STATE"] {
            awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "exam")
            Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                guard let web = self?.web, let w = web.window, let top = NSScreen.screens.first?.frame.maxY else { return }
                let r = w.convertToScreen(web.convert(web.bounds, to: nil))
                web.evaluateJavaScript("JSON.stringify({S,LOG,at:Date.now()/1000,web:[\(r.minX),\(top - r.maxY),\(r.width),\(r.height)]})") { v, _ in if let t = v as? String { try? t.write(toFile: out, atomically: true, encoding: .utf8) } }
            }
        }
        web.load(URLRequest(url: URL(string: CommandLine.arguments[1])!))
    }
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { window.title = w.title?.isEmpty == false ? w.title! : "Page"; address.stringValue = w.url?.path ?? "" }
    func webView(_ w: WKWebView, runJavaScriptConfirmPanelWithMessage m: String, initiatedByFrame f: WKFrameInfo, completionHandler done: @escaping (Bool) -> Void) {
        let a = NSAlert(); a.messageText = m; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel"); a.beginSheetModal(for: window) { done($0 == .alertFirstButtonReturn) }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}
let app = NSApplication.shared, delegate = App()
app.delegate = delegate; app.setActivationPolicy(.regular); app.run()
