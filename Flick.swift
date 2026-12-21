import Combine
import SwiftUI
import AppKit
import Carbon
import AVFoundation

let levels = ["low","medium","high","xhigh","max"]
let names = ["Low","Medium","High","Extra high","Max"]
let defaults = UserDefaults.standard
/// What runs when nothing is chosen here: Terra where this sign-in offers it, otherwise the CLI's own default.
let standardClaude=false
let standardModel:(id:String,fast:Bool)=Model.offered().contains{$0.id=="gpt-6.1-terra"} ? ("gpt-6.1-terra",true):("",false)
struct Model:Identifiable,Hashable {
    static let claude=[Model(id:"sonnet",name:"Sonnet",about:"Quick to start and strong at using the screen."),
                       Model(id:"opus",name:"Opus",about:"Best for hard, long tasks. Slower."),
                       Model(id:"haiku",name:"Haiku",about:"Lightest. For simple steps.")]
    let id:String,name:String,about:String
    /// The provider says its fast tier counts for more.
    var costly=false
    /// The models this Codex sign-in offers, as the CLI last saved them.
    static func offered()->[Model] {
        let url=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex/models_cache.json")
        guard let data=try? Data(contentsOf:url),let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let rows=root["models"] as? [[String:Any]] else{return []}
        return rows.filter{$0["visibility"] as? String=="list"}.compactMap{row in
            guard let id=row["slug"] as? String else{return nil}
            let tiers=row["service_tiers"] as? [[String:Any]] ?? []
            let costly=tiers.contains{$0["id"] as? String=="priority" && ($0["description"] as? String ?? "").localizedCaseInsensitiveContains("usage")}
            return Model(id:id,name:short(id),about:row["description"] as? String ?? "",costly:costly)
        }
    }
    static func short(_ id:String)->String {
        id.replacingOccurrences(of:"gpt-",with:"").split(separator:"-").map{$0.first?.isNumber==true ? String($0):$0.capitalized}.joined(separator:" ")
    }
}
class Panel:NSPanel { override var canBecomeKey:Bool { true } }

// Only the bottom of this transparent host contains the card. clampComposer
// constrains the visible card, including when its answer grows.
final class ComposerPanel:Panel {
    override func constrainFrameRect(_ frameRect:NSRect,to screen:NSScreen?)->NSRect {frameRect}
}
class Agent:ObservableObject {
    @Published var draft=""; @Published var answer=""; @Published var question=""; @Published var status=""; @Published var focus=""
    @Published var busy=false; @Published var listening=false; @Published var ready=false; @Published var settings=false
    @Published var effort=defaults.double(forKey:"effort") { didSet { defaults.set(effort,forKey:"effort") } }
    @Published var notes=defaults.string(forKey:"notes") ?? "" { didSet { defaults.set(notes,forKey:"notes") } }
    @Published var claude=defaults.object(forKey:"claude") as? Bool ?? standardClaude {didSet{defaults.set(claude,forKey:"claude")}}
    @Published var claudeModel=defaults.string(forKey:"claudeModel") ?? "sonnet" {didSet{defaults.set(claudeModel,forKey:"claudeModel")}}
    /// Empty and nil mean "whatever Flick or models.json is set to".
    @Published var model=defaults.string(forKey:"model") ?? "" {didSet{defaults.set(model,forKey:"model")}}
    @Published var fast=defaults.object(forKey:"fast") as? Bool {didSet{defaults.set(fast,forKey:"fast")}}
    @Published var offered=Model.offered()
    var fileModel:[String:String] {
        let url=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick/models.json")
        return (try? Data(contentsOf:url)).flatMap{try? JSONDecoder().decode([String:String].self,from:$0)} ?? ["model":standardModel.id,"serviceTier":standardModel.fast ? "priority":""]
    }
    var runningModel:String {model.isEmpty ? fileModel["model"] ?? "":model}
    var runningFast:Bool {fast ?? (fileModel["serviceTier"]=="priority")}
    var engineName:String {
        if claude {return (Model.claude.first{$0.id==claudeModel}?.name ?? "Claude")+" · "+names[Int(effort)]}
        return (runningModel.isEmpty ? "Codex":Model.short(runningModel))+(runningFast ? " · Fast · ":" · ")+names[Int(effort)]
    }
    @Published var ticket=0
    @Published var conversation=false
    @Published var preparing=false
    @Published var failed=false
    var updatingMeter=false
    @Published var level=0.0
    @Published var muted=false
    @Published var callStarted=Date()
    @Published var book=Book()
    @Published var project=""
    @Published var pinned=""
    @Published var lastLearned:UUID?
    @Published var queue=[String]()
    @Published var trail=[String]()
    @Published var privateMode=false
    @Published var reviewOnly=false
    @Published var adaptive=defaults.object(forKey:"adaptive") as? Bool ?? true {didSet{defaults.set(adaptive,forKey:"adaptive")}}
    @Published var pointing=true
    @Published var yieldControl=defaults.bool(forKey:"yieldControl") {didSet{defaults.set(yieldControl,forKey:"yieldControl")}}
    @Published var paused=false
    @Published var checkpoint=""
    /// Work stopped by a spent allowance. It outlives the attempts that fail after it.
    var shelf=""
    @Published var watchURL:URL?
    @Published var watchNotice=false
    var liveField:LiveField?
    var chatClick:Any?
    var pendingWords=""
    var chatTicket=0
    @Published var mode="Talk" {didSet{
        if mode != "Choose chat",let monitor=chatClick {NSEvent.removeMonitor(monitor);chatClick=nil}
        if mode != "Dictating" {liveField=nil}
        if mode != "Choose chat" && mode != "Dictating" {pendingWords=""}
    }}
    @Published var held=""
    @Published var waitingPhrase="" {didSet{waitingSince=Date()}}
    var waitingSince=Date.distantPast
    /// One message at a time, so two long writes can never mix.
    let pipe=DispatchQueue(label:"Flick.pipe")
    var pointer=CGPoint.zero,pointerEnd=CGPoint.zero
    var lastGesture:Quick?,lastGestureAt=Date.distantPast
    var watchStamp=""
    var bookLocked=false
    var hadTool=false
    var addressedUntil=Date.distantPast
    /// The request as the person put it, before any saved meaning was applied.
    var ownWords=""
    var firstApp=""
    var lastTool=Date.distantPast
    var permissionID:Int?
    @Published var outcome=""
    @Published var unread=false
    @Published var lessons=defaults.stringArray(forKey:"lessons") ?? [] {
        didSet {defaults.set(lessons,forKey:"lessons")}
    }
    @Published var learn=defaults.object(forKey:"learn") as? Bool ?? true {
        didSet {defaults.set(learn,forKey:"learn")}
    }
    var panelHeight:CGFloat=97
    @Published var hearing=false
    var recognizer=Parakeet()
    let speechQueue=DispatchQueue(label:"Flick.Parakeet",qos:.userInitiated)
    var tapInstalled=false
    var lastBuffer=Date(),lastSignal=Date()
    @Published var quickRunning=false
    var quickID=0,quickQueue=[Quick](),quickTarget:String?
    var voiceBacklog=[String]()
    var callLaunch:CallLaunch?
    var pendingSpeech:String?
    @Published var inline=false
    var preparedURLs=[String:URL]()
    var setupCandidate=[Quick]()
    var phraseStarted=Date.distantPast
    @Published var earlyOpen=defaults.object(forKey:"earlyOpen") as? Bool ?? true {didSet{defaults.set(earlyOpen,forKey:"earlyOpen")}}
    @Published var largeSpeech=defaults.object(forKey:"largeSpeech") as? Bool ?? true{didSet{defaults.set(largeSpeech,forKey:"largeSpeech")}}
    @Published var caption=""
    @Published var micWarning=""
    var micTest=false
    var bufferCount=0
    var maximumLevel=0.0
    var updates=""
    var notePanel:NSPanel?
    @Published var replyText=""
    @Published var replyHeld=false
    @Published var libraryTab=0
    @Published var sentFacts=Set<UUID>()
    @Published var memoryError=""
    @Published var memoryNotice=""
    var replyID=0

