import AppKit
import AVFoundation
import SwiftUI

// What macOS only lets a person allow in System Settings. Flick opens the right list, then a bar comes to rest beside it
// with Flick's icon to drag in. It stays with that window, and finishes by itself the moment the permission is there.

enum Permission:String {
    case control,microphone,screen
    var pane:String {self == .control ? "Privacy_Accessibility":self == .microphone ? "Privacy_Microphone":"Privacy_ScreenCapture"}
    var link:URL {URL(string:"x-apple.systempreferences:com.apple.preference.security?"+pane)!}
    /// The microphone list only holds apps that have asked, so there is nothing to drag into it.
    var drags:Bool {self != .microphone}
    var given:Bool {
        switch self {
        case .control:AXIsProcessTrusted()
        case .microphone:AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
        case .screen:CGPreflightScreenCaptureAccess() || Self.childSees
        }
    }
    /// A running app isn't told that it may now see the screen. One started since then is.
    private static var childSees:Bool {
        guard let cu=Bundle.main.url(forResource:"cu",withExtension:nil) else{return false}
        let p=Process();p.executableURL=cu;p.arguments=["sees"];p.standardError=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice
        do {try p.run()} catch {return false}
        p.waitUntilExit();return p.terminationStatus==0
    }
    var allowed:String {self == .control ? "Flick can use your Mac":self == .microphone ? "Flick can hear you":"Flick can see your screen"}
    /// Not allowed means nothing in the list works: there is no entry, it is off, or it belongs to a Flick signed
    /// differently, which looks on and does nothing. Clearing Flick's own entry leaves one simple thing to do.
    func clear(){
        guard drags,let id=Bundle.main.bundleIdentifier,ProcessInfo.processInfo.environment["FLICK_KEEP_ACCESS"]==nil else{return}
        let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/tccutil")
        p.arguments=["reset",self == .control ? "Accessibility":"ScreenCapture",id]
        p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        do {try p.run();p.waitUntilExit()} catch {}
    }
    /// Has macOS put Flick in the list itself, switched off. For anyone who can't or would rather not drag.
    func enlist(){
        if self == .control {_=AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary)}
        else if self == .screen {CGRequestScreenCaptureAccess()}
    }
}

/// Where the bar rests: under the list if there is room, then to a side, then over the foot of the window.
enum BarPlace:Equatable {
    case below,right,left,inside
    static let gap:CGFloat=10
    /// The sidebar in System Settings. The list is what is right of it.
    static let sidebar:CGFloat=216
    static func rest(_ window:CGRect,_ screen:CGRect,_ size:CGSize)->(BarPlace,CGPoint) {
        func fit(_ p:CGPoint)->CGPoint {
            CGPoint(x:min(max(p.x,screen.minX+gap),max(screen.minX+gap,screen.maxX-size.width-gap)),y:min(max(p.y,screen.minY+gap),max(screen.minY+gap,screen.maxY-size.height-gap)))
        }
        let list=window.width>520 ? CGRect(x:window.minX+sidebar,y:window.minY,width:window.width-sidebar,height:window.height):window
        let x=list.midX-size.width/2,middle=window.midY-size.height/2
        if window.minY-gap-size.height>=screen.minY+gap {return (.below,fit(CGPoint(x:x,y:window.minY-gap-size.height)))}
        if window.maxX+gap+size.width<=screen.maxX-gap {return (.right,fit(CGPoint(x:window.maxX+gap,y:middle)))}
        if window.minX-gap-size.width>=screen.minX+gap {return (.left,fit(CGPoint(x:window.minX-gap-size.width,y:middle)))}
        return (.inside,fit(CGPoint(x:x,y:window.minY+16)))
    }
    /// Which way the list is from the bar.
    var way:CGVector {switch self {case .below,.inside:CGVector(dx:0,dy:-1);case .right:CGVector(dx:-1,dy:0);case .left:CGVector(dx:1,dy:0)}}
}

