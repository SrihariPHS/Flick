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
    /// Which end of the pill's place the drop keeps: -1 left, 1 right, 0 the middle. By a screen edge it stays in that corner.
    @Published var lean=0
    static func lean(_ middle:CGFloat,in area:NSRect)->Int {
        let half=Pill.width/2+60
        return middle-half<area.minX ? -1:middle+half>area.maxX ? 1:0
    }
    /// Someone is pointing at the row, or was a moment ago: long enough to cross the gap to the +.
    @Published var near=false
    private var leaving:DispatchWorkItem?
    var width:CGFloat {all.map{$0===active ? Pill.width:WaitingFlick.width}.reduce(0,+)+Pill.gap*CGFloat(all.count-1)}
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
    static func motion(_ reduce:Bool)->Animation {reduce ? .easeOut(duration:0.16):.spring(duration:0.42,bounce:0.15)}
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
        claude=f.claude;claudeModel=f.claudeModel;local=f.local;localModel=f.localModel;model=f.model;fast=f.fast;effort=f.effort;offered=f.offered
        pointer=f.pointer;icon=f.icon;focus=f.focus
    }
    /// Settings that are about you rather than about one Flick. Each keeps its own model.
    func match(_ f:Agent){
        if notes != f.notes {notes=f.notes};if lessons != f.lessons {lessons=f.lessons};if learn != f.learn {learn=f.learn}
        if yieldControl != f.yieldControl {yieldControl=f.yieldControl}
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
        withAnimation(motion){flock.insert(new)}
        new.pillKey=typing
        settled()
        new.boot(connect:true)
        presentActivity()
        if NotchLink.shared.attached {NotchLink.shared.push()}
        // Already on a call? Then so is this one, and your hands stay free.
        if calling {new.voice();pill.giveBackKeys()} else {beginInline()}
    }
    /// One Flick asked for another: it takes the task and works beside the one you are using.
    /// With five open it takes the place of one that is finished, or waits for that. It is never dropped without a word.
    func startFlick(_ task:String,since:Date=Date()){
        if flock.full,let done=flock.all.last(where:{$0 !== a && $0.helper && !$0.underway && !$0.quickRunning && $0.draft.isEmpty && (!$0.unread || $0.answerKept)}) {closeFlick(done)}
        guard !flock.full else{
            guard since>stopped,Date().timeIntervalSince(since)<600 else{if since>stopped {a.hint="Five Flicks are open, so this didn’t start: "+String(task.prefix(60))};return}
            if Date().timeIntervalSince(since)<1 {a.hint="Five Flicks are open. The next starts when one is free."}
            DispatchQueue.main.asyncAfter(deadline:.now()+2){[weak self] in self?.startFlick(task,since:since)}
            return
        }
        let asker=a
        addFlick()
        guard a !== asker else{return}
        a.helper=true;a.draft=task;a.backgroundNext=true;a.submit()
        turn(to:asker)
    }
    func turn(to f:Agent){
        guard f !== a else{return}
        f.helper=false
        let old=a,typing=pill.isKeyWindow
        f.match(old)
        old.park()
        f.pillVisible=old.pillVisible
        withAnimation(motion){flock.turn(to:f)}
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
        withAnimation(motion){flock.remove(f)}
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
    private var offer:Bool {!flock.full && (flock.several || flock.near || a.pillKey)}
    var body:some View {
        FromTheRight {
            ForEach(flock.all,id:\.ident){f in
                FlickCell(a:f,flock:flock,open:f===a)
                    .transition(reduce ? .opacity:.asymmetric(insertion:.scale(scale:0.6,anchor:.trailing).combined(with:.opacity.animation(.easeOut(duration:0.1))),
                                                              removal:.scale(scale:0.7).combined(with:.opacity.animation(.easeOut(duration:0.16)))))
            }
        }
        .padding(.trailing,Pill.margin+ActivityPanel.plus)
        .overlay(alignment:.topTrailing){
            if offer {
                AddFlick().padding(.top,(Pill.row-AddFlick.size)/2)
                    .offset(x:flock.plusLeads ? -(ActivityPanel.plus+Pill.margin+flock.width+Pill.gap):-Pill.margin)
                    .transition(reduce ? .opacity:.scale(scale:0.4,anchor:flock.plusLeads ? .trailing:.leading).combined(with:.opacity))
            }
        }
        .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.3,bounce:0.15),value:offer)
        .scaleEffect(a.pillVisible || reduce ? 1:0.9,anchor:.top)
        .offset(y:a.pillVisible || reduce ? 0:-10).opacity(a.pillVisible ? 1:0)
        .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.3,bounce:0.1),value:a.pillVisible)
        .padding(.top,Pill.margin)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topTrailing)
    }
}
/// Lines things up against the right edge. Each one's place is its own, so one that joins starts where it belongs
/// instead of being carried there by the others moving over.
private struct FromTheRight:Layout {
    func sizeThatFits(proposal:ProposedViewSize,subviews:Subviews,cache:inout ())->CGSize {
        let sizes=subviews.map{$0.sizeThatFits(.unspecified)},least=sizes.map(\.width).reduce(0,+)+Pill.gap*CGFloat(max(0,sizes.count-1))
        let given=proposal.width ?? least
        return CGSize(width:given.isFinite ? max(given,least):least,height:sizes.map(\.height).max() ?? 0)
    }
    func placeSubviews(in bounds:CGRect,proposal:ProposedViewSize,subviews:Subviews,cache:inout ()){
        var x=bounds.maxX
        for v in subviews.reversed() {
            let size=v.sizeThatFits(.unspecified)
            v.place(at:CGPoint(x:x-size.width,y:bounds.minY),proposal:ProposedViewSize(size));x-=size.width+Pill.gap
        }
    }
}

