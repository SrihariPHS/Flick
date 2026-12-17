import AppKit
import AVFoundation

extension Agent {
    var phase:String {
        if backgroundTurn && busy && mode=="Talk" {return "Background"}
        if conversation && muted {return draft.isEmpty ? (listening ? "Muted · say “unmute”":"Muted"):"Muted · draft ready"}
        if conversation && !micWarning.isEmpty {return micWarning}
        if mode=="Choose chat" {return "Click the message box"}
        if let field=liveField {return "Typing in "+field.name}
        if hearing {return "Hearing you…"}
        if watchNotice && !busy {return "File changed"}
        if paused {return draft.isEmpty ? "Paused":"Paused · draft ready"}
        if conversation && !draft.isEmpty && !busy {return "Review draft"}
        if mode != "Talk" && !muted {return mode}
        if !waitingPhrase.isEmpty {return "Go on…"}
        if preparing {return "Starting mic"}

        if busy || quickRunning {return status}
        if failed {return "Needs attention"}
        if unread || !conversation {
            switch outcome {
            case "verified","observed":return "Done"
            case "reported":return "Check result"
            case "partial":return "Partial"
            case "stopped":return "Stopped"
            case "reply":return "Reply ready"
            case "ask":return "Your turn"
            case "retry","blocked":return "Blocked"
            default:break
            }
        }
        if muted {return "Muted"}
        if listening {return "Listening"}
        if failed {return "Needs attention"}
        if !ready {return "Connecting"}
        if !answer.isEmpty {return answer.trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix("?") ? "Your turn" : "Reply ready"}
        return "Ready"
    }
    var mark:String {
        if muted {return "mic.slash.fill"}
        if listening || preparing {return "waveform"}
        if busy {return status=="Using your Mac" ? "cursorarrow.motionlines":"ellipsis.circle"}
        if failed {return "exclamationmark.circle"}
        if paused {return "pause.circle.fill"}
        if outcome=="verified" {return "checkmark.seal.fill"}
        if outcome=="done" {return "checkmark.circle.fill"}
        if outcome=="blocked" || outcome=="retry" {return "exclamationmark.triangle.fill"}
        if !answer.isEmpty {return "text.bubble"}
        return "cursorarrow.rays"
    }
    func wantsAnswer(_ text:String)->Bool {
        let cmd=Quick.clean(normalized(text))
        return matches(cmd,#"^(what|why|when|where|who|whose|which|how|is|are|was|were|does|did|do|has|have|had|will|would|should|can i|could i|can we|could we|can you see|can you tell|any idea|any suggestions)\b"#)
            || matches(cmd,#"\b(tell me|let me know|explain|describe|summari[sz]e|translate|compare|recommend|suggest|give me an overview|answer|read out|report back|write me|list the|what s|how many|how much)\b"#)
    }
    func presentCallResult(){
        guard conversation else{return}
        let needsHelp=failed || ["ask","blocked","partial","error","retry"].contains(outcome)
        if needsHelp || reviewOnly || wantsAnswer(question+" "+updates) {
            showReply(answer)
        } else {
            unread=false
        }
    }
    func hush(){replyID+=1;replyText="";replyHeld=false}
    func showReply(_ text:String){
        guard conversation,!text.isEmpty else{return}
        replyID+=1
        let id=replyID
        let clean=text.replacingOccurrences(of:"*",with:"").replacingOccurrences(of:"\n",with:" ")
        replyText=sensitive(clean) ? "Open Flick to read the reply" : clean
        DispatchQueue.main.asyncAfter(deadline:.now()+min(45,max(8,Double(replyText.count)/12))){[weak self] in
            if self?.replyID==id && self?.replyHeld==false {self?.hush()}
        }
    }
    /// Loudness depends on the microphone, so each one keeps its own.
    static var levelKey:String {"voiceLevel."+(AVCaptureDevice.default(for:.audio)?.uniqueID ?? "")}
    func stopVoice(){
        clearCallContext();voiceBacklog=[];mode="Talk";held="";cancelPhrase()
        conversation=false;muted=false;hush()
        disconnectMic()
        if !controller.shown && !busy {controller.dismissActivity()}
    }
    func toggleMute(){
        guard conversation else{return}
        if muted {
            muted=false;caption="";level=0
            if !listening && !preparing {startListening()}
        }
        else {
            if liveField != nil || mode=="Choose chat" {leaveTyping()}
            clearCallContext();hush()
            queue+=voiceBacklog;voiceBacklog=[]
            if !waitingPhrase.isEmpty {draft += (draft.isEmpty ? "":" ")+waitingPhrase}
            cancelPhrase();muted=true;caption="";level=0;addressedUntil = .distantPast
            if hearing {hearing=false;tellHearing(false)}
            // With voice unmute on, the local ear stays open. Nothing it hears leaves this Mac.
            if voiceUnmute && listening {speechQueue.async {self.recognizer.reset()}} else {disconnectMic(keepDraft:true)}
        }
    }
    func disconnectMic(keepDraft:Bool=false){
        recording+=1
        if tapInstalled {engine.stop();engine.inputNode.removeTap(onBus:0);tapInstalled=false}
        micWarning="";caption=""
        listening=false;preparing=false;level=0
        if hearing {hearing=false;tellHearing(false)}
        let session=recording
        speechQueue.async {
            if self.recognizer.voice>0 {defaults.set(self.recognizer.voice,forKey:Agent.levelKey)}
            if keepDraft,let text=self.recognizer.finishPending() {
                DispatchQueue.main.async {
                    guard self.recording==session,self.conversation,self.muted else{return}
                    self.draft += (self.draft.isEmpty ? "":" ")+text
                    self.hint="Paused speech · review before sending"
                }
            }
            if keepDraft {self.recognizer.reset()} else {self.recognizer=Parakeet()}
        }
    }
    func voiceFailure(_ message:String){
        stopVoice();failed=true;answer=message
        if !controller.shown {controller.show()}
    }
    func voice(){
        if conversation {stopVoice();return}
        guard ready,draft.isEmpty else{return}
        if input==nil && !busy {boot(connect:true)}
        conversation=true;settings=false;failed=false;muted=false;callStarted=Date();addressedUntil = .distantPast
        DispatchQueue.global(qos:.userInitiated).async {_ = Quick.installed}
        startListening()
    }
    func startListening(){
        preparing=true;recording+=1
        let id=recording
        AVCaptureDevice.requestAccess(for:.audio){ok in DispatchQueue.main.async {
            guard self.recording==id else{return}
            guard ok else {self.voiceFailure("Allow Flick in System Settings → Privacy & Security → Microphone.");return}
            let large=self.largeSpeech
            self.speechQueue.async { [self] in
                do {
                    try self.recognizer.load(useLarge:large)
                    self.recognizer.room=self.room;self.recognizer.overVideo=self.videoMode
                    // Start a little below the last call's level, in case today is quieter.
                    self.recognizer.voice=defaults.float(forKey:Agent.levelKey)*0.85
                    self.recognizer.ignored={ [weak self] in DispatchQueue.main.async {
                        guard let self,self.recording==id,!self.muted else{return}
                        self.hearing=false;self.tellHearing(false)
                        self.cancelPreview()
                        self.caption="Skipped a quieter voice"
                        DispatchQueue.main.asyncAfter(deadline:.now()+2){if self.caption=="Skipped a quieter voice" {self.caption=""}}
                    }}
                    self.recognizer.partial={ [weak self] text in DispatchQueue.main.async {
                        guard let self,self.recording==id,self.attentive || (!self.muted && Agent.named(text) != nil) else{return}
                        // Hearing its name is enough to hold the next step while the rest is said.
                        if !self.hearing {self.hearing=true;self.tellHearing(true)}
                        if self.independentSpeech {
                            let intent=Intent.read(self.normalized(Agent.named(text) ?? text))
                            if [.stop,.pause,.hangup,.mute].contains(intent) {self.tellHearing(true,control:true)}
                        }
                        if self.mode=="Dictating" {self.previewSpeech(text)}
                        else if self.mode=="Talk" {self.previewOpening(Agent.named(text) ?? text)}
                        self.caption=sensitive(text) ? "Speech detected":String(text.suffix(65))
                    }}
                    self.recognizer.began={ [weak self] in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.pointer=CGEvent(source:nil)?.location ?? .zero;self.pointerEnd = .zero;self.phraseStarted=Date()
                        guard self.attentive else{return}
                        self.caption="";self.hearing=true;self.tellHearing(true)
                    }}
                    self.recognizer.decoded={ [weak self] text in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.pointerEnd=CGEvent(source:nil)?.location ?? .zero
                        let heard=self.hearing
                        self.hearing=false;self.finishPhrase(text)
                        if heard {self.tellHearing(false)}
                    }}
                    self.recognizer.fault={ [weak self] message in DispatchQueue.main.async {
                        if let self,self.recording==id {self.voiceFailure(message)}
                    }}
                    DispatchQueue.main.async {if self.recording==id {self.openMic(id)}}
                } catch {DispatchQueue.main.async {if self.recording==id {self.voiceFailure(error.localizedDescription)}}}
            }
        }}
    }
    func openMic(_ id:Int){
        let node=engine.inputNode
        // Beta. The system's own voice processing takes this Mac's sound out of the microphone.
        if node.isVoiceProcessingEnabled != videoMode {
            do {try node.setVoiceProcessingEnabled(videoMode)}
            catch {if videoMode {hint="Couldn’t ignore videos with this microphone. The call still works."}}
        }
        let cleaned=node.isVoiceProcessingEnabled
        if cleaned {
            node.isVoiceProcessingAGCEnabled=false
            node.voiceProcessingOtherAudioDuckingConfiguration=AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking:true,duckingLevel:.max)
        }
        lastBuffer=Date();lastSignal=Date();micWarning=""
        let format=node.outputFormat(forBus:0)
        guard format.sampleRate>0,format.channelCount>0 else {voiceFailure("No microphone available.");return}
        node.installTap(onBus:0,bufferSize:1536,format:format){[weak self] audio,_ in
            guard let self,let source=audio.floatChannelData, audio.frameLength>0,
                  // Cleaned audio can arrive with extra channels. The first one holds the voice.
                  let shape=cleaned ? AVAudioFormat(standardFormatWithSampleRate:format.sampleRate,channels:1):format,
                  let copy=AVAudioPCMBuffer(pcmFormat:shape,frameCapacity:audio.frameLength),
                  let target=copy.floatChannelData else{return}
            copy.frameLength=audio.frameLength
            for ch in 0..<Int(shape.channelCount){memcpy(target[ch],source[ch],Int(audio.frameLength)*4)}
            self.speechQueue.async {
                if !self.micTest {self.recognizer.accept(copy)}
                var peak:Float=0
                for n in stride(from:0,to:Int(copy.frameLength),by:8){peak=max(peak,abs(copy.floatChannelData![0][n]))}
                let intensity=min(1,Double(peak)*8)
                DispatchQueue.main.async {if self.recording==id {
                    self.lastBuffer=Date();self.bufferCount+=1;self.maximumLevel=max(self.maximumLevel,intensity)
                    if intensity>0.00008 {self.lastSignal=Date();self.micWarning=""}
                    self.level=self.muted ? 0:max(intensity,self.level*0.7)
                }}
            }
        }
        tapInstalled=true
        do {try engine.start()} catch {voiceFailure(error.localizedDescription);return}
        preparing=false;listening=true
        Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] timer in
            guard let self,self.recording==id,self.listening else {timer.invalidate();return}
            if Date().timeIntervalSince(self.lastBuffer)>3 {self.voiceFailure("No microphone audio. Check Sound → Input and restart the call.")}
            else if !cleaned && Date().timeIntervalSince(self.lastSignal)>5 {self.micWarning="No mic signal"}
        }
    }
    // Only a command should interrupt independent work. Keep hearing true for
    // the mic and captions, but do not set the bridge's batch hold for dictation.
    var independentSpeech:Bool {
        busy && backgroundTurn && (mode=="Dictating" || mode=="Choose chat") && accessMessage.isEmpty
    }
    func tellHearing(_ on:Bool,control:Bool=false){
        // Always release an existing hold, including when the previous utterance
        // entered dictation or a control phrase turned out to be ordinary prose.
        if on && independentSpeech && !control {return}
        guard let input,process?.isRunning==true,defaults.bool(forKey:"allowComputerUseApps"),!reviewOnly else{return}
        let front=visibleFront?.localizedName ?? ""
        guard let data=try? JSONSerialization.data(withJSONObject:["hearing":on,"focus":front]) else{return}
        pipe.async {try? input.fileHandleForWriting.write(contentsOf:data+Data([10]))}
        // The hold lasts 12 s at a time. Renew it for as long as the sentence goes on.
        guard on else{return}
        let started=phraseStarted
        DispatchQueue.main.asyncAfter(deadline:.now()+6){[weak self] in
            if let self,self.hearing,self.phraseStarted==started {self.tellHearing(true,control:control)}
        }
    }
    func finishPhrase(_ text:String){
        if muted {handleVoice(text);return}
        if normalized(text).isEmpty {cancelPreview();if attentive {micWarning="Missed that · try again"};return}
        guard attentive || Agent.named(text) != nil || [.stop,.mute,.hangup].contains(Intent.read(normalized(text))) else{cancelPreview();return}
        micWarning="";caption=sensitive(text) ? "Speech detected":String(text.suffix(65))
        let current=caption
        DispatchQueue.main.asyncAfter(deadline:.now()+2){if self.caption==current && !self.hearing {self.caption=""}}
        handleVoice(text)
    }
    func normalized(_ text:String)->String {
        text.lowercased().split(whereSeparator:{!$0.isLetter && !$0.isNumber}).joined(separator:" ")
    }
}

