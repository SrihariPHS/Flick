import SwiftUI
import AppKit

/// Two Flicks side by side: whichever one is open must show its words and its buttons, however fast they are swapped.
/// It presses nothing and moves nothing. PAIR_SHOTS=folder keeps the pictures.
@main struct PairTest {
    nonisolated(unsafe) static var failures=0
    @MainActor static func pump(_ s:Double){
        let end=Date()+s
        while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.02),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}
    }
    @MainActor static func seen(_ name:String){
        if let to=ProcessInfo.processInfo.environment["PAIR_SHOTS"] {
            let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture");p.arguments=["-x","-o","-l\(controller.pill.windowNumber)",to+"/"+name+".png"];try? p.run();p.waitUntilExit()
        }
        print("  ·   ",name,"open:",controller.flock.number(controller.a),"of",controller.flock.all.count,"| reply:",controller.a.reply.prefix(30),"| outcome:",controller.a.outcome,"| rest:",controller.a.atRest)
    }
    @MainActor static func main(){
        setvbuf(stdout,nil,_IOLBF,0)
        app.setActivationPolicy(.accessory);app.finishLaunching()
        app.appearance=NSAppearance(named:.darkAqua)
        controller.dressPill();app.delegate=nil
        let a=controller.a;a.ready=true;a.privateMode=true
        func done(_ f:Agent,_ words:String="Done."){f.question="next";f.busy=false;f.failed=false;f.answer=words;f.outcome="verified";f.started=Date();f.clearDone()}
        controller.show();pump(0.8);seen("01-one")
        done(a);pump(0.5);seen("02-done")
        controller.addFlick();pump(0.12);seen("03-adding");pump(0.9);seen("04-added")
        let b=controller.a
        controller.turn(to:a);pump(0.12);seen("05-turning");pump(0.9);seen("06-back-on-the-first")
        pump(2.2);seen("07-first-later")
        done(a);pump(0.1);seen("08-done-again");pump(0.6);seen("09-done-again-later");pump(2);seen("10-cleared")
        controller.turn(to:b);pump(0.05);controller.turn(to:a);pump(0.9);seen("11-swapped-fast")
        a.busy=true;a.status="Clicking";pump(0.5);seen("12-working");controller.turn(to:b);pump(0.3);done(a);pump(0.05);controller.turn(to:a);pump(0.9);seen("13-done-while-swapped")
        pump(2.5);seen("14-later")
        controller.pill.giveBackKeys();a.pillKey=false;b.pillKey=false;pump(0.6);seen("15-keys-given-back")
        done(a);pump(0.8);seen("16-done-without-keys");pump(2.4);seen("17-cleared-without-keys")
        controller.closeFlick(b);pump(0.15);seen("18-closing");pump(0.8);seen("19-alone")
        exit(failures==0 ? 0:1)
    }
}
