import AppKit
// Stands in for the app you're working in. It writes down every key and click that reaches it,
// so the pill test can prove where the keyboard went without typing into anything real.
final class Sink:NSTextView {
    override func mouseDown(with event:NSEvent){clicks+=1;save();super.mouseDown(with:event)}
}
var clicks=0
var view:Sink!
func save(){try? "\(clicks)\n\(view.string)".write(toFile:CommandLine.arguments[1],atomically:true,encoding:.utf8)}
let app=NSApplication.shared
app.setActivationPolicy(.regular)
let area=NSScreen.main!.visibleFrame
let window=NSWindow(contentRect:NSRect(x:area.minX+40,y:area.minY+60,width:area.width-80,height:area.height-140),styleMask:[.titled],backing:.buffered,defer:false)
window.title="Pill test · stand-in app"
view=Sink(frame:window.contentView!.bounds);view.autoresizingMask=[.width,.height];view.font = .systemFont(ofSize:15)
view.backgroundColor=CommandLine.arguments.contains("dark") ? .black:.white
window.contentView!.addSubview(view)
NotificationCenter.default.addObserver(forName:NSText.didChangeNotification,object:view,queue:.main){_ in save()}
window.makeKeyAndOrderFront(nil);window.makeFirstResponder(view);app.activate(ignoringOtherApps:true);window.orderFrontRegardless();save()
Timer.scheduledTimer(withTimeInterval:240,repeats:false){_ in exit(0)}
app.run()