// Short-lived, per-call context. Only a confirmed browser launch or a launch
// already owned by the native queue can give a bare destination its meaning.
struct CallLaunch {
    let bundle:String
    let id:Int
    var completed:TimeInterval?
    func accepts(_ current:Int,running:Bool,front:String?,now:TimeInterval)->Bool {
        guard current==id else{return false}
        guard let completed else{return running}
        return !running && now-completed<12 && front==bundle
    }
}
extension Agent {
    func clearCallContext(){
        callLaunch=nil
        pendingSpeech=nil
    }
    func rejectUpdate(){
        pending=false
        defer {pendingSpeech=nil}
        guard let speech=pendingSpeech,conversation,!muted,!paused,draft==speech,!hasContext else {
            hint="Not added. Send your draft as a follow-up.";return
        }
        draft="";voiceBacklog.insert(speech,at:0)
        // An explicit rejection means the old turn did not consume the words.
        // Wait for completion instead of steering the same turn repeatedly.
        steerable=false
        if !busy {pendingSpeech=nil;drainSpeech()}
    }
    static let webHandlers:Set<String> = Set(NSWorkspace.shared.urlsForApplications(toOpen:URL(string:"https://example.org")!).compactMap{Bundle(url:$0)?.bundleIdentifier})
    func spokenSite(_ text:String)->URL? {
        let name=text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"!.")))
        guard !name.contains("\n"),!name.contains("?"),!name.contains(",") else{return nil}
        if case .site(_,let url)?=learnedAction("open "+name) {return url}
        guard let url=Quick.webDestination("open "+name),DestinationMemory.valid(url) else{return nil}
        return url
    }
    func spokenLaunch(_ command:String)->(String,URL)? {
        guard defaults.bool(forKey:"allowComputerUseApps"),!command.contains("\n"),
              let verb=["open ","launch "].first(where:command.hasPrefix) else{return nil}
        let rest=String(command.dropFirst(verb.count))
        for split in rest.indices where rest[split]==" " || rest[split]=="," {
            let name=String(rest[..<split])
            guard let id=Quick.bundle(name),Self.webHandlers.contains(id),
                  let url=spokenSite(String(rest[rest.index(after:split)...])) else{continue}
            return (id,url)
        }
        return nil
    }
    func continueLaunch(_ text:String)->Bool {
        guard conversation,!muted,!paused,!reviewOnly,!busy,!pending,!hasContext,pinned.isEmpty,
              draft.isEmpty,voiceBacklog.isEmpty,defaults.bool(forKey:"allowComputerUseApps"),
              let launch=callLaunch,launch.accepts(quickID,running:quickRunning,
                  front:NSWorkspace.shared.frontmostApplication?.bundleIdentifier,now:ProcessInfo.processInfo.systemUptime),
              Self.webHandlers.contains(launch.bundle),let url=spokenSite(text) else{return false}
        callLaunch=nil
        let step=Quick.site(launch.bundle,url)
        let goal=question+" → "+text
        activity=["goal":goal,"target":url.host ?? "","outcome":"pending"]
        if quickRunning {
            quickQueue.append(step);setupCandidate.append(step);question=goal
            nativeDecision=nil
        } else {_=enqueueQuick([step],goal)}
        return true
    }
}

