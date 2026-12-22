import SwiftUI
import AppKit

/// Numbered notes drawn over whatever is on screen, so “explain this” and “show me how” can point at the real thing.
/// They never take a click. Click what one of them is about and it goes, which makes a list of steps something you can
/// follow. Click elsewhere, scroll, switch apps or press Escape and they all go: they were about what was there.
final class Markup:ObservableObject {
    static let shared=Markup()
    struct Note:Identifiable,Equatable {
        let id:Int
        let text:String
        /// From the top left of the screen it is on.
        let box:CGRect
        var label=CGRect.zero
    }
    @Published fileprivate(set) var notes=[Note]()
    @Published fileprivate(set) var tint=Color.mint
    private var panel:NSPanel?,screen:NSScreen?,watch=[Any](),switched:NSObjectProtocol?,owner:UUID?
    static let most=12

    func add(_ box:CGRect,_ text:String,for a:Agent){
        guard let primary=NSScreen.screens.first,box.width>1,box.height>1,notes.count<Self.most else{return}
        let flipped=CGRect(x:box.minX,y:primary.frame.maxY-box.maxY,width:box.width,height:box.height)
        guard let home=NSScreen.screens.first(where:{$0.frame.contains(CGPoint(x:flipped.midX,y:flipped.midY))}) else{return}
        if owner != a.ident || screen != home {clear()}
        owner=a.ident;screen=home
        tint=a.signal(NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .dark:.light)
        let local=CGRect(x:flipped.minX-home.frame.minX,y:home.frame.maxY-flipped.maxY,width:flipped.width,height:flipped.height).insetBy(dx:-4,dy:-4)
        var next=notes+[Note(id:(notes.last?.id ?? 0)+1,text:text,box:local)]
        let places=Self.place(next.map(\.box),next.map{Self.size($0.text)},in:CGRect(origin:.zero,size:home.frame.size).insetBy(dx:10,dy:34))
        for i in next.indices {next[i].label=places[i]}
        withAnimation(Self.motion){notes=next}
        show(home)
    }
    func clear(for a:Agent?=nil){
        guard a==nil || a?.ident==owner,!notes.isEmpty || panel != nil else{return}
        withAnimation(.easeOut(duration:0.16)){notes=[]}
        for w in watch {NSEvent.removeMonitor(w)};watch=[]
        if let s=switched {NSWorkspace.shared.notificationCenter.removeObserver(s);switched=nil}
        let old=panel;panel=nil;screen=nil;owner=nil
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2){old?.orderOut(nil)}
    }
    /// For drawing without a screen.
    func preview(_ n:[Note],_ t:Color){notes=n;tint=t}
    static var motion:Animation {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .easeOut(duration:0.14):.spring(duration:0.42,bounce:0.34)}

    private func show(_ home:NSScreen){
        guard panel==nil else{return}
        let p=NSPanel(contentRect:home.frame,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=false;p.ignoresMouseEvents=true;p.hidesOnDeactivate=false
        // Beneath the pill, and never in a picture Flick takes of the screen.
        p.level=NSWindow.Level(rawValue:NSWindow.Level.statusBar.rawValue-1);p.sharingType = .none
        p.collectionBehavior=[.fullScreenAuxiliary,.transient,.ignoresCycle]
        p.contentView=NSHostingView(rootView:MarkupView(m:self));p.setFrame(home.frame,display:true)
        p.orderFrontRegardless();panel=p
        let mine:(NSEvent)->Bool={$0.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID)==0}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown],handler:{[weak self] e in if mine(e) {self?.clicked(NSEvent.mouseLocation)}}) {watch.append(m)}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.scrollWheel],handler:{[weak self] e in if abs(e.scrollingDeltaY)+abs(e.scrollingDeltaX)>1 {self?.clear()}}) {watch.append(m)}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.keyDown],handler:{[weak self] e in if e.keyCode==53 {self?.clear()}}) {watch.append(m)}
        switched=NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didActivateApplicationNotification,object:nil,queue:.main){[weak self] n in
            guard (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier != getpid() else{return}
            MainActor.assumeIsolated {self?.clear()}
        }
    }
    func clicked(_ at:NSPoint){
        guard let home=screen else{return}
        let p=CGPoint(x:at.x-home.frame.minX,y:home.frame.maxY-at.y)
        guard let hit=notes.filter({$0.box.contains(p)}).min(by:{$0.box.width*$0.box.height<$1.box.width*$1.box.height}) else{clear();return}
        if notes.count==1 {clear()} else {withAnimation(Self.motion){notes.removeAll{$0.id==hit.id}}}
    }

    static let font=NSFont.systemFont(ofSize:13,weight:.semibold),widest:CGFloat=260
    static func size(_ text:String)->CGSize {
        let words=text.isEmpty ? .zero:(text as NSString).boundingRect(with:NSSize(width:widest,height:200),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).size
        return CGSize(width:text.isEmpty ? 26:ceil(words.width)+26+17,height:max(26,ceil(words.height)+10))
    }
    /// Puts every label beside its box, clear of the other boxes and labels and on the screen. When nowhere is clear,
    /// the place that covers least.
    static func place(_ boxes:[CGRect],_ sizes:[CGSize],in area:CGRect)->[CGRect] {
        var out=[CGRect]()
        for (i,b) in boxes.enumerated() {
            let s=sizes[i],gap:CGFloat=6
            let spots=[CGPoint(x:b.minX,y:b.maxY+gap),CGPoint(x:b.minX,y:b.minY-gap-s.height),CGPoint(x:b.maxX+gap,y:b.midY-s.height/2),CGPoint(x:b.minX-gap-s.width,y:b.midY-s.height/2),
                       CGPoint(x:b.maxX-s.width,y:b.maxY+gap),CGPoint(x:b.maxX-s.width,y:b.minY-gap-s.height),CGPoint(x:b.minX+gap,y:b.minY+gap),CGPoint(x:b.maxX-s.width-gap,y:b.maxY-s.height-gap)]
            func cost(_ r:CGRect,_ n:Int)->CGFloat {
                func shared(_ o:CGRect)->CGFloat {let x=r.intersection(o);return x.isNull ? 0:x.width*x.height}
                let off=r.width*r.height-shared(area)
                return off*20+out.map(shared).reduce(0,+)*6+boxes.enumerated().map{$0.offset==i ? shared($0.element)*0.5:shared($0.element)*2}.reduce(0,+)+CGFloat(n)
            }
            let best=spots.enumerated().map{(n,p)->(CGRect,CGFloat) in
                // Slid back on screen first: a label by the edge can usually still sit against its box.
                let r=CGRect(x:min(max(p.x,area.minX),max(area.minX,area.maxX-s.width)),y:min(max(p.y,area.minY),max(area.minY,area.maxY-s.height)),width:s.width,height:s.height)
                return (r,cost(r,n))
            }.min{$0.1<$1.1}!
            out.append(best.0)
        }
        return out
    }
}

