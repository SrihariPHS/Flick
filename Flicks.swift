import SwiftUI
import AppKit

// Several Flicks in a row. Each has its own chat, task and call. One is open at full size. The others wait beside it,
// muted, with just a status mark and hang-up button. Their work carries on.

final class Flock:ObservableObject {
    /// Each one is a model connection of its own, and five still fit beside the pill on a laptop.
    static let most=5
    @Published private(set) var all:[Agent]
    @Published private(set) var active:Agent
    /// The + moves to the other end when the pill sits against the right edge of the screen.
    @Published var plusLeads=false
    /// Someone is pointing at the row, or was a moment ago: long enough to cross the gap to the +.
    @Published var near=false
    private var leaving:DispatchWorkItem?
    /// Closed, and on its way out at the place it had. SwiftUI can leave a view that is taken away in the middle of another
    /// movement on screen for ever, so the row shows these itself for a moment and then drops them.
    struct Departed {let agent:Agent,open:Bool,inset:CGFloat}
    @Published private(set) var departed=[Departed]()
    var width:CGFloat {all.map{$0===active ? Pill.width:WaitingFlick.width}.reduce(0,+)+Pill.gap*CGFloat(all.count-1)}
    /// Every one that is still drawn, whether it is staying or on its way out.
    var shown:Set<UUID> {Set(all.map(\.ident)+departed.map(\.agent.ident))}
    /// How far a Flick's right end is from the right end of the row.
    func inset(of f:Agent)->CGFloat {all.dropFirst(number(f)).reduce(0){$0+FlickCell.room($1===active)+Pill.gap}}
    private var order=[UUID]()
    init(){let first=Agent();all=[first];active=first;order=[first.ident]}
    var several:Bool {all.count>1}
    var full:Bool {all.count>=Self.most}
    func number(_ f:Agent)->Int {(all.firstIndex{$0===f} ?? 0)+1}
    func insert(_ f:Agent){
        f.hue=(0..<Self.most).first{n in !all.contains{$0.hue==n}} ?? 0
        all.append(f);turn(to:f)
    }
    func turn(to f:Agent){
        guard all.contains(where:{$0===f}) else{return}
        order.removeAll{$0==f.ident};order.append(f.ident)
        active=f
    }
    func remove(_ f:Agent){
        guard several,let at=all.firstIndex(where:{$0===f}) else{return}
        order.removeAll{$0==f.ident}
        departed.append(Departed(agent:f,open:f===active,inset:inset(of:f)))
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3){[weak self] in
            var still=Transaction();still.disablesAnimations=true
            withTransaction(still){self?.departed.removeAll{$0.agent===f}}
        }
        if f===active {
            // Back to whichever you used before this one.
            let next=order.last.flatMap{id in all.first{$0.ident==id}} ?? all[at==0 ? 1:at-1]
            active=next
        }
        all.remove(at:at)
        // The first in the row keeps the chat that comes back after a restart.
        all[0].extra=false
    }
    /// What one of them learns, they all know.
    func share(_ book:Book,from f:Agent){
        guard several,all.contains(where:{$0===f}) else{return}
        for other in all where other !== f && !other.privateMode {other.book=book}
    }
    func hover(_ inside:Bool){
        leaving?.cancel();leaving=nil
        if inside {if !near {near=true}} else {
            let task=DispatchWorkItem{[weak self] in self?.near=false}
            leaving=task;DispatchQueue.main.asyncAfter(deadline:.now()+0.7,execute:task)
        }
        controller.hovering=inside;controller.syncEscape()
    }
    /// The same springs as the row in Nook’s notch, so both move alike.
    static func motion(_ reduce:Bool)->Animation {reduce ? .easeOut(duration:0.16):.spring(duration:0.44,bounce:0.22)}
}

