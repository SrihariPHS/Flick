import AppKit
import SwiftUI
/// The guide's card and outline: always on screen, never over the thing it points at, and following a real window.
@main struct CoachTest {
    nonisolated(unsafe) static var failures=0
    static func check(_ ok:Bool,_ name:String,_ detail:String=""){print(ok ? "  ok  ":"FAIL  ",name,ok ? "":detail);if !ok {failures+=1}}
    static func wait(_ s:Double){RunLoop.main.run(until:Date()+s)}
    static func main(){
        setvbuf(stdout,nil,_IOLBF,0);_=NSApplication.shared;NSApp.setActivationPolicy(.accessory)
        places();words()
        if CommandLine.arguments.count>1 {real(CommandLine.arguments[1])}
        print(failures==0 ? "Coach passed":"\(failures) failed");exit(failures==0 ? 0:1)
    }
    static func places(){
        print("Where the card goes")
        var tried=0,off=0,over=0,onPill=0
        for area in [CGRect(x:10,y:40,width:1260,height:720),CGRect(x:10,y:40,width:1900,height:1000),CGRect(x:10,y:40,width:1004,height:690)] {
            let pill=CGRect(x:area.midX-180,y:area.maxY-60,width:360,height:52)
            for size in [Coach.size("Click Insert","",""),Coach.size("Click Export as PDF…","This makes a copy anyone can open, on any computer or phone, and leaves yours as it is.","It’s the outlined one.")] {
                for x in stride(from:area.minX,through:area.maxX-30,by:47) {for y in stride(from:area.minY-36,through:area.maxY-24,by:41) {for (w,h) in [(30.0,24.0),(180,30),(420,260)] {for menu in [false,true] {
                    let b=CGRect(x:x,y:y,width:w,height:h),(r,_)=Coach.spot(b,size,in:area,clear:pill,menu:menu);tried+=1
                    if !area.insetBy(dx:-1.5,dy:-1.5).contains(r) {off+=1}
                    if r.intersects(b) {over+=1}
                    if r.intersects(pill) {onPill+=1}
                }}}}
            }
        }
        check(off==0,"always on the screen","\(off) of \(tried)");check(over==0,"never over what it points at","\(over) of \(tried)")
        check(Double(onPill)/Double(tried)<0.01,"keeps off the pill where there is room","\(onPill) of \(tried)")
        let whole=CGRect(x:0,y:0,width:1280,height:800),r=Coach.spot(whole,Coach.size("Look here","",""),in:CGRect(x:10,y:40,width:1260,height:720),clear:nil,menu:false)
        check(r.1 == .none && r.0.minX>600,"something as big as the screen gets a corner","\(r)")
        let m=Coach.spot(CGRect(x:60,y:200,width:220,height:22),CGSize(width:300,height:110),in:CGRect(x:10,y:40,width:1260,height:720),clear:nil,menu:true)
        check(m.1 == .left,"beside a menu, not over the rest of it","\(m)")
    }
    static func words(){
        print("What it says")
        var s=Coach.Step(text:"Click Insert: charts live here");check(s.parts.act=="Click Insert" && s.parts.why=="Charts live here","what, then why","\(s.parts)")
        s.text="Type the name";check(s.parts.act=="Type the name" && s.parts.why.isEmpty,"just what")
        s.text="Open the page at 10:30";check(s.parts.why.isEmpty,"a time is not a reason","\(s.parts)")
        let small=Coach.size("Click Insert","","").height,tall=Coach.size("Click Insert",String(repeating:"long words here ",count:12),"").height
        check(tall>small+40 && small<100,"grows with its words","\(small) \(tall)")
    }
    static func real(_ fixture:String){
        guard AXIsProcessTrusted() else{print("SKIP  a real window: no Accessibility here");return}
        let child=Process(),i=Pipe(),o=Pipe();child.executableURL=URL(fileURLWithPath:fixture);child.standardInput=i;child.standardOutput=o;try! child.run();defer{child.terminate()}
        func ask(_ s:String)->[CGFloat] {
            i.fileHandleForWriting.write(Data((s+"\n").utf8));var d=Data();while d.last != 10 {d.append(o.fileHandleForReading.availableData)}
            return String(decoding:d,as:UTF8.self).split(separator:" ").dropFirst().compactMap{Double($0.trimmingCharacters(in:.newlines))}.map{CGFloat($0)}
        }
        print("On a real window");wait(1)
        let a=Agent(),c=Coach.shared;a.busy=true
        func box(_ p:[CGFloat])->[Double] {[Double(p[0]),Double(p[1]),180,30]}
        func near(_ p:[CGFloat])->Bool {abs(c.box.minX+4-p[0])<2.5 && abs(c.box.minY+4-p[1])<2.5}
        var at=ask("scroll 0");wait(0.3)
        c.show(["box":box(at),"text":"Click Row 0: it opens the first one","step":1,"kind":"click","app":"Fixture"],for:a);wait(0.8)
        check(c.showing && c.here && near(at),"outlines the control","\(c.box) \(at)")
        if CommandLine.arguments.count>2 {shoot(CommandLine.arguments[2]+"/step.png")}
        at=ask("move 50 40");wait(0.8);check(near(at),"follows its window","\(c.box) \(at)")
        at=ask("scroll 60");wait(0.8);check(near(at),"follows a scroll","\(c.box) \(at)")
        _=ask("cover");wait(1.5);check(!c.here,"steps aside when something covers it");_=ask("uncover");wait(1);check(c.here && near(at),"and comes back","\(c.box) \(at) in front: \(Follow.top(at:CGPoint(x:at[0]+90,y:at[1]+15),Follow.windows()).map{NSRunningApplication(processIdentifier:$0.pid)?.localizedName ?? "?"} ?? "none")")
        a.parked=true;c.fold(for:a);check(!c.showing,"goes with its Flick");a.parked=false;c.unfold(for:a);wait(0.4);check(c.showing && near(at),"and returns with it")
        c.nudge("It’s the outlined one.",for:a);check(c.hint != "","says so when they miss")
        let other=Agent();c.clear(for:other);check(c.showing,"another Flick can’t take it away");c.clear(for:a);check(!c.showing,"goes when the task ends")
    }
    static func shoot(_ path:String){
        // The panels are hidden from ordinary pictures on purpose, so the card draws itself.
        let host=NSHostingView(rootView:CoachCard(c:Coach.shared).environment(\.colorScheme,.dark));host.sizingOptions=[];let s=Coach.size("Click Row 0","It opens the first one","")
        host.frame=CGRect(origin:.zero,size:s);let w=NSWindow(contentRect:host.frame,styleMask:.borderless,backing:.buffered,defer:false);w.backgroundColor = .clear;w.contentView=host;host.layoutSubtreeIfNeeded();wait(0.3)
        if let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds) {host.cacheDisplay(in:host.bounds,to:rep);try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path))}
    }
}
