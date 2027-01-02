import SwiftUI
import AppKit
import ServiceManagement

// The small box. It holds preferences and what Flick remembers, never a request.

enum SettingsTab:String,CaseIterable,Identifiable {
    case general="General",model="AI",voice="Voice",control="Working",memory="Memory",activity="Activity",privacy="Privacy",about="About"
    var id:String {rawValue}
    var symbol:String {
        switch self {
        case .general:"gearshape";case .model:"brain.head.profile";case .voice:"waveform";case .control:"cursorarrow.click.2"
        case .memory:"bookmark";case .activity:"clock";case .privacy:"hand.raised";case .about:"info.circle"
        }
    }
    /// The numbers Nook has always sent for these pages.
    static func nook(_ tab:Int)->SettingsTab {tab==1 || tab==2 ? .activity:tab==3 ? .control:tab==4 ? .voice:.memory}
}

final class SettingsPanel:NSPanel {
    static let size=NSSize(width:640,height:560),margin:CGFloat=28
    init(){
        super.init(contentRect:NSRect(x:0,y:0,width:Self.size.width+Self.margin*2,height:Self.size.height+Self.margin*2),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:true)
        title="Flick Settings";isOpaque=false;backgroundColor = .clear;hasShadow=false;level = .floating
        hidesOnDeactivate=false;isReleasedWhenClosed=false;isMovableByWindowBackground=true
        collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
    }
    override var canBecomeKey:Bool {true}
    override func becomeKey(){super.becomeKey();controller.inSettings=true;controller.syncEscape()}
    override func resignKey(){super.resignKey();controller.inSettings=false;controller.syncEscape()}
    override func close(){super.close();contentView=nil}
    override func constrainFrameRect(_ rect:NSRect,to screen:NSScreen?)->NSRect {rect}
}