extension Agent {
    /// Tells them apart at a glance. Orange and red stay for “muted”, “needs you” and hanging up.
    func signal(_ scheme:ColorScheme)->Color {
        let dark=[Color.mint,Color(red:0.46,green:0.77,blue:1),Color(red:0.77,green:0.68,blue:1),Color(red:1,green:0.63,blue:0.80),Color(red:0.86,green:0.89,blue:0.47)]
        let light=[Color(red:0,green:0.42,blue:0.39),Color(red:0.03,green:0.36,blue:0.70),Color(red:0.42,green:0.28,blue:0.78),Color(red:0.72,green:0.15,blue:0.43),Color(red:0.40,green:0.39,blue:0.02)]
        return (scheme == .dark ? dark:light)[min(hue,4)]
    }
    /// How a waiting Flick is described to someone who can't see its mark.
    var parkedTitle:String {
        let state=conversation && !working && accessMessage.isEmpty && !paused ? "Muted":pillTitle
        let about=privateMode ? "":String(asked.prefix(60))
        return "Flick \(controller.flock.number(self)) · "+state+(about.isEmpty ? "":" · “\(about)”")
    }
    /// The same settings and the same privacy as the one you made it from. Its chat starts empty.
    func takeAfter(_ f:Agent){
        privateMode=f.privateMode;book=f.book;bookLocked=f.bookLocked
        match(f)
        claude=f.claude;claudeModel=f.claudeModel;model=f.model;fast=f.fast;effort=f.effort;offered=f.offered
        pointer=f.pointer;icon=f.icon;focus=f.focus
    }
    /// Settings that are about you rather than about one Flick. Each keeps its own model.
    func match(_ f:Agent){
        if notes != f.notes {notes=f.notes};if lessons != f.lessons {lessons=f.lessons};if learn != f.learn {learn=f.learn}
        if adaptive != f.adaptive {adaptive=f.adaptive};if yieldControl != f.yieldControl {yieldControl=f.yieldControl}
        if earlyOpen != f.earlyOpen {earlyOpen=f.earlyOpen};if largeSpeech != f.largeSpeech {largeSpeech=f.largeSpeech}
        if useVoiceProfile != f.useVoiceProfile {useVoiceProfile=f.useVoiceProfile}
        if hasVoiceProfile != f.hasVoiceProfile {hasVoiceProfile=f.hasVoiceProfile}
        if remember != f.remember {remember=f.remember}
    }
    /// Steps aside. The call stays up, but the microphone goes to whichever Flick is open.
    func park(){
        guard !parked else{return}
        parked=true;inline=false;pillKey=false;showSteps=false
        Markup.shared.fold(for:self);Coach.shared.fold(for:self)
        guard conversation else{return}
        hushed = !muted
        if muted {disconnectMic()} else {toggleMute()}
    }
    /// Comes back as you left it: talking if it was, muted if you had muted it.
    func unpark(){
        guard parked else{return}
        parked=false;unread=false
        Markup.shared.unfold(for:self);Coach.shared.unfold(for:self)
        guard conversation else{hushed=false;return}
        if hushed {hushed=false;if muted {toggleMute()}}
        else if voiceUnmute {startListening()}
    }
    enum Row:Equatable {case add,close,turn(Int),next}
    /// “New Flick”, “switch to the first Flick”, “close this Flick”.
    static func rowCommand(_ cmd:String)->Row? {
        let words=["one":1,"two":2,"three":3,"four":4,"five":5,"1":1,"2":2,"3":3,"4":4,"5":5,"first":1,"second":2,"third":3,"fourth":4,"fifth":5]
        let end=#"(?: please| now)?$"#,name=#"(?:flick|flik|flic)"#
        if matches(cmd,#"^(?:please )?(?:(?:can|could) you )?(?:(?:open|start|add|make|create|get|bring up|give me|i want|i need) )?(?:a |an |up a )?(?:new|another|one more) "#+name+end) {return .add}
        if matches(cmd,#"^(?:please )?(?:close|remove|dismiss|get rid of) (?:this|the current) "#+name+end) {return .close}
        if matches(cmd,#"^(?:please )?(?:(?:switch|go|change|move|swap|turn)(?: back| over)? to )?(?:the )?(?:other|next|previous|last) "#+name+end) {return .next}
        guard matches(cmd,#"^(?:please )?(?:switch|go|change|move|swap|turn|talk)(?: back| over)? to (?:the )?(?:(?:first|second|third|fourth|fifth) "#+name+"|"+name+#"(?: number)? (?:one|two|three|four|five|[1-5]))"#+end) else{return nil}
        return cmd.split(separator:" ").compactMap{words[String($0)]}.last.map{.turn($0)}
    }
    func rowCommand(_ text:String)->Bool {
        guard let row=Agent.rowCommand(normalized(text)) else{return false}
        let flock=controller.flock
        func say(_ s:String){if conversation {showReply(s)} else {hint=s}}
        switch row {
        case .add:if flock.full {say("Five Flicks is the most at once. Close one first.")} else {controller.addFlick()}
        case .close:if flock.several {controller.closeFlick(self)} else {say("This is the only Flick. Say “hide Flick” to put it away.")}
        case .next:
            guard flock.several else{say("There is only one Flick. Say “new Flick” to add another.");break}
            controller.turn(to:flock.all[flock.number(flock.active)%flock.all.count])
        case .turn(let n):
            if flock.all.indices.contains(n-1) {controller.turn(to:flock.all[n-1])} else {say("There is no Flick \(n). There \(flock.several ? "are \(flock.all.count)":"is one").")}
        }
        return true
    }
}

extension Controller {
    private var motion:Animation {Flock.motion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)}
    /// A new Flick grows out of the +. The one you were using mutes, folds up and slides left.
    func addFlick(){
        guard !flock.full else{a.hint="Five Flicks is the most at once. Close one first.";return}
        let old=a,calling=old.conversation,typing=pill.isKeyWindow
        if !calling {captureFocus()}
        let new=Agent()
        new.takeAfter(old);new.extra=true;new.pillVisible=old.pillVisible
        follow(new)
        pill.makeRoom(for:flock.all.count)
        old.park()
        pill.moving(motion){flock.insert(new)}
        new.pillKey=typing
        settled()
        new.boot(connect:true)
        presentActivity()
        if NotchLink.shared.attached {NotchLink.shared.push()}
        // Already on a call? Then so is this one, and your hands stay free.
        if calling {new.voice();pill.giveBackKeys()} else {beginInline()}
    }
    func turn(to f:Agent){
        guard f !== a else{return}
        let old=a,typing=pill.isKeyWindow
        f.match(old)
        old.park()
        f.pillVisible=old.pillVisible
        pill.moving(motion){flock.turn(to:f)}
        f.unpark();f.pillKey=typing
        settled()
        if typing {if f.typing {beginInline()} else {pill.giveBackKeys()}}
    }
    /// Ends whatever it is doing and takes it out of the row.
    func closeFlick(_ f:Agent){
        guard flock.several else{hide();return}
        let was=f===a
        f.stopVoice()
        if f.quickRunning {f.stopQuick()}
        if f.paused {f.clearCheckpoint()}
        if f.busy {f.send()}
        pill.moving(motion){flock.remove(f)}
        Watch.shared.clear(for:f);Lookout.shared.clear(for:f);forget(f);f.boot()
        if f.privateMode {Desk.run(["private-over",Agent.app,f.pillID])}
        f.detach();f.cleanImages()
        if was {let next=a;next.pillVisible=f.pillVisible;next.unpark();next.pillKey=pill.isKeyWindow;if pill.isKeyWindow && !next.typing {pill.giveBackKeys()}}
        settled()
    }
    /// Hanging up on a waiting Flick. If that was all it was doing, it goes.
    func hangUp(_ f:Agent){
        f.stopVoice()
        if f.parked && !f.underway && f.reply.isEmpty && f.draft.isEmpty {closeFlick(f)}
    }
    private func settled(){
        lastPhase="";syncEscape();refreshActivity()
        if settings.isVisible {openSettings(a.settingsTab)}
    }
}

/// The row itself.
struct FlickRow:View {
    @ObservedObject var flock:Flock
    var body:some View {FlickRowBody(flock:flock,a:flock.active)}
}
private struct FlickRowBody:View {
    @ObservedObject var flock:Flock
    @ObservedObject var a:Agent
    @Environment(\.accessibilityReduceMotion) private var reduce
    private struct Cell:Identifiable {let agent:Agent,open:Bool,inset:CGFloat,gone:Bool;var id:UUID {agent.ident}}
    private var cells:[Cell] {
        flock.departed.map{Cell(agent:$0.agent,open:$0.open,inset:$0.inset,gone:true)}+flock.all.map{Cell(agent:$0,open:$0===a,inset:flock.inset(of:$0),gone:false)}
    }
    private var offer:Bool {!flock.full && (flock.several || flock.near || a.underway || a.pillKey)}
    var body:some View {
        ZStack(alignment:.topTrailing) {
            ForEach(cells){cell in
                let middle=UnitPoint(x:1-FlickCell.room(cell.open)/2/Pill.width,y:0.5)
                FlickCell(a:cell.agent,flock:flock,open:cell.open,inset:cell.inset,span:flock.width)
                    .scaleEffect(cell.gone && !reduce ? 0.4:1,anchor:middle)
                    .opacity(cell.gone ? 0:1).animation(.easeOut(duration:0.16),value:cell.gone)
                    .allowsHitTesting(!cell.gone).accessibilityHidden(cell.gone)
                    .transition(.asymmetric(insertion:reduce ? .opacity:.scale(scale:0.3,anchor:.trailing).combined(with:.opacity.animation(.easeOut(duration:0.1))),removal:.identity))
            }
        }
        .frame(maxWidth:.infinity,alignment:.topTrailing)
        .padding(.trailing,Pill.margin+ActivityPanel.plus)
        .overlay(alignment:.topTrailing){
            AddFlick().padding(.top,(Pill.row-AddFlick.size)/2)
                .scaleEffect(offer || reduce ? 1:0.4,anchor:flock.plusLeads ? .trailing:.leading).opacity(offer ? 1:0)
                .allowsHitTesting(offer).accessibilityHidden(!offer)
                .modifier(PlusPlace(out:flock.plusLeads ? ActivityPanel.plus+Pill.margin+flock.width+Pill.gap:Pill.margin))
        }
        .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.34,bounce:0.24),value:offer)
        .scaleEffect(a.pillVisible || reduce ? 1:0.9,anchor:.top)
        .offset(y:a.pillVisible || reduce ? 0:-10).opacity(a.pillVisible ? 1:0)
        .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.3,bounce:0.1),value:a.pillVisible)
        .padding(.top,Pill.margin)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
    }
}
/// One Flick, open or waiting. It is a single piece of glass throughout, so folding up is one movement: everything
/// keeps its distance from the right edge, which is why the microphone and hang-up button never leave your sight.
struct FlickCell:View {
    @ObservedObject var a:Agent
    @ObservedObject var flock:Flock
    let open:Bool
    let inset,span:CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// A new one starts as a drop the size of the + and pours itself out.
    @State private var grown:Bool
    @State private var over=false
    init(a:Agent,flock:Flock,open:Bool,inset:CGFloat=0,span:CGFloat=Pill.width){
        self.a=a;self.flock=flock;self.open=open;self.inset=inset;self.span=span
        _grown=State(initialValue:!a.extra)
    }
    static func room(_ open:Bool)->CGFloat {open ? Pill.width:WaitingFlick.width}
    var body:some View {
        ZStack(alignment:.topTrailing){
            if open {
                Activity(a:a).transition(.asymmetric(insertion:.opacity.animation(.easeOut(duration:0.22).delay(reduce ? 0:0.17)),removal:.opacity.animation(.easeOut(duration:0.09))))
            } else {
                WaitingFlick(a:a,over:over).transition(.asymmetric(insertion:.opacity.animation(.easeOut(duration:0.2)),removal:.opacity.animation(.easeOut(duration:0.12))))
            }
            if a.conversation {CallKeys(a:a,open:open).padding(.trailing,8).padding(.top,8).transition(.opacity.animation(.easeOut(duration:0.14)))}
        }
        .modifier(CellMotion(id:a.ident,amount:grown ? 1:0,room:Self.room(open),inset:inset,span:span,hover:{inside in
            withAnimation(reduce ? .easeOut(duration:0.12):.spring(duration:0.3,bounce:0.4)){over=inside}
            flock.hover(inside)
        }){
            if !open || Activity.header(a) {
                FlickMark(a:a,open:open).scaleEffect(over && !open && !reduce ? 1.14:1).padding(.leading,14).padding(.top,12)
                    .allowsHitTesting(false).transition(.opacity.animation(.easeOut(duration:0.14)))
            }
        })
        .foregroundStyle(.primary)
        // What it says can change in the same moment as the row. Keep the row's own movement.
        .transaction(value:Activity.shape(a)){if reduce {$0.animation=nil} else if $0.animation == nil {$0.animation = .spring(duration:0.28,bounce:0.06)}}
        .onAppear{if !grown {withAnimation(Flock.motion(reduce)){grown=true}}}
    }
}

