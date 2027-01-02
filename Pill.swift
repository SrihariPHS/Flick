import SwiftUI
import AppKit

// The pill is all of Flick: ask, watch, talk, read, approve and follow up. Settings has its own box.
//
// What Flick is doing (busy, on a call, paused), what is on show (the typing row, a reply, an
// approval) and whether the pill is on screen are separate. Work never changes the pill's shape,
// and only you dismiss it.

extension Agent {
    static let pausedNote="Paused. Press Play to carry on."
    static let hiddenReply="Open Flick to read the reply"
    var working:Bool {busy || quickRunning}
    /// Another Flick has the screen. This one starts by itself when it is free. The bridge says so in these words.
    var queued:Bool {busy && status=="Waiting for the screen"}
    /// Something is going on, so typing opens a row beneath it instead of being the pill itself.
    var underway:Bool {working || conversation || paused || !accessMessage.isEmpty}
    var typing:Bool {!underway || inline}
    /// The words worth showing. While a task runs, its drafts and steps stay out of the way.
    var reply:String {
        if conversation {return replyText}
        return working || answer==Agent.pausedNote ? "":answer
    }
    /// Allowing this is remembered, so it says so.
    var lasting:Bool {!privateMode && (permissionKey != nil && !pendingSend || consequenceKey?.lasting == true)}
    /// The answer names something that is still theirs to do, so it is said even when the rest went well.
    var leftToThem:Bool {
        let said=answer.lowercased()
        return said.contains("$") || ["pay","card number","sign in","log in","password","you’ll need","you'll need","is left","not saved","already","nothing was changed"].contains{said.contains($0)}
    }
    var needsHelp:Bool {failed || ["blocked","retry","error","partial"].contains(outcome)}
    /// Nothing to read, answer or finish typing, so the pill can be a drop until you go to it. Quiet work counts.
    var atRest:Bool {
        Habit.on(Habit.drop) && !pillKey && !inline && !conversation && !paused && !failed && !backgroundNext && !hasContext
            && accessMessage.isEmpty && draft.isEmpty && (reply.isEmpty || !underway && (outcome.isEmpty || simplyDone)) && pinned.isEmpty && hint.isEmpty && added.isEmpty && lastLearned==nil
    }
    /// It worked and there is nothing to read: the drop shows a tick and stays a drop.
    var simplyDone:Bool {answer=="Done." && outcome=="verified"}
    /// An answer nobody has gone to yet: only its words, in a bubble that fits them. Pointing at it opens the whole pill.
    var glance:Bool {
        Habit.on(Habit.drop) && !atRest && !underway && !pillKey && !inline && !failed && !folded && !needsHelp && ["answer","reply","verified","reported"].contains(outcome)
            && accessMessage.isEmpty && draft.isEmpty && !reply.isEmpty && !Activity.chips(self)
    }
    /// Long enough to read it, then the pill is a drop again and keeps the answer.
    var readingTime:Double {min(60,max(8,5+Double(answer.count)/13))}
    /// “Opened Safari.” fits where you type, so it needs no box of its own.
    var brief:Bool {
        guard !underway,!needsHelp,outcome != "ask",!reply.isEmpty,!reply.contains("\n") else{return false}
        // While you type a follow-up, an answer stays readable above the field.
        if pillKey && ["","answer","reply"].contains(outcome) {return false}
        return (reply as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:15,weight:.medium)]).width<=Pill.width-152
    }
    /// What is happening right now, in the words of the step itself.
    var live:String {doing.isEmpty || doing=="Thinking" ? "Working…":doing}
    var pillTitle:String {
        if !accessMessage.isEmpty {return "Needs your OK"}
        if paused {return spent ? "Paused · "+blocked:"Paused"}
        if busy && backgroundTurn && mode=="Talk" && micWarning.isEmpty {return conversation && muted ? "Behind your windows · muted":"Behind your windows"}
        if conversation {
            if preparing {return micWarning.isEmpty ? "Connecting…":micWarning}
            if !micWarning.isEmpty {return micWarning}
            if mode=="Choose chat" {return "Click a message box"}
            if let field=liveField {return "Typing in "+field.name}
            if mode=="Dictating" {return "Writing what you say"}
            if mode=="Listen only" {return "Say “go” when ready"}
            if working {return queued ? "Waiting its turn":muted ? (live=="Working…" ? "Working":live)+" · muted":live}
            if muted {return "Muted"}
            if !replyText.isEmpty && outcome=="ask" {return "Your turn"}
            if !replyText.isEmpty && needsHelp {return "Something went wrong"}
            return "Listening"
        }
        if working {return queued ? "Waiting its turn":"Working…"}
        if failed || ["blocked","retry","error"].contains(outcome) {return "Something went wrong"}
        switch outcome {
        case "ask":return "Your turn"
        case "partial","reported":return "Have a look"
        case "stopped":return "Stopped"
        case "":return watchNotice ? "File changed":answer.isEmpty ? "Ready":"Last reply"
        default:return "Done"
        }
    }
    /// A second, quieter line. The row keeps its height with or without it.
    var pillNote:String {
        if !added.isEmpty {return added}
        if !accessMessage.isEmpty || paused || mode != "Talk" {return ""}
        if queued {return "Another Flick is using the screen"}
        if conversation {return working || muted ? "":caption=="Listening" ? "":caption}
        return working ? "":asked
    }
    /// Your words. A resumed task is sent with instructions around them that aren't yours.
    var asked:String {
        guard question.hasPrefix("Resume this interrupted task"),let goal=question.range(of:"Goal: ") else{return question}
        return String(question[goal.upperBound...].prefix{$0 != "\n"})
    }
    var pillMark:String {
        if !accessMessage.isEmpty {return "hand.raised.fill"}
        if paused {return "pause.fill"}
        if needsHelp {return "exclamationmark.circle.fill"}
        if outcome=="ask" {return "questionmark.circle.fill"}
        if outcome=="stopped" {return "stop.circle.fill"}
        if watchNotice && outcome.isEmpty {return "doc.badge.clock"}
        return "checkmark.circle.fill"
    }
    /// Words typed while Flick can't take them yet. They go in at the next safe point.
    func holdTyped(_ text:String){
        typedBacklog.append(text);draft="";note("Added · this is next")
    }
    func drainTyped(){
        guard !typedBacklog.isEmpty,draft.isEmpty,!hasContext,!quickRunning,!pending,ready,accessMessage.isEmpty,!busy || steerable else{return}
        let next=typedBacklog.joined(separator:"\n");typedBacklog=[]
        draft=next
        // Nothing is sent on its own after a stop, a pause or a failure.
        if !busy && (paused || failed || outcome=="stopped") {hint="Not sent yet · press Return";return}
        submit()
    }
    /// A command that simply worked needs no reading: the tick shows for a moment, then the pill is a drop again.
    func clearDone(){
        guard Habit.on(Habit.quiet),!conversation else{return}
        let was=resultStamp,plain=answer=="Done." && outcome=="verified"
        // An answer stays for a minute; after that it is still there when you go to the drop.
        guard plain || ["verified","answer","reply"].contains(outcome) else{return}
        DispatchQueue.main.asyncAfter(deadline:.now()+(plain && !(helper && parked) ? 1.8:helper && parked ? 60:readingTime)){[weak self] in
            guard let self,self.resultStamp==was,!self.underway,self.draft.isEmpty,!self.pillKey else{return}
            // Not while you are reading it.
            if !plain,controller.flock.near || controller.pill.logical.contains(NSEvent.mouseLocation) {self.clearDone();return}
            // Nobody has touched the Mac since: it waits until someone is back to read it.
            let idle=[CGEventType.keyDown,.leftMouseDown,.mouseMoved,.scrollWheel].map{CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:$0)}.min() ?? 0
            if !plain,!self.parked,idle>self.readingTime {self.clearDone();return}
            if self.helper,self.parked,controller.flock.several {
                // Its task is done and the answer is under Recent. If you are away it waits for you.
                let away=[CGEventType.keyDown,.leftMouseDown,.mouseMoved,.scrollWheel].allSatisfy{CGEventSource.secondsSinceLastEventType(.combinedSessionState,eventType:$0)>45}
                // An answer nobody has looked at yet stays where it is.
                if away || !plain && self.unread {self.clearDone()} else {controller.closeFlick(self)}
                return
            }
            if plain {self.answer=""}
            self.outcome="";self.unread=false
        }
    }
    private var resultStamp:Date {started}
    func note(_ text:String){
        added=text
        DispatchQueue.main.asyncAfter(deadline:.now()+2.4){[weak self] in if self?.added==text {self?.added=""}}
    }
    /// Shows a finished request again. It changes what is on screen, never what Flick remembers.
    func review(_ entry:Entry){
        guard !underway else{return}
        options=nil;question=entry.title;answer=entry.detail;outcome=entry.state=="error" ? "blocked":entry.state;failed=false;folded=false
    }
}

