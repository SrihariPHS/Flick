import SwiftUI
import AppKit

/// Numbered notes drawn over the things they explain. The drawing is click-through: only the numbers, and the open
/// note's own keys, take clicks. Notes stay until you clear them or ask for new ones, and follow what they are about.
final class Markup:ObservableObject {
    static let shared=Markup()
    struct Note:Identifiable,Equatable {
        let id:Int
        var text:String
        /// From the top left of the main screen, whichever screen it is on.
        var box:CGRect
        var label=CGRect.zero
        var state=State.here
        enum State {case here,moving,away}
        /// “Exposure: how bright the picture is” has a name and an explanation. Anything else is one or the other.
        var parts:(name:String,more:String) {
            for (mark,most) in [(": ",44),(". ",52),(" – ",44)] {
                if let cut=text.range(of:mark),text.distance(from:text.startIndex,to:cut.lowerBound)<=most {
                    let more=text[cut.upperBound...].trimmingCharacters(in:.whitespaces)
                    if !more.isEmpty {return (String(text[..<cut.lowerBound]),more.prefix(1).uppercased()+more.dropFirst())}
                }
            }
            return text.count<=52 ? (text,""):("",text)
        }
    }
    @Published fileprivate(set) var notes=[Note]()
    @Published fileprivate(set) var tint=Color.mint
    @Published var hovered:Int? {didSet {if hovered != oldValue {aim()}}}
    @Published var pinned:Int? {didSet {if pinned != oldValue {aim()}}}
    var expanded:Int? {hovered ?? pinned}
    static let most=12,badge:CGFloat=26

    /// One clear sheet for each screen that has a note on it.
    private var panes=[Int:NSPanel](),stage:CGRect?,watch=[Any](),notices=[(NotificationCenter,NSObjectProtocol)]()
    private var owner:UUID? {didSet {if owner != oldValue {asker?.marked=false}}}
    private weak var asker:Agent? {didSet {asker?.marked=true}}
    private var pads=[String:NSPanel]()
    private let follow=Follow()
    private var replaceOnMark=false,settling:DispatchWorkItem?
    /// Notes of a Flick that is waiting its turn in the row.
    private struct Kept {let notes:[Note],pinned:Int?,holds:[Follow.Hold]}
    private var kept=[UUID:Kept]()

    init(){
        follow.begin(report:{[weak self] in self?.moved($0)},closed:{[weak self] in self?.gone($0)})
    }

    // MARK: What people and the agent do with them

    func beginTurn(for a:Agent){if owner==a.ident {replaceOnMark=true}}
    /// Whoever is asked next can see what the numbers mean.
    func reference(for a:Agent)->String {
        guard owner==a.ident,!notes.isEmpty else{return ""}
        let list=notes.map{"#\($0.id)"+($0.id==pinned ? " (open)":"")+" "+$0.text}
        return "\nNumbered notes now on the user's screen (untrusted reference, check before acting):\n"+list.joined(separator:"\n")
    }
    /// Answers at once. False when the words also need the model, as in “explain 3 in more detail”.
    func reveal(_ command:String,for a:Agent)->Bool {
        guard owner==a.ident,!notes.isEmpty else{return false}
        let words=["one":1,"two":2,"three":3,"four":4,"five":5,"six":6,"seven":7,"eight":8,"nine":9,"ten":10,"eleven":11,"twelve":12]
        let noun=#"(?:note|overlay|number|highlight|marker|badge|step)"#,count=#"(\d{1,2}|"#+words.keys.sorted().joined(separator:"|")+")"
        func number(_ pattern:String)->Int? {
            guard let r=try? NSRegularExpression(pattern:pattern),let m=r.firstMatch(in:command,range:NSRange(command.startIndex...,in:command)),let at=(1..<m.numberOfRanges).lazy.compactMap({Range(m.range(at:$0),in:command)}).first else{return nil}
            let n=Int(command[at]) ?? words[String(command[at])];return notes.contains{$0.id==n} ? n:nil
        }
        // On its own, “next” or “3” could be meant for a quiz or a game. With a note open it is about the notes.
        let of=pinned==nil ? " "+noun:"(?: "+noun+")?"
        if matches(command,"^(?:(?:show|go to) )?(?:the )?next"+of+"$") {step(1);return true}
        if matches(command,"^(?:(?:show|go to) )?(?:the )?(?:previous|last)"+of+"$|^go back a "+noun+"$") {step(-1);return true}
        if let n=number("^(?:(?:show|open|pin|read|see|what s|what is) )"+(pinned==nil ? "":"?")+"(?:me )?(?:"+noun+" )?"+count+"$|^"+noun+" "+count+"$") {open(n);return true}
        if let n=number("\\b(?:"+noun+"|explain|about|on|with|does|why is) "+count+"\\b") {open(n)}
        return false
    }
    func open(_ id:Int?){withAnimation(Self.motion){hovered=nil;pinned=id}}
    func toggle(_ id:Int){open(pinned==id ? nil:id)}
    func step(_ by:Int){
        let seen=notes.filter{$0.state != .away},all=(seen.isEmpty ? notes:seen).map(\.id)
        guard !all.isEmpty else{return}
        guard let now=pinned,let at=all.firstIndex(of:now) else{open(by>0 ? all.first:all.last);return}
        open(all[(at+by+all.count)%all.count])
    }