// A partial is a replacement hypothesis for this utterance, not an append event.
// Only replace our own suffix. A user edit commits everything displayed so far.
struct SpeechInsertion {
    var snapshot:String
    var offset:Int
    var tail:String
    var hypothesis=""
    var frozen=0
    var displayed=""
    init(_ text:String,_ caret:Int) {
        snapshot=text;offset=caret;tail=(text as NSString).substring(from:caret)
    }
    mutating func plan(_ current:String,_ words:String,final:Bool)->(NSRange,String)? {
        guard current.hasSuffix(tail) else{return nil}
        // A cleared composer may mean navigation or a manual send. Never refill it.
        if current.isEmpty && !snapshot.isEmpty {return nil}
        if current != snapshot {
            frozen=hypothesis.split(whereSeparator:{$0.isWhitespace}).count
            displayed=""
            offset=current.utf16.count-tail.utf16.count
        }
        let remaining=words.split(whereSeparator:{$0.isWhitespace}).dropFirst(frozen).joined(separator:" ")
        let prefix=(current as NSString).substring(to:offset)
        let space=prefix.last.map{!$0.isWhitespace} == true && !remaining.isEmpty && !",.!?:;".contains(remaining.first!)
        let replacement=(space ? " ":"")+remaining
        // Keep the stable prefix in place, including emoji and composed characters.
        let shared=displayed.commonPrefix(with:replacement)
        let range=NSRange(location:offset+shared.utf16.count,length:displayed.utf16.count-shared.utf16.count)
        snapshot=prefix+replacement+tail
        hypothesis=words;displayed=replacement
        if final {offset+=replacement.utf16.count;frozen=0;displayed="";hypothesis=""}
        return (range,String(replacement.dropFirst(shared.count)))
    }
}

