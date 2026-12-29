import SwiftUI
import AppKit

/// Numbered notes drawn over the things they explain. The drawing is click-through: only the numbers, and the open
/// note's own keys, take clicks. Notes stay until you clear them or ask for new ones, and follow what they are about.
final class Markup:ObservableObject {
    static let shared=Markup()
    struct Note:Identifiable,Equatable {
        let id:Int
        var text:String
        /// From the top left of the screen it is on.
        var box:CGRect
        var label=CGRect.zero
        var state=State.here
        enum State {case here,moving,away,behind}
        var out:Bool {state == .away || state == .behind}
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
    /// The app they are in, while all of them are behind another one. They wait as one small tag instead of vanishing.
    @Published fileprivate(set) var parked:String?
    static let tagHeight:CGFloat=32
    func waiting()->String {"\(notes.count) \(notes.count==1 ? "note":"notes") in \(parked ?? "")"}
    /// Where that tag is, and the ✕ in it.
    func tagPlace()->(all:CGRect,clear:CGRect) {
        let w=min(320,ceil((waiting() as NSString).size(withAttributes:[.font:Self.tagFont]).width)+72),area=bounds
        let all=CGRect(x:area.maxX-w-8,y:area.maxY-Self.tagHeight-8,width:w,height:Self.tagHeight)
        return (all,CGRect(x:all.maxX-30,y:all.minY,width:30,height:Self.tagHeight))
    }
    static let most=12,badge:CGFloat=26
    /// Every note says what it is about, all the time. Off: only its number, and the words when you point at it.
    static var words:Bool {Habit.on(Habit.words)}
    static let tagFont=NSFont.systemFont(ofSize:12.5,weight:.semibold),longest:CGFloat=200
    static func title(_ n:Note)->String {n.parts.name.isEmpty ? n.parts.more:n.parts.name}
    static func tag(_ n:Note)->CGSize {
        guard words,!title(n).isEmpty else{return CGSize(width:badge,height:badge)}
        return CGSize(width:badge+min(longest,ceil((title(n) as NSString).size(withAttributes:[.font:tagFont]).width)+2)+15,height:badge)
    }

    private var panel:NSPanel?,screen:NSScreen?,watch=[Any](),notices=[NSObjectProtocol](),owner:UUID?
    private var pads=[String:NSPanel]()
    private let follow=Follow()
    private var replaceOnMark=false,settling:DispatchWorkItem?,began=0.0,reported=0.0,escaped=0.0
    /// Notes of a Flick that is waiting its turn in the row.
    private struct Kept {let notes:[Note],pinned:Int?,screen:NSScreen,holds:[Follow.Hold]}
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
    /// Escape is pressed for many other reasons, so once only closes the open note. Twice clears them all.
    func escape(){
        if Self.now-escaped<0.6 {clear();return}
        escaped=Self.now
        if pinned != nil {open(nil)}
    }
    func toggle(_ id:Int){open(pinned==id ? nil:id)}
    func step(_ by:Int){
        let seen=notes.filter{!$0.out},all=(seen.isEmpty ? notes:seen).map(\.id)
        guard !all.isEmpty else{return}
        guard let now=pinned,let at=all.firstIndex(of:now) else{open(by>0 ? all.first:all.last);return}
        open(all[(at+by+all.count)%all.count])
    }

