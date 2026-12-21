import SwiftUI
import AppKit

final class ActivityPanel:NSPanel {
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
    static func fitted(_ frame:NSRect,height:CGFloat,in area:NSRect)->NSRect {
        let x=max(area.minX,min(frame.minX,area.maxX-frame.width))
        let top=min(area.maxY,max(frame.maxY,area.minY+height))
        return NSRect(x:x,y:top-height,width:frame.width,height:height)
    }
    // The window includes transparent padding for expansion and shadows.
    var surfaceWidth:CGFloat=486
    private var spring:Timer?
    override func constrainFrameRect(_ rect:NSRect,to screen:NSScreen?)->NSRect {rect}

    func resting(_ rect:NSRect,in area:NSRect,snap:Bool)->NSRect {
        let side=max(0,(rect.width-surfaceWidth)/2)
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
    func fit(_ height:CGFloat) {
        guard let area=(screen ?? NSScreen.main)?.visibleFrame else{return}
        var target=frame
        target.origin.y=frame.maxY-height
        target.size.height=height
        settle(resting(target,in:area,snap:false),animate:false)
    }
    func settle(_ target:NSRect,animate:Bool){
        spring?.invalidate();spring=nil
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
                    timer.invalidate();self.spring=nil;self.setFrame(target,display:true);return
                }
                let u=t*22,k=(1+u)*exp(-u)
                self.setFrameOrigin(NSPoint(x:target.minX+(from.minX-target.minX)*k,
                                            y:target.minY+(from.minY-target.minY)*k))
            }
        }
        spring=timer
        RunLoop.main.add(timer,forMode:.common)
    }

    override func sendEvent(_ event:NSEvent) {
        let anchor=event.locationInWindow
        let depth=frame.height-anchor.y
        guard event.type == .leftMouseDown,depth>=16,depth<=59,
              abs(anchor.x-frame.width/2)<=surfaceWidth/2,
              !controller.a.inline || depth<=24 else {super.sendEvent(event);return}
        spring?.invalidate();spring=nil
        // Decide before SwiftUI starts tracking a button. Leave mouse-up queued
        // for a click, so a drag can never also pause, approve or hang up.
        let mask:NSEvent.EventTypeMask=[.leftMouseDragged,.leftMouseUp]
        let origin=convertPoint(toScreen:anchor)
        var moving=false
        defer {if moving {NSCursor.pop()}}
        while let next=NSApp.nextEvent(matching:mask,until:.distantFuture,inMode:.eventTracking,dequeue:false) {
            if next.type == .leftMouseUp && !moving {
                super.sendEvent(event)
                return
            }
            guard let sample=NSApp.nextEvent(matching:mask,until:.distantFuture,inMode:.eventTracking,dequeue:true) else{return}
            let point=convertPoint(toScreen:sample.locationInWindow)
            if !moving {
                guard hypot(point.x-origin.x,point.y-origin.y)>=4 else{continue}
                moving=true;NSCursor.closedHand.push()
            }
            setFrameOrigin(NSPoint(x:point.x-anchor.x,y:point.y-anchor.y))
            if sample.type == .leftMouseUp {
                controller.placeActivity(save:true)
                return
            }
        }
    }
}
// Nook's continuous glass edge, shared by the compact call and full composer.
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