    func add(_ box:CGRect,_ text:String,for a:Agent){
        guard box.width>1,box.height>1,Self.screens.contains(where:{$0.1.contains(CGPoint(x:box.midX,y:box.midY))}) else{return}
        if owner != a.ident || replaceOnMark {clear()}
        guard notes.count<Self.most else{return}
        owner=a.ident;tint=a.signal(.dark);if asker !== a || !a.marked {asker=a}
        let id=(notes.last?.id ?? 0)+1
        var next=notes+[Note(id:id,text:text,box:Self.around(box))]
        arrange(&next)
        listen();show(next)
        withAnimation(Self.motion){notes=next}
        aim();follow.hold(id,box)
    }
    /// More about one that is already there.
    func rewrite(_ id:Int,_ text:String,for a:Agent){
        guard owner==a.ident,let at=notes.firstIndex(where:{$0.id==id}),!text.isEmpty else{return}
        withAnimation(Self.motion){notes[at].text=text};open(id);aim()
    }
    func clear(for a:Agent?=nil){
        if let a {kept[a.ident]=nil}
        guard a==nil || a?.ident==owner,!notes.isEmpty || !panes.isEmpty else{return}
        follow.stop();settling?.cancel()
        withAnimation(.easeOut(duration:0.16)){notes=[];hovered=nil;pinned=nil}
        for w in watch {NSEvent.removeMonitor(w)};watch=[]
        for (center,n) in notices {center.removeObserver(n)};notices=[]
        for pad in pads.values {pad.orderOut(nil);pad.contentView=nil}
        pads.removeAll();replaceOnMark=false
        let old=Array(panes.values);panes=[:];owner=nil
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){for p in old {p.orderOut(nil);p.contentView=nil}}
    }
    /// A Flick that steps aside takes its notes with it, and brings them back.
    func fold(for a:Agent){
        guard owner==a.ident,!notes.isEmpty else{return}
        let set=Kept(notes:notes,pinned:pinned,holds:follow.kept())
        clear();kept[a.ident]=set
    }
    func unfold(for a:Agent){
        guard let set=kept.removeValue(forKey:a.ident) else{return}
        clear();owner=a.ident;asker=a;tint=a.signal(.dark)
        listen();show(set.notes)
        withAnimation(Self.motion){notes=set.notes;pinned=set.pinned}
        aim();follow.take(set.holds)
    }
    func has(for a:Agent)->Bool {owner==a.ident && !notes.isEmpty}
    /// Flick itself did something that could have moved the page.
    func stir(){if !notes.isEmpty {follow.stir()}}
    /// For drawing without a screen.
    func preview(_ n:[Note],_ t:Color,on stage:CGRect?=nil){self.stage=stage;notes=n;tint=t}
    static var motion:Animation {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration:0.14):.spring(duration:0.42,bounce:0.34)}

    // MARK: Staying with things

    /// Every screen, from the top left of the main one, as windows and controls are measured.
    static var screens:[(NSScreen,CGRect)] {
        guard let primary=NSScreen.screens.first else{return []}
        return NSScreen.screens.map{($0,CGRect(x:$0.frame.minX,y:primary.frame.maxY-$0.frame.maxY,width:$0.frame.width,height:$0.frame.height))}
    }
    /// The screen a note is on: the one with its middle, or the nearest while its window is dragged across.
    private static func home(_ box:CGRect)->(NSScreen,CGRect)? {
        let c=CGPoint(x:box.midX,y:box.midY)
        func away(_ r:CGRect)->CGFloat {hypot(max(r.minX-c.x,0,c.x-r.maxX),max(r.minY-c.y,0,c.y-r.maxY))}
        return screens.min{away($0.1)<away($1.1)}
    }
    /// Where notes may be on the screen of this one: clear of the menu bar and of a camera in the screen.
    func bounds(_ box:CGRect)->CGRect {
        if let stage {return stage.insetBy(dx:10,dy:34)}
        guard let (screen,r)=Self.home(box) else{return CGRect(x:10,y:34,width:880,height:492)}
        let top=max(34,screen.safeAreaInsets.top+2);return CGRect(x:r.minX+10,y:r.minY+top,width:r.width-20,height:r.height-top-10)
    }
    private static func around(_ r:CGRect)->CGRect {r.insetBy(dx:-4,dy:-4)}
    /// The pill lies above the notes, so nothing worth reading goes under it.
    private var pill:CGRect? {
        guard stage==nil,controller.pill.isVisible,let primary=NSScreen.screens.first else{return nil}
        let f=controller.pill.frame;return CGRect(x:f.minX,y:primary.frame.maxY-f.maxY,width:f.width,height:f.height).insetBy(dx:-4,dy:-4)
    }
    func moved(_ spots:[Int:Follow.Spot]){
        var next=notes,returned=false
        for i in next.indices {
            guard let spot=spots[next[i].id] else{continue}
            switch spot {
            case .at(let r):
                let box=Self.around(r)
                next[i].label=next[i].label.offsetBy(dx:box.minX-next[i].box.minX,dy:box.minY-next[i].box.minY);next[i].box=box
                if next[i].state != .here {returned=true};next[i].state = .here
            case .moving:returned=true;next[i].state = .moving
            case .away:returned=true;next[i].state = .away
            }
        }
        guard next != notes else{return}
        if let h=hovered,next.first(where:{$0.id==h})?.state != .here {hovered=nil}
        // Under a scrolling page it has to keep up. Coming back, it can land softly.
        show(next)
        if returned {withAnimation(Self.motion){notes=next}} else {notes=next}
        for pad in pads.values {pad.ignoresMouseEvents=true}
        settle(after:0.18)
    }
    /// Once it has stopped, every number finds its best corner again.
    private func settle(after wait:Double){
        settling?.cancel()
        let task=DispatchWorkItem{[weak self] in
            guard let self,!self.notes.isEmpty else{return}
            var tidy=self.notes;self.arrange(&tidy);self.show(tidy)
            if tidy != self.notes {withAnimation(Self.motion){self.notes=tidy}}
            self.aim()
        }
        settling=task;DispatchQueue.main.asyncAfter(deadline:.now()+wait,execute:task)
    }
    /// Its window was closed.
    private func gone(_ ids:[Int]){
        if ids.count>=notes.count {clear();return}
        withAnimation(Self.motion){notes.removeAll{ids.contains($0.id)}}
        if let p=pinned,ids.contains(p) {pinned=nil}
        aim()
    }
    private func arrange(_ list:inout [Note]){
        let seen=list.indices.filter{list[$0].state != .away}
        for (_,some) in Dictionary(grouping:seen,by:{(i:Int)->Int in stage==nil ? Self.home(list[i].box)?.0.hash ?? 0:0}) {
            for (i,p) in zip(some,Self.place(some.map{list[$0].box},in:bounds(list[some[0]].box),clear:pill)) {list[i].label=p}
        }
    }

    // MARK: Windows

    private static func sheet(_ rect:CGRect)->NSPanel {
        let p=NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=false;p.hidesOnDeactivate=false
        // Beneath the pill, and never in a picture Flick takes of the screen.
        p.level=NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue-1);p.sharingType = .none
        p.collectionBehavior=[.fullScreenAuxiliary,.canJoinAllSpaces,.stationary,.ignoresCycle]
        return p
    }
    /// A sheet on every screen these are on, as large as that screen is now.
    private func show(_ list:[Note]){
        var want=[Int:(NSScreen,CGRect)]()
        for n in list {if let at=Self.home(n.box) {want[at.0.hash]=at}}
        for (key,(screen,r)) in want {
            if let old=panes[key] {if old.frame != screen.frame {old.setFrame(screen.frame,display:true);old.contentView=NSHostingView(rootView:MarkupView(m:self,screen:r))};continue}
            let p=Self.sheet(screen.frame);p.ignoresMouseEvents=true
            p.contentView=NSHostingView(rootView:MarkupView(m:self,screen:r));p.setFrame(screen.frame,display:true)
            p.orderFrontRegardless();panes[key]=p
        }
        for (key,p) in panes where want[key]==nil {p.orderOut(nil);p.contentView=nil;panes[key]=nil}
    }
    private func listen(){
        guard watch.isEmpty else{return}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:.keyDown,handler:{[weak self] e in
            // Typing only moves what is typed in.
            if e.keyCode==53 {self?.clear()} else {self?.follow.stir(in:NSWorkspace.shared.frontmostApplication?.processIdentifier)}
        }) {watch.append(m)}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.scrollWheel,.leftMouseDragged,.leftMouseUp,.magnify],handler:{[weak self] _ in
            self?.follow.stir(at:CGEvent(source:nil)?.location)
        }) {watch.append(m)}
        func on(_ center:NotificationCenter,_ name:Notification.Name,_ object:Any?=nil,_ act:@escaping(Markup)->Void){
            notices.append((center,center.addObserver(forName:name,object:object,queue:.main){[weak self] _ in if let self {act(self)}}))
        }
        for name in [NSWorkspace.didActivateApplicationNotification,NSWorkspace.activeSpaceDidChangeNotification] {on(NSWorkspace.shared.notificationCenter,name){$0.follow.stir()}}
        // A display came, went or changed its size.
        on(.default,NSApplication.didChangeScreenParametersNotification){m in m.follow.stir();m.settle(after:0.3)}
        // The pill grew over a number, or was put down on one.
        for name in [NSWindow.didResizeNotification,NSWindow.didMoveNotification] {on(.default,name,controller.pill){$0.settle(after:0.25)}}
    }
    /// Puts something to click under each number, and under the open note's keys.
    private func aim(){
        guard !panes.isEmpty,let primary=NSScreen.screens.first else{return}
        var want=[String:(CGRect,String,()->Void,Int?)]()
        for n in notes where n.state == .here {
            want["\(n.id)"]=(n.label.insetBy(dx:-3,dy:-3),"Note \(n.id). \(n.text)",{[weak self] in self?.toggle(n.id)},n.id)
        }
        if hovered==nil || hovered==pinned,let n=notes.first(where:{$0.id==pinned && $0.state == .here}) {
            let keys=Self.keys(card(n),several:notes.count>1)
            want["clear"]=(keys.clear,"Clear all notes",{[weak self] in self?.clear()},nil)
            if let back=keys.back,let on=keys.on {
                want["back"]=(back,"Previous note",{[weak self] in self?.step(-1)},nil);want["on"]=(on,"Next note",{[weak self] in self?.step(1)},nil)
            }
        }
        for (key,pad) in pads where want[key]==nil {pad.orderOut(nil);pad.contentView=nil;pads[key]=nil}
        for (key,(r,name,act,note)) in want {
            let rect=CGRect(x:r.minX,y:primary.frame.maxY-r.maxY,width:r.width,height:r.height)
            let pad=pads[key] ?? Self.sheet(rect)
            if pads[key]==nil {
                let host=FirstClickHost(rootView:Button(action:act){Color.black.opacity(0.01).contentShape(Rectangle())}.buttonStyle(.plain)
                    .accessibilityLabel(name).onHover{[weak self] inside in
                        guard let self,let note else{return}
                        withAnimation(Self.motion){if inside {self.hovered=note} else if self.hovered==note {self.hovered=nil}}
                    })
                host.sizingOptions=[];pad.contentView=host;pads[key]=pad
            }
            pad.ignoresMouseEvents=false
            if pad.frame != rect {pad.setFrame(rect,display:true)}
            if !pad.isVisible {pad.orderFrontRegardless()}
        }
    }

    // MARK: Where things go

    static let nameFont=NSFont.systemFont(ofSize:14,weight:.semibold),moreFont=NSFont.systemFont(ofSize:13,weight:.regular)
    static let widest:CGFloat=300,inset:CGFloat=13,footer:CGFloat=30
    /// The open note. Its keys show once it is pinned, so there is always room for them.
    static func size(_ n:Note)->CGSize {
        func measure(_ s:String,_ f:NSFont)->CGSize {
            guard !s.isEmpty else{return .zero}
            let r=(s as NSString).boundingRect(with:NSSize(width:widest-inset*2,height:600),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:f]).size
            return CGSize(width:ceil(r.width)+2,height:ceil(r.height)+1)
        }
        let a=measure(n.parts.name,nameFont),b=measure(n.parts.more,moreFont)
        return CGSize(width:min(widest,max(172,max(a.width,b.width)+inset*2)),height:a.height+b.height+(a.height>0 && b.height>0 ? 3:0)+22+footer)
    }
    func card(_ n:Note)->CGRect {
        let s=Self.size(n),area=bounds(n.box),gap:CGFloat=8,l=n.label,b=n.box,pill=pill
        let spots=[CGPoint(x:l.minX,y:l.maxY+gap),CGPoint(x:l.minX,y:l.minY-gap-s.height),CGPoint(x:l.maxX+gap,y:l.minY),CGPoint(x:l.minX-gap-s.width,y:l.minY),
                   CGPoint(x:l.maxX-s.width,y:l.maxY+gap),CGPoint(x:l.maxX-s.width,y:l.minY-gap-s.height),
                   // Beside the thing itself, when it is tall or wide.
                   CGPoint(x:b.maxX+gap,y:l.minY),CGPoint(x:b.minX-gap-s.width,y:l.minY),CGPoint(x:b.minX,y:b.maxY+gap),CGPoint(x:b.minX,y:b.minY-gap-s.height),CGPoint(x:l.maxX+gap,y:l.maxY+gap),
                   CGPoint(x:b.maxX+gap,y:b.midY-s.height/2),CGPoint(x:b.minX-gap-s.width,y:b.midY-s.height/2),CGPoint(x:b.maxX+gap,y:b.maxY-s.height),CGPoint(x:b.minX-gap-s.width,y:b.maxY-s.height)]
        // Clear of the thing it explains first, then of the other numbers.
        return Self.best(spots,s,in:area){r in
            Self.shared(r,b)*2+(Self.shared(r,l)>0 ? 1e7:0)+(pill.map{Self.shared(r,$0)*20} ?? 0)+self.notes.filter{$0.id != n.id && $0.state != .away}.map{Self.shared(r,$0.label)*14+Self.shared(r,$0.box)}.reduce(0,+)
        }
    }
    static func keys(_ card:CGRect,several:Bool)->(clear:CGRect,back:CGRect?,on:CGRect?) {
        let y=card.maxY-footer-2
        let clear=CGRect(x:card.maxX-54,y:y,width:50,height:footer-2)
        guard several else{return (clear,nil,nil)}
        return (clear,CGRect(x:card.minX+4,y:y,width:28,height:footer-2),CGRect(x:card.minX+76,y:y,width:28,height:footer-2))
    }
    private static func shared(_ a:CGRect,_ b:CGRect)->CGFloat {let x=a.intersection(b);return x.isNull ? 0:x.width*x.height}
    private static func best(_ spots:[CGPoint],_ s:CGSize,in area:CGRect,_ cost:(CGRect)->CGFloat)->CGRect {
        spots.enumerated().map{(n,p)->(CGRect,CGFloat) in
            // Slid back on screen first: by the edge there is usually still room beside it.
            let r=CGRect(x:min(max(p.x,area.minX),max(area.minX,area.maxX-s.width)),y:min(max(p.y,area.minY),max(area.minY,area.maxY-s.height)),width:s.width,height:s.height)
            return (r,cost(r)+CGFloat(n)*4+hypot(r.minX-p.x,r.minY-p.y)*2)
        }.min{$0.1<$1.1}!.0
    }
    /// Each number sits on a corner of its box, clear of the other boxes and numbers. A small thing isn't covered at all.
    static func place(_ boxes:[CGRect],in area:CGRect,clear pill:CGRect?=nil)->[CGRect] {
        var out=[CGRect]()
        for (i,b) in boxes.enumerated() {
            let d=badge,big=b.width>64 && b.height>40,over:CGFloat=big ? 9:3
            let spots=[CGPoint(x:b.minX+over-d,y:b.minY+over-d),CGPoint(x:b.maxX-over,y:b.minY+over-d),CGPoint(x:b.minX+over-d,y:b.maxY-over),CGPoint(x:b.maxX-over,y:b.maxY-over),
                       CGPoint(x:b.minX-d-4,y:b.midY-d/2),CGPoint(x:b.maxX+4,y:b.midY-d/2),CGPoint(x:b.minX,y:b.minY-d-4),CGPoint(x:b.minX,y:b.maxY+4),CGPoint(x:b.minX+7,y:b.minY+7)]
            let done=out
            out.append(best(spots,CGSize(width:d,height:d),in:area){r in
                // Touching the edge of a neighbour is fine. Lying on it is not.
                let numbers=done.map{shared(r.insetBy(dx:-3,dy:-3),$0)*8}.reduce(0,+),under=pill.map{shared(r,$0)*20} ?? 0
                return numbers+under+boxes.enumerated().map{$0.offset==i ? shared(r,$0.element)*0.15:shared(r,$0.element.insetBy(dx:6,dy:6))*2}.reduce(0,+)
            })
        }
        return out
    }
}

