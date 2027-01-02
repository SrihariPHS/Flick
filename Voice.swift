import AppKit
import AVFoundation

enum VideoAudioPolicy {
    /// The system's voice processing takes the Mac's own sound out of the microphone, but it also turns that sound down
    /// for as long as it listens. So only for those who asked for it. Otherwise the name keeps a video out: see `Playing`.
    /// Video mode never permits a raw-input fallback. Playback could otherwise
    /// be transcribed after a route change or a stalled audio engine.
    static func needsVoiceProcessing(videoMode:Bool,fallbackInput:Bool,conversation:Bool,training:Bool)->Bool {
        videoMode || (!fallbackInput && training)
    }
}

/// Is another app making sound that this Mac's microphone can hear?
enum Playing {
    static var aloud:()->Bool={others() && !headphones()}
    private static func read<T>(_ id:AudioObjectID,_ what:AudioObjectPropertySelector,_ scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal,_ value:T)->T? {
        var at=AudioObjectPropertyAddress(mSelector:what,mScope:scope,mElement:kAudioObjectPropertyElementMain),v=value,size=UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id,&at,0,nil,&size,&v)==noErr ? v:nil
    }
    private static func list(_ id:AudioObjectID,_ what:AudioObjectPropertySelector,_ scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal)->[AudioObjectID] {
        var at=AudioObjectPropertyAddress(mSelector:what,mScope:scope,mElement:kAudioObjectPropertyElementMain),size:UInt32=0
        guard AudioObjectGetPropertyDataSize(id,&at,0,nil,&size)==noErr,size>0 else{return []}
        var all=[AudioObjectID](repeating:0,count:Int(size)/MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(id,&at,0,nil,&size,&all)==noErr ? all:[]
    }
    static func others()->Bool {
        list(AudioObjectID(kAudioObjectSystemObject),kAudioHardwarePropertyProcessObjectList).contains {
            read($0,kAudioProcessPropertyIsRunningOutput,kAudioObjectPropertyScopeGlobal,UInt32(0))==1 && read($0,kAudioProcessPropertyPID,kAudioObjectPropertyScopeGlobal,pid_t(0)) != getpid()
        }
    }
    /// Headphones keep it to your ears.
    static func headphones()->Bool {
        guard let device=read(AudioObjectID(kAudioObjectSystemObject),kAudioHardwarePropertyDefaultOutputDevice,kAudioObjectPropertyScopeGlobal,AudioObjectID(0)) else{return false}
        let jack:UInt32=0x6864706e  // hdpn, the built-in jack
        if read(device,kAudioDevicePropertyDataSource,kAudioObjectPropertyScopeOutput,UInt32(0))==jack {return true}
        return list(device,kAudioDevicePropertyStreams,kAudioObjectPropertyScopeOutput).contains{read($0,kAudioStreamPropertyTerminalType,kAudioObjectPropertyScopeGlobal,UInt32(0))==kAudioStreamTerminalTypeHeadphones}
    }
}

