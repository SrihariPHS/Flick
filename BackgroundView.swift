import SwiftUI
import AppKit
@preconcurrency import ScreenCaptureKit

/// A small, in-memory view of windows used by work that was sent behind the user's apps.
final class BackgroundView: NSObject, ObservableObject {
    static let shared=BackgroundView()
    final class Job:ObservableObject,Identifiable {
        let id:UUID
        weak var agent:Agent?
        var app:String
        var pid:pid_t
        var window:CGWindowID?
        @Published var line="Working…"
        @Published var image:NSImage?
        init(_ a:Agent,app:String,pid:pid_t,window:CGWindowID?){id=a.ident;agent=a;self.app=app;self.pid=pid;self.window=window}
    }
    @Published private(set) var jobs=[Job]()
    @Published var folded=false
    /// Jobs whose card was closed. They carry on, and the next job gets a card again.
    private var closed=Set<UUID>()
    func close(_ agents:[Agent]?=nil){closed.formUnion(jobs.map(\.id));sync(agents ?? jobs.compactMap(\.agent))}
    private var panel:BackgroundPanel?
    private var timer:DispatchSourceTimer?
    private var generation=0
    private var hashes=[UUID:UInt64]()
    private let queue=DispatchQueue(label:"flick.background-view",qos:.utility)
    private var corner=Corner.bottomRight
    private enum Corner:String {case topLeft,topRight,bottomLeft,bottomRight}

