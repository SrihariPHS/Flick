import SwiftUI
import AppKit
import AVFoundation

/// First run. A small practice Mac shows what Flick does, then three short choices.
struct Welcome:View {
    @ObservedObject var a:Agent
    @Environment(\.accessibilityReduceMotion) var reduce
    @State var step=0
    @StateObject var micPermission=MicrophonePermission()
    @State var access=AXIsProcessTrusted()
    @State var mic=AVCaptureDevice.authorizationStatus(for:.audio)
    @AppStorage("allowComputerUseApps") var allowApps=true
    let titles=["Say it. Flick does it.","Connect Flick to your Mac","Set up for where you talk"]
    let notes=["Flick turns what you say into clicks and typing. Try it on this practice Mac. Nothing on your real one is touched.",
               "Allow two things, then pick an AI. Flick uses your own account and plan.",
               "Sound never leaves this Mac. Your words, and what is in the window Flick is using, go to the AI you picked."]
    var body:some View {
        VStack(alignment:.leading,spacing:0){
            VStack(alignment:.leading,spacing:7){
                Text(titles[step]).font(.system(size:29,weight:.semibold)).tracking(-0.5).accessibilityAddTraits(.isHeader)
                Text(notes[step]).font(.system(size:15)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }.id(step).transition(.opacity)
            Group {
                switch step {
                case 0:Practice()
                case 1:VStack(alignment:.leading,spacing:20){permissions;thinking}
                default:calls
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).padding(.top,22)
            HStack(spacing:12){
                Trail(step:step,count:titles.count)
                Spacer()
                if step>0 {Button("Back"){go(step-1)}.controlSize(.large)}
                if step<titles.count-1 {
                    Button(step==1 && !(access && mic == .authorized) ? "Do this later":"Continue"){go(step+1)}
                        .keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent)
                } else {
                    Button("Finish"){controller.closeWelcome();controller.show()}.controlSize(.large)
                    Button {controller.closeWelcome();controller.talk()} label:{Label("Start a call",systemImage:"mic.fill")}
                        .keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent).disabled(!a.ready)
                }
            }
        }
        .padding(.horizontal,34).padding(.top,16).padding(.bottom,26)
        .frame(width:720,height:540)
        .task {
            // Approval happens in System Settings, so watch for it here.
            while !Task.isCancelled {
                try? await Task.sleep(for:.seconds(0.8))
                let prior=access && mic == .authorized
                access=AXIsProcessTrusted();micPermission.refresh();mic=micPermission.status
                if step==1 && !prior && access && mic == .authorized {
                    if await PermissionAdvance.afterDelay(from:1,delay:{try await Task.sleep(for:.milliseconds(400))},current:{step}) {go(2)}
                }
            }
        }
    }
    func go(_ to:Int){withAnimation(reduce ? nil:.spring(duration:0.36,bounce:0.12)){step=to}}