    func add(_ box:CGRect,_ text:String,for a:Agent){
        guard let primary=NSScreen.screens.first,box.width>1,box.height>1 else{return}
        let flipped=CGRect(x:box.minX,y:primary.frame.maxY-box.maxY,width:box.width,height:box.height)
        guard let home=NSScreen.screens.first(where:{$0.frame.contains(CGPoint(x:flipped.midX,y:flipped.midY))}) else{return}
        if owner != a.ident || screen != home || replaceOnMark {clear()}
        guard notes.count<Self.most else{return}
        owner=a.ident;screen=home;tint=a.signal(.dark)
        if notes.isEmpty {began=Self.now}
        let id=(notes.last?.id ?? 0)+1
        var next=notes+[Note(id:id,text:text,box:local(box))]
        // A set arrives one by one and is laid out as a whole. Whatever is there already stays put after that.
        arrange(&next,all:Self.now-began<0.6)
        withAnimation(Self.motion){notes=next}
        show(home);aim();follow.hold(id,box)
    }
    /// More about one that is already there.
    func rewrite(_ id:Int,_ text:String,for a:Agent){
        guard owner==a.ident,let at=notes.firstIndex(where:{$0.id==id}),!text.isEmpty else{return}
        withAnimation(Self.motion){notes[at].text=text};open(id);aim()
    }
    func clear(for a:Agent?=nil){
        if let a {kept[a.ident]=nil}
        guard a==nil || a?.ident==owner,!notes.isEmpty || panel != nil else{return}
        follow.stop();settling?.cancel()
        withAnimation(.easeOut(duration:0.16)){notes=[];hovered=nil;pinned=nil;parked=nil}
        for w in watch {NSEvent.removeMonitor(w)};watch=[]
        for n in notices {NSWorkspace.shared.notificationCenter.removeObserver(n)};notices=[]
        for pad in pads.values {pad.orderOut(nil);pad.contentView=nil}
        pads.removeAll();replaceOnMark=false
        let old=panel;panel=nil;screen=nil;owner=nil
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){old?.orderOut(nil)}
    }
    /// A Flick that steps aside takes its notes with it, and brings them back.
    func fold(for a:Agent){
        guard owner==a.ident,!notes.isEmpty,let screen else{return}
        let set=Kept(notes:notes,pinned:pinned,screen:screen,holds:follow.kept())
        clear();kept[a.ident]=set
    }
    func unfold(for a:Agent){
        guard let set=kept.removeValue(forKey:a.ident),NSScreen.screens.contains(set.screen) else{return}
        clear();owner=a.ident;screen=set.screen;tint=a.signal(.dark)
        withAnimation(Self.motion){notes=set.notes;pinned=set.pinned}
        show(set.screen);aim();follow.take(set.holds)
    }
    /// Flick itself did something that could have moved the page.
    func stir(){if panel != nil {follow.stir()}}
    /// For drawing without a screen.
    func preview(_ n:[Note],_ t:Color,in app:String?=nil){notes=n;tint=t;parked=app}
    static var motion:Animation {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration:0.14):.spring(duration:0.3,bounce:0.14)}

    // MARK: Staying with things

    private var corner:CGPoint {
        guard let primary=NSScreen.screens.first,let screen else{return .zero}
        return CGPoint(x:screen.frame.minX,y:primary.frame.maxY-screen.frame.maxY)
    }
    private func local(_ r:CGRect)->CGRect {r.offsetBy(dx:-corner.x,dy:-corner.y).insetBy(dx:-4,dy:-4)}
    func moved(_ spots:[Int:Follow.Spot]){
        var next=notes
        for i in next.indices {
            guard let spot=spots[next[i].id] else{continue}
            switch spot {
            case .at(let r):
                let box=local(r)
                next[i].label=next[i].label.offsetBy(dx:box.minX-next[i].box.minX,dy:box.minY-next[i].box.minY);next[i].box=box
                next[i].state = .here
            case .moving:next[i].state = .moving
            case .away:next[i].state = .away
            case .behind:next[i].state = .behind
            }
        }
        guard next != notes else{return}
        let parked = !next.isEmpty && next.allSatisfy(\.out) && next.contains{$0.state == .behind}
        if parked != (self.parked != nil) {
            if parked {
                follow.app{[weak self] name in
                    guard let self,self.notes.allSatisfy(\.out) else{return}
                    withAnimation(Self.motion){self.parked=name};self.aim()
                }
            } else {withAnimation(Self.motion){self.parked=nil}}
        }
        if let h=hovered,next.first(where:{$0.id==h})?.state != .here {hovered=nil}
        // Some apps say where things are only a few times a second. The notes glide over those gaps instead of jumping.
        let now=Self.now,gap=now-reported;reported=now
        if gap<0.03 || Self.still {notes=next} else {withAnimation(.linear(duration:min(0.1,gap))){notes=next}}
        for pad in pads.values {pad.ignoresMouseEvents=true}
        settling?.cancel()
        let task=DispatchWorkItem{[weak self] in
            guard let self else{return}
            var tidy=self.notes;self.arrange(&tidy,all:false)
            if tidy != self.notes {withAnimation(.easeOut(duration:0.14)){self.notes=tidy}}
            self.aim()
        }
        settling=task;DispatchQueue.main.asyncAfter(deadline:.now()+0.35,execute:task)
    }
    /// The setting for their words was changed.
    func again(){guard !notes.isEmpty else{return};hovered=nil;var next=notes;arrange(&next,all:true);notes=next;aim()}
    /// Its window was closed.
    private func gone(_ ids:[Int]){
        if ids.count>=notes.count {clear();return}
        withAnimation(Self.motion){notes.removeAll{ids.contains($0.id)}}
        if let p=pinned,ids.contains(p) {pinned=nil}
        aim()
    }
    /// `all`: from nothing. Otherwise a label keeps its place beside its thing unless it has gone off the screen or onto another.
    private func arrange(_ list:inout [Note],all:Bool){
        let seen=list.indices.filter{!list[$0].out},area=bounds.insetBy(dx:-8,dy:-8)
        var fixed=[CGRect]()
        let keep=seen.map{i->CGRect? in
            let l=list[i].label
            guard !all,l.width>0,l.size==Self.tag(list[i]),area.contains(l),!fixed.contains(where:{$0.intersects(l)}) else{return nil}
            fixed.append(l);return l
        }
        guard keep.contains(where:{$0==nil}) else{return}
        let places=Self.place(seen.map{list[$0].box},seen.map{Self.tag(list[$0])},in:bounds,keep:keep)
        for (i,p) in zip(seen,places) {list[i].label=p}
    }
    private static var now:Double {ProcessInfo.processInfo.systemUptime}
    private static var still:Bool {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}

    // MARK: Windows

    /// Your screenshots and recordings show them. Flick looks at one window at a time, so they aren't in what it sees.
    /// `defaults write local.srihari.Flick notesInPictures -bool false` keeps them out.
    private static var inPictures:NSWindow.SharingType {UserDefaults.standard.object(forKey:"notesInPictures") as? Bool==false ? .none:.readOnly}
    private func show(_ home:NSScreen){
        guard panel==nil else{return}
        let p=NSPanel(contentRect:home.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=false;p.ignoresMouseEvents=true;p.hidesOnDeactivate=false
        // Beneath the pill.
        p.level=NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue-1);p.sharingType=Self.inPictures
        p.collectionBehavior=[.fullScreenAuxiliary,.canJoinAllSpaces,.stationary,.ignoresCycle]
        p.contentView=NSHostingView(rootView:MarkupView(m:self));p.setFrame(home.frame,display:true)
        p.orderFrontRegardless();panel=p
        if let m=NSEvent.addGlobalMonitorForEvents(matching:.keyDown,handler:{[weak self] e in if e.keyCode==53 {self?.escape()};self?.follow.stir()}) {watch.append(m)}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.scrollWheel,.leftMouseDragged,.leftMouseUp,.magnify],handler:{[weak self] e in
            self?.follow.stir(at:CGEvent(source:nil)?.location,rolling:e.type != .leftMouseUp)
        }) {watch.append(m)}
        for name in [NSWorkspace.didActivateApplicationNotification,NSWorkspace.activeSpaceDidChangeNotification] {
            notices.append(NSWorkspace.shared.notificationCenter.addObserver(forName:name,object:nil,queue:.main){[weak self] _ in self?.follow.stir()})
        }
    }
    /// Puts something to click under each number, and under the open note's keys.
    private func aim(){
        guard let screen,let panel else{return}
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
        if let parked {
            let r=tagPlace()
            want["parked"]=(CGRect(x:r.all.minX,y:r.all.minY,width:r.all.width-30,height:r.all.height),"Show the notes in \(parked)",{[weak self] in self?.follow.bringBack()},nil)
            want["clear"]=(r.clear,"Clear all notes",{[weak self] in self?.clear()},nil)
        }
        for (key,pad) in pads where want[key]==nil {pad.orderOut(nil);pad.contentView=nil;pads[key]=nil}
        for (key,(r,name,act,note)) in want {
            let rect=CGRect(x:screen.frame.minX+r.minX,y:screen.frame.maxY-r.maxY,width:r.width,height:r.height)
            let pad=pads[key] ?? NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            if pads[key]==nil {
                pad.isOpaque=false;pad.backgroundColor = .clear;pad.hasShadow=false;pad.hidesOnDeactivate=false
                pad.level=panel.level;pad.collectionBehavior=panel.collectionBehavior;pad.sharingType=Self.inPictures
                let host=FirstClickHost(rootView:Button(action:act){Color.black.opacity(0.01).contentShape(Rectangle())}.buttonStyle(.plain)
                    .accessibilityLabel(name).onHover{[weak self] inside in
                        guard let self,let note,!Self.words else{return}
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

    var bounds:CGRect {CGRect(origin:.zero,size:screen?.frame.size ?? CGSize(width:900,height:560)).insetBy(dx:10,dy:34)}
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
        let s=Self.size(n),area=bounds,gap:CGFloat=8,l=n.label,b=n.box
        let spots=[CGPoint(x:l.minX,y:l.maxY+gap),CGPoint(x:l.minX,y:l.minY-gap-s.height),CGPoint(x:l.maxX+gap,y:l.minY),CGPoint(x:l.minX-gap-s.width,y:l.minY),
                   CGPoint(x:l.maxX-s.width,y:l.maxY+gap),CGPoint(x:l.maxX-s.width,y:l.minY-gap-s.height),
                   // Beside the thing itself, when it is tall or wide.
                   CGPoint(x:b.maxX+gap,y:l.minY),CGPoint(x:b.minX-gap-s.width,y:l.minY),CGPoint(x:b.minX,y:b.maxY+gap),CGPoint(x:b.minX,y:b.minY-gap-s.height),CGPoint(x:l.maxX+gap,y:l.maxY+gap)]
        // Clear of the thing it explains first, then of the other numbers.
        return Self.best(spots,s,in:area){r in
            Self.shared(r,b)*20+(Self.shared(r,l)>0 ? 1e7:0)+self.notes.filter{$0.id != n.id && !$0.out}.map{Self.shared(r,$0.label)*14+Self.shared(r,$0.box)}.reduce(0,+)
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
    static func place(_ boxes:[CGRect],_ sizes:[CGSize],in area:CGRect,keep:[CGRect?]=[])->[CGRect] {
        guard sizes.contains(where:{$0.width>badge}) else{return place(boxes,in:area,keep:keep)}
        let kept=keep.compactMap{$0}
        var out=[CGRect]()
        for (i,b) in boxes.enumerated() {
            if i<keep.count,let k=keep[i] {out.append(k);continue}
            let s=sizes[i],big=b.width>s.width+24 && b.height>s.height*3
            var spots=[CGPoint]()
            // Above or below it, further out while others are in the way, as over a row of buttons.
            for k in 0..<7 {
                let up=b.minY-6-s.height-CGFloat(k)*(s.height+5),down=b.maxY+6+CGFloat(k)*(s.height+5)
                for y in [up,down] {for x in [b.minX,b.maxX-s.width,b.midX-s.width/2] {spots.append(CGPoint(x:x,y:y))}}
                if k==0 {spots+=[CGPoint(x:b.maxX+6,y:b.midY-s.height/2),CGPoint(x:b.minX-6-s.width,y:b.midY-s.height/2)]}
            }
            if big {spots.insert(CGPoint(x:b.minX+7,y:b.minY+7),at:2)}
            let done=out+kept
            out.append(best(spots,s,in:area){r in
                done.map{shared(r.insetBy(dx:-4,dy:-3),$0)*9}.reduce(0,+)+boxes.enumerated().map{$0.offset==i ? shared(r,$0.element)*(big ? 0:4):shared(r,$0.element)*(($0.element.width*$0.element.height)>60000 ? 0.2:3)}.reduce(0,+)
            })
        }
        return out
    }
    static func place(_ boxes:[CGRect],in area:CGRect,keep:[CGRect?]=[])->[CGRect] {
        var out=[CGRect]();let kept=keep.compactMap{$0}
        for (i,b) in boxes.enumerated() {
            if i<keep.count,let k=keep[i] {out.append(k);continue}
            let d=badge,big=b.width>64 && b.height>40,over:CGFloat=big ? 9:3
            let spots=[CGPoint(x:b.minX+over-d,y:b.minY+over-d),CGPoint(x:b.maxX-over,y:b.minY+over-d),CGPoint(x:b.minX+over-d,y:b.maxY-over),CGPoint(x:b.maxX-over,y:b.maxY-over),
                       CGPoint(x:b.minX-d-4,y:b.midY-d/2),CGPoint(x:b.maxX+4,y:b.midY-d/2),CGPoint(x:b.minX,y:b.minY-d-4),CGPoint(x:b.minX,y:b.maxY+4),CGPoint(x:b.minX+7,y:b.minY+7)]
            let done=out+kept
            out.append(best(spots,CGSize(width:d,height:d),in:area){r in
                done.map{shared(r.insetBy(dx:-3,dy:-3),$0)*8}.reduce(0,+)+boxes.enumerated().map{$0.offset==i ? shared(r,$0.element)*0.15:shared(r,$0.element)*2}.reduce(0,+)
            })
        }
        return out
    }
}

struct MarkupView:View {
    @ObservedObject var m:Markup
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        let open=m.notes.first{$0.id==m.expanded && !$0.out}
        ZStack(alignment:.topLeading){
            Color.clear
            ForEach(m.notes){n in
                outline(n,chosen:open?.id==n.id,quiet:open != nil && open?.id != n.id)
                    .transition(reduce ? .opacity:.scale(scale:0.96).combined(with:.opacity))
            }
            ForEach(m.notes){n in lead(n).transition(.opacity)}
            ForEach(m.notes){n in
                number(n,chosen:open?.id==n.id)
                    .transition(reduce ? .opacity:.scale(scale:0.85).combined(with:.opacity))
            }
            if let open {
                // One card for all of them: it glides from number to number.
                let r=m.card(open)
                NoteCard(note:open,place:(m.notes.firstIndex{$0.id==open.id} ?? 0)+1,count:m.notes.count,keys:m.pinned==open.id,tint:m.tint)
                    .frame(width:r.width,height:r.height)
                    .transition(reduce ? .opacity:.scale(scale:0.88,anchor:UnitPoint(x:min(1,max(0,(open.label.midX-r.minX)/r.width)),y:open.label.midY<r.midY ? 0:1)).combined(with:.opacity))
                    .offset(x:r.minX,y:r.minY).zIndex(4)
            }
            if m.parked != nil {
                let r=m.tagPlace().all
                HStack(spacing:8){
                    Circle().fill(m.tint).frame(width:9,height:9)
                    Text(m.waiting()).font(.system(size:12.5,weight:.semibold)).foregroundStyle(.white).lineLimit(1)
                    Spacer(minLength:0)
                    Image(systemName:"xmark").font(.system(size:10,weight:.bold)).foregroundStyle(.white.opacity(0.7)).frame(width:12)
                }.padding(.leading,12).padding(.trailing,10).frame(width:r.width,height:r.height)
                    .background(Color(white:0.1).opacity(0.96),in:RoundedRectangle(cornerRadius:r.height/2-0.5,style:.circular)).overlay{RoundedRectangle(cornerRadius:r.height/2-0.5,style:.circular).strokeBorder(.white.opacity(0.18),lineWidth:0.75)}
                    .shadow(color:.black.opacity(0.3),radius:4,y:2)
                    .transition(reduce ? .opacity:.scale(scale:0.9,anchor:.bottomTrailing).combined(with:.opacity)).offset(x:r.minX,y:r.minY)
            }
        }.ignoresSafeArea().accessibilityHidden(true)
    }
    private func fade(_ n:Markup.Note)->Double {n.out ? 0:1}
    /// Bright, with a dark edge on both sides, so it shows on any page in either theme.
    private func outline(_ n:Markup.Note,chosen:Bool,quiet:Bool)->some View {
        let shape=RoundedRectangle(cornerRadius:min(10,n.box.height/2,n.box.width/2),style:.continuous)
        return shape.fill(m.tint.opacity(chosen ? 0.16:0))
            .overlay{shape.inset(by:-1).strokeBorder(.black.opacity(0.5),lineWidth:chosen ? 5:4)}
            .overlay{shape.strokeBorder(m.tint,lineWidth:chosen ? 3:2)}
            .frame(width:n.box.width,height:n.box.height)
            .opacity(fade(n))
            .offset(x:n.box.minX,y:n.box.minY)
    }
    private func number(_ n:Markup.Note,chosen:Bool)->some View {
        let said=Markup.words && !Markup.title(n).isEmpty,shape=RoundedRectangle(cornerRadius:Markup.badge/2-0.5,style:.circular)
        return HStack(spacing:0){
            badge(n,chosen:chosen)
            if said {
                Text(Markup.title(n)).font(.system(size:12.5,weight:.semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.tail)
                    .padding(.leading,6).padding(.trailing,9).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
        .frame(width:n.label.width>0 ? n.label.width:Markup.tag(n).width,height:Markup.badge)
        .background(Color(white:0.1).opacity(said ? 0.96:0),in:shape)
        .overlay{if said {shape.strokeBorder(chosen ? m.tint:.white.opacity(0.18),lineWidth:chosen ? 1.5:0.75)}}
        .shadow(color:.black.opacity(0.3),radius:4,y:2)
        .opacity(fade(n))
        .offset(x:n.label.minX,y:n.label.minY)
    }
    /// From the words to the thing, when they had to go further away.
    private func lead(_ n:Markup.Note)->some View {
        let l=n.label,b=n.box,above=l.maxY<b.minY,gap=above ? b.minY-l.maxY:l.minY-b.maxY
        let x=min(max(b.midX,l.minX+13),l.maxX-13)
        return Path{p in
            guard Markup.words,gap>12 else{return}
            p.move(to:CGPoint(x:x,y:above ? l.maxY:l.minY));p.addLine(to:CGPoint(x:min(max(x,b.minX+3),b.maxX-3),y:above ? b.minY:b.maxY))
        }.stroke(m.tint,style:StrokeStyle(lineWidth:1.5,lineCap:.round)).opacity(fade(n))
    }
    private func badge(_ n:Markup.Note,chosen:Bool)->some View {
        Text("\(n.id)").font(.system(size:13,weight:.bold,design:.rounded)).monospacedDigit()
            .foregroundStyle(chosen ? m.tint:Color(white:0.07))
            .frame(width:Markup.badge,height:Markup.badge)
            .background(chosen ? Color(white:0.1):m.tint,in:Circle())
            .overlay{Circle().strokeBorder(chosen ? m.tint:Color(white:0.1),lineWidth:chosen ? 2:1.5)}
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