enum Pill {
    // Keep the resting surface close to the compact notch-style agents. The previous
    // 408-point card left a wide empty bar when a finished task had only its mark to show.
    static let width:CGFloat=344
    static let row:CGFloat=42
    static let margin:CGFloat=10
    static let radius:CGFloat=21
    static let gap:CGFloat=6
    static let window:CGFloat=width+margin*2
    /// Secondary words. The system's own secondary is too faint to read on dark glass.
    static let quiet=Color.primary.opacity(0.66)
}

/// Every control is the same 32-point target, lit where it can be pressed, and answers on press.
struct PillKey:ButtonStyle {
    var fill:Color?=nil
    var width:CGFloat=32
    func makeBody(configuration c:Configuration)->some View {Face(c:c,fill:fill,width:width)}
    struct Face:View {
        let c:Configuration,fill:Color?,width:CGFloat
        @Environment(\.accessibilityReduceMotion) private var reduce
        @Environment(\.isEnabled) private var enabled
        @State private var over=false
        var body:some View {
            c.label.font(.system(size:13,weight:.semibold)).frame(width:width,height:32)
                .background{
                    if let fill {Capsule().fill(fill).overlay(Capsule().fill(.white.opacity(over && enabled ? 0.1:0)))}
                    else {Capsule().fill(.primary.opacity(c.isPressed ? 0.2:over && enabled ? 0.12:0))}
                }
                .contentShape(Capsule())
                .scaleEffect(c.isPressed && !reduce ? 0.88:1).opacity(enabled ? 1:0.38)
                .animation(.easeOut(duration:0.12),value:over)
                .animation(reduce ? nil:.spring(duration:0.22,bounce:0.15),value:c.isPressed)
                .onHover{over=$0}
        }
    }
}

