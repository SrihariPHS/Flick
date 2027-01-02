import SwiftUI
import AppKit

/// SwiftUI drops the click that would only have activated a window. A pill you glance at and press
/// has to take the first one.
final class FirstClickHost<Content:View>:NSHostingView<Content> {
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
}

final class ActivityPanel:NSPanel {
    var takesKeys=true
    override var canBecomeKey:Bool {takesKeys}
    override var canBecomeMain:Bool {false}
    static func fitted(_ frame:NSRect,height:CGFloat,in area:NSRect)->NSRect {
        let x=max(area.minX,min(frame.minX,area.maxX-frame.width))
        let top=min(area.maxY,max(frame.maxY,area.minY+height))
        return NSRect(x:x,y:top-height,width:frame.width,height:height)
    }
    // The window includes transparent padding for the shadow and for growth. Clear pixels
    // pass clicks through to whatever is underneath.
    /// Room for the + past the end of the row, on both sides: at the right edge of the screen it stands on the left.
    /// It is clear until you point at Flick, and may hang off the screen.
    static let plus:CGFloat=AddFlick.size+Pill.gap
    /// What the row takes beyond the open pill, on its left.
    private(set) var extra:CGFloat=0
    private var lined:CGFloat=0
    /// Where you put it, as the top left of the padded card. Growing near an edge borrows room and gives it back.
    var anchor:NSPoint?
    private(set) var card:CGFloat=Pill.row
    private var spring:Timer?
    private var tidy:DispatchWorkItem?
    override func constrainFrameRect(_ rect:NSRect,to screen:NSScreen?)->NSRect {rect}

