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
    @MainActor static func check(_ ok:Bool,_ what:String){print(ok ? "  ok  ":"  FAIL",what);if !ok {failures+=1}}
    /// What is in the open Flick's place: how many bright dots right of its mark, and whether glass reaches its middle.
    @MainActor static func open(_ file:String)->(words:Int,wide:Bool)? {
        guard let data=try? Data(contentsOf:URL(fileURLWithPath:file)),let picture=NSBitmapImageRep(data:data) else{return nil}
        let flock=controller.flock,window=controller.pill.frame.width,scale=CGFloat(picture.pixelsWide)/window
        let after=flock.all.drop{$0 !== flock.active}.dropFirst().count
        let left=window-ActivityPanel.plus-Pill.margin-CGFloat(after)*(Pill.gap+WaitingFlick.width)-Pill.width
        func light(_ x:CGFloat,_ y:CGFloat)->CGFloat {
            guard let c=picture.colorAt(x:Int(x*scale),y:Int(y*scale))?.usingColorSpace(.deviceRGB) else{return 0}
            return (c.redComponent+c.greenComponent+c.blueComponent)/3*c.alphaComponent
        }
        var words=0
        for x in stride(from:left+46,to:left+Pill.width-8,by:1) {for y in stride(from:Pill.margin+10,to:Pill.margin+Pill.row-8,by:1) where light(x,y)>0.45 {words+=1}}
        return (words,light(left+Pill.width/2,Pill.margin+Pill.row/2)>0.05)
    }
    @MainActor static func seen(_ name:String,small:Bool?=false){
        let keep=ProcessInfo.processInfo.environment["PAIR_SHOTS"],file=(keep ?? NSTemporaryDirectory())+"/"+name+".png"
        let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture");p.arguments=["-x","-o","-l\(controller.pill.windowNumber)",file];try? p.run();p.waitUntilExit()
        // nil: a picture taken in the middle of a movement, or of one Flick alone.
        if let small {
            if let now=open(file) {
                if small {check(!now.wide,name+": at rest, the open one is small")}
                else {check(now.wide && now.words>20,name+": the open one shows its words or its field (\(now.words))")}
            } else {check(false,name+": no picture")}
        }
        if keep==nil {try? FileManager.default.removeItem(atPath:file)}
        print("  ·   ",name,"open:",controller.flock.number(controller.a),"of",controller.flock.all.count,"| reply:",controller.a.reply.prefix(30),"| outcome:",controller.a.outcome,"| rest:",controller.a.atRest)
    }
    @MainActor static func main(){
        setvbuf(stdout,nil,_IOLBF,0)
        app.setActivationPolicy(.accessory);app.finishLaunching()
        app.appearance=NSAppearance(named:.darkAqua)
        controller.dressPill();app.delegate=nil
        let a=controller.a;a.ready=true;a.privateMode=true
        func done(_ f:Agent,_ words:String="Done."){f.question="next";f.busy=false;f.failed=false;f.answer=words;f.outcome="verified";f.started=Date();f.clearDone()}
        controller.show();pump(0.8);seen("01-one",small:nil)
        done(a);pump(0.5);seen("02-done",small:nil)
        controller.addFlick();pump(0.12);seen("03-adding",small:nil);pump(0.9);seen("04-added")
        let b=controller.a
        controller.turn(to:a);pump(0.12);seen("05-turning",small:nil);pump(0.9);seen("06-back-on-the-first")
        pump(2.2);seen("07-first-later")
        done(a);pump(0.1);seen("08-done-again");pump(0.6);seen("09-done-again-later");pump(2);seen("10-cleared")
        controller.turn(to:b);pump(0.05);controller.turn(to:a);pump(0.9);seen("11-swapped-fast")
        a.busy=true;a.status="Clicking";pump(0.5);seen("12-working");controller.turn(to:b);pump(0.3);done(a);pump(0.05);controller.turn(to:a);pump(0.9);seen("13-done-while-swapped")
        pump(2.5);seen("14-later")
        controller.pill.giveBackKeys();a.pillKey=false;b.pillKey=false;pump(0.6);seen("15-keys-given-back",small:true)
        done(a);pump(0.8);seen("16-done-without-keys",small:true);pump(2.4);seen("17-cleared-without-keys",small:true)
        controller.closeFlick(b);pump(0.15);seen("18-closing",small:nil);pump(0.8);seen("19-alone",small:nil)
        exit(failures==0 ? 0:1)
    }
}