/// The parts of the pill that aren't controls. A click types, a drag moves the pill. Controls
/// sit above this and get their own events, so a hand that moves during a click still clicks.
struct PillHandle:NSViewRepresentable {
    var label=""
    var grip=false
    var tap:()->Void={}
    final class Handle:NSView {
        var tap:()->Void={},label="",grip=false
        private var start=NSPoint.zero,from=NSPoint.zero,moving=false
        override var mouseDownCanMoveWindow:Bool {false}
        override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
        override func resetCursorRects(){if grip {addCursorRect(bounds,cursor:.openHand)}}
        override func mouseDown(with event:NSEvent){
            start=NSEvent.mouseLocation;from=window?.frame.origin ?? .zero;moving=false
            (window as? ActivityPanel)?.hold()
        }
        override func mouseDragged(with event:NSEvent){
            let p=NSEvent.mouseLocation
            if !moving {
                guard hypot(p.x-start.x,p.y-start.y)>=(grip ? 2:6) else{return}
                moving=true;NSCursor.closedHand.push()
            }
            window?.setFrameOrigin(NSPoint(x:from.x+p.x-start.x,y:from.y+p.y-start.y))
        }
        override func mouseUp(with event:NSEvent){
            if moving {moving=false;NSCursor.pop();controller.placeActivity(save:true)}
            else if grip && event.clickCount==2 {controller.placeActivity(reset:true)}
            else {tap()}
        }
        override func isAccessibilityElement()->Bool {!label.isEmpty}
        override func accessibilityRole()->NSAccessibility.Role? {.button}
        override func accessibilityLabel()->String? {label}
        override func accessibilityPerformPress()->Bool {tap();return true}
    }
    func makeNSView(context:Context)->Handle {
        let view=Handle();view.grip=grip
        if grip {view.toolTip="Drag to move · Double-click to put it back"}
        return view
    }
    func updateNSView(_ view:Handle,context:Context){view.tap=tap;view.label=label}
}

/// Three soft beats while Flick works. Core Animation runs it, so it costs nothing and never
/// restarts when the task moves on.
struct Working:NSViewRepresentable {
    var tint:Color
    var still=false
    final class Beats:NSView {
        let dots=(0..<3).map{_ in CALayer()}
        var tint=NSColor.systemMint {didSet{paint()}}
        var still=false {didSet{if still != oldValue {beat()}}}
        override init(frame:NSRect){
            super.init(frame:frame);wantsLayer=true
            for dot in dots {dot.cornerRadius=2.5;layer?.addSublayer(dot)}
        }
        required init?(coder:NSCoder){nil}
        override func layout(){
            super.layout();CATransaction.begin();CATransaction.setDisableActions(true)
            for (i,dot) in dots.enumerated() {dot.frame=CGRect(x:bounds.midX-2.5+CGFloat(i-1)*7,y:bounds.midY-2.5,width:5,height:5)}
            CATransaction.commit()
        }
        override func viewDidMoveToWindow(){super.viewDidMoveToWindow();beat()}
        override func hitTest(_ point:NSPoint)->NSView? {nil}
        func paint(){for dot in dots {dot.backgroundColor=tint.cgColor}}
        func beat(){
            paint()
            for (i,dot) in dots.enumerated() {
                dot.removeAllAnimations();dot.opacity=still ? 0.85:1
                guard !still else{continue}
                let fade=CAKeyframeAnimation(keyPath:"opacity");fade.values=[0.3,1,0.3,0.3];fade.keyTimes=[0,0.28,0.62,1]
                let lift=CAKeyframeAnimation(keyPath:"transform.translation.y");lift.values=[0,2.5,0,0];lift.keyTimes=fade.keyTimes
                let group=CAAnimationGroup();group.animations=[fade,lift];group.duration=1.35;group.repeatCount = .infinity
                for a in [fade,lift] {a.timingFunctions=(0..<3).map{_ in CAMediaTimingFunction(name:.easeInEaseOut)}}
                group.beginTime=CACurrentMediaTime()-1.35+Double(i)*0.17;group.isRemovedOnCompletion=false
                dot.add(group,forKey:"beat")
            }
        }
    }
    func makeNSView(context:Context)->Beats {Beats()}
    func updateNSView(_ view:Beats,context:Context){
        let next=NSColor(tint);if view.tint != next {view.tint=next}
        view.still=still
    }
}

struct Activity:View {
    @ObservedObject var a:Agent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduce
    @FocusState private var writing:Bool
    @State private var over=false
    @State private var dropping=false
    @State private var linesHeight:CGFloat=0
    private var signal:Color {a.signal(scheme)}
    var showsHeader:Bool {Self.header(a)}
    var showsReply:Bool {Self.reply(a)}
    static func header(_ a:Agent)->Bool {a.underway || (!a.reply.isEmpty && !a.brief)}
    static func reply(_ a:Agent)->Bool {a.accessMessage.isEmpty && !a.reply.isEmpty && !a.brief && !a.folded}
    static func chips(_ a:Agent)->Bool {a.hasContext || !a.pinned.isEmpty || a.backgroundNext || !a.hint.isEmpty || a.lastLearned != nil}
    /// The confirmation gives way to the field as soon as you go to use it.
    private var confirming:Bool {a.brief && a.draft.isEmpty && !(writing && a.pillKey)}
    private var replyLimit:CGFloat {min(420,max(160,((controller.pill.screen ?? NSScreen.main)?.visibleFrame.height ?? 900)*0.4))}
    private var chips:Bool {Self.chips(a)}
    /// Only these change the pill's shape. Progress isn't one of them.
    static func shape(_ a:Agent)->[Bool] {[header(a),reply(a),a.options != nil,!a.accessMessage.isEmpty,a.typing,chips(a),a.showSteps && a.working,a.mode=="Listen only"]}

