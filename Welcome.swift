import Combine
import SwiftUI
import AppKit
import AVFoundation

// First run. One thing on each screen, and one button. What is already done is passed over, and Flick notices by itself
// when something has been allowed or signed in to. Closing it halfway loses nothing: it opens again where it was left.

enum Stop:Int,CaseIterable {
    case hello,control,microphone,account,ready
    /// The first stop from here that is neither done nor skipped.
    static func next(after stop:Stop,met:Set<Stop>,skipped:Set<Stop>)->Stop {
        allCases.first{$0.rawValue>stop.rawValue && !met.contains($0) && !skipped.contains($0)} ?? .ready
    }
    static func back(from stop:Stop,met:Set<Stop>)->Stop {
        allCases.last{$0.rawValue<stop.rawValue && !met.contains($0)} ?? .hello
    }
}

final class Setup:ObservableObject {
    static let shared=Setup()
    let account=Account(),supplies=Supplies.shared
    @Published private(set) var stop=Stop.hello
    /// Allowed or signed in a moment ago, and about to carry on.
    @Published private(set) var passed=false
    /// System Settings is on its way, or was closed before Flick was allowed.
    @Published private(set) var opening=false
    @Published private(set) var left=false
    @Published private(set) var control=AXIsProcessTrusted()
    @Published private(set) var mic=AVCaptureDevice.authorizationStatus(for:.audio)
    /// macOS is asking about the microphone.
    @Published private(set) var asking=false
    @Published var claude=false
    private var skipped=Set<Stop>(),bag=Set<AnyCancellable>(),timer:Timer?,replaced=false
    var leave:()->Void={},comeBack:()->Void={}
    /// What the window last drew.
    private var drawn=""

    private init(){
        for change in [account.objectWillChange,supplies.objectWillChange] {
            change.sink{[weak self] _ in DispatchQueue.main.async {self?.objectWillChange.send();self?.look()}}.store(in:&bag)
        }
    }
    var met:Set<Stop> {
        var out=Set<Stop>()
        if control {out.insert(.control)}
        if mic == .authorized {out.insert(.microphone)}
        if account.state == .signedIn || local {out.insert(.account)}
        return out
    }
    /// What was passed over and is still missing.
    var missing:[Stop] {[.control,.microphone,.account].filter{!met.contains($0)}}

