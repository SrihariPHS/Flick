import AppKit
import SwiftUI

// What the app does for Flick's own tools: the live line, Undo, saved details, and the clock behind routines.
// The tools themselves are the Python files beside the app. Nothing runs until there is something to do.

/// Runs one short request with Flick's Python, off the main thread.
enum Desk {
    static func run(_ args:[String],input:Data?=nil,then:@escaping([String:Any])->Void={_ in}){
        guard let script=Bundle.main.path(forResource:"desk",ofType:"py") else{then(["error":"Part of Flick is missing."]);return}
        let p=Process(),out=Pipe(),into=Pipe(),home=NSHomeDirectory()
        let python=Bundle.main.resourceURL?.appendingPathComponent("python/bin/python3").path ?? ""
        p.executableURL=URL(fileURLWithPath:FileManager.default.isExecutableFile(atPath:python) ? python:"/usr/bin/python3")
        p.arguments=[script]+args
        p.environment=["PATH":"/usr/bin:/bin:/usr/sbin:/sbin","HOME":home,"USER":NSUserName(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory(),"PYTHONDONTWRITEBYTECODE":"1"]
        p.standardOutput=out;p.standardInput=into;p.standardError=FileHandle.nullDevice
        DispatchQueue.global(qos:.utility).async {
            var found:[String:Any]=["error":"Flick couldn’t do that just now."]
            do {
                try p.run()
                _ = fcntl(into.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
                if let input {try? into.fileHandleForWriting.write(contentsOf:input)}
                try? into.fileHandleForWriting.close()
                let data=out.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit()
                if let object=try? JSONSerialization.jsonObject(with:data) as? [String:Any] {found=object}
            } catch {}
            DispatchQueue.main.async {then(found)}
        }
    }
}

extension Agent {
    /// How long a line stays before the next one may replace it. Steps can pass faster than anyone reads.
    static let dwell=0.65
    /// Show what is happening now. The first line shows at once, and when several follow quickly the newest wins.
    func say(_ line:String){
        let line=line.trimmingCharacters(in:.whitespacesAndNewlines)
        nextDoing=line
        let wait=doingSince.addingTimeInterval(Self.dwell).timeIntervalSinceNow
        guard wait>0,!doing.isEmpty else{turnLine();return}
        guard !doingWaits else{return}
        doingWaits=true
        DispatchQueue.main.asyncAfter(deadline:.now()+wait){[weak self] in self?.doingWaits=false;self?.turnLine()}
    }
    private func turnLine(){
        guard doing != nextDoing else{return}
        doing=busy ? nextDoing:"";doingSince=Date()
        guard !doing.isEmpty,NSWorkspace.shared.isVoiceOverEnabled,case let pill=controller.pill,pill.isVisible else{return}
        NSAccessibility.post(element:pill,notification:.announcementRequested,userInfo:[.announcement:doing,.priority:NSAccessibilityPriorityLevel.low.rawValue])
    }
    func clearLine(){nextDoing="";doing="";doingSince = .distantPast}

    /// Put back what Flick changed last. It needs no model and works while offline.
    func takeBack(){
        guard !undoable.isEmpty,!underwayBesidesCall else{return}
        undoable="";question="Undo";busy=true;clearLine();say("Putting it back");started=Date();hadTool=false;outcome="";answer="";folded=false
        let ticket=generation
        Desk.run(["undo"]){[weak self] found in
            guard let self,self.generation==ticket else{return}
            self.busy=false;self.clearLine();let ok=found["ok"] as? Bool==true
            self.outcome=ok ? "verified":"blocked";self.answer=found["said"] as? String ?? found["error"] as? String ?? "That couldn’t be undone."
            self.history=String((self.history+"\nUser: undo that\nAssistant (\(self.outcome)): "+self.answer).suffix(8000))
            self.record(self.outcome);self.unread=true;controller.finished(self);self.presentCallResult()
        }
    }
    var underwayBesidesCall:Bool {working || paused || !accessMessage.isEmpty}
    /// Something a tool asks the app to do, because the app owns it.
    func host(_ request:[String:Any]){
        guard let id=request["id"],let input else{return}
        var result:[String:Any]=["ok":false,"said":"Flick can’t do that."]
        if request["do"] as? String=="remember",let text=request["text"] as? String {
            if privateMode {result["said"]="Private mode is on, so nothing is saved."}
            else if !durable(text) {result["said"]="That looks private or temporary, so it was not kept. Keep notes short and general."}
            else {
                addFact(text,scope:request["scope"] as? String ?? "Everywhere",kind:"Preference")
                let kept=memoryError.isEmpty && book.facts.contains{$0.text==text};lastLearned=nil;memoryNotice=""
                result=["ok":kept,"said":kept ? text:memoryError]
            }
        }
        if request["do"] as? String=="watch" {
            let no=Watch.shared.start(for:self);result=["ok":no==nil,"said":no ?? ""]
        }
        guard let data=try? JSONSerialization.data(withJSONObject:["hosted":id,"result":result]) else{return}
        pipe.async {try? input.fileHandleForWriting.write(contentsOf:data+Data([10]))}
    }
}

/// Runs routines on time. It sleeps until the next one is due, and does nothing at all when there are none.
final class Clockwork:ObservableObject {
    struct Routine:Identifiable {let id,name,when,about,last:String,paused,trouble:Bool}
    struct Result {let name,said,request:String,ok:Bool}
    static let shared=Clockwork()
    @Published private(set) var routines=[Routine]()
    @Published private(set) var loaded=false
    private var timer:DispatchSourceTimer?,watches=[String:DispatchSourceFileSystemObject](),stamp:Date?,checking=Set<String>(),waiting=[Result](),started=false
    static var file:URL {FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick/routines.json")}

    func start(){
        guard !started else{return};started=true
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main){[weak self] _ in self?.wake()}
        // The clock can also jump, as when you land somewhere else.
        NotificationCenter.default.addObserver(forName:.NSSystemClockDidChange,object:nil,queue:.main){[weak self] _ in self?.wake()}
        wake()
    }
    /// Look again only if a routine was added or changed since.
    func refresh(){
        let now=(try? FileManager.default.attributesOfItem(atPath:Self.file.path))?[.modificationDate] as? Date
        if now != stamp {ask(["list"])}
        deliver()
    }
    private func wake(){if FileManager.default.fileExists(atPath:Self.file.path) {ask(["due"])} else {loaded=true}}
    func pause(_ r:Routine){ask([r.paused ? "resume":"pause",r.id])}
    func remove(_ r:Routine){ask(["remove",r.id])}
    private func ask(_ args:[String],input:Data?=nil){
        Desk.run(["routines"]+args,input:input){[weak self] found in self?.take(found)}
    }
    private func take(_ found:[String:Any]){
        loaded=true
        // Try again later rather than let a routine go quiet for good.
        guard found["error"]==nil else{DispatchQueue.main.asyncAfter(deadline:.now()+300){[weak self] in self?.wake()};return}
        stamp=(try? FileManager.default.attributesOfItem(atPath:Self.file.path))?[.modificationDate] as? Date
        routines=(found["routines"] as? [[String:Any]] ?? []).map{Routine(id:$0["id"] as? String ?? "",name:$0["name"] as? String ?? "",when:$0["when"] as? String ?? "",about:$0["about"] as? String ?? "",last:$0["last"] as? String ?? "",paused:$0["paused"] as? Bool ?? false,trouble:$0["trouble"] as? Bool ?? false)}
        for ran in found["ran"] as? [[String:Any]] ?? [] {
            waiting.append(Result(name:ran["name"] as? String ?? "",said:ran["said"] as? String ?? "",request:ran["request"] as? String ?? "",ok:ran["ok"] as? Bool ?? false))
        }
        timer?.cancel();timer=nil
        if let next=found["next"] as? Double {
            let t=DispatchSource.makeTimerSource(queue:.main)
            // Wall time, so a Mac that slept through it runs it on waking.
            t.schedule(wallDeadline:.now()+max(1,next-Date().timeIntervalSince1970+0.5),leeway:.seconds(1))
            t.setEventHandler{[weak self] in self?.wake()};t.resume();timer=t
        }
        watch(Set(found["folders"] as? [String] ?? []));deliver()
    }
    private func watch(_ folders:Set<String>){
        for (folder,source) in watches where !folders.contains(folder) {source.cancel();watches[folder]=nil}
        for folder in folders where watches[folder]==nil {
            let fd=open(folder,O_EVTONLY);guard fd>=0 else{continue}
            let s=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:.write,queue:.main)
            s.setEventHandler{[weak self] in self?.stirred(folder)};s.setCancelHandler{close(fd)};s.resume();watches[folder]=s
        }
    }
    /// A download arrives in pieces, so give it a moment, and look once more for a slow one.
    private func stirred(_ folder:String){
        guard checking.insert(folder).inserted else{return}
        for wait in [2.0,12.0] {
            DispatchQueue.main.asyncAfter(deadline:.now()+wait){[weak self] in
                guard let self else{return}
                if wait==2 {self.checking.remove(folder)}
                let since=Date().addingTimeInterval(-90),root=URL(fileURLWithPath:folder)
                let names=((try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[.attributeModificationDateKey],options:.skipsHiddenFiles)) ?? []).filter{
                    ((try? $0.resourceValues(forKeys:[.attributeModificationDateKey]))?.attributeModificationDate ?? .distantPast)>since}.map(\.lastPathComponent)
                if !names.isEmpty,let data=try? JSONSerialization.data(withJSONObject:names) {self.ask(["arrived",folder],input:data)}
            }
        }
    }
    /// Say what happened, or start what was asked for, as soon as the pill is free. It never interrupts you.
    private func deliver(){
        guard !waiting.isEmpty,case let a=controller.a,!a.underway,a.draft.isEmpty,!a.hasContext,a.ready else{return}
        let one=waiting.removeFirst()
        if one.request.isEmpty {
            a.question=one.name;a.answer=one.said;a.outcome=one.ok ? "verified":"blocked";a.failed=false;a.started=Date();a.record(a.outcome);a.unread=true
            controller.finished(a)
        } else {
            a.draft=one.request;a.submit();a.note(one.name)
        }
        if !waiting.isEmpty {DispatchQueue.main.asyncAfter(deadline:.now()+20){[weak self] in self?.deliver()}}
    }
}