    var body:some View {
        VStack(alignment:.leading,spacing:0){
            if showsHeader {header.transition(.identity)} // the words and the field never fade in: see FlickCell
            if !a.accessMessage.isEmpty {approval.transition(.opacity)}
            else if a.mode=="Listen only" && a.conversation {collecting.transition(.opacity)}
            else if showsReply {
                answer.transition(.opacity)
                if let options=a.options,a.replyText != Agent.hiddenReply || !a.conversation {OptionCards(a:a,options:options).transition(.opacity)}
            }
            if a.showSteps && a.working {steps.transition(.opacity)}
            if a.typing {
                if showsHeader {Divider().opacity(0.6).padding(.horizontal,14)}
                if chips {extras.transition(.opacity)}
                field.transition(.identity)
            }
        }
        .frame(width:Pill.width,alignment:.topLeading)
        .fixedSize(horizontal:false,vertical:true)
        .foregroundStyle(.primary)
        .overlay{
            RoundedRectangle(cornerRadius:Pill.radius,style:.continuous).strokeBorder(signal,lineWidth:1.5).opacity(dropping ? 1:0).allowsHitTesting(false)
        }
        .overlay(alignment:.top){
            Capsule().fill(.primary.opacity(over ? 0.34:0.14)).frame(width:28,height:3).padding(.top,3).allowsHitTesting(false)
                .frame(width:120,height:8,alignment:.top).background(PillHandle(grip:true))
        }
        .onGeometryChange(for:CGFloat.self){$0.size.height} action:{controller.sizeActivity($0)}
        .onHover{inside in
            withAnimation(.easeOut(duration:0.16)){over=inside}
        }
        .dropDestination(for:URL.self){urls,_ in
            guard let url=urls.first(where:{$0.isFileURL}),!a.pending else{return false}
            a.attach(url);if a.underway {a.inline=true};return true
        } isTargeted:{on in withAnimation(.easeOut(duration:0.12)){dropping=on}}
        .animation(reduce ? nil:.spring(duration:0.28,bounce:0.06),value:Self.shape(a))
        .onChange(of:a.ticket){_,_ in writing=false;DispatchQueue.main.async{writing=true}}
        .onChange(of:a.draft.isEmpty){_,empty in
            // Warm the model and tools while the request is still being written.
            if !empty && !a.working && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
        }
    }

    // MARK: What Flick is doing

