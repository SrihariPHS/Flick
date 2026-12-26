import AppKit
/// What is kept of a demonstration, and what never is. No screen needed.
@main struct WatchTest {
    nonisolated(unsafe) static var failures=0
    static func check(_ ok:Bool,_ name:String,_ detail:String=""){print(ok ? "  ok  ":"FAIL  ",name,ok ? "":detail);if !ok {failures+=1}}
    typealias T=Watch.Thing
    /// Waits as an app does. What Flick hears of other apps only arrives while events are being taken.
    static func wait(_ s:Double){let end=Date()+s;while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:end,inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}}
    /// A real app of its own, real clicks and keys. Nothing is pressed unless that app is what lies under the pointer.
    static func real(_ fixture:String){
        print("Watching a real app");_=NSApplication.shared;NSApp.setActivationPolicy(.accessory);NSApp.finishLaunching()
        guard AXIsProcessTrusted() else{print("SKIP  no Accessibility here");return}
        let p=Process(),o=Pipe();p.executableURL=URL(fileURLWithPath:fixture);p.standardOutput=o;try! p.run();defer{p.terminate()}
        let n=String(decoding:o.fileHandleForReading.availableData,as:UTF8.self).split(whereSeparator:\.isWhitespace).compactMap{Double($0)}
        guard n.count==6 else{check(false,"the fixture opened");return}
        let agent=Agent(),old=CGEvent(source:nil)?.location ?? .zero
        func mine(_ at:CGPoint)->Bool {
            var e:AXUIElement?,pid:pid_t=0;guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(),Float(at.x),Float(at.y),&e) == .success,let e else{return false}
            AXUIElementGetPid(e,&pid);return pid==p.processIdentifier
        }
        func click(_ at:CGPoint)->Bool {
            guard mine(at) else{check(false,"nothing else is in the way","another app is at \(at), so nothing was clicked");return false}
            for k in [CGEventType.mouseMoved,.leftMouseDown,.leftMouseUp] {CGEvent(mouseEventSource:nil,mouseType:k,mouseCursorPosition:at,mouseButton:.left)?.post(tap:.cghidEventTap);wait(0.04)}
            wait(0.35);return true
        }
        func type(_ s:String)->Bool {
            for c in s.utf16 {
                guard NSWorkspace.shared.frontmostApplication?.processIdentifier==p.processIdentifier else{check(false,"the fixture kept the keyboard");return false}
                for down in [true,false] {let e=CGEvent(keyboardEventSource:nil,virtualKey:c==13 ? 36:0,keyDown:down);if c != 13 {var u=c;e?.keyboardSetUnicodeString(stringLength:1,unicodeString:&u)};e?.post(tap:.cghidEventTap)}
                wait(0.03)
            };wait(0.5);return true
        }
        check(Watch.shared.start(for:agent)==nil,"it starts");wait(0.2)
        defer{Watch.shared.clear();CGWarpMouseCursorPosition(old)}
        guard click(CGPoint(x:n[0],y:n[1])),click(CGPoint(x:n[2],y:n[3])),type("Plumber May"),click(CGPoint(x:n[4],y:n[5])),type("hunter2") else{return}
        // The menu, by its real place in the menu bar.
        let app=AXUIElementCreateApplication(p.processIdentifier);var v:CFTypeRef?
        func kids(_ e:AXUIElement)->[AXUIElement] {var v:CFTypeRef?;AXUIElementCopyAttributeValue(e,kAXChildrenAttribute as CFString,&v);return v as? [AXUIElement] ?? []}
        func middle(_ e:AXUIElement)->CGPoint {var a:CFTypeRef?,b:CFTypeRef?,p=CGPoint.zero,s=CGSize.zero;AXUIElementCopyAttributeValue(e,kAXPositionAttribute as CFString,&a);AXUIElementCopyAttributeValue(e,kAXSizeAttribute as CFString,&b)
            if let a,let b {AXValueGetValue(a as! AXValue,.cgPoint,&p);AXValueGetValue(b as! AXValue,.cgSize,&s)};return CGPoint(x:p.x+s.width/2,y:p.y+s.height/2)}
        if AXUIElementCopyAttributeValue(app,kAXMenuBarAttribute as CFString,&v) == .success,let v,let file=kids(v as! AXUIElement).last,click(middle(file)),let item=kids(file).first.map(kids)?.first {_=click(middle(item))}
        wait(0.3);check(Watch.shared.on && !Watch.shared.steps.isEmpty,"the card counts the steps")
        let rows=Watch.shared.take(for:agent),name=p.executableURL!.lastPathComponent
        check(rows==[["act":"click","app":name,"on":"Add invoice","role":"AXButton"],["act":"type","app":name,"on":"Invoice name","role":"AXTextField","value":"Plumber May"],["act":"secret","app":name],["act":"menu","app":name,"on":"File > Export as PDF…"]],"what was done, in order, and nothing of the password","\(rows)")
        check(!Watch.shared.on && Watch.shared.steps.isEmpty,"and then it stops and forgets")
    }
    static func main(){
        var r=Rests()
        func stay(_ x:Double,_ y:Double,_ from:Double,_ to:Double){var t=from;while t<to {r.see(CGPoint(x:x+(t*37).truncatingRemainder(dividingBy:3),y:y),at:t);t+=0.05}}
        stay(100,100,0,0.6);for i in 0..<8 {r.see(CGPoint(x:100+Double(i)*60,y:100),at:0.6+Double(i)*0.05)};stay(600,300,1.1,1.6);stay(605,304,1.6,2);stay(300,500,2.1,2.6)
        check(r.stops.count==3 && r.stops[1].x>=600,"each place the pointer rested counts once, and passing over nothing","\(r.stops)")
        for n in 0..<20 {stay(Double(n)*50,700,3+Double(n),3.5+Double(n))};check(r.stops.count==Rests.most,"and there is a limit")
        for w in ["no, I meant here","oops not that one","that was a mistake","wrong button","ignore that"] {check(Watch.corrects(w),"“\(w)” takes the last step back")}
        for w in ["now I click here","this is the meanest invoice","I’m not sure about this","no need to log in again"] {check(!Watch.corrects(w),"“\(w)” does not")}
        var c=Watch.Log();for n in ["A","B"] {c.add(Watch.Step(act:.click,app:"X",on:n,role:"AXButton"))};c.correct();c.add(Watch.Step(act:.say,value:"no, I meant here",at:"“C”"));check(c.steps.map(\.on)==["A",""] && c.steps[1].row["at"]=="“C”","what they meant takes its place","\(c.steps)")
        c.drop(c.steps[0],at:1);check(c.steps.count==2,"a stale tap on the list removes nothing");c.drop(c.steps[0],at:0);check(c.steps.count==1,"and a real one removes that step")
        check(Lookout.plain("  Export\n COMPLETE’s ")=="export complete's","words on screen are compared as they are read")
        var l=Watch.Log()
        func click(_ t:T){if let s=Watch.Log.step(clicked:t) {l.add(s)}}
        func type(_ t:T,_ now:String...){l.typing(t);for n in now {l.holds(n)};if let s=l.typedStep() {l.add(s)}}
        let to=T(app:"Mail",role:"AXTextField",label:"To",value:"")
        click(T(app:"Mail",role:"AXButton",label:"New Message"));click(to);type(to,"pr","priya@example.com")
        check(l.steps.map(\.act)==[.click,.type] && l.steps[1].value=="priya@example.com","clicking into a field is part of filling it in","\(l.steps)")
        click(T(app:"Mail",role:"AXMenuBarItem",label:"File"));click(T(app:"Mail",role:"AXMenuItem",label:"Export",path:["File","Export"]));click(T(app:"Mail",role:"AXMenuItem",label:"PDF…",path:["File","Export","PDF…"]))
        check(l.steps.count==3 && l.steps[2].act == .menu && l.steps[2].on=="File > Export > PDF…","a menu is one step","\(l.steps)")

        l=Watch.Log()
        let pass=T(app:"Safari",role:"AXTextField",label:"Email password",secure:true);click(pass);type(pass,"hunter2")
        for t in [T(app:"Bank",role:"AXTextField",label:"Card number",value:""),T(app:"1Password",bundle:"com.1password.1password",role:"AXTextField",label:"Title",value:""),T(app:"Bank",role:"AXTextField",label:"Security code",value:"")] {type(t,"4111111111111111")}
        check(l.steps.allSatisfy{$0.act == .secret && $0.value.isEmpty && $0.on.isEmpty} && !"\(l.steps)".contains("hunter2") && !"\(l.steps)".contains("4111"),"passwords, cards and password managers leave nothing","\(l.steps)")
        check(l.steps[0].row==["act":"secret","app":"Safari"],"and only say that there was something","\(l.steps[0].row)")

        l=Watch.Log()
        let chat=T(app:"Chat",role:"AXTextArea",label:"Message",value:"");type(chat,"On my way","")
        check(l.steps.first?.value=="On my way","what was sent is kept after the box empties","\(l.steps)")
        let long=String(repeating:"Private diary. ",count:40);type(T(app:"Notes",role:"AXTextArea",label:"",value:long),long+"Buy milk")
        check(l.steps.last?.value=="Buy milk","only what was added to a long page","\(l.steps.last!)")
        let same=l.steps.count;type(T(app:"Notes",role:"AXTextField",label:"Title",value:"Plan"),"Plan")
        check(l.steps.count==same,"arrow keys in a field are not typing")
        for i in 0..<100 {click(T(app:"A",role:"AXButton",label:"\(i)"))};check(l.steps.count==Watch.most,"it stops at \(Watch.most)")

        func key(_ c:UInt16,_ f:NSEvent.ModifierFlags,_ s:String)->String {Watch.key(c,f,s)}
        check(key(0,[],"a")=="" && key(0,.shift,"A")=="" && key(0,.option,"å")=="","letters have no name")
        check(key(1,.command,"s")=="cmd+s" && key(1,[.command,.shift],"S")=="cmd+shift+s" && key(36,[],"\r")=="return" && key(36,.command,"\r")=="cmd+return","shortcuts and Return do")

        for s in ["ok I'm done","that's it","do that every friday at 5","every Monday morning","whenever I get one of these","learn that","remember how I did that","stop"] {check(Watch.ends(s),"ends it: "+s)}
        for s in ["so first I open the invoice","this one is always the biggest number","then I click export"] {check(!Watch.ends(s),"explains it: "+s)}
        for s in ["stop","never mind","forget it","ok cancel that","Stop watching."] {check(Watch.dropped(s),"forgets it: "+s)}
        for s in ["stop at the third one every friday","done","do that every friday"] {check(!Watch.dropped(s),"keeps it: "+s)}
        if CommandLine.arguments.count>1 {real(CommandLine.arguments[1])}
        print(failures==0 ? "Watch passed":"\(failures) failed");exit(failures==0 ? 0:1)
    }
}