final class LiveField {
    let field:AXUIElement
    let window:AXUIElement
    let pid:pid_t
    let name:String
    var insertion:SpeechInsertion
    static func read(_ element:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else{return nil}
        return value
    }
    static func selection(_ field:AXUIElement)->CFRange? {
        var r=CFRange()
        guard let v=read(field,kAXSelectedTextRangeAttribute),CFGetTypeID(v)==AXValueGetTypeID(),
            AXValueGetValue(v as! AXValue,.cfRange,&r),r.location>=0,r.length>=0 else{return nil}
        return r
    }
    static func focused(_ pid:pid_t)->AXUIElement? {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.15)
        guard let v=read(app,kAXFocusedUIElementAttribute),CFGetTypeID(v)==AXUIElementGetTypeID() else{return nil}
        return (v as! AXUIElement)
    }
    init?() {
        guard let app=NSWorkspace.shared.frontmostApplication,app.processIdentifier != getpid(),
              let f=Self.focused(app.processIdentifier),
              let role=Self.read(f,kAXRoleAttribute) as? String,["AXTextArea","AXTextField"].contains(role),
              Self.read(f,kAXSubroleAttribute) as? String != "AXSecureTextField",
              Self.read(f,"AXProtectedContent") as? Bool != true,
              let w=Self.read(f,kAXWindowAttribute),CFGetTypeID(w)==AXUIElementGetTypeID(),
              let r=Self.selection(f),r.length==0,let text=Self.read(f,kAXValueAttribute) as? String,r.location<=text.utf16.count else{return nil}
        field=f;window=w as! AXUIElement;pid=app.processIdentifier;name=app.localizedName ?? "chat"
        insertion=SpeechInsertion(text,r.location)
    }
    func active()->Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid,let f=Self.focused(pid),CFEqual(field,f),
              let w=Self.read(f,kAXWindowAttribute),CFEqual(window,w),
              Self.read(f,kAXSubroleAttribute) as? String != "AXSecureTextField",
              Self.read(f,"AXProtectedContent") as? Bool != true else{return false}
        return true
    }
    func select(_ range:CFRange)->Bool {
        var r=range
        guard let v=AXValueCreate(.cfRange,&r) else{return false}
        return AXUIElementSetAttributeValue(field,kAXSelectedTextRangeAttribute as CFString,v) == .success
    }
    func update(_ words:String,final:Bool)->Bool {
        guard active(),let current=Self.read(field,kAXValueAttribute) as? String,
              let caret=Self.selection(field),caret.location+caret.length<=current.utf16.count else{return false}
        var next=insertion
        guard let (range,replacement)=next.plan(current,words,final:final) else{return false}
        if next.snapshot != current {
            let atEnd=caret.location==NSMaxRange(range) && caret.length==0
            let end=caret.location+caret.length
            // Never replace a manual selection or move a user's editing caret into a rewrite.
            if range.length>0 && !atEnd && end>range.location && caret.location<NSMaxRange(range) {
                // Keep a manual selection intact. Append only words beyond the last preview.
                next=insertion
                next.frozen=next.hypothesis.split(whereSeparator:{$0.isWhitespace}).count
                next.offset+=next.displayed.utf16.count;next.displayed=""
                insertion=next
                return update(words,final:final)
            }
            guard active(),Self.read(field,kAXValueAttribute) as? String==current else{return false}
            let needsSelection=caret.location != range.location || caret.length != range.length
            if needsSelection && !select(CFRange(location:range.location,length:range.length)) {return false}
            // Chromium acknowledges AXSelectedText without changing contenteditable.
            // Feed only Unicode text to the pinned process, never Return or clipboard paste.
            let bundle=NSRunningApplication(processIdentifier:pid)?.bundleURL
            let electron=bundle.map{FileManager.default.fileExists(atPath:$0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)} ?? false
            let web=electron || Self.read(field,"AXDOMIdentifier") != nil || ["com.google.Chrome","com.microsoft.edgemac","company.thebrowser.Browser","com.brave.Browser"].contains(NSRunningApplication(processIdentifier:pid)?.bundleIdentifier ?? "")
            // Electron and Chromium apply posted keys on their renderer thread. While speech is being
            // decoded that can take several hundred milliseconds, and giving up early drops a typed phrase.
            func settled(_ tries:Int=20,_ condition:()->Bool)->Bool {
                for _ in 0..<tries {if condition(){return true};Thread.sleep(forTimeInterval:0.006)}
                return condition()
            }
            guard settled(web ? 60:20,{guard let r=Self.selection(field) else{return false};return r.location==range.location && r.length==range.length}),
                  Self.read(field,kAXValueAttribute) as? String==current,active() else{return false}
            if web {
                guard !replacement.contains(where:{$0.isNewline}) else{_ = select(caret);return false}
                var chunk=[UInt16]()
                func emit()->Bool {
                    guard active(),let down=CGEvent(keyboardEventSource:nil,virtualKey:replacement.isEmpty ? 51:0,keyDown:true),
                          let up=CGEvent(keyboardEventSource:nil,virtualKey:replacement.isEmpty ? 51:0,keyDown:false) else{return false}
                    for e in [down,up] {
                        e.flags=[]
                        if !chunk.isEmpty {e.keyboardSetUnicodeString(stringLength:chunk.count,unicodeString:chunk)}
                        e.postToPid(pid)
                    }
                    chunk=[]
                    return true
                }
                for c in replacement {
                    if !chunk.isEmpty && chunk.count+String(c).utf16.count>20 && !emit(){return false}
                    chunk+=String(c).utf16
                }
                guard emit() else{return false}
            } else if AXUIElementSetAttributeValue(field,kAXSelectedTextAttribute as CFString,replacement as CFString) != .success {
                _ = select(caret);return false
            }
            guard settled(web ? 100:20,{Self.read(field,kAXValueAttribute) as? String==next.snapshot}) else{return false}
            let delta=replacement.utf16.count-range.length
            let restore=atEnd || caret.location>NSMaxRange(range) ? CFRange(location:caret.location+delta,length:caret.length):caret
            // An AX selection write is asynchronous in Electron. A redundant one can
            // land after the user has already moved the caret for their next edit.
            if active(),Self.read(field,kAXValueAttribute) as? String==next.snapshot,
               let actual=Self.selection(field),actual.location != restore.location || actual.length != restore.length {
                if !atEnd || actual.location==range.location {
                    guard select(restore),settled(web ? 60:20,{guard let r=Self.selection(field) else{return false};return r.location==restore.location && r.length==restore.length}) else{return false}
                }
            }
        }
        insertion=next;return true
    }
}
// End live field