/// One Flick, open or waiting. It is a single piece of glass throughout, so folding up is one movement: everything
/// keeps its distance from the right edge, which is why the microphone and hang-up button never leave your sight.
struct FlickCell:View {
    @ObservedObject var a:Agent
    @ObservedObject var flock:Flock
    let open:Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    /// A new one starts as a drop the size of the + and pours itself out.
    @State private var grown:Bool
    @State private var over=false
    init(a:Agent,flock:Flock,open:Bool){
        self.a=a;self.flock=flock;self.open=open
        _grown=State(initialValue:!a.extra)
    }
    /// Of several, only the first in the row folds to a drop: it sits against the others. Further along it would leave a hole.
    private var drop:Bool {open && (!flock.several || flock.all.first===a) && !over && !flock.near && a.atRest}
    private var glance:Bool {open && !flock.several && !over && !flock.near && !drop && a.glance}
    private var bubble:CGSize {Glance.size(a)}
    private var room:CGFloat {open ? (drop ? Pill.row:glance ? bubble.width:Pill.width):WaitingFlick.width}
    private var small:Bool {drop || glance}
    /// Several in a row line up from the right. A single one grows out of the corner it is in.
    private var side:HorizontalAlignment {!open || flock.several || flock.lean>0 ? .trailing:flock.lean<0 ? .leading:.center}
    private var inner:HorizontalAlignment {side == .leading ? .leading:.trailing}
    private var form:CGSize {drop ? .zero:glance ? bubble:CGSize(width:Pill.width,height:0)}
    var body:some View {
        ZStack(alignment:.topTrailing){
            if open {
                // No fade on the way in: a fade that is cut short can leave the open pill bare. Its words are there from the first frame.
                Activity(a:a).opacity(small ? 0:1).allowsHitTesting(!small).accessibilityHidden(small).transition(.asymmetric(insertion:.identity,removal:.opacity.animation(.easeOut(duration:0.09))))
            } else {
                WaitingFlick(a:a,over:over).transition(.asymmetric(insertion:.opacity.animation(.easeOut(duration:0.2)),removal:.opacity.animation(.easeOut(duration:0.12))))
            }
            if glance {Glance(a:a).transition(.asymmetric(insertion:.opacity.animation(.easeOut(duration:0.2).delay(reduce ? 0:0.12)),removal:.opacity.animation(.easeOut(duration:0.08))))}
            if a.conversation {CallKeys(a:a,open:open).padding(.trailing,8).padding(.top,(Pill.row-32)/2).transition(.opacity.animation(.easeOut(duration:0.14)))}
        }
        .modifier(Pour(amount:grown ? 1:0,room:room,side:side))
        .frame(height:drop ? Pill.row:glance ? bubble.height:nil,alignment:.topTrailing)
        .frame(minHeight:Pill.row,alignment:.topTrailing)
        .overlay(alignment:.topLeading){
            if !open || small || Activity.header(a) {
                FlickMark(a:a,open:open && !drop).scaleEffect(over && !open && !reduce ? 1.14:1).padding(.leading,drop ? (Pill.row-24)/2:14).padding(.top,(Pill.row-24)/2)
                    .allowsHitTesting(false).transition(.opacity.animation(.easeOut(duration:0.14)))
            }
        }
        .overlay{if small {PillHandle(label:glance ? "Open Flick. "+a.reply:"Open Flick"){controller.beginInline()}}}
        .onChange(of:[small,flock.several],initial:true){_,_ in if open {ActivityPanel.dropUntil = !small ? Date()+0.35:flock.several ? .distantPast:.distantFuture}}
        .foregroundStyle(.primary)
        // While it pours out, the words stay inside the glass.
        .clipShape(RoundedRectangle(cornerRadius:Pill.radius,style:.continuous))
        .flickSurface(Pill.radius)
        .shadow(color:.black.opacity(0.12),radius:7,y:3)
        // Its place in the row is full size from the start, so it pours out to the left from beside the +.
        .frame(width:room,alignment:Alignment(horizontal:inner,vertical:.top))
        .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.34,bounce:0.12),value:form)
        .animation(reduce ? nil:.spring(duration:0.28,bounce:0.06),value:Activity.shape(a))
        .onHover{inside in withAnimation(reduce ? .easeOut(duration:0.12):.spring(duration:0.25,bounce:0.18)){over=inside};flock.hover(inside)}
        // The drop and the bubble sit in the middle of the pill's place, or in its corner by a screen edge. The place stays as wide as the pill. The row puts a cell
        // where its new width belongs at once, so a place that changed with it would make it lurch to one side.
        .frame(width:open ? Pill.width:WaitingFlick.width,alignment:Alignment(horizontal:side,vertical:.top))
        .onAppear{if !grown {withAnimation(Flock.motion(reduce)){grown=true}}}
    }
}