struct RoutineSettings:View {
    @ObservedObject var clock=Clockwork.shared
    var body:some View {
        Group {
            if clock.routines.isEmpty {
                ContentUnavailableView("No routines yet",systemImage:"repeat",description:Text("Ask Flick to do something, then say “Do this every Friday at 5”. Or say “Remind me on Monday at 9 to call the school”."))
            } else {
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:0){
                        ForEach(clock.routines){r in
                            HStack(alignment:.top,spacing:12){
                                VStack(alignment:.leading,spacing:4){
                                    Text(r.name).font(.system(size:14,weight:.semibold))
                                    Text(r.when).font(.system(size:13))
                                    Text(r.about).font(.system(size:12)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)
                                    if !r.last.isEmpty {
                                        Label("Last time: "+r.last,systemImage:r.trouble ? "exclamationmark.triangle":"checkmark").font(.system(size:12)).foregroundStyle(r.trouble ? AnyShapeStyle(.orange):AnyShapeStyle(Pill.quiet)).lineLimit(3)
                                    }
                                }
                                Spacer(minLength:0)
                                Toggle(r.name,isOn:Binding(get:{!r.paused},set:{_ in clock.pause(r)})).labelsHidden().toggleStyle(.switch).controlSize(.small).help(r.paused ? "Turn on":"Pause")
                                Button {clock.remove(r)} label:{Image(systemName:"trash")}.help("Remove").accessibilityLabel("Remove "+r.name)
                            }.controlSize(.small).padding(.vertical,10).opacity(r.paused ? 0.6:1)
                            Divider().opacity(0.6)
                        }
                    }.padding(.trailing,8)
                }.scrollBounceBehavior(.basedOnSize)
            }
        }.onAppear{clock.refresh()}
    }
}