    private var header:some View {
        HStack(spacing:10){
            Color.clear.frame(width:24,height:24) // the mark, which the capsule draws
            VStack(alignment:.leading,spacing:1){
                Text(a.pillTitle).foregroundStyle(scheme == .dark ? Color.white : Color.black).font(.system(size:14,weight:.semibold)).lineLimit(1)
                    .contentTransition(.opacity).animation(.easeOut(duration:0.15),value:a.pillTitle)
                if !a.pillNote.isEmpty {
                    Text(a.pillNote).font(.system(size:12)).foregroundStyle(Pill.quiet).lineLimit(1)
                        .truncationMode(a.conversation ? .head:.tail)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
            if a.conversation {
                Text(a.callStarted,style:.timer).monospacedDigit().font(.system(size:12,weight:.medium)).foregroundStyle(Pill.quiet).fixedSize()
            }
        }
        .allowsHitTesting(false)
        .padding(.leading,14).padding(.trailing,controlsWidth+(a.conversation ? 18:12))
        .frame(height:Pill.row)
        .background(PillHandle(label:a.accessMessage.isEmpty ? "Type to Flick":""){if a.accessMessage.isEmpty {controller.beginInline()}})
        .overlay(alignment:.trailing){controls.padding(.trailing,a.conversation ? 8+CallKeys.width+4:8)}
    }
    /// The label is told how much room the controls take, so it never moves them.
    private var controlsWidth:CGFloat {
        var parts=[CGFloat]()
        if a.underway && a.accessMessage.isEmpty {parts.append(32)}
        if !a.reply.isEmpty && !a.brief && a.accessMessage.isEmpty {parts.append(32)}
        if undoes {parts.append(62)}
        if offers {parts.append(104)}
        if a.paused {parts+=[32,32]}
        if a.busy {parts+=[32,32,32]} else if a.quickRunning {parts.append(32)}
        if a.conversation {parts+=[32,40]}
        return parts.reduce(0,+)+CGFloat(max(0,parts.count-1))*4
    }
    private var undoes:Bool {!a.undoable.isEmpty && !a.working && !a.paused && a.accessMessage.isEmpty}
    private var offers:Bool {!a.offer.isEmpty && a.paused && !a.working}
    private var undo:some View {
        Button("Undo"){a.takeBack()}.buttonStyle(PillKey(fill:.primary.opacity(0.12),width:62)).help("Undo: "+a.undoable).accessibilityLabel("Undo. "+a.undoable)
    }
    private var controls:some View {
        HStack(spacing:4){
            if a.underway && a.accessMessage.isEmpty {
                Button {controller.beginInline()} label:{Image(systemName:a.inline ? "keyboard.fill":"keyboard")}
                    .buttonStyle(PillKey()).help("Type to Flick").accessibilityLabel("Type to Flick")
            }
            if !a.reply.isEmpty && !a.brief && a.accessMessage.isEmpty {
                Button {a.folded.toggle()} label:{Image(systemName:"chevron.up").rotationEffect(.degrees(a.folded ? 180:0)).animation(reduce ? nil:.spring(duration:0.28,bounce:0.15),value:a.folded)}
                    .buttonStyle(PillKey()).help(a.folded ? "Show reply":"Hide reply").accessibilityLabel(a.folded ? "Show reply":"Hide reply")
            }
            if undoes {undo}
            if offers {Button("Use "+a.offer){a.useOffer()}.buttonStyle(PillKey(fill:.primary.opacity(0.12),width:104)).help("Carry on with "+a.offer).accessibilityLabel("Carry on with "+a.offer)}
            if a.paused {
                Button {controller.resume()} label:{Image(systemName:"play.fill")}.buttonStyle(PillKey()).help("Carry on").accessibilityLabel("Carry on with the task")
                Button {a.clearCheckpoint();if a.answer==Agent.pausedNote {a.answer="";a.outcome=""}} label:{Image(systemName:"stop.fill")}.buttonStyle(PillKey()).help("Forget this task").accessibilityLabel("Forget this task")
            }
            if a.busy {
                Button {a.moveBehind()} label:{Image(systemName:a.backgroundTurn ? "rectangle.on.rectangle.fill":"rectangle.on.rectangle")}
                    .buttonStyle(PillKey()).disabled(a.backgroundTurn)
                    .help(a.backgroundTurn ? "Working behind your windows":"Move it behind my windows")
                    .accessibilityLabel(a.backgroundTurn ? "Working behind your windows":"Move it behind my windows")
                Button {a.pauseWork()} label:{Image(systemName:"pause.fill")}.buttonStyle(PillKey()).help("Pause").accessibilityLabel("Pause task")
            }
            if a.working {
                Button {controller.stop()} label:{Image(systemName:"stop.fill")}.buttonStyle(PillKey()).help(a.conversation ? "Stop the task and stay on the call":"Stop").accessibilityLabel("Stop task")
            }
        }
    }
    // MARK: What needs reading

    private var approval:some View {
        VStack(alignment:.leading,spacing:12){
            Text(a.accessMessage).font(.system(size:15,weight:.medium)).lineSpacing(2).lineLimit(6).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
            if !a.accessLines.isEmpty {
                ScrollView {
                    VStack(alignment:.leading,spacing:5){
                        ForEach(Array(a.accessLines.enumerated()),id:\.offset){Text($0.element).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)}
                    }.font(.system(size:13)).foregroundStyle(Pill.quiet).textSelection(.enabled)
                    .onGeometryChange(for:CGFloat.self){$0.size.height} action:{linesHeight=$0}
                }.scrollBounceBehavior(.basedOnSize).scrollIndicators(linesHeight>240 ? .visible:.automatic).frame(height:min(240,max(linesHeight,18)))
            }
            HStack(spacing:8){
                Spacer()
                Button {a.answerAccess(false)} label:{Text("Don’t allow").padding(.horizontal,16)}.buttonStyle(Choice())
                if a.taskKey != nil {
                    Button {a.answerAccess(true,all:true)} label:{Text("Allow all").padding(.horizontal,16)}.buttonStyle(Choice()).help("Don’t ask again for this until the task is done")
                }
                Button {a.answerAccess(true)} label:{Text(a.lasting ? "Always allow":"Allow").padding(.horizontal,16)}.buttonStyle(Choice(main:true))
            }
        }.padding(.horizontal,16).padding(.top,2).padding(.bottom,14)
    }
    private var answer:some View {
        Group {
            if a.conversation && a.replyText==Agent.hiddenReply {
                HStack {
                    Text("This reply has private details.").foregroundStyle(Pill.quiet)
                    Spacer()
                    Button("Show"){a.replyText=a.hiddenText}.buttonStyle(Choice())
                }.font(.system(size:14)).padding(.horizontal,16).padding(.bottom,12)
            } else {
                // Fit this reply in one layout pass. Reusing a long reply's height
                // for a short one can animate the glass mask down past zero.
                let message=Text(a.conversation ? AttributedString(a.replyText):a.formatted)
                    .font(.system(size:a.conversation ? 17:15)).lineSpacing(3.5).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading).fixedSize(horizontal:false,vertical:true)
                    .padding(.horizontal,16).padding(.top,2).padding(.bottom,13)
                ViewThatFits(in:.vertical) {
                    message
                    ScrollView {message}
                        .frame(height:replyLimit)
                        .mask {
                            VStack(spacing:0) {
                                Rectangle()
                                LinearGradient(colors:[.black,.black.opacity(0.15)],startPoint:.top,endPoint:.bottom).frame(height:16)
                            }
                        }
                }.frame(maxHeight:replyLimit)
            }
        }
    }
    private var collecting:some View {
        HStack(alignment:.top,spacing:10){
            Text(a.held.isEmpty ? "I’m listening. Nothing is sent until you say “go”.":String(a.held.suffix(160)))
                .font(.system(size:14)).foregroundStyle(a.held.isEmpty ? Pill.quiet:Color.primary).lineLimit(3).fixedSize(horizontal:false,vertical:true)
                .frame(maxWidth:.infinity,alignment:.leading)
            Button("Go"){a.handleVoice("go")}.buttonStyle(Choice(main:true)).disabled(a.held.isEmpty)
        }.padding(.horizontal,16).padding(.bottom,12)
    }
    /// Off until you ask for it in the pill's menu. It keeps its height as steps come and go.
    private var steps:some View {
        VStack(alignment:.leading,spacing:4){
            ForEach(Array(a.trail.suffix(4).enumerated()),id:\.offset){Text($0.element).lineLimit(1)}
            Spacer(minLength:0)
        }.font(.system(size:12)).foregroundStyle(Pill.quiet).frame(maxWidth:.infinity,alignment:.leading).frame(height:76)
        .padding(.horizontal,16).padding(.bottom,8)
    }

    // MARK: Where you type