extension Agent {
    static func typingRequest(_ cmd:String)->Bool {
        if ["talk to this chat","talk to another chat","talk to the other chat","type here","start typing","type as i go","type what i m saying here","type in this text box"].contains(cmd) {return true}
        return matches(cmd,#"^(?:(?:please|can you|could you) )?(?:start (?:live )?dictation|dictation mode|write exactly what i m saying|(?:start )?(?:typing|type|write|dictate)(?: (?:out )?(?:what i (?:say|m saying)|as i (?:speak|talk)|while i (?:speak|talk)|for me))?(?: (?:in|to|into) (?:here|(?:this|the|another|the other|that) (?:chat|text box|field|conversation)))?(?: (?:as|while) i (?:speak|talk))?)$"#) && !["type","write","typing"].contains(cmd)
    }
    static func endTyping(_ cmd:String)->Bool {
        ["finish dictation","end dictation","stop dictation","stop typing","finish typing","done dictating","stop dictating"].contains(cmd)
    }
    var canTypeLive:Bool {
        conversation && !muted && !reviewOnly && defaults.bool(forKey:"allowComputerUseApps") && AXIsProcessTrusted() && accessMessage.isEmpty && !quickRunning && (!busy || backgroundTurn)
    }
    func startTyping(_ cmd:String){
        clearCallContext();cancelPhrase();hush();pendingWords=""
        let choose=matches(cmd,#"\b(another|the other|that) (chat|conversation|field|text box)\b"#)
        if canTypeLive,!choose,let target=LiveField() {
            liveField=target;mode="Dictating";caption="Typing in "+target.name
        } else if canTypeLive && (choose || cmd.contains("chat") || cmd.contains("type") || cmd.contains("typing")) {
            mode="Choose chat";caption="Click the message box"
            let id=recording
            chatTicket+=1;let idTicket=chatTicket
            chatClick=NSEvent.addGlobalMonitorForEvents(matching:.leftMouseUp){[weak self] event in
                guard let point=event.cgEvent?.location else{return}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.12){
                    guard let self,self.mode=="Choose chat",self.recording==id,self.chatTicket==idTicket,self.canTypeLive,let f=LiveField(),f.hit(point) else{return}
                    self.liveField=f;self.mode="Dictating";self.caption="Typing in "+f.name
                    if !self.pendingWords.isEmpty {
                        self.writeSpeech(self.pendingWords,final:true);self.pendingWords=""
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+30){[weak self] in
                guard let self,self.recording==id,self.mode=="Choose chat",self.chatTicket==idTicket else{return}
                self.leaveTyping()
            }
        } else {
            mode="Dictating";controller.show()
        }
    }
    func leaveTyping(){
        if !pendingWords.isEmpty {draft += (draft.isEmpty ? "":" ")+pendingWords;pendingWords=""}
        mode="Talk";caption=""
    }
    func writeSpeech(_ words:String,final:Bool){
        guard let field=liveField else{return}
        guard canTypeLive,field.update(words,final:final) else {
            liveField=nil
            micWarning="Typing paused · review draft"
            if final {draft += (draft.isEmpty ? "":" ")+words}
            return
        }
    }
    func cancelPreview(){
        guard let f=liveField,!f.insertion.hypothesis.isEmpty else{return}
        writeSpeech("",final:true)
    }
    func previewSpeech(_ words:String){
        guard mode=="Dictating",liveField != nil,!onlyNamed || attentive || Agent.named(words) != nil else{return}
        let value=Agent.named(words) ?? words
        let cmd=normalized(value)
        guard !cmd.isEmpty,!Self.endTyping(cmd),![.stop,.pause,.mute,.hangup,.discard].contains(Intent.read(cmd)),
              !["finish","end","discard","done","hang","stop","pause","mute","cancel"].contains(String(cmd.split(separator:" ").first ?? "")) else{return}
        writeSpeech(value,final:false)
    }
}

extension LiveField {
    func hit(_ point:CGPoint)->Bool {
        var p=CGPoint.zero,s=CGSize.zero
        guard let v=Self.read(field,kAXPositionAttribute),CFGetTypeID(v)==AXValueGetTypeID(),
              let z=Self.read(field,kAXSizeAttribute),CFGetTypeID(z)==AXValueGetTypeID(),
              AXValueGetValue(v as! AXValue,.cgPoint,&p),AXValueGetValue(z as! AXValue,.cgSize,&s) else{return false}
        return CGRect(origin:p,size:s).contains(point)
    }
}
