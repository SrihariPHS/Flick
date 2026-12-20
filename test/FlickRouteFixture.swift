import AppKit
let app=NSApplication.shared
app.setActivationPolicy(.accessory)
let testWindow=NSWindow(contentRect:NSRect(x:-4200,y:-4100,width:340,height:160),styleMask:[.titled],backing:.buffered,defer:false)
class Handler:NSObject {
 var labels=["Settings","Appearance","Advanced"]
 @objc func go(_ sender:NSButton) {
    guard sender.title==labels.first else {exit(7)}
    testWindow.title=labels.removeFirst()
    sender.title=labels.first ?? "Done"
    print(testWindow.title);fflush(stdout)
 }
}
let summary=NSTextField(labelWithString:"Selected: Red, Large")
class Preview:NSObject {
 @objc func choose(_ sender:NSButton) {
    if sender.title=="Blue" {summary.stringValue="Selected: Blue, Large"}
    else if summary.stringValue != "Selected: Blue, Large" {exit(9)}
    print(sender.title);fflush(stdout)
 }
}
let preview=Preview()
let handler=Handler()
let button=NSButton(title:"Settings",target:handler,action:#selector(Handler.go(_:)))
button.frame=NSRect(x:50,y:50,width:200,height:40)
testWindow.title="Flick navigation fixture";testWindow.contentView!.addSubview(button);if CommandLine.arguments.contains("--preview") {
    button.removeFromSuperview()
    for (index,title) in ["Blue","Preview"].enumerated() {
        let choice=NSButton(title:title,target:preview,action:#selector(Preview.choose(_:)))
        choice.frame=NSRect(x:20+150*index,y:40,width:130,height:36)
        testWindow.contentView!.addSubview(choice)
    }
    summary.frame=NSRect(x:20,y:100,width:290,height:24)
    testWindow.contentView!.addSubview(summary)
}
testWindow.orderBack(nil)
Timer.scheduledTimer(withTimeInterval:35,repeats:false){_ in exit(0)}
app.run()