    var helper:Fetch {claude ? supplies.claude:supplies.helper}
    /// They use OpenCode or a server of their own, so there is no account of ours to ask for and no helper to fetch.
    private(set) var local=false
    private func prepare(renew:Bool=false){
        if local {return}
        replaced=false;account.reset(claude:claude,renew:renew)
        supplies.getHelper(claude:claude)
        if helper == .done {account.check()}
    }
    func switchProvider(){
        claude.toggle();controller.a.claude=claude;controller.a.local=false;local=false;prepare()
    }
    func open(claude:Bool,local:Bool=false,at wanted:Stop?=nil,renew:Bool=false){
        self.claude=claude;self.local=local;passed=false;opening=false;left=false;replaced=false
        refresh()
        skipped=Set((defaults.array(forKey:"setupSkipped") as? [Int] ?? []).compactMap(Stop.init))
        prepare(renew:renew);supplies.getSpeech()
        let begun=defaults.bool(forKey:"setupBegun") && !defaults.bool(forKey:"welcomed")
        stop=wanted ?? (begun ? Stop.next(after:.hello,met:met,skipped:skipped):.hello)
        timer?.invalidate()
        timer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){[weak self] _ in self?.look()}
    }
    private func refresh(){
        let now=AXIsProcessTrusted(),sound=AVCaptureDevice.authorizationStatus(for:.audio)
        if now != control {control=now}
        if sound != mic {mic=sound}
        if now {defaults.set(true,forKey:"hadControl")}
    }
    func close(){timer?.invalidate();timer=nil;account.stop();if !PermissionBar.shared.active {return};PermissionBar.shared.cancel();opening=false}
    /// Over for good. It opens by itself no more.
    /// Allowing Flick to use this Mac is the yes to using its apps, and the step before it says what still asks. A choice made in Settings stays.
    static func trust(_ allowed:Bool){if allowed,defaults.object(forKey:"allowComputerUseApps") == nil {defaults.set(true,forKey:"allowComputerUseApps")}}
    /// Until 2.2 Flick used apps without a question for each unless told otherwise, and saved nothing. Who had that keeps it.
    static func carryOver(){if defaults.bool(forKey:"welcomed"),!defaults.bool(forKey:"decidedAtSetup"),defaults.object(forKey:"allowComputerUseApps") == nil {defaults.set(true,forKey:"allowComputerUseApps")}}
    func finish(){Self.trust(control);defaults.set(true,forKey:"decidedAtSetup");defaults.set(true,forKey:"welcomed");defaults.removeObject(forKey:"setupSkipped");defaults.removeObject(forKey:"setupBegun")}

    /// What the guide knows, for `test/mac` to compare with what is on the screen. Nothing is written otherwise.
    private static let notes=ProcessInfo.processInfo.environment["FLICK_SETUP_NOTES"]
    private var noted=""
    var seen:()->Bool={true}
    private func note(_ from:String){
        guard let path=Self.notes else{return}
        let now="\(stop) \(account.state) passed \(passed) met \(met.map{"\($0)"}.sorted()) helper \(helper) bar \(PermissionBar.shared.active) active \(NSApp.isActive) seen \(seen()) drawn \(drawn)"
        guard now != noted else{return}
        noted=now
        if let f=FileHandle(forWritingAtPath:path) ?? {FileManager.default.createFile(atPath:path,contents:nil);return FileHandle(forWritingAtPath:path)}() {
            f.seekToEndOfFile();f.write(Data("\(Date().timeIntervalSince1970) \(from): \(now)\n".utf8));try? f.close()
        }
    }
    private var now:String {"\(stop) \(passed) \(account.state) \(opening) \(left) \(control) \(mic.rawValue) \(asking) \(claude)"}
    func drew(){drawn=now}
    /// The window shows where the guide is.
    var shown:Bool {drawn==now}
    private func look(){
        note("look")
        guard timer != nil else{return}
        refresh()
        if !local,account.state == .unknown || account.state == .broken,case .done=helper {
            if account.state == .unknown {account.check()}
            // Try the pinned copy once, even if it was downloaded on an earlier visit.
            else if !replaced {
                replaced=true;account.restart()
                supplies.getHelper(claude:claude,replace:true)
            }
        }
        // The bar says so itself, then this comes back.
        guard met.contains(stop),!passed,!PermissionBar.shared.active else{return}
        advance(after:0.9)
    }
    private func advance(after delay:Double){
        let from=stop
        passed=true
        if from == .account {if !claude {Model.refreshStandard()};comeBack()}
        note("passed")
        DispatchQueue.main.asyncAfter(deadline:.now()+delay){[self] in if stop==from,passed {go(Stop.next(after:from,met:met,skipped:skipped))}}
    }
    func go(_ to:Stop){
        if stop == .account,!passed,to != .account {account.stop()}
        let still=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        // All in one change. With the step on its own after the others, SwiftUI drew the old step without its tick and never the
        // new one: someone who had just signed in was left looking at “Almost ready…”.
        withAnimation(still ? .easeOut(duration:0.15):.spring(duration:0.42,bounce:0.1)){passed=false;left=false;opening=false;stop=to}
        note("go")
    }
    func begin(){defaults.set(true,forKey:"setupBegun");skipped=[];defaults.removeObject(forKey:"setupSkipped");go(Stop.next(after:.hello,met:met,skipped:[]))}
    func skip(){
        skipped.insert(stop);defaults.set(skipped.map(\.rawValue),forKey:"setupSkipped")
        PermissionBar.shared.cancel()
        go(Stop.next(after:stop,met:met,skipped:skipped))
    }
    func back(){PermissionBar.shared.cancel();go(Stop.back(from:stop,met:met))}
    /// Something passed over, wanted after all.
    func fix(_ stop:Stop){skipped.remove(stop);go(stop)}

    func allow(_ permission:Permission,from:CGRect?){
        opening=true;left=false
        PermissionBar.shared.ask(permission,from:from,arrived:{[self] in leave()},ended:{[self] end in
            opening=false;left=end == .closed
            refresh()
            comeBack()
            if end == .given {go(Stop.next(after:stop,met:met,skipped:skipped))}
        })
    }
    func hear(from:CGRect?){
        guard mic == .notDetermined else {allow(.microphone,from:from);return}
        guard !asking else{return}
        asking=true
        AVCaptureDevice.requestAccess(for:.audio){_ in DispatchQueue.main.async {self.asking=false;self.look()}}
    }
    func signIn(){
        switch helper {
        case .failed:account.restart();supplies.getHelper(claude:claude,replace:replaced)
        case .getting:break
        default:if account.state == .broken {prepare()} else {account.signIn()}
        }
    }
}