    private var extras:some View {
        VStack(alignment:.leading,spacing:6){
            if a.hasContext || !a.pinned.isEmpty || a.backgroundNext {
                HStack(spacing:6){
                    if a.hasContext {
                        Chip(symbol:a.imageURL==nil ? "doc.text":"photo",image:a.imageURL,text:a.attachmentName,remove:"Remove attachment"){a.detach()}.disabled(a.pending)
                    }
                    if !a.pinned.isEmpty {Chip(symbol:"pin.fill",text:String(a.pinned.prefix(40)),remove:"Remove this text"){a.pinned="";a.hint=""}}
                    if a.backgroundNext {Chip(symbol:"rectangle.on.rectangle",text:"Behind my windows",remove:"Work in front"){a.backgroundNext=false}}
                    Spacer(minLength:0)
                }
            }
            if let id=a.lastLearned,a.hint.isEmpty {
                line(a.memoryNotice.isEmpty ? "Got it. I’ll remember that.":a.memoryNotice,action:"Undo"){a.book.facts.removeAll{$0.id==id};a.lastLearned=nil;a.saveBook()} close:{a.lastLearned=nil}
            } else if !a.hint.isEmpty {line(a.hint){a.hint=""}}
        }.padding(.horizontal,12).padding(.top,10).frame(maxWidth:.infinity,alignment:.leading)
    }
    private func line(_ text:String,action:String="",_ act:@escaping()->Void={},close:@escaping()->Void)->some View {
        HStack(spacing:8){
            Text(text).font(.system(size:12,weight:.medium)).foregroundStyle(Pill.quiet).lineLimit(2).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            if !action.isEmpty {Button(action,action:act).buttonStyle(.plain).font(.system(size:12,weight:.semibold)).foregroundStyle(signal)}
            Button(action:close){Image(systemName:"xmark").font(.system(size:9,weight:.bold)).frame(width:22,height:22).contentShape(Rectangle())}
                .buttonStyle(.plain).foregroundStyle(Pill.quiet).accessibilityLabel("Close this message")
        }.padding(.leading,6)
    }
    private var prompt:String {
        if a.backgroundNext {return "Say which app, and what to do…"}
        if a.working {return "Add to this task…"}
        if a.conversation {return "Type a message…"}
        return a.reply.isEmpty ? "Ask Flick…":"Ask something else…"
    }
    private var sendable:Bool {a.hasContext || !a.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty}
    private var field:some View {
        HStack(alignment:.bottom,spacing:4){
            Button {PillMenu.attach(a)} label:{
                ZStack {
                    Image(systemName:"paperclip").font(.system(size:15,weight:.semibold)).opacity(confirming ? 0:1)
                    Image(systemName:a.pillMark).font(.system(size:16,weight:.semibold)).foregroundStyle(a.outcome=="stopped" ? Color.secondary:signal).opacity(confirming ? 1:0)
                }
            }.buttonStyle(PillKey()).disabled(a.pending).help("Add a file, a picture of the screen or selected text").accessibilityLabel("Add to request")
            ZStack(alignment:.leading){
                TextField("",text:$a.draft,prompt:Text(confirming ? "":"\u{2009}"+prompt),axis:.vertical) // a sliver of room, so the caret isn’t on the first letter
                    .textFieldStyle(.plain).font(.system(size:15)).lineLimit(1...8).focused($writing)
                    .accessibilityLabel(prompt)
                if confirming {
                    Text(a.reply).font(.system(size:15,weight:.medium)).lineLimit(1).allowsHitTesting(false)
                }
            }.padding(.vertical,7).padding(.horizontal,4).frame(maxWidth:.infinity,minHeight:32)
            if confirming && undoes {undo}
            if sendable || a.underway {
                Button {controller.sendInline()} label:{Image(systemName:"arrow.up").foregroundStyle(.white)}
                    .buttonStyle(PillKey(fill:.accentColor)).disabled(!sendable || a.pending).help("Send").accessibilityLabel("Send")
            } else {
                Button {controller.talk()} label:{Image(systemName:"mic.fill")}.buttonStyle(PillKey()).disabled(!a.ready)
                    .help("Talk hands-free · ⌘.").accessibilityLabel("Talk hands-free")
            }
            Button {controller.dismiss()} label:{Image(systemName:"xmark")}.buttonStyle(PillKey())
                .help(a.underway ? "Close typing · your words are kept":controller.flock.several ? "Close this Flick":"Close · your words are kept").accessibilityLabel(a.underway ? "Close typing":"Close Flick")
        }.padding(.horizontal,8).padding(.vertical,(Pill.row-32)/2).frame(minHeight:Pill.row)
        .background(PillHandle(){controller.beginInline()})
    }
}

/// Allow, Deny, Go. Text that answers a question.
struct Choice:ButtonStyle {
    var main=false
    func makeBody(configuration c:Configuration)->some View {Face(c:c,main:main)}
    struct Face:View {
        let c:Configuration,main:Bool
        @Environment(\.accessibilityReduceMotion) private var reduce
        @Environment(\.isEnabled) private var enabled
        @State private var over=false
        var body:some View {
            c.label.font(.system(size:14,weight:.semibold)).padding(.horizontal,main ? 0:0).frame(minWidth:64,minHeight:32)
                .foregroundStyle(main ? Color.white:Color.primary)
                .background(main ? Color.accentColor:Color.primary.opacity(over ? 0.17:0.11),in:Capsule())
                .brightness(main && over ? 0.06:0).contentShape(Capsule())
                .scaleEffect(c.isPressed && !reduce ? 0.95:1).opacity(enabled ? 1:0.4)
                .animation(.easeOut(duration:0.12),value:over).animation(reduce ? nil:.spring(duration:0.22,bounce:0.15),value:c.isPressed)
                .onHover{over=$0}
        }
    }
}

struct Chip:View {
    var symbol:String,image:URL?=nil,text:String,remove:String
    var act:()->Void
    @State private var thumb:NSImage?
    var body:some View {
        HStack(spacing:6){
            if let thumb {Image(nsImage:thumb).resizable().scaledToFill().frame(width:22,height:22).clipShape(RoundedRectangle(cornerRadius:5,style:.continuous))}
            else {Image(systemName:symbol).font(.system(size:11,weight:.semibold)).foregroundStyle(Pill.quiet)}
            Text(text).font(.system(size:12,weight:.medium)).lineLimit(1).truncationMode(.middle)
            Button(action:act){Image(systemName:"xmark").font(.system(size:9,weight:.bold)).frame(width:22,height:24).contentShape(Rectangle())}
                .buttonStyle(.plain).foregroundStyle(Pill.quiet).help(remove).accessibilityLabel(remove)
        }.padding(.leading,thumb==nil ? 10:4).padding(.trailing,3).frame(height:30).background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:9,style:.continuous))
        .task(id:image){thumb=image.flatMap{NSImage(contentsOf:$0)}}
    }
}