/// How far left the row is really drawn, from the right end of the open pill. On a busy Mac a movement can end long after
/// it was due, so the window goes by this, and not by the clock, before it takes back the room.
final class RowReach {
    static let shared=RowReach()
    private var cells=[UUID:CGFloat](),plus:CGFloat=0
    func drawn(_ id:UUID?,_ far:CGFloat){if let id {cells[id]=far} else {plus=far}}
    /// Whether every one of these fits in a row this wide. The + may stand past its left end. One that has left can still be
    /// worked out once more after it went, so only those in the row now count.
    func fits(_ width:CGFloat,_ shown:Set<UUID>)->Bool {
        cells=cells.filter{shown.contains($0.key)}
        return (cells.values.max() ?? 0)<=width+1 && plus<=width+Pill.gap+AddFlick.size+1
    }
}
private struct PlusPlace:ViewModifier,Animatable {
    var out:CGFloat
    var animatableData:CGFloat {get{out} set{out=newValue}}
    func body(content:Content)->some View {
        let _=RowReach.shared.drawn(nil,out-ActivityPanel.plus-Pill.margin+AddFlick.size)
        content.offset(x:-out)
    }
}
/// A fold and its slide have to be one animation. If they are interrupted,
/// the outgoing call must never slide into a small slot while still wide.
private struct CellMotion<Mark:View>:ViewModifier,Animatable {
    let id:UUID
    var amount,room,inset,span:CGFloat
    let hover:(Bool)->Void
    @ViewBuilder let mark:Mark
    typealias Pair=AnimatablePair<CGFloat,CGFloat>
    var animatableData:AnimatablePair<Pair,Pair> {
        get{.init(.init(amount,room),.init(inset,span))}
        set{amount=newValue.first.first;room=newValue.first.second;inset=newValue.second.first;span=newValue.second.second}
    }
    func body(content:Content)->some View {
        let slot=min(Pill.width,max(WaitingFlick.width,room))
        let width=Pill.row+(slot-Pill.row)*min(1,max(0,amount))
        let row=min(RowHost.full-2*(ActivityPanel.plus+Pill.margin),max(Pill.width,span))
        let away=min(max(0,inset),row-width)
        let _=RowReach.shared.drawn(id,away+width)
        content.frame(width:width,alignment:.topTrailing)
            .frame(minHeight:Pill.row,alignment:.topTrailing)
            .overlay(alignment:.topLeading){mark}
            .flickSurface(Pill.radius)
            .shadow(color:.black.opacity(0.12),radius:7,y:3)
            .onHover(perform:hover)
            .frame(width:Pill.width,alignment:.topTrailing)
            .offset(x:-away)
    }
}