struct MarkupView:View {
    @ObservedObject var m:Markup
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        ZStack(alignment:.topLeading){
            Color.clear
            ForEach(m.notes){n in
                let r=min(10,n.box.height/2,n.box.width/2),shape=RoundedRectangle(cornerRadius:r,style:.continuous)
                shape.fill(m.tint.opacity(0.1))
                    .overlay{shape.strokeBorder(.white.opacity(0.85),lineWidth:4)}
                    .overlay{shape.inset(by:0.75).strokeBorder(m.tint,lineWidth:2.5)}
                    .frame(width:n.box.width,height:n.box.height)
                    .transition(reduce ? .opacity:.scale(scale:0.86).combined(with:.opacity))
                    .offset(x:n.box.minX,y:n.box.minY)
                HStack(alignment:.top,spacing:7){
                    Text("\(n.id)").font(.system(size:12,weight:.bold)).monospacedDigit().foregroundStyle(.black.opacity(0.85)).frame(width:18,height:18).background(m.tint.mix(with:.white,by:0.25),in:Circle())
                    if !n.text.isEmpty {Text(n.text).font(.system(size:13,weight:.semibold)).foregroundStyle(.white).fixedSize(horizontal:false,vertical:true).padding(.vertical,1)}
                }
                .padding(.leading,4).padding(.trailing,n.text.isEmpty ? 4:12).padding(.vertical,4)
                .frame(width:n.label.width,height:n.label.height,alignment:.topLeading)
                // Dark on every background: it has to read over anything.
                .background(Color(red:0.09,green:0.11,blue:0.13).opacity(0.94),in:RoundedRectangle(cornerRadius:13,style:.continuous))
                .overlay{RoundedRectangle(cornerRadius:13,style:.continuous).strokeBorder(.white.opacity(0.18),lineWidth:0.75)}
                .shadow(color:.black.opacity(0.28),radius:6,y:2)
                .transition(reduce ? .opacity:.scale(scale:0.5,anchor:n.label.minY>=n.box.maxY ? .topLeading:.bottomLeading).combined(with:.opacity))
                .offset(x:n.label.minX,y:n.label.minY)
            }
        }.ignoresSafeArea().accessibilityHidden(true)
    }
}