    var permissions:some View {
        VStack(spacing:0){
            need("cursorarrow.click.2",ControlPermission.name(),"Lets Flick read the screen, click and type. If Flick isn’t in the list, drag its icon in.",access){
                NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
            }
            Divider().padding(.leading,62)
            need("mic","Microphone","For calls. Your voice is turned into text on this Mac.",mic == .authorized){
                Task {await micPermission.resolve {Agent.openMicrophoneSettings()}}
            }
        }.background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:16,style:.continuous))
    }
    func need(_ symbol:String,_ title:String,_ about:String,_ done:Bool,_ ask:@escaping()->Void)->some View {
        HStack(spacing:16){
            if symbol=="cursorarrow.click.2" && !done {
                Image(nsImage:NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath)).resizable().frame(width:32,height:32)
                    .onDrag {NSItemProvider(object:Bundle.main.bundleURL as NSURL)}.help("Drag Flick into Settings")
            } else {Image(systemName:symbol).font(.system(size:20)).foregroundStyle(.tint).frame(width:30)}
            VStack(alignment:.leading,spacing:3){
                Text(title).font(.system(size:16,weight:.medium))
                Text(about).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            Spacer()
            if done {
                Label("Allowed",systemImage:"checkmark.circle.fill").foregroundStyle(.green).transition(.scale(scale:0.8).combined(with:.opacity))
            } else {Button("Allow…",action:ask).controlSize(.large)}
        }.padding(16).animation(reduce ? nil:.spring(duration:0.4,bounce:0.3),value:done)
    }

    var thinking:some View {
        VStack(alignment:.leading,spacing:16){
            HStack(spacing:12){
                choice("Codex","Uses your ChatGPT sign-in.",Welcome.found("codex"),!a.claude){a.claude=false}
                choice("Claude","Uses your Claude sign-in.",Welcome.found("claude"),a.claude){a.claude=true}
            }
            if a.claude {
                HStack{
                    Text("Model");Spacer()
                    Picker("Model",selection:$a.claudeModel){ForEach(Model.claude){Text($0.name).tag($0.id)}}.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Text(Model.claude.first{$0.id==a.claudeModel}?.about ?? "").foregroundStyle(.secondary)
            } else {
                HStack{
                    Text("Model");Spacer()
                    Picker("Model",selection:Binding(get:{a.runningModel},set:{a.model=$0})){
                        if !a.offered.contains(where:{$0.id==a.runningModel}) {Text(a.runningModel.isEmpty ? "Codex’s choice":Model.short(a.runningModel)).tag(a.runningModel)}
                        ForEach(a.offered){Text($0.name).tag($0.id)}
                    }.labelsHidden().fixedSize()
                    Picker("Speed",selection:Binding(get:{a.runningFast},set:{a.fast=$0})){Text("Normal").tag(false);Text("Fast").tag(true)}.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
                Text(a.offered.first{$0.id==a.runningModel}?.about ?? "Uses the one Codex picked.").foregroundStyle(.secondary)
            }
            if !Welcome.found(a.claude ? "claude":"codex") {
                Label("Install \(a.claude ? "Claude Code":"Codex") and sign in to it first, or pick the other one.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
        }
    }
    /// The same places Flick looks when it starts the model.
    static func found(_ tool:String)->Bool {
        [NSHomeDirectory()+"/.local/bin","/opt/homebrew/bin","/usr/local/bin"].contains{FileManager.default.isExecutableFile(atPath:$0+"/"+tool)}
    }
    func choice(_ name:String,_ about:String,_ here:Bool,_ on:Bool,_ pick:@escaping()->Void)->some View {
        Button(action:pick){
            HStack(alignment:.top){
                VStack(alignment:.leading,spacing:4){
                    Text(name).font(.system(size:17,weight:.semibold))
                    Text(here ? about:"Not installed on this Mac.").foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:on ? "checkmark.circle.fill":"circle").font(.system(size:18)).foregroundStyle(on ? AnyShapeStyle(.tint):AnyShapeStyle(.tertiary)).contentTransition(.symbolEffect(.replace))
            }.padding(16).frame(maxWidth:.infinity)
            .background(on ? AnyShapeStyle(.tint.opacity(0.12)):AnyShapeStyle(.primary.opacity(0.045)),in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .overlay{RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(.tint.opacity(on ? 0.7:0),lineWidth:1.5)}
        }.buttonStyle(Tap()).disabled(!here).accessibilityAddTraits(on ? .isSelected:[])
    }

    var calls:some View {
        VStack(alignment:.leading,spacing:16){
            HStack(spacing:10){
                ForEach(Room.allCases){room in
                    let on=a.room==room
                    Button {a.room=room} label:{
                        VStack(alignment:.leading,spacing:6){
                            Image(systemName:room.symbol).font(.system(size:18)).foregroundStyle(.tint).frame(height:22)
                            Text(room.title).font(.system(size:15,weight:.semibold))
                            Text(room.about).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.leading).lineLimit(3,reservesSpace:true)
                        }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                        .background(on ? AnyShapeStyle(.tint.opacity(0.12)):AnyShapeStyle(.primary.opacity(0.045)),in:RoundedRectangle(cornerRadius:16,style:.continuous))
                        .overlay{RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(.tint.opacity(on ? 0.7:0),lineWidth:1.5)}
                    }.buttonStyle(Tap()).accessibilityAddTraits(on ? .isSelected:[])
                }
            }
            VStack(spacing:10){
                line("Act without asking about each app","Deleting, sending and paying always ask first.",$allowApps)
                line("Only answer to “Flick”","Good when other people or a TV are talking.",Binding(get:{a.onlyNamed},set:{a.onlyNamed=$0}))
            }
            HStack(spacing:18){
                key("⌘ .","Start or end a call")
                key("⌘ →","Type instead")
                key("“mute”  “unmute”","Hands free")
            }.frame(maxWidth:.infinity)
        }
    }
    func line(_ title:String,_ about:String,_ value:Binding<Bool>)->some View {
        HStack{
            VStack(alignment:.leading,spacing:2){Text(title).fontWeight(.medium);Text(about).font(.callout).foregroundStyle(.secondary)}
            Spacer();Toggle(title,isOn:value).labelsHidden().toggleStyle(.switch)
        }
    }
    func key(_ keys:String,_ about:String)->some View {
        HStack(spacing:8){
            Text(keys).font(.system(size:13,weight:.medium)).padding(.horizontal,9).padding(.vertical,5).background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:7,style:.continuous))
            Text(about).font(.callout).foregroundStyle(.secondary)
        }.fixedSize()
    }
}

/// Progress as the path of the pointer. It travels between stops and lands softly.
struct Trail:View {
    let step:Int,count:Int
    @Environment(\.accessibilityReduceMotion) var reduce
    var body:some View {
        let gap=26.0
        ZStack(alignment:.leading){
            Capsule().fill(.primary.opacity(0.12)).frame(width:gap*Double(count-1),height:2)
            Capsule().fill(.tint).frame(width:gap*Double(step),height:2)
            ForEach(0..<count,id:\.self){i in
                Circle().fill(i<=step ? AnyShapeStyle(.tint):AnyShapeStyle(.primary.opacity(0.22))).frame(width:5,height:5).offset(x:gap*Double(i)-2.5)
            }
            Circle().strokeBorder(.tint,lineWidth:2).frame(width:17,height:17).offset(x:gap*Double(step)-8.5)
        }.frame(width:gap*Double(count-1)+18,height:20,alignment:.leading).padding(.leading,9)
        .animation(reduce ? nil:.spring(duration:0.5,bounce:0.28),value:step)
        .accessibilityElement().accessibilityLabel("Step \(step+1) of \(count)")
    }
}

/// A practice Mac. Each phrase becomes a pointer that travels to the control and uses it.
struct Practice:View {
    @Environment(\.accessibilityReduceMotion) var reduce
    @State var spoken=""
    @State var hearing=false
    @State var spot=CGPoint(x:326,y:262)
    @State var pressed=false
    @State var open="Reading"
    @State var items=["Eggs","Bread"]
    @State var ticked=Set<String>()
    @State var field=""
    @State var running=false
    @State var job:Task<Void,Never>?
    /// Plays once by itself, so the idea is clear before anything is pressed.
    var first=Ask.open
    let lists=["Reading","Groceries","Trip ideas"]
    enum Ask:String,CaseIterable {case open="Open groceries",add="Add oat milk",tick="Tick off eggs"}
    var body:some View {
        VStack(spacing:16){
            desk
            HStack(spacing:8){
                Text("Try saying").foregroundStyle(.secondary)
                ForEach(Ask.allCases,id:\.self){ask in
                    Button {play(ask)} label:{
                        Label("“\(ask.rawValue)”",systemImage:"waveform").font(.system(size:14,weight:.medium)).padding(.horizontal,13).frame(height:34)
                            .background(.tint.opacity(0.13),in:Capsule())
                    }.buttonStyle(Tap()).disabled(running)
                }
            }.frame(maxWidth:.infinity)
        }
        .task{try? await Task.sleep(for:.milliseconds(900));if !Task.isCancelled && !running && open=="Reading" {play(first)}}
        .onDisappear{job?.cancel()}
    }
    var desk:some View {
        ZStack(alignment:.topLeading){
            // The app being used
            HStack(spacing:0){
                VStack(alignment:.leading,spacing:3){
                    HStack(spacing:5){ForEach([Color.red,.yellow,.green],id:\.self){Circle().fill($0.opacity(0.8)).frame(width:8,height:8)}}.padding(.bottom,11)
                    ForEach(lists,id:\.self){name in
                        Text(name).font(.system(size:12.5,weight:open==name ? .semibold:.regular)).padding(.horizontal,8).frame(width:112,height:25,alignment:.leading)
                            .background(open==name ? AnyShapeStyle(.tint.opacity(0.2)):AnyShapeStyle(.clear),in:RoundedRectangle(cornerRadius:6,style:.continuous))
                    }
                    Spacer()
                }.padding(11).frame(width:134).background(.primary.opacity(0.035))
                Divider()
                VStack(alignment:.leading,spacing:8){
                    Text(open).font(.system(size:16,weight:.semibold))
                    if open=="Groceries" {
                        ForEach(items,id:\.self){item in
                            HStack(spacing:8){
                                Image(systemName:ticked.contains(item) ? "checkmark.circle.fill":"circle").foregroundStyle(ticked.contains(item) ? AnyShapeStyle(.tint):AnyShapeStyle(.secondary)).contentTransition(.symbolEffect(.replace))
                                Text(item).strikethrough(ticked.contains(item)).foregroundStyle(ticked.contains(item) ? .secondary:.primary)
                            }.frame(height:18).transition(.move(edge:.top).combined(with:.opacity))
                        }
                        Text(field.isEmpty ? "New item":field).foregroundStyle(field.isEmpty ? .tertiary:.primary).padding(.horizontal,9).frame(width:200,height:25,alignment:.leading)
                            .background(.primary.opacity(0.06),in:RoundedRectangle(cornerRadius:6,style:.continuous))
                    } else {
                        ForEach([150.0,190,120],id:\.self){Capsule().fill(.primary.opacity(0.1)).frame(width:$0,height:7)}.padding(.top,3)
                    }
                    Spacer(minLength:0)
                }.font(.system(size:13)).padding(14).frame(maxWidth:.infinity,alignment:.leading)
            }
            .frame(width:410,height:204).background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:12,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
            .overlay{RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(.primary.opacity(0.12))}
            .shadow(color:.black.opacity(0.18),radius:14,y:7).offset(x:121,y:56)
            // What was said
            HStack(spacing:9){
                Image(systemName:hearing ? "waveform":"cursorarrow.rays").symbolEffect(.variableColor.iterative,isActive:hearing && !reduce).foregroundStyle(.mint).contentTransition(.symbolEffect(.replace)).frame(width:20)
                Text(spoken.isEmpty ? "Listening":spoken).font(.system(size:13,weight:.medium)).contentTransition(.identity)
            }.padding(.horizontal,14).frame(height:34).background(Color(white:0.13),in:Capsule()).foregroundStyle(.white)
            .frame(width:652,alignment:.center).offset(y:11)
            // Flick's pointer
            ZStack{
                Circle().fill(.tint.opacity(pressed ? 0.35:0.14)).overlay{Circle().strokeBorder(.tint,lineWidth:2.5)}.frame(width:30,height:30).scaleEffect(pressed ? 0.7:1)
                Image(systemName:"cursorarrow").font(.system(size:15,weight:.semibold)).foregroundStyle(.white).shadow(color:.black.opacity(0.8),radius:1).offset(x:5,y:7)
            }.position(spot)
        }
        .frame(width:652,height:284)
        .background{
            LinearGradient(colors:[Color.accentColor.opacity(0.32),Color.mint.opacity(0.22)],startPoint:.topLeading,endPoint:.bottomTrailing)
        }
        .clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
        .overlay{RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(.primary.opacity(0.09))}
        .accessibilityElement(children:.ignore).accessibilityLabel("Practice Mac showing \(open). \(open=="Groceries" ? items.map{$0+(ticked.contains($0) ? ", ticked":"")}.joined(separator:". "):"")")
    }
    /// Where the rows sit inside the practice window.
    func row(_ i:Int)->CGPoint {CGPoint(x:202,y:99+Double(i)*28)}
    func item(_ i:Int)->CGPoint {CGPoint(x:277,y:106+Double(i)*26)}
    func play(_ ask:Ask){
        running=true;job?.cancel()
        job=Task { @MainActor in
            defer {running=false}
            do {
                withAnimation {spoken=ask.rawValue;hearing=true}
                try await Task.sleep(for:.milliseconds(420));withAnimation {hearing=false}
                // A request can need a step first, just like the real thing.
                if open != "Groceries" {
                    try await press(row(1));withAnimation(reduce ? nil:.snappy(duration:0.2)){open="Groceries"}
                    if ask != .open {try await Task.sleep(for:.milliseconds(130))}
                } else if ask == .open {try await press(row(1))}
                switch ask {
                case .open:break
                case .add:
                    if let at=items.firstIndex(of:"Oat milk") {items.remove(at:at);ticked.remove("Oat milk")}
                    try await press(CGPoint(x:360,y:109+Double(items.count)*26))
                    for letter in "Oat milk" {field.append(letter);try await Task.sleep(for:.milliseconds(26))}
                    try await Task.sleep(for:.milliseconds(170));field=""
                    withAnimation(reduce ? nil:.spring(duration:0.35,bounce:0.25)){items.append("Oat milk")}
                case .tick:
                    ticked.remove("Eggs");try await press(item(0));withAnimation(reduce ? nil:.snappy(duration:0.2)){_=ticked.insert("Eggs")}
                }
                try await Task.sleep(for:.milliseconds(350));withAnimation {spoken="Done"}
                try await Task.sleep(for:.milliseconds(1100));withAnimation {spoken=""}
            } catch {field="";hearing=false}
        }
    }
    @MainActor func press(_ at:CGPoint) async throws {
        withAnimation(reduce ? nil:.spring(duration:0.42,bounce:0.14)){spot=at}
        try await Task.sleep(for:.milliseconds(reduce ? 120:400))
        withAnimation(.easeOut(duration:0.08)){pressed=true};try await Task.sleep(for:.milliseconds(95))
        withAnimation(reduce ? nil:.spring(duration:0.35,bounce:0.5)){pressed=false}
    }
}

extension Controller {
    @objc func welcomeGuide(){
        a.offered=Model.offered()
        if welcome==nil {
            let w=NSWindow(contentRect:NSRect(x:0,y:0,width:720,height:540),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
            w.title="Welcome to Flick";w.titleVisibility = .hidden;w.titlebarAppearsTransparent=true;w.isMovableByWindowBackground=true
            w.standardWindowButton(.miniaturizeButton)?.isHidden=true;w.standardWindowButton(.zoomButton)?.isHidden=true
            w.isReleasedWhenClosed=false;w.delegate=self
            welcome=w
        }
        welcome?.contentView=NSHostingView(rootView:Welcome(a:a))
        welcome?.center();NSApp.activate();welcome?.makeKeyAndOrderFront(nil)
    }
    func closeWelcome(){welcome?.close()}
    func windowWillClose(_ note:Notification){
        guard note.object as? NSWindow===welcome else{return}
        defaults.set(true,forKey:"welcomed");welcome?.contentView=nil
        // The model or sign-in may have changed while the guide was open.
        if !a.busy && !a.conversation {a.boot()}
    }
}