/// Keep hang-up anchored at the right edge. Only the active call has a microphone.
struct CallKeys:View {
    @Environment(\.colorScheme) private var scheme
    static let width:CGFloat=32+4+40
    @ObservedObject var a:Agent
    let open:Bool
    var body:some View {
        let name=open ? "":" Flick \(controller.flock.number(a))"
        HStack(spacing:4){
            if open {
                Button {a.toggleMute()} label:{
                    Image(systemName:a.muted ? "mic.slash.fill":"mic.fill").foregroundStyle(a.muted || scheme == .light ? Color.black:Color.white)
                }.buttonStyle(PillKey(fill:a.muted ? Color(.sRGB,red:1,green:0.64,blue:0.15):.primary.opacity(0.1)))
                    .help(a.muted ? (a.voiceUnmute ? "Unmute, or say “unmute”":"Unmute"):"Mute, or say “mute”")
                    .accessibilityLabel((a.muted ? "Unmute":"Mute")+name)
                    .transition(.opacity)
            }
            Button {if open {a.stopVoice()} else {controller.hangUp(a)}} label:{Image(systemName:"phone.down.fill").symbolRenderingMode(.monochrome).foregroundStyle(Color.white)}
                .buttonStyle(PillKey(fill:Color(.sRGB,red:0.89,green:0.13,blue:0.19),width:open ? 40:32)).help(a.working ? "End call · the task continues":"End call").accessibilityLabel(open ? "End call":"End call with"+name)
        }
    }
}

