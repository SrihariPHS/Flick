import AppKit
import SwiftUI

// What the app does for Flick's own tools: the live line, Undo, saved details, and what they taught it.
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
        func reply(_ result:[String:Any]){
            guard let data=try? JSONSerialization.data(withJSONObject:["hosted":id,"result":result]) else{return}
            pipe.async {try? input.fileHandleForWriting.write(contentsOf:data+Data([10]))}
        }
        if request["do"] as? String=="lookout" {
            func q(_ key:String)->String {request[key] as? String ?? ""}
            Lookout.shared.start(for:self,.init(app:q("app"),words:q("words"),say:q("say"),next:q("next"),gone:request["gone"] as? Bool ?? false)){no in reply(["ok":no==nil,"said":no ?? ""])}
            return
        }
        reply(result)
    }
}

/// What they taught Flick: each one by name, what it does, and a way to forget it. Nothing here runs by itself.
struct TaughtSettings:View {
    struct Taught:Identifiable {let id,name,about:String}
    @State private var rows=[Taught]()
    @State private var open=false
    @State private var loaded=false
    @State private var trouble=""
    var body:some View {
        DisclosureGroup(isExpanded:$open){
            VStack(alignment:.leading,spacing:8){
                if rows.isEmpty && loaded {
                    Text("Say “Watch me do this”, do it once, and press Done. Then ask for it by name.").font(.system(size:12)).foregroundStyle(Pill.quiet)
                }
                ForEach(rows){r in
                    HStack(alignment:.top,spacing:10){
                        VStack(alignment:.leading,spacing:3){
                            Text(r.name).font(.system(size:13,weight:.medium))
                            Text(r.about).font(.system(size:12)).foregroundStyle(Pill.quiet).lineLimit(4).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        }
                        Spacer(minLength:0)
                        Button {ask(["forget",r.id])} label:{Image(systemName:"trash")}.help("Forget this").accessibilityLabel("Forget "+r.name)
                    }.controlSize(.small)
                }
                if !trouble.isEmpty {Text(trouble).font(.system(size:12)).foregroundStyle(.orange)}
            }.padding(.top,8).frame(maxWidth:.infinity,alignment:.leading)
        } label:{Text("What you taught Flick").font(.system(size:13,weight:.semibold))}
        .onChange(of:open){_,now in if now {ask(["list"])}}
    }
    private func ask(_ args:[String]){
        Desk.run(["taught"]+args){found in
            trouble=found["error"] as? String ?? "";guard trouble.isEmpty else{return}
            loaded=true;rows=(found["taught"] as? [[String:Any]] ?? []).map{Taught(id:$0["id"] as? String ?? "",name:$0["name"] as? String ?? "",about:$0["about"] as? String ?? "")}
        }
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