    var logical:NSRect {
        let height=card+Pill.margin*2
        return NSRect(x:frame.minX+Self.plus,y:frame.maxY-height,width:frame.width-Self.plus*2,height:height)
    }
    /// The place of a single pill, at the right end of the row.
    var slot:NSRect {let l=logical;return NSRect(x:l.maxX-Pill.window,y:l.minY,width:Pill.window,height:l.height)}
    func row(_ slot:NSRect)->NSRect {NSRect(x:slot.minX-extra,y:slot.minY,width:slot.width+extra,height:slot.height)}
    func actual(_ logical:NSRect)->NSRect {
        NSRect(x:logical.minX-Self.plus,y:logical.maxY-frame.height,width:frame.width,height:frame.height)
    }
    func resting(_ rect:NSRect,in area:NSRect,snap:Bool)->NSRect {
        let side=Pill.margin
        let limits=area.insetBy(dx:8-side,dy:-8)
        var result=Self.fitted(rect,height:rect.height,in:limits)
        if snap {
            if result.minX-limits.minX<28 {result.origin.x=limits.minX}
            else if limits.maxX-result.maxX<28 {result.origin.x=limits.maxX-result.width}
            if result.minY-limits.minY<28 {result.origin.y=limits.minY}
            else if limits.maxY-result.maxY<28 {result.origin.y=limits.maxY-result.height}
        }
        return result
    }
    /// The card's top edge stays put. The window grows once, before the card needs the room, and
    /// shrinks once it has settled, so nothing resizes mid-animation.
    func fit(_ height:CGFloat) {
        card=height
        let room=ceil(height)+Pill.margin*2
        if room>frame.height {resize(max(room,680))}
        keepOnScreen()
        tidy?.cancel()
        let task=DispatchWorkItem{[weak self] in
            guard let self else{return}
            self.resize(ceil(self.card)+Pill.margin*2);self.keepOnScreen()
        }
        tidy=task
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45,execute:task)
    }
    /// The row grows to the left and its right end stays put. Like the height, the room is made before it is needed.
    func lineUp(_ width:CGFloat){
        let want=max(0,ceil(width)-Pill.width)
        guard want != lined else{return}
        lined=want
        if want>extra {widen(want)}
        keepOnScreen(animate:isVisible)
    }
    /// A stall can outlast any timer while the closing pills still need their room.
    private var closing=0
    func fold(_ motion:Animation,_ change:()->Void){
        closing+=1
        withAnimation(motion,completionCriteria:.removed,change){
            self.closing-=1
            if self.closing==0,self.lined>=0,self.lined<self.extra {
                self.widen(self.lined);self.keepOnScreen()
            }
        }
    }
    /// Before a movement begins. If the window changed size during it, the row would slide along with the window's edge.
    func makeRoom(for waiting:Int){
        lined = -1
        let most=CGFloat(waiting)*(Pill.gap+WaitingFlick.width)
        if most>extra {widen(most);contentView?.layoutSubtreeIfNeeded()}
    }
    private func widen(_ next:CGFloat){
        guard abs(next-extra)>0.5 else{return}
        hold()
        let more=next-extra;extra=next
        setFrame(NSRect(x:frame.minX-more,y:frame.minY,width:frame.width+more,height:frame.height),display:true)
    }
    func placePlus(){
        guard let area=(screen ?? NSScreen.main)?.visibleFrame else{return}
        let leads=logical.maxX-Pill.margin+Self.plus>area.maxX
        if controller.flock.plusLeads != leads {controller.flock.plusLeads=leads}
    }
    private func resize(_ height:CGFloat){
        guard abs(height-frame.height)>0.5 else{return}
        setFrame(NSRect(x:frame.minX,y:frame.maxY-height,width:frame.width,height:height),display:true)
    }
    func keepOnScreen(animate:Bool=false){
        guard spring==nil,NSEvent.pressedMouseButtons==0,let area=(screen ?? NSScreen.main)?.visibleFrame else{return}
        var target=logical
        if let anchor {target.origin=NSPoint(x:anchor.x-extra,y:anchor.y-target.height)}
        settle(actual(resting(target,in:area,snap:false)),animate:animate)
        placePlus()
    }
    /// A press stops the pill where it is, so it can be caught mid-settle.
    func hold(){spring?.invalidate();spring=nil}
    func settle(_ target:NSRect,animate:Bool){
        hold()
        let from=frame
        guard animate,from != target,!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else{
            if from != target {setFrame(target,display:true)}
            return
        }
        let start=CACurrentMediaTime()
        let timer=Timer(timeInterval:1/120,repeats:true){[weak self] timer in
            MainActor.assumeIsolated {
                guard let self else{timer.invalidate();return}
                let t=CACurrentMediaTime()-start
                if t>=0.32 {
                    timer.invalidate();self.spring=nil;self.setFrameOrigin(target.origin);self.keepOnScreen();return
                }
                let u=t*22,k=(1+u)*exp(-u)
                self.setFrameOrigin(NSPoint(x:target.minX+(from.minX-target.minX)*k,
                                            y:target.minY+(from.minY-target.minY)*k))
            }
        }
        spring=timer
        RunLoop.main.add(timer,forMode:.common)
    }
    override func becomeKey(){
        super.becomeKey()
        let a=controller.a
        a.pillKey=true;a.unread=false
        // What “this” and “here” mean is where you were a moment ago, not the pill itself.
        if !a.working && !a.conversation && !a.paused {
            controller.captureFocus()
            if logical.contains(NSEvent.mouseLocation) {a.pointer = .zero}
        }
        controller.syncEscape()
    }
    override func resignKey(){super.resignKey();controller.a.pillKey=false;controller.syncEscape()}
    /// Typing goes back to the app you were in, and the pill stays where it is.
    func giveBackKeys(){
        guard isKeyWindow else{return}
        makeFirstResponder(nil)
        takesKeys=false
        orderOut(nil)
        if controller.a.pillVisible {orderFrontRegardless()}
        takesKeys=true
    }
    /// The drop grows as the pointer arrives, and what was pressed is replaced under your finger. So a press that began
    /// on the drop belongs to the window until you let go: a drag moves it, anything else opens it.
    static var dropUntil=Date.distantPast
    var dropMiddle:NSPoint {dropMiddle(leaning:controller.flock.lean)}
    func dropMiddle(leaning lean:Int)->NSPoint {
        let s=slot,in_=Pill.margin+Pill.row/2
        return NSPoint(x:lean<0 ? s.minX+in_:lean>0 ? s.maxX-in_:s.midX,y:s.maxY-in_)
    }
    private var grab:(at:NSPoint,from:NSPoint,moving:Bool)?
    private func dropped(_ event:NSEvent)->Bool {
        let at=NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown where !event.modifierFlags.contains(.control) && Date()<Self.dropUntil:
            let middle=dropMiddle
            guard hypot(at.x-middle.x,at.y-middle.y)<=Pill.row/2+2 else{return false}
            hold();grab=(at,frame.origin,false);return true
        case .leftMouseDragged:
            guard var g=grab else{return false}
            if !g.moving {guard hypot(at.x-g.at.x,at.y-g.at.y)>=6 else{return true};g.moving=true;NSCursor.closedHand.push()}
            grab=g;setFrameOrigin(NSPoint(x:g.from.x+at.x-g.at.x,y:g.from.y+at.y-g.at.y));return true
        case .leftMouseUp:
            guard let g=grab else{return false}
            grab=nil
            if g.moving {NSCursor.pop();controller.placeActivity(save:true)} else {controller.beginInline()}
            return true
        default:return false
        }
    }
    override func sendEvent(_ event:NSEvent){
        if dropped(event) {return}
        // Right-click anywhere for the rest of what Flick can do. Text you're editing keeps its own menu.
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            if !(contentView?.hitTest(event.locationInWindow) is NSTextView) {
                PillMenu.more(controller.a).popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil);return
            }
        }
        super.sendEvent(event)
    }
}
// Nook's continuous glass edge, shared by the pill and Settings.
extension View {
    func flickSurface(_ radius: CGFloat) -> some View {
        modifier(FlickSurface(radius: radius))
    }
}