/// What a Flick is doing, in its own colour.
struct FlickMark:View {
    @ObservedObject var a:Agent
    let open:Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    private var nothing:Bool {!open && a.reply.isEmpty && !a.paused && !a.needsHelp}
    var body:some View {
        let tint=a.signal(scheme)
        Group {
            if a.working && a.accessMessage.isEmpty {
                Working(tint:tint,still:reduce)
            } else if a.conversation && a.accessMessage.isEmpty && !a.paused && !(a.parked && a.unread) {
                HStack(spacing:2.5){
                    ForEach(0..<5){i in
                        Capsule().fill(a.muted && open ? AnyShapeStyle(.secondary):AnyShapeStyle(tint.opacity(open ? 1:0.75)))
                            .frame(width:2.5,height:a.muted ? 3:reduce ? 12:4+min(1,a.level)*[8,14,18,13,8][i])
                    }
                }.animation(reduce ? nil:.linear(duration:0.075),value:a.level)
            } else {
                Image(systemName:nothing ? "circle.fill":a.pillMark).font(.system(size:nothing ? 8:16,weight:.semibold))
                    .foregroundStyle(!open && !a.accessMessage.isEmpty || a.accessMessage.isEmpty && (a.needsHelp || a.spent) ? Color.orange:a.outcome=="stopped" ? Color.secondary:tint)
                    .contentTransition(.symbolEffect(.replace))
                    .symbolEffect(.pulse,isActive:!open && !a.accessMessage.isEmpty && !reduce)
                    .symbolEffect(.bounce,options:.nonRepeating,value:a.parked && a.unread && !reduce)
            }
        }.frame(width:24,height:24).accessibilityHidden(true)
    }
}

