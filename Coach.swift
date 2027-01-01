import SwiftUI
import AppKit

/// The step you are on, shown where it is. An outline on the thing itself, and a small card beside it with the words.
/// The outline takes no clicks, so what is under it works as always. Flick hears only that you clicked, and whether it
/// was there, or that you typed. Never what you typed, and nothing at all once the guide is away.
final class Coach:ObservableObject {
    static let shared=Coach()
    enum Kind:String {case click,type,menu}
    struct Step:Equatable {
        var number=1,text="",kind=Kind.click,app=""
        /// “Click Insert: charts live here” is what to do, and why.
        var parts:(act:String,why:String) {
            guard let cut=text.range(of:": "),text.distance(from:text.startIndex,to:cut.lowerBound)<=70 else{return (text,"")}
            let why=text[cut.upperBound...].trimmingCharacters(in:.whitespaces)
            return (String(text[..<cut.lowerBound]),why.prefix(1).uppercased()+why.dropFirst())
        }
    }
    @Published fileprivate(set) var step=Step()
    @Published fileprivate(set) var box=CGRect.zero     // on its screen, from the top left
    @Published fileprivate(set) var here=true           // false while it is scrolled or covered away
    @Published fileprivate(set) var hint=""
    @Published fileprivate(set) var beat=0              // draws the eye once more
    @Published fileprivate(set) var tint=Color.mint
    @Published fileprivate(set) var beak=Side.top       // the side of the card that faces the thing
    enum Side {case top,bottom,left,right,none}

    private var outline:NSPanel?,card:NSPanel?,screen:NSScreen?,watch=[Any](),notices=[NSObjectProtocol]()
    private weak var owner:Agent?
    private let follow=Follow()
    private var target=CGRect.zero,typing:DispatchWorkItem?,losing:DispatchWorkItem?,parked=false,serial=0
    var showing:Bool {outline != nil}

    init(){
        follow.begin(report:{[weak self] spots in
            guard let self,let spot=spots[self.serial] else{return}
            switch spot {
            case .at(let r):self.found(r)
            case .moving:break
            case .away,.behind:self.lost()
            }
        },closed:{[weak self] ids in if let self,ids.contains(self.serial) {self.lost()}})
    }

    // MARK: From the bridge

    func show(_ d:[String:Any],for a:Agent){
        guard let n=d["box"] as? [Double],n.count==4,n[2]>1,n[3]>1 else{return}
        if owner !== a {clear()}
        owner=a;tint=a.signal(.dark);serial+=1;hint="";target=CGRect(x:n[0],y:n[1],width:n[2],height:n[3])
        let next=Step(number:d["step"] as? Int ?? 1,text:d["text"] as? String ?? "",kind:Kind(rawValue:d["kind"] as? String ?? "") ?? .click,app:d["app"] as? String ?? "")
        losing?.cancel();withAnimation(Self.motion){step=next;here=true}
        guard !a.parked else{parked=true;return}
        place(animated:showing);listen()
        // A menu hangs in a layer of its own and never moves, so there is nothing to follow.
        if next.kind == .menu {follow.stop()} else {follow.stop();follow.hold(serial,target)}
        beat+=1;speak(next.text)
    }
    func nudge(_ words:String,for a:Agent){
        guard owner===a,showing else{return}
        withAnimation(Self.motion){hint=words};beat+=1;place(animated:true);speak(words)
    }
    func clear(for a:Agent?=nil){
        guard a==nil || a===owner else{return}
        follow.stop();typing?.cancel();losing?.cancel();quiet()
        outline?.orderOut(nil);card?.orderOut(nil);outline=nil;card=nil;screen=nil;owner=nil;parked=false;hint=""
    }
    /// A Flick that steps aside takes its guide along, and brings it back.
    func fold(for a:Agent){
        guard owner===a,showing else{return}
        parked=true;follow.stop();quiet();outline?.orderOut(nil);card?.orderOut(nil);outline=nil;card=nil
    }
    func unfold(for a:Agent){
        guard owner===a,parked else{return}
        parked=false;place(animated:false);listen();if step.kind != .menu {follow.hold(serial,target)};beat+=1
    }
    private func report(_ d:[String:Bool]){owner?.tellBridge(["coached":d])}
    func takeOver(){
        guard let a=owner,a.busy else{return}
        a.draft="Do the rest for me";a.submit()
    }
    func end(){guard let a=owner else{clear();return};clear();if a.busy {a.send()}}

    // MARK: Hearing that something was done

