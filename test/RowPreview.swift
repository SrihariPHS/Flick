import SwiftUI
import AppKit

/// Draws the row of Flicks without a screen, and checks what adding, switching and closing do to each of them.
///   RowPreview DIR [dark]     also saves pictures, with frames from the middle of each movement
@main struct RowPreview {
    nonisolated(unsafe) static var failures=[String]()
    @MainActor static func check(_ ok:Bool,_ name:String,_ detail:String=""){
        print(ok ? "  ok  ":"FAIL  ",name,detail);if !ok {failures.append(name)}
    }
    @MainActor static func pump(_ s:Double){
        let end=Date()+s
        while Date()<end {
            if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.008),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}
        }
    }
    @MainActor static var out:String?
    @MainActor static var dark=false
    /// The pill as it is now, over a coloured backdrop. The glass itself needs a real screen.
    @MainActor static func picture()->NSBitmapImageRep? {
        guard let view=controller.pill.contentView else{return nil}
        view.layoutSubtreeIfNeeded()
        guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{return nil}
        view.cacheDisplay(in:view.bounds,to:rep);return rep
    }
    @MainActor static func save(_ frames:[NSBitmapImageRep?],_ name:String){
        guard let out else{return}
        let reps=frames.compactMap{$0},w=reps.map(\.size.width).max() ?? 1,h=min(320,reps.map(\.size.height).max() ?? 1)
        let image=NSImage(size:NSSize(width:w,height:h*CGFloat(reps.count)))
        image.lockFocus()
        NSGradient(colors:dark ? [NSColor(srgbRed:0.16,green:0.19,blue:0.25,alpha:1),NSColor(srgbRed:0.28,green:0.20,blue:0.30,alpha:1)]:[NSColor(srgbRed:0.86,green:0.91,blue:0.95,alpha:1),NSColor(srgbRed:0.95,green:0.88,blue:0.84,alpha:1)])?.draw(in:NSRect(origin:.zero,size:image.size),angle:0)
        for (i,rep) in reps.enumerated() {
            // Right ends together: that is what stays still.
            rep.draw(in:NSRect(x:w-rep.size.width,y:h*CGFloat(reps.count-i)-rep.size.height,width:rep.size.width,height:rep.size.height),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:false,hints:nil)
        }
        image.unlockFocus()
        if let t=image.tiffRepresentation,let png=NSBitmapImageRep(data:t)?.representation(using:.png,properties:[:]) {try? png.write(to:URL(fileURLWithPath:out+"/"+(dark ? "dark-":"light-")+name+".png"))}
    }
    @MainActor static func film(_ name:String,_ act:()->Void){
        var frames=[picture()]
        act()
        for _ in 0..<7 {pump(0.045);frames.append(picture())}
        pump(0.7);frames.append(picture())
        save(frames,name)
    }
    /// Notes over a make-believe window: every label readable, on screen and clear of the others.
    @MainActor static func notes(){
        print("Notes on the screen")
        let area=CGRect(x:0,y:0,width:900,height:560)
        let made:[(CGRect,String)]=[(CGRect(x:40,y:60,width:180,height:34),"Search every folder"),(CGRect(x:240,y:60,width:90,height:34),"New message"),(CGRect(x:760,y:60,width:120,height:34),"Who you are signed in as"),
            (CGRect(x:40,y:130,width:200,height:300),"Folders: the number beside each one is what you haven’t read yet. Drag a message onto a folder to file it."),(CGRect(x:300,y:180,width:540,height:60),"This one needs an answer today"),(CGRect(x:300,y:250,width:540,height:60),""),(CGRect(x:700,y:500,width:180,height:44),"Send")]
        let sample=made.enumerated().map{Markup.Note(id:$0.offset+1,text:$0.element.1,box:$0.element.0)},places=Markup.place(made.map{$0.0},in:area)
        let tags=Markup.place(made.map{$0.0},sample.map(Markup.tag),in:area)
        // A real window's row of buttons, the hardest case: ten close together.
        let row=(0..<10).map{CGRect(x:250+CGFloat($0)*62,y:200,width:44,height:44)},names=["Back","Forward","Preview pane","View as a list","Group the files","Share this file","Add tags","More actions","Eject the disk","Search this folder"]
        let rowTags=Markup.place(row,names.enumerated().map{Markup.tag(Markup.Note(id:$0.offset+1,text:$0.element,box:row[$0.offset]))},in:area)
        for (what,list) in [("words",tags),("ten in a row",rowTags)] {
            var hit=0;for i in list.indices {for j in list.indices where j>i && list[i].intersects(list[j]) {hit+=1}}
            check(hit==0 && list.allSatisfy{area.contains($0)},"\(what): nothing covers anything and all is on the screen","\(hit)")
        }
        check(places.allSatisfy{area.contains($0)},"every number is on the screen")
        var clash=0
        for i in places.indices {for j in places.indices where j>i && places[i].intersects(places[j]) {clash+=1}}
        check(clash==0,"no number covers another","\(clash)")
        check(zip(places,made).allSatisfy{p,m in abs(p.midY-m.0.midY)<=m.0.height/2+p.height+8 && abs(p.midX-m.0.midX)<=(m.0.width+p.width)/2+8},"each one touches what it is about")
        let whole=Markup.place([CGRect(x:0,y:0,width:900,height:560)],in:area)
        check(area.contains(whole[0]),"even a note about the whole screen fits")
        let quiet=Agent();quiet.privateMode=true;quiet.ready=true;quiet.busy=true;quiet.question="Draw a cat";quiet.status="Checking";quiet.expectProgress(after:0.01);pump(0.1)
        check(quiet.pickedUp && quiet.paused && !quiet.busy && quiet.checkpoint.hasPrefix("Draw a cat"),"a silent task is started again by itself, and kept if that fails","\(quiet.pickedUp) \(quiet.paused)")
        let m=Markup.shared;m.preview(zip(made,tags).enumerated().map{Markup.Note(id:$0.offset+1,text:$0.element.0.1,box:$0.element.0.0,label:$0.element.1)},controller.a.signal(.dark))
        check(m.notes.allSatisfy{let c=m.card($0),l=$0.label;return m.bounds.contains(c) && !c.intersects(l)},"every open note is on the screen and leaves its number in reach")
        check(m.notes.allSatisfy{n in let k=Markup.keys(m.card(n),several:true);return [k.clear,k.back!,k.on!].allSatisfy{m.card(n).contains($0)} && !k.on!.intersects(k.clear)},"the keys fit inside")
        check(m.notes[3].parts.name=="Folders" && m.notes[3].parts.more.hasPrefix("The number") && m.notes[1].parts.more.isEmpty,"a note has a name and an explanation")
        m.hovered=2;check(m.expanded==2,"hover previews the note")
        m.toggle(2);m.hovered=nil;check(m.expanded==2,"click pins the explanation")
        m.hovered=4;check(m.expanded==4,"another note previews over a pin")
        m.hovered=nil;check(m.expanded==2,"leaving restores the pin")
        m.toggle(2);check(m.expanded==nil,"second click collapses")
        m.step(1);check(m.pinned==1,"next opens the first");m.step(-1);check(m.pinned==7,"and goes round");m.pinned=nil
        func shoot(_ name:String){
            pump(0.6)
            if let out,let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds) {host.cacheDisplay(in:host.bounds,to:rep);try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:out+"/"+(dark ? "dark-":"light-")+name+".png"))}
        }
        let host=NSHostingView(rootView:ZStack(alignment:.topLeading){
            Rectangle().fill(dark ? Color(white:0.16):Color(white:0.97))
            ForEach(made.indices,id:\.self){i in RoundedRectangle(cornerRadius:7).fill(dark ? Color(white:0.27):Color(white:0.86)).frame(width:made[i].0.width-8,height:made[i].0.height-8).offset(x:made[i].0.minX+4,y:made[i].0.minY+4)}
            MarkupView(m:m)
        }.frame(width:900,height:560))
        let window=NSWindow(contentRect:NSRect(x:-4000,y:-4000,width:900,height:560),styleMask:.borderless,backing:.buffered,defer:false);window.contentView=host;window.orderFrontRegardless();shoot("8-notes");m.toggle(4);shoot("8-notes-open");m.hovered=7;shoot("8-notes-hover");m.hovered=nil
        m.hovered=nil;m.pinned=nil;m.preview(m.notes.map{var n=$0;n.state = .behind;return n},controller.a.signal(.dark),in:"Safari");shoot("8-notes-parked")
        window.orderOut(nil);m.pinned=nil;m.preview([],.mint)
        do {
            let area=NSRect(x:0,y:0,width:1470,height:923)
            check([-555,-300,0,555].map{Flock.lean(area.midX+$0,in:area)}==[-1,0,0,1],"by a screen edge the drop keeps to that corner, elsewhere to the middle")
        }
        let owner=controller.a
        m.add(CGRect(x:130,y:160,width:100,height:32),"Search folders",for:owner)
        m.beginTurn(for:owner)
        check(m.reveal("show note 1",for:owner) && m.expanded==1,"a follow-up keeps the note available")
        check(m.reference(for:owner).contains("Search folders") && m.reference(for:Agent()).isEmpty,"numbered references stay in their own call")
        m.open(nil);check(!m.reveal("next",for:owner) && m.reveal("next note",for:owner) && m.expanded==1,"“next note” moves through them, a bare “next” is left for the app")
        m.open(nil);check(!m.reveal("explain number one in more detail",for:owner) && m.expanded==1,"asking for more opens the note and still asks the model")
        m.rewrite(1,"Search folders: looks in all of them, even the ones you archived.",for:owner)
        check(m.notes.first?.parts.more.hasPrefix("Looks in all")==true && m.expanded==1,"more detail lands in the same note")
        m.fold(for:owner);check(m.notes.isEmpty,"a Flick that waits takes its notes along")
        m.unfold(for:owner);check(m.notes.count==1 && m.expanded==1,"and brings them back")
        m.moved([1:.away]);check(m.notes[0].state == .away,"out of sight is not gone")
        m.moved([1:.at(CGRect(x:130,y:360,width:100,height:32))]);check(m.notes[0].state == .here && abs(m.notes[0].box.height-40)<1,"it comes back where the thing is now")
        m.beginTurn(for:owner)
        m.add(CGRect(x:240,y:230,width:100,height:32),"New label",for:owner)
        check(m.notes.count==1 && m.notes.first?.text=="New label" && m.expanded==nil,"new guidance replaces the previous set")
        m.clear()
    }
    nonisolated(unsafe) static var cuts=0
    /// Whether anything is drawn against the window's own edge, where it would be cut off with a straight line.
    @MainActor static func cut()->String? {
        guard let rep=picture(),let data=rep.bitmapData else{return "the row could not be captured"}
        let w=rep.pixelsWide,h=rep.pixelsHigh,row=rep.bytesPerRow,n=rep.samplesPerPixel
        func seen(_ x:Int)->Int {(0..<h).reduce(0){$0+(data[$1*row+x*n+3]>12 ? 1:0)}}
        for x in [0,1,w-2,w-1] {let c=seen(x);if c>3 {if let to=ProcessInfo.processInfo.environment["FLICK_CUT"] {cuts+=1;try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:to+"/cut-\(cuts).png"))};return "x \(x) of \(w), \(c) high, \(controller.flock.all.count) in the row, room \(Int(controller.pill.extra))"}}
        return nil
    }
    /// Pills added, closed and switched at any moment, also while the last movement is still going.
    /// Until the row has come to rest: a Mac that is held up gets there late, but it has to get there, and stay.
    @MainActor static func rest(_ want:CGFloat){
        pump(1.1);let end=Date()+4
        while Date()<end && (abs(controller.pill.extra-want)>1 || cut() != nil) {pump(0.05)}
        pump(0.1)
    }
    @MainActor static func stress(_ seed:UInt64,_ rounds:Int,slow:Bool=false)->[String] {
        var x=seed;func roll(_ n:Int)->Int {x=x &* 6364136223846793005 &+ 1442695040888963407;return Int((x>>33)%UInt64(n))}
        let flock=controller.flock;var told=[String](),bad=[String]()
        for i in 0..<rounds {
            let pick=roll(10)
            if pick<4 && !flock.full {told.append("add");controller.addFlick()}
            else if pick<7 && flock.several {let n=roll(flock.all.count);told.append("close \(n+1)");controller.closeFlick(flock.all[n])}
            else if pick<9 && flock.several {let n=roll(flock.all.count);told.append("open \(n+1)");controller.turn(to:flock.all[n])}
            else {told.append("words");controller.a.question=["Hi","Rename every invoice in my Downloads folder by date and who sent it, then sort them"][roll(2)]}
            let gap=[0.0,0.02,0.05,0.12,0.3,0.79,0.85][roll(7)];told.append("\(gap)")
            // A Mac that is busy with something else holds the row up in the middle of a movement.
            if slow {let held=[0.0,0.0,0.3,0.9][roll(4)];if held>0 {told.append("held \(held)");pump(0.016);Thread.sleep(forTimeInterval:held)}}
            let end=Date()+gap
            repeat {pump(0.016);if let c=cut() {bad.append("round \(i) moving: \(c) after \(told.suffix(8).joined(separator:" "))")}} while Date()<end
            if i%6==5 {
                let want=CGFloat(flock.all.count-1)*(WaitingFlick.width+Pill.gap);rest(want)
                if abs(controller.pill.extra-want)>1 || cut() != nil {bad.append("round \(i) at rest: room \(Int(controller.pill.extra)) for \(Int(want)), \(cut() ?? "nothing cut") after \(told.suffix(16).joined(separator:" "))")}
            }
        }
        while flock.several {controller.closeFlick(controller.a)}
        rest(0);return bad
    }
    @MainActor static func main(){
        let args=CommandLine.arguments
        out=args.dropFirst().first{!$0.hasPrefix("-") && $0 != "dark"};dark=args.contains("dark")
        setvbuf(stdout,nil,_IOLBF,0)
        app.setActivationPolicy(.accessory);app.finishLaunching();app.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
        controller.dressPill()
        let flock=controller.flock,pill=controller.pill,first=controller.a
        first.ready=true;first.input=Pipe();controller.follow(first)
        controller.placeActivity(reset:true);pill.orderFrontRegardless();first.pillVisible=true;pump(0.6)
        if let n=args.firstIndex(of:"stress") {
            // Nobody has to see this, and it must not take the keyboard: on a call, a new Flick listens instead.
            pill.alphaValue=0;pill.ignoresMouseEvents=true;first.conversation=true
            // Against the right edge the + stands at the other end of the row.
            for (side,x) in [("middle",NSScreen.main!.visibleFrame.midX),("right",NSScreen.main!.visibleFrame.maxX),("left",NSScreen.main!.visibleFrame.minX)] {
                controller.flock.near=true;pill.anchor=NSPoint(x:x-Pill.window/2,y:NSScreen.main!.visibleFrame.maxY);pill.keepOnScreen();pump(0.8)
                if let out,let png=picture()?.representation(using:.png,properties:[:]) {try? png.write(to:URL(fileURLWithPath:out+"/edge-\(dark ? "dark-":"light-")\(side).png"))}
                print(cut()==nil ? "  ok  ":"FAIL  ","one Flick at the \(side), with its +",cut() ?? "");if cut() != nil {failures.append(side)}
            }
            controller.flock.near=false;pill.anchor=NSPoint(x:NSScreen.main!.visibleFrame.maxX-Pill.window,y:NSScreen.main!.visibleFrame.maxY);pill.keepOnScreen();pump(0.6)
            var bad=failures;for s in args[(n+1)...].compactMap({UInt64($0)}) {controller.a.conversation=true;bad+=stress(s,60,slow:args.contains("slow"))}
            // Close the previous call before it has finished folding. Check both
            // sides of the moment the window gives the extra width back.
            for delay in [0.0,0.016,0.02,0.05,0.12] {
                let old=controller.a
                old.conversation=true;controller.addFlick();pump(delay);controller.closeFlick(old)
                let end=Date()+1.1
                repeat {
                    pump(0.016)
                    if let c=cut() {bad.append("closing during a fold at \(delay): \(c)")}
                } while Date()<end
                rest(0)
                if pill.extra != 0 || flock.several {bad.append("after a fold at \(delay): \(flock.all.count) in the row, room \(pill.extra)")}
            }
            // A new call can take a closing call's place while the first is still
            // on its way out. Reuse the same width, and change the words too.
            for gap in [0.016,0.05,0.12] {
                controller.a.conversation=true;controller.addFlick();pump(0.79)
                controller.closeFlick(flock.all[0]);pump(gap)
                controller.a.question="Is it ready?";controller.addFlick()
                let end=Date()+0.8
                repeat {
                    pump(0.016)
                    if let c=cut() {bad.append("replacing a call at \(gap): \(c)")}
                } while Date()<end
                controller.closeFlick(flock.all[0]);rest(0)
                if pill.extra != 0 || flock.several || cut() != nil {bad.append("after replacing a call at \(gap) the row did not settle")}
            }
            for b in bad.prefix(12) {print("FAIL ",b)};print(bad.isEmpty ? "Row holds":"\(bad.count) cut");exit(bad.isEmpty ? 0:1)
        }
        first.inline=true;flock.near=true;pump(0.5);save([picture()],"0-type")
        first.inline=false;flock.near=false;pump(0.3)
        let slot=pill.slot
        print("Your own model")
        do {
            let own=Agent();own.local=true
            check(own.engineName=="No AI picked" && own.wordsOnly,"without a model it says so");own.localModel="qwen3"
            check(own.engineName=="qwen3" && own.cache.lastPathComponent=="local-recent.json","its chat is kept apart from the others")
            let host=NSHostingView(rootView:ModelSettings(a:own).frame(width:560,height:420).background(Color(nsColor:.windowBackgroundColor)))
            let window=NSWindow(contentRect:NSRect(x:-4000,y:0,width:560,height:420),styleMask:.borderless,backing:.buffered,defer:false)
            window.contentView=host;host.frame=NSRect(x:0,y:0,width:560,height:420);pump(2.2)
            if let r=host.bitmapImageRepForCachingDisplay(in:host.bounds) {host.cacheDisplay(in:host.bounds,to:r);save([r],"0-own")}
            defaults.set(Servers.openCode,forKey:"localURL");own.localModel="opencode/a-model"
            let other=NSHostingView(rootView:ModelSettings(a:own).frame(width:560,height:420).background(Color(nsColor:.windowBackgroundColor)))
            window.contentView=other;other.frame=host.frame;pump(1)
            if let r=other.bitmapImageRepForCachingDisplay(in:other.bounds) {other.cacheDisplay(in:other.bounds,to:r);save([r],"0-opencode")}
            defaults.removeObject(forKey:"localURL");own.local=false;own.localModel=""
        }
        print("Finishing")
        NSCursor.unhide();first.busy=true;first.question="how fast can a capybara run";pump(0.6);save([picture()],"a-working")
        check(first.atRest,"work goes on in the drop")
        film("a-done"){first.busy=false;first.answer="Done.";first.outcome="verified"}
        check(first.atRest && !first.glance,"Done. stays a drop")
        first.answer="";first.outcome="";first.busy=true;pump(0.5)
        film("a-short"){first.busy=false;first.answer="Capybaras can run at about 35 km/h.";first.outcome="reply"}
        check(first.glance && Glance.size(first).width<Pill.width && Glance.size(first).height==Pill.row,"a short answer is a bubble that fits it")
        film("a-back"){first.outcome=""}
        check(first.atRest,"then it is a drop again")
        first.pillKey=true;check(Activity.reply(first) && first.answer.hasPrefix("Capybaras"),"the short answer is still readable when you type a follow-up");first.pillKey=false
        first.answer="";first.busy=true;pump(0.5)
        film("a-long"){first.busy=false;first.answer="The Australian Museum opens at 10 am tomorrow and is normally open until 5 pm, though Google warns New Year’s Eve might affect those hours. Entry is free, and the last special exhibition session is at 3 pm. Book the **dinosaurs** early.";first.outcome="reply"}
        check(first.glance && Glance.size(first).height<=120,"a long one shows its first lines")
        film("a-open"){flock.near=true}
        flock.near=false;first.outcome="ask";pump(0.3);check(!first.glance && !first.atRest,"a question opens the whole pill")
        first.answer="";first.outcome="";first.question="";pump(0.5)
        print("Adding")
        first.conversation=true;first.listening=true;first.question="Rename my invoices";first.meter.level=0.6;first.callStarted=Date()-134;first.busy=true;pump(0.5)
        save([picture()],"1-call")
        controller.beginInline();pump(0.4)
        check(first.typing && first.busy && first.conversation,"typing leaves the running call intact")
        first.draft="Also check January";pump(0.3);save([picture()],"1-typing")
        controller.close();pump(0.3)
        check(!first.typing && first.busy && first.conversation && first.draft=="Also check January","Escape keeps the draft and the running call")
        first.draft=""
        first.moveBehind()
        let message=first.input!.fileHandleForReading.availableData
        check((try? JSONSerialization.jsonObject(with:message) as? [String:Bool]) == ["backgroundNow":true] && first.busy,"background command preserves the running task")
        first.backgroundTurn=true;pump(0.3);save([picture()],"1-background")
        check(first.pillTitle=="Behind your windows","background state is visible")
        first.backgroundTurn=false
        film("2-add"){controller.addFlick()}
        let second=controller.a
        check(flock.all.count==2 && second !== first,"a new Flick opens beside the first")
        check(first.parked && first.muted && first.conversation && first.busy,"the first is muted, still on its call and still working")
        check(second.conversation && !second.muted && !second.parked,"the new one takes the call over")
        check(second.history.isEmpty && second.question.isEmpty,"and starts with an empty chat")
        check(first.signal(.dark) != second.signal(.dark),"they have their own colours")
        check(abs(pill.slot.maxX-slot.maxX)<1 && abs(pill.slot.maxY-slot.maxY)<1,"the open pill is where it always was","\(pill.slot.maxX-slot.maxX)")
        check(abs(pill.extra-(WaitingFlick.width+Pill.gap))<1,"the window made exactly enough room","\(pill.extra)")
        second.meter.level=0.5;second.listening=true;second.preparing=false;pump(0.3);save([picture()],"3-two")
        print("Results and questions")
        first.busy=false;first.answer="Renamed three invoices.";first.outcome="verified";first.showReply(first.answer);first.unread=true;controller.finished(first);pump(0.6)
        check(controller.a===second && first.unread,"a waiting Flick that finishes doesn't interrupt you")
        first.accessMessage="Allow Flick to press Send?";pump(0.4);save([picture()],"4-needs-you");first.accessMessage=""
        first.busy=true;first.outcome="";first.answer="";first.hush();first.unread=false
        print("Switching")
        // Route a down/up pair through the real compact call's hit area without moving the system pointer.
        film("5-back"){
            let point=NSPoint(x:ActivityPanel.plus+Pill.margin+26,y:pill.frame.height-Pill.margin-Pill.row/2)
            guard let view=pill.contentView,let handle=view.hitTest(view.convert(point,from:nil)) as? PillHandle.Handle else {
                check(false,"the side call mark is clickable");controller.turn(to:first);return
            }
            for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                guard let event=NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:pill.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1) else {continue}
                if kind == .leftMouseDown {handle.mouseDown(with:event)} else {handle.mouseUp(with:event)}
            }
            check(controller.a===first,"one click on the compact mark switches calls")
            if controller.a !== first {controller.turn(to:first)}
        }
        check(controller.a===first && !first.muted && !first.parked,"going back to a Flick unmutes it")
        check(second.parked && second.muted && second.conversation,"and mutes the one you left")
        check(abs(pill.slot.maxX-slot.maxX)<1,"without moving the row")
        first.toggleMute();controller.turn(to:second);pump(0.3);controller.turn(to:first);pump(0.3)
        check(first.muted,"one you had muted yourself comes back muted")
        controller.turn(to:second);pump(0.2);controller.turn(to:first);pump(0.3)
        check(first.muted && WaitingFlick.width == 90,"compact calls preserve manual mute across repeated switches")
        first.toggleMute()
        check(!first.muted,"its microphone button always unmutes it")
        print("By voice")
        for (words,want) in [("New Flick",Agent.Row.add),("can you open another flick please",.add),("switch to the first flick",.turn(1)),("go back to flick two",.turn(2)),("next flick",.next),("switch to the other flick",.next),("close this flick",.close)] {
            check(Agent.rowCommand(first.normalized(words))==want,"“\(words)”")
        }
        for words in ["flick through the photos","open the flick page in safari","new document","switch to the first tab","what is a new flick","close this window"] {check(Agent.rowCommand(first.normalized(words))==nil,"not “\(words)”")}
        print("A full row")
        controller.turn(to:second);pump(0.3)
        second.busy=true
        for _ in 0..<3 {controller.addFlick();pump(0.25)}
        check(flock.all.count==5 && Set(flock.all.map(\.hue)).count==5,"five at once, each its own colour")
        check(Set(flock.all.map(\.recording)).count==5 && flock.all.filter{$0.listening || $0.preparing}.count<=1,"and only one of them has the microphone")
        controller.addFlick();check(flock.all.count==5 && !controller.a.hint.isEmpty,"a sixth is declined in words",controller.a.hint);controller.a.hint=""
        pump(0.9);save([picture()],"6-five")
        let area=NSScreen.main!.visibleFrame
        check(pill.logical.minX+Pill.margin>=area.minX && pill.logical.maxX-Pill.margin<=area.maxX,"the whole row is on screen")
        print("Closing")
        let last=controller.a
        film("7-close"){controller.closeFlick(last)}
        check(flock.all.count==4 && !flock.all.contains{$0===last} && !last.conversation,"closing one ends its call and takes it out")
        let home=pill.anchor
        pill.anchor=NSPoint(x:area.maxX+Pill.margin-8-Pill.window,y:pill.logical.maxY);pill.keepOnScreen();pump(0.5)
        check(flock.plusLeads && pill.logical.minX+Pill.margin-ActivityPanel.plus>=pill.frame.minX,"at the right edge the + stands on the left, inside the window","\(flock.plusLeads) \(pill.frame.minX) \(pill.logical.minX)")
        flock.near=true;pump(0.5);save([picture()],"6-edge");flock.near=false
        pill.anchor=home;pill.keepOnScreen();pump(0.5)
        let gone=flock.all[2];controller.hangUp(gone);pump(0.9)
        check(!flock.all.contains{$0===gone},"hanging up on a waiting Flick that has nothing else to do removes it")
        first.outcome="";controller.hangUp(first);pump(0.9)
        check(flock.all.contains{$0===first} && first.busy && !first.conversation,"one that is still working stays until it is done")
        first.busy=false;while flock.several {controller.closeFlick(controller.a);pump(0.2)}
        pump(1)
        check(flock.all.count==1 && !controller.a.parked && !controller.a.extra,"the last one is a full Flick again")
        check(abs(pill.extra)<1 && abs(pill.frame.width-Pill.window-ActivityPanel.plus*2)<1,"and the window is its old size","\(pill.extra) \(pill.frame.width)")
        controller.closeFlick(controller.a);check(flock.all.count==1,"it can be hidden but not removed")
        notes()
        print(failures.isEmpty ? "Row passed":"Row FAILED: "+failures.joined(separator:", "))
        for f in flock.all {f.boot()}
        exit(failures.isEmpty ? 0:1)
    }
}