    @Published var pillVisible=false
    @Published var started=Date()
    @Published var presented=false
    @Published var autoTuck=defaults.object(forKey:"autoTuck") as? Bool ?? true {didSet{defaults.set(autoTuck,forKey:"autoTuck")}}
    @Published var imageURL:URL?
    @Published var excerpt=""
    @Published var hint=""
    @Published var attachmentName=""
    @Published var accessMessage="" {didSet{if !accessMessage.isEmpty && oldValue.isEmpty {accessShown=Date()}}}
    var accessShown=Date.distantPast
    var accessID:Any? {didSet{if accessID == nil {permissionKey=nil;pendingSend=false;consequenceKey=nil}}}
    var permissionKey:String?
    /// What an Allow on the consequential step showing now is remembered as: that kind of
    /// step in that app, and whether beyond this task. See `consequenceMemory`.
    var consequenceKey:(key:String,lasting:Bool)?
    /// Deletes and payments allowed during this task. The next task asks again.
    var taskApprovals=Set<String>()
    var pendingSend=false
    static func directSendKey(app:String,bundle:String?)->String? {
        guard !app.isEmpty,let bundle,!bundle.isEmpty else{return nil}
        return "spoken-send|"+bundle+"|"+app
    }
    func allowsDirectSend(_ words:String,app:String,bundle:String?)->Bool {
        guard conversation,!muted,!busy,!paused,!reviewOnly,!quickRunning,!pending,
              !hasContext,pinned.isEmpty,mode=="Talk",!videoMode,room != .noisy,
              matches(words,#"^(?:please )?send (?:it|this|that|the message|the email)(?: now| please)?$"#) else{return false}
        return remembers(Self.directSendKey(app:app,bundle:bundle))
    }
    var sendConsent:(app:String,expires:Date)?
    func consumeSendConsent(_ event:[String:Any],front:String)->Bool {
        defer {sendConsent=nil}
        guard let consent=sendConsent,consent.expires>Date(),conversation,!muted,!paused,!pending,!reviewOnly,
              !front.isEmpty,front==consent.app,event["actionApp"] as? String==front else{return false}
        return Agent.isSendPrompt(event)
    }
    static func permissionScope(_ event:[String:Any])->String? {
        guard event["confirm"] == nil,let app=event["permissionApp"] as? String,
              !app.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,app != "your Mac",
              let tool=event["permissionTool"] as? String,
              ["state","act","screenshot","menu","open","apps"].contains(tool) else{return nil}
        return tool+"|"+app
    }
    /// Sends, submits and posts are remembered for the app, so a long task doesn't stop on
    /// each one. Deletes and payments only for the rest of the task. Bets, uninstalling and
    /// turning protection off ask every time.
    static func consequenceMemory(label:String,app:String)->(key:String,lasting:Bool)? {
        let app=app.trimmingCharacters(in:.whitespacesAndNewlines).lowercased()
        let l=label.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !app.isEmpty,!l.isEmpty,app != "your mac" else{return nil}
        let lead=#"^(?:yes,? |ok,? |confirm,? |permanently )?"#
        let kinds:[(String,String,Bool)]=[
            ("send",lead+#"(?:send|reply all|forward)\b|^press (?:return|enter|command-return)(?: to send)?$"#,true),
            ("submit",lead+#"submit\b"#,true),
            ("post",lead+#"(?:publish|post)\b"#,true),
            ("delete",lead+#"(?:delete|erase|remove|discard|don[’']t save|move .{0,60}\b(?:trash|bin)\b|empty .{0,20}\b(?:trash|bin)\b)\b"#,false),
            ("spend",lead+#"(?:pay|buy|purchase|place (?:your )?order|transfer)\b"#,false)]
        guard let kind=kinds.first(where:{matches(l,$0.1)}) else{return nil}
        return ("allow|"+kind.0+"|"+app,kind.2)
    }
    /// The bridge's `foreground.sending`: did the request ask for something to go out?
    static func sendingAsked(_ words:String)->Bool {
        if matches(words,#"\b(?:don[’']?t|do not|not|never|without|before|no)\s+(?:\w+\s+){0,2}?(?:send|submit|publish|post)(?:ing)?\b"#) {return false}
        if matches(words,#"\b(?:send|submit|publish|post)(?:ing)?\b"#) {return true}
        let asked=matches(words,#"(?<!this )(?<!that )(?<!the )(?<!my )(?<!an )(?<!a )(?<!your )(?<!last )(?<!new )(?<!open )(?<!read )(?<!of )\b(?:message|text|e-?mail|tell|ask)\s+(?!chat|thread|app|from|window|list|box|field|on\b|in\b|is\b|and\b|that\b|it\b)\w|\b(?:reply|respond)\b|\b(?:start|begin|create|make|launch|kick off)\b.{0,30}\b(?:thread|chat|agent)\b|\bprompt\b"#)
        return asked && !(matches(words,#"\b(?:draft|compose|prepare|write)\b"#) && !matches(words,#"\b(?:thread|chat|prompt|agent)\b"#))
    }
    func remembers(_ scope:String?)->Bool {
        guard let scope,!privateMode else{return false}
        return defaults.stringArray(forKey:"approvedAppOperations")?.contains(scope)==true
    }
    @Published var backgroundNext=false
    @Published var backgroundTurn=false
    private var inkAllowed=false
    private var watchdog:DispatchWorkItem?
    private var progressSequence=0
    @Published var waitingForProgress=false
    @Published var operationCount=0
    @Published var lastOperation=""
    @Published var operationFailed=false
    func cancelProgressCheck(){
        progressSequence+=1;watchdog?.cancel();watchdog=nil
        if waitingForProgress {waitingForProgress=false}
    }
    func expectProgress(after delay:TimeInterval=45){
        cancelProgressCheck()
        guard busy,accessID==nil else{return}
        let sequence=progressSequence
        DispatchQueue.main.asyncAfter(deadline:.now()+10){[weak self] in
            guard let self,self.progressSequence==sequence,self.busy,self.accessID==nil else{return}
            self.waitingForProgress=true
        }
        let check=DispatchWorkItem{[weak self] in
            guard let self,self.progressSequence==sequence,self.busy,self.accessID==nil else{return}
            let step=String(self.status.prefix(80))
            self.updates+="\nRecovery context: No response while "+step+". Use a different inspection tool. Inspect existing work first, never replay uncertain actions."
            self.pauseWork()
            self.answer="Paused after no response during “"+step+"”. Resume to check the current screen and continue."
            self.hint="No response · progress saved"
            self.event("No response during "+step)
            self.showReply("No response · paused. Press Play to resume.")
            self.saveRecent()
        }
        watchdog=check
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:check)
    }
    func answerAccess(_ allow:Bool,manual:Bool=true){
        guard let request=accessID,let input else{return}
        let scope=permissionKey,memory=consequenceKey
        accessID=nil;accessMessage="";expectProgress(after:30)
        do {
            let response:[String:Any]=["accessID":request,"allow":allow]
            let bytes=try JSONSerialization.data(withJSONObject:response)+Data([10])
            try pipe.sync {try input.fileHandleForWriting.write(contentsOf:bytes)}
            if manual && allow && !privateMode,let scope,!remembers(scope) {
                defaults.set((defaults.stringArray(forKey:"approvedAppOperations") ?? [])+[scope],forKey:"approvedAppOperations")
            }
            if manual && allow && !privateMode,let memory {
                if !memory.lasting {taskApprovals.insert(memory.key)}
                else if !remembers(memory.key) {
                    defaults.set((defaults.stringArray(forKey:"approvedAppOperations") ?? [])+[memory.key],forKey:"approvedAppOperations")
                }
            }
        } catch {boot()}
    }
    @Published var pending=false
    var pen:InkStream?
    /// Tell the bridge how many paths reached the board, once the last one is down.
    func reportInk(_ count:Int){
        pen=nil
        guard busy,let input else{return}
        do {try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:["inkComplete":count])+Data([10]))}
        catch {pauseWork()}
    }
    @Published var steerable=false
    var tempImages=[URL]()
    var icon:NSImage?
    @Published var remember=defaults.object(forKey:"rememberRecent") as? Bool ?? true {
        didSet {
            defaults.set(remember,forKey:"rememberRecent")
            guard remember != oldValue else{return};if !remember {
                book.samples=nil;book.browserEvidence=nil;book.choiceCounts=nil;clearRecent();book.entries=[];book.checkpoint="";book.target="";saveBook()
                let other=cache.deletingLastPathComponent().appendingPathComponent(claude ? "luna-recent.json":"sonnet-recent.json")
                if FileManager.default.fileExists(atPath:other.path) {do {try FileManager.default.removeItem(at:other)} catch {hint="Couldn’t remove the saved chat."}}
            }
        }
    }
    var activity=[String:String]()
    var nativeDecision:[String:String]?
    var recentAppActions=[String]()
    var history="", process:Process?, input:Pipe?, generation=0
    var engine=AVAudioEngine()
    var audioWatch=MicrophoneAudioWatch(timeout:3)
    var reconnects=0
    var connectionAttempts=0
    var fallbackInput=false
    var testingCall=false
    @Published var training:SpeakerTraining?
    @Published var trainingCount=0
    @Published var trainingNote=""
    @Published var hasVoiceProfile=FileManager.default.fileExists(atPath:SpeakerProfile.file.path)
    @Published var useVoiceProfile=defaults.bool(forKey:"useVoiceProfile") {didSet{defaults.set(useVoiceProfile,forKey:"useVoiceProfile")}}
    var testingRoom=false
    var roomStart=Date.distantPast
    var testDecoded=false
    var decoderSession:Int? // speechQueue only
    var releaseSpeech:DispatchWorkItem?
    var captureStarted=false
    var speechReady=false
    var signalSeen=false
    var recording=0
    func boot(connect:Bool=false){
        sendConsent=nil
        pendingSpeech=nil;inkAllowed=false;cancelProgressCheck();accessID=nil;accessMessage="";generation+=1;steerable=false;pending=false
        let id=generation
        if let p=process,p.isRunning { kill(-p.processIdentifier,SIGTERM);p.terminate() }
        process=nil;input=nil
        ready=true;busy=false;failed=false
        guard connect else{return}
        let p=Process(),i=Pipe(),o=Pipe()
        process=p;input=i
        let home=NSHomeDirectory()
        let work=URL(fileURLWithPath:home+"/Library/Application Support/Flick")
        try? FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        p.currentDirectoryURL=work
        p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
        p.arguments=[Bundle.main.path(forResource:"bridge",ofType:"py")!]
        p.environment=["PATH":home+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin","HOME":home,"USER":NSUserName(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory()]
        if claude {p.environment?["FLICK_CLAUDE"]=claudeModel;p.environment?["FLICK_EFFORT"]=levels[Int(effort)]}
        if !runningModel.isEmpty {p.environment?["FLICK_MODEL"]=runningModel}
        if fast != nil || runningFast {p.environment?["FLICK_TIER"]=runningFast ? "priority":"default"}
        p.standardInput=i;p.standardOutput=o;p.standardError=FileHandle.nullDevice
        do {try p.run()} catch {answer=error.localizedDescription;return}
        DispatchQueue.global().async {
            var buffer=Data()
            while true {
                let data=o.fileHandleForReading.availableData
                if data.isEmpty {break}
                buffer.append(data)
                while let n=buffer.firstIndex(of:10){
                    let line=buffer.prefix(upTo:n)
                    buffer.removeSubrange(...n)
                    guard let d=try? JSONSerialization.jsonObject(with:line) as? [String:Any] else {continue}
                    DispatchQueue.main.async {
                        guard self.generation==id else{return}
                        if let start=d["inkStart"] as? [String:Any],self.busy,self.inkAllowed,let pid=start["pid"] as? Int32,let title=start["title"] as? String,let rect=start["rect"] as? [Double] {
                            self.inkAllowed=false;self.steerable=false;self.status="Drawing";self.hadTool=true;self.expectProgress()
                            self.pen=InkStream(pid:pid,title:title,rect:rect)
                            return
                        }
                        if let line=d["inkStroke"] as? [[Double]],let pen=self.pen {self.expectProgress();pen.add(line,active:{self.generation==id && self.busy && !self.reviewOnly},report:self.reportInk);return}
                        if let total=d["inkEnd"] as? Int,let pen=self.pen {pen.finish(total,report:self.reportInk);return}
                        if let object=d["ink"],self.busy,self.inkAllowed {
                            self.inkAllowed=false;self.steerable=false
                            guard let data=try? JSONSerialization.data(withJSONObject:object),let plan=try? JSONDecoder().decode(InkPlan.self,from:data) else{self.pauseWork();return}
                            self.status="Drawing";self.hadTool=true;self.expectProgress()
                            plan.draw(active:{self.generation==id && self.busy && !self.reviewOnly}){count in
                                guard self.generation==id,self.busy,let input=self.input else{return}
                                do {try input.fileHandleForWriting.write(contentsOf:JSONSerialization.data(withJSONObject:["inkComplete":count])+Data([10]))}
                                catch {self.pauseWork()}
                            }
                            return
                        }
                        if d["clearAccess"] as? Bool == true {self.accessID=nil;self.accessMessage="";self.expectProgress(after:30)}
                        if let message=d["accessMessage"] as? String,let request=d["accessID"] {
                            self.cancelProgressCheck();self.accessID=request
                            self.permissionKey=Agent.permissionScope(d)
                            self.accessShown=Date()
                            self.pendingSend=Agent.isSendPrompt(d)
                            if self.pendingSend,let front=self.visibleFront,let name=front.localizedName,
                               name==d["actionApp"] as? String {
                                self.permissionKey=Agent.directSendKey(app:name,bundle:front.bundleIdentifier)
                            }
                            if d["confirm"] as? Bool == true,self.sendConsent != nil,
                               self.consumeSendConsent(d,front:self.visibleFront?.localizedName ?? "") {
                                self.answerAccess(true,manual:false);return
                            }
                            // An earlier Allow for this kind of step in this app. A send the request
                            // didn't ask for still asks, and private mode neither uses nor saves these.
                            if d["confirm"] as? Bool == true,!self.privateMode,
                               let label=d["actionLabel"] as? String,let app=d["actionApp"] as? String,
                               let memory=Agent.consequenceMemory(label:label,app:app),
                               !(matches(label,#"^(?:yes,? |ok,? |confirm,? )?(?:send|submit|publish|post|reply all|forward)\b"#) && !Agent.sendingAsked(self.question)) {
                                if self.remembers(memory.key) || self.taskApprovals.contains(memory.key) {
                                    self.answerAccess(true,manual:false);return
                                }
                                self.consequenceKey=memory
                            }
                            // Ordinary grants never authorize consequential steps.
                            if d["confirm"] == nil && (defaults.bool(forKey:"allowComputerUseApps") || self.remembers(self.permissionKey)) {
                                self.answerAccess(true,manual:false);return
                            }
                            self.accessMessage=message
                            if controller.shown {controller.hide()}
                            controller.presentActivity()
                        }
                        if let enabled=d["steerable"] as? Bool {self.steerable=enabled;if enabled {self.drainSpeech()}}
                        if d["steered"] != nil {
                            self.pending=false;self.pendingSpeech=nil
                            self.updates+="\nCorrection: "+self.draft
                            self.history=String((self.history+"\nUser update: "+self.draft).suffix(8000))
                            self.draft="";self.detach()
                            self.hint="Context added"
                            self.drainSpeech()
                            if self.autoTuck && self.busy {controller.hide(keepVoice:true)}
                            DispatchQueue.main.asyncAfter(deadline:.now()+1.8){if self.hint=="Context added" {self.hint=""}}
                        }
                        if d["rejected"] != nil {self.rejectUpdate()}
                        if d["ready"] != nil { self.ready=true }
                        if let box=d["target"] as? [Double],box.count==4 {Aim.shared.show(CGRect(x:box[0],y:box[1],width:box[2],height:box[3]),guidance:d["guidance"] as? Bool == true)}
                        if let operation=d["activity"] as? String,self.busy {
                            if d["mutating"] as? Bool == true {self.sendConsent=nil}
                            self.operationCount+=1;self.lastOperation=operation
                            self.operationFailed=d["ok"] as? Bool != true
                            self.status=self.operationFailed ? "Checking a problem":"Checking the result"
                            self.expectProgress()
                        }
                        if let s=d["status"] as? String {self.expectProgress(after:d["tool"] != nil ? 30:45);self.status=s;self.event(s);if d["tool"] != nil {self.hadTool=true;self.lastTool=Date()
                        }}
                        if let s=d["part"] as? String {self.expectProgress();self.answer=s}
                        if let s=(d["done"] ?? d["error"]) as? String {
                            self.sendConsent=nil;self.cancelProgressCheck();self.accessID=nil;self.accessMessage="";self.answer=s; self.busy=false;self.steerable=false;self.cleanImages()
                            self.failed=d["error"] != nil || (d["failed"] as? Bool == true)
                            self.outcome=d["outcome"] as? String ?? "reply"
                            if d["limit"] as? Bool == true {self.shelve();return}
                            if self.outcome=="ignored" {self.overheard();return}
                            self.shelf=""
                            let previousSite=self.activity["siteHost"]
                            if let state=d["activity"] as? [String:String] {self.activity=state}
                            if self.outcome=="planned" {self.activity["siteHost"]=previousSite}
                            if let plan=d["decision"] as? [String:String] {
                                if self.outcome=="planned" && plan["route"]=="windows" {self.acceptPlan(plan);return}
                                if self.outcome=="planned" {
                                    let saved=self.learnDecision(plan)
                                    self.outcome=saved ? "verified":"blocked"
                                    self.answer=saved ? "Saved. "+(plan["choice"] ?? ""):"I couldn’t save that preference."
                                } else if self.outcome=="verified" {self.learnDecision(plan)}
                                self.activity["outcome"]=self.outcome;self.activity["lastResult"]=self.answer
                            }
                            // A slider action or a model's estimate is not output-device evidence.
                            if matches(self.answer,#"(?i)\b(?:output volume|mac[’']?s? volume|system volume)\b.*[0-9]+%"#),
                               !self.reviewOnly,!self.backgroundTurn {
                                let result=OutputVolume.run(.read)
                                self.answer=result.0;self.outcome="reported"
                                self.activity["lastResult"]=self.answer;self.activity["outcome"]=self.outcome
                            }
                            if self.conversation && self.outcome=="ask" {self.addressedUntil=Date()+20}
                            self.finishCheck()
                            self.record(self.failed ? "error":self.outcome)
                            self.unread=true
                            controller.finished()
                            self.presentCallResult()
                            self.history=String((self.history+"\nAssistant ("+self.outcome+"): "+self.answer).suffix(8000))
                            self.saveRecent();self.drainSpeech()
                        }
                    }
                }
            }
            DispatchQueue.main.async {if self.generation==id { self.input=nil;self.process=nil;self.ready=true;self.busy=false;self.failed=true;self.cancelProgressCheck();if self.answer.isEmpty {self.answer="Disconnected. Start a new chat to retry."} }}
        }
    }
    func reset(){
        activity=[:];sentFacts=[];recentAppActions=[];clearCheckpoint();pinned="";queue=[];trail=[];held="";unread=false;outcome="";stopVoice();detach();cleanImages();clearRecent();history="";answer="";question="";draft="";settings=false;boot();ticket+=1
    }
    func send(modelOnly:Bool=false,spokenSend:Bool=false){
        sendConsent=nil
        if busy {voiceBacklog=[];hush();boot();cleanImages();answer="Stopped.";outcome="stopped";record("stopped");event("Stopped");history=String((history+"\nTask interrupted. Check current state before resuming.").suffix(8000));saveRecent();return}
        let text=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ready,!text.isEmpty || hasContext else{return}
        if !modelOnly {callLaunch=nil}
        let runBehind=Quick.backgroundRequested(text) || (inline && backgroundNext && !spokenSend) || (modelOnly && backgroundTurn)
        if !runBehind && !modelOnly && !hasContext && pinned.isEmpty && !reviewOnly && intercept(text) {return}
        if !runBehind && !modelOnly && !text.isEmpty && runQuick(text) {draft="";return}
        if input==nil {boot(connect:true)}
        guard process?.isRunning==true || (process==nil && input != nil) else {input=nil;answer="Couldn’t start the agent.";failed=true;return}
        let payload=requestText
        let kept=shelf;if paused {clearCheckpoint()};shelf=kept
        operationCount=0;lastOperation="";operationFailed=false;taskApprovals=[]
        lastTool = .distantPast;updates="";trail=[];hadTool=false;started=Date();firstApp=NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        event("Thinking")
        unread=false;outcome="";failed=false;settings=false;question=text.isEmpty ? attachmentName:text;draft="";answer="";busy=true;status="Thinking"
        expectProgress()
        backgroundTurn=runBehind;backgroundNext=false
        let foreground=visibleFront?.localizedName ?? focus
        if spokenSend && !modelOnly && !hasContext && pinned.isEmpty && !backgroundTurn && !reviewOnly && conversation && !muted {
            sendConsent=(foreground,Date()+45)
        }
        inkAllowed = foreground=="Freeform" && !backgroundTurn && !reviewOnly && !hasContext && pinned.isEmpty && AXIsProcessTrusted() && defaults.bool(forKey:"allowComputerUseApps")
        let chosen=Set(selectedFacts.map(\.id))
        defer {ownWords=""}
        let obj:[String:Any]=["utterance":text,"authority":ownWords.isEmpty || modelOnly ? text:ownWords,"points":runBehind ? []:points,"applications":Quick.aliases(in:text),"direct":!hasContext && pinned.isEmpty && UserDefaults.standard.bool(forKey:"allowComputerUseApps"),"background":runBehind,"activity":activity,"candidates":candidates,"context":hasContext || !pinned.isEmpty,"recovery":modelOnly,"canDraw":inkAllowed,"voice":conversation,"quiet":conversation && !reviewOnly && !wantsAnswer(text),"text":payload,"image":imageURL?.path ?? "","focus":foreground,"effort":levels[Int(effort)],"notes":memoryText,"adaptive":adaptive,"review":reviewOnly,"claude":claude,"history":history]
        do {
            let bytes=try JSONSerialization.data(withJSONObject:obj)+Data([10])
            if let channel=input,process != nil {
                let ticket=generation
                pipe.async {
                    do {try channel.fileHandleForWriting.write(contentsOf:bytes);DispatchQueue.main.async {if self.generation==ticket {self.sentFacts=chosen}}}
                    catch {DispatchQueue.main.async {if self.generation==ticket {self.boot();self.transportFailure(error.localizedDescription)}}}
                }
            } else {try input?.fileHandleForWriting.write(contentsOf:bytes);sentFacts=chosen}
            recentAppActions=[];history=String((history+"\nUser: "+question).suffix(8000));saveRecent();detach()}
        catch {busy=false;transportFailure(error.localizedDescription)}
    }

}
struct Tap:ButtonStyle {
    @Environment(\.accessibilityReduceMotion) var reduce
    /// Small icon buttons show their whole clickable area under the pointer.
    var lit=false
    func makeBody(configuration c:Configuration)->some View {
        Face(c:c,lit:lit,reduce:reduce)
    }
    struct Face:View {
        let c:Configuration,lit:Bool,reduce:Bool
        @State private var over=false
        @Environment(\.isEnabled) private var enabled
        var body:some View {
        c.label.contentShape(Rectangle())
            .background{if lit {RoundedRectangle(cornerRadius:8,style:.continuous).fill(.primary.opacity(over && enabled ? 0.13:0))}}
            .brightness(!lit && over && enabled ? 0.06:0)
            .onHover{over=$0}.animation(.easeOut(duration:0.12),value:over)
           .scaleEffect(c.isPressed && !reduce ? 0.9 : 1).opacity(c.isPressed ? 0.68 : 1).animation(reduce ? nil : .spring(duration:0.23,bounce:0.23),value:c.isPressed)
        }
    }
}
struct ComposerGrip:NSViewRepresentable {
    final class Grip:NSView {
        var offset=NSPoint.zero
        var dragging=false
        func place(reset:Bool){
            if window is ActivityPanel {controller.placeActivity(save:!reset,reset:reset)}
            else {controller.placeComposer(save:!reset,reset:reset)}
        }
        override var mouseDownCanMoveWindow:Bool { false }
        override func acceptsFirstMouse(for event:NSEvent?)->Bool { true }
        override func resetCursorRects(){addCursorRect(bounds,cursor:.openHand)}
        override func mouseDown(with event:NSEvent){
            offset=event.locationInWindow
            dragging=event.clickCount != 2
            if dragging {NSCursor.closedHand.push()} else {place(reset:true)}
        }
        override func mouseDragged(with event:NSEvent){
            guard dragging else{return}
            let p=NSEvent.mouseLocation
            window?.setFrameOrigin(NSPoint(x:p.x-offset.x,y:p.y-offset.y))
        }
        override func mouseUp(with event:NSEvent){
            if dragging {dragging=false;NSCursor.pop();place(reset:false)}
        }
    }
    func makeNSView(context:Context)->Grip {
        let view=Grip()
        view.toolTip="Drag to move · Double-click to reset"
        return view
    }
    func updateNSView(_ view:Grip,context:Context){}
}

struct Bar:View {
    @ObservedObject var a:Agent
    @FocusState var typing:Bool
    @Environment(\.accessibilityReduceMotion) var reduce
    @State var oldNotes=""
    @State var height:CGFloat=97
    @AppStorage("allowComputerUseApps") var allowApps=false
    @State var expanded=false
    @State var revealed=false
    var body:some View {
        VStack(spacing:12){
            if expanded {
                VStack(alignment:.leading,spacing:9){
                    Picker("Agent",selection:$a.claude){
                        Text("Codex").tag(false)
                        Text("Claude").tag(true)
                    }.pickerStyle(.segmented).disabled(a.busy || a.hasContext).onChange(of:a.claude){_,_ in a.recall();a.boot()}
                    if a.claude {
                        HStack(spacing:10){
                            Text("Model")
                            Picker("Model",selection:Binding(get:{a.claudeModel},set:{a.claudeModel=$0;a.boot()})){
                                ForEach(Model.claude){Text($0.name).tag($0.id)}
                            }.labelsHidden().pickerStyle(.segmented).accessibilityLabel("Model")
                        }.disabled(a.busy || a.conversation)
                        Text((Model.claude.first{$0.id==a.claudeModel}?.about ?? "")+" Uses your Claude plan.").foregroundStyle(.secondary).font(.caption)
                    } else {
                        HStack(spacing:10){
                            Text("Model")
                            Picker("Model",selection:Binding(get:{a.runningModel},set:{a.model=$0;a.boot()})){
                                if !a.offered.contains(where:{$0.id==a.runningModel}) {Text(a.runningModel.isEmpty ? "Codex default":Model.short(a.runningModel)).tag(a.runningModel)}
                                ForEach(a.offered){Text($0.name).tag($0.id)}
                            }.labelsHidden().pickerStyle(.menu).fixedSize().accessibilityLabel("Model")
                            Spacer(minLength:8)
                            Picker("Speed",selection:Binding(get:{a.runningFast},set:{a.fast=$0;a.boot()})){
                                Text("Normal").tag(false);Text("Fast").tag(true)
                            }.labelsHidden().pickerStyle(.segmented).frame(width:150,alignment:.trailing).accessibilityLabel("Speed")
                        }.disabled(a.busy || a.conversation)
                        Text((a.offered.first{$0.id==a.runningModel}?.about ?? "Uses your Codex default.")+(a.runningFast && a.offered.first{$0.id==a.runningModel}?.costly != false ? " Fast uses more of your allowance.":"")).foregroundStyle(.secondary).font(.caption).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                    }
                    HStack{ Text("Thinking");Slider(value:$a.effort,in:0...4,step:1);Text(names[Int(a.effort)]).frame(width:74,alignment:.trailing)}
                        .onChange(of:a.effort){_,_ in if a.claude && !a.busy {a.boot()}}
                    HStack {
                        Toggle("Allow Flick to use all apps",isOn:$allowApps).toggleStyle(.switch).controlSize(.small)
                        if !(defaults.stringArray(forKey:"approvedAppOperations") ?? []).isEmpty {
                            Button("Forget approvals") {
                                defaults.removeObject(forKey:"approvedAppOperations");a.objectWillChange.send()
                            }.controlSize(.small)
                        }
                    }
                    Toggle("Move aside while working",isOn:$a.autoTuck).toggleStyle(.switch).controlSize(.small)
                    Text("Talk  ⌘.   ·   \(a.room.title)   ·   Pause to send").foregroundStyle(.secondary).font(.caption)
                    Toggle("Remember recent chat on this Mac",isOn:$a.remember).disabled(a.privateMode).toggleStyle(.switch).controlSize(.small)
                    HStack {
                        Toggle("Learn from corrections",isOn:$a.learn).toggleStyle(.switch).controlSize(.small)
                        Spacer()
                        Button("Memory & activity"){controller.openLibrary()}.buttonStyle(.bordered)
                    }
                    if !a.privateMode {Text("Memory").fontWeight(.medium)
                    TextField("Preferences to include with every request",text:$a.notes,axis:.vertical).lineLimit(1...2).textFieldStyle(.plain).padding(9).background(.primary.opacity(0.07),in:RoundedRectangle(cornerRadius:9))
                    Text("Saved on this Mac and shared with the selected model.").foregroundStyle(.secondary).font(.caption)}
                }.padding(6).opacity(revealed ? 1:0).allowsHitTesting(revealed)
                Divider()
            } else if !a.answer.isEmpty || a.busy {
                VStack(alignment:.leading,spacing:8){
                    HStack{
                        Text(a.question).lineLimit(1).foregroundStyle(.secondary)
                        Spacer()
                        Button {a.reset()} label:{Image(systemName:"square.and.pencil").frame(width:24,height:24)}.help("New chat · clear saved conversation").disabled(a.busy)
                    }
                    if !a.answer.isEmpty {
                        ScrollView {Text(a.formatted).textSelection(.enabled).font(.system(size:15)).lineSpacing(3).frame(maxWidth:.infinity,alignment:.leading)}
                            .frame(height:min(157,max(26,ceil((a.answer as NSString).boundingRect(with:NSSize(width:444,height:10000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:NSFont.systemFont(ofSize:15)]).height*1.27))))
                    }

                }.padding(.horizontal,6).transition(.opacity)
                Divider()
            }
            if !expanded && (a.paused || !a.pinned.isEmpty || a.lastLearned != nil || a.mode != "Talk") {
                HStack {
                    if a.paused {Button("Resume"){a.resumeWork()}.disabled(!a.ready || !a.draft.isEmpty);Button("Discard"){a.clearCheckpoint()}}
                    if !a.pinned.isEmpty {Button("Unpin selection"){a.pinned="";a.hint=""}}
                    if let id=a.lastLearned {Button("Learned · Undo"){a.book.facts.removeAll{$0.id==id};a.lastLearned=nil;a.saveBook()}}
                    if a.mode=="Listen only" {Text(a.held.isEmpty ? "Say “go” when ready":String(a.held.suffix(48))).lineLimit(1);Button("Go"){a.handleVoice("go")}}
                    Spacer()
                }.font(.caption).foregroundStyle(.tint)
            }
            if !expanded && (a.hasContext || !a.hint.isEmpty) {Attachment(a:a)}
            HStack(spacing:12){
                Menu {
                    Button("Memory, calls & controls…"){controller.openLibrary()}
                    if a.paused {Button("Resume task"){a.resumeWork()}.disabled(!a.draft.isEmpty)}
                    if !a.draft.isEmpty {Button("Queue draft"){a.queue.append(a.draft);a.draft=""}.disabled(a.hasContext || a.pending)}
                    if !a.queue.isEmpty {Button("Next draft (\(a.queue.count))"){a.nextDraft()}.disabled(a.busy || !a.draft.isEmpty)}
                    Button(a.pinned.isEmpty ? "Pin selected text":"Unpin selection"){if a.pinned.isEmpty {a.pinSelection()} else {a.pinned="";a.hint=""}}
                    Button("Attach file…"){a.chooseFile()}
                    Button("Add clipboard"){a.clipboard()}
                    Button("Include active app"){if let name=NSWorkspace.shared.frontmostApplication?.localizedName {a.draft+=" [App: "+name+"]"}}
                } label:{Image(systemName:a.busy ? "plus.circle":"paperclip").font(.system(size:22,weight:.medium)).foregroundStyle(.tint).symbolEffect(.pulse,isActive:(a.busy) && !reduce).frame(width:25,height:32)}.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(a.pending).help("Add context").accessibilityLabel("Add context")
                TextField(a.busy ? "Add context or redirect…" : a.listening ? "Listening… pause to send" : "Ask or do something…",text:$a.draft,axis:.vertical).lineLimit(1...4).font(.system(size:19)).textFieldStyle(.plain).focused($typing)
                    .onKeyPress(keys:[.return]){key in if key.modifiers.contains(.shift){return .ignored};a.submit();return .handled}
                .disabled(a.pending)
                if a.busy {
                    Button {a.pauseWork()} label:{Image(systemName:"pause.fill").frame(width:20,height:30)}.help("Pause task")
                    Button {controller.stop()} label:{Image(systemName:"stop.fill").frame(width:24,height:30)}.help("Stop task")
                }
                if a.conversation {CallButtons(a:a)} else {
                Button {if a.draft.isEmpty || a.conversation {controller.talk()} else {a.voice()}} label:{Image(systemName:"mic").font(.system(size:18)).foregroundStyle(a.conversation ? Color.red : .primary).frame(width:26,height:34)}.help(a.conversation ? "End voice conversation":"Talk hands-free · ⌘. · Pause to send").accessibilityLabel(a.conversation ? "End conversation":"Talk hands-free").disabled(!a.conversation && (a.busy || !a.ready))
                }
                Button {a.submit()} label:{Image(systemName:"arrow.up").font(.system(size:17,weight:.semibold)).foregroundStyle(Color.white).frame(width:34,height:34).background(Color.accentColor,in:Circle())}.disabled(!a.canSubmit).opacity(a.canSubmit ? 1:0.42).help(a.busy ? "Add to current task":"Send")

            }
            HStack(spacing:7){
                if let icon=a.icon {Image(nsImage:icon).resizable().frame(width:15,height:15)}
                Text(a.privateMode ? "Private" : a.focus).lineLimit(1).truncationMode(.tail)
                Circle().fill(a.failed ? Color.orange : a.listening ? Color.green : a.busy ? Color.accentColor : Color.secondary).frame(width:6,height:6)
                Text(a.phase).lineLimit(1).layoutPriority(1)
                Spacer()
                Button {if !a.settings {oldNotes=a.notes;a.offered=Model.offered()};a.settings.toggle();if !a.settings {if oldNotes != a.notes {a.boot()};typing=true}} label:{
                    HStack(spacing:6){
                        Text(a.settings ? "Done" : !a.ready ? "Connecting…" : a.engineName)
                        Image(systemName:a.settings ? "checkmark":"slider.horizontal.3")
                    }.frame(height:21)
                }.disabled(a.busy || a.conversation).help("Model, thinking and memory")
            }.font(.system(size:12,weight:.medium)).foregroundStyle(.primary.opacity(0.78)).padding(.horizontal,4)
        }.padding(.horizontal,18).padding(.vertical,15).frame(width:500).buttonStyle(Tap())
        .fixedSize()
        .onGeometryChange(for:CGFloat.self){$0.size.height} action:{value in
            a.panelHeight=value
            if controller.shown {controller.keepComposerVisible()}
            withAnimation(reduce ? nil : .spring(duration:0.38,bounce:0.04)){height=value}
        }
        .frame(height:height,alignment:.bottom)
        .flickSurface(27)
        .overlay(alignment:.top){
            Capsule().fill(.primary.opacity(0.26)).frame(width:36,height:4)
                .frame(width:420,height:15).overlay(ComposerGrip())
        }
        .shadow(color:.black.opacity(0.11),radius:10,y:4)
        .scaleEffect(reduce || a.presented ? 1:0.89,anchor:.top)
        .offset(y:reduce || a.presented ? 0:-32)
        .opacity(a.presented ? 1:0)
        .animation(reduce ? nil:(a.presented ? .spring(duration:0.32,bounce:0.08):.easeIn(duration:0.16)),value:a.presented)
        .frame(width:564,height:500,alignment:.bottom).padding(.bottom,32)
        .task(id:a.settings) {
            if reduce {expanded=a.settings;revealed=a.settings;return}
            if a.settings {
                expanded=true
                try? await Task.sleep(for:.milliseconds(75))
                guard !Task.isCancelled else{return}
                withAnimation(.easeOut(duration:0.16)){revealed=true}
            } else {
                withAnimation(.easeOut(duration:0.08)){revealed=false}
                try? await Task.sleep(for:.milliseconds(80))
                guard !Task.isCancelled else{return}
                expanded=false
            }
        }
        .onChange(of:a.draft.isEmpty){_,empty in
            if !empty && controller.shown && !a.busy && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
        }
        .onAppear{typing=true}.onChange(of:a.ticket){_,_ in typing=true}
    }
}
let app=NSApplication.shared
class Controller:NSObject,NSApplicationDelegate,NSWindowDelegate {
    var welcome:NSWindow?
    let edges=WorkEdges()
    let a=Agent(),panel=ComposerPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
    let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    let library=Panel(contentRect:.zero,styleMask:[.titled,.closable,.nonactivatingPanel],backing:.buffered,defer:false)
    let pill=ActivityPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
    var wasBusy=false,wasActive=false
    var voiceHot:EventHotKeyRef?, stopHot:EventHotKeyRef?
    var escapeHot:EventHotKeyRef?
    var choosingFile=false
    func syncEscape(){
        if shown && !trackingMenu && !choosingFile {
            if escapeHot==nil {RegisterEventHotKey(UInt32(kVK_Escape),0,EventHotKeyID(signature:0x464c4943,id:4),GetApplicationEventTarget(),0,&escapeHot)}
        } else if let key=escapeHot {UnregisterEventHotKey(key);escapeHot=nil}
    }
    var lastPhase=""
    var entered=false,trackingMenu=false
    var origin=NSPoint.zero
    var leftAt:Date?
    var opened=Date.distantPast
    var resultID=0
    func finished(){
        resultID+=1
        let id=resultID
        lastPhase=""
        if !shown {presentActivity()}
        if !a.conversation && !a.failed && ["answer","reply","reported","verified"].contains(a.outcome) {NSSound(named:"Pop")?.play()}
        DispatchQueue.main.asyncAfter(deadline:.now()+8){
            guard self.resultID==id,!self.a.busy,!self.a.paused,!self.a.watchNotice else{return}
            if self.a.conversation || self.shown {self.a.unread=false}
            if !self.a.conversation && !self.a.failed && !["ask","blocked","retry","partial"].contains(self.a.outcome) {self.dismissActivity()}
        }
    }
    func checkPointer(){
        guard shown,!trackingMenu,!choosingFile,NSApp.modalWindow==nil,!NSApp.windows.contains(where:{$0 is NSOpenPanel && $0.isVisible}),NSEvent.pressedMouseButtons==0 else {leftAt=nil;return}
        let p=NSEvent.mouseLocation
        let box=NSRect(x:panel.frame.minX+32,y:panel.frame.minY+32,width:500,height:a.panelHeight)
        if box.insetBy(dx:-14,dy:-14).contains(p) {entered=true;leftAt=nil;return}
        if !entered {
            let distance={ (point:NSPoint) in hypot(max(0,box.minX-point.x,point.x-box.maxX),max(0,box.minY-point.y,point.y-box.maxY)) }
            if distance(p)<distance(origin)+24 {leftAt=nil;return}
        }
        guard Date().timeIntervalSince(opened)>0.35 else{return}
        if let leftAt {if Date().timeIntervalSince(leftAt)>0.19 {hide()}}
        else {leftAt=Date()}
    }
    private lazy var menuIcon:NSImage? = {
        let icon=NSImage(systemSymbolName:"cursorarrow.rays",accessibilityDescription:"Flick")
        icon?.isTemplate=true
        return icon
    }()
    func updateIndicator(){
        let phase=a.phase
        let key=phase+String(a.unread)+String(shown)+String(a.muted)
        guard key != lastPhase else{return}
        lastPhase=key
        item.button?.imagePosition = .imageLeading
        item.button?.title=phase=="Ready" || (!a.busy && !a.conversation && !a.failed && !a.unread && phase != "Your turn") ? "" : " "+phase
        let idle = !a.busy && !a.conversation && !a.paused && !a.failed && !a.unread && !a.listening && !a.preparing
        item.button?.image=(idle ? menuIcon:nil) ?? NSImage(systemSymbolName:a.mark,accessibilityDescription:"Flick")
        item.button?.toolTip="Flick · "+phase+(a.muted ? " · Microphone muted":"")
        item.menu?.item(at:1)?.title=a.conversation ? "End conversation" : "Talk hands-free   ⌘."
        item.menu?.item(at:2)?.isHidden = !a.busy
    }
    @objc func talk(){
        if a.conversation {a.stopVoice();return}
        guard a.ready,a.draft.isEmpty else {beginInline();return}
        if !a.busy && !a.paused {captureFocus()}
        if shown {hide(keepVoice:true)}
        a.voice()
        presentActivity()
    }
    @objc func stopAll(){
        if a.quickRunning {a.stopQuick()}
        if a.paused {a.clearCheckpoint()}
        a.stopVoice();if a.busy {stop()};dismissActivity()
    }
    @objc func stop(){a.clearCallContext();a.voiceBacklog=[];if a.quickRunning {a.stopQuick();return};if a.busy {a.send();if !a.conversation {dismissActivity()}}}

    var hot:EventHotKeyRef?
    func applicationDidFinishLaunching(_ n:Notification){
        if CommandLine.arguments.contains("--test-room") {a.testRoom();return}
        if CommandLine.arguments.contains("--exercise-call") {a.exerciseCall();return}
        if CommandLine.arguments.contains("--check-access") {
            print("Accessibility",AXIsProcessTrusted(),"Microphone",AVCaptureDevice.authorizationStatus(for:.audio) == .authorized)
            exit(0)
        }
        if CommandLine.arguments.contains("--check-mic-level") {
            a.micTest=true
            AVCaptureDevice.requestAccess(for:.audio){ok in DispatchQueue.main.async {
                guard ok else {print("Mic permission unavailable");exit(2)}
                self.a.openMic(self.a.recording)
                DispatchQueue.main.asyncAfter(deadline:.now()+4){
                    self.a.disconnectMic()
                    print("Buffers",self.a.bufferCount,"signal",self.a.maximumLevel>0,"video mode",self.a.engine.inputNode.isVoiceProcessingEnabled,self.a.engine.inputNode.outputFormat(forBus:0))
                    exit(self.a.maximumLevel>0 ? 0:1)
                }
            }}
            return
        }
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(reportAccess),name:Notification.Name("local.srihari.Flick.checkAccess"),object:nil)
        if CommandLine.arguments.contains("--request-access") {
            let key=kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            _=AXIsProcessTrustedWithOptions([key:true] as CFDictionary)
        }
        // The controls start with whatever permission macOS gave. Restart them once Flick is approved.
        if !AXIsProcessTrusted() {
            Timer.scheduledTimer(withTimeInterval:1.5,repeats:true){[weak self] timer in
                guard let self else{timer.invalidate();return}
                guard AXIsProcessTrusted(),!self.a.busy else{return}
                timer.invalidate();self.reportAccess();self.a.objectWillChange.send()
                if self.a.input != nil {self.a.boot(connect:true)}
            }
        }
        pill.isOpaque=false;pill.backgroundColor = .clear;pill.hasShadow=false;pill.level = .statusBar
        pill.hidesOnDeactivate=false;pill.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
        pill.isMovableByWindowBackground=false
        NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main){[weak self] _ in
            MainActor.assumeIsolated {if let p=self?.pill,p.isVisible {p.fit(p.frame.height)}}
        }
        let small=NSHostingView(rootView:Activity(a:a))
        small.sizingOptions=[];pill.contentView=small;pill.setContentSize(NSSize(width:486,height:76))
        panel.isOpaque=false;panel.backgroundColor = .clear;panel.level = .floating;panel.hidesOnDeactivate=false
        panel.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
        panel.isMovableByWindowBackground=false
        panel.hasShadow=false
        let host=NSHostingView(rootView:Bar(a:a))
        host.sizingOptions=[]
        panel.contentView=host
        panel.setContentSize(NSSize(width:564,height:532))
        item.button?.image=menuIcon ?? NSImage(systemSymbolName:"cursorarrow.rays",accessibilityDescription:"Flick")
        let menu=NSMenu()
        for (name,action) in [("Toggle Flick   ⌘→",#selector(toggle)),("Talk hands-free   ⌘.",#selector(talk)),("Stop task   ⌃⌥→",#selector(stopAll)),("Memory, calls & controls…",#selector(libraryAction)),("Welcome guide",#selector(welcomeGuide)),("New chat",#selector(newChat)),("Quit Flick",#selector(quit))] {
            let entry=menu.addItem(withTitle:name,action:action,keyEquivalent:"");entry.target=self
        }
        item.menu=menu
        var spec=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(),{_,event,_ in
            var key=EventHotKeyID()
            GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&key)
            if key.id==4 {if controller.shown {controller.hide()}} else if key.id==3 {controller.stopAll()} else if key.id==2 {controller.talk()} else {controller.toggle()}
            return noErr},1,&spec,nil,nil)
        let code=RegisterEventHotKey(UInt32(kVK_RightArrow),UInt32(cmdKey),EventHotKeyID(signature:0x464c4943,id:1),GetApplicationEventTarget(),0,&hot)
        let voiceCode=RegisterEventHotKey(UInt32(kVK_ANSI_Period),UInt32(cmdKey),EventHotKeyID(signature:0x464c4943,id:2),GetApplicationEventTarget(),0,&voiceHot)
        let stopCode=RegisterEventHotKey(UInt32(kVK_RightArrow),UInt32(optionKey | controlKey),EventHotKeyID(signature:0x464c4943,id:3),GetApplicationEventTarget(),0,&stopHot)
        if stopCode != noErr {a.answer="Stop shortcut unavailable. Use the stop button."}
        if voiceCode != noErr {a.answer="Voice shortcut unavailable. Use the microphone."}
        NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main){_ in self.trackingMenu=true;self.syncEscape()}
        NotificationCenter.default.addObserver(forName:NSMenu.didEndTrackingNotification,object:nil,queue:.main){_ in self.trackingMenu=false;self.syncEscape();self.opened=Date()}
        activityObserver=a.objectWillChange.sink { [weak self] _ in
            guard let self,!self.a.updatingMeter,!self.updateQueued else{return}
            self.updateQueued=true
            DispatchQueue.main.async {self.updateQueued=false;self.refreshActivity()}
        }
        if code != noErr {a.answer="Command–Right Arrow is in use. Open Flick from the menu bar."}
        NSEvent.addLocalMonitorForEvents(matching:.keyDown){e in
            if self.a.inline && self.pill.isKeyWindow {
                if e.keyCode==53 {self.closeInline();return nil}
                if e.keyCode==36 {self.sendInline();return nil}
                return e
            }
            if e.keyCode==9 && e.modifierFlags.contains(.command) && self.panel.isKeyWindow && !self.a.settings {
                if NSPasteboard.general.availableType(from:[.png,.tiff]) != nil {self.a.clipboard();return nil}
                if let editor=self.panel.firstResponder as? NSTextView {editor.pasteAsPlainText(nil);return nil}
            }
            if e.keyCode==36 && !e.modifierFlags.contains(.shift) && !self.a.settings && self.panel.isKeyWindow {self.a.submit();return nil}
            if e.keyCode==53 && self.shown && !self.trackingMenu && NSApp.modalWindow==nil && !NSApp.windows.contains(where:{$0 is NSOpenPanel && $0.isVisible}) {self.hide();return nil};return e
        }
        let conflict = !a.answer.isEmpty
        a.loadBook()
        if !a.book.checkpoint.isEmpty {a.checkpoint=a.book.checkpoint;a.focus=a.book.target;a.paused=true}

        if !conflict {a.recall()}
        // Prepare the provider at login without submitting a turn or opening the mic.
        a.boot(connect:defaults.bool(forKey:"welcomed") && !conflict && !a.paused && !a.claude)
        if CommandLine.arguments.contains("--voice-setup") {openLibrary(4)}
        else if conflict || CommandLine.arguments.contains("--compose") {show()} else if a.paused {presentActivity()}
        NotchLink.shared.start()
        if !defaults.bool(forKey:"welcomed") {welcomeGuide()}
    }
    @objc func libraryAction(){openLibrary()}
    @objc func quit(){app.terminate(nil)}
    @objc func newChat(){a.reset();show()}
    @objc func toggle(){
        if NotchLink.shared.attached {prepareComposer();NotchLink.shared.show("toggle");return}
        if shown {hide()} else if a.inline {closeInline()} else if a.pillVisible {beginInline()} else {show()}
    }
    var inputMonitor:Any?
    var activityObserver:AnyCancellable?
    var updateQueued=false
    var pointerTimer:Timer?,fileTimer:Timer?
    var idleRelease:DispatchWorkItem?
    var shown=false {didSet {DispatchQueue.main.async {self.refreshActivity()}}}
    func refreshActivity(){
        edges.show((a.busy || a.quickRunning) && !a.paused && a.accessMessage.isEmpty)
        if a.busy && a.yieldControl && inputMonitor==nil {
        inputMonitor=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.keyDown]){e in
            guard self.a.yieldControl,self.a.busy,!self.a.backgroundTurn,!self.shown,Date().timeIntervalSince(self.a.lastTool)<15 else{return}
            if e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID)==0,!NotchLink.shared.owns(e) {self.a.pauseWork()}
        }
        } else if !a.busy || !a.yieldControl {
            if let monitor=inputMonitor {NSEvent.removeMonitor(monitor);inputMonitor=nil}
        }
        if shown && pointerTimer==nil {
            pointerTimer=Timer.scheduledTimer(withTimeInterval:0.06,repeats:true){[weak self] _ in self?.checkPointer()}
        } else if !shown {pointerTimer?.invalidate();pointerTimer=nil}
        if a.watchURL != nil && fileTimer==nil {
            fileTimer=Timer.scheduledTimer(withTimeInterval:2,repeats:true){[weak self] _ in self?.a.pollWatch()}
        } else if a.watchURL==nil {fileTimer?.invalidate();fileTimer=nil}
        if !shown && !a.busy && !a.conversation && !a.quickRunning && a.process != nil {
            if idleRelease==nil {
                let task=DispatchWorkItem { [weak self] in
                    guard let self else{return}
                    self.idleRelease=nil
                    guard !self.shown,!self.a.busy,!self.a.conversation,!self.a.quickRunning else{return}
                    let failed=self.a.failed
                    self.a.boot();self.a.failed=failed
                }
                idleRelease=task
                DispatchQueue.main.asyncAfter(deadline:.now()+(a.claude ? 180 : 900),execute:task)
            }
        } else {idleRelease?.cancel();idleRelease=nil}
        track();updateIndicator();NotchLink.shared.push()
    }
    func hide(keepVoice:Bool=true){
        shown=false;syncEscape();lastPhase="";a.unread=false
        if !keepVoice {a.stopVoice()}
        a.presented=false
        panel.ignoresMouseEvents=true
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18){if !self.shown {self.panel.orderOut(nil)}}
    }
    func captureFocus(){
        a.pointer=CGEvent(source:nil)?.location ?? .zero;a.pointerEnd = .zero
        let front=a.visibleFront
        a.icon=front?.icon;a.focus=front?.localizedName ?? "Mac"
    }
    func keepComposerVisible(){
        let center=NSPoint(x:panel.frame.midX,y:panel.frame.minY+32+a.panelHeight/2)
        clampComposer(panel.frame.origin,on:NSScreen.screens.first{$0.frame.contains(center)} ?? panel.screen ?? NSScreen.main!)
    }
    func clampComposer(_ point:NSPoint,on screen:NSScreen){
        let b=screen.visibleFrame.insetBy(dx:8,dy:8)
        let x=max(b.minX-32,min(point.x,b.maxX-532))
        let y=max(b.minY-32,min(point.y,b.maxY-32-a.panelHeight))
        panel.setFrameOrigin(NSPoint(x:round(x),y:round(y)))
    }
    func placeComposer(save:Bool=false,reset:Bool=false){
        let screen=NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main!
        let b=screen.visibleFrame
        let key="composerPosition."+String((screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0)
        if reset {defaults.removeObject(forKey:key)}
        if save {
            clampComposer(panel.frame.origin,on:screen)
            defaults.set([panel.frame.midX-b.midX,panel.frame.minY-b.midY],forKey:key)
        } else {
            let d=defaults.array(forKey:key) as? [Double] ?? []
            clampComposer(NSPoint(x:b.midX-282+(d.count==2 ? d[0]:0),y:b.midY+(d.count==2 ? d[1]:-155)),on:screen)
        }
        entered=false;leftAt=nil;origin=NSEvent.mouseLocation;opened=Date()
    }
    func prepareComposer(){
        a.watchNotice=false;a.unread=false
        if !a.busy && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
        if !a.busy && !a.conversation && !a.paused {captureFocus()}
    }
    func show(){
        if NotchLink.shared.attached {prepareComposer();NotchLink.shared.show();return}
        if a.inline {closeInline()}
        a.watchNotice=false;a.unread=false;entered=false;leftAt=nil;origin=NSEvent.mouseLocation;opened=Date()
        dismissActivity();panel.ignoresMouseEvents=false
        shown=true;syncEscape();lastPhase=""
        // Warm the local provider and tool connection while the user composes.
        if !a.busy && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
        if !a.busy && !a.conversation && !a.paused {captureFocus()}
        placeComposer()
        panel.makeKeyAndOrderFront(nil);a.ticket+=1
        DispatchQueue.main.async {if self.shown {self.a.presented=true}}
    }
    @objc func reportAccess(){
        let url=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick/access-status")
        try? (AXIsProcessTrusted() ? "enabled":"disabled").write(to:url,atomically:true,encoding:.utf8)
    }
    func applicationWillTerminate(_ n:Notification){NotchLink.shared.stop();a.stopVoice();a.detach();a.cleanImages();if let p=a.process,p.isRunning {kill(-p.processIdentifier,SIGTERM);p.terminate()}}
}
let controller=Controller()
@main struct FlickApp { static func main(){app.delegate=controller
app.run()}}