    private func listen(){
        guard watch.isEmpty else{return}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseUp,.scrollWheel,.leftMouseDragged],handler:{[weak self] e in
            guard let self else{return}
            self.follow.stir()
            guard e.type == .leftMouseUp,let at=CGEvent(source:nil)?.location else{return}
            self.report(["inside":self.here && self.target.insetBy(dx:-3,dy:-3).contains(at)])
        }) {watch.append(m)}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:.keyDown,handler:{[weak self] e in
            guard let self else{return}
            self.follow.stir();self.typing?.cancel()
            if e.keyCode==36 || e.keyCode==76 {self.report(["enter":true]);return}
            // Once they pause, so a half-written word is not taken for the answer.
            let task=DispatchWorkItem{[weak self] in self?.report(["typed":true])}
            self.typing=task;DispatchQueue.main.asyncAfter(deadline:.now()+1.1,execute:task)
        }) {watch.append(m)}
        for name in [NSWorkspace.didActivateApplicationNotification,NSWorkspace.activeSpaceDidChangeNotification] {
            notices.append(NSWorkspace.shared.notificationCenter.addObserver(forName:name,object:nil,queue:.main){[weak self] _ in self?.follow.stir()})
        }
        notices.append(NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main){[weak self] _ in self?.screen=nil;self?.place(animated:false)})
    }
    private func quiet(){
        for w in watch {NSEvent.removeMonitor(w)};watch=[]
        for n in notices {NSWorkspace.shared.notificationCenter.removeObserver(n);NotificationCenter.default.removeObserver(n)};notices=[]
    }

    // MARK: Staying with it

    private func found(_ r:CGRect){
        losing?.cancel();let back = !here
        guard back || r != target else{return}
        target=r;if back {withAnimation(Self.motion){here=true}}
        place(animated:back)
    }
    private func lost(){
        losing?.cancel()
        // A page being drawn again is gone for a blink. Only say so when it stays away.
        let task=DispatchWorkItem{[weak self] in guard let self,self.here else{return};withAnimation(Self.motion){self.here=false};self.place(animated:true)}
        losing=task;DispatchQueue.main.asyncAfter(deadline:.now()+0.6,execute:task)
    }

    // MARK: Windows

    static var motion:Animation {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration:0.14):.spring(duration:0.42,bounce:0.18)}
    private func panel(_ view:NSView,clicks:Bool)->NSPanel {
        let p=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=false;p.ignoresMouseEvents = !clicks;p.hidesOnDeactivate=false
        // Never in a picture Flick takes of the screen.
        p.sharingType = .none;p.collectionBehavior=[.fullScreenAuxiliary,.canJoinAllSpaces,.stationary,.ignoresCycle];p.contentView=view
        return p
    }
    private func place(animated:Bool){
        guard owner != nil,!parked,let primary=NSScreen.screens.first else{return}
        let middle=CGPoint(x:target.midX,y:primary.frame.maxY-target.midY)
        guard let home=NSScreen.screens.first(where:{$0.frame.contains(middle)}) ?? screen ?? NSScreen.screens.first else{return}
        let corner=CGPoint(x:home.frame.minX,y:primary.frame.maxY-home.frame.maxY),moved=screen != home;screen=home
        let local=target.offsetBy(dx:-corner.x,dy:-corner.y).insetBy(dx:-4,dy:-4)
        if outline==nil {
            let host=NSHostingView(rootView:CoachOutline(c:self));host.sizingOptions=[];outline=panel(host,clicks:false)
        }
        if moved || outline!.frame != home.frame {outline!.setFrame(home.frame,display:true)}
        if animated && !moved {withAnimation(Self.motion){box=local}} else {box=local}
        let words=here ? step.parts:(act:step.parts.act,why:Self.away(step.app))
        let size=Self.size(words.act,words.why,hint)
        let visible=CGRect(x:home.visibleFrame.minX-home.frame.minX,y:home.frame.maxY-home.visibleFrame.maxY,width:home.visibleFrame.width,height:home.visibleFrame.height).insetBy(dx:10,dy:8)
        let pill=(controller.pill.isVisible ? controller.pill.frame:nil).map{CGRect(x:$0.minX-home.frame.minX,y:home.frame.maxY-$0.maxY,width:$0.width,height:$0.height)}
        let spot=here ? Self.spot(local,size,in:visible,clear:pill,menu:step.kind == .menu):(CGRect(x:visible.midX-size.width/2,y:visible.minY+visible.height*0.12,width:size.width,height:size.height),Side.none)
        withAnimation(Self.motion){beak=spot.1}
        if card==nil {let host=FirstClickHost(rootView:CoachCard(c:self));host.sizingOptions=[];card=panel(host,clicks:true)}
        let frame=CGRect(x:home.frame.minX+spot.0.minX,y:home.frame.maxY-spot.0.maxY,width:spot.0.width,height:spot.0.height)
        if animated && !moved && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion && card!.isVisible {
            NSAnimationContext.runAnimationGroup{$0.duration=0.26;$0.timingFunction=CAMediaTimingFunction(controlPoints:0.2,0.9,0.3,1);card!.animator().setFrame(frame,display:true)}
        } else {card!.setFrame(frame,display:true)}
        // An open menu is above everything else, and the step may be inside it.
        let level=NSWindow.Level(rawValue:step.kind == .menu ? NSWindow.Level.popUpMenu.rawValue+1:NSWindow.Level.statusBar.rawValue-1)
        for p in [outline!,card!] {if p.level != level {p.level=level};if !p.isVisible {p.orderFrontRegardless()}}
    }
    private func speak(_ words:String){
        guard NSWorkspace.shared.isVoiceOverEnabled else{return}
        NSAccessibility.post(element:NSApp as Any,notification:.announcementRequested,userInfo:[.announcement:words,.priority:NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Where the card goes

    static let wide:CGFloat=300,inset:CGFloat=14,gap:CGFloat=12,row:CGFloat=36
    static func away(_ app:String)->String {"Can’t see it? Scroll, or go back to "+(app.isEmpty ? "the app":app)+"."}
    static func size(_ act:String,_ why:String,_ hint:String)->CGSize {
        func high(_ s:String,_ size:CGFloat,_ weight:NSFont.Weight,_ width:CGFloat)->CGFloat {
            s.isEmpty ? 0:ceil((s as NSString).boundingRect(with:NSSize(width:width,height:900),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:NSFont.systemFont(ofSize:size,weight:weight)]).height)+1
        }
        // The first line shares its width with the step number.
        let a=high(act,15,.semibold,wide-inset*2-34),b=high(why,13.5,.regular,wide-inset*2-34),c=high(hint,13,.medium,wide-inset*2-34)
        return CGSize(width:wide,height:inset+max(24,a)+(b>0 ? b+4:0)+(c>0 ? c+7:0)+10+row)
    }
    /// Beside the thing: all on screen, off the thing itself, and off the pill. Below it first, where a hand covers least.
    /// Beside a menu instead, since the rest of the menu is below.
    static func spot(_ b:CGRect,_ s:CGSize,in area:CGRect,clear:CGRect?,menu:Bool)->(CGRect,Side) {
        func slide(_ v:CGFloat,_ low:CGFloat,_ high:CGFloat)->CGFloat {min(max(v,low),max(low,high))}
        let x=slide(b.midX-min(s.width/2,60),area.minX,area.maxX-s.width),y=slide(b.midY-s.height/2,area.minY,area.maxY-s.height)
        let below=(CGRect(x:x,y:b.maxY+gap,width:s.width,height:s.height),Side.top),above=(CGRect(x:x,y:b.minY-gap-s.height,width:s.width,height:s.height),Side.bottom)
        let right=(CGRect(x:b.maxX+gap,y:y,width:s.width,height:s.height),Side.left),left=(CGRect(x:b.minX-gap-s.width,y:y,width:s.width,height:s.height),Side.right)
        let order=menu ? [right,left,below,above]:[below,above,right,left]
        let fits=order.filter{area.insetBy(dx:-1,dy:-1).contains($0.0)}
        if let best=fits.first(where:{clear==nil || !$0.0.intersects(clear!)}) {return best}
        // The pill is in the way everywhere: move just far enough to be off it.
        if let p=clear {
            let moved=order.flatMap{(o:(CGRect,Side))->[CGRect] in let r=o.0;return [CGPoint(x:p.minX-gap-s.width,y:r.minY),CGPoint(x:p.maxX+gap,y:r.minY),CGPoint(x:r.minX,y:p.maxY+gap),CGPoint(x:r.minX,y:p.minY-gap-s.height)].map{CGRect(origin:$0,size:s)}}
            let free=moved.filter{area.insetBy(dx:-1,dy:-1).contains($0) && !$0.intersects(p) && !$0.intersects(b)}
            if let near=free.min(by:{hypot($0.midX-b.midX,$0.midY-b.midY)<hypot($1.midX-b.midX,$1.midY-b.midY)}) {return (near,.none)}
        }
        if let first=fits.first {return first}
        // Something as big as the screen: the corner that is furthest from its middle.
        let corners=[CGPoint(x:area.maxX-s.width,y:area.maxY-s.height),CGPoint(x:area.minX,y:area.maxY-s.height),CGPoint(x:area.maxX-s.width,y:area.minY),CGPoint(x:area.minX,y:area.minY)].map{CGRect(origin:$0,size:s)}
        return (corners.first{clear==nil || !$0.intersects(clear!)} ?? corners[0],.none)
    }
}

struct CoachOutline:View {
    @ObservedObject var c:Coach
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var ripple=false
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:min(10,c.box.height/2,c.box.width/2),style:.continuous)
        ZStack(alignment:.topLeading){
            Color.clear
            ZStack{
                // One soft ring as it arrives. Nothing keeps moving while you think.
                shape.strokeBorder(c.tint,lineWidth:3).scaleEffect(x:ripple ? 1+22/max(22,c.box.width):1,y:ripple ? 1+22/max(22,c.box.height):1).opacity(ripple ? 0:0.7)
                shape.inset(by:-1).strokeBorder(.black.opacity(0.55),lineWidth:contrast == .increased ? 7:5)
                shape.strokeBorder(c.tint,lineWidth:contrast == .increased ? 4:3)
            }
            .frame(width:c.box.width,height:c.box.height).opacity(c.here ? 1:0).offset(x:c.box.minX,y:c.box.minY)
        }.ignoresSafeArea().accessibilityHidden(true)
        .onChange(of:c.beat,initial:true){_,_ in
            guard !reduce else{return}
            var now=Transaction();now.disablesAnimations=true;withTransaction(now){ripple=false}
            withAnimation(.easeOut(duration:0.9).repeatCount(2,autoreverses:false).delay(0.12)){ripple=true}
        }
    }
}