/// The main window of System Settings. Where windows are is not private, so this needs no permission.
struct SettingsWindow {
    static let app="com.apple.systempreferences"
    var id:CGWindowID,frame:CGRect
    static var running:NSRunningApplication? {NSRunningApplication.runningApplications(withBundleIdentifier:app).first{!$0.isTerminated}}
    private static func flipped(_ d:[String:Any])->CGRect? {
        guard let b=d[kCGWindowBounds as String] as? NSDictionary,let r=CGRect(dictionaryRepresentation:b),let main=NSScreen.screens.first else{return nil}
        return CGRect(x:r.minX,y:main.frame.maxY-r.maxY,width:r.width,height:r.height)
    }
    /// With whether something else lies over `spot`.
    static func find(under spot:CGRect)->(window:SettingsWindow,covered:Bool)? {
        guard let pid=running?.processIdentifier,let all=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else{return nil}
        let me=ProcessInfo.processInfo.processIdentifier
        var over=[CGRect](),best:SettingsWindow?,before=[CGRect]()
        for d in all where d[kCGWindowLayer as String] as? Int==0 {
            guard let owner=d[kCGWindowOwnerPID as String] as? pid_t,owner != me,let r=flipped(d) else{continue}
            guard owner==pid else {over.append(r);continue}
            guard r.width>320,r.height>240,r.width*r.height>(best.map{$0.frame.width*$0.frame.height} ?? 0),let n=d[kCGWindowNumber as String] as? CGWindowID else{continue}
            best=SettingsWindow(id:n,frame:r);before=over
        }
        return best.map{w in (w,before.contains{$0.intersects(spot) && $0.intersects(w.frame)})}
    }
    /// Whether macOS is asking for a password over it: a small window in the middle of it, whichever part of macOS draws it.
    var asking:Bool {
        guard let all=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] else{return false}
        let me=ProcessInfo.processInfo.processIdentifier
        let over=all.prefix{$0[kCGWindowNumber as String] as? CGWindowID != id}.filter{$0[kCGWindowOwnerPID as String] as? pid_t != me}
        return over.compactMap(Self.flipped).contains{Self.asks($0,over:frame)}
    }
    static func asks(_ r:CGRect,over window:CGRect)->Bool {
        window.contains(CGPoint(x:r.midX,y:r.midY)) && abs(r.midX-window.midX)<window.width*0.25 && (180...520).contains(r.width) && (140...700).contains(r.height)
    }
    /// Quick enough to ask on every frame.
    func now()->CGRect? {
        var number=UnsafeRawPointer(bitPattern:UInt(id))
        guard let ids=CFArrayCreate(nil,&number,1,nil),let d=(CGWindowListCreateDescriptionFromArray(ids) as? [[String:Any]])?.first,
              d[kCGWindowIsOnscreen as String] as? Bool==true else{return nil}
        return Self.flipped(d)
    }
}

/// While the icon is being dragged, everything but System Settings is out of bounds. Let go a little to one side, and
/// Finder would otherwise put a second Flick on the desktop.
enum OutOfBounds {
    private static var panels=[NSPanel]()
    static func around(_ hole:CGRect,_ screen:CGRect)->[CGRect] {
        let h=hole.intersection(screen)
        guard !h.isEmpty else{return [screen]}
        return [CGRect(x:screen.minX,y:screen.minY,width:screen.width,height:h.minY-screen.minY),CGRect(x:screen.minX,y:h.maxY,width:screen.width,height:screen.maxY-h.maxY),
                CGRect(x:screen.minX,y:h.minY,width:h.minX-screen.minX,height:h.height),CGRect(x:h.maxX,y:h.minY,width:screen.maxX-h.maxX,height:h.height)].filter{$0.width>0 && $0.height>0}
    }
    static func set(around hole:CGRect){
        clear()
        panels=NSScreen.screens.flatMap{around(hole,$0.frame)}.map{r in
            let p=NSPanel(contentRect:r,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            // Too faint to see. A window with nothing in it at all would let the icon through.
            p.isOpaque=false;p.backgroundColor=NSColor.black.withAlphaComponent(0.01);p.hasShadow=false;p.level = .popUpMenu;p.hidesOnDeactivate=false;p.isReleasedWhenClosed=false
            p.ignoresMouseEvents=false;p.animationBehavior = .none;p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient];p.setAccessibilityElement(false)
            p.setFrame(r,display:true);p.orderFrontRegardless();return p
        }
    }
    static func clear(){panels.forEach{$0.orderOut(nil)};panels=[]}
}

private final class BarPanel:NSPanel {override var canBecomeKey:Bool {true}}