// MARK: Menus

final class MenuAct:NSObject {
    let run:()->Void
    init(_ run:@escaping()->Void){self.run=run}
    @objc func go(){run()}
}
extension NSMenu {
    @discardableResult func add(_ title:String,_ symbol:String="",key:String="",on:Bool=false,enabled:Bool=true,_ run:@escaping()->Void)->NSMenuItem {
        let act=MenuAct(run),item=NSMenuItem(title:title,action:#selector(MenuAct.go),keyEquivalent:key)
        item.target=act;item.representedObject=act;item.state=on ? .on:.off;item.isEnabled=enabled
        if !symbol.isEmpty {item.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)}
        addItem(item);return item
    }
    func sub(_ title:String,_ symbol:String,_ fill:(NSMenu)->Void){
        let item=NSMenuItem(title:title,action:nil,keyEquivalent:""),menu=NSMenu()
        menu.autoenablesItems=false;fill(menu)
        item.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil);item.submenu=menu;addItem(item)
    }
}
enum PillMenu {
    static func attaching(_ a:Agent)->NSMenu {
        let menu=NSMenu();menu.autoenablesItems=false
        menu.add("Add a file…","paperclip"){a.chooseFile()}
        menu.add("Add a picture of the screen…","camera.viewfinder",enabled:!a.wordsOnly){a.captureScreen()}
        menu.add("Add selected text","text.cursor"){a.useSelection()}
        menu.add("Add what I copied","doc.on.clipboard"){a.clipboard()}
        let front=a.visibleFront?.localizedName ?? ""
        menu.add(front.isEmpty ? "Add the app I’m in":"Add "+front,"macwindow",enabled:!front.isEmpty){
            a.draft+=(a.draft.isEmpty ? "":" ")+"[App: "+front+"]"
        }
        if !a.working {
            menu.addItem(.separator())
            menu.add("Work behind my windows","rectangle.on.rectangle",on:a.backgroundNext){a.backgroundNext.toggle()}
        }
        return menu
    }
    /// Everything used less often, one right-click away.
    static func more(_ a:Agent)->NSMenu {
        let menu=NSMenu();menu.autoenablesItems=false
        if !a.reply.isEmpty {menu.add("Copy reply","doc.on.doc"){
            NSPasteboard.general.clearContents();NSPasteboard.general.setString(a.conversation && a.replyText != Agent.hiddenReply ? a.replyText:a.answer,forType:.string)
        }}
        if a.working {menu.add("Show steps","list.bullet",on:a.showSteps){a.showSteps.toggle()}}
        menu.add("New chat","square.and.pencil",key:"n",enabled:!a.busy){controller.newChat()}
        let flock=controller.flock
        menu.add("New Flick","plus.circle",key:"t",enabled:!flock.full){controller.addFlick()}
        if flock.several {
            menu.sub("Flicks","rectangle.3.group"){list in
                for (i,f) in flock.all.enumerated() {list.add(f===a ? "Flick \(i+1) · open":f.parkedTitle,key:String(i+1),on:f===a){controller.turn(to:f)}}
                list.addItem(.separator());list.add("Close this Flick"){controller.closeFlick(a)}
            }
        }
        let past=a.privateMode ? []:Array(a.book.entries.prefix(10))
        if !past.isEmpty {
            menu.sub("Recent","clock"){list in
                for entry in past {list.add(String(entry.title.prefix(48)),enabled:!a.underway){a.review(entry);controller.presentActivity()}}
                list.addItem(.separator());list.add("Show all…"){controller.openSettings(.activity)}
            }
        }
        menu.addItem(.separator())
        if !a.draft.isEmpty {menu.add("Save this for later","tray.and.arrow.down",enabled:!a.hasContext && !a.pending){a.queue.append(a.draft);a.draft=""}}
        if !a.queue.isEmpty {menu.add("Use saved text (\(a.queue.count))","tray.and.arrow.up",enabled:!a.busy && a.draft.isEmpty){a.nextDraft()}}
        menu.add(a.pinned.isEmpty ? "Keep using selected text":"Stop using that text","pin"){if a.pinned.isEmpty {a.pinSelection()} else {a.pinned="";a.hint=""};if a.underway {a.inline=true}}
        if let url=a.watchURL {menu.add("Stop watching "+url.lastPathComponent,"eye.slash"){a.watchURL=nil}}
        else {menu.add("Tell me when a file changes…","eye"){a.watch()}}
        menu.sub("Call options","phone"){list in
            for room in Room.allCases {list.add(room.title,on:a.room==room){a.room=room}}
            list.addItem(.separator())
            list.add("Only answer to “Flick”",on:a.onlyNamed){a.onlyNamed.toggle()}
            list.add("Ignore videos on this Mac (beta)",on:a.videoMode){a.videoMode.toggle()}
            list.add("Say “unmute” to start again",on:a.voiceUnmute){a.voiceUnmute.toggle()}
        }
        menu.addItem(.separator())
        menu.add("Put Flick back in its place","arrow.up.to.line"){controller.placeActivity(reset:true)}
        menu.add("Settings…","gearshape",key:","){controller.openSettings()}
        menu.add(a.conversation ? "Hide · call continues":a.working ? "Hide · task continues":"Hide Flick","xmark"){controller.hide()}
        return menu
    }
    static func attach(_ a:Agent){attaching(a).popUp(positioning:nil,at:NSEvent.mouseLocation,in:nil)}
}

// MARK: Showing, typing and closing

