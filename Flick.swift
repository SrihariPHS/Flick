import Combine
import SwiftUI
import AppKit
import Carbon
import AVFoundation

let levels = ["low","medium","high","xhigh","max"]
let names = ["Low","Medium","High","Extra high","Max"]
// Setup.trust enables app access after control is granted, unless the user already chose otherwise.
let defaults = UserDefaults.standard
/// How loud it is. On its own, so that a sound redraws five small bars and not the whole pill, twenty times a second.
final class Meter:ObservableObject {@Published var level=0.0}

/// Choices that are on until someone turns them off.
enum Habit {
    static let drop="pillDrop",quiet="quietDone",behind="workBehind",tidy="closeLookups",notes="screenNotes",keys="keepKeyboard",words="noteWords",hands="codexUsesFlickHands"
    static func on(_ key:String)->Bool {defaults.object(forKey:key) as? Bool ?? true}
}
/// What runs when nothing is chosen here: Terra where this sign-in offers it, otherwise the CLI's own default.
let standardClaude=false
var standardModel=Model.standard()
struct Model:Identifiable,Hashable {
    static let claude=[Model(id:"sonnet",name:"Sonnet",about:"Quick to start and strong at using the screen."),
                       Model(id:"opus",name:"Opus",about:"Best for hard, long tasks. Slower."),
                       Model(id:"haiku",name:"Haiku",about:"Best for simple questions. In tests it sometimes changed the wrong item.")]
    let id:String,name:String,about:String
    /// The provider says its fast tier counts for more.
    var costly=false
    /// The models this Codex sign-in offers, as the CLI last saved them.
    static func offered()->[Model] {
        let folder=ProcessInfo.processInfo.environment["CODEX_HOME"].map{URL(fileURLWithPath:$0)} ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let url=folder.appendingPathComponent("models_cache.json")
        guard let data=try? Data(contentsOf:url),let root=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let rows=root["models"] as? [[String:Any]] else{return []}
        return rows.filter{$0["visibility"] as? String=="list"}.compactMap{row in
            guard let id=row["slug"] as? String else{return nil}
            let tiers=row["service_tiers"] as? [[String:Any]] ?? []
            let costly=tiers.contains{$0["id"] as? String=="priority" && ($0["description"] as? String ?? "").localizedCaseInsensitiveContains("usage")}
            return Model(id:id,name:short(id),about:row["description"] as? String ?? "",costly:costly)
        }
    }
    static func standard()->(id:String,fast:Bool) {offered().contains{$0.id=="gpt-6.1-terra"} ? ("gpt-6.1-terra",true):("",false)}
    /// Signing in brings the list of models with it.
    static func refreshStandard(){standardModel=standard()}
    static func short(_ id:String)->String {
        id.replacingOccurrences(of:"gpt-",with:"").split(separator:"-").map{$0.first?.isNumber==true ? String($0):$0.capitalized}.joined(separator:" ")
    }
}
class Agent:ObservableObject {
    let ident=UUID()
    /// Which colour it has in the row, whether it is waiting there, and whether it was muted only because of that. See `Flock`.
    @Published var hue=0
    @Published var parked=false
    var hushed=false,extra=false,wasBusy=false,wasActive=false
    /// Started by another Flick for one task, and not opened since.
    var helper=false
    var idleRelease:DispatchWorkItem?
    /// The app a task behind the windows works in.
    @Published var backgroundApp=""
    @Published var draft=""; @Published var answer=""; @Published var question=""; @Published var status=""; @Published var focus=""
    /// The line in the pill while Flick works. See `say`.
    @Published var doing=""
    var nextDoing="",doingSince=Date.distantPast,doingWaits=false
    /// What Undo would take back, until something else is asked for.
    @Published var undoable=""
    /// What was found for them to pick from, for as long as that is the question.
    @Published var options:Options?
    /// Which change that was. Another Flick may have made one since.
    var undo=""
    /// The other AI, when the chosen one can’t go on and this one can. The pill offers it.
    @Published var offer=""
    /// The chosen AI can’t be used at all, so waiting won’t help.
    var unusable=false
    @Published var accessLines=[String]()
    @Published var busy=false; @Published var listening=false; @Published var ready=false
    @Published var effort=defaults.double(forKey:"effort") { didSet { defaults.set(effort,forKey:"effort") } }
    @Published var notes=defaults.string(forKey:"notes") ?? "" { didSet { defaults.set(notes,forKey:"notes") } }
    @Published var claude=defaults.object(forKey:"claude") as? Bool ?? standardClaude {didSet{defaults.set(claude,forKey:"claude")}}
    /// A model server of your own instead of Codex or Claude, such as Ollama. See `Servers`.
    @Published var local=defaults.bool(forKey:"local") {didSet{defaults.set(local,forKey:"local")}}
    @Published var localModel=defaults.string(forKey:"localModel") ?? "" {didSet{defaults.set(localModel,forKey:"localModel")}}
    /// Only Codex is shown pictures.
    var wordsOnly:Bool {claude || local}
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
        if local {return localModel.isEmpty ? "No AI picked":localModel}
        if claude {return (Model.claude.first{$0.id==claudeModel}?.name ?? "Claude")+" · "+names[Int(effort)]}
        return (runningModel.isEmpty ? "Codex":Model.short(runningModel))+(runningFast ? " · Fast · ":" · ")+names[Int(effort)]
    }
    @Published var ticket=0
    @Published var conversation=false
    @Published var preparing=false
    @Published var failed=false
    let meter=Meter()
    @Published var muted=false
    @Published var callStarted=Date()
    @Published var book=Book()
    @Published var project=""
    @Published var pinned=""
    @Published var lastLearned:UUID?
    @Published var queue=[String]()
    @Published var trail=[String]()
    @Published var privateMode=false
    static let app=String(ProcessInfo.processInfo.processIdentifier)
    let pillID=UUID().uuidString
    @Published var reviewOnly=false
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
    var pointer=CGPoint.zero,pointerEnd=CGPoint.zero,rests=Rests(),restTimer:Timer?
    var lastGesture:Quick?,lastGestureAt=Date.distantPast
    var watchStamp=""
    var bookLocked=false
    var hadTool=false
    var addressedUntil=Date.distantPast
    /// The request as the person put it, before any saved meaning was applied.
    var ownWords=""
    /// Whose words count when what is sent was not written by the person: a card from a page, or a job the clock started.
    var lent:String?
    /// What they really asked for in this request. Only this can let something go out.
    var authority=""
    /// The clock started this one. Nobody is there to have asked for it to go out, so whatever leaves the Mac waits for a yes.
    var planned=false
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
    @Published var hearing=false
    // One microphone and one speech model, however many Flicks there are. Only the open one listens.
    private static var ears=Parakeet()
    var recognizer:Parakeet {get{Agent.ears} set{Agent.ears=newValue}}
    static let speechQueue=DispatchQueue(label:"Flick.Parakeet",qos:.userInitiated)
    var speechQueue:DispatchQueue {Agent.speechQueue}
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
    var hiddenText=""
    @Published var folded=false
    @Published var showSteps=false
    @Published var added=""
    @Published var pillKey=false
    var typedBacklog=[String]()
    @Published var settingsTab=SettingsTab.general
    @Published var sentFacts=Set<UUID>()
    @Published var memoryError=""
    @Published var memoryNotice=""
    var replyID=0

    @Published var pillVisible=false
    @Published var started=Date()
    @Published var imageURL:URL?
    @Published var excerpt=""
    @Published var hint=""
    @Published var attachmentName=""
    @Published var accessMessage="" {didSet{if !accessMessage.isEmpty && oldValue.isEmpty {accessShown=Date()};if accessMessage.isEmpty && !accessLines.isEmpty {accessLines=[]}}}
    var accessShown=Date.distantPast
    var accessID:Any? {didSet{if accessID == nil {permissionKey=nil;pendingSend=false;consequenceKey=nil;taskKey=nil}}}
    var permissionKey:String?
    /// What an Allow on the consequential step showing now is remembered as: that kind of
    /// step in that app, and whether beyond this task. See `consequenceMemory`.
    var consequenceKey:(key:String,lasting:Bool)?
    /// The same kind of step in that app, for the rest of this task only. Offered where an Allow is not remembered.
    @Published var taskKey:String?
    /// What was typed for the running task, until the task has taken it.
    var adding=""
    /// Presses counted when the request was sent.
    var handsOff=UInt64.max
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
            ("send",lead+#"(?:send|reply all|forward|schedule send)\b|^press (?:return|enter|command-return)(?: to send)?$"#,true),
            ("submit",lead+#"submit\b"#,true),
            ("post",lead+#"(?:publish|post|tweet)\b"#,true),
            ("delete",lead+#"(?:delete|erase|remove|discard|don[’']t save|move .{0,60}\b(?:trash|bin)\b|empty .{0,20}\b(?:trash|bin)\b)\b"#,false),
            ("spend",lead+#"(?:pay|buy|purchase|transfer|place (?:your |my )?(?:order|bid)|(?:complete|confirm) (?:your |my |the |this )?(?:purchase|order|payment|booking|bid|transfer)|confirm (?:and|&) (?:pay|buy)|agree (?:and|&) (?:pay|buy|subscribe))\b"#,false)]
        guard let kind=kinds.first(where:{matches(l,$0.1)}) else{return nil}
        return ("allow|"+kind.0+"|"+app,kind.2)
    }
    /// Every one of these only sends, submits or posts.
    static func goesOut(_ labels:[String])->Bool {
        !labels.isEmpty && labels.allSatisfy{matches($0,#"^(?:yes,? |ok,? |confirm,? )?(?:send|submit|publish|post|reply)\b"#) && !matches($0,#"(?i)\b(?:pay|payment|money|order|transfer|all|everyone|bet|bid|delete|trash|bin|erase|remove|discard|archive|junk|spam)\b|[£$€]"#)}
    }
    /// Every one of these takes one named thing off a list, such as "Remove Parking", and they named it.
    static func comesOff(_ labels:[String],_ words:String)->Bool {
        !labels.isEmpty && labels.allSatisfy{label in
            guard let m=label.range(of:#"(?i)^remove (?=\S)"#,options:.regularExpression),!matches(label,#"(?i)\b(?:all|every\w*|account|access|permanent\w*|device|user|member)\b"#) else{return false}
            let thing=label[m.upperBound...].lowercased().split{!$0.isLetter && !$0.isNumber}.filter{$0.count>2 && !["the","from","and","for"].contains($0)}
            let said=Set(words.lowercased().split{!$0.isLetter && !$0.isNumber})
            return !thing.isEmpty && said.contains(thing[0])
        }
    }
    /// One question can cover several steps. It is remembered, and answered from memory, only when every one of them is of
    /// the same kind, so an allowed “Send” never lets a “Delete” through with it.
    static func groupMemory(labels:[String],app:String)->(key:String,lasting:Bool)? {
        let all=labels.map{consequenceMemory(label:$0,app:app)}
        guard let first=all.first ?? nil,all.allSatisfy({$0?.key==first.key}) else{return nil}
        return first
    }
    /// Did the request ask for something to go out?
    static func sendingAsked(_ words:String)->Bool {
        if matches(words,#"\b(?:don[’']?t|do not|not|never|without|before|no)\s+(?!forget|hesitate)(?:\w+\s+){0,5}?(?:send|submit|publish|post)(?:ing)?\b"#) {return false}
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
    private var watchdog:DispatchWorkItem?
    private var progressSequence=0
    @Published var waitingForProgress=false
    /// This task already went quiet once and was started again without being asked.
    var pickedUp=false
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
            // One silence is usually a dropped connection. Pick the task up again by itself, once.
            if !self.pickedUp,self.paused,!self.hearing {
                let goal=self.checkpoint
                self.note("The AI went quiet · trying again")
                self.resumeWork(again:true)
                if self.busy {return}
                self.checkpoint=goal;self.paused=true;self.failed=false
            }
            self.answer="The AI stopped answering during “"+step+"”, so this is paused. Press Play to carry on."
            self.hint="The AI stopped answering · paused"
            self.event("No response during "+step)
            self.showReply("The AI stopped answering. Press Play to carry on.")
            self.saveRecent()
        }
        watchdog=check
        DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:check)
    }
    /// One line to the running task, behind anything still being sent.
    func tellBridge(_ d:[String:Any]){
        guard let input,let bytes=try? JSONSerialization.data(withJSONObject:d) else{return}
        pipe.async {try? input.fileHandleForWriting.write(contentsOf:bytes+Data([10]))}
    }
    func answerAccess(_ allow:Bool,manual:Bool=true,all:Bool=false){
        guard let request=accessID,let input else{return}
        let scope=permissionKey,memory=consequenceKey
        if allow && all,let taskKey {taskApprovals.insert(taskKey)}
        accessID=nil;accessMessage="";expectProgress(after:30)
        do {
            let response:[String:Any]=["accessID":request,"allow":allow],ticket=generation
            let bytes=try JSONSerialization.data(withJSONObject:response)+Data([10])
            // Behind anything still being sent, without holding up the window.
            pipe.async {
                do {try input.fileHandleForWriting.write(contentsOf:bytes)}
                catch {DispatchQueue.main.async {if self.generation==ticket {self.boot()}}}
            }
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
    @Published var steerable=false
    var tempImages=[URL]()
    var icon:NSImage?
    @Published var remember=defaults.object(forKey:"rememberRecent") as? Bool ?? true {
        didSet {
            defaults.set(remember,forKey:"rememberRecent")
            guard remember != oldValue else{return};if !remember {
                book.samples=nil;book.browserEvidence=nil;book.choiceCounts=nil;clearRecent();book.entries=[];book.checkpoint="";book.target="";saveBook()
                for name in ["luna-recent.json","sonnet-recent.json","local-recent.json"] {
                    let other=cache.deletingLastPathComponent().appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath:other.path) {do {try FileManager.default.removeItem(at:other)} catch {hint="Couldn’t delete the saved chat."}}
                }
            }
        }
    }
    var activity=[String:String]()
    var nativeDecision:[String:String]?
    var recentAppActions=[String]()
    var history="", process:Process?, generation=0
    var input:Pipe? {
        didSet {
            // Switching or stopping can close the reader while a request is queued.
            // Return EPIPE to the writer instead of terminating every call.
            if let input {_ = fcntl(input.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)}
        }
    }
    // Serial across calls so a parked microphone releases its device before the next starts.
    static let audioHardware=DispatchQueue(label:"Flick.audioHardware",qos:.userInitiated)
    var openingMic:DispatchWorkItem?
    // Only audioHardware reads or writes the device during setup and teardown.
    var hardwareEngine:AVAudioEngine?
    weak var engine:AVAudioEngine?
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
    private static var session:Int?
    var decoderSession:Int? {get{Agent.session} set{Agent.session=newValue}} // speechQueue only
    var releaseSpeech:DispatchWorkItem?
    var captureStarted=false
    var speechReady=false
    var signalSeen=false
    // The engine can deliver a short pre-roll while Parakeet is loading. Keep
    // it for this call so the first syllables are decoded instead of silently
    // disappearing between the hotkey and decoder readiness.
    var speechWarmup=[AVAudioPCMBuffer]()
    var speechWarmupFrames=0
    var recording=0
    private static var recordings=0
    /// Never the same for two Flicks, so sound can only ever reach the one it was recorded for.
    func newRecording(){Agent.recordings+=1;recording=Agent.recordings}
    func boot(connect:Bool=false){
        sendConsent=nil
        pendingSpeech=nil;cancelProgressCheck();accessID=nil;accessMessage="";generation+=1;steerable=false;pending=false;returnAdding()
        let id=generation
        if let p=process,p.isRunning { kill(-p.processIdentifier,SIGTERM);p.terminate() }
        process=nil;input=nil
        ready=true;busy=false;failed=false;clearLine()
        guard connect else{return}
        let p=Process(),i=Pipe(),o=Pipe()
        process=p;input=i
        let home=NSHomeDirectory()
        let work=URL(fileURLWithPath:home+"/Library/Application Support/Flick")
        try? FileManager.default.createDirectory(at:work,withIntermediateDirectories:true)
        p.currentDirectoryURL=work
        // Claude and Codex both run through Flick's own agent. Which one it starts follows from FLICK_CLAUDE.
        guard let agent=Bundle.main.path(forResource:"flick-agent",ofType:nil) else{answer="Part of Flick is missing. Install it again.";return}
        p.executableURL=URL(fileURLWithPath:agent)
        p.environment=["PATH":home+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin","HOME":home,"USER":NSUserName(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory()]
        for key in ["CODEX_HOME","CLAUDE_CONFIG_DIR"] {p.environment?[key]=ProcessInfo.processInfo.environment[key]}
        if local && Servers.address==Servers.openCode {p.environment?["FLICK_OPENCODE_MODEL"]=localModel}
        else if local {p.environment?["FLICK_LOCAL_URL"]=Servers.address;p.environment?["FLICK_LOCAL_MODEL"]=localModel}
        else if claude {p.environment?["FLICK_CLAUDE_BIN"]=Claude.find();p.environment?["FLICK_CLAUDE"]=claudeModel;p.environment?["FLICK_EFFORT"]=levels[Int(effort)]}
        if !local,!runningModel.isEmpty {p.environment?["FLICK_MODEL"]=runningModel}
        // Someone without Codex has the copy Flick fetched for them.
        if !local,!claude,let codex=Codex.find(),codex.arguments.isEmpty {p.environment?["FLICK_CODEX"]=codex.path}
        if !claude,defaults.bool(forKey:Habit.hands) {p.environment?["FLICK_HANDS"]="flick"}
        if fast != nil || runningFast {p.environment?["FLICK_TIER"]=runningFast ? "priority":"default"}
        p.standardInput=i;p.standardOutput=o;p.standardError=FileHandle.nullDevice
        // For finding slow steps: `defaults write local.srihari.Flick trace -bool true`, then read ~/.flick/trace.log.
        if defaults.bool(forKey:"trace"),!privateMode {
            let log=URL(fileURLWithPath:home+"/.flick/trace.log")
            if !FileManager.default.fileExists(atPath:log.path) {FileManager.default.createFile(atPath:log.path,contents:nil,attributes:[.posixPermissions:0o600])}
            if let h=try? FileHandle(forWritingTo:log) {_=try? h.seekToEnd();p.environment?["FLICK_TRACE"]="1";p.standardError=h}
        }
        do {try p.run()} catch {answer=error.localizedDescription;return}
        if local,let key=Servers.key(for:Servers.address),let line=try? JSONSerialization.data(withJSONObject:["serverKey":key]) {
            try? i.fileHandleForWriting.write(contentsOf:line+Data([10]))
        }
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
                        var d=d
                        // "Done." was said as soon as the last step had worked, and the agent saw something wrong after all.
                        if let late=d["late"] as? String {
                            guard !self.busy else{self.event("Before this: "+late);self.note("Before this: "+late);self.history=String((self.history+"\nAssistant (correction to the task before): "+late).suffix(8000));return}
                            d=["done":late,"outcome":"reported"]}
                        if d["backgroundChanged"] as? Bool == true {
                            self.backgroundTurn=true;Markup.shared.clear(for:self)
                        }
                        if let app=d["backgroundApp"] as? String {self.backgroundApp=app}
                        if let note=d["backgroundError"] as? String {self.hint=note}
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
                            // They asked for it to go out, a second reader found it is what they asked for, and access is
                            // automatic. Deleting, paying and the rest still ask.
                            if d["confirm"] as? Bool == true,d["once"]==nil,d["checked"] as? Bool==true,!self.privateMode,!self.planned,defaults.bool(forKey:"allowComputerUseApps"),
                               case let labels=d["actionLabels"] as? [String] ?? [d["actionLabel"] as? String ?? ""],
                               Agent.goesOut(labels) && Agent.sendingAsked(self.authority) || Agent.comesOff(labels,self.authority) {
                                self.answerAccess(true,manual:false);return
                            }
                            // Automatic access asks only about what can't be taken back.
                            if d["confirm"] as? Bool == true,d["once"]==nil,d["undoable"] as? Bool==true,defaults.bool(forKey:"allowComputerUseApps"),!self.planned {
                                self.answerAccess(true,manual:false);return
                            }
                            // An earlier Allow for this kind of step in this app. A send the request
                            // didn't ask for still asks, and private mode neither uses nor saves these.
                            if d["confirm"] as? Bool == true,d["once"]==nil,!self.privateMode,
                               let label=d["actionLabel"] as? String,let app=d["actionApp"] as? String,
                               let memory=Agent.groupMemory(labels:d["actionLabels"] as? [String] ?? [label],app:app) {
                                if self.taskApprovals.contains(memory.key) {self.answerAccess(true,manual:false);return}
                                if matches(label,#"^(?:yes,? |ok,? |confirm,? )?(?:send|submit|publish|post|reply all|forward)\b"#) && (self.planned || !Agent.sendingAsked(self.authority)) {
                                    self.taskKey=memory.key
                                } else {
                                    if self.remembers(memory.key) {self.answerAccess(true,manual:false);return}
                                    self.consequenceKey=memory
                                }
                            }
                            // Ordinary grants never authorize consequential steps.
                            if d["confirm"] == nil && (defaults.bool(forKey:"allowComputerUseApps") || self.remembers(self.permissionKey)) {
                                self.answerAccess(true,manual:false);return
                            }
                            self.accessLines=d["accessLines"] as? [String] ?? []
                            self.accessMessage=message
                            controller.presentActivity()
                        }
                        if let enabled=d["steerable"] as? Bool {self.steerable=enabled;if enabled {self.drainSpeech()}}
                        if d["steered"] != nil {
                            self.pending=false;self.pendingSpeech=nil
                            self.updates+="\nCorrection: "+self.adding
                            self.history=String((self.history+"\nUser update: "+self.adding).suffix(8000))
                            self.adding="";self.detach()
                            self.note("Added to this task")
                            if controller.a !== self {self.inline=false} else if self.inline,self.draft.isEmpty,!Habit.on(Habit.keys) {controller.closeInline()}
                            self.drainSpeech()
                        }
                        if d["rejected"] != nil {self.rejectUpdate()}
                        if d["ready"] != nil { self.ready=true }
                        if let task=d["newFlick"] as? String {controller.startFlick(task)}
                        if let box=d["target"] as? [Double],box.count==4 {Aim.shared.show(CGRect(x:box[0],y:box[1],width:box[2],height:box[3]),guidance:d["guidance"] as? Bool == true)}
                        if let box=d["mark"] as? [Double],box.count==4,self.busy,!self.parked {
                            self.expectProgress()
                            Markup.shared.add(CGRect(x:box[0],y:box[1],width:box[2],height:box[3]),d["note"] as? String ?? "",for:self)
                        }
                        if let next=d["coach"] as? [String:Any],self.busy {self.expectProgress();Markup.shared.clear(for:self);Coach.shared.show(next,for:self)}
                        if let hint=d["coachHint"] as? String {Coach.shared.nudge(hint,for:self)}
                        if d["coachEnd"] != nil {Coach.shared.clear(for:self)}
                        if let n=d["renote"] as? Int,self.busy,!self.parked {
                            self.expectProgress();Markup.shared.rewrite(n,d["note"] as? String ?? "",for:self)
                        }
                        if let operation=d["activity"] as? String,self.busy {
                            if d["mutating"] as? Bool == true {self.sendConsent=nil;Markup.shared.stir()}
                            self.operationCount+=1;self.lastOperation=operation
                            self.operationFailed=d["ok"] as? Bool != true
                            self.status=self.operationFailed ? "Checking what went wrong":"Checking it worked"
                            self.expectProgress()
                        }
                        if let line=d["undoable"] as? String,self.busy {self.undoable=line;self.undo=d["undo"] as? String ?? ""}
                        if let name=d["detail"] as? String,self.busy {
                            // Later requests take the chat along, so what they told Flick to keep is not in it.
                            let said="Save my "+name
                            self.history=self.history.replacingOccurrences(of:"\nUser: "+self.question,with:"\nUser: "+said)
                            self.question=said;self.activity.removeAll();self.saveRecent()
                        }
                        if let request=d["host"] as? [String:Any] {self.host(request)}
                        if let s=d["status"] as? String {self.say(s);self.expectProgress(after:d["tool"] != nil ? 30:45);self.status=s;self.event(s);if d["tool"] != nil {self.hadTool=true;self.lastTool=Date()
                        }}
                        if let s=d["part"] as? String {self.expectProgress();self.answer=s}
                        if let s=(d["done"] ?? d["error"]) as? String {
                            Coach.shared.clear(for:self)
                            self.sendConsent=nil;self.cancelProgressCheck();self.accessID=nil;self.accessMessage="";self.answer=s; self.busy=false;self.clearLine();self.steerable=false;self.cleanImages()
                            self.failed=d["error"] != nil || (d["failed"] as? Bool == true)
                            if self.failed,!self.local,Codex.signedOut(s) || d["setup"] as? Bool == true {
                                let renew=Codex.signedOut(s)
                                self.answer=renew ? "Sign in again, then ask once more.":"Check your setup, then ask again."
                                controller.openGuide(at:.account,renew:renew)
                            }
                            self.outcome=d["outcome"] as? String ?? "reply"
                            self.options=self.outcome=="ask" ? Options(d["options"]):nil
                            if d["limit"] as? Bool == true {self.offer=d["offer"] as? String ?? "";self.unusable=d["unusable"] as? Bool == true;self.shelve();return}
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
                                    self.answer=saved ? "Saved. "+(plan["choice"] ?? ""):"I couldn’t remember that."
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
                            controller.finished(self)
                            self.clearDone()
                            self.presentCallResult()
                            self.history=String((self.history+"\nAssistant ("+self.outcome+"): "+self.answer+(self.options?.spoken ?? "")).suffix(8000))
                            self.saveRecent();self.drainSpeech()
                        }
                    }
                }
            }
            DispatchQueue.main.async {if self.generation==id { self.input=nil;self.process=nil;self.ready=true;self.busy=false;self.failed=true;self.cancelProgressCheck();if self.answer.isEmpty {self.answer="The AI disconnected. Just ask again."} }}
        }
    }
    func reset(){
        Markup.shared.clear(for:self);Watch.shared.clear(for:self);Lookout.shared.clear(for:self)
        activity=[:];sentFacts=[];recentAppActions=[];clearCheckpoint();pinned="";queue=[];trail=[];held="";unread=false;outcome="";options=nil;typedBacklog=[];adding="";stopVoice();detach();cleanImages();clearRecent();history="";answer="";question="";draft="";failed=false;folded=false;boot()
    }
    static func onlyLook(_ text:String)->Bool {
        matches(text,#"(?i)\b(?:only|just)\s+(?:look|read|watch)\b|\blook\s+only\b|\bjust\s+observe\b"#)
    }
    func send(modelOnly:Bool=false,spokenSend:Bool=false){
        sendConsent=nil
        if busy {voiceBacklog=[];returnTyped();hush();boot();cleanImages();answer="Stopped.";outcome="stopped";record("stopped");event("Stopped");history=String((history+"\nTask interrupted. Check current state before resuming.").suffix(8000));saveRecent();return}
        let text=draft.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ready,!text.isEmpty || hasContext else{return}
        if !modelOnly {callLaunch=nil}
        let readOnly=reviewOnly || (!modelOnly && Self.onlyLook(text))
        // What they say next is about what they just showed, so no shortcut may answer it.
        let shown=Watch.shared.take(for:self)
        let runBehind=Quick.backgroundRequested(text) || (backgroundNext && !spokenSend) || (modelOnly && backgroundTurn)
        if shown.isEmpty && !runBehind && !modelOnly && !hasContext && pinned.isEmpty && !readOnly && intercept(text) {return}
        if shown.isEmpty && !runBehind && !modelOnly && !text.isEmpty && !readOnly && runQuick(text) {draft="";return}
        if input==nil {boot(connect:true)}
        guard process?.isRunning==true || (process==nil && input != nil) else {input=nil;answer="The AI couldn’t start. Try again.";failed=true;return}
        Markup.shared.beginTurn(for:self)
        let payload=requestText
        let kept=shelf;if paused {clearCheckpoint()};shelf=kept
        operationCount=0;lastOperation="";operationFailed=false;taskApprovals=[];pickedUp=false
        lastTool = .distantPast;updates="";trail=[];hadTool=false;started=Date();firstApp=NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        event("Thinking")
        unread=false;outcome="";failed=false;folded=false;question=text.isEmpty ? attachmentName:text;draft="";answer="";undoable="";options=nil;offer="";unusable=false;busy=true;status="Thinking";clearLine()
        expectProgress()
        backgroundTurn=runBehind;backgroundApp=runBehind ? (focus.isEmpty ? "":focus):"";backgroundNext=false
        let foreground=visibleFront?.localizedName ?? focus
        if spokenSend && !modelOnly && !hasContext && pinned.isEmpty && !backgroundTurn && !readOnly && conversation && !muted {
            sendConsent=(foreground,Date()+45)
        }
        let facts=selectedFacts,chosen=Set(facts.map(\.id))
        authority=ownWords.isEmpty || modelOnly ? text:ownWords
        defer {ownWords=""}
        let obj:[String:Any]=["utterance":text,"authority":ownWords.isEmpty || modelOnly ? text:ownWords,"points":runBehind ? []:points,"applications":[String:String](),"direct":!hasContext && pinned.isEmpty && UserDefaults.standard.bool(forKey:"allowComputerUseApps"),"background":runBehind,"watch":!runBehind && !Habit.on(Habit.behind),"keepPages":!Habit.on(Habit.tidy),"noNotes":!Habit.on(Habit.notes),"askApps":!defaults.bool(forKey:"allowComputerUseApps"),"activity":activity,"context":hasContext || !pinned.isEmpty,"recovery":modelOnly,"voice":conversation,"quiet":conversation && !readOnly && !wantsAnswer(text),"text":payload,"image":imageURL?.path ?? "","focus":foreground,"effort":levels[Int(effort)],"notes":memoryText(using:facts),"review":readOnly,"private":privateMode,"shown":shown,"history":history+(runBehind ? "":Markup.shared.reference(for:self))]
        do {
            func encode() throws -> Data {
                var payload=obj
                payload["applications"]=Quick.aliases(in:text)
                return try JSONSerialization.data(withJSONObject:payload)+Data([10])
            }
            if let channel=input,process != nil {
                let ticket=generation
                pipe.async {
                    do {try channel.fileHandleForWriting.write(contentsOf:encode());DispatchQueue.main.async {if self.generation==ticket {self.sentFacts=chosen}}}
                    catch {DispatchQueue.main.async {if self.generation==ticket {self.boot();self.transportFailure(error.localizedDescription)}}}
                }
            } else {try input?.fileHandleForWriting.write(contentsOf:encode());sentFacts=chosen}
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
           .scaleEffect(c.isPressed && !reduce ? 0.9 : 1).opacity(c.isPressed ? 0.68 : 1).animation(reduce ? nil : .spring(duration:0.2,bounce:0.12),value:c.isPressed)
        }
    }
}
let app=NSApplication.shared
class Controller:NSObject,NSApplicationDelegate,NSWindowDelegate {
    var welcome:NSWindow?
    let edges=WorkEdges()
    let flock=Flock()
    /// The Flick that is open. The others wait beside it.
    var a:Agent {flock.active}
    let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    lazy var settings=SettingsPanel()
    let pill=ActivityPanel(contentRect:.zero,styleMask:[.nonactivatingPanel,.borderless],backing:.buffered,defer:false)
    var voiceHot:EventHotKeyRef?, stopHot:EventHotKeyRef?, addHot:EventHotKeyRef?
    var escapeHot:EventHotKeyRef?
    var choosingFile=false
    var hovering=false,inSettings=false
    /// The pill has the keyboard only while you type in it. Escape also reaches it while you point
    /// at it, so it can always be dismissed without taking the key from other apps.
    func syncEscape(){
        if hovering && a.pillVisible && !pill.isKeyWindow && !inSettings && !trackingMenu && !choosingFile {
            if escapeHot==nil {RegisterEventHotKey(UInt32(kVK_Escape),0,EventHotKeyID(signature:0x464c4943,id:4),GetApplicationEventTarget(),0,&escapeHot)}
        } else if let key=escapeHot {UnregisterEventHotKey(key);escapeHot=nil}
    }
    var lastPhase=""
    var trackingMenu=false
    var resultID=0
    /// A result stays until you dismiss it or ask for something else.
    private var pillVisibleAndQuiet:Bool {a.pillVisible && !a.conversation && !a.simplyDone && !a.reply.isEmpty}
    /// Keys and buttons pressed by a hand, ever. What Flick sends to an app is not counted.
    static func touches()->UInt64 {[CGEventType.keyDown,.leftMouseDown,.rightMouseDown].reduce(0){$0+UInt64(CGEventSource.counterForEventType(.hidSystemState,eventType:$1))}}
    func finished(_ f:Agent){
        guard f===a else {
            // One that is waiting says so in its place in the row. It opens by itself only if you aren't using the one that is.
            f.folded=false;presentActivity()
            if !a.underway && a.draft.isEmpty && a.reply.isEmpty && !pill.isKeyWindow {turn(to:f)}
            NSSound(named:f.failed ? "Tink":"Pop")?.play()
            return
        }
        resultID+=1
        let id=resultID
        lastPhase="";a.folded=false
        presentActivity()
        if pill.isKeyWindow {a.unread=false}
        // Nobody touched anything since Return: what they type next is for Flick. After "Done." it is for what was done.
        else if Habit.on(Habit.keys),pillVisibleAndQuiet,a.handsOff==Controller.touches() {beginInline()}
        if !a.conversation && !a.failed && ["answer","reply","reported","verified"].contains(a.outcome) {NSSound(named:"Pop")?.play()}
        // On a call the menu bar goes back to “Listening”. The reply itself stays in the pill.
        DispatchQueue.main.asyncAfter(deadline:.now()+8){
            if self.resultID==id,self.a.conversation,!self.a.working {self.a.unread=false}
        }
    }
    private lazy var menuIcon:NSImage? = {
        let icon=NSImage(systemSymbolName:"cursorarrow.rays",accessibilityDescription:"Flick")
        icon?.isTemplate=true
        return icon
    }()
    func updateIndicator(){
        let phase=a.pillTitle
        let key=phase+String(a.unread)+String(a.muted)+String(flock.all.count)
        guard key != lastPhase else{return}
        lastPhase=key
        item.button?.imagePosition = .imageLeading
        let idle = !a.underway && !a.unread && !a.listening && !a.preparing
        item.button?.title=idle ? "" : " "+phase
        item.button?.image=(idle ? menuIcon:nil) ?? NSImage(systemSymbolName:a.mark,accessibilityDescription:"Flick")
        item.button?.toolTip="Flick · "+phase+(a.muted ? " · Muted":"")+(flock.several ? " · \(flock.all.count) Flicks":"")
        item.menu?.item(at:1)?.title=a.conversation ? "End call   ⌘." : "Talk hands-free   ⌘."
        item.menu?.item(at:2)?.isHidden = !a.working
    }
    @objc func talk(){
        if a.conversation {a.stopVoice();return}
        guard a.ready else {beginInline();return}
        if !a.busy && !a.paused {captureFocus()}
        // A draft waits in the typing row. It never stands in the way of a call.
        let draft=a.draft;a.draft="";a.voice();a.draft=draft
        a.inline = !draft.isEmpty
        presentActivity();if !a.inline {pill.giveBackKeys()}
    }
    @objc func stopAll(){
        stopped=Date()
        for f in flock.all {
            Watch.shared.clear(for:f);Lookout.shared.clear(for:f)
            if f.quickRunning {f.stopQuick()}
            if f.paused {f.clearCheckpoint()}
            f.stopVoice();f.clearCallContext();if f.busy {f.send()}
        }
    }
    @objc func stop(){a.clearCallContext();a.voiceBacklog=[];if a.quickRunning {a.stopQuick();return};if a.busy {a.send()}}

    /// Nook can carry an older Flick with this same name. macOS then opens that one after "Quit & Reopen" and ties what you allowed to it.
    /// So the newer one takes it out of the list of apps, and closes it. The file itself is left alone.
    private func retireOlderCopies(){
        let me=Bundle.main;guard let id=me.bundleIdentifier,!me.bundlePath.contains(".app/Contents/"),let mine=me.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String else{return}
        for url in NSWorkspace.shared.urlsForApplications(withBundleIdentifier:id) where url.path.contains(".app/Contents/Helpers/") {
            guard let its=Bundle(url:url)?.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String,its.compare(mine,options:.numeric) == .orderedAscending else{continue}
            for app in NSRunningApplication.runningApplications(withBundleIdentifier:id) where app.bundleURL?.path==url.path {app.terminate()}
            let p=Process();p.executableURL=URL(fileURLWithPath:"/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister");p.arguments=["-u",url.path]
            if (try? p.run()) != nil {p.waitUntilExit()}
        }
    }

    /// The engine outlives the app, and a process only has the permissions it was started with. After "Quit & Reopen" the old one would stay blind.
    private func freshEngine(){
        guard let path=Bundle.main.resourceURL?.appendingPathComponent("cu3").path else{return}
        let p=Process();p.executableURL=URL(fileURLWithPath:"/usr/bin/pkill");p.arguments=["-KILL","-f","^"+NSRegularExpression.escapedPattern(for:path)+"$"]
        if (try? p.run()) != nil {p.waitUntilExit()}
    }
    var stopped=Date.distantPast  // helpers still waiting for a place then are not started
    var hot:EventHotKeyRef?
    private var quitSignal:DispatchSourceSignal?
    func applicationDidFinishLaunching(_ n:Notification){
        DispatchQueue.global(qos:.userInitiated).async { _=Quick.appNames }
        if !CommandLine.arguments.contains(where:{$0.hasPrefix("--")}) {freshEngine();DispatchQueue.global(qos:.utility).async{self.retireOlderCopies()}}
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
                    guard let device=self.a.engine else {exit(1)}
                    print("Buffers",self.a.bufferCount,"signal",self.a.maximumLevel>0,"video mode",device.inputNode.isVoiceProcessingEnabled,device.inputNode.outputFormat(forBus:0))
                    self.a.disconnectMic()
                    exit(self.a.maximumLevel>0 ? 0:1)
                }
            }}
            return
        }
        Handoff.start{self.begin()}
    }
    func begin(){
        Later.shared.begin()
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
        NotificationCenter.default.addObserver(forName:NSApplication.didChangeScreenParametersNotification,object:nil,queue:.main){[weak self] _ in
            MainActor.assumeIsolated {if let p=self?.pill,p.isVisible {self?.placeActivity()}}
        }
        dressPill()
        item.button?.image=menuIcon ?? NSImage(systemSymbolName:"cursorarrow.rays",accessibilityDescription:"Flick")
        let menu=NSMenu()
        for (name,action) in [("Ask Flick   ⌘→",#selector(ask)),("Talk hands-free   ⌘.",#selector(talk)),("Stop everything   ⌃⌥→",#selector(stopAll)),("Settings…",#selector(settingsAction)),("Welcome guide",#selector(welcomeGuide)),("New chat",#selector(newChat)),("New Flick   ⌥⌘.",#selector(newFlick)),("Quit Flick",#selector(quit))] {
            let entry=menu.addItem(withTitle:name,action:action,keyEquivalent:"");entry.target=self
        }
        item.menu=menu
        var spec=EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(),{_,event,_ in
            var key=EventHotKeyID()
            GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),nil,MemoryLayout<EventHotKeyID>.size,nil,&key)
            if key.id==5 {controller.newFlick()} else if key.id==4 {Markup.shared.clear();controller.close()} else if key.id==3 {controller.stopAll()} else if key.id==2 {controller.talk()} else {controller.toggle()}
            return noErr},1,&spec,nil,nil)
        let code=RegisterEventHotKey(UInt32(kVK_RightArrow),UInt32(cmdKey),EventHotKeyID(signature:0x464c4943,id:1),GetApplicationEventTarget(),0,&hot)
        let voiceCode=RegisterEventHotKey(UInt32(kVK_ANSI_Period),UInt32(cmdKey),EventHotKeyID(signature:0x464c4943,id:2),GetApplicationEventTarget(),0,&voiceHot)
        let stopCode=RegisterEventHotKey(UInt32(kVK_RightArrow),UInt32(optionKey | controlKey),EventHotKeyID(signature:0x464c4943,id:3),GetApplicationEventTarget(),0,&stopHot)
        RegisterEventHotKey(UInt32(kVK_ANSI_Period),UInt32(cmdKey | optionKey),EventHotKeyID(signature:0x464c4943,id:5),GetApplicationEventTarget(),0,&addHot)
        if stopCode != noErr {a.answer="Another app uses the stop keys. Use the stop button."}
        if voiceCode != noErr {a.answer="Another app uses ⌘. so use the mic button to talk."}
        NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main){_ in self.trackingMenu=true;self.syncEscape()}
        NotificationCenter.default.addObserver(forName:NSMenu.didEndTrackingNotification,object:nil,queue:.main){_ in self.trackingMenu=false;self.syncEscape()}
        follow(a)
        if code != noErr {a.answer="Another app uses ⌘ →. Open Flick from the menu bar."}
        NSEvent.addLocalMonitorForEvents(matching:.keyDown){self.pillKeyDown($0)}
        let conflict = !a.answer.isEmpty
        a.loadBook()
        if !a.book.checkpoint.isEmpty {a.checkpoint=a.book.checkpoint;a.focus=a.book.target;a.paused=true}

        if !conflict {a.recall()}
        // Prepare the provider at login without submitting a turn or opening the mic.
        Setup.carryOver()
        a.boot(connect:defaults.bool(forKey:"welcomed") && !conflict && !a.paused && !a.claude)
        // The pill comes back the way you left it. It waits quietly and doesn't take the keyboard.
        if CommandLine.arguments.contains("--voice-setup") {openSettings(.voice)}
        else if CommandLine.arguments.contains("--compose") {show()}
        else if conflict || a.paused || (defaults.bool(forKey:"welcomed") && defaults.object(forKey:"pillOpen") as? Bool ?? true) {presentActivity()}
        NotchLink.shared.start()
        // The first start of all draws and compiles far more than any later one. What it no longer uses goes back to macOS.
        DispatchQueue.main.asyncAfter(deadline:.now()+20){malloc_zone_pressure_relief(nil,0)}
        if !defaults.bool(forKey:"welcomed") {welcomeGuide()}
        else {checkSetup()}
    }
    /// Set up before, and something it needs has gone since: a permission taken away, or an update macOS sees as another app.
    private func checkSetup(){
        if AXIsProcessTrusted() {defaults.set(true,forKey:"hadControl")}
        else if defaults.bool(forKey:"hadControl") {openGuide(at:.control);return}
        if !a.local,a.claude ? Claude.find()==nil:Codex.find()==nil {openGuide(at:.account)}
        DispatchQueue.global(qos:.utility).async {Codex.tidy()}
    }
    /// Opening Flick again from Finder or Spotlight brings the pill to you.
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows:Bool)->Bool {
        if !defaults.bool(forKey:"welcomed") {if PermissionBar.shared.active {PermissionBar.shared.reopen()} else {welcomeGuide()}} else if !Handoff.again() {show()}
        return false
    }
    @objc func settingsAction(){openSettings()}
    @objc func quit(){app.terminate(nil)}
    @objc func newChat(){a.reset();show()}
    @objc func newFlick(){if NotchLink.shared.attached && NotchLink.shared.version<2 {return};presentActivity();addFlick()}
    @objc func ask(){show()}
    /// ⌘→ opens the pill, moves the keyboard to it, and puts it away once you're in it.
    @objc func toggle(){
        if NotchLink.shared.attached {prepareComposer();NotchLink.shared.show("toggle");return}
        if a.pillVisible && pill.isKeyWindow && a.typing {close()} else {show()}
    }
    func dressPill(){
        pill.isOpaque=false;pill.backgroundColor = .clear;pill.hasShadow=false;pill.level = .statusBar
        pill.hidesOnDeactivate=false;pill.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.transient]
        pill.isMovableByWindowBackground=false;pill.becomesKeyOnlyIfNeeded=true
        let host=FirstClickHost(rootView:FlickRow(flock:flock))
        host.sizingOptions=[];pill.contentView=host;pill.setContentSize(NSSize(width:Pill.window+ActivityPanel.plus*2,height:Pill.row+Pill.margin*2))
    }
    func pillKeyDown(_ e:NSEvent)->NSEvent? {
        let command=e.modifierFlags.contains(.command),letter=e.charactersIgnoringModifiers?.lowercased() ?? ""
        if settings.isKeyWindow {
            if e.keyCode==53 || (command && letter=="w") {settings.close();return nil}
            return edit(e,command,letter) ? nil:e
        }
        guard pill.isKeyWindow else{return e}
        let editor=pill.firstResponder as? NSTextView
        // Return and Escape belong to the input method while it is composing.
        if editor?.hasMarkedText()==true {return e}
        if e.keyCode==53 {Markup.shared.escape();close();return nil}
        if e.keyCode==36 || e.keyCode==76 {
            guard editor != nil,a.typing else{return e}
            if e.modifierFlags.contains(.shift) || e.modifierFlags.contains(.option) {editor?.insertNewlineIgnoringFieldEditor(nil)} else {sendInline()}
            return nil
        }
        guard command else{return e}
        switch letter {
        case "v":
            if NSPasteboard.general.availableType(from:[.png,.tiff]) != nil,NSPasteboard.general.string(forType:.string)==nil {a.clipboard();return nil}
            if let editor {editor.pasteAsPlainText(nil);return nil}
        case "n":if !a.busy {newChat()};return nil
        case "t":addFlick();return nil
        case "1","2","3","4","5":
            guard flock.several,let n=Int(letter),flock.all.indices.contains(n-1) else{break}
            turn(to:flock.all[n-1]);return nil
        case ",":openSettings();return nil
        case "w":close();return nil
        default:break
        }
        return edit(e,command,letter) ? nil:e
    }
    /// Flick has no menu bar of its own, so the usual editing keys are passed on here.
    private func edit(_ e:NSEvent,_ command:Bool,_ letter:String)->Bool {
        guard command else{return false}
        let action:Selector
        switch letter {
        case "a":action=#selector(NSText.selectAll(_:))
        case "c":action=#selector(NSText.copy(_:))
        case "x":action=#selector(NSText.cut(_:))
        case "v":action=#selector(NSText.paste(_:))
        case "z":action=e.modifierFlags.contains(.shift) ? Selector(("redo:")):Selector(("undo:"))
        default:return false
        }
        return app.sendAction(action,to:nil,from:nil)
    }
    var inputMonitor:Any?
    private var followed=[UUID:AnyCancellable]()
    func follow(_ f:Agent){
        followed[f.ident]=f.objectWillChange.sink { [weak self,weak f] _ in
            guard let self,let f,!self.updateQueued else{return}
            self.updateQueued=true
            DispatchQueue.main.async {self.updateQueued=false;self.refreshActivity()}
        }
    }
    func forget(_ f:Agent){followed[f.ident]=nil;f.idleRelease?.cancel();f.idleRelease=nil}
    var updateQueued=false
    var fileTimer:Timer?
    func refreshActivity(){
        let all=flock.all
        edges.show(all.contains{$0.working && !$0.paused && $0.accessMessage.isEmpty})
        let yields=a.yieldControl && all.contains{$0.busy}
        if yields && inputMonitor==nil {
        inputMonitor=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown,.keyDown]){e in
            guard self.a.yieldControl,!self.pill.isKeyWindow,e.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID)==0,!NotchLink.shared.owns(e) else{return}
            for f in self.flock.all where f.busy && !f.backgroundTurn && !f.status.hasPrefix("Watching") && Date().timeIntervalSince(f.lastTool)<15 {f.pauseWork()}
        }
        } else if !yields {
            if let monitor=inputMonitor {NSEvent.removeMonitor(monitor);inputMonitor=nil}
        }
        let watching=all.contains{$0.watchURL != nil}
        if watching && fileTimer==nil {
            fileTimer=Timer.scheduledTimer(withTimeInterval:2,repeats:true){[weak self] _ in self?.flock.all.forEach{$0.pollWatch()}}
        } else if !watching {fileTimer?.invalidate();fileTimer=nil}
        for f in all {release(f)}
        BackgroundView.shared.sync(all)
        pill.lineUp(flock.width)
        track();updateIndicator();NotchLink.shared.push()
    }
    /// An open pill can sit idle for hours. Let the model go, and pick it up at the next keystroke.
    private func release(_ f:Agent){
        guard f.draft.isEmpty && !f.busy && !f.conversation && !f.quickRunning && f.process != nil else{f.idleRelease?.cancel();f.idleRelease=nil;return}
        guard f.idleRelease==nil else{return}
        let task=DispatchWorkItem { [weak f] in
            guard let f else{return}
            f.idleRelease=nil
            guard f.draft.isEmpty,!f.busy,!f.conversation,!f.quickRunning else{return}
            let failed=f.failed
            f.boot();f.failed=failed
        }
        f.idleRelease=task
        DispatchQueue.main.asyncAfter(deadline:.now()+(f.claude && !f.local ? 180 : 900),execute:task)
    }
    func captureFocus(){
        a.pointer=CGEvent(source:nil)?.location ?? .zero;a.pointerEnd = .zero;a.rests=Rests()
        let front=a.visibleFront
        a.icon=front?.icon;a.focus=front?.localizedName ?? "Mac"
    }
    func prepareComposer(){
        a.watchNotice=false;a.unread=false
        if !a.busy && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
        if !a.busy && !a.conversation && !a.paused {captureFocus()}
    }
    @objc func reportAccess(){
        let url=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick/access-status")
        try? (AXIsProcessTrusted() ? "enabled":"disabled").write(to:url,atomically:true,encoding:.utf8)
    }
    func applicationWillTerminate(_ n:Notification){Setup.shared.close();NotchLink.shared.stop();BackgroundView.shared.sync([]);for f in flock.all {f.stopVoice();f.detach();f.cleanImages();if let p=f.process,p.isRunning {kill(-p.processIdentifier,SIGTERM);p.terminate()}}}
}
let controller=Controller()
@main struct FlickApp { static func main(){
    if CommandLine.arguments.contains("--version") {print("Flick "+Release.current);return}
    app.delegate=controller
app.run()}}