struct CoachCard:View {
    @ObservedObject var c:Coach
    var body:some View {
        let words=c.step.parts,shape=RoundedRectangle(cornerRadius:16,style:.continuous)
        VStack(alignment:.leading,spacing:0){
            HStack(alignment:.top,spacing:10){
                Text("\(c.step.number)").font(.system(size:13,weight:.bold,design:.rounded)).monospacedDigit().foregroundStyle(Color(white:0.07))
                    .frame(width:24,height:24).background(c.tint,in:Circle()).contentTransition(.numericText())
                VStack(alignment:.leading,spacing:4){
                    Text(words.act).font(.system(size:15,weight:.semibold)).foregroundStyle(.white)
                    let why=c.here ? words.why:Coach.away(c.step.app)
                    if !why.isEmpty {Text(why).font(.system(size:13.5)).foregroundStyle(.white.opacity(0.86))}
                    if !c.hint.isEmpty {Text(c.hint).font(.system(size:13,weight:.medium)).foregroundStyle(c.tint).padding(.top,3)}
                }.fixedSize(horizontal:false,vertical:true).padding(.top,2).id(c.step.text).transition(.opacity)
            }.padding(.horizontal,Coach.inset).padding(.top,Coach.inset-2)
                .accessibilityElement(children:.combine).accessibilityLabel("Step \(c.step.number). "+c.step.text)
            Spacer(minLength:0)
            HStack(spacing:0){
                Button("Do it for me"){c.takeOver()}.buttonStyle(CoachKey(tint:c.tint))
                Spacer(minLength:0)
                Button("Stop"){c.end()}.buttonStyle(CoachKey(tint:.white.opacity(0.7))).accessibilityLabel("Stop the guide")
            }.padding(.horizontal,6).frame(height:Coach.row-2).padding(.bottom,2)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background(Color(white:0.1),in:shape)
        .overlay{shape.strokeBorder(.white.opacity(0.18),lineWidth:0.75)}.clipShape(shape)
    }
}
struct CoachKey:ButtonStyle {
    let tint:Color
    @State private var over=false
    func makeBody(configuration k:Configuration)->some View {
        k.label.font(.system(size:13,weight:.semibold)).foregroundStyle(tint).padding(.horizontal,9).frame(height:28)
            .background(.white.opacity(k.isPressed ? 0.18:over ? 0.1:0),in:RoundedRectangle(cornerRadius:9,style:.continuous)).contentShape(Rectangle()).onHover{over=$0}
    }
}