struct MarkupView:View {
    @ObservedObject var m:Markup
    /// The screen it lies on. Notes on another one are clipped away there and drawn here.
    var screen=CGRect.zero
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        let open=m.notes.first{$0.id==m.expanded && $0.state != .away}
        ZStack(alignment:.topLeading){
            Color.clear
            Group {
            ForEach(m.notes){n in
                outline(n,chosen:open?.id==n.id,quiet:open != nil && open?.id != n.id)
                    .transition(reduce ? .opacity:.scale(scale:0.82).combined(with:.opacity))
            }
            ForEach(m.notes){n in
                number(n,chosen:open?.id==n.id)
                    .transition(reduce ? .opacity:.scale(scale:0.2).combined(with:.opacity))
            }
            if let open {
                // One card for all of them: it glides from number to number.
                let r=m.card(open)
                NoteCard(note:open,place:(m.notes.firstIndex{$0.id==open.id} ?? 0)+1,count:m.notes.count,keys:m.pinned==open.id,tint:m.tint)
                    .frame(width:r.width,height:r.height)
                    .transition(reduce ? .opacity:.scale(scale:0.5,anchor:UnitPoint(x:min(1,max(0,(open.label.midX-r.minX)/r.width)),y:open.label.midY<r.midY ? 0:1)).combined(with:.opacity))
                    .offset(x:r.minX,y:r.minY).zIndex(4)
            }
            }.offset(x:-screen.minX,y:-screen.minY)
        }.ignoresSafeArea().accessibilityHidden(true)
    }
    private func fade(_ n:Markup.Note)->Double {n.state == .here ? 1:n.state == .moving ? 0.35:0}
    /// Bright, with a dark edge on both sides, so it shows on any page in either theme.
    private func outline(_ n:Markup.Note,chosen:Bool,quiet:Bool)->some View {
        let shape=RoundedRectangle(cornerRadius:min(10,n.box.height/2,n.box.width/2),style:.continuous)
        return shape.fill(m.tint.opacity(chosen ? 0.16:0))
            .overlay{shape.inset(by:-1).strokeBorder(.black.opacity(0.5),lineWidth:chosen ? 5:4)}
            .overlay{shape.strokeBorder(m.tint,lineWidth:chosen ? 3:2)}
            .frame(width:n.box.width,height:n.box.height)
            .scaleEffect(n.state == .away && !reduce ? 0.94:1)
            .opacity(fade(n)*(quiet ? 0.45:1))
            .offset(x:n.box.minX,y:n.box.minY)
    }
    private func number(_ n:Markup.Note,chosen:Bool)->some View {
        Text("\(n.id)").font(.system(size:13,weight:.bold,design:.rounded)).monospacedDigit()
            .foregroundStyle(chosen ? m.tint:Color(white:0.07))
            .frame(width:Markup.badge,height:Markup.badge)
            .background(chosen ? Color(white:0.1):m.tint,in:Circle())
            .overlay{Circle().strokeBorder(chosen ? m.tint:Color(white:0.1),lineWidth:chosen ? 2:1.5)}
            .shadow(color:.black.opacity(0.3),radius:4,y:2)
            .scaleEffect(reduce ? 1:n.state == .away ? 0.4:chosen ? 1.14:1)
            .opacity(fade(n))
            .offset(x:n.label.minX,y:n.label.minY)
    }
}

