import AppKit
import Accelerate
import ScreenCaptureKit
import os

/// Keeps notes on the things they are about while those scroll, move or resize, and says when one is out of sight.
/// Controls and text are followed through Accessibility. A map, chart or game describes nothing inside itself, so there
/// the picture is compared with how it looked when the note was made. Pictures stay in memory and are never saved.
final class Follow {
    /// What it looks at. The test puts a make-believe desktop here.
    class World {
        func windows()->[Window] {Follow.windows()}
        func exists(_ id:CGWindowID)->Bool {!((CGWindowListCopyWindowInfo([.optionIncludingWindow],id) as? [[String:Any]]) ?? []).isEmpty}
        func hit(_ p:CGPoint,_ pid:pid_t)->AXUIElement? {
            let app=AXUIElementCreateApplication(pid);AXUIElementSetMessagingTimeout(app,0.2)
            var e:AXUIElement?
            guard AXUIElementCopyElementAtPosition(app,Float(p.x),Float(p.y),&e) == .success,let e else{return nil}
            AXUIElementSetMessagingTimeout(e,0.2);return e
        }
        func parent(_ e:AXUIElement)->AXUIElement? {
            guard let v=value(e,kAXParentAttribute),CFGetTypeID(v)==AXUIElementGetTypeID() else{return nil}
            let p=v as! AXUIElement;AXUIElementSetMessagingTimeout(p,0.2);return p
        }
        func frame(_ e:AXUIElement)->CGRect? {
            var list:CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e,[kAXPositionAttribute,kAXSizeAttribute] as CFArray,[],&list) == .success,let pair=list as? [AnyObject],pair.count==2,
                  CFGetTypeID(pair[0])==AXValueGetTypeID(),CFGetTypeID(pair[1])==AXValueGetTypeID() else{return nil}
            var p=CGPoint.zero,s=CGSize.zero
            guard AXValueGetValue(pair[0] as! AXValue,.cgPoint,&p),AXValueGetValue(pair[1] as! AXValue,.cgSize,&s) else{return nil}
            return CGRect(origin:p,size:s)
        }
        func text(_ e:AXUIElement,_ key:String)->String {value(e,key) as? String ?? ""}
        private func value(_ e:AXUIElement,_ key:String)->CFTypeRef? {
            var v:CFTypeRef?;return AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success ? v:nil
        }
        var canSee:Bool {CGPreflightScreenCaptureAccess()}
        func picture(_ w:Window,_ done:@escaping(Picture?)->Void){Picture.take(w,done)}
    }
    let world:World
    init(_ world:World=World()){self.world=world}
    /// `behind`: its whole window is out of sight, under another app or on another desktop.
    enum Spot:Equatable {case at(CGRect),moving,away,behind}
    struct Window:Equatable {let id:CGWindowID,pid:pid_t,frame:CGRect}
    /// What one note holds on to. Everything here belongs to the queue.
    final class Hold {
        let id:Int,box:CGRect,window:Window
        var element:AXUIElement?,start=CGRect.zero,role="",label="",clips=[AXUIElement]()
        /// The element is the thing itself, rather than something it lies inside.
        var exact=false
        /// Inside a picture that Accessibility says nothing about.
        var drawn=false
        var last:CGRect,misses=0,missing=false
        /// Since when it could not be read, or something has been lying over it. A moment of either is no reason to go.
        var unread=0.0,covered=0.0,asked=0.0,shown=false
        init(id:Int,box:CGRect,window:Window){self.id=id;self.box=box;self.window=window;last=box}
    }
    static let queue=DispatchQueue(label:"Flick.follow",qos:.userInitiated)
    private var holds=[Hold](),timer:DispatchSourceTimer?,quickUntil=0.0,quick=false,ticks=0
    private var pictures=[CGWindowID:Picture](),shift=[CGWindowID:Shift](),stirred=[CGWindowID:Double](),looking=false
    private var told=[Int:Spot](),report:([Int:Spot])->Void={_ in},closed:([Int])->Void={_ in}
    private var generation=0
    private var canSee=false
    /// How long a note stays through a page that doesn't answer, and under something that is only passing.
    static let patience=1.2,passing=0.2
    private static let log=Logger(subsystem:"local.srihari.Flick",category:"notes")
    private var rolled=[CGWindowID:Bool](),tries=[CGWindowID:Int]()

    // MARK: From the main thread

    func begin(report:@escaping([Int:Spot])->Void,closed:@escaping([Int])->Void){
        Self.queue.async{self.report=report;self.closed=closed}
    }
    /// `box` is where the note was drawn, from the top left of the main screen.
    func hold(_ id:Int,_ box:CGRect){
        Self.queue.async{
            guard let window=Self.top(at:CGPoint(x:box.midX,y:box.midY),self.world.windows()) else{return}
            let h=Hold(id:id,box:box,window:window);self.find(h)
            self.holds.removeAll{$0.id==id};self.holds.append(h);self.told[id]=nil
            if h.drawn {self.canSee=self.world.canSee;self.remember(window)}
            self.pace()
        }
    }
    func take(_ kept:[Hold]){Self.queue.async{self.holds=kept;self.told=[:];for h in kept where h.drawn {self.stirred[h.window.id]=Self.now};self.pace()}}
    /// Brings the window they are about to the front.
    func bringBack(){
        Self.queue.async{
            guard let h=self.holds.first else{return}
            var next=h.element
            for _ in 0..<40 {
                guard let e=next else{break}
                if self.world.text(e,kAXRoleAttribute)==kAXWindowRole {AXUIElementPerformAction(e,kAXRaiseAction as CFString);break}
                next=self.world.parent(e)
            }
            let pid=h.window.pid
            DispatchQueue.main.async{NSRunningApplication(processIdentifier:pid)?.activate()}
            self.quickUntil=Self.now+1;self.pace()
        }
    }
    func app(_ done:@escaping(String)->Void){
        Self.queue.async{let pid=self.holds.first?.window.pid;DispatchQueue.main.async{done(pid.flatMap{NSRunningApplication(processIdentifier:$0)?.localizedName} ?? "the other window")}}
    }
    func kept()->[Hold]{Self.queue.sync{holds}}
    func stop(){
        Self.queue.async{
            self.generation+=1;self.holds=[];self.told=[:];self.pictures=[:];self.shift=[:];self.stirred=[:];self.rolled=[:];self.tries=[:];self.timer?.cancel();self.timer=nil
        }
    }
    /// Something may have moved. Keeps up closely until it stops. `rolling`: scrolled, dragged or zoomed, so a picture can have gone elsewhere.
    func stir(at point:CGPoint?=nil,rolling:Bool=false){
        Self.queue.async{
            guard !self.holds.isEmpty else{return}
            let now=Self.now
            for w in Set(self.holds.filter(\.drawn).map(\.window.id)) {
                if let point,let frame=self.frames[w],!frame.contains(point) {continue}
                self.stirred[w]=now;self.tries[w]=0
                if rolling {self.rolled[w]=true}
            }
            self.quickUntil=now+0.5
            if !self.quick {self.pace()}
        }
    }

    // MARK: On the queue

    private static var now:Double {ProcessInfo.processInfo.systemUptime}
    private var frames=[CGWindowID:CGRect]()
    private func pace(){
        guard !holds.isEmpty else{timer?.cancel();timer=nil;return}
        quick=Self.now<quickUntil
        timer?.cancel()
        let t=DispatchSource.makeTimerSource(queue:Self.queue)
        t.schedule(deadline:.now(),repeating:quick ? 1/60.0:0.25,leeway:.milliseconds(quick ? 1:40))
        t.setEventHandler{[weak self] in self?.tick()};timer=t;t.resume()
    }
    private func tick(){
        ticks+=1
        if quick != (Self.now<quickUntil) {pace();return}
        let rows=world.windows();frames=Dictionary(rows.map{($0.id,$0.frame)},uniquingKeysWith:{a,_ in a})
        var next=[Int:Spot](),gone=[Int]()
        for h in holds {
            guard let frame=frames[h.window.id] else {
                if !quick && !world.exists(h.window.id) {gone.append(h.id)} else {next[h.id]=hide(h,"window not on this screen",.behind)}
                continue
            }
            next[h.id]=place(h,frame,rows)
            if next[h.id] != .away,next[h.id] != .behind {h.shown=true}
        }
        if !gone.isEmpty {holds.removeAll{gone.contains($0.id)};let list=gone,f=closed;DispatchQueue.main.async{f(list)};pace()}
        let changed=next.filter{told[$0.key] != $0.value}
        if !changed.isEmpty {
            told.merge(changed){$1}
            let f=report;DispatchQueue.main.async{f(changed)}
        }
        look()
    }
    private func hide(_ h:Hold,_ why:String,_ spot:Spot = .away)->Spot {
        if h.shown {h.shown=false;Self.log.notice("note \(h.id) hidden: \(why,privacy:.public)")}
        return spot
    }
    private func place(_ h:Hold,_ frame:CGRect,_ rows:[Window])->Spot {
        var box=h.last,clip=frame
        let carried=CGVector(dx:frame.minX-h.window.frame.minX,dy:frame.minY-h.window.frame.minY)
        if h.drawn {
            if stirred[h.window.id] != nil && canSee && pictures[h.window.id] != nil {return .moving}
            let s=shift[h.window.id] ?? Shift()
            if s.lost {return hide(h,"its place in the picture is gone")}
            // The picture's own movement is measured inside its window.
            let from=h.window.frame.origin
            box=CGRect(x:frame.minX+s.scale*(h.box.minX-from.x)+s.x,y:frame.minY+s.scale*(h.box.minY-from.y)+s.y,width:h.box.width*s.scale,height:h.box.height*s.scale)
            h.last=box
        } else if let element=h.element {
            if let now=world.frame(element) {
                h.missing=false;h.unread=0
                if h.exact {
                    let left=h.box.minX-h.start.minX,top=h.box.minY-h.start.minY
                    box=CGRect(x:now.minX+left,y:now.minY+top,width:now.width+h.box.width-h.start.width,height:now.height+h.box.height-h.start.height)
                } else {box=h.box.offsetBy(dx:now.minX-h.start.minX,dy:now.minY-h.start.minY)}
                h.last=box
            } else {
                // A page that is busy scrolling, or being drawn again, doesn't answer for a moment. The note waits where it is.
                h.missing=true
                if h.unread==0 {h.unread=Self.now}
                if Self.now-h.asked>0.2 {h.asked=Self.now;again(h)}
                if h.missing {return h.shown && Self.now-h.unread<Self.patience ? .at(h.last):hide(h,"the page no longer has it")}
                h.unread=0;box=h.last
            }
            for c in h.clips {if let r=world.frame(c) {clip=clip.intersection(r)}}
        } else {box=h.box.offsetBy(dx:carried.dx,dy:carried.dy);h.last=box}
        let middle=CGPoint(x:box.midX,y:box.midY)
        // Wider to leave than to come back, so a note at the edge doesn't blink.
        let edge:CGFloat=h.shown ? -8:-1
        guard box.width>1,box.height>1,!clip.isNull,clip.insetBy(dx:edge,dy:edge).contains(middle) else{return hide(h,"scrolled out of sight")}
        if Self.over(h,middle,frame,rows) {
            if h.covered==0 {h.covered=Self.now}
            guard h.shown,Self.now-h.covered<Self.passing else{return hide(h,"another window is over it",.behind)}
            quickUntil=max(quickUntil,h.covered+Self.passing+0.05)
        } else {h.covered=0}
        // Another tab, a sheet or a sticky header can lie over it inside the same window.
        if !quick,!h.drawn,let element=h.element {
            switch shows(element,at:middle,h.window.pid) {
            case true?:h.misses=0
            case false?:h.misses+=1
            case nil:break   // No answer says nothing.
            }
            if h.misses>1 {again(h)}
            if h.misses>2 || h.misses>0 && !h.shown {return hide(h,"something in its window is over it")}
        }
        return .at(box)
    }
    /// The page was drawn again, or you came back to it: the same thing, under a new name.
    private func again(_ h:Hold){
        let fresh=Hold(id:h.id,box:h.last,window:h.window);find(fresh)
        guard let element=fresh.element,fresh.role==h.role,fresh.label==h.label,fresh.exact==h.exact,!fresh.drawn,
              !h.label.isEmpty || Self.alike(fresh.start,h.last)>0.9 else{return}
        // Measured from where it was first drawn, so small differences never add up.
        h.start=h.exact ? h.start:CGRect(origin:CGPoint(x:h.box.minX+fresh.start.minX-h.last.minX,y:h.box.minY+fresh.start.minY-h.last.minY),size:fresh.start.size)
        h.element=element;h.clips=fresh.clips;h.misses=0;h.missing=false
    }

    // MARK: Windows and controls

    static func windows()->[Window] {
        let me=ProcessInfo.processInfo.processIdentifier
        return ((CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]]) ?? []).compactMap{row in
            guard row[kCGWindowLayer as String] as? Int==0,(row[kCGWindowAlpha as String] as? Double ?? 1)>0.05,
                  let pid=row[kCGWindowOwnerPID as String] as? pid_t,pid != me,let id=row[kCGWindowNumber as String] as? CGWindowID,
                  let bounds=row[kCGWindowBounds as String] as? NSDictionary,let frame=CGRect(dictionaryRepresentation:bounds),frame.width>30,frame.height>30 else{return nil}
            return Window(id:id,pid:pid,frame:frame)
        }
    }
    /// Whether another window lies over it. A tip, a menu or a small bubble of the same app doesn't count.
    private static func over(_ h:Hold,_ p:CGPoint,_ frame:CGRect,_ rows:[Window])->Bool {
        for w in rows where w.frame.contains(p) {
            if w.id==h.window.id {return false}
            if w.pid != h.window.pid || w.frame.width*w.frame.height>frame.width*frame.height*0.3 {return true}
        }
        return true
    }
    static func top(at p:CGPoint,_ rows:[Window])->Window? {rows.first{$0.frame.contains(p)}}
    static func alike(_ a:CGRect,_ b:CGRect)->CGFloat {
        let i=a.intersection(b);guard !i.isNull else{return 0}
        let n=i.width*i.height;return n/max(1,a.width*a.height+b.width*b.height-n)
    }
    private func shows(_ e:AXUIElement,at p:CGPoint,_ pid:pid_t)->Bool? {
        guard let first=world.hit(p,pid) else{return nil}
        var next:AXUIElement?=first
        for _ in 0..<12 {guard let now=next else{return false};if CFEqual(now,e) {return true};next=world.parent(now)}
        return false
    }
    private func find(_ h:Hold){
        guard let first=world.hit(CGPoint(x:h.box.midX,y:h.box.midY),h.window.pid),let around=world.frame(first) else{return}
        var best:(AXUIElement,CGRect,CGFloat)=(first,around,Self.alike(around,h.box)),next=world.parent(first)
        for depth in 0..<24 {
            guard let e=next else{break}
            let role=world.text(e,kAXRoleAttribute)
            guard !["",kAXWindowRole,kAXApplicationRole].contains(role) else{break}
            if role==kAXScrollAreaRole {h.clips.append(e)}
            if depth<9,let f=world.frame(e) {let n=Self.alike(f,h.box);if n>best.2+0.02 {best=(e,f,n)}}
            next=world.parent(e)
        }
        h.exact=best.2>0.55
        if !h.exact {best=(first,around,0)}
        h.element=best.0;h.start=best.1
        h.role=world.text(best.0,kAXRoleAttribute)
        for key in [kAXTitleAttribute,kAXDescriptionAttribute,kAXValueAttribute] where h.label.isEmpty {h.label=String(world.text(best.0,key).prefix(80))}
        // A small box inside something large that doesn't say what is in it.
        h.drawn = !h.exact && around.width*around.height>max(40_000,6*h.box.width*h.box.height)
    }

    // MARK: Pictures

    struct Shift {var scale:CGFloat=1,x:CGFloat=0,y:CGFloat=0,lost=false}
    private func remember(_ w:Window){
        guard pictures[w.id]==nil,canSee else{return}
        let ticket=generation
        world.picture(w){p in Self.queue.async{if self.generation==ticket,self.pictures[w.id]==nil,let p {self.pictures[w.id]=p}}}
    }
    private func look(){
        guard !looking,let (id,when)=stirred.first,let frame=frames[id] else{return}
        let mine=holds.filter{$0.drawn && $0.window.id==id}
        guard let old=pictures[id],let window=mine.first?.window else{stirred[id]=nil;return}
        // While it is still moving there is nothing to line up with.
        guard Self.now-when>0.22 else{quickUntil=max(quickUntil,Self.now+0.1);return}
        looking=true
        let ticket=generation,before=shift[id] ?? Shift()
        let spots=mine.map{CGPoint(x:$0.box.midX-window.frame.minX,y:$0.box.midY-window.frame.minY)}
        world.picture(Window(id:id,pid:window.pid,frame:frame)){p in Self.queue.async{
            self.looking=false
            guard self.generation==ticket else{return}
            guard self.stirred[id]==when else{return}   // It moved again meanwhile.
            self.stirred[id]=nil
            guard let p else{return}
            if let found=Picture.match(old,p,spots,before) {self.shift[id]=found;self.rolled[id]=nil}
            else if self.rolled[id]==true || before.lost {
                // Still loading, or on its way somewhere: another look before it is given up.
                let n=self.tries[id] ?? 0;self.tries[id]=n+1
                if n<2 {Self.queue.asyncAfter(deadline:.now()+0.5){if self.generation==ticket,self.stirred[id]==nil,self.tries[id]==n+1 {self.stirred[id]=Self.now-0.2;self.quickUntil=Self.now+0.5;self.pace()}}}
                if n>0 || before.lost {self.shift[id]=Shift(scale:before.scale,x:before.x,y:before.y,lost:true)}
            }
            // Pressed or typed only: what it shows has changed, not where it is.
            self.tick()
        }}
    }
}