final class PermissionBar:NSObject,ObservableObject {
    static let shared=PermissionBar()
    enum Say:Equatable {case drag,flip,wait,done}
    enum End {case given,closed}
    static let size=CGSize(width:452,height:92),margin:CGFloat=18
    @Published private(set) var say=Say.drag
    @Published private(set) var place=BarPlace.below
    @Published private(set) var what=Permission.control
    @Published var held=false
    private(set) var panel:NSPanel?
    private var ended:(End)->Void={_ in},arrived:()->Void={}
    private var link:CADisplayLink?,watch:Timer?
    private var window:SettingsWindow?,covered=false,ours=false,seen=false
    private var at=CGPoint.zero,speed=CGVector.zero,goal=CGPoint.zero,settled=true,last=0.0,from:CGRect?
    private var began=Date(),asked=0,dropped=Date.distantPast,questioned=false
    var active:Bool {watch != nil}
    private var still:Bool {NSWorkspace.shared.accessibilityDisplayShouldReduceMotion}

    /// `from` is what was pressed, so the bar can start there. `arrived` is when it does, and the window it came from can go.
    func ask(_ permission:Permission,from:CGRect?=nil,arrived:@escaping()->Void={},ended:@escaping(End)->Void={_ in}){
        cancel()
        what=permission;self.from=from;self.arrived=arrived;self.ended=ended
        window=nil;seen=false;covered=false;settled=true;speed = .zero;began=Date();dropped = .distantPast;held=false
        asked+=1
        let id=asked
        ours=SettingsWindow.running==nil
        // Without a mouse the icon can't be dragged, so macOS adds Flick and only the switch is left.
        let hands=permission.drags && !NSWorkspace.shared.isVoiceOverEnabled
        say=hands ? .drag:.flip
        watch=Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){[weak self] _ in self?.look()}
        if let watch {RunLoop.main.add(watch,forMode:.common)}
        DispatchQueue.global(qos:.userInitiated).async {
            permission.clear()
            DispatchQueue.main.async {
                guard self.asked==id else{return}
                if permission.drags && !hands {permission.enlist()}
                NSWorkspace.shared.open(permission.link,configuration:NSWorkspace.OpenConfiguration())
            }
        }
    }
    func reopen(){NSWorkspace.shared.open(what.link)}
    func cannotDrag(){say = .flip;what.enlist();reopen();announce()}
    func cancel(){
        OutOfBounds.clear()
        asked+=1;watch?.invalidate();watch=nil;link?.invalidate();link=nil
        panel?.orderOut(nil);panel=nil;ended={_ in};arrived={}
    }
    private func finish(_ end:End){
        let tell=ended
        cancel();tell(end)
    }

    private func look(){
        if say == .done {return}
        if what != .screen || Int(Date().timeIntervalSince(began)*4)%6==0,what.given {return allow()}
        if say == .wait {
            // However long the password takes, that is what it says. Cancelled, the icon is there to drag again.
            if window?.asking==true {questioned=true;dropped=Date()}
            else if Date().timeIntervalSince(dropped)>(questioned ? 4:9) {say=questioned ? .drag:.flip;announce()}
        }
        let spot=CGRect(origin:goal,size:Self.size)
        if let found=SettingsWindow.find(under:spot) {
            seen=true;window=found.window;covered=found.covered
            if panel==nil {appear()}
            settle(found.window.frame)
        } else if SettingsWindow.running==nil ? seen || Date().timeIntervalSince(began)>4:!seen && Date().timeIntervalSince(began)>12 {
            return finish(.closed)
        } else {covered=true}
        // Whatever is put over System Settings covers the bar too.
        show(!covered || held)
    }
    private func show(_ on:Bool){
        guard let panel,panel.ignoresMouseEvents == on else{return}
        panel.ignoresMouseEvents = !on
        NSAnimationContext.runAnimationGroup{$0.duration=still ? 0:0.16;panel.animator().alphaValue=on ? 1:0}
    }
    private func screen(_ r:CGRect)->CGRect {
        func area(_ s:NSScreen)->CGFloat {let i=s.frame.intersection(r);return i.isNull ? 0:i.width*i.height}
        return (NSScreen.screens.max{area($0)<area($1)} ?? NSScreen.main)?.visibleFrame ?? r
    }
    private func settle(_ frame:CGRect){
        guard !held else{return}
        let (p,point)=BarPlace.rest(frame,screen(frame),Self.size)
        if p != place {place=p;if !still {settled=false}}
        goal=point
        if settled {at=goal;move()}
    }
    private func move(){panel?.setFrameOrigin(NSPoint(x:round(at.x-Self.margin),y:round(at.y-Self.margin)))}
    private func appear(){
        guard let window else{return}
        let p=BarPanel(contentRect:NSRect(x:0,y:0,width:Self.size.width+Self.margin*2,height:Self.size.height+Self.margin*2),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.title=what.drags ? "Drag Flick into System Settings":"Turn on Flick in System Settings"
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=false;p.level = .floating;p.hidesOnDeactivate=false;p.isReleasedWhenClosed=false
        p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient];p.animationBehavior = .none;p.becomesKeyOnlyIfNeeded=true
        p.contentView=FirstClickHost(rootView:BarView(bar:self))
        panel=p
        (place,goal)=BarPlace.rest(window.frame,screen(window.frame),Self.size)
        // It leaves from what was pressed, so the eye is led to where to go next.
        if let from,!still {at=CGPoint(x:from.midX-Self.size.width/2,y:from.midY-Self.size.height/2)}
        else {at=CGPoint(x:goal.x,y:goal.y-(still ? 0:26))}
        settled=still;if still {at=goal}
        move();p.alphaValue=0;p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup{$0.duration=still ? 0.1:0.2;p.animator().alphaValue=1}
        last=CACurrentMediaTime()
        let link=p.displayLink(target:self,selector:#selector(frame));link.add(to:.main,forMode:.common);self.link=link
        arrived();announce()
    }
    @objc private func frame(_ l:CADisplayLink){
        let time=CACurrentMediaTime(),dt=min(time-last,1/30.0);last=time
        if !held,say != .done,let r=window?.now() {settle(r)}
        guard !settled else{return}
        // One spring for arriving and for changing sides. It is always heading for where System Settings is now.
        let w=2*Double.pi/0.55,drag=2*0.86*w
        for _ in 0..<4 {
            let h=dt/4
            speed.dx+=(w*w*(goal.x-at.x)-drag*speed.dx)*h;speed.dy+=(w*w*(goal.y-at.y)-drag*speed.dy)*h
            at.x+=speed.dx*h;at.y+=speed.dy*h
        }
        if hypot(goal.x-at.x,goal.y-at.y)<0.5,hypot(speed.dx,speed.dy)<8 {at=goal;speed = .zero;settled=true}
        move()
    }
    func pickedUp(){held=true;if let window {OutOfBounds.set(around:window.now() ?? window.frame)}}
    /// Let go of the icon. Anywhere but the list, it goes back.
    func letGo(at p:NSPoint,taken:Bool){
        held=false;OutOfBounds.clear()
        if taken,window?.frame.contains(p)==true {dropped=Date();questioned=false;say = .wait;announce()}
    }
    private func allow(){
        say = .done;announce();show(true)
        NSSound(named:"Glass")?.play()
        let id=asked
        if panel==nil {return finish(.given)}
        DispatchQueue.main.asyncAfter(deadline:.now()+1.25){[self] in
            guard asked==id else{return}
            // It was opened for this, so it is put away after it.
            if ours {SettingsWindow.running?.terminate()}
            finish(.given)
        }
    }
    var title:String {
        switch say {case .drag:"Drag Flick into the list";case .flip:"Turn on Flick in the list";case .wait:"Nearly there";case .done:what.allowed}
    }
    var about:String {
        switch say {
        case .drag,.flip:what == .microphone ? "Click the switch beside its name.":"Your Mac may ask for your password or Touch ID."
        case .wait:"Enter your password or use Touch ID if your Mac asks."
        case .done:"Carrying on…"
        }
    }
    private func announce(){
        NSAccessibility.post(element:NSApp as Any,notification:.announcementRequested,userInfo:[.announcement:title+". "+about,.priority:NSAccessibilityPriorityLevel.high.rawValue])
    }
}