    private override init(){
        super.init()
        if let saved=defaults.string(forKey:"backgroundViewCorner"),let c=Corner(rawValue:saved){corner=c}
    }
    static func shouldShow(_ a:Agent)->Bool {a.busy && a.backgroundTurn}
    static func captureAllowed()->Bool {CGPreflightScreenCaptureAccess()}
    func sync(_ agents:[Agent]){
        closed.formIntersection(agents.filter{Self.shouldShow($0)}.map(\.ident))
        let active=agents.filter{Self.shouldShow($0) && !closed.contains($0.ident)}
        let ids=Set(active.map(\.ident))
        for old in jobs where !ids.contains(old.id) {hashes[old.id]=nil}
        jobs=active.map{job(for:$0)}
        if jobs.isEmpty {stop();return}
        show()
        if Self.captureAllowed() {startTimer()} else {timer?.cancel();timer=nil}
        for job in jobs {job.line=job.agent?.live ?? "Working…"}
    }
    private func existing(_ a:Agent)->Job? {jobs.first{$0.id==a.ident}}
    private func job(for a:Agent)->Job {
        let app=targetApp(a.backgroundApp.isEmpty ? a.focus:a.backgroundApp),rows=windowRows(pid:app?.processIdentifier)
        if let job=existing(a) {
            if job.pid != (app?.processIdentifier ?? 0) {job.image=nil;hashes[job.id]=nil}
            job.app=app?.localizedName ?? (a.backgroundApp.isEmpty ? (a.focus.isEmpty ? "the app":a.focus):a.backgroundApp)
            job.pid=app?.processIdentifier ?? 0
            if let id=rows.first?.id {job.window=id}
            return job
        }
        return make(a)
    }
    private func make(_ a:Agent)->Job {
        let app=targetApp(a.backgroundApp.isEmpty ? a.focus:a.backgroundApp),rows=windowRows(pid:app?.processIdentifier)
        let name=a.backgroundApp.isEmpty ? (a.focus.isEmpty ? "the app":a.focus):a.backgroundApp
        let job=Job(a,app:app?.localizedName ?? name,pid:app?.processIdentifier ?? 0,window:rows.first?.id)
        return job
    }
    private func targetApp(_ name:String)->NSRunningApplication? {
        guard !name.isEmpty else{return NSWorkspace.shared.frontmostApplication}
        return NSWorkspace.shared.runningApplications.first {$0.localizedName?.caseInsensitiveCompare(name) == .orderedSame}
            ?? NSWorkspace.shared.runningApplications.first{$0.localizedName?.localizedCaseInsensitiveContains(name)==true}
    }
    private struct Window {let id:CGWindowID;let title:String;let frame:CGRect}
    private func windowRows(pid:pid_t?)->[Window] {
        let rows=(CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]]) ?? []
        return rows.compactMap{row in
            guard row[kCGWindowLayer as String] as? Int==0,(pid == nil || row[kCGWindowOwnerPID as String] as? pid_t == pid),
                  let id=row[kCGWindowNumber as String] as? CGWindowID,
                  let box=row[kCGWindowBounds as String] as? NSDictionary,let frame=CGRect(dictionaryRepresentation:box),frame.width>100,frame.height>70 else{return nil}
            return Window(id:id,title:row[kCGWindowName as String] as? String ?? "",frame:frame)
        }
    }
    private func show(){
        guard panel==nil else{panel?.update(self);return}
        let p=BackgroundPanel(manager:self);panel=p;p.orderFrontRegardless();place(p)
    }
    private func stop(){generation+=1;timer?.cancel();timer=nil;panel?.orderOut(nil);panel=nil}
    func place(_ p:BackgroundPanel){
        guard let area=p.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else{return}
        let h=p.frame.height,w=p.frame.width,inset:CGFloat=12
        let x=corner == .topLeft || corner == .bottomLeft ? area.minX+inset:area.maxX-w-inset
        let y=corner == .topLeft || corner == .topRight ? area.maxY-h-inset:area.minY+inset
        p.setFrameOrigin(NSPoint(x:x,y:y))
    }
    func moved(_ p:BackgroundPanel){
        guard let area=p.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else{return}
        let left=p.frame.midX < area.midX,top=p.frame.midY >= area.midY
        corner=top ? (left ? .topLeft:.topRight):(left ? .bottomLeft:.bottomRight)
        defaults.set(corner.rawValue,forKey:"backgroundViewCorner")
    }
    private func startTimer(){
        guard timer==nil else{return}
        let t=DispatchSource.makeTimerSource(queue:queue);t.schedule(deadline:.now(),repeating:.milliseconds(500),leeway:.milliseconds(80))
        let ticket=generation;t.setEventHandler{[weak self] in self?.capture(ticket)};timer=t;t.resume()
    }
    private func capture(_ ticket:Int){
        guard ticket==generation else{return}
        let jobs=jobs
        for job in jobs {capture(job,ticket:ticket)}
    }
    private func capture(_ job:Job,ticket:Int){
        guard Self.captureAllowed() else{return}
        let id=job.window,pid=job.pid
        Task.detached(priority:.utility){[weak self,weak job] in
            guard let self else{return}
            guard let content=try? await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:true) else{return}
            let window=content.windows.first(where:{id != nil && $0.windowID==id}) ?? content.windows.first(where:{pid != 0 && $0.owningApplication?.processID==pid})
            guard let window else{return}
            let w=max(1,Int((window.frame.width*2).rounded()))
            let c=SCStreamConfiguration();c.width=min(560,w);c.height=max(1,Int(CGFloat(c.width)*window.frame.height/max(1,window.frame.width)));c.showsCursor=false;c.ignoreShadowsSingleWindow=true
            guard let cg=try? await SCScreenshotManager.captureImage(contentFilter:SCContentFilter(desktopIndependentWindow:window),configuration:c) else{return}
            let hash=self.hash(cg),windowID=window.windowID
            DispatchQueue.main.async {guard ticket==self.generation,let job else{return};job.window=windowID
                guard self.hashes[job.id] != hash else{return};self.hashes[job.id]=hash
                job.image=NSImage(cgImage:cg,size:NSSize(width:cg.width,height:cg.height));self.panel?.update(self)
            }
        }
    }
    private func hash(_ image:CGImage)->UInt64 {
        guard let data=image.dataProvider?.data else{return 0}
        let bytes=CFDataGetBytePtr(data),count=CFDataGetLength(data);var h:UInt64=1469598103934665603
        for i in stride(from:0,to:count,by:max(1,count/4096)){h ^= UInt64(bytes?[i] ?? 0);h &*= 1099511628211}
        return h
    }
    func stop(_ job:Job){
        guard let a=job.agent else{return};a.clearCallContext();if a.quickRunning {a.stopQuick()} else if a.busy {a.send()}
    }
    func open(_ job:Job){job.agent.flatMap{targetApp($0.backgroundApp.isEmpty ? $0.focus:$0.backgroundApp)}?.activate(options:.activateIgnoringOtherApps)}
    func toggleFold(){folded.toggle();panel?.update(self)}
}