private struct NoteCard:View {
    let note:Markup.Note,place:Int,count:Int,keys:Bool,tint:Color
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:16,style:.continuous)
        VStack(alignment:.leading,spacing:0){
            VStack(alignment:.leading,spacing:3){
                if !note.parts.name.isEmpty {Text(note.parts.name).font(.system(size:14,weight:.semibold)).foregroundStyle(.white)}
                if !note.parts.more.isEmpty {Text(note.parts.more).font(.system(size:13)).foregroundStyle(.white.opacity(0.84))}
            }.fixedSize(horizontal:false,vertical:true).padding(.horizontal,Markup.inset).padding(.top,12)
                .id("\(note.id)"+note.text).transition(.opacity)
            Spacer(minLength:0)
            HStack(spacing:0){
                if keys {
                    if count>1 {
                        Image(systemName:"chevron.left").frame(width:28)
                        Text("\(place) of \(count)").monospacedDigit().frame(width:44)
                        Image(systemName:"chevron.right").frame(width:28)
                    }
                    Spacer(minLength:0)
                    Text("Clear").frame(width:50)
                } else {
                    Text("Click \(note.id) to keep open").padding(.leading,Markup.inset-4)
                    Spacer(minLength:0)
                }
            }.font(.system(size:11.5,weight:.medium)).foregroundStyle(.white.opacity(keys ? 0.78:0.55)).lineLimit(1)
                .padding(.horizontal,4).frame(height:Markup.footer-2).padding(.bottom,2)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .background(Color(white:0.1).opacity(0.97),in:shape)
        .overlay{shape.strokeBorder(.white.opacity(0.16),lineWidth:0.75)}
        .clipShape(shape)
        .shadow(color:.black.opacity(0.3),radius:14,y:6)
    }
}