/// A Flick that is waiting. Click its mark to return with the previous microphone state.
struct WaitingFlick:View {
    @ObservedObject var a:Agent
    let over:Bool
    static let width:CGFloat=14+24+12+32+8
    var body:some View {
        HStack(spacing:0){
            Spacer(minLength:0)
            if !a.conversation {
                if a.working {
                    Button {a.clearCallContext();a.voiceBacklog=[];if a.quickRunning {a.stopQuick()} else {a.send()}} label:{Image(systemName:"stop.fill")}
                        .buttonStyle(PillKey()).help("Stop").accessibilityLabel("Stop Flick \(controller.flock.number(a))")
                } else {
                    Button {controller.closeFlick(a)} label:{Image(systemName:"xmark")}
                        .buttonStyle(PillKey()).help("Close this Flick").accessibilityLabel("Close Flick \(controller.flock.number(a))")
                }
            }
        }
        .padding(.trailing,8).frame(width:Self.width,height:Pill.row)
        .background{
            ZStack {
                Color.primary.opacity(over ? 0.07:0)
                PillHandle(label:"Open "+a.parkedTitle){controller.turn(to:a)}
            }
        }
        .help(a.parkedTitle)
    }
}

struct AddFlick:View {
    static let size:CGFloat=36
    var body:some View {
        Button {controller.addFlick()} label:{Image(systemName:"plus").font(.system(size:14,weight:.semibold))}
            .buttonStyle(Drop()).help("New Flick · \(Home.add)").accessibilityLabel("New Flick")
    }
    struct Drop:ButtonStyle {
        func makeBody(configuration c:Configuration)->some View {Face(c:c)}
        struct Face:View {
            let c:Configuration
            @Environment(\.accessibilityReduceMotion) private var reduce
            @State private var over=false
            var body:some View {
                c.label.rotationEffect(.degrees(over && !reduce ? 90:0))
                    .frame(width:AddFlick.size,height:AddFlick.size)
                    .background(Color.primary.opacity(c.isPressed ? 0.16:over ? 0.1:0)).contentShape(Circle())
                    .flickSurface(AddFlick.size/2)
                    .shadow(color:.black.opacity(0.1),radius:5,y:2)
                    .scaleEffect(reduce ? 1:c.isPressed ? 0.84:over ? 1.06:1)
                    .animation(reduce ? nil:.spring(duration:0.34,bounce:0.42),value:c.isPressed)
                    .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.34,bounce:0.35),value:over)
                    .onHover{over=$0;controller.flock.hover($0)}
            }
        }
    }
}
