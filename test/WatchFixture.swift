import AppKit
/// A small app to be watched. Prints where its controls are, then waits to be closed.
final class Row:NSObject {
    @objc func press(_ s:Any?){}
    @objc func size(_ s:Any?){if let i=s as? NSMenuItem {now.stringValue="Text size is "+i.title}}
}
let now=NSTextField(labelWithString:"Text size is Medium")
let app=NSApplication.shared;app.setActivationPolicy(.regular)
let row=Row(),bar=NSMenu(),first=NSMenuItem(),file=NSMenuItem(title:"File",action:nil,keyEquivalent:"")
first.submenu=NSMenu(title:"App");file.submenu=NSMenu(title:"File")
for t in ["Export as PDF…","Print…"] {let i=NSMenuItem(title:t,action:#selector(Row.press),keyEquivalent:"");i.target=row;file.submenu!.addItem(i)}
bar.addItem(first);bar.addItem(file);app.mainMenu=bar
let w=NSWindow(contentRect:CGRect(x:0,y:0,width:360,height:220),styleMask:[.titled],backing:.buffered,defer:false);w.title="Watch Fixture";w.level = .floating
let add=NSButton(title:"Add invoice",target:row,action:#selector(Row.press));add.frame=CGRect(x:20,y:160,width:140,height:32)
let name=NSTextField(frame:CGRect(x:20,y:110,width:240,height:26));name.setAccessibilityLabel("Invoice name")
let pass=NSSecureTextField(frame:CGRect(x:20,y:60,width:240,height:26));pass.setAccessibilityLabel("Account")
for v in [add,name,pass] as [NSView] {w.contentView!.addSubview(v)}
// A button that opens a menu of its own, as toolbars have.
let more=NSPopUpButton(frame:CGRect(x:180,y:160,width:150,height:32),pullsDown:true);more.addItem(withTitle:"Text size")
for t in ["Large","Medium","Small"] {let i=NSMenuItem(title:t,action:#selector(Row.size),keyEquivalent:"");i.target=row;more.menu!.addItem(i)}
now.frame=CGRect(x:20,y:20,width:240,height:20);w.contentView!.addSubview(more);w.contentView!.addSubview(now)
// Off the middle, where macOS puts its own questions.
if let v=NSScreen.main?.visibleFrame {w.setFrameOrigin(CGPoint(x:v.maxX-620,y:v.minY+70))}
w.makeKeyAndOrderFront(nil);app.activate(ignoringOtherApps:true)
DispatchQueue.main.asyncAfter(deadline:.now()+0.8){
    let top=NSScreen.screens[0].frame.maxY
    print("at",[add,name,pass].map{v in let r=w.convertToScreen(v.convert(v.bounds,to:nil));return "\(r.midX) \(top-r.midY)"}.joined(separator:" "));fflush(stdout)
}
app.run()