#if SETUP_TEST
extension Setup {
    /// Shows a step as it would look then, for pictures.
    struct Pretend {
        var stop:Stop,helper=Fetch.idle,account=Account.State.unknown,control=false,mic=AVAuthorizationStatus.notDetermined,speech=Fetch.idle,left=false,passed=false
    }
    func pretend(_ p:Pretend){
        stop=p.stop;control=p.control;mic=p.mic;left=p.left;passed=p.passed
        supplies.pretend(p.helper,p.speech);account.pretend(p.account)
    }
    /// Waiting at the sign-in step, with everything there that it needs.
    func atSignIn(){
        pretend(.init(stop:.account,helper:.done,speech:.done));account.reset(claude:claude);account.check()
        timer=Timer.scheduledTimer(withTimeInterval:0.5,repeats:true){[weak self] _ in self?.look()}
    }
}
#endif

struct Welcome:View {
    @ObservedObject var a:Agent
    @ObservedObject var s=Setup.shared
    @Environment(\.accessibilityReduceMotion) var reduce
    @State private var button=CGRect.zero
    static let size=CGSize(width:720,height:540)
    var body:some View {
        let _=s.drew()
        VStack(alignment:.leading,spacing:0){
            VStack(alignment:.leading,spacing:7){
                Text(title).font(.system(size:29,weight:.semibold)).tracking(-0.5).accessibilityAddTraits(.isHeader)
                Text(note).font(.system(size:15)).foregroundStyle(.secondary).lineLimit(2,reservesSpace:true)
            }.id(s.stop).transition(.opacity)
            Group {
                switch s.stop {
                case .hello:Practice()
                case .control:Stage {ListDrawing()}
                case .microphone:hearing
                case .account:Stage {SignInStage(s:s,trouble:trouble)}
                case .ready:ready
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top).padding(.top,22)
            .transition(reduce ? .opacity:.asymmetric(insertion:.offset(x:28).combined(with:.opacity),removal:.opacity))
            HStack(spacing:12){
                Trail(step:s.stop.rawValue,count:Stop.allCases.count)
                Spacer()
                buttons
            }.frame(height:32)
        }
        .padding(.horizontal,34).padding(.top,16).padding(.bottom,26)
        .frame(width:Self.size.width,height:Self.size.height)
        .background{WindowSpot{button=$0}.frame(width:0,height:0)}
    }
    private var title:String {
        switch s.stop {
        case .hello:"Say it. Flick does it."
        case .control:"Let Flick use your Mac"
        case .microphone:"Let Flick hear you"
        case .account:s.claude ? "Sign in with Claude":"Sign in with ChatGPT"
        case .ready:s.missing.isEmpty ? "You’re ready. Try one.":"Try one"
        }
    }
    private var note:String {
        switch s.stop {
        case .hello:"Flick turns what you say into clicks and typing. Try it on this practice Mac. Nothing on your real one is touched."
        case .control:
            s.left ? "Flick isn’t allowed yet. Open System Settings again, then drag the Flick icon into the list."
                : "It clicks and types in your apps, and asks only before what can’t be undone. System Settings opens, and you drag the Flick icon into the list."
        case .microphone:
            s.mic == .notDetermined ? "For talking hands-free. What you say is turned into words on this Mac, and the sound never leaves it."
                : "The microphone is off for Flick. Open System Settings and click the switch beside Flick."
        case .account:s.claude ? "Flick uses your Claude plan. Sign in on Claude’s own page in your browser.":"Flick thinks with your ChatGPT account. You sign in on OpenAI’s own page, and Flick never sees your password."
        case .ready:"Pick one and watch Flick do it. It asks only before what can’t be undone."
        }
    }
    @ViewBuilder private var buttons:some View {
        if s.passed {
            Label(s.stop == .account ? "Signed in":"Allowed",systemImage:"checkmark.circle.fill").font(.system(size:15,weight:.medium)).foregroundStyle(.green)
                .transition(reduce ? .opacity:.scale(scale:0.8).combined(with:.opacity))
        } else {
            switch s.stop {
            case .hello:main("Set up Flick"){s.begin()}
            case .control:
                quiet;main(s.opening ? "Opening System Settings…":"Open System Settings",busy:s.opening){s.allow(.control,from:button)}
            case .microphone:
                quiet
                main(s.opening ? "Opening System Settings…":s.asking ? "Waiting for your answer…":s.mic == .notDetermined ? "Allow the microphone":"Open System Settings",busy:s.opening || s.asking){s.hear(from:button)}
            case .account:
                quiet
                switch s.account.state {
                case _ where s.helper.busy:main("Getting ready…",busy:true){}
                case _ where trouble != nil:main("Try again"){s.signIn()}
                case .waiting:
                    Button("Start over"){s.account.restart();s.account.check()}.controlSize(.large)
                    Button("Open page again"){s.signIn()}.controlSize(.large)
                case .opening,.unknown:main(s.account.state == .opening ? "Opening the page…":"Almost ready…",busy:true){}
                default:main(s.claude ? "Sign in with Claude":"Sign in with ChatGPT"){s.signIn()}
                }
            case .ready:
                if !s.missing.isEmpty {Button("Back"){s.back()}.controlSize(.large)}
                main("Just open Flick"){end{controller.show()}}
            }
        }
    }
    private var quiet:some View {
        Group {
            Button("Back"){s.back()}
            Button(s.stop == .microphone ? "I’ll only type":"Not now"){s.skip()}
        }.controlSize(.large)
    }
    private func main(_ words:String,busy:Bool=false,_ act:@escaping()->Void)->some View {
        Button(action:act){Text(words).contentTransition(.opacity)}.keyboardShortcut(.defaultAction).controlSize(.large).buttonStyle(.borderedProminent).disabled(busy)
    }
    private var trouble:String? {
        if case .failed(let why)=s.helper {return why}
        return s.account.state == .broken && !s.helper.busy ? "Something stopped Flick from starting. Trying again usually fixes it.":nil
    }
    private func end(_ then:@escaping()->Void){s.finish();controller.closeWelcome();then()}

    private var hearing:some View {
        VStack(spacing:14){
            Stage {HearingDrawing()}
            // Never in the way: talking waits for it, setting up doesn't.
            Group {
                switch s.supplies.speech {
                case .getting(let part,_):
                    HStack(spacing:10){ProgressView(value:part).frame(width:150);Text("Getting speech ready · \(Int(part*100))%").monospacedDigit()}
                case .failed:Text("Speech isn’t ready yet. Flick gets it when you first talk to it.")
                default:Label("Speech is ready on this Mac.",systemImage:"checkmark")
                }
            }.font(.callout).foregroundStyle(.secondary).frame(height:20)
        }
    }

    private struct Try:Identifiable {let id:String,symbol:String,words:String}
    private var tries:[Try] {
        let met=s.met
        guard met.contains(.account) else{return [Try(id:"Open Calculator",symbol:"plus.forwardslash.minus",words:"Open Calculator")]}
        return (met.contains(.control) ? [Try(id:"Open Calculator and work out 18% of 240",symbol:"plus.forwardslash.minus",words:"Open Calculator and work out 18% of 240"),
                                          Try(id:"What’s on my screen?",symbol:"macwindow",words:"What’s on my screen?")]
                                       : [Try(id:"Open Calculator",symbol:"plus.forwardslash.minus",words:"Open Calculator"),
                                          Try(id:"What should I cook tonight with eggs and rice?",symbol:"fork.knife",words:"What should I cook tonight with eggs and rice?")])
    }
    private var ready:some View {
        VStack(spacing:10){
            ForEach(tries){t in
                row(t.symbol,t.words){end{controller.show();a.draft=t.id;controller.sendInline()}}
            }
            if s.met.contains(.microphone),s.met.contains(.account) {row("mic.fill","Talk to me instead"){end{controller.talk()}}}
            ForEach(s.missing,id:\.self){m in
                let (symbol,words)=m == .control ? ("cursorarrow.click.2","Let Flick use your Mac"):m == .microphone ? ("mic","Let Flick hear you"):("person.crop.circle",s.claude ? "Sign in with Claude":"Sign in with ChatGPT")
                Button {s.fix(m)} label:{
                    HStack(spacing:14){
                        Image(systemName:symbol).font(.system(size:16)).foregroundStyle(.secondary).frame(width:26)
                        Text(words).font(.system(size:15));Spacer();Text("Not done").font(.callout).foregroundStyle(.secondary)
                        Image(systemName:"chevron.right").font(.system(size:11,weight:.semibold)).foregroundStyle(.tertiary)
                    }.padding(.horizontal,16).frame(height:44).overlay{RoundedRectangle(cornerRadius:14,style:.continuous).strokeBorder(.primary.opacity(0.14))}
                }.buttonStyle(Tap())
            }
            Spacer(minLength:0)
            HStack(spacing:18){
                key("⌘ →","Type to Flick")
                key("⌘ .","Start or end a call")
                key("esc","Put it away")
            }.frame(maxWidth:.infinity).padding(.bottom,20)
        }
    }
    private func row(_ symbol:String,_ words:String,_ act:@escaping()->Void)->some View {
        Button(action:act){
            HStack(spacing:14){
                Image(systemName:symbol).font(.system(size:18,weight:.medium)).foregroundStyle(.tint).frame(width:26)
                Text(words).font(.system(size:16,weight:.medium));Spacer()
                Image(systemName:"chevron.right").font(.system(size:12,weight:.semibold)).foregroundStyle(.tertiary)
            }.padding(.horizontal,16).frame(height:54).background(.primary.opacity(0.05),in:RoundedRectangle(cornerRadius:16,style:.continuous))
        }.buttonStyle(Tap())
    }
    private func key(_ keys:String,_ about:String)->some View {
        HStack(spacing:8){
            Text(keys).font(.system(size:13,weight:.medium)).padding(.horizontal,9).padding(.vertical,5).background(.primary.opacity(0.08),in:RoundedRectangle(cornerRadius:7,style:.continuous))
            Text(about).font(.callout).foregroundStyle(.secondary)
        }.fixedSize()
    }
}

/// The backdrop every step is shown on, the same as the practice Mac.
struct Stage<Content:View>:View {
    @ViewBuilder var content:Content
    var body:some View {
        ZStack{content}.frame(width:652,height:284)
            .background{LinearGradient(colors:[Color.accentColor.opacity(0.32),Color.mint.opacity(0.22)],startPoint:.topLeading,endPoint:.bottomTrailing)}
            .clipShape(RoundedRectangle(cornerRadius:18,style:.continuous))
            .overlay{RoundedRectangle(cornerRadius:18,style:.continuous).strokeBorder(.primary.opacity(0.09))}
    }
}
/// A window on that backdrop.
struct Paper<Content:View>:View {
    var width:CGFloat,height:CGFloat
    @ViewBuilder var content:Content
    var body:some View {
        content.frame(width:width,height:height,alignment:.topLeading).background(Color(nsColor:.windowBackgroundColor),in:RoundedRectangle(cornerRadius:12,style:.continuous))
            .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
            .overlay{RoundedRectangle(cornerRadius:12,style:.continuous).strokeBorder(.primary.opacity(0.12))}
            .shadow(color:.black.opacity(0.18),radius:14,y:7)
    }
}

/// What is about to happen in System Settings: the icon goes from the bar into the list, and its switch comes on.
struct ListDrawing:View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var phase=0
    private var art:Image {Image(nsImage:NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath))}
    private var shown:Int {reduce ? 3:phase}
    var body:some View {
        ZStack(alignment:.topLeading){
            Paper(width:410,height:178){
                HStack(spacing:0){
                    VStack(alignment:.leading,spacing:11){
                        HStack(spacing:5){ForEach([Color.red,.yellow,.green],id:\.self){Circle().fill($0.opacity(0.8)).frame(width:8,height:8)}}.padding(.bottom,5)
                        ForEach([62.0,78,54,70],id:\.self){Capsule().fill(.primary.opacity(0.12)).frame(width:$0,height:7)}
                        Spacer(minLength:0)
                    }.padding(11).frame(width:120,alignment:.leading).background(.primary.opacity(0.035))
                    Divider()
                    VStack(alignment:.leading,spacing:0){
                        Text(ControlPermission.name()).font(.system(size:13,weight:.semibold)).lineLimit(1).minimumScaleFactor(0.8).padding(.bottom,9)
                        VStack(spacing:0){
                            other(84);Divider().padding(.leading,38);other(112)
                            if shown>=2 {
                                Divider().padding(.leading,38)
                                HStack(spacing:9){
                                    art.resizable().frame(width:22,height:22)
                                    Text("Flick").font(.system(size:13,weight:.medium));Spacer()
                                    Switch(on:shown>=3)
                                }.padding(.horizontal,9).frame(height:34).transition(.opacity)
                            }
                        }.background(.primary.opacity(0.045),in:RoundedRectangle(cornerRadius:9,style:.continuous))
                    }.padding(13).frame(maxWidth:.infinity,alignment:.leading)
                }
            }.offset(x:121,y:18)
            // The bar, as it will look.
            HStack(spacing:10){
                ZStack{
                    art.resizable().frame(width:34,height:34).opacity(shown==1 ? 0.35:1)
                }
                VStack(alignment:.leading,spacing:4){
                    Text("Drag Flick into the list").font(.system(size:12.5,weight:.semibold))
                    Capsule().fill(.primary.opacity(0.14)).frame(width:118,height:6)
                }
                Spacer(minLength:0)
            }.padding(.horizontal,12).frame(width:240,height:50).background(Color(nsColor:.windowBackgroundColor).opacity(0.94),in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .shadow(color:.black.opacity(0.14),radius:8,y:4).offset(x:266,y:216)
            if !reduce,phase<=1 {
                ZStack(alignment:.bottomTrailing){
                    art.resizable().frame(width:34,height:34)
                    Image(systemName:"cursorarrow").font(.system(size:17,weight:.semibold)).foregroundStyle(.black,.white).shadow(color:.white,radius:0.6).shadow(color:.black.opacity(0.4),radius:1,y:1).offset(x:9,y:9)
                }.offset(x:phase==1 ? 296:278,y:phase==1 ? 142:224).opacity(phase==1 ? 1:0.001)
            }
        }
        .frame(width:652,height:284,alignment:.topLeading)
        .task {
            guard !reduce else{return}
            while !Task.isCancelled {
                phase=0;try? await Task.sleep(for:.seconds(0.9))
                withAnimation(.spring(duration:0.95,bounce:0.08)){phase=1};try? await Task.sleep(for:.seconds(1.05))
                withAnimation(.spring(duration:0.35,bounce:0.2)){phase=2};try? await Task.sleep(for:.seconds(0.45))
                withAnimation(.spring(duration:0.3,bounce:0.25)){phase=3};try? await Task.sleep(for:.seconds(2.6))
            }
        }
        .accessibilityElement(children:.ignore).accessibilityLabel("The Flick icon is dragged from a bar into the list in System Settings, and its switch turns on.")
    }
    private func other(_ width:CGFloat)->some View {
        HStack(spacing:9){
            RoundedRectangle(cornerRadius:5.5,style:.continuous).fill(.primary.opacity(0.13)).frame(width:22,height:22)
            Capsule().fill(.primary.opacity(0.14)).frame(width:width,height:7);Spacer();Switch(on:false)
        }.padding(.horizontal,9).frame(height:34)
    }
    struct Switch:View {
        let on:Bool
        var body:some View {
            Capsule().fill(on ? AnyShapeStyle(.tint):AnyShapeStyle(.primary.opacity(0.17))).frame(width:28,height:16)
                .overlay(alignment:on ? .trailing:.leading){Circle().fill(.white).padding(2).shadow(color:.black.opacity(0.2),radius:0.5,y:0.5)}
        }
    }
}

