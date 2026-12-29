import AppKit
/// Notes stay with what they are about: scrolled, moved, redrawn, covered, panned and zoomed.
@main struct FollowTest {
    nonisolated(unsafe) static var failures=0
    static func check(_ ok:Bool,_ name:String,_ detail:String=""){print(ok ? "  ok  ":"FAIL  ",name,detail);if !ok {failures+=1}}
    static func main(){
        setvbuf(stdout,nil,_IOLBF,0)
        _=NSApplication.shared
        compare();pretend()
        let child=Process(),i=Pipe(),o=Pipe();child.executableURL=URL(fileURLWithPath:CommandLine.arguments[1]);child.standardInput=i;child.standardOutput=o
        try! child.run();defer{child.terminate()}
        func ask(_ s:String)->[CGFloat] {
            i.fileHandleForWriting.write(Data((s+"\n").utf8));var d=Data()
            while d.last != 10 {d.append(o.fileHandleForReading.availableData)}
            return String(decoding:d,as:UTF8.self).split(separator:" ").dropFirst().compactMap{Double($0.trimmingCharacters(in:.newlines))}.map{CGFloat($0)}
        }
        func wait(_ s:Double){RunLoop.main.run(until:Date()+s)}
        wait(1.2)
        guard AXIsProcessTrusted(),(CGSessionCopyCurrentDictionary() as? [String:Any])?["CGSSessionScreenIsLocked"]==nil else{print("SKIP  real windows: the Mac is locked, or there is no Accessibility here");print(failures==0 ? "Follow passed":"\(failures) failed");child.terminate();exit(failures==0 ? 0:1)}
        var where_=ask("scroll 0");wait(0.4)
        var spots=[Int:Follow.Spot](),closed=[Int](),moves=0
        let f=Follow();f.begin(report:{moves+=1;spots.merge($0){$1}},closed:{closed+=$0})
        func box(_ n:Int)->CGRect? {if case .at(let r)?=spots[n] {return r};return nil}
        func near(_ n:Int,_ x:CGFloat,_ y:CGFloat,_ by:CGFloat=1.5)->Bool {guard let r=box(n) else{return false};return abs(r.minX-x)<=by && abs(r.minY-y)<=by}
        print("A button in a list")
        f.hold(1,CGRect(x:where_[0],y:where_[1],width:180,height:30));wait(0.6)
        check(near(1,where_[0],where_[1]),"starts on it","\(spots[1] as Any)")
        where_=ask("scroll 90");f.stir();wait(0.3);check(near(1,where_[0],where_[1]),"scrolls with it","\(spots[1] as Any) \(where_)")
        _=ask("scroll 900");f.stir();wait(0.7);check(spots[1] == .away,"scrolled out of view, it steps aside","\(spots[1] as Any)")
        where_=ask("scroll 40");f.stir();wait(0.7);check(near(1,where_[0],where_[1]),"and comes back","\(spots[1] as Any)")
        where_=ask("move 60 -30");wait(0.6);check(near(1,where_[0],where_[1]),"follows its window","\(spots[1] as Any)")
        where_=ask("renew");wait(1.4);check(near(1,where_[0],where_[1]),"finds it again when the page is redrawn","\(spots[1] as Any)")
        _=ask("cover");wait(0.7);check(spots[1] == .behind,"hides under another window","\(spots[1] as Any)")
        _=ask("uncover");wait(0.7);check(near(1,where_[0],where_[1]),"and shows again","\(spots[1] as Any)")
        moves=0;wait(1);check(moves==0,"says nothing while nothing moves","\(moves)")
        print("A place on a map")
        if !CGPreflightScreenCaptureAccess() {print("SKIP  no Screen Recording here")} else {
            let here=CGRect(x:where_[2]+340,y:where_[3]+250,width:50,height:40)
            f.hold(2,here);wait(1.5);check(near(2,here.minX,here.minY),"starts on it","\(spots[2] as Any)")
            _=ask("pan 90 60");f.stir(at:CGPoint(x:here.midX,y:here.midY));wait(0.1);check(spots[2] == .moving,"waits while it moves","\(spots[2] as Any)")
            wait(1.6);check(near(2,here.minX-90,here.minY-60,4),"goes with the map","\(spots[2] as Any) want \(here.minX-90),\(here.minY-60)")
            _=ask("zoom 1.5");f.stir(at:CGPoint(x:here.midX,y:here.midY));wait(2.6)
            let c=CGPoint(x:where_[2]+300,y:where_[3]+280),want=CGPoint(x:c.x+(here.minX-90-c.x)*1.5,y:c.y+(here.minY-60-c.y)*1.5)
            check(near(2,want.x,want.y,9),"and with its zoom","\(spots[2] as Any) want \(want)")
            _=ask("zoom 1");_=ask("pan 700 700");f.stir(at:CGPoint(x:here.midX,y:here.midY),rolling:true);wait(2.6);check(spots[2] == .away,"off the map, it steps aside","\(spots[2] as Any)")
            _=ask("pan -790 -760");f.stir(at:CGPoint(x:here.midX,y:here.midY));wait(2.6);check(near(2,here.minX,here.minY,4),"and comes back","\(spots[2] as Any)")
        }
        _=ask("close");wait(1.2);check(closed.contains(1),"closing the window ends its notes","\(closed)")
        f.stop();_=i.fileHandleForWriting;child.terminate()
        print(failures==0 ? "Follow passed":"\(failures) failed");exit(failures==0 ? 0:1)
    }
    /// A desktop made of numbers, so the following can be checked anywhere, also behind the lock screen.
    final class Desk:Follow.World {
        let lock=NSLock()
        var frame=CGRect(x:100,y:100,width:900,height:600),scroll:CGFloat=0,covered=false,busy=false,tip=false,open=true,otherTab=false,version=0,map=Follow.Shift(),other=false,pictures=0
        /// 1 a button, 2 its scroll area, 3 a map, 4 the window. A redrawn page has new names for the same things.
        func name(_ n:Int)->AXUIElement {AXUIElementCreateApplication(pid_t(700_000+n+(n==1 ? version*10:0)))}
        func number(_ e:AXUIElement)->(Int,Int) {var p=pid_t(0);AXUIElementGetPid(e,&p);let n=Int(p)-700_000;return (n%10,n/10)}
        var button:CGRect {CGRect(x:frame.minX+20,y:frame.minY+210-scroll,width:180,height:30)}
        func use<T>(_ f:()->T)->T {lock.lock();defer{lock.unlock()};return f()}
        override func windows()->[Follow.Window] {use{(covered ? [Follow.Window(id:9,pid:2,frame:frame)]:[])+(tip ? [Follow.Window(id:8,pid:1,frame:button.insetBy(dx:-10,dy:-10))]:[])+(open ? [Follow.Window(id:1,pid:1,frame:frame)]:[])}}
        override func exists(_ id:CGWindowID)->Bool {use{open}}
        override func hit(_ p:CGPoint,_ pid:pid_t)->AXUIElement? {use{
            if busy {return nil}
            if otherTab {return name(4)}
            if p.x>frame.minX+300 {return name(3)}
            return button.contains(p) ? name(1):name(2)
        }}
        override func parent(_ e:AXUIElement)->AXUIElement? {use{switch number(e).0 {case 1:return name(2);case 2,3:return name(4);default:return nil}}}
        override func frame(_ e:AXUIElement)->CGRect? {use{
            let (n,v)=number(e)
            switch n {
            case 1:return v==version && !busy ? button:nil
            case 2:return CGRect(x:frame.minX,y:frame.minY+30,width:300,height:570)
            case 3:return CGRect(x:frame.minX+300,y:frame.minY+30,width:600,height:570)
            default:return frame
            }
        }}
        override func text(_ e:AXUIElement,_ key:String)->String {
            let n=number(e).0
            if key==kAXRoleAttribute {return ["","AXButton","AXScrollArea","AXImage","AXWindow"][min(n,4)]}
            return key==kAXTitleAttribute && n==1 ? "Row 5":""
        }
        override var canSee:Bool {true}
        override func picture(_ w:Follow.Window,_ done:@escaping(Picture?)->Void){let (m,o)=use{pictures+=1;return (map,other)};done(FollowTest.scene(m.x,m.y,m.scale,o ? 977:11,size:CGSize(width:900,height:600)))}
    }
    static func pretend(){
        let d=Desk(),f=Follow(d);var spots=[Int:Follow.Spot](),closed=[Int](),moves=0
        f.begin(report:{moves+=1;spots.merge($0){$1}},closed:{closed+=$0})
        func then(_ s:Double=0.35,_ change:()->Void={}){d.use(change);RunLoop.main.run(until:Date()+s)}
        func on(_ n:Int,_ r:CGRect,_ by:CGFloat=1)->Bool {if case .at(let b)?=spots[n] {return abs(b.minX-r.minX)<=by && abs(b.minY-r.minY)<=by && abs(b.width-r.width)<=by*2};return false}
        print("A button in a list, pretend")
        f.hold(1,d.button);then();check(on(1,d.button),"starts on it","\(spots)")
        then(0.2){d.scroll=90};f.stir();then(0.15);check(on(1,d.button),"scrolls with it","\(spots)")
        then(0.2){d.scroll=0};f.stir();then(0.1)
        var worst=0.0;for i in 0..<40 {d.use{d.scroll=CGFloat(i*4)};f.stir();RunLoop.main.run(until:Date()+0.02);if case .at(let b)?=spots[1] {worst=max(worst,abs(b.minY-d.button.minY))}}
        check(worst<=13,"keeps up while it scrolls","\(worst) points behind at most")
        then(0.7){d.scroll=230};check(spots[1] == .away,"scrolled out of view, it steps aside","\(spots)")
        then(0.7){d.scroll=40};check(on(1,d.button),"and comes back","\(spots)")
        then(0.7){d.frame.origin=CGPoint(x:260,y:60)};check(on(1,d.button),"follows its window","\(spots)")
        then(1){d.version+=1};check(on(1,d.button),"finds it again when the page is redrawn","\(spots)")
        then(1){d.scroll=70};check(on(1,d.button),"and still follows it","\(spots)")
        then(1.1){d.otherTab=true};check(spots[1] == .away,"hides on another tab","\(spots)")
        then(1.1){d.otherTab=false};check(on(1,d.button),"and is there when you come back","\(spots)")
        then(0.7){d.covered=true};check(spots[1] == .behind,"hides under another window","\(spots)")
        then(0.7){d.covered=false};check(on(1,d.button),"and shows again","\(spots)")
        moves=0;then(1);check(moves==0,"says nothing while nothing moves","\(moves)")
        func hidden(_ s:Double,_ change:()->Void)->Bool {
            d.use(change);let end=Date()+s;var gone=false
            while Date()<end {RunLoop.main.run(until:Date()+0.02);if spots[1] == .away || spots[1] == .behind {gone=true}}
            return gone
        }
        check(!hidden(0.7){d.busy=true},"stays while the page is too busy to answer","\(spots)")
        d.use{d.busy=false};f.stir()
        var blinked=0;for i in 0..<60 {d.use{d.scroll=70+CGFloat(i);d.busy=i%5<2};f.stir();RunLoop.main.run(until:Date()+0.02);if spots[1] == .away {blinked+=1}}
        check(blinked==0,"never blinks while it scrolls through that","\(blinked)")
        then(0.4){d.busy=false;d.scroll=70}
        check(!hidden(0.1){d.covered=true},"something only passing over it changes nothing","\(spots)");d.use{d.covered=false};f.stir();then(0.3)
        check(!hidden(0.9){d.tip=true},"nor does a tip of the same app","\(spots)");then(0.3){d.tip=false}
        check(hidden(2){d.busy=true},"but gone for good, it goes","\(spots)");then(1){d.busy=false};check(on(1,d.button),"and comes back","\(spots)")
        print("A place on a map, pretend")
        let here=CGRect(x:d.frame.minX+560,y:d.frame.minY+290,width:50,height:40),p=CGPoint(x:here.midX,y:here.midY)
        func moved()->CGRect {let m=d.map,x=here.minX-d.frame.minX,y=here.minY-d.frame.minY;return CGRect(x:d.frame.minX+m.scale*x+m.x,y:d.frame.minY+m.scale*y+m.y,width:50*m.scale,height:40*m.scale)}
        f.hold(2,here);then(0.6);check(on(2,here),"starts on it","\(spots)")
        d.use{d.map.x = -90;d.map.y=60};f.stir(at:p);then(0.1);check(spots[2] == .moving,"waits while it moves","\(spots)")
        then(0.9);check(on(2,moved(),4),"goes with the map","\(spots) want \(moved())")
        d.use{d.map=Follow.Shift(scale:1.41,x:-260,y:-110)};f.stir(at:p);then(1.6);check(on(2,moved(),8),"and with its zoom","\(spots) want \(moved())")
        d.use{d.map=Follow.Shift(scale:1,x:-2000,y:-1700)};f.stir(at:p,rolling:true);then(2.4);check(spots[2] == .away,"off the map, it steps aside","\(spots)")
        d.use{d.map=Follow.Shift()};f.stir(at:p);then(1.8);check(on(2,here,4),"and comes back","\(spots)")
        d.use{d.other=true};f.stir(at:p);then(1.8);check(on(2,here,4),"a press that changes the picture leaves the note there","\(spots)")
        f.stir(at:p,rolling:true);then(2.6);check(spots[2] == .away,"scrolled to something else, it goes","\(spots)")
        d.use{d.other=false};f.stir(at:p,rolling:true);then(1.8);check(on(2,here,4),"and is back with it","\(spots)")
        let seen=d.pictures;f.stir(at:CGPoint(x:5,y:5));then(0.8);check(d.pictures==seen,"takes no picture when something else moved","\(d.pictures-seen)")
        let set=f.kept();f.stop();spots=[:];then(0.5);check(spots.isEmpty,"stops when told");f.take(set);then(0.8);check(on(1,d.button),"and picks up where it was","\(spots)")
        then(0.8){d.open=false};check(Set(closed)==[1,2],"closing the window ends its notes","\(closed)")
        f.stop()
    }
    /// Points from the top left, half a pixel each, as a window is taken.
    static func scene(_ dx:CGFloat,_ dy:CGFloat,_ z:CGFloat,_ seed0:UInt64=11,size:CGSize=CGSize(width:1200,height:800))->Picture {
        let c=CGContext(data:nil,width:Int(size.width/2),height:Int(size.height/2),bitsPerComponent:8,bytesPerRow:0,space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(gray:0.9,alpha:1);c.fill(CGRect(x:0,y:0,width:size.width/2,height:size.height/2))
        // Points from the top left, half a pixel each, as a window is taken.
        c.translateBy(x:0,y:size.height/2);c.scaleBy(x:0.5,y:-0.5);c.translateBy(x:dx,y:dy);c.scaleBy(x:z,y:z)
        var seed=seed0;func r(_ n:Double)->Double {seed=seed &* 6364136223846793005 &+ 1442695040888963407;return Double(seed>>40).truncatingRemainder(dividingBy:n)}
        for _ in 0..<700 {c.setFillColor(gray:r(100)/110,alpha:1);c.fill(CGRect(x:r(4200)-1500,y:r(3600)-1400,width:12+r(90),height:12+r(70)))}
        return Picture(image:c.makeImage()!,size:size)
    }
    /// The comparing on its own, with pictures made here.
    static func compare(){
        print("Comparing pictures")
        let old=scene(0,0,1),spots=[CGPoint(x:600,y:400),CGPoint(x:350,y:300)]
        for (dx,dy,z) in [(0,0,1),(130,-90,1),(-220,140,1),(-260,-190,1.41),(-500,-330,2),(100,160,0.71),(-300,-60,1.26)] as [(CGFloat,CGFloat,CGFloat)] {
            let t=ProcessInfo.processInfo.systemUptime,got=Picture.match(old,scene(dx,dy,z),spots,Follow.Shift()),ms=(ProcessInfo.processInfo.systemUptime-t)*1000
            let ok=got.map{g in spots.allSatisfy{p in abs(g.scale*p.x+g.x-(z*p.x+dx))<9 && abs(g.scale*p.y+g.y-(z*p.y+dy))<9}} ?? false
            check(ok,"moved \(Int(dx)),\(Int(dy)) at \(z)×","\(got as Any) \(Int(ms)) ms")
        }
        let small=CGSize(width:900,height:600),near=scene(-90,60,1,size:small),plain=scene(0,0,1,size:small)
        check(Picture.match(plain,near,[CGPoint(x:585,y:310)],Follow.Shift()).map{abs($0.x+90)<4 && abs($0.y-60)<4}==true,"one note is enough")
        check(Picture.match(old,scene(0,0,1,99),spots,Follow.Shift())==nil,"a different page is not mistaken for it")
    }
}
