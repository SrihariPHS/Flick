import AppKit
import AVFoundation

extension Agent {
    var phase:String {
        if backgroundTurn && busy {return "Background"}
        if conversation && muted {return draft.isEmpty ? "Muted":"Muted · draft ready"}
        if conversation && !micWarning.isEmpty {return micWarning}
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
            case "verified":return "Verified"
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
    func stopVoice(){
        voiceBacklog=[];mode="Talk";held="";cancelPhrase()
        conversation=false;muted=false;hush()
        disconnectMic()
        if !controller.shown && !busy {controller.dismissActivity()}
    }
    func toggleMute(){
        guard conversation else{return}
        if muted {muted=false;startListening()}
        else {
            hush()
            if !waitingPhrase.isEmpty {draft += (draft.isEmpty ? "":" ")+waitingPhrase}
            cancelPhrase();muted=true;disconnectMic(keepDraft:true)
        }
    }
    func disconnectMic(keepDraft:Bool=false){
        recording+=1
        if tapInstalled {engine.stop();engine.inputNode.removeTap(onBus:0);tapInstalled=false}
        streamed=[];micWarning="";caption=""
        listening=false;preparing=false;level=0;hearing=false
        let session=recording
        speechQueue.async {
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
        conversation=true;settings=false;failed=false;muted=false;callStarted=Date()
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
                    self.recognizer.partial={ [weak self] text in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.previewOpening(text)
                        self.caption=sensitive(text) ? "Speech detected":String(text.suffix(65))
                    }}
                    self.recognizer.began={ [weak self] in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.pointer=CGEvent(source:nil)?.location ?? .zero;self.phraseStarted=Date();self.caption="";self.hearing=true
                    }}
                    self.recognizer.decoded={ [weak self] text in DispatchQueue.main.async {
                        guard let self,self.recording==id else{return}
                        self.hearing=false;self.finishPhrase(text)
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
        lastBuffer=Date();lastSignal=Date();micWarning=""
        let format=node.outputFormat(forBus:0)
        guard format.sampleRate>0,format.channelCount>0 else {voiceFailure("No microphone available.");return}
        node.installTap(onBus:0,bufferSize:1536,format:format){[weak self] audio,_ in
            guard let self,let source=audio.floatChannelData, audio.frameLength>0,
                  let copy=AVAudioPCMBuffer(pcmFormat:format,frameCapacity:audio.frameLength),
                  let target=copy.floatChannelData else{return}
            copy.frameLength=audio.frameLength
            for ch in 0..<Int(format.channelCount){memcpy(target[ch],source[ch],Int(audio.frameLength)*4)}
            self.speechQueue.async {
                if !self.micTest {self.recognizer.accept(copy)}
                var peak:Float=0
                for n in stride(from:0,to:Int(copy.frameLength),by:8){peak=max(peak,abs(copy.floatChannelData![0][n]))}
                let intensity=min(1,Double(peak)*8)
                DispatchQueue.main.async {if self.recording==id {
                    self.lastBuffer=Date();self.bufferCount+=1;self.maximumLevel=max(self.maximumLevel,intensity)
                    if intensity>0.00008 {self.lastSignal=Date();self.micWarning=""}
                    self.level=max(intensity,self.level*0.7)
                }}
            }
        }
        tapInstalled=true
        do {try engine.start()} catch {voiceFailure(error.localizedDescription);return}
        preparing=false;listening=true
        Timer.scheduledTimer(withTimeInterval:1,repeats:true){[weak self] timer in
            guard let self,self.recording==id,self.listening else {timer.invalidate();return}
            if Date().timeIntervalSince(self.lastBuffer)>3 {self.voiceFailure("No microphone audio. Check Sound → Input and restart the call.")}
            else if Date().timeIntervalSince(self.lastSignal)>5 {self.micWarning="No mic signal"}
        }
    }
    func finishPhrase(_ text:String){
        if normalized(text).isEmpty {streamed=[];micWarning="Missed that · try again";return}
        micWarning="";caption=sensitive(text) ? "Speech detected":String(text.suffix(65))
        let current=caption
        DispatchQueue.main.asyncAfter(deadline:.now()+2){if self.caption==current && !self.hearing {self.caption=""}}
        if !finishOpening(text) {handleVoice(text)}
    }
    func normalized(_ text:String)->String {
        text.lowercased().split(whereSeparator:{!$0.isLetter && !$0.isNumber}).joined(separator:" ")
    }
}