struct BarView:View {
    @ObservedObject var bar:PermissionBar
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var beat=false
    var body:some View {
        HStack(spacing:14){
            icon
            VStack(alignment:.leading,spacing:3){
                Text(bar.title).font(.system(size:16,weight:.semibold)).foregroundStyle(Color.primary).accessibilityAddTraits(.isHeader)
                Text(bar.about).font(.system(size:12.5)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)
                if bar.say == .drag {
                    Button("I can’t drag it"){bar.cannotDrag()}.buttonStyle(.plain).font(.system(size:12.5,weight:.medium)).foregroundStyle(.tint).padding(.top,1)
                        .help("Adds Flick to the list for you. Then you only turn it on.")
                }
            }.contentTransition(.opacity)
            Spacer(minLength:0)
            if bar.say == .drag || bar.say == .flip {
                VStack{Button {bar.stop()} label:{Image(systemName:"xmark").foregroundStyle(Pill.quiet)}.buttonStyle(PillKey(width:28)).help("Not now").accessibilityLabel("Not now");Spacer(minLength:0)}
            } else if bar.say == .wait {ProgressView().controlSize(.small).padding(.trailing,8)}
        }
        .padding(.leading,14).padding(.trailing,8).padding(.vertical,8)
        .frame(width:PermissionBar.size.width,height:PermissionBar.size.height)
        .flickSurface(24).shadow(color:.black.opacity(0.22),radius:12,y:5)
        .padding(PermissionBar.margin)
        .animation(reduce ? nil:.spring(duration:0.35,bounce:0.15),value:bar.say)
        .task(id:reduce) {
            guard !reduce else{return}
            while !Task.isCancelled {beat=false;try? await Task.sleep(for:.seconds(0.7));withAnimation(.easeInOut(duration:0.95)){beat=true};try? await Task.sleep(for:.seconds(1.25))}
        }
    }
    private var art:Image {Image(nsImage:NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath))}
    @ViewBuilder private var icon:some View {
        let way=bar.place.way
        ZStack {
            switch bar.say {
            case .drag:
                // The same icon setting off, to show where it goes.
                if !reduce && !bar.held {art.resizable().frame(width:60,height:60).offset(x:beat ? way.dx*34:0,y:beat ? way.dy*34:0).opacity(beat ? 0:0.6).accessibilityHidden(true)}
                IconGrip(bar:bar).frame(width:60,height:60).opacity(bar.held ? 0.35:1)
                Arrow(way:way).offset(x:way.dx==0 ? 24:way.dx*26,y:way.dx==0 ? way.dy*26:24).accessibilityHidden(true).opacity(bar.held ? 0:1)
            case .flip,.wait:
                art.resizable().frame(width:60,height:60)
                if bar.say == .flip {Arrow(way:way).offset(x:way.dx==0 ? 24:way.dx*26,y:way.dx==0 ? way.dy*26:24).accessibilityHidden(true)}
            case .done:
                art.resizable().frame(width:60,height:60)
                    .overlay(alignment:.bottomTrailing){Image(systemName:"checkmark.circle.fill").font(.system(size:24,weight:.semibold)).symbolRenderingMode(.palette).foregroundStyle(Color.white,Color.green).transition(.scale(scale:0.5).combined(with:.opacity))}
            }
        }.frame(width:66,height:66)
    }
    private struct Arrow:View {
        let way:CGVector
        var body:some View {
            Image(systemName:way.dx==0 ? "arrow.up":way.dx<0 ? "arrow.left":"arrow.right").font(.system(size:11,weight:.bold)).foregroundStyle(.white)
                .frame(width:22,height:22).background(.tint,in:Circle())
        }
    }
}
extension PermissionBar {
    /// Pressed ×: nothing is lost, and the guide comes back to say so.
    func stop(){finish(.closed)}
}