/// Speech becoming words.
struct HearingDrawing:View {
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var words=0
    @State private var line=0
    private let lines=["Open my photos","What’s this button for?","Write to Mum that I’m on my way"]
    var body:some View {
        VStack(spacing:22){
            TimelineView(.animation(minimumInterval:1/30,paused:reduce)){t in
                HStack(spacing:5){
                    ForEach(0..<17,id:\.self){i in Capsule().fill(.tint).frame(width:6,height:bar(i,t.date.timeIntervalSinceReferenceDate))}
                }.frame(height:82)
            }
            HStack(spacing:9){
                Image(systemName:"waveform").foregroundStyle(.mint).frame(width:20)
                Text(reduce ? lines[0]:lines[line].split(separator:" ").prefix(max(1,words)).joined(separator:" ")).font(.system(size:14,weight:.medium)).contentTransition(.identity)
            }.padding(.horizontal,16).frame(height:38).background(Color(white:0.13),in:Capsule()).foregroundStyle(.white)
        }
        .task {
            guard !reduce else{return}
            while !Task.isCancelled {
                for n in lines.indices {
                    line=n;words=1
                    for w in 1...lines[n].split(separator:" ").count {words=w;try? await Task.sleep(for:.milliseconds(230))}
                    try? await Task.sleep(for:.seconds(1.7));if Task.isCancelled {return}
                }
            }
        }
        .accessibilityElement(children:.ignore).accessibilityLabel("Speech turning into words")
    }
    private func bar(_ i:Int,_ time:Double)->CGFloat {
        let n=Double(i),far=1-abs(n-8)/9.5
        let wave:Double=reduce ? 0.62:0.5+0.5*sin(time*5.2+n*0.85)*cos(time*2.1+n*0.4)
        return 10+66*far*wave
    }
}