struct Activity:View {
    @Environment(\.colorScheme) private var scheme
    private var signal: Color {
        scheme == .dark ? .mint : Color(red: 0.0, green: 0.42, blue: 0.39)
    }
    @ObservedObject var a:Agent
    @Environment(\.accessibilityReduceMotion) var reduce
    @FocusState var writing:Bool
    var showingProgress:Bool {a.conversation && (a.muted || ((a.busy || a.quickRunning) && !a.hearing))}
    var showingReply:Bool {(!a.busy && !a.quickRunning || a.replyHeld) && a.conversation && !a.replyText.isEmpty && !a.inline && a.accessMessage.isEmpty}
    var bodyHeight:CGFloat {
        let style=NSMutableParagraphStyle()
        style.lineSpacing=4
        let box=(a.replyText as NSString).boundingRect(
            with:NSSize(width:400,height:CGFloat.greatestFiniteMagnitude),
            options:[.usesLineFragmentOrigin,.usesFontLeading],
            attributes:[.font:NSFont.systemFont(ofSize:19,weight:.medium),.paragraphStyle:style])
        return min(216,max(58,ceil(box.height)+32))
    }
    var active:Bool {a.busy || a.conversation}
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
        HStack(spacing:8) {
            if !a.accessMessage.isEmpty {
                Image(systemName:"hand.raised").foregroundStyle(signal)
                Text(a.accessMessage).font(.system(size:13,weight:.medium)).lineLimit(2).frame(maxWidth:210).help(a.accessMessage)
                Button("Deny"){a.answerAccess(false)}.padding(.horizontal,5)
                Button {a.answerAccess(true)} label:{
                    Text(!a.privateMode && (a.permissionKey != nil && !a.pendingSend || a.consequenceKey?.lasting == true) ? "Always allow":"Allow").fontWeight(.semibold).padding(.horizontal,12).frame(height:29).foregroundStyle(.white).background(.blue,in:Capsule())
                }
                if a.conversation {CallButtons(a:a)}
            } else if a.inline {
                Button {controller.show()} label:{Image(systemName:"arrow.up.left.and.arrow.down.right").frame(width:23,height:28)}.help("Open full composer").buttonStyle(Tap(lit:true))
                if !a.busy {
                    Button {a.backgroundNext.toggle();writing=true} label:{
                        Image(systemName:"rectangle.on.rectangle").foregroundStyle(a.backgroundNext ? signal : Color.primary)
                            .frame(width:26,height:28).background(a.backgroundNext ? Color.cyan.opacity(0.14) : Color.clear,in:Circle())
                    }.buttonStyle(Tap(lit:true)).accessibilityLabel(a.backgroundNext ? "Background on":"Run in background")
                     .help("Keep working in another app during this request")
                }
                TextField(a.busy ? "Add context…" : a.backgroundNext ? "Name the app and task…" : "Ask Flick…",text:$a.draft)
                    .textFieldStyle(.plain).font(.system(size:15)).frame(width:a.busy ? 195:161).focused($writing)
                    .disabled(a.pending).onSubmit{controller.sendInline()}
                    .onAppear{DispatchQueue.main.async{writing=true}}
                    .onExitCommand{controller.closeInline()}
                Button {controller.sendInline()} label:{Image(systemName:"arrow.up.circle.fill").font(.system(size:24)).foregroundStyle(signal)}.disabled(!a.canSubmit).help("Send")
                Button {controller.closeInline()} label:{Image(systemName:"xmark").frame(width:24,height:28)}.help("Keep draft and collapse")
            } else {
            Button {controller.beginInline()} label:{
                HStack(spacing:9) {
                    if a.listening && !a.muted {
                        HStack(spacing:2) {
                            ForEach(0..<5){i in Capsule().fill(signal).frame(width:2.5,height:reduce ? 13:4+a.level*[8,15,20,13,8][i])}
                        }.frame(width:22,height:24).animation(reduce ? nil:.linear(duration:0.075),value:a.level)
                    } else {
                        Image(systemName:a.mark).font(.system(size:15,weight:.medium)).frame(width:22)
                            .foregroundStyle(a.failed || a.waitingForProgress || a.phase=="Blocked" ? Color.orange : signal)
                            .symbolEffect(.pulse,isActive:active && !reduce && (!a.muted || ((a.busy || a.quickRunning) && !a.waitingForProgress)))
                            .contentTransition(.symbolEffect(.replace))
                    }
                    VStack(alignment:.leading,spacing:2){
                        if showingProgress {
                            Text(a.taskPhase).font(.system(size:13,weight:.semibold)).lineLimit(1)
                                .foregroundStyle(Color.primary)
                            Text(a.taskDetail).font(.system(size:11,weight:.medium)).foregroundStyle(.primary.opacity(0.78)).lineLimit(1)
                        } else if showingReply {
                            Text(["partial","blocked","retry","error"].contains(a.outcome) ? "Needs attention":a.hearing ? "Hearing you…":a.busy ? "Working…":"Listening").font(.system(size:14,weight:.semibold))
                        }
                        if !showingReply && a.conversation && !showingProgress && !a.caption.isEmpty {
                            Text(a.caption).font(.system(size:12,weight:.medium)).italic().lineLimit(1).truncationMode(.head)
                        }
                        if !showingReply && !showingProgress {Text(a.phase)
                        .truncationMode(.head).lineLimit(1).font(.system(size:13,weight:.medium))}
                    }.frame(maxWidth:showingProgress ? (showingReply ? 146:150):showingReply ? 116:a.caption.isEmpty ? nil:160,alignment:.leading)
                    .help(showingProgress ? a.taskPhase+" · "+a.taskDetail:"Type here")
                    if !showingReply && (a.busy || a.conversation) {
                        Text(a.conversation && !a.busy ? a.callStarted:a.started,style:.timer).monospacedDigit().font(.caption).foregroundStyle(.secondary).fixedSize()
                    }
                }.frame(height:34)
            }.help("Type here")
            if showingReply {
                Spacer(minLength:2)
                Button {controller.openLibrary()} label:{Image(systemName:"brain").frame(width:24,height:28)}.accessibilityLabel("Memory").help("Memory").buttonStyle(Tap(lit:true))
                Button {a.replyHeld.toggle();if !a.replyHeld {a.showReply(a.replyText)}} label:{Image(systemName:a.replyHeld ? "pin.fill":"pin").frame(width:24,height:28)}.help(a.replyHeld ? "Resume auto-dismiss":"Keep reply visible")
                Button {a.hush()} label:{Image(systemName:"chevron.up").frame(width:24,height:28)}.help("Collapse reply").buttonStyle(Tap(lit:true))
            }
            Button {controller.beginInline()} label:{Image(systemName:"keyboard").frame(width:23,height:28)}.help("Type here").accessibilityLabel("Type here").buttonStyle(Tap(lit:true))
            if !a.conversation {Button {controller.talk()} label:{Image(systemName:"mic.fill").frame(width:21,height:28)}.accessibilityLabel("Talk here").disabled(!a.ready || !a.draft.isEmpty)}
            Button {controller.show()} label:{Image(systemName:"arrow.up.left.and.arrow.down.right").font(.system(size:11)).frame(width:24,height:28)}.help("Open full composer").accessibilityLabel("Open full composer").buttonStyle(Tap(lit:true))
            Divider().frame(height:14)
            if a.paused {
                Button {a.resumeWork()} label:{Image(systemName:"play.fill").frame(width:24,height:26)}.disabled(!a.ready || !a.draft.isEmpty).help("Resume task").buttonStyle(Tap(lit:true))
            }
            if a.quickRunning {
                Button {controller.stop()} label:{Image(systemName:"stop.fill").frame(width:24,height:26)}.help("Stop task")
            }
            if a.busy {
                Button {a.pauseWork()} label:{Image(systemName:"pause.fill").frame(width:22,height:26)}.help("Pause task").buttonStyle(Tap(lit:true))
                Button {controller.stop()} label:{
                    Image(systemName:"stop.fill").font(.system(size:10)).frame(width:26,height:26).background(.primary.opacity(0.09),in:Circle())
                }.help("Stop task, stay on call").accessibilityLabel("Stop task")
            }
            if a.conversation {CallButtons(a:a)}
            else if !a.busy {
                Button {a.unread=false;a.watchNotice=false;controller.dismissActivity()} label:{Image(systemName:"xmark").frame(width:26,height:26)}.help("Dismiss").buttonStyle(Tap(lit:true))
            }
            }
        }.padding(.leading,13).padding(.trailing,8).frame(height:43)
        if showingReply {
            Divider().padding(.horizontal,16)
            ScrollView {
                Text(a.replyText).font(.system(size:19,weight:.medium)).lineSpacing(4)
                    .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).padding(.vertical,11)
            }.scrollBounceBehavior(.basedOnSize).frame(height:bodyHeight).id(a.replyText)
            .transition(.opacity.combined(with:.move(edge:.top)))
        }
        }.buttonStyle(Tap()).frame(width:showingReply ? 452:nil).clipped()
        .foregroundStyle(.primary)
        .flickSurface(showingReply ? 25 : 22)
        .onGeometryChange(for:CGFloat.self){$0.size.width} action:{width in
            controller.pill.surfaceWidth=width
            if controller.pill.isVisible {controller.pill.fit(controller.pill.frame.height)}
        }
        .overlay(alignment:.top){
            Capsule().fill(.primary.opacity(0.28)).frame(width:26,height:2)
                .frame(maxWidth:.infinity).frame(height:8).overlay(ComposerGrip()).padding(.horizontal,24)
        }
        .animation(reduce ? nil:.spring(duration:0.24,bounce:0.03),value:showingReply)
        .shadow(color:.black.opacity(0.10),radius:7,y:3)
        .animation(reduce ? nil:.spring(duration:0.22,bounce:0.04),value:a.inline)
        .animation(reduce ? nil:.spring(duration:0.3,bounce:0.08),value:a.phase)
        .scaleEffect(a.pillVisible || reduce ? 1:0.86,anchor:.top)
        .offset(y:a.pillVisible || reduce ? 0:-13).opacity(a.pillVisible ? 1:0)
        .animation(reduce ? nil:.spring(duration:0.34,bounce:0.12),value:a.pillVisible)
        .padding(.top,16)
        .frame(width:486,height:showingReply ? 77+bodyHeight:76,alignment:.top)
        .onChange(of:showingReply ? 77+bodyHeight:76,initial:true){_,height in
            controller.sizeActivity(height)
        }
    }
}
extension Controller {
    func sizeActivity(_ height:CGFloat){
        pill.fit(height)
    }
    func beginInline(){
        if NotchLink.shared.attached {show();return}
        if !a.busy && !a.quickRunning && !a.paused {captureFocus()}
        a.hush();a.inline=true;presentActivity();pill.makeKeyAndOrderFront(nil);DispatchQueue.main.async {if self.a.inline {self.pill.makeKey()}}
    }
    func closeInline(){
        a.backgroundNext=false;a.inline=false;pill.resignKey()
    }
    func sendInline(){
        guard a.canSubmit else{return}
        a.submit()
        if a.pending || a.draft.isEmpty {closeInline()}
    }
    func placeActivity(save:Bool=false,reset:Bool=false){
        guard let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else{return}
        let area=screen.visibleFrame
        let key="pillPosition."+String((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
        if reset {defaults.removeObject(forKey:key)}
        var frame=pill.frame
        if !save {
            let d=defaults.array(forKey:key) as? [Double] ?? []
            frame.origin=NSPoint(x:round(area.midX-frame.width/2)+(d.count==2 ? d[0]:0),
                                 y:area.maxY-frame.height+(d.count==2 ? d[1]:0))
        }
        let next=pill.resting(frame,in:area,snap:save)
        pill.settle(next,animate:(save || reset) && pill.isVisible)
        if save {defaults.set([next.midX-area.midX,next.maxY-area.maxY],forKey:key)}
    }
    func presentActivity(){
        guard !shown,!a.pillVisible,!NotchLink.shared.attached else{return}
        if !pill.isVisible {
            placeActivity()
            pill.orderFrontRegardless()
        }
        a.pillVisible=true
    }
    func dismissActivity(){
        guard !a.inline else{return}
        a.pillVisible=false
        DispatchQueue.main.asyncAfter(deadline:.now()+0.32){
            if !self.a.pillVisible {self.pill.orderOut(nil)}
        }
    }
    func track(){
        let busy=a.busy
        let active=busy || a.conversation || a.quickRunning
        let phase=a.phase
        if busy && !wasBusy {
            a.started=Date()
            if shown && a.autoTuck {hide(keepVoice:true)}
        }
        if active && !shown {presentActivity()}
        if wasActive && !active && !shown && a.pillVisible {
            if a.paused || a.unread {presentActivity()} else if a.answer.isEmpty {dismissActivity()}
            else {
                presentActivity()
                let started=a.started
                if phase != "Your turn" && !a.failed {
                    DispatchQueue.main.asyncAfter(deadline:.now()+4){
                        if self.a.started==started && !self.a.busy && !self.a.conversation {self.dismissActivity()}
                    }
                }
            }
        }
        wasBusy=busy;wasActive=active
    }
}

struct CallButtons:View {
    @ObservedObject var a:Agent
    var body:some View {
        HStack(spacing:6){
            Button {a.toggleMute()} label:{
                Image(systemName:a.muted ? "mic.slash.fill":"mic.fill")
                    .foregroundStyle(a.muted ? Color.black:Color.primary).frame(width:29,height:29)
                    .background(a.muted ? Color.orange:Color.primary.opacity(0.11),in:Circle())
            }.help(a.muted ? (a.voiceUnmute ? "Unmute, or say “unmute”":"Unmute"):"Mute, or say “mute”").accessibilityLabel(a.muted ? "Unmute":"Mute")
            Menu {
                CallChoices(a:a)
                Divider()
                Button("All call settings…"){controller.openLibrary(4)}
            } label:{Image(systemName:a.videoMode ? "play.rectangle":a.room == .noisy ? "person.wave.2":"slider.horizontal.3").frame(width:26,height:28)}
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Call settings").accessibilityLabel("Call settings")
            Button {a.stopVoice()} label:{
                Image(systemName:"phone.down.fill").foregroundStyle(.white)
                    .frame(width:36,height:29).background(Color.red,in:Capsule())
            }.help("End call · Task continues").accessibilityLabel("End call")
        }.font(.system(size:12,weight:.medium))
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