/// The words of an answer and nothing else, beside the mark.
struct Glance:View {
    @ObservedObject var a:Agent
    static let lines=4,left:CGFloat=46,right:CGFloat=18,line:CGFloat=21.5
    static func size(_ a:Agent)->CGSize {
        let words=NSAttributedString(string:String(a.formatted.characters),attributes:[.font:NSFont.systemFont(ofSize:15)])
        let one=ceil(words.size().width)+3,most=Pill.width-left-right
        if one<=most,!a.reply.contains("\n") {return CGSize(width:left+one+right,height:Pill.row)}
        let tall=words.boundingRect(with:NSSize(width:most-2,height:4000),options:[.usesLineFragmentOrigin,.usesFontLeading]).height
        let count=min(CGFloat(lines),max(1,(tall/18).rounded()))
        return CGSize(width:Pill.width,height:max(Pill.row,count*line-3.5+24))
    }
    var body:some View {
        let s=Self.size(a)
        // Plain, as it was measured: bold words are wider and would not fit.
        Text(String(a.formatted.characters)).font(.system(size:15)).lineSpacing(3.5).lineLimit(Self.lines).truncationMode(.tail)
            .frame(width:s.width-Self.left-Self.right,height:s.height,alignment:.leading)
            .padding(.leading,Self.left).padding(.trailing,Self.right).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// From a drop to its full width, measured afresh on every frame so its right end never leaves its place.
private struct Pour:ViewModifier,Animatable {
    var amount:CGFloat
    let room:CGFloat,side:HorizontalAlignment
    var animatableData:CGFloat {get{amount} set{amount=newValue}}
    func body(content:Content)->some View {content.frame(width:max(Pill.row,Pill.row+(room-Pill.row)*amount),alignment:side == .leading ? .topLeading:.topTrailing)}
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

/// Your voice, while it listens.
private struct Bars:View {
    let a:Agent
    @ObservedObject var meter:Meter
    let tint:Color,open:Bool
    @Environment(\.accessibilityReduceMotion) private var reduce
    var body:some View {
        HStack(spacing:2.5){
            ForEach(0..<5){i in
                Capsule().fill(a.muted && open ? AnyShapeStyle(.secondary):AnyShapeStyle(tint.opacity(open ? 1:0.75)))
                    .frame(width:2.5,height:a.muted ? 3:reduce ? 12:4+min(1,meter.level)*[8,14,18,13,8][i])
            }
        }.animation(reduce ? nil:.linear(duration:0.075),value:meter.level)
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
                Bars(a:a,meter:a.meter,tint:tint,open:open)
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
            .buttonStyle(Drop()).help("New Flick · ⌥⌘.").accessibilityLabel("New Flick")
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
                    .animation(reduce ? nil:.spring(duration:0.28,bounce:0.2),value:c.isPressed)
                    .animation(reduce ? .easeOut(duration:0.12):.spring(duration:0.28,bounce:0.17),value:over)
                    .onHover{over=$0;controller.flock.hover($0)}
            }
        }
    }
}