/// Everything the sign-in step can be doing.
struct SignInStage:View {
    @ObservedObject var s:Setup
    let trouble:String?
    @State private var code=""
    var body:some View {
        Paper(width:430,height:216){
            VStack(spacing:12){
                Image(nsImage:NSWorkspace.shared.icon(forFile:Bundle.main.bundlePath)).resizable().frame(width:54,height:54)
                    .overlay(alignment:.bottomTrailing){if s.passed {Image(systemName:"checkmark.circle.fill").font(.system(size:21,weight:.semibold)).symbolRenderingMode(.palette).foregroundStyle(Color.white,Color.green)}}
                if s.passed {say("You’re signed in","")}
                else if case .getting(let part,let left)=s.helper {
                    VStack(spacing:9){
                        HStack{Text("Getting Flick ready").fontWeight(.semibold);Spacer();Text("\(Int(part*100))%").fontWeight(.semibold).monospacedDigit().foregroundStyle(.tint)}.font(.system(size:14))
                        ProgressView(value:part).accessibilityLabel("Getting Flick ready")
                        Text(left).font(.callout).foregroundStyle(.secondary)
                    }.padding(.horizontal,40)
                } else if let trouble {say("That didn’t work",trouble)}
                else {
                    switch s.account.state {
                    case .signedOut(let note):say("One sign-in and you’re set",note.isEmpty ? "It opens in your browser. No account yet? You can make one there.":note)
                    case .waiting:
                        if let key=s.account.deviceCode {
                            Text("Enter this code on the ChatGPT page").font(.callout)
                            Text(key).font(.system(size:20,weight:.semibold,design:.monospaced)).textSelection(.enabled)
                        } else {
                            say("Sign in using your browser",s.claude ? "If Claude gives you a code, paste it here.":"Flick carries on by itself when you’re done.")
                        }
                        if s.claude {
                            HStack {
                                SecureField("Code from Claude",text:$code).onSubmit{submit()}
                                Button("Continue"){submit()}.disabled(code.isEmpty)
                            }.padding(.horizontal,32).onDisappear{code=""}
                        }
                    default:VStack(spacing:9){Text(s.account.state == .opening ? "Opening the page…":"Almost ready…").font(.system(size:15,weight:.semibold));ProgressView().controlSize(.small)}
                    }
                }
                if !s.passed {
                    Button(s.claude ? "Use ChatGPT instead":"Use Claude instead"){s.switchProvider()}
                        .buttonStyle(.plain).font(.system(size:12.5,weight:.medium)).foregroundStyle(.tint)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }
    }
    private func submit(){s.account.submit(code);code=""}
    private func say(_ title:String,_ about:String)->some View {
        VStack(spacing:4){
            Text(title).font(.system(size:16,weight:.semibold))
            if !about.isEmpty {Text(about).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal:false,vertical:true)}
        }.padding(.horizontal,24)
    }
}

/// Where the main button is on the screen: the bar sets off from there.
private struct WindowSpot:NSViewRepresentable {
    let found:(CGRect)->Void
    final class Spot:NSView {
        var found:(CGRect)->Void={_ in}
        override func viewDidMoveToWindow(){tell();NotificationCenter.default.addObserver(self,selector:#selector(tell),name:NSWindow.didMoveNotification,object:window)}
        @objc func tell(){
            guard let f=window?.frame else{return}
            DispatchQueue.main.async {self.found(CGRect(x:f.maxX-34-180,y:f.minY+26,width:180,height:32))}
        }
        deinit {NotificationCenter.default.removeObserver(self)}
    }
    func makeNSView(context:Context)->Spot {let v=Spot();v.found=found;return v}
    func updateNSView(_ v:Spot,context:Context){}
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
    @objc func welcomeGuide(){openGuide()}
    /// Opens where it was left, or at the one thing that is needed.
    func openGuide(at stop:Stop?=nil,renew:Bool=false){
        let s=Setup.shared
        if welcome==nil {
            let w=NSWindow(contentRect:NSRect(origin:.zero,size:Welcome.size),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
            w.title="Welcome to Flick";w.titleVisibility = .hidden;w.titlebarAppearsTransparent=true;w.isMovableByWindowBackground=true
            w.standardWindowButton(.miniaturizeButton)?.isHidden=true;w.standardWindowButton(.zoomButton)?.isHidden=true
            w.isReleasedWhenClosed=false;w.delegate=self
            welcome=w
        }
        guard let w=welcome else{return}
        s.leave={[weak w] in
            NSAnimationContext.runAnimationGroup({$0.duration=NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0:0.25;w?.animator().alphaValue=0}){w?.orderOut(nil)}
        }
        s.comeBack={[weak w] in
            guard let w else{return}
            w.alphaValue=1;NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil);w.orderFrontRegardless()
        }
        s.seen={[weak w] in w?.occlusionState.contains(.visible) == true}
        s.open(claude:a.claude,local:a.local,at:stop,renew:renew)
        w.contentView=NSHostingView(rootView:Welcome(a:a))
        w.alphaValue=1;w.center();s.comeBack()
    }
    func closeWelcome(){welcome?.close()}
    func windowWillClose(_ note:Notification){
        guard note.object as? NSWindow===welcome else{return}
        if Setup.shared.stop == .ready {Setup.shared.finish()}
        Setup.shared.close();welcome?.contentView=nil
        // The model or sign-in may have changed while the guide was open.
        a.offered=Model.offered()
        if !a.busy && !a.conversation {a.boot()}
    }
}