/// Details for forms. They show as dots until you point at one, and never leave this Mac from here.
struct DetailSettings:View {
    struct Detail:Identifiable {let name,value:String;var id:String {name}}
    @State private var details=[Detail]()
    @State private var name=""
    @State private var value=""
    @State private var trouble=""
    @State private var open=false
    @State private var shown:String?
    static let usual=["full name","phone","email","address","date of birth"]
    var body:some View {
        DisclosureGroup(isExpanded:$open){
            VStack(alignment:.leading,spacing:8){
                Text("Flick fills these into forms when you ask. They are encrypted on this Mac, and the AI model is only told which ones exist. Once a detail is on a page, a picture of that page can show it.")
                    .font(.system(size:12)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)
                ForEach(details){d in
                    HStack(spacing:10){
                        Text(d.name.prefix(1).uppercased()+d.name.dropFirst()).font(.system(size:13,weight:.medium)).frame(width:110,alignment:.leading)
                        Text(shown==d.name ? d.value:String(repeating:"•",count:min(12,d.value.count))).font(.system(size:13)).lineLimit(1).truncationMode(.tail).foregroundStyle(shown==d.name ? .primary:.secondary)
                            .accessibilityLabel(shown==d.name ? d.value:"Hidden")
                        Spacer(minLength:0)
                        Button(shown==d.name ? "Hide":"Show"){shown=shown==d.name ? nil:d.name}
                        Button {ask(["remove",d.name])} label:{Image(systemName:"trash")}.accessibilityLabel("Remove "+d.name)
                    }.controlSize(.small)
                }
                HStack(spacing:8){
                    TextField("Detail",text:$name).frame(width:120)
                    TextField("Value",text:$value).onSubmit(save)
                    Button("Save",action:save).disabled(name.trimmingCharacters(in:.whitespaces).isEmpty || value.trimmingCharacters(in:.whitespaces).isEmpty)
                }.textFieldStyle(.roundedBorder).controlSize(.small)
                let left=Self.usual.filter{u in !details.contains{$0.name==u}}
                if !left.isEmpty,name.isEmpty {
                    HStack(spacing:6){ForEach(left,id:\.self){u in Button(u.prefix(1).uppercased()+u.dropFirst()){name=u}.controlSize(.mini)}}
                }
                if !trouble.isEmpty {Text(trouble).font(.system(size:12)).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)}
            }.padding(.top,8)
        } label:{Text("Your details for forms").font(.system(size:13,weight:.semibold))}
        .onChange(of:open){_,now in if now {ask(["list"])} else {shown=nil;details=[]}}
    }
    private func save(){
        guard let data=value.data(using:.utf8),!name.isEmpty,!value.isEmpty else{return}
        ask(["set",name],input:data){name="";value=""}
    }
    private func ask(_ args:[String],input:Data?=nil,then:@escaping()->Void={}){
        Desk.run(["details"]+args,input:input){found in
            trouble=found["error"] as? String ?? ""
            guard trouble.isEmpty else{return}
            details=(found["details"] as? [[String:String]] ?? []).map{Detail(name:$0["name"] ?? "",value:$0["value"] ?? "")};then()
        }
    }
}
