import SwiftUI
import AppKit
import Vision

/// Drives the real pill with real mouse and keyboard events, over a stand-in app.
@main struct PillTest {
    static let out=ProcessInfo.processInfo.environment["PILL_SHOTS"] ?? NSTemporaryDirectory()
    static let sinkFile=NSTemporaryDirectory()+"pill-sink.txt"
    nonisolated(unsafe) static var failures=[String]()
    @MainActor static func check(_ ok:Bool,_ name:String,_ detail:String=""){
        print(ok ? "  ok  ":"FAIL  ",name,detail);if !ok {failures.append(name)}
    }
    /// Someone else's hand on the mouse, or another agent's. The run means nothing if that happens.
    nonisolated(unsafe) static var strangers=0
    @MainActor static func watch(){
        let mask=CGEventMask(1<<CGEventType.mouseMoved.rawValue|1<<CGEventType.leftMouseDown.rawValue|1<<CGEventType.leftMouseDragged.rawValue|1<<CGEventType.keyDown.rawValue)
        guard let tap=CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.listenOnly,eventsOfInterest:mask,callback:{_,type,event,_ in
            let from=event.getIntegerValueField(.eventSourceUnixProcessID)
            if from != Int64(getpid()) {PillTest.strangers+=1;if PillTest.strangers<4 {print("  (input from process \(from), type \(type.rawValue))")}}
            return Unmanaged.passUnretained(event)
        },userInfo:nil) else{return}
        CFRunLoopAddSource(CFRunLoopGetMain(),CFMachPortCreateRunLoopSource(nil,tap,0),.commonModes)
    }
    @MainActor static func pump(_ s:Double){
        let end=Date()+s
        while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.02),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}
    }
    @MainActor static var top:CGFloat {NSScreen.screens[0].frame.maxY}
    @MainActor static func mouse(_ type:CGEventType,_ p:NSPoint,clicks:Int64=1){
        let e=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:CGPoint(x:p.x,y:top-p.y),mouseButton:.left)!
        e.setIntegerValueField(.mouseEventClickState,value:clicks);e.post(tap:.cghidEventTap)
    }
    /// A hand doesn't wait for the app. A text field holds everything up until the button is let go, so these come from the side.
    @MainActor static func hand(_ way:[(CGEventType,NSPoint,Double)]){
        let roof=top;nonisolated(unsafe) let way=way
        DispatchQueue.global(qos:.userInteractive).async{for (type,p,rest) in way {
            let e=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:CGPoint(x:p.x,y:roof-p.y),mouseButton:.left)!
            e.setIntegerValueField(.mouseEventClickState,value:1);e.post(tap:.cghidEventTap);usleep(UInt32(rest*1e6))}}
        pump(way.reduce(0){$0+$1.2}+0.02)
    }
    @MainActor static func click(_ p:NSPoint,drift:CGFloat=0){
        // macOS's own questions are the person's to answer. Never risk pressing one.
        if let c=cover(p),c.hasPrefix("UserNotificationCenter") || c.hasPrefix("universalAccessAuthWarn") || c.hasPrefix("SecurityAgent") {print("STOPPED  a macOS question lies at that spot");exit(3)}
        mouse(.mouseMoved,p);pump(0.04)
        if NSRect(x:left,y:roof-pill.card,width:Pill.width,height:pill.card).contains(p) {noteCover(p)}
        var way:[(CGEventType,NSPoint,Double)]=[(.leftMouseDown,p,0.03)]
        if drift != 0 {for i in 1...3 {way.append((.leftMouseDragged,NSPoint(x:p.x+drift*CGFloat(i)/3,y:p.y),0.012))}}
        way.append((.leftMouseUp,NSPoint(x:p.x+drift,y:p.y),0.07));hand(way)
    }
    @MainActor static func drag(_ from:NSPoint,_ by:NSPoint){
        mouse(.mouseMoved,from);pump(0.04)
        func along(_ part:CGFloat)->NSPoint{NSPoint(x:from.x+by.x*part,y:from.y+by.y*part)}
        var way:[(CGEventType,NSPoint,Double)]=[(.leftMouseDown,from,0.03)]
        for n in 1...12{way.append((.leftMouseDragged,along(CGFloat(n)/12),0.012))}
        way.append((.leftMouseUp,along(1),0.5));hand(way)
    }
    @MainActor static func key(_ code:CGKeyCode,_ flags:CGEventFlags=[]){
        for down in [true,false] {
            let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!;e.flags=flags;e.post(tap:.cghidEventTap)
        }
        pump(0.08)
    }
    /// Whose window a click at this spot would reach. A miss that lands on someone else's window isn't the pill's fault.
    @MainActor static func cover(_ p:NSPoint)->String? {
        let at=CGPoint(x:p.x,y:top-p.y),list=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        for w in list {
            // The pointer is a window too, and it is always on top.
            if w[kCGWindowOwnerName as String] as? String=="Window Server" {continue}
            guard let b=w[kCGWindowBounds as String] as? NSDictionary,let r=CGRect(dictionaryRepresentation:b),r.contains(at),(w[kCGWindowAlpha as String] as? Double ?? 1)>0 else{continue}
            if w[kCGWindowNumber as String] as? Int==pill.windowNumber {return nil}
            return "\(w[kCGWindowOwnerName as String] ?? "?") layer \(w[kCGWindowLayer as String] ?? "?") \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))"
        }
        return "nothing"
    }
    nonisolated(unsafe) static var arrived=""
    nonisolated(unsafe) static var covers=Set<String>()
    @MainActor static func noteCover(_ p:NSPoint){
        if pill.isVisible,let c=cover(p),covers.insert(c).inserted {print("  (over the pill: \(c); front app \(NSWorkspace.shared.frontmostApplication?.localizedName ?? "none"))")}
    }
    static var sink:(clicks:Int,text:String) {
        let s=(try? String(contentsOfFile:sinkFile,encoding:.utf8)) ?? "0\n",at=s.firstIndex(of:"\n") ?? s.endIndex
        return (Int(s[..<at]) ?? 0,String(s[at...].dropFirst()))
    }
    @MainActor static var pill:ActivityPanel {controller.pill}
    @MainActor static var right:CGFloat {pill.logical.maxX-Pill.margin}
    @MainActor static var left:CGFloat {right-Pill.width}
    @MainActor static var roof:CGFloat {pill.frame.maxY-Pill.margin}
    /// The nth control from the right of the first row. `wide` is the hang-up button.
    @MainActor static func control(_ n:Int,call:Bool=false)->NSPoint {
        var x=right-8
        if call {if n==0 {return NSPoint(x:x-20,y:roof-Pill.row/2)};x-=44;return NSPoint(x:x-16-CGFloat(n-1)*36,y:roof-Pill.row/2)}
        x-=16+CGFloat(n)*36;return NSPoint(x:x,y:roof-Pill.row/2)
    }
    @MainActor static var centre:NSPoint {controller.pill.dropMiddle}
    @MainActor static func shot(_ name:String){
        pump(0.5)
        let r=NSRect(x:pill.frame.minX-20,y:roof-pill.card-30,width:pill.frame.width+40,height:pill.card+54)
        let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
        p.arguments=["-x","-R\(Int(r.minX)),\(Int(top-r.maxY)),\(Int(r.width)),\(Int(r.height))",out+"/"+name+".png"]
        try? p.run();p.waitUntilExit()
        if name.hasSuffix("-attention") {
            // An off-screen redraw can see the message even when only the border
            // reached the screen. Read the actual capture after folding a long reply.
            let read=VNRecognizeTextRequest()
            try? VNImageRequestHandler(url:URL(fileURLWithPath:out+"/"+name+".png")).perform([read])
            let words=(read.results ?? []).compactMap{$0.topCandidates(1).first?.string}.joined(separator:" ").lowercased()
            check(words.contains("attention") && words.contains("rename") && words.contains("preview"),"the reason for a failure is visible",words)
        }
    }
    @MainActor static func idle(){
        let a=controller.a
        a.busy=false;a.quickRunning=false;a.conversation=false;a.paused=false;a.muted=false;a.listening=false;a.failed=false;a.accessMessage="";a.accessLines=[];a.undoable="";a.clearLine();a.accessID=nil
        a.answer="";a.question="";a.outcome="";a.replyText="";a.draft="";a.inline=false;a.hint="";a.checkpoint="";a.pinned="";a.typedBacklog=[];a.folded=false;a.detach();a.showSteps=false
        a.backgroundNext=false;a.lastLearned=nil;a.mode="Talk";a.held="";a.caption="";a.added="";a.queue=[];a.input=Pipe()
        pump(0.6)
    }
    @MainActor static func main(){
        let dark=CommandLine.arguments.contains("dark"),shots=CommandLine.arguments.contains("--shots")
        setvbuf(stdout,nil,_IOLBF,0)
        app.setActivationPolicy(.accessory);app.finishLaunching()
        app.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
        try? FileManager.default.removeItem(atPath:sinkFile)
        let helper=Process();helper.executableURL=URL(fileURLWithPath:CommandLine.arguments[1]);helper.arguments=[sinkFile]+(dark ? ["dark"]:[])
        try! helper.run()
        let home=NSEvent.mouseLocation
        defer {helper.terminate();mouse(.mouseMoved,home)}
        controller.dressPill();app.delegate=nil
        NSEvent.addLocalMonitorForEvents(matching:.keyDown){controller.pillKeyDown($0)}
        let a=controller.a
        a.ready=true;a.privateMode=true;a.input=Pipe()
        pump(1.6)
        // macOS may not let a new process take the front. A click on its title bar always can.
        let bar=NSScreen.main!.visibleFrame;click(NSPoint(x:bar.midX,y:bar.maxY-70));pump(0.6)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier==helper.processIdentifier else {print("The stand-in app isn't in front. Stopping before any keys are sent.");failures.append("setup");return}

        defaults.removeObject(forKey:"pillPosition.1")
        controller.show();pump(0.7)
        let screen=NSScreen.main!.visibleFrame,mid=screen.midX-(Double(ProcessInfo.processInfo.environment["PILL_ASIDE"] ?? "") ?? 0)
        // Away from the edges, so growth and dragging have room.
        pill.setFrameOrigin(NSPoint(x:mid-Pill.window/2,y:screen.midY+120));controller.placeActivity(save:true);pump(0.6)

        if shots {
            gallery(dark ? "dark":"light")
            if !failures.isEmpty {helper.terminate();exit(1)}
            return
        }

        watch()
        print("Opening and typing")
        check(pill.isKeyWindow && pill.firstResponder is NSTextView,"opens ready to type")
        key(4);key(34) // h i
        check(a.draft=="hi","typing reaches the pill",a.draft)
        check(sink.text.isEmpty,"and nothing else")
        key(53);pump(0.5)
        check(!a.pillVisible && !pill.isVisible,"Escape closes it")
        key(0) // a
        check(sink.text=="a","the keyboard goes back to your app",sink.text)
        controller.show();pump(0.5)
        check(a.draft=="hi","the draft is still there")
        click(control(0));pump(0.5)
        check(!a.pillVisible,"× closes it on the first click")
        a.draft="";controller.show();pump(0.4)
        var focused=0
        for _ in 0..<30 {
            // Work somewhere else, then come back by clicking where you type.
            click(NSPoint(x:mid,y:roof-300));if pill.isKeyWindow {continue}
            click(centre);if pill.isKeyWindow && pill.firstResponder is NSTextView {focused+=1}
        }
        check(focused==30,"one click to type","\(focused)/30")

        print("Working")
        idle();a.busy=true;a.status="Thinking";pump(0.7)
        controller.closeInline();pump(0.2)
        let frame=pill.frame,card=pill.card
        var moved=0
        for (i,s) in ["Planning","Reading Safari","Using your Mac","Checking a problem","Waiting for a very long operation to finish in Safari"].enumerated() {
            for j in 0..<8 {
                a.status=s;a.operationCount=i*8+j;a.lastOperation=s;a.trail.append(s);a.answer="Draft \(j)\nmore";a.waitingForProgress=j%2==0;pump(0.03)
                if pill.frame != frame || pill.card != card {moved+=1}
                if a.pillTitle != "Working…" || !a.pillNote.isEmpty {moved+=100}
            }
        }
        check(moved==0,"forty progress updates leave it exactly as it was","\(moved)")
        a.waitingForProgress=false
        a.steerable=true
        var opened=0,closed=0
        for i in 0..<30 {
            click(centre,drift:i%2==0 ? 0:4);pump(0.3) // the drop has grown
            if a.inline && pill.isKeyWindow && pill.firstResponder is NSTextView {opened+=1}
            // The row's × sits below the header.
            arrived=""
            let beforeClose=sink.clicks
            click(NSPoint(x:right-24,y:roof-Pill.row-24.5));pump(0.3)
            if !a.inline && a.pillVisible && a.busy {closed+=1}
            else {print("  (missed close \(i): inline \(a.inline), busy \(a.busy), shown \(a.pillVisible), events “\(arrived)”, app underneath got \(sink.clicks-beforeClose))")}
        }
        check(opened==30,"click “Working…” to add something","\(opened)/30")
        check(closed==30,"its × closes the row and leaves the task alone","\(closed)/30")
        key(11) // b
        check(sink.text.hasSuffix("b"),"the keyboard goes back while it works")
        click(centre);pump(0.3);key(37);key(31);key(53);pump(0.3)
        check(!a.inline && a.pillVisible && a.busy && a.draft=="lo","Escape closes the row and keeps the words",a.draft)
        a.draft="";a.steerable=false;pump(0.6)
        click(centre);pump(0.3);a.draft="also check my email";key(36);pump(0.3)
        check(a.typedBacklog==["also check my email"] && a.draft.isEmpty,"words typed too early are held, not dropped","\(a.typedBacklog) draft=\(a.draft) inline=\(a.inline) busy=\(a.busy) key=\(pill.isKeyWindow)")
        key(4);key(34);pump(0.2);check(a.draft=="hi","and the next ones need no click",a.draft)
        // A question from Flick comes while you type.
        a.accessID=7;a.accessMessage="Send in Mail?";a.accessLines=["To: sam@example.com"];a.taskKey="allow|send|mail";pump(0.6)
        key(37);key(31);pump(0.2);check(a.draft=="hilo" && pill.isKeyWindow,"a card leaves the words and the keyboard alone",a.draft)
        key(53);pump(0.3);check(!a.inline && a.pillVisible && a.accessID != nil && a.draft=="hilo","Escape closes the row, not the card",a.draft)
        a.accessMessage="";a.accessID=nil
        a.draft="";a.typedBacklog=[];pump(0.3)
        var paused=0
        for i in 0..<20 {
            a.busy=true;a.paused=false;a.question="Task";pump(0.32)
            click(control(1),drift:i%2==0 ? 0:7);if a.paused && !a.busy {paused+=1}
        }
        check(paused==20,"pause works first time, even if your hand moves","\(paused)/20")
        a.paused=true;a.checkpoint="Task";pump(0.4);click(control(0));pump(0.2)
        check(!a.paused && a.checkpoint.isEmpty,"stop discards a paused task")

        print("On a call")
        idle();a.conversation=true;a.listening=true;a.callStarted=Date();pump(0.7)
        let callFrame=pill.frame,callCard=pill.card
        for drift:CGFloat in [0,6,11] {
            var hits=0
            for _ in 0..<30 {
                let was=a.muted;click(control(1,call:true),drift:drift);a.listening=true
                if a.muted != was {hits+=1}
            }
            check(hits==30,"mute and unmute with \(Int(drift)) pt of hand movement","\(hits)/30")
        }
        check(a.conversation && pill.frame==callFrame,"and the pill never moved")
        a.muted=false;moved=0
        for i in 0..<40 {
            a.meter.level=Double(i%5)/5;a.hearing=i%3==0;a.caption=i%2==0 ? "a few words of what you said just now that run on and on":"";a.muted=i%7==0;a.busy=i%4==0;pump(0.02)
            if pill.frame != callFrame || pill.card != callCard {moved+=1}
        }
        check(moved==0,"talking, muting and working never change its shape","\(moved)")
        a.busy=false;a.muted=false;a.hearing=false
        a.showReply("It is 24 degrees and sunny in Sydney this afternoon.");pump(0.6)
        check(pill.card>callCard,"a reply opens beneath the call")
        click(centre);pump(0.4);check(a.inline && a.typing,"and you can type during it")
        key(53);pump(0.3);check(a.conversation && a.pillVisible && !a.inline,"Escape leaves the call on")
        click(control(0,call:true));pump(0.4)
        if a.conversation {print("  (missed: over it \(cover(control(0,call:true)) ?? "nothing"))")}
        check(!a.conversation && a.pillVisible,"hang up ends the call and the pill stays")

        print("Results")
        idle();a.busy=true;pump(0.4);controller.closeInline();key(8) // c
        a.question="Where is my invoice?";a.answer="I found the invoice in Downloads and renamed it to December.pdf. It was issued on the third and is due in two weeks.";a.outcome="answer";a.busy=false;controller.finished(a);pump(0.7)
        check(!pill.isKeyWindow,"a result doesn't take the keyboard")
        key(2);check(sink.text.hasSuffix("cd"),"so your typing carries on",String(sink.text.suffix(4)))
        for touched in [true,false] {
            idle();a.busy=true;pump(0.4);controller.closeInline();pump(0.2);a.handsOff=Controller.touches()
            if touched {key(2)}
            a.answer="Which of the two Sams?";a.outcome="ask";a.busy=false;controller.finished(a);pump(0.6)
            check(pill.isKeyWindow != touched,touched ? "a question leaves the keyboard with you once you went on":"a question can be answered by just typing")
            if !touched {key(4);key(34);check(a.draft=="hi","and the words arrive",a.draft);a.draft=""}
        }
        controller.closeInline();a.handsOff = .max;a.draft=""
        a.question="Where is my invoice?";a.answer="I found the invoice in Downloads and renamed it to December.pdf. It was issued on the third and is due in two weeks.";a.outcome="answer";a.busy=false;controller.finished(a);pump(0.7)
        let result=pill.frame,resultCard=pill.card
        mouse(.mouseMoved,NSPoint(x:screen.minX+40,y:screen.minY+40))
        NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.finder").first?.activate();pump(1)
        NSRunningApplication(processIdentifier:helper.processIdentifier)?.activate()
        let wait=Double(ProcessInfo.processInfo.environment["PILL_WAIT"] ?? "14")!;pump(wait)
        check(a.pillVisible && pill.isVisible && pill.frame==result && pill.card==resultCard,"it is still there, unchanged, after \(Int(wait)) s and an app switch")
        // Its reading time is over by now: it waits as a drop, and pointing at it brings the answer back.
        print("  state after the wait: outcome '\(a.outcome)', at rest \(a.atRest)")
        mouse(.mouseMoved,control(0));pump(0.6);check(a.answer.contains("December.pdf") && Activity.reply(a),"pointing at it shows the whole answer again")
        var folds=0,missed=[Int]()
        for i in 0..<30 {let was=a.folded;click(control(0),drift:i%2==0 ? 0:5);if a.folded != was {folds+=1} else {missed.append(i)}}
        check(folds==30,"hide and show the reply on the first click","\(folds)/30, missed \(missed)")
        a.folded=false;pump(0.7)
        click(NSPoint(x:left+140,y:roof-pill.card+24));pump(0.3)
        check(pill.isKeyWindow && pill.firstResponder is NSTextView,"the follow-up field takes one click")
        key(53);pump(0.5);check(!a.pillVisible,"Escape dismisses the result")
        controller.show();pump(0.5);check(!a.reply.isEmpty,"opening it again brings the result back")
        controller.pill.giveBackKeys();mouse(.mouseMoved,centre);pump(0.4)
        check(controller.escapeHot != nil,"Escape works while you point at it")
        mouse(.mouseMoved,NSPoint(x:screen.minX+40,y:screen.minY+40));pump(0.4)
        check(controller.escapeHot==nil,"and belongs to your app when you don't")

        print("Moving it")
        idle();a.busy=true;pump(0.7);controller.closeInline()
        var before=pill.logical
        drag(centre,NSPoint(x:-90,y:-60))
        check(abs(pill.logical.minX-before.minX+90)<2 && abs(pill.logical.maxY-before.maxY+60)<2 && !a.inline && a.busy,"drag from the label moves it and presses nothing","\(pill.logical.minX-before.minX) \(pill.logical.maxY-before.maxY)")
        before=pill.logical
        drag(NSPoint(x:(left+right)/2,y:roof-3),NSPoint(x:70,y:40))
        check(abs(pill.logical.minX-before.minX-70)<2,"drag from the grip moves it")
        before=pill.logical
        drag(control(0),NSPoint(x:0,y:-120))
        check(pill.logical==before && a.busy,"dragging off a button moves nothing and presses nothing")
        a.answer=String(repeating:"A longer answer that needs plenty of room to read comfortably. ",count:30);a.busy=false;a.outcome="answer"
        pill.anchor=NSPoint(x:before.minX,y:screen.minY+150);pill.keepOnScreen();pump(0.3);controller.finished(a);pump(1)
        check(roof-pill.card>=screen.minY && pill.card>250,"a long reply near the bottom edge stays on screen","\(Int(pill.card))")
        a.folded=true;pump(1)
        check(abs(pill.frame.maxY-(screen.minY+150))<1,"and it goes back to where you put it","\(pill.frame.maxY-screen.minY)")

        print("Around it")
        idle();pill.anchor=NSPoint(x:mid-Pill.window/2,y:screen.midY+200);pill.keepOnScreen();pump(0.6)
        let clicks=sink.clicks
        a.answer="One.\nTwo.\nThree.\nFour.";a.outcome="answer";pump(0.05)
        // The window is at its tallest here, and clear below the card.
        click(NSPoint(x:(left+right)/2,y:roof-420));pump(0.3)
        check(sink.clicks==clicks+1,"clicks beside the pill reach the app underneath")
        idle();a.accessMessage="Allow Flick to send this email to Sarah?";a.busy=true;a.accessID=7;pump(0.8)
        click(NSPoint(x:right-16-45,y:roof-pill.card+30));pump(0.3)
        check(a.accessMessage.isEmpty,"Allow works on the first click")
        idle();controller.openSettings(.memory);pump(0.8)
        check(controller.settings.isVisible && a.pillVisible,"Settings opens beside the pill")
        key(53);pump(0.4);check(!controller.settings.isVisible && a.pillVisible,"Escape closes Settings and leaves the pill")

        print("Switching between pills")
        idle();controller.beginInline();pump(0.6)
        let plusX=controller.flock.plusLeads ? left-Pill.gap-AddFlick.size/2 : right+Pill.gap+AddFlick.size/2
        click(NSPoint(x:plusX,y:roof-Pill.row/2));pump(0.8)
        let other=controller.a
        check(other !== a && controller.flock.all.count==2,"the plus opens another pill")
        if other !== a {
            click(NSPoint(x:pill.logical.minX+Pill.margin+24,y:roof-Pill.row/2));pump(0.8)
            check(controller.a === a,"clicking the waiting pill opens it")
            click(NSPoint(x:right-24,y:roof-Pill.row/2));pump(1.1)
            check(controller.a === a && !controller.flock.several && pill.extra==0,"the waiting pill closes without closing the active one")
        }
        if strangers>0 {print("Other input arrived during this run (\(strangers) events). Run it again with nobody at the Mac.")}
        print(failures.isEmpty ? "Pill test passed":"Pill test FAILED: "+failures.joined(separator:", "))
        helper.terminate();exit(failures.isEmpty ? 0:1)
    }

    @MainActor static func gallery(_ theme:String){
        let a=controller.a
        controller.pill.giveBackKeys()
        func save(_ n:String){shot(theme+"-"+n)}
        idle();save("01-ready")
        a.draft="Find my latest invoice";save("02-typed")
        a.draft="Find my latest invoice, then rename it to December, put it in the Accounts folder and tell me when it is due. If there are two, use the newer one.";save("03-long")
        idle();a.busy=true;a.status="Planning";save("04-working")
        a.inline=true;a.draft="Also check my email";save("05-working-add")
        a.inline=false;a.draft="";a.note("Added to this task");save("06-added")
        a.showSteps=true;a.trail=["Thinking","Reading Safari","Opening Mail","Checking it worked"];save("07-steps")
        idle();a.paused=true;a.checkpoint="x";save("08-paused")
        idle();a.conversation=true;a.listening=true;a.meter.level=0.7;a.callStarted=Date().addingTimeInterval(-134);save("09-call")
        a.caption="what’s the weather like this afternoon";save("10-hearing")
        a.caption="";a.muted=true;save("11-muted")
        a.muted=false;a.busy=true;save("12-call-working")
        a.busy=false;a.outcome="answer";a.showReply("It is 24 degrees and sunny in Sydney this afternoon, with a light breeze from the north-east.");save("13-call-reply")
        a.inline=true;save("14-call-type")
        a.inline=false;a.replyText=Agent.hiddenReply;save("15-private")
        idle();a.question="Where is my invoice?";a.outcome="answer";a.answer="I found the invoice in your **Downloads** folder and renamed it to `December.pdf`. It is due on 4 January.";save("16-result")
        a.answer=(1...14).map{"\($0). A step in a longer answer, written out so it takes more than one line at this width."}.joined(separator:"\n");save("17-long-result")
        a.folded=true;save("18-folded")
        idle();a.question="Open Safari";a.outcome="verified";a.answer="Opened Safari.";save("19-brief")
        idle();a.question="Rename the file";a.outcome="blocked";a.answer="I couldn’t rename it. The file is open in Preview.";save("20-attention")
        idle();a.busy=true;a.accessID=1;a.accessMessage="Allow Flick to press Send in Mail? To Sarah, subject “December invoice”.";save("21-approval")
        idle();a.busy=true;a.question="wheres that rental agreement i downloaded";a.say("Reading inside 14 files");save("24-live")
        idle();a.question="my downloads folder is a mess";a.outcome="verified";a.answer="Sorted 21 files in Downloads into 6 folders.";a.undoable="Sorted 21 files";save("25-undo")
        idle();a.busy=true;a.accessID=2;a.accessMessage="Move 2 extra copies (4 MB) to the Trash?";a.accessLines=["IMG_2041 copy.jpg, IMG_2041 (1).jpg","One of each stays where it is","They stay in the Trash until you empty it"];save("26-approval-lines")
        idle();a.excerpt="x";a.attachmentName="Invoice 2026-12 final (3).pdf";a.backgroundNext=true;a.draft="Summarise this";save("22-attached")
        idle();a.hint="Nothing is selected. Highlight some text first.";save("23-hint")
        idle();a.conversation=true;a.listening=true;a.mode="Listen only";a.held="So the first thing is the invoice, and then I need it renamed";save("24-collect")
        idle();a.privateMode=false
        a.book.facts=[Fact(scope:"Everywhere",text:"Prefer Safari for browsing",kind:"Preference"),Fact(scope:"Finder",text:"Always use list view",kind:"Preference"),Fact(scope:"Everywhere",text:"When I say “the board”, I mean “the Freeform board called Studio”.",kind:"Meaning")]
        a.book.entries=[Entry(title:"Where is my invoice?",detail:"I found it in Downloads and renamed it to December.pdf.",state:"answer",elapsed:12),Entry(title:"Open Safari",detail:"Opened Safari.",state:"verified",elapsed:1)]
        controller.hide();pump(0.5)
        for tab in SettingsTab.allCases {
            controller.openSettings(tab);pump(0.7)
            let r=controller.settings.frame
            let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            p.arguments=["-x","-R\(Int(r.minX)),\(Int(top-r.maxY)),\(Int(r.width)),\(Int(r.height))",out+"/"+theme+"-settings-"+tab.rawValue.replacingOccurrences(of:" ",with:"-")+".png"]
            try? p.run();p.waitUntilExit()
        }
        controller.settings.close()
    }
}
