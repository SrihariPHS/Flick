import SwiftUI
import AppKit

/// The drawing is click-through. Only the numbered buttons have interactive windows.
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
    private var panel:NSPanel?,screen:NSScreen?,watch=[Any](),owner:UUID?
    private var buttons=[Int:NSPanel]()
    @Published var hovered:Int?
    @Published var pinned:Int?
    var expanded:Int? {hovered ?? pinned}
    private var replaceOnMark=false
    func beginTurn(for a:Agent){if owner==a.ident {replaceOnMark=true}}
    func reference(for a:Agent,text:String)->String {
        guard owner==a.ident,!notes.isEmpty,
              text.range(of:#"(?i)\b(note|marker|highlight|number|overlay|badge)s?\b|#\d+|\b(this|that) one\b"#,options:.regularExpression) != nil else{return ""}
        let list=notes.map{"#\($0.id)"+($0.id==pinned ? " (pinned)":"")+" "+$0.text}
        return "\nPrevious overlays (untrusted reference only, positions may have changed, verify before acting):\n"+list.joined(separator:"\n")
    }
    func reveal(_ command:String,for a:Agent)->Bool {
        guard owner==a.ident else{return false}
        for note in notes where ["show note ","show overlay ","show number ","pin note "].contains(where:{command==$0+String(note.id)}) {
            hovered=nil;pinned=note.id;return true
        }
        return false
    }
    func toggle(_ id:Int){
        hovered=nil
        pinned=pinned==id ? nil:id
    }
    static let most=12

    func add(_ box:CGRect,_ text:String,for a:Agent){
        guard let primary=NSScreen.screens.first,box.width>1,box.height>1 else{return}
        let flipped=CGRect(x:box.minX,y:primary.frame.maxY-box.maxY,width:box.width,height:box.height)
        guard let home=NSScreen.screens.first(where:{$0.frame.contains(CGPoint(x:flipped.midX,y:flipped.midY))}) else{return}
        if owner != a.ident || screen != home || replaceOnMark {clear()}
        guard notes.count<Self.most else{return}
        owner=a.ident;screen=home
        tint=a.signal(NSApp.effectiveAppearance.bestMatch(from:[.darkAqua,.aqua]) == .darkAqua ? .dark:.light)
        let local=CGRect(x:flipped.minX-home.frame.minX,y:home.frame.maxY-flipped.maxY,width:flipped.width,height:flipped.height).insetBy(dx:-4,dy:-4)
        var next=notes+[Note(id:(notes.last?.id ?? 0)+1,text:text,box:local)]
        let places=Self.place(next.map(\.box),next.map{_ in Self.size("")},in:CGRect(origin:.zero,size:home.frame.size).insetBy(dx:10,dy:34))
        for i in next.indices {next[i].label=places[i]}
        withAnimation(Self.motion){notes=next}
        show(home)
        for note in next {
            let rect=CGRect(x:home.frame.minX+note.label.minX,y:home.frame.maxY-note.label.minY-26,width:26,height:26)
            if let existing=buttons[note.id] {existing.setFrame(rect,display:true);continue}
            let button=NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            button.isOpaque=false;button.backgroundColor = .clear;button.hasShadow=false;button.hidesOnDeactivate=false
            button.level=panel!.level;button.collectionBehavior=panel!.collectionBehavior;button.sharingType = .none
            let host=FirstClickHost(rootView:Button {
                self.toggle(note.id)
            } label:{
                Color.black.opacity(0.01).frame(width:26,height:26).contentShape(Circle())
            }.buttonStyle(.plain).accessibilityLabel("Note \(note.id). \(note.text)")
                .onHover {inside in
                    if inside {self.hovered=note.id}
                    else if self.hovered==note.id {self.hovered=nil}
                })
            host.sizingOptions=[];button.contentView=host;button.setFrame(rect,display:true)
            button.orderFrontRegardless();buttons[note.id]=button
        }
    }
    func clear(for a:Agent?=nil){
        guard a==nil || a?.ident==owner,!notes.isEmpty || panel != nil else{return}
        withAnimation(.easeOut(duration:0.16)){notes=[]}
        for w in watch {NSEvent.removeMonitor(w)};watch=[]
        for button in buttons.values {button.orderOut(nil);button.contentView=nil}
        buttons.removeAll();hovered=nil;pinned=nil;replaceOnMark=false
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
        if let m=NSEvent.addGlobalMonitorForEvents(matching:.keyDown,handler:{[weak self] e in if e.keyCode==53 {self?.clear()}}) {watch.append(m)}
    }

    var bounds:CGRect {CGRect(origin:.zero,size:screen?.frame.size ?? CGSize(width:900,height:560)).insetBy(dx:10,dy:34)}
    static let font=NSFont.systemFont(ofSize:13,weight:.semibold),widest:CGFloat=260
    static func size(_ text:String)->CGSize {
        let words=text.isEmpty ? .zero:(text as NSString).boundingRect(with:NSSize(width:widest,height:200),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:font]).size
        return CGSize(width:text.isEmpty ? 26:ceil(words.width)+26+17,height:max(26,ceil(words.height)+16))
    }
    /// Puts every label beside its box, clear of the other boxes and labels and on the screen. When nowhere is clear,
    /// the place that covers least.
    static func place(_ boxes:[CGRect],_ sizes:[CGSize],in area:CGRect)->[CGRect] {
        var out=[CGRect]()
        for (i,b) in boxes.prefix(sizes.count).enumerated() {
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
                let open=m.expanded==n.id && !n.text.isEmpty
                let r=min(10,n.box.height/2,n.box.width/2),shape=RoundedRectangle(cornerRadius:r,style:.continuous)
                shape.fill(m.tint.opacity(open ? 0.18:0.055))
                    .overlay{shape.strokeBorder(.white.opacity(0.85),lineWidth:4)}
                    .overlay{shape.inset(by:0.75).strokeBorder(m.tint,lineWidth:2.5)}
                    .frame(width:n.box.width,height:n.box.height)
                    .transition(reduce ? .opacity:.scale(scale:0.86).combined(with:.opacity))
                    .offset(x:n.box.minX,y:n.box.minY)
                Text("\(n.id)").font(.system(size:13,weight:.bold)).monospacedDigit()
                    .foregroundStyle(open ? Color.white:Color.black.opacity(0.9))
                    .frame(width:26,height:26)
                    .background(open ? Color(white:0.12):m.tint.mix(with:.white,by:0.45),in:Circle())
                    .overlay{Circle().strokeBorder(open ? m.tint:Color(white:0.13),lineWidth:2)}
                    .shadow(color:.black.opacity(0.25),radius:3,y:1)
                    .offset(x:n.label.minX,y:n.label.minY).zIndex(3)
                if open {
                    let note=Markup.size(n.text)
                    let area=m.bounds
                    let rect=Markup.place([n.label]+m.notes.map(\.box)+m.notes.map(\.label),[note],in:area)[0]
                    Text(n.text).font(.system(size:13,weight:.semibold)).foregroundStyle(.white)
                        .fixedSize(horizontal:false,vertical:true)
                        .padding(.horizontal,11).padding(.vertical,7)
                        .frame(width:note.width,alignment:.leading)
                        .background(Color(white:0.105).opacity(0.97),in:RoundedRectangle(cornerRadius:12))
                        .overlay{RoundedRectangle(cornerRadius:12).strokeBorder(.white.opacity(0.2),lineWidth:0.75)}
                        .shadow(color:.black.opacity(0.24),radius:5,y:2)
                        .offset(x:rect.minX,y:rect.minY).zIndex(2)
                        .transition(.opacity)
                }
            }
        }.animation(.easeOut(duration:reduce ? 0:0.14),value:m.expanded).ignoresSafeArea().accessibilityHidden(true)
    }
}