private struct FlickSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var solid
    let radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let strong = solid || contrast == .increased
        let dark = scheme == .dark
        let tint = dark ? Color(red: 0.18, green: 0.24, blue: 0.29)
                        : Color(red: 0.94, green: 0.98, blue: 1)
        Group {
            if strong {
                content.background(Color(nsColor: .windowBackgroundColor), in: shape)
            } else {
                content.background(tint.opacity(dark ? 0.24 : 0.16), in: shape)
                    .glassEffect(.regular, in: shape)
            }
        }
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(strong ? 0.48 : dark ? 0.14 : 0.10),
                               lineWidth: strong ? 1.4 : 0.65).allowsHitTesting(false)
        }
    }
}

/// A brief outline on the control Flick is about to use. It never takes clicks or adds a wait.
final class Aim {
    static let shared=Aim()
    private let panel=NSPanel(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:true)
    private let ring=CAShapeLayer(),halo=CAShapeLayer()
    private var serial=0
    private init(){
        panel.isOpaque=false;panel.backgroundColor = .clear;panel.hasShadow=false;panel.level = .statusBar
        panel.sharingType = .none;panel.ignoresMouseEvents=true;panel.hidesOnDeactivate=false
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        let view=NSView();view.wantsLayer=true;panel.contentView=view
        for (layer,width) in [(halo,5.0),(ring,2.5)] {layer.fillColor=nil;layer.lineWidth=width;view.layer?.addSublayer(layer)}
    }
    func dismiss(){serial+=1;panel.orderOut(nil)}
    func spotlight(_ point:CGPoint){
        show(CGRect(x:point.x-22,y:point.y-22,width:44,height:44),guidance:true,cursor:true)
    }
    func show(_ rect:CGRect,guidance:Bool=false,cursor:Bool=false){
        guard let primary=NSScreen.screens.first,rect.width>0,rect.height>0,rect.width<1400,rect.height<900 else{return}
        serial+=1
        let id=serial,outer=rect.insetBy(dx:-10,dy:-10)
        panel.setFrame(CGRect(x:outer.minX,y:primary.frame.maxY-outer.maxY,width:outer.width,height:outer.height),display:false)
        let box=CGRect(origin:.zero,size:outer.size).insetBy(dx:6,dy:6),radius=cursor ? box.width/2:min(9,box.height/2,box.width/2)
        let path=CGPath(roundedRect:box,cornerWidth:radius,cornerHeight:radius,transform:nil)
        CATransaction.begin();CATransaction.setDisableActions(true)
        let scale=NSScreen.screens.first{$0.frame.intersects(panel.frame)}?.backingScaleFactor ?? 2
        for layer in [halo,ring] {layer.contentsScale=scale;layer.frame=CGRect(origin:.zero,size:outer.size);layer.path=path}
        halo.strokeColor=NSColor.white.withAlphaComponent(0.85).cgColor;ring.strokeColor=NSColor.controlAccentColor.cgColor
        CATransaction.commit()

        panel.alphaValue=1;panel.orderFrontRegardless()
        for layer in [halo,ring] {
            layer.removeAnimation(forKey:"focus")
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                let settle=CASpringAnimation(keyPath:"transform.scale")
                settle.fromValue=cursor ? 0.65:0.94;settle.toValue=1
                settle.stiffness=330;settle.damping=30;settle.duration=0.36
                layer.add(settle,forKey:"focus")
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+(guidance ? 3.5:0.5)){[self] in
            guard serial==id else{return}
            NSAnimationContext.runAnimationGroup({$0.duration=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0:0.18;panel.animator().alphaValue=0}){[self] in
                if serial==id {panel.orderOut(nil)}
            }
        }
    }
}

// Thin non-interactive windows leave the centre of the display entirely untouched.
final class WorkEdges {
    private var strips=[NSPanel]()
    func show(_ active:Bool){
        guard active != !strips.isEmpty else{return}
        for strip in strips {strip.orderOut(nil)}
        strips.removeAll()
        guard active,let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else{return}
        let r=screen.visibleFrame,n:CGFloat=14
        for edge in [CGRectEdge.minXEdge,.maxXEdge,.minYEdge,.maxYEdge] {
            let rect=r.divided(atDistance:n,from:edge).slice
            let strip=NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            strip.isOpaque=false;strip.backgroundColor = .clear;strip.hasShadow=false
            strip.ignoresMouseEvents=true;strip.hidesOnDeactivate=false;strip.level = .statusBar
            strip.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
            let layer=CAGradientLayer()
            let blue=NSColor(srgbRed:37/255,green:139/255,blue:1,alpha:1)
            layer.colors=[0.72,0.30,0.08,0].map{blue.withAlphaComponent($0).cgColor}
            layer.locations=[0,0.25,0.55,1]
            layer.startPoint=CGPoint(x:edge == .minXEdge ? 0:edge == .maxXEdge ? 1:0.5,
                                     y:edge == .minYEdge ? 0:edge == .maxYEdge ? 1:0.5)
            layer.endPoint=CGPoint(x:1-layer.startPoint.x,y:1-layer.startPoint.y)
            let view=NSView(frame:NSRect(origin:.zero,size:rect.size))
            view.layer=layer;view.wantsLayer=true
            strip.contentView=view;strip.orderFrontRegardless()
            strips.append(strip)
        }
    }
}