struct SettingsView:View {
    @ObservedObject var a:Agent
    @Environment(\.accessibilityReduceMotion) private var reduce
    @Namespace private var places
    @State private var notes=""
    var body:some View {
        HStack(spacing:0){
            VStack(alignment:.leading,spacing:2){
                HStack(spacing:8){
                    Image(systemName:"cursorarrow.rays").font(.system(size:15,weight:.semibold)).foregroundStyle(.tint)
                    Text("Settings").font(.system(size:15,weight:.semibold))
                }.padding(.leading,10).padding(.bottom,14).padding(.top,2)
                ForEach(SettingsTab.allCases){tab in
                    let on=a.settingsTab==tab
                    Button {withAnimation(reduce ? nil:.spring(duration:0.28,bounce:0.1)){a.settingsTab=tab}} label:{
                        HStack(spacing:9){
                            Image(systemName:tab.symbol).font(.system(size:13,weight:.medium)).frame(width:18).foregroundStyle(on ? AnyShapeStyle(.tint):AnyShapeStyle(.secondary))
                            Text(tab.rawValue).font(.system(size:13,weight:.medium)).lineLimit(1)
                            Spacer(minLength:0)
                        }.padding(.horizontal,10).frame(height:32)
                        .background{if on {RoundedRectangle(cornerRadius:9,style:.continuous).fill(.primary.opacity(0.13)).matchedGeometryEffect(id:"place",in:places)}}
                        .contentShape(Rectangle())
                    }.buttonStyle(Tap(lit:!on)).accessibilityAddTraits(on ? .isSelected:[])
                }
                Spacer()
            }.padding(12).padding(.top,4).frame(width:168).background(.primary.opacity(0.035))
            Divider().opacity(0.6)
            VStack(alignment:.leading,spacing:14){
                HStack {
                    Text(a.settingsTab.rawValue).font(.system(size:19,weight:.semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {controller.settings.close()} label:{Image(systemName:"xmark")}.buttonStyle(PillKey()).help("Close").accessibilityLabel("Close settings")
                }
                page.id(a.settingsTab).transition(.asymmetric(insertion:.opacity,removal:.identity)).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            }.padding(.leading,22).padding(.trailing,18).padding(.top,14).padding(.bottom,16)
        }
        .frame(width:SettingsPanel.size.width,height:SettingsPanel.size.height)
        .flickSurface(24)
        .shadow(color:.black.opacity(0.18),radius:12,y:5)
        .padding(SettingsPanel.margin)
        .onAppear{notes=a.notes;a.offered=Model.offered()}
        .onDisappear{if notes != a.notes && !a.working && !a.conversation {a.boot()}}
    }
    @ViewBuilder private var page:some View {
        switch a.settingsTab {
        case .general:GeneralSettings(a:a)
        case .model:ModelSettings(a:a)
        case .voice:CallSettings(a:a)
        case .control:ControlSettings(a:a)
        case .memory:if a.privateMode {hidden} else {MemorySettings(a:a)}
        case .activity:if a.privateMode {hidden} else {ActivitySettings(a:a)}
        case .privacy:PrivacySettings(a:a)
        case .about:AboutSettings(a:a)
        }
    }
    private var hidden:some View {
        ContentUnavailableView("Private session",systemImage:"eye.slash",description:Text("What Flick remembers and what you did are hidden."))
    }
}

/// One setting: what it does on the left, the control on the right.
struct SettingRow<Control:View>:View {
    var title:String,about=""
    @ViewBuilder var control:Control
    var body:some View {
        // A control too wide to stand beside the words goes under them. Squeezed, they would push the whole page out of the window.
        ViewThatFits(in:.horizontal){
            HStack(alignment:about.isEmpty ? .center:.top,spacing:16){words.frame(minWidth:110,idealWidth:110,maxWidth:.infinity,alignment:.leading);control}
            VStack(alignment:.leading,spacing:8){words;control}
        }.frame(maxWidth:.infinity,minHeight:26,alignment:.leading)
    }
    private var words:some View {
        VStack(alignment:.leading,spacing:3){
            Text(title).font(.system(size:14,weight:.medium)).fixedSize(horizontal:false,vertical:true)
            if !about.isEmpty {Text(about).font(.system(size:12)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)}
        }
    }
}
struct SettingSwitch:View {
    var title:String,about="",value:Binding<Bool>
    var body:some View {SettingRow(title:title,about:about){Toggle(title,isOn:value).labelsHidden().toggleStyle(.switch).controlSize(.small)}}
}
struct SettingScroll<Content:View>:View {
    @ViewBuilder var content:Content
    var body:some View {
        ScrollView {VStack(alignment:.leading,spacing:16){content}.padding(.trailing,8).padding(.bottom,8).frame(maxWidth:.infinity,alignment:.leading)}.scrollBounceBehavior(.basedOnSize)
    }
}

struct GeneralSettings:View {
    @ObservedObject var a:Agent
    @AppStorage(Habit.drop) private var drop=true
    @AppStorage(Habit.quiet) private var quiet=true
    @State private var login=SMAppService.mainApp.status == .enabled
    @State private var trouble=""
    private let keys=[("Ask Flick, or put it away","⌘ →"),("Start or end a call","⌘ ."),("Stop everything","⌃ ⌥ →"),("Send · new line","↩ · ⇧ ↩"),("Close","esc")]
    var body:some View {
        SettingScroll {
            SettingSwitch(title:"Open when I turn on my Mac",about:trouble,value:Binding(get:{login},set:{on in
                do {
                    if on {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
                    trouble=""
                } catch {trouble="macOS didn’t allow that. Add Flick under System Settings, General, Login Items."}
                login=SMAppService.mainApp.status == .enabled
            }))
            SettingSwitch(title:"Shrink to a drop",about:"Small when there is nothing to read. Point at it or press ⌘ → to open it.",value:$drop).onChange(of:drop){_,_ in a.objectWillChange.send()}
            SettingSwitch(title:"Stay quiet after simple commands",about:"“Open my downloads” just opens it. Questions still get an answer.",value:$quiet)
            SettingSwitch(title:"Show Flick in Nook’s notch",about:"Only while Nook is open.",value:Binding(get:{NotchLink.allowed},set:{a.objectWillChange.send();NotchLink.allowed=$0}))
            SettingRow(title:"Position",about:"Drag Flick anywhere. It stays where you put it on each screen."){Button("Reset"){controller.placeActivity(reset:true)}}
            Divider()
            Text("Keyboard").font(.system(size:14,weight:.semibold))
            VStack(spacing:9){
                ForEach(keys,id:\.0){row in
                    HStack{Text(row.0).foregroundStyle(Pill.quiet);Spacer();Text(row.1).font(.system(size:12,weight:.semibold)).padding(.horizontal,8).frame(height:22).background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:6,style:.continuous))}
                }
            }.font(.system(size:13))
            Text("Right-click Flick for a new chat, recent requests and call options.").font(.system(size:12)).foregroundStyle(Pill.quiet)
            Divider()
            SettingRow(title:"Welcome guide"){Button("Open"){controller.settings.close();controller.welcomeGuide()}}
        }
    }
}

struct ModelSettings:View {
    @ObservedObject var a:Agent
    @AppStorage(Habit.hands) private var hands=false
    private var locked:Bool {a.working || a.conversation}
    var body:some View {
        SettingScroll {
            VStack(alignment:.leading,spacing:16){
                SettingRow(title:"Which AI Flick uses"){
                    Picker("Which AI Flick uses",selection:Binding(get:{a.local ? (Servers.address==Servers.openCode ? 3:2):a.claude ? 1:0},set:{to in
                        if to<2 {a.claude=to==1} else {defaults.set(to==3 ? Servers.openCode:Servers.usual[0].1,forKey:"localURL");a.localModel=""}
                        a.local=to>1;a.recall();a.boot()
                    })){
                        Text("Codex").tag(0);Text("Claude").tag(1)
                        if Servers.openCodeHere || a.local && Servers.address==Servers.openCode {Text("OpenCode").tag(3)}
                        Text("My own").tag(2)
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                if a.local {
                    LocalSettings(a:a).id(Servers.address)
                } else if a.claude {
                    SettingRow(title:"Model",about:(Model.claude.first{$0.id==a.claudeModel}?.about ?? "")+" Uses your Claude plan."){
                        Picker("Model",selection:Binding(get:{a.claudeModel},set:{a.claudeModel=$0;a.boot()})){
                            ForEach(Model.claude){Text($0.name).tag($0.id)}
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                } else {
                    SettingRow(title:"Model",about:a.offered.first{$0.id==a.runningModel}?.about ?? "Uses the one Codex picked."){
                        Picker("Model",selection:Binding(get:{a.runningModel},set:{a.model=$0;a.boot()})){
                            if !a.offered.contains(where:{$0.id==a.runningModel}) {Text(a.runningModel.isEmpty ? "Codex’s choice":Model.short(a.runningModel)).tag(a.runningModel)}
                            ForEach(a.offered){Text($0.name).tag($0.id)}
                        }.labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    SettingRow(title:"Speed",about:a.runningFast && a.offered.first{$0.id==a.runningModel}?.costly != false ? "Fast uses up your plan sooner.":""){
                        Picker("Speed",selection:Binding(get:{a.runningFast},set:{a.fast=$0;a.boot()})){Text("Normal").tag(false);Text("Fast").tag(true)}
                            .labelsHidden().pickerStyle(.segmented).fixedSize()
                    }
                    SettingRow(title:"Who clicks and types",about:hands ? "Flick does, the same as with Claude. It works behind your windows.":"Codex does, in its own way."){
                        Picker("Who clicks and types",selection:$hands){Text("Codex").tag(false);Text("Flick").tag(true)}
                            .labelsHidden().pickerStyle(.segmented).fixedSize().onChange(of:hands){_,_ in for f in controller.flock.all where !f.working && !f.conversation {f.boot()}}
                    }
                }
                if !a.local {
                    SettingRow(title:a.claude ? "Claude account":"ChatGPT account"){
                        Button("Check sign-in"){controller.settings.close();controller.openGuide(at:.account)}
                    }
                }
                if !a.local {SettingRow(title:"How hard it thinks"){
                    HStack(spacing:10){
                        Slider(value:$a.effort,in:0...4,step:1).labelsHidden().frame(width:150).accessibilityLabel("How hard it thinks")
                        Text(names[Int(a.effort)]).font(.system(size:13)).frame(width:66,alignment:.trailing)
                    }.onChange(of:a.effort){_,_ in if a.claude && !a.working {a.boot()}}
                }}
            }.disabled(locked)
            if locked {Text("You can change this once the task or call is over.").font(.system(size:12)).foregroundStyle(Pill.quiet)}
            Divider()
            VStack(alignment:.leading,spacing:8){
                Text("Things Flick should always do").font(.system(size:14,weight:.medium))
                TextField("For example, keep answers short",text:$a.notes,axis:.vertical).lineLimit(3...6).textFieldStyle(.plain).font(.system(size:13)).padding(10)
                    .background(.primary.opacity(0.09),in:RoundedRectangle(cornerRadius:10,style:.continuous))
                Text("Flick uses these every time. They’re saved on this Mac and sent to the AI you picked.").font(.system(size:12)).foregroundStyle(Pill.quiet)
            }.disabled(a.privateMode)
        }
    }
}

struct ControlSettings:View {
    @ObservedObject var a:Agent
    @AppStorage("allowComputerUseApps") private var allowApps=false
    @AppStorage(Habit.behind) private var behind=true
    @AppStorage(Habit.keys) private var keys=true
    @AppStorage(Habit.tidy) private var tidy=true
    @AppStorage(Habit.notes) private var notes=true
    @AppStorage(Habit.words) private var words=true
    @State private var access=AXIsProcessTrusted()
    @State private var sees=CGPreflightScreenCaptureAccess()
    var body:some View {
        SettingScroll {
            SettingRow(title:"Control of your Mac",about:access ? "Flick can read and use windows.":"Needed to click, type and read windows."){
                if access {Label("Allowed",systemImage:"checkmark.circle.fill").font(.system(size:13,weight:.medium)).foregroundStyle(.green)}
                else {Button("Allow…"){NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)}}
            }
            SettingRow(title:"Seeing the screen",about:sees ? "Flick can look at pictures, games and maps.":"Only needed for games, pictures and other things without text."){
                if sees {Label("Allowed",systemImage:"checkmark.circle.fill").font(.system(size:13,weight:.medium)).foregroundStyle(.green)}
                else {Button("Allow…"){CGRequestScreenCaptureAccess();NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)}}
            }
            SettingSwitch(title:"Work behind my windows",about:"Keep using your Mac while Flick works. Turn this off to watch it. Doesn’t work when Codex does the clicking.",value:$behind)
            SettingSwitch(title:"Keep the typing box ready",about:"Type again without clicking: after an addition, and when an answer comes and you touched nothing since. Off: every Return gives the keyboard back.",value:$keys)
            SettingSwitch(title:"Close pages it only looked up",about:"Once Flick has your answer, your own tab comes back. Pages you asked to see stay. Doesn’t work when Codex does the clicking.",value:$tidy)
            SettingSwitch(title:"Notes on the screen",about:"Ask where something is or how to do it, and Flick marks it. Off: it tells you in words.",value:$notes)
                .onChange(of:notes){if !notes {Markup.shared.clear()}}
            SettingSwitch(title:"Always show what the notes say",about:"Off: only numbers, and a note opens when you point at it.",value:$words).disabled(!notes)
                .onChange(of:words){Markup.shared.again()}
            SettingSwitch(title:"Use all apps without asking",about:"Deleting, paying and sending still ask, unless you chose Always allow for that app.",value:$allowApps)
            SettingRow(title:"Things you always allow",about:"Flick asks about these again if you forget them."){
                Button("Forget all"){defaults.removeObject(forKey:"approvedAppOperations");a.taskApprovals=[];a.objectWillChange.send()}
                    .disabled((defaults.stringArray(forKey:"approvedAppOperations") ?? []).isEmpty)
            }
            Divider()
            SettingSwitch(title:"Get apps ready while you’re still talking",value:$a.earlyOpen)
            SettingSwitch(title:"Pause when you take over",about:"Flick pauses when you use the mouse or keyboard.",value:$a.yieldControl)
            SettingSwitch(title:"“This” and “here” mean where I’m pointing",value:$a.pointing)
            SettingSwitch(title:"Only look",about:"Flick tells you the steps and doesn’t click or type anything.",value:$a.reviewOnly).disabled(a.working)
        }.task{while !Task.isCancelled {access=AXIsProcessTrusted();try? await Task.sleep(for:.seconds(1))}}
    }
}

struct PrivacySettings:View {
    @ObservedObject var a:Agent
    var body:some View {
        SettingScroll {
            SettingSwitch(title:"Private session",about:"Nothing is saved or remembered on this Mac. What you ask still goes to the AI. Switching clears what you’re typing.",
                          value:Binding(get:{a.privateMode},set:{if $0 != a.privateMode {a.switchPrivacy()}})).disabled(a.working || a.conversation || a.paused)
            SettingSwitch(title:"Remember recent chat on this Mac",about:"Turning this off deletes the saved chat and activity.",value:$a.remember).disabled(a.privateMode)
            SettingSwitch(title:"Learn what I like",about:"When you correct Flick, it remembers. You can change or remove that under Memory.",value:$a.learn)
            Divider()
            Text("Your voice is turned into text on this Mac. Your words, the files you add and what is in the window Flick is using go to the AI you picked. Password fields are never read.")
                .font(.system(size:12)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)
        }
    }
}

struct AboutSettings:View {
    @ObservedObject var a:Agent
    @State private var newer:String?
    @State private var updating=false
    @State private var trouble=""
    private let nested=Release.nested(Bundle.main.bundlePath)
    private var built:String {
        guard let url=Bundle.main.executableURL,let date=try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate else{return "Unknown"}
        return date.formatted(date:.abbreviated,time:.shortened)
    }
    var body:some View {
        SettingScroll {
            HStack(spacing:14){
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:56,height:56)
                VStack(alignment:.leading,spacing:3){
                    Text("Flick").font(.system(size:19,weight:.semibold))
                    Text((Release.current.isEmpty ? "":"Version \(Release.current) · ")+"Built \(built)").font(.system(size:12)).foregroundStyle(Pill.quiet)
                }
            }
            if let newer {
                SettingRow(title:"Flick \(newer) is ready",about:trouble.isEmpty ? "Your settings and permissions stay as they are.":trouble){
                    Button(updating ? "Updating…":"Update"){
                        do {try Release.install();updating=true;trouble=""} catch {trouble="That didn’t start. Run the install line on GitHub instead."}
                        // It quits when the new copy is ready. Still here after this long, it isn't coming.
                        DispatchQueue.main.asyncAfter(deadline:.now()+180){if updating {updating=false;trouble="The update didn’t finish. Your Flick is unchanged. Try again."}}
                    }.disabled(updating || a.working || a.conversation)
                }
            }
            SettingRow(title:"AI in use",about:a.engineName){EmptyView()}
            SettingRow(title:"Microphone and speech",about:"Check your mic."){Button("Open Voice"){a.settingsTab = .voice}}
            SettingRow(title:"Files",about:"What Flick remembers, your chat and what it needs to hear you."){Button("Show in Finder"){NSWorkspace.shared.activateFileViewerSelecting([a.bookPath.deletingLastPathComponent()])}}
            SettingRow(title:"Updates and code"){Button("Open GitHub"){NSWorkspace.shared.open(URL(string:"https://github.com/SrihariPHS/Flick")!)}}
        }
    }
}

struct ActivitySettings:View {
    @ObservedObject var a:Agent
    var body:some View {
        VStack(alignment:.leading,spacing:12){
            if a.working || a.paused {
                HStack {
                    Text(a.paused ? a.checkpoint:a.question).font(.system(size:13,weight:.medium)).lineLimit(2)
                    Spacer()
                    Text(a.pillTitle).font(.system(size:12)).foregroundStyle(Pill.quiet)
                }.padding(10).background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:10,style:.continuous))
                if !a.trail.isEmpty {Text(a.trail.suffix(4).joined(separator:"  →  ")).font(.system(size:12)).foregroundStyle(Pill.quiet).lineLimit(2)}
            }
            if !a.queue.isEmpty {
                Text("Saved for later").font(.system(size:14,weight:.semibold))
                ForEach(Array(a.queue.enumerated()),id:\.offset){i,text in
                    HStack{Text(text).font(.system(size:13)).lineLimit(1);Spacer()
                        Button("Open"){a.draft=a.queue.remove(at:i);controller.show()}.disabled(a.busy || !a.draft.isEmpty)
                        Button("Remove"){a.queue.remove(at:i)}}
                }
            }
            if a.book.entries.isEmpty {
                ContentUnavailableView("Nothing yet",systemImage:"clock",description:Text("Finished requests appear here."))
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0){
                        ForEach(a.book.entries){entry in
                            VStack(alignment:.leading,spacing:4){
                                Text(entry.title).font(.system(size:13,weight:.semibold))
                                Text(entry.detail).font(.system(size:13)).lineLimit(5).textSelection(.enabled)
                                Text(Agent.plain(entry.state)+" · \(entry.elapsed)s · "+entry.date.formatted(date:.abbreviated,time:.shortened)).font(.system(size:11)).foregroundStyle(Pill.quiet)
                            }.padding(.vertical,10).frame(maxWidth:.infinity,alignment:.leading)
                            Divider().opacity(0.6)
                        }
                    }.padding(.trailing,8)
                }
                HStack{
                    Text("\(a.book.entries.count) recent").font(.system(size:12)).foregroundStyle(Pill.quiet)
                    Spacer();Button("Clear activity"){a.book.entries=[];a.saveBook()}
                }
            }
        }
    }
}