/// A window in shades of grey, small enough to compare quickly.
struct Picture {
    let image:CGImage,size:CGSize
    static func take(_ w:Follow.Window,_ done:@escaping(Picture?)->Void){
        Task.detached(priority:.userInitiated){
            guard let content=try? await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true),
                  let window=content.windows.first(where:{$0.windowID==w.id}) else{done(nil);return}
            let c=SCStreamConfiguration();c.width=Int(w.frame.width/2);c.height=Int(w.frame.height/2);c.showsCursor=false;c.ignoreShadowsSingleWindow=true
            let image=try? await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:c)
            done(image.map{Picture(image:$0,size:w.frame.size)})
        }
    }
    struct Grey {
        let w:Int,h:Int,v:[Float]
        func patch(_ x:Int,_ y:Int,_ n:Int)->[Float]? {
            guard x>=0,y>=0,x+n<=w,y+n<=h else{return nil}
            var out=[Float]();out.reserveCapacity(n*n)
            for r in 0..<n {out+=v[((y+r)*w+x)..<((y+r)*w+x+n)]}
            return out
        }
    }
    /// The picture with `k` pixels to each point.
    func grey(_ k:CGFloat)->Grey? {
        let w=Int((size.width*k).rounded()),h=Int((size.height*k).rounded())
        guard w>8,h>8,w*h<9_000_000 else{return nil}
        var bytes=[UInt8](repeating:0,count:w*h)
        let ok=bytes.withUnsafeMutableBytes{b->Bool in
            guard let c=CGContext(data:b.baseAddress,width:w,height:h,bitsPerComponent:8,bytesPerRow:w,space:CGColorSpaceCreateDeviceGray(),bitmapInfo:CGImageAlphaInfo.none.rawValue) else{return false}
            c.interpolationQuality = .medium;c.draw(image,in:CGRect(x:0,y:0,width:w,height:h));return true
        }
        guard ok else{return nil}
        var v=[Float](repeating:0,count:w*h);vDSP_vfltu8(bytes,1,&v,1,vDSP_Length(w*h))
        return Grey(w:w,h:h,v:v)
    }
    /// Zero mean, unit length. Nil when it is too plain to recognise.
    static func normal(_ p:[Float])->[Float]? {
        var mean:Float=0,sd:Float=0,out=[Float](repeating:0,count:p.count)
        vDSP_normalize(p,1,&out,1,&mean,&sd,vDSP_Length(p.count))
        guard sd>3 else{return nil}
        var k=1/sqrt(Float(p.count));vDSP_vsmul(out,1,&k,&out,1,vDSP_Length(p.count));return out
    }
    /// The best place for `t` in `g`, by how well light and dark line up. 1 is identical.
    static func search(_ t:[Float],_ n:Int,_ g:Grey,_ xs:ClosedRange<Int>,_ ys:ClosedRange<Int>)->(x:Int,y:Int,score:Float)? {
        let x0=max(0,xs.lowerBound),x1=min(g.w-n,xs.upperBound),y0=max(0,ys.lowerBound),y1=min(g.h-n,ys.upperBound)
        guard x0<=x1,y0<=y1 else{return nil}
        var best=(x:0,y:0,score:Float(-2))
        let area=Float(n*n),len=vDSP_Length(n),stride=g.w
        g.v.withUnsafeBufferPointer{s in t.withUnsafeBufferPointer{q in
            for y in y0...y1 {for x in x0...x1 {
                var dot:Float=0,sum:Float=0,squares:Float=0,r=0
                while r<n {
                    let row=s.baseAddress!+(y+r)*stride+x
                    var a:Float=0,b:Float=0,c:Float=0
                    vDSP_dotpr(row,1,q.baseAddress!+r*n,1,&a,len);vDSP_sve(row,1,&b,len);vDSP_svesq(row,1,&c,len)
                    dot+=a;sum+=b;squares+=c;r+=1
                }
                let spread=squares-sum*sum/area
                if spread>area*4 {let score=dot/spread.squareRoot();if score>best.score {best=(x,y,score)}}
            }}
        }}
        return best.score > -2 ? best:nil
    }
    /// How well `t` fits at each place in `g`, a row at a time.
    static func scores(_ t:[Float],_ n:Int,_ g:Grey,_ row:(Int,Int,[Float])->Void){
        guard g.w>=n,g.h>=n else{return}
        let area=Float(n*n),len=vDSP_Length(n),across=g.w-n+1
        var line=[Float](repeating:0,count:across)
        g.v.withUnsafeBufferPointer{s in t.withUnsafeBufferPointer{q in
            for y in 0...(g.h-n) {
                for x in 0..<across {
                    var dot:Float=0,sum:Float=0,squares:Float=0
                    for r in 0..<n {
                        let from=s.baseAddress!+(y+r)*g.w+x
                        var a:Float=0,b:Float=0,c:Float=0
                        vDSP_dotpr(from,1,q.baseAddress!+r*n,1,&a,len);vDSP_sve(from,1,&b,len);vDSP_svesq(from,1,&c,len)
                        dot+=a;sum+=b;squares+=c
                    }
                    let spread=squares-sum*sum/area
                    line[x]=spread>area*4 ? dot/spread.squareRoot():0
                }
                row(0,y,line)
            }
        }}
    }
    /// Where the parts of `old` around `spots` are in `new`: how much larger, and how far over. Points inside the window.
    /// Several small parts are looked for on their own. One can be fooled by a look-alike, so they have to agree.
    static func match(_ old:Picture,_ new:Picture,_ spots:[CGPoint],_ before:Follow.Shift)->Follow.Shift? {
        struct Hit {let p:CGPoint,x:CGFloat,y:CGFloat,score:Float}
        let coarse:CGFloat=1/8,fine:CGFloat=1/2.5
        var made=[CGFloat:Grey]()
        func from(_ k:CGFloat)->Grey? {if let g=made[k] {return g};let g=old.grey(k);made[k]=g;return g}
        guard let small=new.grey(coarse),let large=new.grey(fine) else{return nil}
        // The spots themselves can be plain or have changed, so parts near them have a say too.
        let around:[(CGFloat,CGFloat)]=[(-110,-70),(120,60),(-60,120),(80,-120)],inside=CGRect(origin:.zero,size:old.size).insetBy(dx:20,dy:20)
        var points=Array(spots.prefix(3))
        for p in spots.prefix(2) {for (x,y) in around {points.append(CGPoint(x:p.x+x,y:p.y+y))}}
        points=Array(points.filter{inside.contains($0)}.prefix(6))
        func part(_ p:CGPoint,_ s:CGFloat,_ k:CGFloat,_ n:Int)->(Int,Int,[Float])? {
            guard let g=from(k*s) else{return nil}
            let x=min(max(0,Int(p.x*k*s)-n/2),max(0,g.w-n)),y=min(max(0,Int(p.y*k*s)-n/2),max(0,g.h-n))
            guard let raw=g.patch(x,y,n),let t=normal(raw) else{return nil}
            return (x,y,t)
        }
        func sum(_ g:[Hit])->Float {var n:Float=0;for h in g {n+=h.score};return n}
        /// The one shift that suits all the parts best at this size, and how well.
        func rough(_ s:CGFloat)->(group:[Hit],score:Float) {
            let n=20,wide=small.w*2+1,high=small.h*2+1
            var total=[Float](repeating:0,count:wide*high),count=total,at=[(CGPoint,Int,Int)]()
            for p in points {
                guard let (x,y,t)=part(p,s,coarse,n) else{continue}
                at.append((p,x,y))
                scores(t,n,small){X,Y,row in
                    let to=(Y-y+small.h)*wide+(X-x+small.w)
                    for i in 0..<row.count where to+i>=0 && to+i<total.count {total[to+i]+=row[i];count[to+i]+=1}
                }
            }
            var best=0,score:Float=0
            for i in total.indices where count[i]>1 || (at.count==1 && count[i]==1) {let v=total[i]/(count[i]+0.4);if v>score {score=v;best=i}}
            let dx=best%wide-small.w,dy=best/wide-small.h
            let group=at.filter{$0.1+dx>=0 && $0.2+dy>=0 && $0.1+dx+n<=small.w && $0.2+dy+n<=small.h}
            return (score>0.4 ? group.map{Hit(p:$0.0,x:CGFloat(dx)/coarse,y:CGFloat(dy)/coarse,score:score)}:[],score)
        }
        func sharp(_ group:[Hit],_ s:CGFloat,_ shift:(CGPoint)->CGPoint)->[Hit] {
            group.compactMap{h in
                let n=48,by=shift(h.p)
                guard let (x,y,t)=part(h.p,s,fine,n) else{return nil}
                let gx=x+Int((by.x*fine).rounded()),gy=y+Int((by.y*fine).rounded())
                guard let hit=search(t,n,large,(gx-9)...(gx+9),(gy-9)...(gy+9)),hit.score>0.5 else{return nil}
                return Hit(p:h.p,x:CGFloat(hit.x-x)/fine,y:CGFloat(hit.y-y)/fine,score:hit.score)
            }
        }
        /// The one scale and shift that suits them all best.
        func fit(_ g:[Hit],_ s:CGFloat)->Follow.Shift {
            let n=CGFloat(g.count),to:[CGPoint]=g.map{h in CGPoint(x:s*h.p.x+h.x,y:s*h.p.y+h.y)}
            var a=CGPoint.zero,b=CGPoint.zero
            for (h,q) in zip(g,to) {a.x+=h.p.x/n;a.y+=h.p.y/n;b.x+=q.x/n;b.y+=q.y/n}
            var up:CGFloat=0,down:CGFloat=0
            for (h,q) in zip(g,to) {let dx=h.p.x-a.x,dy=h.p.y-a.y;up+=dx*(q.x-b.x)+dy*(q.y-b.y);down+=dx*dx+dy*dy}
            // Parts close together say little about size.
            var k=down>12_000 ? up/down:s
            if abs(k-before.scale)<0.012 {k=before.scale}
            return Follow.Shift(scale:k,x:b.x-k*a.x,y:b.y-k*a.y)
        }
        /// How well everything around those parts agrees, seen from further away.
        func whole(_ p:[CGPoint],_ m:Follow.Shift)->Float {
            let k=coarse
            guard let g=from(k*m.scale) else{return 0}
            let dx=Int((m.x*k).rounded()),dy=Int((m.y*k).rounded()),r=16
            let xs=p.map{Int($0.x*k*m.scale)},ys=p.map{Int($0.y*k*m.scale)}
            let x0=max(0,-dx,xs.min()!-r),x1=min(g.w,small.w-dx,xs.max()!+r),y0=max(0,-dy,ys.min()!-r),y1=min(g.h,small.h-dy,ys.max()!+r)
            guard x1-x0>=20,y1-y0>=20 else{return 0}
            var a=[Float](),b=[Float]()
            for y in y0..<y1 {
                let row=y*g.w,shifted=(y+dy)*small.w+dx
                a+=g.v[(row+x0)..<(row+x1)]
                b+=small.v[(shifted+x0)..<(shifted+x1)]
            }
            guard let a=normal(a),let b=normal(b) else{return 0}
            var dot:Float=0;vDSP_dotpr(a,1,b,1,&dot,vDSP_Length(a.count));return dot
        }
        func settle(_ group:[Hit],_ s:CGFloat)->Follow.Shift? {
            var hits=sharp(group,s){p in let h=group.first{$0.p==p}!;return CGPoint(x:h.x,y:h.y)},m=Follow.Shift(scale:s),used=s
            for _ in 0..<2 {
                guard !hits.isEmpty else{return nil}
                m=fit(hits,used)
                guard abs(m.scale-used)>0.01 else{break}
                used=m.scale;hits=sharp(group,used){p in CGPoint(x:m.x,y:m.y)}
            }
            guard !hits.isEmpty else{return nil}
            m=fit(hits,used)
            let close=hits.filter{h in
                let x=used*h.p.x+h.x,y=used*h.p.y+h.y
                return abs(x-m.scale*h.p.x-m.x)<7 && abs(y-m.scale*h.p.y-m.y)<7
            }
            let mean=sum(close)/Float(max(1,close.count))
            guard !close.isEmpty,mean>(close.count==1 ? 0.95:0.7) else{return nil}
            return whole(close.map(\.p),m)>(close.count>2 ? 0.66:close.count==2 ? 0.8:0.86) ? m:nil
        }
        // Most of the time it was only dragged or scrolled.
        if let m=settle(rough(before.scale).group,before.scale) {return m}
        var tries=[(scale:CGFloat,group:[Hit],score:Float)]()
        for step in -8...12 {let s=CGFloat(pow(2,Double(step)/6)),r=rough(s);if !r.group.isEmpty {tries.append((s,r.group,r.score))}}
        tries.sort{$0.score>$1.score}
        for t in tries.prefix(4) {if let m=settle(t.group,t.scale) {return m}}
        return nil
    }
}