extension Agent {
    static let noSignal="I can’t hear anything · check your mic"
    /// Paused by the provider, not by the person.
    var spent:Bool {paused && !shelf.isEmpty}
    /// Why it can’t go on by itself.
    var blocked:String {unusable ? "AI not available":"AI limit reached"}
    var taskPhase:String {
        if !accessMessage.isEmpty {return "Needs your OK"}
        if paused {return "Task paused"}
        if busy || quickRunning {
            if waitingForProgress {return "Still waiting"}
            if !status.isEmpty && status != "Working" {return status}
            return backgroundTurn ? "Working behind your windows":"Working"
        }
        if failed || ["blocked","retry"].contains(outcome) {return "Something went wrong"}
        if !micWarning.isEmpty {return micWarning}
        if preparing {return "Turning on the mic"}
        if !draft.isEmpty {return "Ready to send"}
        if !ready {return "Connecting"}
        switch outcome {
        case "verified","observed":return "Done"
        case "partial","reported":return "Have a look"
        case "ask":return "Your turn"
        default:return !replyText.isEmpty || outcome=="answer" ? "Reply ready":"Ready"
        }
    }
    var taskDetail:String {
        if !accessMessage.isEmpty {return "Allow it or not?"}
        if paused {return spent ? (unusable ? "This AI can’t be used":"You’ve reached your AI’s limit"):"Press Play to carry on"}
        if busy || quickRunning {
            if waitingForProgress {return status.isEmpty ? "Nothing new for 10 seconds":status}
            if !micWarning.isEmpty {return micWarning}
            if operationCount>0 && !quickRunning && !lastOperation.isEmpty {
                return "Step "+String(operationCount)+" · "+lastOperation
            }
            if backgroundTurn {return "Behind your windows"}
            if !focus.isEmpty && !privateMode && !taskPhase.localizedCaseInsensitiveContains(focus) {return focus}
            if let previous=trail.reversed().first(where:{$0 != status && $0 != "Working" && !$0.isEmpty}) {return "After "+previous}
            return backgroundTurn ? "Behind your windows":"Working on it"
        }
        if failed || ["blocked","retry","partial","reported"].contains(outcome) {return "Open Flick for details"}
        if !draft.isEmpty {return "Check it, then send"}
        if preparing || !ready {return "Nothing to do yet"}
        if !replyText.isEmpty {return "The answer is on screen"}
        if voiceUnmute && listening {return "Say “unmute” or type"}
        return "Type or tap the mic"
    }
    var phase:String {
        if conversation && (muted || ((busy || quickRunning) && !hearing)) {return taskPhase}
        if backgroundTurn && busy && mode=="Talk" {return "Behind your windows"}
        if conversation && !micWarning.isEmpty {return micWarning}
        if mode=="Choose chat" {return "Click the message box"}
        if let field=liveField {return "Typing in "+field.name}
        if hearing {return "Hearing you…"}
        if watchNotice && !busy {return "File changed"}
        if paused {return !draft.isEmpty ? "Paused · ready to send":spent ? "Paused · "+blocked:"Paused"}
        if conversation && !draft.isEmpty && !busy {return "Check it, then send"}
        if mode != "Talk" && !muted {return mode}
        if !waitingPhrase.isEmpty {return "Go on…"}
        if preparing {return "Turning on the mic"}

        if busy || quickRunning {return status}
        if failed {return "Something went wrong"}
        if unread || !conversation {
            switch outcome {
            case "verified","observed":return "Done"
            case "reported":return "Have a look"
            case "partial":return "Partly done"
            case "stopped":return "Stopped"
            case "reply","answer":return "Reply ready"
            case "ask":return "Your turn"
            case "retry","blocked":return "Couldn’t do it"
            default:break
            }
        }
        if muted {return "Muted"}
        if listening {return "Listening"}
        if failed {return "Something went wrong"}
        if !ready {return "Connecting"}
        if !answer.isEmpty {return answer.trimmingCharacters(in:.whitespacesAndNewlines).hasSuffix("?") ? "Your turn" : "Reply ready"}
        return "Ready"
    }
    var mark:String {
        if muted {
            if paused {return "pause.circle"}
            if failed || waitingForProgress {return "clock.badge.exclamationmark"}
            if busy || quickRunning {return "gearshape.2.fill"}
            if ["verified","observed"].contains(outcome) {return "checkmark.circle.fill"}
            return "text.bubble"
        }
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
        if muted || needsHelp || outcome=="answer" || reviewOnly || leftToThem || wantsAnswer(question+" "+updates) {
            showReply(answer)
        } else {
            unread=false
        }
    }
    func hush(){replyID+=1;replyText=""}
    func showReply(_ text:String){
        guard conversation,!text.isEmpty else{return}
        replyID+=1
        let clean=text.replacingOccurrences(of:"*",with:"").replacingOccurrences(of:"\n",with:" ")
        hiddenText=clean;folded=false
        // It stays until you speak to Flick again, fold it or end the call.
        replyText=Agent.privateReply(clean) ? Agent.hiddenReply:clean
    }
    /// Loudness depends on the microphone, so each one keeps its own.
    static var levelKey:String {"voiceLevel."+(AVCaptureDevice.default(for:.audio)?.uniqueID ?? "")}
    func stopVoice(){
        sendConsent=nil
        clearCallContext();voiceBacklog=[];mode="Talk";held="";cancelPhrase()
        conversation=false;muted=false;inline=inline && (busy || paused);hush()
        disconnectMic()
    }
    func toggleMute(){
        sendConsent=nil
        guard conversation else{return}
        if muted {
            hushed=false;muted=false;caption="";meter.level=0
            if !listening && !preparing {startListening()}
        }
        else {
            if liveField != nil || mode=="Choose chat" {leaveTyping()}
            clearCallContext()
            queue+=voiceBacklog;voiceBacklog=[]
            if !waitingPhrase.isEmpty {draft += (draft.isEmpty ? "":" ")+waitingPhrase;inline=true}
            cancelPhrase();muted=true;caption="";meter.level=0;addressedUntil = .distantPast
            if hearing {hearing=false;tellHearing(false)}
            // With voice unmute on, the local ear stays open. Nothing it hears leaves this Mac.
            if voiceUnmute && listening && !parked {speechQueue.async {self.recognizer.reset()}} else {disconnectMic(keepDraft:true)}
        }
    }
    func disconnectMic(keepDraft:Bool=false){
        newRecording();audioWatch.stop()
        releaseSpeech?.cancel();releaseSpeech=nil
        captureStarted=false;speechReady=false
        openingMic?.cancel();openingMic=nil
        tapInstalled=false
        Agent.audioHardware.async {
            if let previous=self.hardwareEngine {
                _=FlickRefusal {previous.stop();previous.inputNode.removeTap(onBus:0)}
                self.hardwareEngine=nil
            }
        }
        micWarning="";caption=""
        listening=false;preparing=false;meter.level=0
        if hearing {hearing=false;tellHearing(false)}
        let session=recording
        speechQueue.async {
            self.speechWarmup.removeAll(keepingCapacity:true);self.speechWarmupFrames=0
            if self.recognizer.training==nil && self.recognizer.voice>0 {defaults.set(self.recognizer.voice,forKey:Agent.levelKey)}
            if keepDraft,let text=self.recognizer.finishPending() {
                DispatchQueue.main.async {
                    guard self.recording==session,self.conversation,self.muted else{return}
                    self.draft += (self.draft.isEmpty ? "":" ")+text
                    self.hint="You muted while talking. Check your words, then send.";self.inline=true
                }
            }
            self.recognizer.profile=nil;self.recognizer.training=nil
            self.decoderSession=nil
            self.recognizer.reset()
        }
        // Reuse the model for reconnects and quick redials, never the last phrase.
        let release=DispatchWorkItem { [weak self] in
            guard let self,self.recording==session else{return}
            self.speechQueue.async {if self.decoderSession==nil {self.recognizer=Parakeet()}}
        }
        releaseSpeech=release
        DispatchQueue.main.asyncAfter(deadline:.now()+45,execute:release)
    }
    func voiceFailure(_ message:String){
        if training != nil {endTraining();trainingNote=message;return}
        stopVoice();failed=true;answer=message
        controller.presentActivity()
    }
    func voice(){
        guard training==nil else{return}
        if conversation {stopVoice();return}
        guard ready,draft.isEmpty else{return}
        if input==nil && !busy {boot(connect:true)}
        connectionAttempts=0;fallbackInput=false;conversation=true;failed=false;muted=false;callStarted=Date();addressedUntil = .distantPast
        DispatchQueue.global(qos:.userInitiated).async {_ = Quick.installed}
        startListening()
    }
    func startListening(){
        guard !tapInstalled,openingMic==nil else{return}
        releaseSpeech?.cancel();releaseSpeech=nil
        captureStarted=false;speechReady=false;signalSeen=false
        preparing=true;newRecording()
        let id=recording
        AVCaptureDevice.requestAccess(for:.audio){ok in DispatchQueue.main.async {
            guard self.recording==id else{return}
            guard ok else {self.waitForMicrophone(id);return}
            let session=self.training
            let personal=self.useVoiceProfile && self.hasVoiceProfile && session==nil
            let large=self.largeSpeech
            let room=self.room,video=self.videoMode
            let level=defaults.float(forKey:Agent.levelKey)*0.85
            self.speechQueue.async { [self] in
                do {
                    try self.recognizer.load(useLarge:large)
                    self.recognizer.training=session
                    self.recognizer.profile=personal ? SpeakerProfile.load():nil
                    if personal {
                        let unavailable:()->Void={ [weak self] in DispatchQueue.main.async {
                            guard let self,self.recording==id else{return}
                            self.trainingNote="Flick couldn’t use your saved voice, so it’s listening to everyone."
                            self.hint=self.trainingNote
                        }}
                        if self.recognizer.profile != nil {self.recognizer.worker.warm(failed:unavailable)}
                        else {unavailable()}
                    }
                    self.recognizer.room=room;self.recognizer.overVideo=video
                    // Start a little below the last call's level, in case today is quieter.
                    self.recognizer.voice=level
                    self.recognizer.snap={ [weak self] in DispatchQueue.main.async {
                        guard let self,self.recording==id,self.conversation,!self.testingCall,!self.muted,
                              self.mode=="Talk",!self.hearing,self.accessMessage.isEmpty,
                              let point=CGEvent(source:nil)?.location else{return}
                        Aim.shared.spotlight(point)
                    }}
                    self.recognizer.ignored={ [weak self] in DispatchQueue.main.async {
                        guard let self,self.recording==id,!self.muted else{return}
                        self.hearing=false;self.followPointer(false);self.tellHearing(false)
                        self.cancelPreview()
                        self.caption="Skipped someone else talking"
                        DispatchQueue.main.asyncAfter(deadline:.now()+2){if self.caption=="Skipped someone else talking" {self.caption=""}}
                    }}
                    self.recognizer.partial={ [weak self] text in
                        let emitted=ProcessInfo.processInfo.systemUptime
                        DispatchQueue.main.async {
                        guard ProcessInfo.processInfo.systemUptime-emitted<0.35 else{return}
                        guard let self,self.recording==id,self.attentive || (!self.muted && Agent.named(text) != nil) else{return}
                        // Hearing its name is enough to hold the next step while the rest is said.
                        if !self.hearing {self.hearing=true;self.tellHearing(true)}
                        if self.independentSpeech {
                            let intent=Intent.read(self.normalized(Agent.named(text) ?? text))
                            if [.stop,.pause,.hangup,.mute].contains(intent) {self.tellHearing(true,control:true)}
                        }
                        if self.testingCall {if self.testingRoom {self.roomResult(text,final:false)};self.caption="Heard you";return}
                        if self.mode=="Dictating" {self.previewSpeech(text)}
                        else if self.mode=="Talk" {self.previewOpening(Agent.named(text) ?? text)}
                        self.caption=sensitive(text) ? "Heard you":String(text.suffix(65))
                    }}
                    self.recognizer.began={ [weak self] in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.pointer=CGEvent(source:nil)?.location ?? .zero;self.pointerEnd = .zero;self.phraseStarted=Date();self.followPointer(self.pointing)
                        guard self.attentive else{return}
                        self.caption="";self.hearing=true;self.tellHearing(true)
                    }}
                    self.recognizer.decoded={ [weak self] text in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.pointerEnd=CGEvent(source:nil)?.location ?? .zero;self.followPointer(false)
                        let heard=self.hearing
                        self.hearing=false;self.finishPhrase(text)
                        if heard {self.tellHearing(false)}
                    }}
                    self.recognizer.fault={ [weak self] message in DispatchQueue.main.async {
                        if let self,self.recording==id {self.recoverAudio(id,message)}
                    }}
                    self.decoderSession=id
                    // Replay only audio captured for this recording. This is
                    // bounded to roughly two seconds and runs before new tap
                    // buffers, preserving the opening words in order.
                    let warmup=self.speechWarmup
                    self.speechWarmup.removeAll(keepingCapacity:true);self.speechWarmupFrames=0
                    for buffered in warmup { self.recognizer.accept(buffered) }
                    DispatchQueue.main.async {if self.recording==id {
                        self.speechReady=true;self.updateMicReadiness()
                    }}
                } catch {DispatchQueue.main.async {if self.recording==id {self.voiceFailure(error.localizedDescription)}}}
            }
            // Enqueue model setup first. PCM arriving while it loads waits on
            // the same serial queue so the opening words aren't discarded.
            self.openMic(id)
        }}
    }
    func updateMicReadiness(){
        if tapInstalled && captureStarted && (speechReady || micTest) {
            preparing=false;listening=true
        }
    }
    func openMic(_ id:Int){
        // Video mode is a safety promise. Never switch that call to raw input
        // during a reconnect, because the playback would become speech again.
        let echoCancellation = VideoAudioPolicy.needsVoiceProcessing(videoMode:videoMode,fallbackInput:fallbackInput,conversation:conversation,training:training != nil)
        let video=videoMode
        let work=DispatchWorkItem { [weak self] in
            guard let self else{return}
            let device=AVAudioEngine()
            let node=device.inputNode
            // The system's own voice processing takes this Mac's sound out of the microphone.
            if node.isVoiceProcessingEnabled != echoCancellation {
                do {try node.setVoiceProcessingEnabled(echoCancellation)}
                catch {if video {DispatchQueue.main.async {if self.recording==id {self.voiceFailure("This mic can’t ignore sound from the Mac. Turn off “Ignore videos on this Mac”, or use another mic.")}}}}
            }
            let cleaned=node.isVoiceProcessingEnabled
            if video && !cleaned {
                DispatchQueue.main.async {
                    guard self.recording==id else{return}
                    self.voiceFailure("This mic can’t ignore sound from the Mac. Turn off “Ignore videos on this Mac”, or use another mic.")
                }
                return
            }
            if cleaned {
                node.isVoiceProcessingAGCEnabled=false
                node.voiceProcessingOtherAudioDuckingConfiguration=AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking:true,duckingLevel:.min)
            }
            let output=node.outputFormat(forBus:0)
            let format=cleaned ? output:MicStreamer.tapFormat(hardware:node.inputFormat(forBus:0),node:output)
            guard format.sampleRate>0,format.channelCount>0 else {DispatchQueue.main.async {self.recoverAudio(id,"Flick can’t find a microphone.")};return}
            let hear:AVAudioNodeTapBlock={[weak self] audio,_ in
                guard let self,let source=audio.floatChannelData, audio.frameLength>0,
                      // Cleaned audio can arrive with extra channels. The first one holds the voice.
                      let shape=cleaned ? AVAudioFormat(standardFormatWithSampleRate:audio.format.sampleRate,channels:1):audio.format,
                      let copy=AVAudioPCMBuffer(pcmFormat:shape,frameCapacity:audio.frameLength),
                      let target=copy.floatChannelData else{return}
                copy.frameLength=audio.frameLength
                for ch in 0..<Int(shape.channelCount){memcpy(target[ch],source[ch],Int(audio.frameLength)*4)}
                // Timestamp capture before decoding. A busy recognizer must never
                // make a healthy input device appear disconnected.
                let arrived=ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async {
                    guard self.recording==id else{return}
                    self.audioWatch.pcm(now:arrived)
                    self.lastBuffer=Date();self.bufferCount+=1
                    if !self.captureStarted {
                        if self.testingCall {print("First buffer",id,"after",Date().timeIntervalSince(self.callStarted));fflush(stdout)}
                        self.captureStarted=true;self.updateMicReadiness()
                    }
                    self.connectionAttempts=0
                }
                self.speechQueue.async {
                    guard self.recording==id else{return}
                    if self.decoderSession==id {
                        self.recognizer.behind=ProcessInfo.processInfo.systemUptime-arrived>0.32
                        self.recognizer.accept(copy)
                    } else if self.conversation && !self.muted {
                        // Model setup and the audio tap run concurrently. Keep
                        // a small pre-roll rather than losing the first words.
                        self.speechWarmup.append(copy)
                        self.speechWarmupFrames += Int(copy.frameLength)
                        while self.speechWarmupFrames > Int(copy.format.sampleRate * 2.0),
                              let old=self.speechWarmup.first {
                            self.speechWarmup.removeFirst();self.speechWarmupFrames -= Int(old.frameLength)
                        }
                    }
                    var peak:Float=0
                    for n in stride(from:0,to:Int(copy.frameLength),by:8){peak=max(peak,abs(copy.floatChannelData![0][n]))}
                    let intensity=min(1,Double(peak)*8)
                    DispatchQueue.main.async {if self.recording==id {
                        self.maximumLevel=max(self.maximumLevel,intensity)
                        if intensity>0.00008 {
                            self.lastSignal=Date();self.signalSeen=true
                            if self.micWarning==Agent.noSignal {self.micWarning=""}
                        }
                        let next=self.muted ? 0:max(intensity,self.meter.level*0.7)
                        if next != self.meter.level {
                            self.meter.level=next
                            if self.conversation {NotchLink.shared.pushLevel(next)}
                        }
                    }}
                }
            }
            // A microphone that is just changing refuses a format it had a moment ago, by raising rather than returning.
            var refused=FlickRefusal {node.installTap(onBus:0,bufferSize:768,format:format,block:hear)}
            if refused != nil,output.sampleRate>0,output.channelCount>0,output != format {
                refused=FlickRefusal {node.removeTap(onBus:0);node.installTap(onBus:0,bufferSize:768,format:output,block:hear)}
            }
            if refused==nil {
                refused=FlickRefusal {do {try device.start()} catch {refused=error.localizedDescription}} ?? refused
            }
            if let refused {
                NSLog("Microphone refused: %@",refused)
                _=FlickRefusal {node.removeTap(onBus:0)}
                DispatchQueue.main.async {self.recoverAudio(id,"Couldn’t open the microphone. Try again.")}
                return
            }
            self.hardwareEngine=device
            DispatchQueue.main.async {
                guard self.recording==id else{return}
                self.openingMic=nil;self.engine=device;self.tapInstalled=true
                self.lastBuffer=Date();self.micWarning=""
                self.updateMicReadiness();self.watchMic(id)
            }
        }
        openingMic=work
        Agent.audioHardware.async(execute:work)
    }
    private func watchMic(_ id:Int){
        audioWatch.start(now:ProcessInfo.processInfo.systemUptime)
        lastSignal=Date()
        let watch=Timer(timeInterval:0.5,repeats:true){[weak self] timer in
            guard let self,self.recording==id,self.tapInstalled else {timer.invalidate();return}
            if self.audioWatch.check(now:ProcessInfo.processInfo.systemUptime) {
                self.recoverAudio(id,"The mic stopped working. Try again.")
            } else if self.listening && !self.muted && !self.signalSeen && Date().timeIntervalSince(self.lastSignal)>6 && self.micWarning.isEmpty {
                self.micWarning=Agent.noSignal
            }
        }
        RunLoop.main.add(watch,forMode:.common)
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
        if testingCall {
            if !normalized(text).isEmpty {hush()}
            if testingRoom {roomResult(text,final:true);return}
            if normalized(text).contains("blue") {testDecoded=true}
            return
        }
        if muted {handleVoice(text);return}
        if normalized(text).isEmpty {cancelPreview();if attentive {micWarning="Missed that · try again"};return}
        guard attentive || Agent.named(text) != nil || [.stop,.mute,.hangup].contains(Intent.read(normalized(text))) else{cancelPreview();return}
        micWarning="";caption=sensitive(text) ? "Heard you":String(text.suffix(65))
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
        guard let speech=pendingSpeech,conversation,!muted,!paused,adding==speech,!hasContext else {
            returnAdding()
            hint="Too late to add that. Press Return to send it now.";return
        }
        adding="";voiceBacklog.insert(speech,at:0)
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
        if !pendingWords.isEmpty {draft += (draft.isEmpty ? "":" ")+pendingWords;pendingWords="";inline=true}
        mode="Talk";caption=""
    }
    static func dictated(_ text:String)->String {
        let command=text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters))
        return ["comma":",","full stop":".","question mark":"?","exclamation mark":"!","semicolon":";","colon":":"][command] ?? text
    }
    func writeSpeech(_ words:String,final:Bool){
        guard let field=liveField else{return}
        guard canTypeLive,field.update(words,final:final) else {
            liveField=nil
            micWarning="Typing stopped · check your words"
            if final {draft += (draft.isEmpty ? "":" ")+words;inline=true}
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
        writeSpeech(Self.dictated(value),final:false)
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

extension Agent {
    /// Covered up on screen, in case someone is looking: a password, code, card or key. A link, a street or a
    /// distance is what you asked for, so it shows.
    static func privateReply(_ text:String)->Bool {
        matches(text,#"\b(?:passwords?|passcode|pass ?phrase|secret|api.?key|token|pin|credentials?|otp|card(?: number)?|account(?: number)?|social security|private key|(?:recovery|security|verification|login|sign[- ]in|backup)?\s?codes?)\b[^.!?\n]{0,28}?(?:\d{3,}|\b(?=[A-Za-z0-9_-]*\d)(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{6,}\b)"#)
            || matches(text,#"(?:\b\d{4}[ -]){2,}\d{2,4}\b|\b\d{12,19}\b|\b(?:password|passcode|pass ?phrase|private key|recovery code)s?(?: is|:) \S"#)
            || matches(text,#"(?<![/\w.-])(?=[A-Za-z0-9_-]*\d)(?=[A-Za-z0-9_-]*[A-Za-z])[A-Za-z0-9_-]{32,}"#)
    }
    /// Kept out of the saved history. Stricter, because it stays on disk.
    static func unsaved(_ text:String)->Bool {
        // A game score or a year is safe to keep.
        sensitive(text.replacingOccurrences(of:#"(?i)\b[0-9]{4,6} (?=chips?\b)|\b(?:19|20)[0-9]{2}\b(?![- ]?[0-9])"#,with:"",options:.regularExpression))
    }
    static func popupText(_ text:String)->String? {
        guard let prefix=text.range(of:#"(?i)^\s*(?:please )?(?:show|make|create|display|open) (?:me )?(?:a )?pop[ -]?up(?: (?:that says|saying|with|reading)\s*[:,]?|\s*:)\s+"#,options:.regularExpression) else{return nil}
        let body=text[prefix.upperBound...].trimmingCharacters(in:.whitespacesAndNewlines)
        return body.isEmpty ? nil:body
    }
    func popupCommand(_ text:String)->Bool {
        let cmd=normalized(text)
        if Markup.shared.reveal(cmd,for:self) {return true}
        if ["what is this button","what s this button","identify this button","highlight this button"].contains(cmd),
           defaults.bool(forKey:"allowComputerUseApps"),AXIsProcessTrusted(),
           let point=CGEvent(source:nil)?.location,let app=NSWorkspace.shared.frontmostApplication,
           app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let pid=app.processIdentifier,session=recording
            Aim.shared.spotlight(point)
            DispatchQueue.global(qos:.userInitiated).async {
                let hit=Quick.control(at:point,pid:pid)
                DispatchQueue.main.async { [weak self] in
                    guard let self,self.recording==session,NSWorkspace.shared.frontmostApplication?.processIdentifier==pid,
                          let now=CGEvent(source:nil)?.location,hypot(now.x-point.x,now.y-point.y)<12 else{return}
                    if let (name,box)=hit,!Agent.privateReply(name) {
                        Aim.shared.show(box,guidance:true)
                        self.hint=name
                        if self.conversation {self.showReply(name)}
                    } else {
                        self.hint="I can’t read a button name here."
                        if self.conversation {self.showReply(self.hint)}
                    }
                }
            }
            return true
        }
        if ["show cursor","show my cursor","show pointer","show my pointer","where is my cursor","where s my cursor","highlight my cursor"].contains(cmd),let point=CGEvent(source:nil)?.location {
            Aim.shared.spotlight(point);return true
        }
        if matches(cmd,#"^(?:please )?(?:hide|dismiss|clear|remove|get rid of) (?:the |these |those |all (?:the )?)?(?:highlights?|overlays?|(?:numbered )?notes on (?:my |the )?screen|numbered notes|markers?|markings?|annotations?|numbers)$"#) {Aim.shared.dismiss();Markup.shared.clear();return true}
        if ["help me fix my mac","help with my mac","fix my mac","mac help"].contains(cmd) {
            let intro="What’s going wrong? Tell me what opens by itself, show me a warning, or say “show startup apps”."
            _=popupCommand("show a popup saying "+intro)
            if conversation {showReply(intro)}
            return true
        }
        if ["show startup apps","show login items","open login items","show my startup apps","show what opens at login"].contains(cmd) {
            let opened=NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.LoginItems-Settings.extension")!)
            hint=opened ? "Look under Open at Login. Tell me which app you don’t recognise." : "Open System Settings, then General, then Login Items."
            if conversation {showReply(hint)}
            return true
        }
        if ["dismiss popup","dismiss pop up","close popup","close pop up"].contains(cmd),let panel=notePanel {
            panel.orderOut(nil);notePanel=nil;return true
        }
        guard let message=Agent.popupText(text) else{return false}
        if sensitive(message) {
            hint="That looks private, so it’s not shown here."
            if conversation {showReply(hint)}
            return true
        }
        notePanel?.orderOut(nil)
        let panel=NSPanel(contentRect:NSRect(x:0,y:0,width:370,height:200),styleMask:[.titled,.closable,.resizable,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.title="Flick";panel.level = .floating;panel.hidesOnDeactivate=false
        panel.isReleasedWhenClosed=false;panel.collectionBehavior=[.moveToActiveSpace,.fullScreenAuxiliary]
        panel.minSize=NSSize(width:260,height:130)
        let scroll=NSTextView.scrollableTextView()
        let view=scroll.documentView as! NSTextView
        view.isEditable=false;view.isSelectable=true;view.font = .systemFont(ofSize:19,weight:.medium)
        view.textContainerInset=NSSize(width:16,height:16);view.string=message
        panel.contentView=scroll
        let frame=NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)}?.visibleFrame ?? NSScreen.main!.visibleFrame
        panel.setFrameTopLeftPoint(NSPoint(x:frame.maxX-panel.frame.width-22,y:frame.maxY-22))
        notePanel=panel;panel.orderFrontRegardless()
        return true
    }
}