/// Flick's icon, as the real app. Dropped in the list, it is what macOS adds.
struct IconGrip:NSViewRepresentable {
    let bar:PermissionBar
    final class Grip:NSView,NSDraggingSource {
        weak var bar:PermissionBar?
        private let art=NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath)
        override var mouseDownCanMoveWindow:Bool {false}
        override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
        override func resetCursorRects(){addCursorRect(bounds,cursor:.openHand)}
        override func draw(_ r:NSRect){art.draw(in:bounds)}
        override func mouseDown(with event:NSEvent){}
        override func mouseDragged(with event:NSEvent){
            guard bar?.held==false else{return}
            let item=NSDraggingItem(pasteboardWriter:Bundle.main.bundleURL as NSURL)
            item.setDraggingFrame(bounds,contents:art)
            bar?.pickedUp()
            beginDraggingSession(with:[item],event:event,source:self).animatesToStartingPositionsOnCancelOrFail=true
        }
        func draggingSession(_:NSDraggingSession,sourceOperationMaskFor:NSDraggingContext)->NSDragOperation {.copy}
        func draggingSession(_:NSDraggingSession,endedAt p:NSPoint,operation:NSDragOperation){bar?.letGo(at:p,taken:operation != [])}
    }
    func makeNSView(context:Context)->Grip {
        let v=Grip();v.bar=bar;v.setAccessibilityElement(true);v.setAccessibilityRole(.image);v.setAccessibilityLabel("Flick’s icon. Drag it into the list in System Settings.");return v
    }
    func updateNSView(_ v:Grip,context:Context){}
}

#if SETUP_TEST
extension PermissionBar {func pretend(_ say:Say,_ place:BarPlace){self.say=say;self.place=place}}
#endif
