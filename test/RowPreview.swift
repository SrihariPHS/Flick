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
        for _ in 0..<7 {pump(0.055);frames.append(picture())}
        pump(0.7);frames.append(picture())
        save(frames,name)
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
        let slot=pill.slot
        print("Adding")
        first.conversation=true;first.listening=true;first.question="Rename my invoices";first.level=0.6;first.callStarted=Date()-134;first.busy=true;pump(0.5)
        save([picture()],"1-call")
        film("2-add"){controller.addFlick()}
        let second=controller.a
        check(flock.all.count==2 && second !== first,"a new Flick opens beside the first")
        check(first.parked && first.muted && first.conversation && first.busy,"the first is muted, still on its call and still working")
        check(second.conversation && !second.muted && !second.parked,"the new one takes the call over")
        check(second.history.isEmpty && second.question.isEmpty,"and starts with an empty chat")
        check(first.signal(.dark) != second.signal(.dark),"they have their own colours")
        check(abs(pill.slot.maxX-slot.maxX)<1 && abs(pill.slot.maxY-slot.maxY)<1,"the open pill is where it always was","\(pill.slot.maxX-slot.maxX)")
        check(abs(pill.extra-(WaitingFlick.width(first)+Pill.gap))<1,"the window made exactly enough room","\(pill.extra)")
        second.level=0.5;second.listening=true;second.preparing=false;pump(0.3);save([picture()],"3-two")
        print("Results and questions")
        first.busy=false;first.answer="Renamed three invoices.";first.outcome="verified";first.showReply(first.answer);first.unread=true;controller.finished(first);pump(0.6)
        check(controller.a===second && first.unread,"a waiting Flick that finishes doesn't interrupt you")
        first.accessMessage="Allow Flick to press Send?";pump(0.4);save([picture()],"4-needs-you");first.accessMessage=""
        first.busy=true;first.outcome="";first.answer="";first.hush();first.unread=false
        print("Switching")
        film("5-back"){controller.turn(to:first)}
        check(controller.a===first && !first.muted && !first.parked,"going back to a Flick unmutes it")
        check(second.parked && second.muted && second.conversation,"and mutes the one you left")
        check(abs(pill.slot.maxX-slot.maxX)<1,"without moving the row")
        first.toggleMute();controller.turn(to:second);pump(0.3);controller.turn(to:first);pump(0.3)
        check(first.muted,"one you had muted yourself comes back muted")
        controller.turn(to:second);pump(0.2);controller.turn(to:first,talk:true);pump(0.3)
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
        let gone=flock.all[2];controller.hangUp(gone);pump(0.9)
        check(!flock.all.contains{$0===gone},"hanging up on a waiting Flick that has nothing else to do removes it")
        first.outcome="";controller.hangUp(first);pump(0.9)
        check(flock.all.contains{$0===first} && first.busy && !first.conversation,"one that is still working stays until it is done")
        first.busy=false;while flock.several {controller.closeFlick(controller.a);pump(0.2)}
        pump(1)
        check(flock.all.count==1 && !controller.a.parked && !controller.a.extra,"the last one is a full Flick again")
        check(abs(pill.extra)<1 && abs(pill.frame.width-Pill.window-ActivityPanel.plus)<1,"and the window is its old size","\(pill.extra) \(pill.frame.width)")
        controller.closeFlick(controller.a);check(flock.all.count==1,"it can be hidden but not removed")
        print(failures.isEmpty ? "Row passed":"Row FAILED: "+failures.joined(separator:", "))
        for f in flock.all {f.boot()}
        exit(failures.isEmpty ? 0:1)
    }
}