final class BackgroundPanel:NSPanel {
    weak var manager:BackgroundView?
    init(manager:BackgroundView){
        self.manager=manager;super.init(contentRect:NSRect(x:0,y:0,width:280,height:150),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        isOpaque=false;backgroundColor = .clear;hasShadow=true;level = .statusBar;hidesOnDeactivate=false;isMovableByWindowBackground=true;becomesKeyOnlyIfNeeded=false
        collectionBehavior=[.fullScreenAuxiliary,.canJoinAllSpaces,.stationary,.ignoresCycle];contentView=NSHostingView(rootView:BackgroundCard(manager:manager));isReleasedWhenClosed=false
    }
    override var canBecomeKey:Bool {false}
    override func mouseUp(with event:NSEvent){super.mouseUp(with:event);manager?.moved(self)}
    func update(_ manager:BackgroundView){(contentView as? NSHostingView<BackgroundCard>)?.rootView=BackgroundCard(manager:manager);setContentSize(NSSize(width:280,height:contentView?.fittingSize.height ?? 150))}
}

struct BackgroundCard:View {
    @ObservedObject var manager:BackgroundView
    var body:some View {
        let jobs=manager.jobs
        VStack(alignment:.leading,spacing:7){
            if let first=jobs.first {
                HStack(spacing:7){
                    Text(first.app+" · "+first.line).font(.system(size:13,weight:.medium)).foregroundStyle(.white).lineLimit(1)
                    Spacer()
                    Button{manager.toggleFold()} label:{Image(systemName:manager.folded ? "chevron.down":"chevron.up")}.buttonStyle(.plain).foregroundStyle(.white.opacity(0.75)).help(manager.folded ? "Show live view":"Fold live view").accessibilityLabel(manager.folded ? "Show live view":"Fold live view")
                    Button{manager.close()} label:{Image(systemName:"xmark")}.buttonStyle(.plain).foregroundStyle(.white.opacity(0.75)).help("Hide · Flick carries on").accessibilityLabel("Hide this card")
                    if manager.folded {Button("Stop"){manager.stop(first)}.buttonStyle(CoachKey(tint:.white.opacity(0.86))).accessibilityLabel("Stop \(first.app)")}
                }
                if !manager.folded {
                    if let image=first.image {Button{manager.open(first)} label:{Image(nsImage:image).resizable().scaledToFill().frame(width:252,height:112).clipShape(RoundedRectangle(cornerRadius:10,style:.continuous))}.buttonStyle(.plain).help("Show \(first.app)").accessibilityLabel("Show \(first.app)")}
                    ForEach(jobs.dropFirst()){job in Text(job.app+" · "+job.line).font(.system(size:12)).foregroundStyle(.white.opacity(0.84)).lineLimit(1)}
                }
                if !manager.folded {HStack{Spacer();Button("Stop"){manager.stop(first)}.buttonStyle(CoachKey(tint:.white.opacity(0.86))).accessibilityLabel("Stop \(first.app)")}}
            }
        }.padding(12).frame(width:280,alignment:.leading).background(Color(white:0.1),in:RoundedRectangle(cornerRadius:18,style:.continuous)).overlay{RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(.white.opacity(0.18),lineWidth:0.75)}
    }
}
