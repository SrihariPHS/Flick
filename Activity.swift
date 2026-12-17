import SwiftUI
import AppKit

final class ActivityPanel:NSPanel {
    override var canBecomeKey:Bool {true}
    override var canBecomeMain:Bool {false}
}
struct Activity:View {
    @ObservedObject var a:Agent
    @Environment(\.accessibilityReduceMotion) var reduce
    @FocusState var writing:Bool
    var showingReply:Bool {a.conversation && !a.replyText.isEmpty && !a.inline && a.accessMessage.isEmpty}
    var bodyHeight:CGFloat {a.replyText.count<70 ? 58:a.replyText.count<150 ? 104:174}
    var active:Bool {a.busy || a.conversation}
    var body:some View {
        VStack(alignment:.leading,spacing:0) {
        HStack(spacing:8) {
            if !a.accessMessage.isEmpty {
                Image(systemName:"hand.raised").foregroundStyle(.cyan)
                Text(a.accessMessage).font(.system(size:13,weight:.medium)).lineLimit(2).frame(maxWidth:210).help(a.accessMessage)
                Button("Deny"){a.answerAccess(false)}.padding(.horizontal,5)
                Button {a.answerAccess(true)} label:{
                    Text("Allow").fontWeight(.semibold).padding(.horizontal,12).frame(height:29).background(.blue,in:Capsule())
                }
                if a.conversation {CallButtons(a:a)}
            } else if a.inline {
                Button {controller.show()} label:{Image(systemName:"arrow.up.left.and.arrow.down.right").frame(width:23,height:28)}.help("Open full composer").buttonStyle(Tap(lit:true))
                TextField(a.busy ? "Add context…" : "Ask Flick…",text:$a.draft)
                    .textFieldStyle(.plain).font(.system(size:15)).frame(width:195).focused($writing)
                    .disabled(a.pending).onSubmit{controller.sendInline()}
                    .onAppear{DispatchQueue.main.async{writing=true}}
                    .onExitCommand{controller.closeInline()}
                Button {controller.sendInline()} label:{Image(systemName:"arrow.up.circle.fill").font(.system(size:24)).foregroundStyle(.cyan)}.disabled(!a.canSubmit).help("Send")
                Button {controller.closeInline()} label:{Image(systemName:"xmark").frame(width:24,height:28)}.help("Keep draft and collapse")
            } else {
            Button {controller.beginInline()} label:{
                HStack(spacing:9) {
                    if a.listening && !a.muted {
                        HStack(spacing:2) {
                            ForEach(0..<5){i in Capsule().fill(.mint).frame(width:2.5,height:reduce ? 13:4+a.level*[8,15,20,13,8][i])}
                        }.frame(width:22,height:24).animation(reduce ? nil:.linear(duration:0.075),value:a.level)
                    } else {
                        Image(systemName:a.mark).font(.system(size:15,weight:.medium)).frame(width:22)
                            .foregroundStyle(a.failed || a.phase=="Blocked" ? Color.orange : active ? .cyan : .mint)
                            .symbolEffect(.pulse,isActive:active && !reduce)
                            .contentTransition(.symbolEffect(.replace))
                    }
                    VStack(alignment:.leading,spacing:2){
                        if showingReply {
                            Text(a.muted ? "Muted":a.hearing ? "Hearing you…":a.busy ? "Working…":"Listening").font(.system(size:14,weight:.semibold))
                        }
                        if !showingReply && a.conversation && !a.caption.isEmpty {
                            Text(a.caption).font(.system(size:12,weight:.medium)).italic().lineLimit(1).truncationMode(.head)
                        }
                        if !showingReply {Text(a.phase)
                        .truncationMode(.head).lineLimit(1).font(.system(size:13,weight:.medium))}
                    }.frame(maxWidth:showingReply ? 116:a.caption.isEmpty ? nil:160,alignment:.leading)
                    if !showingReply && (a.busy || a.conversation) {
                        Text(a.conversation ? a.callStarted:a.started,style:.timer).monospacedDigit().font(.caption).foregroundStyle(.secondary).fixedSize()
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
                    Image(systemName:"stop.fill").font(.system(size:10)).frame(width:26,height:26).background(.white.opacity(0.12),in:Circle())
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
            }.scrollBounceBehavior(.basedOnSize).frame(height:bodyHeight)
            .transition(.opacity.combined(with:.move(edge:.top)))
        }
        }.buttonStyle(Tap()).frame(width:showingReply ? 452:nil).clipped()
        .glassEffect(.regular,in:RoundedRectangle(cornerRadius:22,style:.continuous)).animation(reduce ? nil:.easeOut(duration:0.18),value:showingReply).environment(\.colorScheme,.dark)
        .shadow(color:.black.opacity(0.17),radius:8,y:3)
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
        let top=pill.frame.maxY
        var frame=pill.frame;frame.origin.y=top-height;frame.size.height=height
        if pill.frame != frame {pill.setFrame(frame,display:true)}
    }
    func beginInline(){
        if !a.busy && !a.conversation && !a.paused {captureFocus()}
        a.hush();a.inline=true;presentActivity();pill.makeKeyAndOrderFront(nil);DispatchQueue.main.async {if self.a.inline {self.pill.makeKey()}}
    }
    func closeInline(){
        a.inline=false;pill.resignKey()
    }
    func sendInline(){
        guard a.canSubmit else{return}
        a.submit()
        if a.pending || a.draft.isEmpty {closeInline()}
    }
    func presentActivity(){
        guard !shown,!a.pillVisible else{return}
        if !pill.isVisible {
            let s=(NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main!).visibleFrame
            pill.setFrameOrigin(NSPoint(x:round(s.midX)-243,y:s.maxY+8-pill.frame.height))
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
        panel.ignoresMouseEvents=true;panel.hidesOnDeactivate=false
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient,.ignoresCycle]
        let view=NSView();view.wantsLayer=true;panel.contentView=view
        for (layer,width) in [(halo,5.0),(ring,2.5)] {layer.fillColor=nil;layer.lineWidth=width;view.layer?.addSublayer(layer)}
    }
    func show(_ rect:CGRect){
        guard let primary=NSScreen.screens.first,rect.width>0,rect.height>0,rect.width<1400,rect.height<900 else{return}
        serial+=1
        let id=serial,outer=rect.insetBy(dx:-10,dy:-10)
        panel.setFrame(CGRect(x:outer.minX,y:primary.frame.maxY-outer.maxY,width:outer.width,height:outer.height),display:false)
        let box=CGRect(origin:.zero,size:outer.size).insetBy(dx:6,dy:6),radius=min(9,box.height/2,box.width/2)
        let path=CGPath(roundedRect:box,cornerWidth:radius,cornerHeight:radius,transform:nil)
        CATransaction.begin();CATransaction.setDisableActions(true)
        let scale=NSScreen.screens.first{$0.frame.intersects(panel.frame)}?.backingScaleFactor ?? 2
        for layer in [halo,ring] {layer.contentsScale=scale;layer.frame=CGRect(origin:.zero,size:outer.size);layer.path=path}
        halo.strokeColor=NSColor.white.withAlphaComponent(0.85).cgColor;ring.strokeColor=NSColor.controlAccentColor.cgColor
        CATransaction.commit()
        panel.alphaValue=1;panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.5){[self] in
            guard serial==id else{return}
            NSAnimationContext.runAnimationGroup({$0.duration=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0:0.18;panel.animator().alphaValue=0}){[self] in
                if serial==id {panel.orderOut(nil)}
            }
        }
    }
}