extension Controller {
    func sizeActivity(_ height:CGFloat){pill.fit(height)}
    /// Opens the typing row, ready for the keyboard, wherever the pill already is.
    func beginInline(){
        if NotchLink.shared.attached {show();return}
        guard a.accessMessage.isEmpty || a.inline else{presentActivity();return}
        if a.underway {a.inline=true}
        presentActivity();pill.takesKeys=true;pill.makeKeyAndOrderFront(nil);a.ticket+=1
        // SwiftUI can miss a focus change while the panel is still becoming key.
        for delay in [0.05,0.2] {
            DispatchQueue.main.asyncAfter(deadline:.now()+delay){
                if self.pill.isKeyWindow,self.a.typing,!(self.pill.firstResponder is NSText) {self.a.ticket+=1}
            }
        }
    }
    func closeInline(){
        a.backgroundNext=false;a.inline=false;pill.giveBackKeys()
    }
    /// The ×. With several Flicks it takes this one out of the row, and one you used before comes back.
    func dismiss(){
        Markup.shared.clear(for:a)
        if flock.several && !a.underway && a.accessMessage.isEmpty {closeFlick(a)} else {close()}
    }
    /// Escape. Over a call or a task it closes the typing row and nothing else.
    func close(){
        if a.underway && a.inline {closeInline()} else {hide()}
    }
    func sendInline(){
        let text=a.draft.trimmingCharacters(in:.whitespacesAndNewlines)
        if a.busy && !a.pending && !a.hasContext && Quick.moveBehind(text) {
            a.draft="";a.moveBehind();closeInline();return
        }
        if a.working && (a.quickRunning || !a.steerable || a.pending) {
            let intent=Intent.read(a.normalized(text))
            if intent == .stop {a.draft="";stop();closeInline();return}
            if intent == .pause && a.busy {a.draft="";a.pauseWork();closeInline();return}
            guard !a.hasContext else{a.hint="Flick will be ready for this in a moment. Send it again then.";return}
            if !text.isEmpty {a.holdTyped(text);stayOrClose()}
            return
        }
        guard a.canSubmit else{return}
        a.folded=false
        a.hint="" // it was about the words being written
        let adds=a.busy
        a.submit()
        if adds {stayOrClose()} else if a.draft.isEmpty {closeInline();a.handsOff=Self.touches()}
    }
    /// After an addition the box stays for the next one. The first request gives the keyboard back to the app it is about.
    private func stayOrClose(){
        if !Habit.on(Habit.keys),!a.pending,a.draft.isEmpty {closeInline()}
    }
    func resume(){
        guard a.paused else{return}
        a.resumeWork();a.inline = !a.draft.isEmpty;pill.giveBackKeys()
    }
    func placeActivity(save:Bool=false,reset:Bool=false){
        guard let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main else{return}
        let area=screen.visibleFrame
        let key="pillPosition."+String((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
        if reset {defaults.removeObject(forKey:key)}
        // Your place is where the open pill goes. Others line up from there.
        var frame=pill.slot,lean=0
        if save {
            // A drop that was dragged stays under your hand, and from now on keeps to the corner you left it in.
            let small=ActivityPanel.dropUntil == .distantFuture,at=pill.dropMiddle.x
            lean=Flock.lean(small ? at:frame.midX,in:area)
            if small {frame.origin.x+=at-pill.dropMiddle(leaning:lean).x}
        } else {
            let d=defaults.array(forKey:key) as? [Double] ?? []
            frame.origin=NSPoint(x:round(area.midX-frame.width/2)+(d.count>1 ? d[0]:0),
                                 y:area.maxY-frame.height+(d.count>1 ? d[1]:0))
            lean=d.count>2 ? Int(d[2]):Flock.lean(frame.midX,in:area)
        }
        let next=pill.resting(pill.row(frame),in:area,snap:save),place=NSRect(x:next.maxX-Pill.window,y:next.minY,width:Pill.window,height:next.height)
        pill.anchor=NSPoint(x:place.minX,y:place.maxY)
        if flock.lean != lean {flock.lean=lean}
        pill.settle(pill.actual(next),animate:(save || reset) && pill.isVisible)
        pill.placePlus()
        if save {defaults.set([place.midX-area.midX,place.maxY-area.maxY,Double(lean)],forKey:key)}
    }
    /// Puts the pill on screen without taking the keyboard from the app you're in.
    func presentActivity(){
        guard !a.pillVisible,!NotchLink.shared.attached,!Handoff.waiting else{return}
        if !pill.isVisible {
            placeActivity()
            pill.orderFrontRegardless()
        }
        defaults.set(true,forKey:"pillOpen")
        // Let the first frame draw hidden, so it arrives instead of appearing.
        DispatchQueue.main.async {self.syncEscape()}
        a.pillVisible=true
    }
    func show(){
        if NotchLink.shared.attached {prepareComposer();NotchLink.shared.show();return}
        Handoff.cancel()
        a.watchNotice=false
        beginInline()
        if !a.working && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
    }
    /// Only you get here: the ×, Escape, the shortcut, the menu, or “hide Flick”.
    func hide(){
        a.unread=false;a.watchNotice=false;a.inline=false;a.backgroundNext=false;hovering=false;lastPhase=""
        defaults.set(false,forKey:"pillOpen")
        a.pillVisible=false;pill.giveBackKeys();syncEscape()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
            if !self.a.pillVisible {self.pill.orderOut(nil)}
        }
    }
    /// Notices a call or task beginning. Progress inside one never brings a hidden pill back.
    func track(){
        for f in flock.all {
            let active=f.working || f.conversation
            if f.busy && !f.wasBusy {f.started=Date()}
            if active && !f.wasActive {presentActivity()}
            f.wasBusy=f.busy;f.wasActive=active
        }
    }
}
