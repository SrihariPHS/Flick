import SwiftUI
import AppKit
import AVFAudio

/// The cards to pick from: what is read, what is said for them, and how they look. Needs no screen, mouse or model.
///   OptionsTest [DIR]     also saves pictures in both themes
@main struct OptionsTest {
    nonisolated(unsafe) static var failures=0
    @MainActor static func check(_ ok:Bool,_ name:String,_ detail:String=""){print(ok ? "  ok  ":"FAIL  ",name,detail);if !ok {failures+=1}}
    @MainActor static func pump(_ s:Double){
        let end=Date()+s
        while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.01),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}
    }
    static func rows(_ needs:[String])->[String:Any] {["title":"Hunter Valley balloon rides","needs":needs,"items":[
        ["name":"Balloon Aloft, sunrise flight with breakfast","price":"from $319 each","note":"45 to 60 minutes, breakfast at Peterson House. Refunded if the weather is bad.","url":"https://balloon.example/book"],
        ["name":"Beyond Ballooning, sunrise flight","price":"$329 each","note":"An hour in the air, photos, breakfast at Blaxland Inn.","url":"https://beyond.example/booking"],
        ["name":"Private flight for two with a very long name that has to go on to a second line","price":"","note":"","url":"https://private.example"],
        ["name":"Bad address","price":"$1","note":"","url":"javascript:alert(1)"]]]}
    @MainActor static func main(){
        _=NSApplication.shared;NSApp.setActivationPolicy(.accessory)
        // A microphone that refuses to open must never end the app: this raises for real, twice tapped.
        do {
            let sound=AVAudioEngine(),player=AVAudioPlayerNode();sound.attach(player)
            let first=FlickRefusal {player.installTap(onBus:0,bufferSize:768,format:nil){_,_ in}}
            let second=FlickRefusal {player.installTap(onBus:0,bufferSize:768,format:nil){_,_ in}}
            check(first==nil && second != nil,"a refused microphone is caught, not a crash",second ?? "nothing raised")
        }
        let all=Options(rows(["day","people"]))!,plain=Options(rows([]))!
        check(all.items.count==3,"an address that isn’t a web page is left out","\(all.items.count)")
        check(all.day && all.people && !plain.day && !plain.people,"it asks only for what is missing")
        check(Options(["items":[]])==nil && Options(nil)==nil && Options("x")==nil,"nothing found shows no cards")
        var c=DateComponents();c.year=2027;c.month=1;c.day=16;let date=Calendar.current.date(from:c)!
        let said=all.request(1,day:date,people:2,also:"window side")
        check(said.contains("Beyond Ballooning") && said.contains("Saturday") && said.contains("16 January 2027") && said.contains("for 2 people") && said.hasSuffix("window side"),"picking one says it in words",said)
        check(plain.request(0,day:nil,people:nil,also:"")=="Option 1, Balloon Aloft, sunrise flight with breakfast","and no more than was chosen")
        check(all.spoken.contains("2. Beyond Ballooning, sunrise flight: $329 each. https://beyond.example/booking"),"“the second one” can be understood later")
        // The app's own shortcuts answer some words before any model does. A pick must get past all of them.
        do {
            let a=controller.a,sent=Pipe();a.ready=true;a.input=sent;a.process=nil;a.options=all;a.outcome="ask";a.answer="Which one?";a.question="book me a hot air balloon ride in the hunter valley"
            a.pick(1,day:date,people:2);pump(0.4)
            check(a.busy && a.options==nil && a.question.hasPrefix("Option 2, Beyond Ballooning"),"a pick is sent as their own request, and the cards go",a.question+" | "+a.answer)
            check(a.history.contains("User: Option 2"),"and it is remembered")
            let wire=(try? JSONSerialization.jsonObject(with:sent.fileHandleForReading.availableData)) as? [String:Any]
            check(wire?["authority"] as? String=="book me a hot air balloon ride in the hunter valley","the page card cannot become send authority")
            a.busy=false;a.input=nil
        }
        let out=CommandLine.arguments.dropFirst().first
        for dark in [false,true] {
            for (name,o) in [("missing",all),("plain",plain)] {
                let a=controller.a;a.answer=name=="plain" ? "Which one would you like?":"Which one would you like, what day, and how many people?";a.question="book me a hot air balloon ride in the hunter valley";a.outcome="ask";a.options=o
                let view=NSHostingView(rootView:Activity(a:a).environment(\.colorScheme,dark ? .dark:.light).background(dark ? Color(white:0.13):Color(white:0.96)))
                view.appearance=NSAppearance(named:dark ? .darkAqua:.aqua);view.frame=NSRect(origin:.zero,size:view.fittingSize)
                let w=NSWindow(contentRect:view.frame,styleMask:.borderless,backing:.buffered,defer:false);w.contentView=view;view.layoutSubtreeIfNeeded();pump(0.4)
                check(view.fittingSize.width<=Pill.width+1 && view.fittingSize.height>200 && view.fittingSize.height<460,"it fits the pill (\(name))","\(view.fittingSize)")
                if let out,let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) {
                    view.cacheDisplay(in:view.bounds,to:rep);try? FileManager.default.createDirectory(atPath:out,withIntermediateDirectories:true)
                    try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:"\(out)/\(name)-\(dark ? "dark":"light").png"))
                }
            }
        }
        print(failures==0 ? "Options passed":"Options FAILED");exit(failures==0 ? 0:1)
    }
}
