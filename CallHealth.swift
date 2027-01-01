import AppKit
import AVFoundation

extension Agent {
    // Local, time-bounded test. No commands, transcript storage or provider.
    func testRoom(){
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else {exit(2)}
        testingRoom=true;testingCall=true;conversation=true;callStarted=Date()
        startListening()
        Timer.scheduledTimer(withTimeInterval:0.25,repeats:true){_ in
            if Date().timeIntervalSince(self.callStarted)>45 {exit(3)}
            guard self.listening,let device=self.engine else{return}
            if self.roomStart == .distantPast {
                self.roomStart=Date()
                print("READY processed",device.inputNode.isVoiceProcessingEnabled)
                fflush(stdout)
            }
            if Date().timeIntervalSince(self.roomStart)>32 {
                print("END buffers",self.bufferCount,"restarts",self.reconnects)
                device.stop();exit(0)
            }
        }
    }
    func roomResult(_ text:String,final:Bool){
        let words=normalized(text).split(separator:" ")
        let expected=["blue","umbrella","beside","green","window","seven","7","purple","flowers","kitchen","table"]
        print("t",Int(Date().timeIntervalSince(roomStart)),final ? "final":"partial",words.count,"matches",expected.filter{words.contains(Substring($0))})
        fflush(stdout)
    }
    static func openMicrophoneSettings(){PermissionBar.shared.ask(.microphone)}
    /// Only on the first call on a new Mac, and only if it comes before the speech model has.
    static var gettingSpeech:String? {
        if case .getting(let part,_)=Supplies.shared.speech {return "Getting speech ready · \(Int(part*100))%"}
        return nil
    }
    func waitForMicrophone(_ id:Int){
        guard conversation else {voiceFailure("Flick isn’t allowed to use the microphone. Turn it on in System Settings, under Privacy & Security.");return}
        micWarning="Turn on Flick in the Microphone list"
        Agent.openMicrophoneSettings()
        Timer.scheduledTimer(withTimeInterval:0.7,repeats:true){[weak self] timer in
            guard let self,self.recording==id,self.conversation else {timer.invalidate();return}
            guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else{return}
            timer.invalidate();self.startListening()
        }
    }
    func transportFailure(_ message:String){
        failed=true;answer=message;busy=false
        if conversation {showReply("The AI disconnected. I’m still listening. Check what was done, then ask again.")}
        else {controller.presentActivity()}
    }
    func recoverAudio(_ id:Int,_ reason:String){
        guard recording==id else{return}
        guard conversation else {voiceFailure(reason);return}
        if testingCall {print("Recovering",id,reason,"last buffer age",Date().timeIntervalSince(lastBuffer));fflush(stdout)}
        disconnectMic()
        cancelPreview();cancelPhrase()
        reconnects+=1;connectionAttempts+=1
        // A single route change or stalled tap does not imply broken voice processing.
        // Try raw input only when a fresh processed engine also failed to start.
        // Raw input is acceptable for an ordinary call, but it would let
        // playback back into a video-mode call after a route change.
        fallbackInput = !videoMode && connectionAttempts.isMultiple(of:2)
        preparing=true;micWarning="Reconnecting microphone…"
        let session=recording
        let delay=min(8.0,0.4*pow(2.0,Double(min(connectionAttempts-1,5))))
        DispatchQueue.main.asyncAfter(deadline:.now()+delay){[weak self] in
            guard let self,self.conversation,self.recording==session else{return}
            if self.muted && !self.voiceUnmute {self.preparing=false;return}
            self.startListening()
        }
    }

    // Real input and recognizer, no provider connection, no transcript storage
    // or command dispatch. Simulate a device stall by stopping the engine.
    func exerciseCall(){
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else{exit(2)}
        testingCall=true;conversation=true;callStarted=Date();startListening()
        var phase=0,baseline=0,injected=false
        let fixture=ProcessInfo.processInfo.environment["FLICK_TEST_SPEECH"]
        var phaseStart=Date()
        let start=Date()
        Timer.scheduledTimer(withTimeInterval:0.2,repeats:true){timer in
            if Date().timeIntervalSince(start)>60 {print("Timeout",phase,self.bufferCount,self.reconnects);exit(3)}
            guard self.listening,self.bufferCount-baseline>=25,phase != 1 || self.reconnects>0 else{return}
            if let fixture,!injected {
                injected=true
                self.testDecoded=false
                self.replyText="Earlier reply"
                self.speechQueue.async {
                    do {
                        let file=try AVAudioFile(forReading:URL(fileURLWithPath:fixture))
                        guard let block=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1536) else {exit(6)}
                        self.recognizer.reset()
                        while file.framePosition<file.length {
                            try file.read(into:block)
                            self.recognizer.accept(block)
                        }
                        self.recognizer.feed(Array(repeating:0,count:32000))
                    } catch {exit(7)}
                }
                return
            }
            if fixture != nil && (!self.testDecoded || !self.replyText.isEmpty) {return}
            guard let device=self.engine else{return}
            print("phase",phase,"seconds",Date().timeIntervalSince(phaseStart),"decoded",self.testDecoded,"buffers",self.bufferCount,"signal",self.maximumLevel>0,"AEC",device.inputNode.isVoiceProcessingEnabled,"minimalDucking",device.inputNode.voiceProcessingOtherAudioDuckingConfiguration.duckingLevel == .min,"restarts",self.reconnects)
            baseline=self.bufferCount;injected=false;phaseStart=Date();self.maximumLevel=0
            if phase==0 {
                self.testDecoded=false
                device.stop();phase=1;return
            }
            if phase==1 {
                guard self.reconnects==1 else{exit(4)}
                self.stopVoice();self.conversation=true;self.fallbackInput=false;self.startListening();phase=2;return
            }
            timer.invalidate();self.stopVoice()
            DispatchQueue.main.asyncAfter(deadline:.now()+1){print("ended",!self.listening && !self.conversation);exit(self.listening ? 5:0)}
        }
    }
}