struct MemorySettings:View {
    @ObservedObject var a:Agent
    @State private var query=""
    @State private var editing:UUID?
    @State private var note=""
    @State private var anywhere=true
    @State private var name=""
    @State private var kind="Note"
    @State private var forgotten:Fact?
    private var filtered:[Fact] {a.book.facts.filter{query.isEmpty || ($0.text+" "+$0.scope+" "+$0.kind).localizedCaseInsensitiveContains(query)}}
    private func box(_ prompt:String,_ text:Binding<String>)->some View {
        TextField(prompt,text:text).textFieldStyle(.plain).font(.system(size:13)).padding(.horizontal,10).frame(height:30)
            .background(.primary.opacity(0.09),in:RoundedRectangle(cornerRadius:8,style:.continuous))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:10){
            HStack(spacing:8){
                Picker("Type",selection:$kind){Text("Note").tag("Note");Text("How to").tag("Procedure");Text("Shortcut").tag("Shortcut")}.labelsHidden().fixedSize()
                if kind=="Shortcut" {box("Name",$name).frame(width:92)}
                box(kind=="Shortcut" ? "Open Safari and open YouTube":"What should Flick remember?",$note)
                if editing != nil {Button("Cancel"){editing=nil;note=""}}
                Button(editing==nil ? "Save":"Update"){save()}.disabled(note.isEmpty || !durable(note))
            }
            HStack(spacing:10){
                Toggle("Everywhere",isOn:$anywhere).toggleStyle(.checkbox)
                if !anywhere {box("Project or app",$a.project).frame(width:150);Text(a.project.isEmpty ? "Only in "+(a.scope.isEmpty ? "this app":a.scope):"").lineLimit(1).foregroundStyle(Pill.quiet)}
                Spacer()
                if let f=forgotten {Button("Bring it back"){a.book.facts.insert(f,at:0);a.saveBook();forgotten=nil}}
            }.font(.system(size:12))
            if !note.isEmpty && !durable(note) {Text("Keep it short, and leave out passwords and other private details.").font(.system(size:12)).foregroundStyle(.orange)}
            if !a.memoryError.isEmpty {Label(a.memoryError,systemImage:"exclamationmark.triangle").font(.system(size:12)).foregroundStyle(.orange)}
            Divider().opacity(0.6)
            DetailSettings()
            TaughtSettings()
            LaterSettings()
            Divider().opacity(0.6)
            if a.book.facts.isEmpty {
                ContentUnavailableView("Nothing remembered yet",systemImage:"bookmark",description:Text("Say “remember that…”, or add one above. Flick also learns when you correct it."))
            } else {
                HStack {
                    box("Search",$query).frame(width:190);Spacer()
                    Text("\(a.book.facts.count) saved").font(.system(size:12)).foregroundStyle(Pill.quiet)
                }
                if filtered.isEmpty {ContentUnavailableView.search(text:query)} else {
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:0){
                            ForEach(filtered){f in row(f);Divider().opacity(0.6)}
                        }.padding(.trailing,8)
                    }
                }
            }
        }
    }
    private func save(){
        if let id=editing {
            guard a.updateFact(id,note) else{return}
            editing=nil;note="";return
        }
        let scope=anywhere || a.scope.isEmpty ? "Everywhere":a.scope
        if kind=="Shortcut" {guard a.saveRoutine(name,note,scope) else{return};name=""} else {a.addFact(note,scope:scope,kind:kind)}
        note="";a.lastLearned=nil
    }
    private func detail(_ f:Fact)->String {
        let use=f.trigger.map{"Say “Run \($0)”"} ?? (a.sentFacts.contains(f.id) ? "Used in your last request":f.controlApp != nil ? "A way that works in this app":f.setup != nil ? "Apps you open together":f.destination != nil ? "Shortcut on this Mac":"")
        let kind=["Inferred":"Noticed","Procedure":"How to","Learned browser":"Browser"][f.kind] ?? f.kind
        return [use,f.scope,kind,f.date.formatted(date:.abbreviated,time:.omitted)].filter{!$0.isEmpty}.joined(separator:" · ")
    }
    private func row(_ f:Fact)->some View {
        HStack(alignment:.top,spacing:8){
            VStack(alignment:.leading,spacing:4){
                Text(f.text).font(.system(size:13,weight:.medium)).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                Text(detail(f)).font(.system(size:11)).foregroundStyle(Pill.quiet)
            }
            Spacer(minLength:0)
            if let commands=f.commands {
                Button("Edit"){editing=nil;kind="Shortcut";note=commands;name=f.trigger ?? "";anywhere=f.scope=="Everywhere"}
            } else if f.setup==nil && f.destination==nil && f.controlApp==nil {
                Button("Edit"){editing=f.id;note=f.text;kind="Note"}
            }
            Button {if editing==f.id {editing=nil;note=""};a.forgetFact(f);forgotten=f} label:{Image(systemName:"trash")}.help("Forget this").accessibilityLabel("Forget this memory")
        }.controlSize(.small).padding(.vertical,9)
    }
}

extension Controller {
    /// Settings opens beside whatever is happening. It never touches a call, a task or your draft.
    func openSettings(_ tab:SettingsTab?=nil){
        if let tab {a.settingsTab=tab}
        if !settings.isVisible {
            settings.contentView=FirstClickHost(rootView:SettingsView(a:a))
            if let area=(NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main)?.visibleFrame {
                settings.setFrame(NSRect(x:round(area.midX-settings.frame.width/2),y:round(area.midY-settings.frame.height/2),width:SettingsPanel.size.width+SettingsPanel.margin*2,height:SettingsPanel.size.height+SettingsPanel.margin*2),display:false)
            }
        }
        settings.makeKeyAndOrderFront(nil)
    }
}
