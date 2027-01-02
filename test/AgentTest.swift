import SwiftUI
@main struct AgentTest {
 static func main(){
  do {
    let probe=Agent(),channel=Pipe()
    probe.input=channel
    try! channel.fileHandleForReading.close()
    do {
      try channel.fileHandleForWriting.write(contentsOf:Data([10]))
      preconditionFailure("Closed bridge accepted a write")
    } catch {print("Closed bridge reported a write error without ending Flick")}
    let gate=DispatchSemaphore(value:0)
    Agent.audioHardware.async {_ = gate.wait(timeout:.now()+2)}
    probe.conversation=true;probe.listening=true;probe.tapInstalled=true
    let start=Date()
    probe.park()
    gate.signal()
    precondition(probe.parked && !probe.listening && Date().timeIntervalSince(start)<1)
    print("Park while audio queue is blocked (ms)",Date().timeIntervalSince(start)*1000)
  }
  precondition(Agent.onlyLook("only look at this page") && Agent.onlyLook("just read this") && Agent.onlyLook("look only"))
  precondition(!Agent.onlyLook("look at this page and click the button") && !Agent.onlyLook("read this and change it"))
  precondition(Quick.mapRequest("Find Manly Beach in Apple Maps")?.scheme=="maps")
  precondition(Quick.mapRequest("Show directions from Hyde Park Sydney to Town Hall Sydney in Apple Maps")?.absoluteString.contains("saddr=hyde%20park%20sydney")==true)
  precondition(Quick.mapRequest("Search Google Maps for art galleries")?.host=="www.google.com")
  precondition(MapRead.related("Town Hall Sydney","Sydney Town Hall"))
  precondition(!MapRead.related("Town Hall Sydney","Town Hall Station"))
  precondition(MapRead.categories("the Gallery",["Gallery, Museum · Sydney","Gallery, Cafe · Sydney","Another Gallery, Store · Sydney"])==["Museum","Cafe"])
  let tour=Quick.mapDetails("Find Luna Park Sydney in Apple Maps, zoom in twice, then tell me the address shown on the place card.")
  precondition(tour?.1==2 && tour?.2==true)
  for request in ["Don’t open Melbourne in Maps","Find parks in Maps then share the location","Find coffee and tell me the rating in Maps","Open it in Maps","Find a park in Maps, actually open Notes"] {precondition(Quick.mapDetails(request)==nil,request)}
  precondition(!MapRead.related("Town Hall","Opera House"))
  precondition(MapRead.related("Hyde Park Sydney","Hyde Park"))
  precondition(OutputVolume.parse("Increase the volume")==OutputVolume.Action.move(10))
  precondition(OutputVolume.parse("Set my Mac’s output volume to 50 percent.") == .set(50))
  precondition(OutputVolume.parse("Turn the volume down by 5%") == .move(-5))
  precondition(OutputVolume.parse("What's the volume?") == .read)
  precondition(Servers.clean("localhost:8080/")=="http://localhost:8080/v1" && Servers.clean("https://openrouter.ai/api/v1/chat/completions")=="https://openrouter.ai/api/v1" && Servers.clean("ai.example.com")=="https://ai.example.com/v1")
  precondition(Servers.clean("http://192.168.1.5:11434")==nil && Servers.clean("http://127.0.0.1.evil.com/v1")==nil && Servers.clean("https://me:pw@x.com")==nil && Servers.clean("")==nil)
  precondition(Servers.read(Data(#"{"data":[{"id":"qwen3"},{"id":"nomic-embed-text"}]}"#.utf8))==["qwen3"] && Servers.read(Data("<html>".utf8))==nil)
  precondition(VideoAudioPolicy.needsVoiceProcessing(videoMode:true,fallbackInput:true,conversation:true,training:false))
  // Listening leaves the volume of everything else alone.
  precondition(!VideoAudioPolicy.needsVoiceProcessing(videoMode:false,fallbackInput:false,conversation:true,training:false))
  do {
    let x=Agent();defaults.set(false,forKey:"onlyNamed");defaults.set(false,forKey:"videoMode")
    Playing.aloud={true}
    precondition(x.addressed("like and subscribe")==nil && x.addressed("Flick, scroll down")=="scroll down" && x.spokenApproval("yes",named:false)==nil)
    x.addressedUntil = .distantPast;precondition(x.addressed("stop") != nil)
    Playing.aloud={false}
    precondition(x.addressed("scroll down")=="scroll down")
  }
  precondition(!VideoAudioPolicy.needsVoiceProcessing(videoMode:false,fallbackInput:true,conversation:true,training:false))
  for phrase in ["don’t increase the volume","set volume to 150%","set volume to -1","raise YouTube volume","increase the volume and open Notes"] {precondition(OutputVolume.parse(phrase)==nil,phrase)}
  do {
    let key="approvedAppOperations",saved=defaults.object(forKey:key)
    defer {defaults.set(saved,forKey:key)}
    defaults.removeObject(forKey:key)
    let a=Agent(),channel=Pipe()
    let event=["permissionApp":"Safari","permissionTool":"state"]
    let scope=Agent.permissionScope(event)!
    precondition(Agent.permissionScope(["permissionApp":"Safari","permissionTool":"state","confirm":true])==nil)
    a.input=channel;a.conversation=true;a.onlyNamed=false;a.room = .normal;a.videoMode=false
    a.accessID=12;a.permissionKey=scope;a.accessMessage="Allow access?"
    a.phraseStarted=a.accessShown.addingTimeInterval(0.1)
    a.handleVoice("Click.")
    precondition(a.accessID==nil && a.accessMessage.isEmpty && Agent().remembers(scope))
    precondition(!a.remembers("state|Mail") && !a.remembers("act|Safari"))
    a.privateMode=true;precondition(!a.remembers(scope))
    a.accessID=13;a.permissionKey="state|Mail";a.answerAccess(true)
    a.privateMode=false;precondition(!a.remembers("state|Mail"))
    a.accessID=14;a.permissionKey="state|Mail";a.answerAccess(false)
    precondition(!a.remembers("state|Mail"))
    precondition(Agent.spokenAnswer("click accept")==true && Agent.spokenAnswer("click the link")==nil && Agent.spokenAnswer("don t click")==nil)
  }
  do {
    let a=Agent();a.input=Pipe();a.conversation=true;a.onlyNamed=false;a.mode="Talk";a.room = .normal;a.videoMode=false
    let send:[String:Any]=["confirm":true,"actionLabel":"Send","actionApp":"Mail"]
    let delete:[String:Any]=["confirm":true,"actionLabel":"Delete","actionApp":"Mail"]
    for text in ["send it allow","send this and allow","please send the email click allow"] {precondition(Agent.sendAndAllow(text))}
    for text in ["do not send it allow","send it","allow","say send it allow","send it allow and delete it"] {precondition(!Agent.sendAndAllow(text))}
    // An Allow is remembered by kind of step and app: sends for good, deletes and payments for the task.
    precondition(Agent.consequenceMemory(label:"Send",app:"Messages")! == ("allow|send|messages",true))
    precondition(Agent.consequenceMemory(label:"Press Return to send",app:"Slack")! == ("allow|send|slack",true))
    precondition(Agent.groupMemory(labels:["Send","Send to Alex"],app:"Mail")! == ("allow|send|mail",true))
    precondition(Agent.goesOut(["Send now"]) && Agent.goesOut(["Submit","Publish quiz"]))
    precondition(Agent.comesOff(["Remove Parking"],"take off Parking and send it") && Agent.comesOff(["Remove Swedish krona from rate alerts"],"take the swedish krona off my alerts"))
    for (label,words) in [("Remove Parking","take off the paint"),("Remove all","remove all of it"),("Remove","remove it"),("Delete Parking","delete parking"),("Remove account","remove my account"),("Remove Parking permanently","remove parking")] {precondition(!Agent.comesOff([label],words))}
    for labels in [[],["Send","Delete"],["Send money"],["Send £20"],["Submit order"],["Pay now"],["Send to everyone"],["Send to Trash"],["Send to Bin"],["Place order"]] {precondition(!Agent.goesOut(labels))}
    precondition(Agent.groupMemory(labels:["Send","Delete"],app:"Mail")==nil && Agent.groupMemory(labels:["Send","Uninstall"],app:"Mail")==nil && Agent.groupMemory(labels:[],app:"Mail")==nil)
    precondition(Agent.consequenceMemory(label:"Post",app:"Safari")! == ("allow|post|safari",true))
    precondition(Agent.consequenceMemory(label:"Move to Trash",app:"Finder")! == ("allow|delete|finder",false))
    precondition(Agent.consequenceMemory(label:"Place order",app:"Safari")! == ("allow|spend|safari",false))
    precondition(Agent.consequenceMemory(label:"Confirm and Pay",app:"Safari")! == ("allow|spend|safari",false))
    for label in ["Shut Down","Reset All Settings","Close Without Saving","Place bet","Uninstall","Turn off protection","Drag to a consequential destination"] {precondition(Agent.consequenceMemory(label:label,app:"Safari")==nil)}
    precondition(Agent.consequenceMemory(label:"Send",app:"your Mac")==nil)
    for words in ["Read the draft and send it to Ava","Show the invoice, then send it to Lee","Find the PDF then send it to Sam","Cancel the booking and send Mia the receipt","Stop the timer and send Lee the result","Send Lee the nearest bus stop","Send Pat the read receipt","Send me what you find","Send Rita the show times","send it","don't forget to send it","reply to Sam","post this on the forum"] {precondition(Agent.sendingAsked(words))}
    for words in ["Find the Send icon","Stop sending it","Cancel the send","Send it, stop","Send this, actually cancel","Show me the send and reply buttons","Don’t reply to Lee","Don’t text Alex","Read the reply","Send it, actually don’t","Show me the Send button","draft a reply but don't send","do not under any circumstances send this","don't worry about sending it","open my messages","write an email to Sam"] {precondition(!Agent.sendingAsked(words))}
    for text in ["send it","send","yes send it","send the message please"] {precondition(Agent.plainSend(text))}
    for text in ["send it to Sam","resend it","don't send it"] {precondition(!Agent.plainSend(text))}
    do {
        let a=Agent();a.input=Pipe()
        a.accessID=20;a.consequenceKey=("allow|send|testapp",true);a.answerAccess(true)
        precondition(a.remembers("allow|send|testapp"))
        a.accessID=21;a.consequenceKey=("allow|delete|testapp",false);a.answerAccess(true)
        precondition(a.taskApprovals.contains("allow|delete|testapp") && !a.remembers("allow|delete|testapp"))
        a.privateMode=true;a.accessID=22;a.consequenceKey=("allow|post|testapp",true);a.answerAccess(true)
        a.privateMode=false;precondition(!a.remembers("allow|post|testapp"))
    }
    a.sendConsent=("Mail",Date()+45)
    precondition(a.consumeSendConsent(send,front:"Mail") && !a.consumeSendConsent(send,front:"Mail"))
    a.sendConsent=("Mail",Date()+45);precondition(!a.consumeSendConsent(delete,front:"Mail"))
    a.sendConsent=("Mail",Date()+45);precondition(!a.consumeSendConsent(send,front:"Messages"))
    a.sendConsent=("Mail",Date()-1);precondition(!a.consumeSendConsent(send,front:"Mail"))
    a.accessID=15;a.pendingSend=false;a.accessMessage="Delete?";a.phraseStarted=Date()+0.1
    a.handleVoice("Send it, allow.");precondition(a.accessID != nil)
    a.pendingSend=true;a.accessMessage="Send?";a.phraseStarted=a.accessShown-1
    a.handleVoice("Send it, allow.");precondition(a.accessID != nil)
    a.phraseStarted=Date()+0.1;a.handleVoice("Send it, allow.");precondition(a.accessID==nil)
    // Exercise the entire speech-to-request route with an in-memory transport.
    a.input=Pipe();a.ready=true;a.privateMode=true
    a.handleVoice("Send it, allow.")
    precondition(a.busy && a.question=="send it" && a.sendConsent != nil)
    let wire=try! JSONSerialization.jsonObject(with:a.input!.fileHandleForReading.availableData) as! [String:Any]
    precondition(wire["authority"] as? String=="send it")
    a.toggleMute();precondition(a.sendConsent==nil)
  }
  do {
    let r=Parakeet();r.voice=0.04
    precondition(r.isSpeech(probability:0.56,level:0.002,continuing:false))
    for _ in 0..<40 {_=r.isSpeech(probability:0.02,level:0.012,continuing:false)}
    precondition(!r.isSpeech(probability:0.56,level:0.012,continuing:false))
    precondition(r.isSpeech(probability:0.96,level:0.03,continuing:false))
    precondition(r.isSpeech(probability:0.7,level:0.006,continuing:true))
    r.reset();precondition(r.isSpeech(probability:0.56,level:0.002,continuing:false))
    let key="approvedAppOperations",saved=defaults.object(forKey:key)
    defer {defaults.set(saved,forKey:key)}
    defaults.removeObject(forKey:key)
    let a=Agent();a.input=Pipe();a.accessID=62;a.pendingSend=true
    a.permissionKey=Agent.directSendKey(app:"Mail",bundle:"com.apple.mail")
    a.answerAccess(true)
    let b=Agent();b.conversation=true;b.room = .normal;b.videoMode=false
    precondition(b.allowsDirectSend("send it",app:"Mail",bundle:"com.apple.mail"))
    precondition(!b.allowsDirectSend("send it",app:"Mail",bundle:"fake"))
    precondition(!b.allowsDirectSend("do not send it",app:"Mail",bundle:"com.apple.mail"))
    b.privateMode=true;precondition(!b.allowsDirectSend("send it",app:"Mail",bundle:"com.apple.mail"))
  }
  do {
    let check=SpeakerCheck()
    precondition(!check.rejected)
    check.add(0.22);precondition(!check.rejected)
    check.add(0.23);precondition(check.rejected)
    check.add(0.62);precondition(!check.rejected)
    let tmp=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer {try? FileManager.default.removeItem(at:tmp)}
    let vector=[Float](repeating:1,count:512)
    try! SpeakerProfile.save(vector,to:tmp)
    let stored=SpeakerProfile.load(tmp)!
    precondition(abs(SpeakerModel.similarity(stored,stored)-1)<0.001)
    precondition((try! FileManager.default.attributesOfItem(atPath:tmp.path)[.posixPermissions] as! NSNumber).intValue==0o600)
    try! Data([1,2]).write(to:tmp);precondition(SpeakerProfile.load(tmp)==nil)
    precondition(SpeakerModel.unit([Float](repeating:0,count:512))==nil)
  }
  var snaps=SnapPair()
  let click=(0..<512).map{ i -> Float in i<14 ? (i%2==0 ? 0.2 : -0.2):0 }
  let quietBlock=[Float](repeating:0,count:512)
  precondition(!snaps.consume(click[...]))
  for _ in 0..<9 {precondition(!snaps.consume(quietBlock[...]))}
  precondition(snaps.consume(click[...]))
  for _ in 0..<64 {precondition(!snaps.consume([Float](repeating:0.1,count:512)[...]))}
  var retriesForSpeech=0
  func replaySpeech()->String? {retriesForSpeech+=1;return "Open Clock"}
  precondition(Parakeet.endpoint("Open Maps",retry:replaySpeech)=="Open Maps" && retriesForSpeech==0)
  precondition(Parakeet.endpoint("",retry:replaySpeech)=="Open Clock" && retriesForSpeech==1)
  precondition(Parakeet.endpoint(nil,retry:replaySpeech)=="Open Clock" && retriesForSpeech==2)
  precondition(Parakeet.endpoint(""){nil}==nil)
  precondition(Parakeet.navigation("Zoom in."))
  precondition(!Parakeet.navigation("Zoom in and send it"))
  precondition(!Parakeet.navigation("scroll down actually"))
  precondition(Quick.navigationEvents("cmd+return")==nil)
  precondition(Quick.gesture("find on this page") == .gesture("Find on page","key:cmd+f"))
  precondition(!Quick.gestureFits(Quick.gesture("reset zoom")!,"com.apple.mail"))
  let startClock=ProcessInfo.processInfo.systemUptime
  for _ in 0..<1000 {precondition(Quick.navigationEvents("ctrl+tab") != nil)}
  print("Native event pair preparation mean ms:",(ProcessInfo.processInfo.systemUptime-startClock))
  precondition(Agent.dictated("Question mark.")=="?")
  precondition(Agent.dictated("A comma goes here")=="A comma goes here")
  precondition(Agent.popupText("Show a pop-up saying, Remember to check the oven")=="Remember to check the oven")
  precondition(Agent.popupText("How do I show a popup?")==nil)
  precondition(Agent.popupText("Open popup menu")==nil)
  precondition(!Agent.privateReply("Started with 3000 chips."))
  precondition(!Agent.privateReply("The forecast for 26 December 2026 is 24 degrees.") && Agent.privateReply("Card 2019 4412.") && Agent.privateReply("Your PIN is 2019."))
  precondition(Agent.privateReply("Code 1234, then 3000 chips."))
  precondition(Agent.privateReply("Password 3000 chips."))
  for shown in ["The route is 16.3 km from Waterfall to Heathcote, estimated at 3 hours 51 minutes. See https://www.nationalparks.nsw.gov.au for alerts.","It is at 1420 Princes Highway, postcode 2233.","Email them at info@example.com or call 9542 0648.","Secret Creek is lovely, and the bank opens at 9.","I put the token system in the plan."] {
   precondition(!Agent.privateReply(shown),shown)
  }
  for covered in ["Your verification code is 482913.","The password is hunter2.","Card 4111 1111 1111 1111","The API key is sk_live_4fj38fj3k","Account number 38291182"] {precondition(Agent.privateReply(covered),covered)}
  do {
    let mic=Agent()
    mic.conversation=true;mic.preparing=true;mic.testingCall=true
    mic.tapInstalled=true;mic.captureStarted=true;mic.updateMicReadiness()
    precondition(!mic.listening && mic.preparing)
    mic.speechReady=true;mic.updateMicReadiness()
    precondition(mic.listening && !mic.preparing)
    mic.replyText="Earlier reply";mic.finishPhrase("Select blue")
    precondition(mic.replyText.isEmpty && mic.testDecoded)
    mic.disconnectMic()
    precondition(!mic.speechReady && !mic.captureStarted && !mic.listening)
    mic.speechReady=true;mic.updateMicReadiness()
    precondition(!mic.listening)
  }
  do {
    let a=Agent();a.conversation=true;a.ready=true;a.listening=true;a.voiceUnmute=true
    a.outcome="verified";a.answer="Opened Clock.";a.presentCallResult()
    precondition(a.replyText.isEmpty && !a.unread && a.listening && !a.muted) // a confirmed job says nothing
    a.outcome="answer";a.answer="Stopwatch is selected.";a.presentCallResult()
    precondition(a.replyText==a.answer && a.listening)
    a.outcome="";a.hush()
    a.replyText="Existing reply";a.toggleMute()
    precondition(a.muted && a.replyText=="Existing reply" && a.phase=="Reply ready")
    a.replyText="";a.busy=true;a.status="Reading Safari";a.focus="Safari"
    precondition(a.phase=="Reading Safari" && a.taskDetail=="Working on it")
    a.waitingForProgress=true
    precondition(a.phase=="Still waiting" && a.taskDetail=="Reading Safari")
    a.cancelProgressCheck()
    precondition(a.phase=="Reading Safari")
    a.accessMessage="Send?";precondition(a.phase=="Needs your OK")
    a.accessMessage="";a.paused=true;precondition(a.phase=="Task paused")
    a.busy=false;a.paused=false;a.outcome="verified";a.answer="Saved."
    a.presentCallResult()
    precondition(a.phase=="Done" && a.replyText=="Saved.")
    a.outcome="partial";precondition(a.phase=="Have a look")
    a.outcome="";a.hush();a.failed=true;precondition(a.phase=="Something went wrong")
    a.failed=false;precondition(a.phase=="Ready" && a.taskDetail.contains("unmute"))
  }
  do {
    let a=Agent();a.conversation=true;a.busy=true;a.status="Checking it worked"
    for words in ["Did you stop or are you continuing?", "Okay, what happened?", "But continue, do not stop.", "Are you still working?"] {
        a.handleVoice(words)
        precondition(a.busy && a.replyText==a.status && a.draft.isEmpty && a.voiceBacklog.isEmpty && !a.pending)
    }
    for words in ["stop","continue without photos","what happened to my draft","are you done then close it","keep going but skip step two"] {
        precondition(!Agent.checkingProgress(words))
    }
    a.operationCount=3;a.lastOperation="Using a menu";a.focus="Safari";a.hadTool=true
    precondition(a.phase=="Checking it worked" && a.taskDetail=="Step 3 · Using a menu")
    a.replyText="Earlier result"
    // The pill says what is really going on, or that it is working while there is nothing better to say.
    precondition(a.pillTitle==a.live && a.live=="Working…")
    a.say("Opening Safari");precondition(a.pillTitle=="Opening Safari");a.clearLine();precondition(a.pillTitle=="Working…")
    a.muted=true;precondition(a.pillTitle=="Working · muted");a.muted=false
    a.waitingForProgress=true;precondition(a.pillTitle=="Working…");a.waitingForProgress=false
    a.busy=false;a.answer="The requested change is still unverified.";a.outcome="partial"
    a.finishCheck()
    precondition(a.answer.contains("Safari") && a.answer.contains("using a menu") && a.outcome=="partial")
    a.answer="The requested change is still unverified. The canvas was locked."
    a.finishCheck();precondition(a.answer.contains("locked"))
  }
  let read=Agent()
  read.hadTool=true;read.outcome="answer";read.answer="The blue button is selected.";read.finishCheck()
  precondition(read.outcome=="answer" && read.answer=="The blue button is selected.")
  read.outcome="done";read.finishCheck()
  precondition(read.outcome=="partial" && read.answer.hasPrefix("The blue button"))
  func chain(_ s:String,_ host:String="www.youtube.com")->[Quick]? {
    Quick.chain(s,browser:true,host:{host},resolve:{["whatsapp","notes","safari"].contains($0) ? $0:nil})
  }
  precondition(!Quick.namedApps("read my WhatsApp messages").contains("com.apple.MobileSMS"))
  precondition(Quick.namedApps("open Messages").contains("com.apple.MobileSMS"))
  precondition(chain("leave full screen then open Notes")==[.fullscreen(false),.open("notes")])
  precondition(chain("zoom out of this window and open Notes")==[.gesture("Zoomed out","key:cmd+-"),.open("notes")])
  let zoom=Quick.gesture("Zoomed out","key:cmd+-")
  precondition(chain("Zoom out of this window, your YouTube window, don't make it full screen, and then open WhatsApp and then open WhatsApp")==[zoom,.open("whatsapp")])
  precondition(chain("zoom out of YouTube","youtube.com.example.org")==nil)
  precondition(chain("open Notes and open Safari")==[.open("notes"),.open("safari")])
  for s in ["zoom out then open WhatsApp to this chat","don't zoom out and open Notes","open Notes and then delete this","zoom out of another window","zoom in and open Safari if I ask","open WhatsApp and send it","zoom out and don't open Notes"] {precondition(chain(s)==nil,s)}
  // Old regression inputs may never trigger speculative or fuzzy local actions.
  for phrase in ["Actually, go to Chrome.", "Add whiskers", "Draw me a cat", "For example open Safari", "Hey, do not open YouTube", "Oh Draw the flower", "Oh, please sketch a tree", "Open Safari, and then open YouTube and find the latest video", "Safari, open Safari, open it in Safari.", "Yo, um yeah, open YouTube", "actually go to chrome and search for trains", "actually go to chrome and then quit safari", "and split screen it on the left side", "can you not quit safari", "cool i m open safari", "do not minimize all apps", "do not open YouTube", "do not quit chrome", "do not spliit screen safari and chrome", "exit full screen", "exit full screen safari", "for example open safari and read", "full screen safari", "maximise safari", "minimize all apps", "minimize t3 code", "okay can you full screen safari and full screen t3 code", "okay can you split screen safari nt3 code", "okay um can you um minimize uh t3 code", "okay um how about this let s see uh can you open clocks", "okay you know what open the t3 um open the t3 app", "open app store", "open calculator and open textedit", "open calculator and then quit calculator", "open chrode", "open chrome and send a message", "open docs and open x", "open docs and share it", "open example dot org", "open safari", "open safari and read the page", "open t3 code", "open um freeform", "opent3 code", "please splitt screeen chrome and safari", "quit chrode", "quit chrome and open safari", "quit chrome and then open safari and open a new tab", "quit chrome open safari", "quit t3", "spliit screen safari and chrome", "split screen safari and chrome", "split screen safari n chrome", "split screen safari notes", "uh can you like um quit safari", "your open safari"] {
    if case .open(let name)?=Quick.exactLaunch(phrase) {precondition(phrase=="open "+name || phrase=="launch "+name)}
  }
  for (text,want) in [("umm scroll down please","scroll:500"),("Go down","scroll:500"),("Okay, go down","scroll:500"),("No, I mean go up. I mean","scroll:-500"),("Nice. Scroll down","scroll:500"),("go down a bit","scroll:200"),("Go to like the next space","desktop:right"),("go to the previous desktop","desktop:left"),("scroll up a bit","scroll:-200"),("Page down","scroll:900"),("can you go back","key:cmd+["),("scroll to the bottom","key:end"),("zoom in a bit","key:cmd+="),("refresh this page","key:cmd+r")] {
    guard case .gesture(_,let step)?=Quick.gesture(text),step==want else{preconditionFailure(text)}
  }
  for text in ["scroll down to the pricing section","go down to the shops","go to the second space","move the file up","no","go back to safari and close it","copy this into notes","select all the unread emails","again","type hello","back up my files","next","do this"] {precondition(Quick.gesture(text)==nil,text)}
  precondition(Quick.gesture("again",last:.gesture("x","key:end"))==Quick.gesture("x","key:end") || Quick.gesture("again",last:.gesture("x","key:end")) == .gesture("x","key:end"))
  precondition(!Quick.gestureFits(.gesture("x","key:cmd+["),"com.apple.finder") && Quick.gestureFits(.gesture("x","key:cmd+["),"com.apple.Safari"))
  precondition(Agent.voiceLaunchCandidate("actually, open safari")=="open safari")
  precondition(Agent.voiceLaunchCandidate("to open youtube")=="open youtube")
  precondition(Agent.voiceLaunchCandidate("okay, go to youtube")=="go to youtube")
  for phrase in ["don’t open safari","why open safari?","how to open youtube","to open youtube?","actually, don’t open safari"] {precondition(Agent.voiceLaunchCandidate(phrase)==phrase)}
  precondition(Quick.exactLaunch("open settings")==Quick.open("system settings"))
  precondition(Quick.exactLaunch("open monitor")==Quick.open("activity monitor"))
  for text in ["open ings","open the settings page","open settings and turn on wifi","open this","open a new window"] {precondition(Quick.exactLaunch(text)==nil,text)}
  precondition(!Quick.namedApps("change the settings here").contains("com.apple.systempreferences"))
  let home=URL(string:"https://example.org/")!
  precondition(DestinationMemory.samePage(URL(string:"https://www.example.org"),home))
  for other in ["https://example.org/doc/1","https://example.org/?q=1","https://example.com/"] {precondition(!DestinationMemory.samePage(URL(string:other),home))}
  precondition(!DestinationMemory.samePage(nil,home))
  precondition(Quick.namedApps("do this safari task asap")==["com.apple.Safari"])
  precondition(Quick.namedApps("Chrome beside Safari")==["com.google.Chrome","com.apple.Safari"])
  precondition(Quick.aliases(in:"Safari")["chrome"]==nil)
  precondition(!Quick.namedApps("safariland").contains("com.apple.Safari"))
  precondition(Quick.installed["clock"]=="com.apple.clock")
  for text in ["Continue in the background","Can you keep working in the background?","Move this to the background"] {precondition(Quick.moveBehind(text),text)}
  for text in ["Don't work in the background","Type continue in the background","What is in the background?"] {precondition(!Quick.moveBehind(text),text)}
  precondition(Quick.backgroundRequested("Open Notes in the background."))
  for text in ["In Safari, click Expand in the background", "Please in Clock check the timer in the background.",
               "In Finder, could you please open Downloads in the background?"] {
    precondition(Quick.backgroundRequested(text),text)
  }
  for text in ["In Safari, do not click Expand in the background", "In Clock, never open it in the background",
               "In Safari, type click Expand in the background", "In Safari, click Expand in the background?",
               "In Safari, click the button in the background image", "In Safari, click Expand, not in the background",
               "In a photo, find the bird in the background", "In Safari, click Expand in the foreground"] {
    precondition(!Quick.backgroundRequested(text),text)
  }
  for (said,want) in [("allow",true),("click allow",true),("you hit allow",true),("yes",true),("deny",false),("no",false)] {precondition(Agent.spokenAnswer(said)==want,said)}
  for said in ["unmute","Unmute.","unmute yourself","Unmewed.","on mute","please unmute","unmute the microphone","hey flick unmute"] {precondition(Agent.unmuted(said),said)}
  for said in ["on mute, open Safari","unmute and delete it","unmute the video","on Monday","mute","you are on mute","and more"] {precondition(!Agent.unmuted(said),said)}
  precondition(Agent.named("Hey Flick, scroll down")=="scroll down" && Agent.named("flick open notes")=="open notes" && Agent.named("flicker test")==nil && Agent.named("open flick")==nil)
  precondition(Agent.readMeaning("when I say the hub, I mean github.com/me")?.heard=="the hub" && Agent.readMeaning("when i say allow i mean delete")==nil && Agent.readMeaning("say what I mean")==nil)
  do {
    let apps=NSWorkspace.shared.runningApplications,finder=apps.first{$0.bundleIdentifier=="com.apple.finder"}!
    for (said,op) in [("Minimize Finder","minimize"),("minimise the finder window","minimize"),("move the finder to the duck","minimize"),("send Finder to the dock.","minimize"),("hide finder","hide"),("um minimize this","minimize")] {
      let hit=Agent.windowCommand(said,running:apps,front:finder);precondition(hit?.app==finder && hit?.op==op,said)
    }
    for said in ["minimize everything","hide the details","minimize zzqx","hide my messages from Sam"] {precondition(Agent.windowCommand(said,running:apps,front:finder)==nil,said)}
  }
  do {
    let call=Agent();call.conversation=true;call.onlyNamed=true
    precondition(!call.attentive && call.addressed("welcome back to the channel")==nil)
    precondition(call.addressed("stop")=="stop" && call.addressed("Flick, open notes")=="open notes" && call.attentive)
    precondition(call.addressed("click the link below. Hey Flick, scroll down")=="scroll down")
    let edge=call.addressedUntil;precondition(call.addressed("and then close it")=="and then close it" && call.addressedUntil==edge)
    precondition(call.spokenApproval("yes",named:false)==nil && call.spokenApproval("allow",named:false)==nil && call.spokenApproval("yes",named:true)==true && call.spokenApproval("no",named:false)==false)
    call.onlyNamed=false;precondition(call.spokenApproval("yes",named:false)==true)
    call.room = .noisy;precondition(call.spokenApproval("yes",named:false)==nil && call.spokenApproval("allow",named:false)==true);call.room = .normal
    call.book=Book();call.book.facts=[Fact(scope:"Everywhere",text:"When I say “terror”, I mean “Terra”.",kind:"Meaning")]
    precondition(call.applyMeanings("use terror not terrors")=="use Terra not terrors")
    call.muted=true;precondition(!call.attentive)
  }
  for said in ["yeah","sure","okay","allow pop ups in safari","yes and open notes","open notes"] {precondition(Agent.spokenAnswer(said)==nil,said)}
  precondition(Model.short("gpt-6.3-astra")=="6.3 Astra" && Model.short("gpt-6-luna")=="6 Luna")
  let bounds=NSRect(x:-1440,y:32,width:1440,height:860)
  let clipped=NSRect(x:-350,y:870,width:486,height:76)
  let fitted=ActivityPanel.fitted(clipped,height:158,in:bounds)
  precondition(bounds.contains(fitted) && fitted.maxY==bounds.maxY)
  precondition(ActivityPanel.fitted(fitted,height:76,in:bounds).maxY==fitted.maxY)
  precondition(Quick.backgroundRequested("In the background, check Clock"))
  precondition(Quick.backgroundRequested("In the background, what tab is selected in Clock?"))
  precondition(Quick.backgroundRequested("Without interrupting me, read Clock"))
  precondition(Quick.backgroundRequested("Can you check Clock in the background?"))
  for text in ["Open Safari","Do not open Safari in the background","Tell me what is in the background","Move this to the background","Open the background image","Open Notes in the background?"] {
    precondition(!Quick.backgroundRequested(text),text)
  }
  // Incremental speech is cumulative. Keep edits, surrounding text and Unicode boundaries.
  do {
    precondition(Agent.typingRequest("type to another chat while i speak"))
    precondition(Agent.typingRequest("type what i say into this chat"))
    precondition(!Agent.typingRequest("type hello and send it"))
    precondition(!Agent.typingRequest("how do i start dictation"))
    var live=SpeechInsertion("Hi 👋!",5)
    func apply(_ current:String,_ words:String,_ final:Bool=false)->String {
      let (r,value)=live.plan(current,words,final:final)!
      return (current as NSString).replacingCharacters(in:r,with:value)
    }
    precondition(apply("Hi 👋!","the blue")=="Hi 👋 the blue!")
    precondition(apply("Hi 👋 the blue!","the green car")=="Hi 👋 the green car!")
    precondition(apply("Hi 👋 my red car!","the green car arrived")=="Hi 👋 my red car arrived!")
    precondition(apply("Hi 👋 my red car arrived!","The green car arrived.",true)=="Hi 👋 my red car arrived.!")
    precondition(live.plan("Another chat","don't insert",final:true)==nil)
    var cleared=SpeechInsertion("draft",5)
    precondition(cleared.plan("","do not refill",final:false)==nil)
  }
  do {
    let call=Agent();call.busy=true;call.backgroundTurn=true
    for mode in ["Dictating","Choose chat"] {
      call.mode=mode;precondition(call.independentSpeech)
      call.backgroundTurn=false;precondition(!call.independentSpeech);call.backgroundTurn=true
    }
    call.mode="Talk";precondition(!call.independentSpeech)
  }
  let a=controller.a
  do {
    _=NSApplication.shared
    let screen=NSScreen.screens.first{$0.frame.contains(NSEvent.mouseLocation)} ?? NSScreen.main!
    let b=screen.visibleFrame
    let pill=controller.pill
    pill.setFrame(NSRect(x:b.midX-Pill.window/2-ActivityPanel.plus,y:b.midY-(Pill.row+Pill.margin*2)/2,width:Pill.window+ActivityPanel.plus*2,height:Pill.row+Pill.margin*2),display:false)
    // The visible capsule, not its transparent window, docks eight points in.
    for dx in [-1.0,1.0] {
        for dy in [-1.0,1.0] {
            let edge=NSRect(x:b.midX+dx*(b.width/2-(Pill.window/2+Pill.margin/2+8))-Pill.window/2,
                            y:b.midY+dy*(b.height/2-(Pill.row/2+Pill.margin+8))-(Pill.row+Pill.margin*2)/2,
                            width:Pill.window,height:Pill.row+Pill.margin*2)
            let dock=pill.resting(edge,in:b,snap:true)
            let limits=b.insetBy(dx:8-Pill.margin,dy:-8)
            precondition(abs((dx < 0 ? dock.minX: dock.maxX)-(dx < 0 ? limits.minX: limits.maxX))<1)
            precondition(abs((dy < 0 ? dock.minY: dock.maxY)-(dy < 0 ? limits.minY: limits.maxY))<1)
        }
    }
    precondition(pill.resting(pill.logical,in:b,snap:true)==pill.logical)
    let moved=pill.frame
    controller.placeActivity(save:true);controller.placeActivity(reset:false)
    precondition(pill.frame==moved)
    controller.placeActivity(reset:true)
    precondition(pill.frame.maxY==b.maxY)
    // Growing near the bottom borrows room above and gives it back.
    pill.anchor=NSPoint(x:b.midX-Pill.window/2,y:b.minY+100);pill.fit(Pill.row);let rest=pill.frame.maxY
    pill.fit(300);precondition(pill.frame.maxY>=b.minY+300 && pill.frame.maxY>rest)
    pill.fit(Pill.row);precondition(abs(pill.frame.maxY-rest)<=1)
    controller.placeActivity(reset:true)
  }
  do {
    let call=Agent();call.conversation=true;call.ready=true
    defaults.set(true,forKey:"allowComputerUseApps")
    let safari="com.apple.Safari"
    call.mode="Talk";call.onlyNamed=false
    call.handleVoice("Okay, cool.")
    precondition(call.caption=="Listening" && !call.busy && !call.quickRunning && call.draft.isEmpty)
    precondition(call.fastSite(Agent.voiceLaunchCandidate("to open youtube")) != nil)
    precondition(Quick.exactLaunch(Agent.voiceLaunchCandidate("actually, open safari")) == .open("safari"))
    let launch=CallLaunch(bundle:safari,id:9,completed:100)
    precondition(launch.accepts(9,running:false,front:safari,now:101))
    precondition(!launch.accepts(9,running:false,front:safari,now:113))
    precondition(!launch.accepts(9,running:false,front:"com.apple.finder",now:101))
    precondition(!launch.accepts(10,running:false,front:safari,now:101))
    call.quickRunning=true;call.quickID=9;call.question="Open Safari"
    call.setupCandidate=[.open("safari")]
    call.callLaunch=CallLaunch(bundle:safari,id:9)
    for phrase in ["Don't open YouTube","YouTube and share it","Is YouTube open?","find a video","delete it"] {
        precondition(!call.continueLaunch(phrase))
    }
    call.finishPhrase("YouTube.")
    precondition(call.quickQueue==[.site(safari,URL(string:"https://www.youtube.com/")!)])
    precondition(call.voiceBacklog.isEmpty && call.callLaunch==nil && call.question.contains("YouTube"))
    call.finishPhrase("Find a video about how glaciers move")
    call.finishPhrase("Actually, make it about Iceland")
    precondition(call.voiceBacklog.count==2)
    call.quickRunning=false;call.input=Pipe()
    call.drainSpeech()
    precondition(call.busy && call.question=="Find a video about how glaciers move\nActually, make it about Iceland")
    let bytes=call.input!.fileHandleForReading.availableData
    let request=try! JSONSerialization.jsonObject(with:bytes) as! [String:Any]
    precondition((request["activity"] as? [String:String])?["target"]=="www.youtube.com")
    call.busy=false;call.cancelProgressCheck()
    precondition(call.spokenLaunch("open safari, github")?.1.host=="github.com")
    precondition(call.spokenLaunch("open safari example.org")?.1.host=="example.org")
    precondition(call.spokenLaunch("open calculator youtube")==nil)
    precondition(call.spokenLaunch("open safari and then delete it")==nil)
    call.callLaunch=CallLaunch(bundle:safari,id:9)
    call.handleVoice("stop")
    precondition(call.callLaunch==nil)
    defaults.removeObject(forKey:"allowComputerUseApps")
    call.clearRecent()
  }
  do {
    let x=Agent();x.conversation=true;x.paused=true;x.checkpoint="Existing task"
    x.deliver("Add more detail")
    precondition(!controller.pill.isKeyWindow && x.inline && x.draft=="Add more detail" && x.checkpoint=="Existing task")
    x.deliver("Another detail");precondition(x.queue==["Another detail"])
    x.paused=false;x.draft="";x.question="Reorder the table";x.hadTool=true;x.outcome="done";x.finishCheck();precondition(x.outcome=="partial")
    precondition(x.saveRoutine("Studio","Open Safari and open YouTube","Everywhere"))
    precondition(x.runRoutine("run studio")==[.open("safari"),.site("com.apple.Safari",URL(string:"https://www.youtube.com/")!)])
    precondition(x.selectedFacts.isEmpty && !x.saveRoutine("Oops","Quit Safari","Everywhere"))
    precondition(Quick.workflow("open a new thread in t3")==[.open("t3"),.thread])
    x.book=Book();x.saveBook()
  }
  do {
    let probe=Agent()
    probe.conversation=true;probe.listening=true;probe.answer="Finished.";probe.question="Can you open Safari?"
    for state in ["reported","reply","verified"] {
      probe.outcome=state;probe.unread=true;probe.presentCallResult()
      precondition(probe.replyText.isEmpty && !probe.unread && probe.listening)
    }
    for state in ["ask","partial","blocked","error"] {
      probe.outcome=state;probe.presentCallResult();precondition(probe.replyText==probe.answer);probe.hush()
    }
    probe.outcome="reply"
    for text in ["What is on the board?", "Explain that", "Can you tell me the time?", "Did that work?"] {
      probe.question=text;probe.presentCallResult();precondition(probe.replyText==probe.answer,text);probe.hush()
    }
    probe.handleVoice("repeat that");precondition(probe.replyText==probe.answer && probe.listening)
  }
  let steps=Quick.openingSteps(["open safari","open youtube","find my video"])
  precondition(steps == [.open("safari"),.site("com.apple.Safari",URL(string:"https://www.youtube.com/")!)])
  precondition(Quick.openingSteps(["quit safari","open chrome"]).isEmpty)
  precondition(Quick.openingSteps(["open chrode"]).isEmpty)
  precondition(Quick.openingSteps(["for example open safari"]).isEmpty)
  precondition(Quick.clauses("Open Safari, and then open Notes then search").count==3)
  do {
    let probe=Agent()
    probe.conversation=true;probe.privateMode=true;probe.ready=true;probe.input=Pipe()
    probe.previewOpening("open safari and open youtube and find")
    precondition(!probe.quickRunning && probe.quickQueue.isEmpty)
    probe.finishPhrase("Open Safari and open YouTube and find the latest video")
    precondition(probe.busy && probe.question=="Open Safari and open YouTube and find the latest video")
    precondition(Quick.exactLaunch("open calculator")==Quick.open("calculator"))
    let own=URL(fileURLWithPath:ProcessInfo.processInfo.environment["FLICK_TEST_WORK"]!)
    for text in ["open my downloads","Open downloads","can you open up my downloads please","show me the downloads folder","go to downloads."] {precondition(Quick.folder(text)==Quick.destination("downloads"),text)}
    precondition(Quick.folder("open my desktop")==Quick.destination(own.appendingPathComponent("Desktop")))
    for text in ["open the newest picture on my desktop","open my downloads and delete the old ones","open desktop pictures","downloads","open my downloads in the terminal"] {precondition(Quick.folder(text)==nil,text)}
    precondition(Quick.exactLaunch(Quick.bare("can you open calculator pls"))==Quick.open("calculator"))
    precondition(Quick.exactLaunch(Quick.bare("open calculator and do 8x8"))==nil)
    precondition(Quick.exactLaunch("Open chrode")==nil && Quick.exactLaunch("Open Calculator unless it is busy")==nil)
    let plan=["route":"windows","risk":"reversible","first":"Dictionary","second":"Font Book","placement":"right"]
    precondition(Quick.capabilities(plan)==[.open("dictionary"),.tile("right"),.open("font book"),.tile("left")])
    precondition(Quick.capabilities(plan.merging(["second":"Dictionary"]){_,b in b}).isEmpty)
    precondition(Quick.capabilities(plan.merging(["risk":"uncertain"]){_,b in b}).isEmpty)
    let memory=Agent();memory.learn=true;memory.remember=true;memory.question="Arrange my drafts by author"
    memory.activity=["goal":"Organise draft folder","remaining":"Check sort order","objects":"drafts"]
    memory.saveRecent()
    let preference=["association":"draft sorting","value":"author","choice":"Sort drafts by author","basis":"repeated","risk":"reversible"]
    memory.outcome="partial";precondition(!memory.learnDecision(preference) && memory.book.samples==nil)
    memory.outcome="verified";precondition(!memory.learnDecision(preference))
    let restarted=Agent();restarted.learn=true;restarted.remember=true;restarted.loadBook();restarted.recall()
    precondition(restarted.activity==memory.activity)
    restarted.outcome="verified";precondition(!restarted.learnDecision(preference))
    precondition(restarted.learnDecision(preference))
    precondition(restarted.memoryText.contains("Sort drafts by author"))
    let fact=restarted.book.facts.first!
    precondition(restarted.updateFact(fact.id,"Sort drafts by date"))
    restarted.loadBook()
    precondition(restarted.memoryText.contains("by date") && !restarted.memoryText.contains("by author"))
    for _ in 0..<8 {precondition(!restarted.learnDecision(preference))}
    precondition(restarted.memoryText.contains("by date") && !restarted.memoryText.contains("by author"))
    restarted.forgetFact(restarted.book.facts.first!)
    let other=preference.merging(["value":"size","choice":"Sort drafts by size"]){_,b in b}
    for choice in [other,preference,other,preference,other,preference] {precondition(!restarted.learnDecision(choice))}
    precondition(restarted.book.facts.isEmpty)
    restarted.privateMode=true;precondition(!restarted.learnDecision(preference) && restarted.memoryText.isEmpty)
    memory.book=Book();memory.saveBook();memory.clearRecent()
  }
  if CommandLine.arguments.contains("--desktop") {
    _=NSApplication.shared
    let previous=NSWorkspace.shared.frontmostApplication
    let ids=["com.apple.Dictionary","com.apple.FontBook"]
    guard ids.allSatisfy({NSRunningApplication.runningApplications(withBundleIdentifier:$0).isEmpty}) else{print("Fixtures already open");exit(2)}
    defaults.set(true,forKey:"allowComputerUseApps")
    a.ready=true;a.privateMode=true;a.conversation=false;a.claude=false
    let began=Date()
    a.draft="Give Dictionary the right half of this display and let Font Book have the other half."
    a.submit()
    var first:Double?
    while (a.busy || a.quickRunning) && Date().timeIntervalSince(began)<100 {
        RunLoop.current.run(until:Date().addingTimeInterval(0.05))
        if first==nil && ids.contains(where:{!NSRunningApplication.runningApplications(withBundleIdentifier:$0).isEmpty}) {first=Date().timeIntervalSince(began)}
    }
    print("Desktop",a.outcome,a.answer,"first",first ?? -1,"total",Date().timeIntervalSince(began))
    let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] ?? []
    var frames=[CGRect]()
    for id in ids {
        guard let instance=NSRunningApplication.runningApplications(withBundleIdentifier:id).first else{continue}
        for row in rows where row[kCGWindowOwnerPID as String] as? Int32==instance.processIdentifier && row[kCGWindowLayer as String] as? Int==0 {
            if let raw=row[kCGWindowBounds as String] as? NSDictionary,let frame=CGRect(dictionaryRepresentation:raw) {print(id,frame);frames.append(frame);break}
        }
        instance.terminate()
    }
    previous?.activate(options:[])
    a.boot()
    guard frames.count==2,frames[0].minX>=frames[1].maxX-12,abs(frames[0].width-frames[1].width)<32,a.outcome=="verified" else{exit(1)}
    return
  }
  precondition(Quick.appName("find my").flatMap{Quick.installed[$0]}=="com.apple.findmy")
  let pref=Agent();pref.learn=true
  precondition(pref.sitePreference("I told you to always open youtube in safari")?.1=="safari")
  pref.book.facts=[Fact(scope:"Everywhere",text:"Always open youtube in safari",kind:"Preference")]
  let videoURL=URL(string:"https://www.youtube.com/")!
  precondition(pref.preferredSite(videoURL)==Quick.site("com.apple.Safari",videoURL))
  pref.privateMode=true;precondition(pref.preferredSite(videoURL)==nil)
  let learner=Agent();learner.learn=true;learner.remember=true
  let domain=UUID().uuidString.lowercased()+".example.org"
  let destination=URL(string:"https://"+domain+"/")!
  precondition(learner.sitePreference("When I say visit "+domain+", open it in Chrome")?.0==domain)
  precondition(learner.browserAction("open "+domain+" in Chrome")==Quick.site("com.google.Chrome",destination))
  precondition(Quick.sameHost("www."+domain,domain) && !Quick.sameHost(domain+".net",domain))
  precondition(Quick.workflow("open safari and open "+domain)==[.open("safari"),.site("com.apple.Safari",destination)])
  for (alias,host) in Quick.sites where alias.count>5 && alias.allSatisfy({$0.isLetter}) {
      var partial=alias;partial.remove(at:partial.index(after:partial.startIndex))
      precondition(learner.sitePreference("also umm like always open "+partial+", in uhhhh Chrome")?.0==host)
  }
  precondition(learner.sitePreference("never open "+domain+" in Safari")==nil)
  precondition(learner.sitePreference("always open "+domain+" in Chrome just this time")==nil)
  precondition(learner.sitePreference("Always open "+domain+", in like uhhhhhh umm lets see safari from now on")?.0==domain)
  let oldBook=learner.book
  learner.outcome="verified";learner.question="Open X in Safari"
  learner.observeBrowser("com.apple.Safari",host:"x.com")
  precondition(learner.book.facts.isEmpty)
  let nextSession=Agent();nextSession.learn=true;nextSession.remember=true;nextSession.loadBook()
  nextSession.outcome="verified";nextSession.question="Open X in Safari"
  nextSession.observeBrowser("com.apple.Safari",host:"x.com")
  precondition(nextSession.book.facts.isEmpty)
  nextSession.observeBrowser("com.apple.Safari",host:"x.com")
  let reload=Agent();reload.learn=true;reload.loadBook()
  let xURL=URL(string:"https://x.com/")!
  precondition(reload.browserAction("go to Twitter")==Quick.site("com.apple.Safari",xURL))
  precondition(reload.browserAction("open X in Chrome")==Quick.site("com.google.Chrome",xURL))
  precondition(reload.browserAction("open X")==Quick.site("com.apple.Safari",xURL))
  precondition(reload.book.facts.first?.kind=="Inferred")
  precondition(reload.preferredSite(destination)==nil)
  reload.remember=true;reload.outcome="verified"
  for host in ["example.net","example.org"] {
    reload.question="Open "+host+" in Safari"
    reload.observeBrowser("com.apple.Safari",host:host)
  }
  precondition(reload.preferredSite(destination)==Quick.site("com.apple.Safari",destination))
  reload.question="Open the project in Safari"
  reload.activity=["siteHost":"example.org"]
  precondition(!reload.learnDecision(["risk":"reversible","basis":"explicit","alias":"project","host":"unrelated.example","browser":"Safari","choice":"Open project in Safari"]))
  reload.question="Save how you opened it in Safari as a favourite"
  reload.activity=["siteHost":"example.org"]
  let saved=["route":"preference","risk":"reversible","basis":"explicit","choice":"Open field notes in Safari","alias":"field notes","host":"example.org","browser":"Safari"]
  precondition(reload.learnDecision(saved))
  let fresh=Agent();fresh.learn=true;fresh.loadBook()
  let expected=Quick.site("com.apple.Safari",URL(string:"https://example.org/")!)
  let start=ProcessInfo.processInfo.systemUptime
  precondition(fresh.fastSite("open field notes")==expected)
  print("Saved link first lookup ms:",(ProcessInfo.processInfo.systemUptime-start)*1000)
  for bad in ["open field notes and send it","do not open field notes","open field notes?","open field notes in Chrome"] {precondition(fresh.fastSite(bad)==nil)}
  fresh.privateMode=true;precondition(fresh.fastSite("open field notes")==nil)
  fresh.privateMode=false;fresh.forgetFact(fresh.book.facts.first!)
  fresh.loadBook();precondition(fresh.fastSite("open field notes")==nil)
  learner.book=oldBook;learner.saveBook()
  precondition(DestinationMemory.key("open my timetable")=="my timetable")
  precondition(DestinationMemory.key("open the latest file")==nil)
  precondition(DestinationMemory.key("open mail and send it")==nil)
  precondition(!DestinationMemory.valid(URL(string:"https://example.org/path?token=abc")!))
  if CommandLine.arguments.contains("--teach") {
    _=NSApplication.shared
    a.ready=true;a.learn=true;a.remember=true;a.privateMode=false;a.claude=false
    a.draft="For future reference, my term galley means an unbound print proof with crop marks."
    a.submit()
    let deadline=Date().addingTimeInterval(70)
    while a.busy && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.04))}
    print("Taught",a.outcome,a.answer.prefix(180))
    guard a.outcome=="verified" else{exit(1)}
    a.boot();a.clearRecent()
    let fresh=Agent();fresh.loadBook();fresh.recall()
    guard fresh.history.isEmpty,fresh.memoryText.localizedCaseInsensitiveContains("galley") else{exit(1)}
    fresh.ready=true;fresh.draft="In my terminology, what does a galley include? Give the answer only."
    fresh.submit()
    let end=Date().addingTimeInterval(95)
    while fresh.busy && Date()<end {RunLoop.current.run(until:Date().addingTimeInterval(0.04))}
    print("Recalled",fresh.outcome,fresh.answer.prefix(180))
    fresh.boot()
    guard fresh.answer.localizedCaseInsensitiveContains("crop") else{exit(1)}
    return
  }
  if CommandLine.arguments.contains("--wake") {
    _ = NSApplication.shared
    a.boot();precondition(a.input==nil && a.ready)
    a.privateMode=true;a.history="";a.focus="Finder"
    a.draft="What is 17 plus 29? Reply with only the number. Do not use tools."
    a.send();precondition(a.busy && a.process != nil)
    let limit=Date().addingTimeInterval(65)
    while a.busy && Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.1))}
    print("Wake result",a.answer.prefix(60))
    precondition(a.answer.contains("46"))
    controller.refreshActivity()
    RunLoop.current.run(until:Date().addingTimeInterval(22))
    precondition(a.process==nil && a.input==nil && a.ready)
    print("Released bridge and timers")
    return
  }
  if CommandLine.arguments.contains("--launch") {
    _=NSApplication.shared
    let previous=NSWorkspace.shared.frontmostApplication
    let id="com.apple.calculator"
    guard NSRunningApplication.runningApplications(withBundleIdentifier:id).isEmpty else{exit(2)}
    a.ready=true;a.privateMode=true;a.draft="Open Calculator"
    let start=Date();a.submit()
    while a.quickRunning && Date().timeIntervalSince(start)<8 {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    let app=NSWorkspace.shared.frontmostApplication
    print("Local launch",a.outcome,app?.bundleIdentifier ?? "none",Date().timeIntervalSince(start))
    guard app?.bundleIdentifier==id else{exit(1)}
    app?.terminate();previous?.activate(options:[])
    guard a.outcome=="verified" && a.process==nil else{exit(1)}
    return
  }
  for text in ["open notes on the left, actually stop","Delete the old file, no wait, cancel that","open notes on the left actually stop","open the calculator. Stop."] {precondition(Agent.takenBack(text)==true,text)}
  for text in ["Open Notes on the right. Never mind.","open the calculator never mind","open notes, actually don’t"] {precondition(Agent.takenBack(text)==false,text)}
  for text in ["stop","never mind","wait, never mind","open notes","Open the file called stop","open notes and stop the music","Text Sam I'm late, never mind","play music, then stop","Write: wait, stop.","did it actually stop?","start the timer, wait ten seconds, stop","open the stopwatch and press stop","Put on Nevermind","Open Nevermind","Find my Netflix subscription and cancel that","Find the dentist appointment, and cancel that","Show me how to cancel that","Start the recording, wait ten seconds, stop","don't open notes"] {precondition(Agent.takenBack(text)==nil,text)}
  do {
    let call=Agent();call.privateMode=true;call.ready=true;call.input=Pipe();call.conversation=true
    call.handleVoice("make this window bigger, actually never mind");precondition(!call.busy && call.question.isEmpty && call.draft.isEmpty && call.waitingPhrase.isEmpty)
    call.handleVoice("make this window bigger and");precondition(!call.waitingPhrase.isEmpty)
    call.handleVoice("never mind");precondition(!call.busy && call.question.isEmpty && call.waitingPhrase.isEmpty)
    call.busy=true;call.question="Plan the trip";call.handleVoice("also open the map, never mind");precondition(call.busy && call.question=="Plan the trip")
    call.busy=false;call.conversation=false
    print("Requests taken back in the same breath are not carried out")
  }
  a.conversation=true;a.handleVoice("I was thinking um");precondition(a.replyText.isEmpty && !a.waitingPhrase.isEmpty && a.mode=="Talk" && a.held.isEmpty);a.cancelPhrase();a.conversation=false
  a.conversation=true;a.hearing=true;a.listening=true;a.showReply("Test reply");precondition(a.hearing && a.listening && a.replyText=="Test reply");a.hush();a.hearing=false;a.listening=false;a.conversation=false
  a.focus="Finder";a.ready=true;a.input=Pipe()
  a.recentAppActions=["Opened Notes"]
  a.draft="Draw a circle"
  precondition(a.requestText.contains("Opened Notes") && a.requestText.hasPrefix("Draw a circle"))
  a.draft=""
  a.conversation=true
  for phrase in ["Send Safari to the back","Explain a browser tab"] {
    a.finishPhrase(phrase)
    let deadline=Date().addingTimeInterval(1.5)
    while !a.busy && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.03))}
    precondition(a.busy && !a.quickRunning && a.question==phrase && a.recentAppActions.isEmpty,phrase)
    let bytes=a.input!.fileHandleForReading.availableData
    let request=try! JSONSerialization.jsonObject(with:bytes) as! [String:Any]
    precondition((request["text"] as? String)?.contains(phrase)==true)
    a.busy=false
  }
  a.conversation=false;a.focus="Finder"
  a.question="Actually, always use list view just this once";a.learnDecision(["basis":"once","risk":"reversible","choice":"Use list view"])
  a.question="I prefer password 1234";a.learnDecision(["basis":"explicit","risk":"reversible","choice":"Use password 1234"])
  precondition(a.book.facts.isEmpty)
  a.question="Actually, always use list view";a.project="Finder";a.learnDecision(["basis":"explicit","risk":"reversible","choice":"Use list view"]);a.project=""
  precondition(a.memoryText.contains("list view"))
  a.focus="Safari";precondition(!a.memoryText.contains("list view"))
  let b=Agent();b.loadBook();precondition(b.book.facts.count==1)
  a.question="No, use the toolbar instead of the menu";a.learnDecision(["basis":"explicit","risk":"reversible","choice":"Use the toolbar instead of the menu"])
  precondition(a.memoryText.contains("toolbar"))
  a.draft="What do I prefer in this app?"
  a.send()
  let sent=try! JSONSerialization.jsonObject(with:a.input!.fileHandleForReading.availableData) as! [String:Any]
  precondition(a.sentFacts==Set(a.selectedFacts.map(\.id)) && !a.sentFacts.isEmpty)
  precondition((sent["notes"] as? String)?.contains("toolbar")==true)
  a.busy=false
  a.privateMode=true;precondition(a.memoryText.isEmpty)
  a.conversation=true;a.handleVoice("Just listen.");a.handleVoice("Show me the red folder")
  precondition(!a.busy && a.held.contains("red folder"))
  a.handleVoice("Okay go");precondition(a.busy && a.question.contains("red folder"))
  a.handleVoice("Use the other window")
  a.handleVoice("Sort by size")
  precondition(a.voiceBacklog==["Use the other window","Sort by size"])
  a.steerable=true;a.drainSpeech()
  precondition(a.pending && a.draft=="Use the other window\nSort by size" && a.voiceBacklog.isEmpty)
  a.rejectUpdate()
  precondition(!a.pending && !a.steerable && a.draft.isEmpty && a.voiceBacklog==["Use the other window\nSort by size"])
  a.busy=false;a.drainSpeech()
  precondition(a.busy && a.question=="Use the other window\nSort by size" && a.voiceBacklog.isEmpty)
  a.cancelProgressCheck()
  a.pending=false;a.draft="";a.voiceBacklog=[]
  a.busy=false;a.handleVoice("Mute");precondition(a.muted)
  a.muted=false;a.mode="Dictating";a.handleVoice("A test sentence");precondition(a.draft=="A test sentence" && !a.busy)
  a.question="Open Finder";a.hadTool=true;a.outcome="done";a.finishCheck();precondition(a.outcome=="partial");a.hadTool=false
  a.question="Explain rain";a.outcome="done";a.finishCheck();precondition(a.outcome=="reply")
  for cut in ["i think there s a part there s a","open the","can you check my","i was wondering if","open safari and"] {precondition(Agent.brokenOff(a.normalized(cut)),cut)}
  for whole in ["press a","choose option a","what is it about","turn it on","what if","who is that for","open notes","the"] {precondition(!Agent.brokenOff(a.normalized(whole)),whole)}
  for other in ["No, I was talking to someone, sorry","I'm talking to my brother","Sorry, that wasn't for you","I wasn't talking to you"] {precondition(Agent.aside(a.normalized(other)),other)}
  for asked in ["I was talking to Sam about the report, open it","Is that for you?","Send that to someone","What was I talking to you about?"] {precondition(!Agent.aside(a.normalized(asked)),asked)}
  do {
    // A spent allowance pauses the work. Attempts that fail after it never replace it.
    let x=Agent();x.conversation=true;x.question="Plan the trip in Notes";x.updates="\nCorrection: leave earlier";x.failed=true;x.answer="Out of credits. I saved this request."
    x.shelve();precondition(x.paused && !x.failed && x.outcome=="paused" && x.checkpoint=="Plan the trip in Notes\nCorrection: leave earlier" && x.replyText==x.answer && x.phase=="Paused · AI limit reached")
    precondition(x.trail.last=="AI limit reached" && x.history.contains("AI limit reached"))
    x.paused=false;x.checkpoint="";x.question="Open the map";x.updates="";x.shelve();precondition(x.checkpoint.hasPrefix("Plan the trip"))
    x.clearCheckpoint();x.question="Open the map";x.shelve();precondition(x.checkpoint=="Open the map");x.clearCheckpoint()
    // An AI that can't be used at all isn't called a usage limit, and the offer goes once the task does.
    x.offer="Claude";x.unusable=true;x.shelve();precondition(x.phase=="Paused · AI not available" && x.taskDetail=="This AI can’t be used")
    precondition(x.trail.last=="AI not available" && x.history.contains("AI not available"))
    x.clearCheckpoint();precondition(x.offer.isEmpty && !x.unusable)
    // Words said to someone else leave no reply, no result and no trace in the conversation.
    x.history="User: Earlier\nUser: Yeah, Ben";x.question="Yeah, Ben";x.hush();x.overheard()
    precondition(x.history=="User: Earlier" && x.replyText.isEmpty && x.answer.isEmpty && x.outcome.isEmpty && x.conversation)
  }
  do {
    // Words typed while a task can't take them yet are kept, and never sent by themselves after a stop.
    let x=Agent();x.ready=true;x.busy=true;x.steerable=false;x.input=Pipe();x.privateMode=true
    x.draft="Also check my email";x.holdTyped(x.draft)
    precondition(x.draft.isEmpty && x.typedBacklog==["Also check my email"] && x.pillNote=="Added · this is next")
    x.drainTyped();precondition(x.typedBacklog.count==1)
    x.steerable=true;x.drainTyped();precondition(x.pending && x.draft=="Also check my email" && x.typedBacklog.isEmpty)
    x.pending=false;x.draft="";x.question="Sort files";x.holdTyped("Then empty the list")
    x.pauseWork();precondition(x.paused && x.draft=="Then empty the list" && x.typedBacklog.isEmpty && x.inline && x.reply.isEmpty)
    // Resuming doesn't trip over the unsent words, or lose them.
    x.input=Pipe();x.resumeWork();precondition(x.busy && !x.paused && x.draft=="Then empty the list" && x.question.contains("Sort files"))
    x.busy=false;x.cancelProgressCheck();x.draft=""
    // A short confirmation fits where you type. Anything that needs you gets room.
    x.answer="Opened Safari.";x.outcome="verified";precondition(x.brief && x.pillTitle=="Done")
    x.outcome="blocked";precondition(!x.brief && x.pillTitle=="Something went wrong")
    x.outcome="answer";x.answer=String(repeating:"word ",count:30);precondition(!x.brief && x.reply==x.answer)
    x.outcome="ask";x.answer="Which one?";precondition(!x.brief && x.pillTitle=="Your turn")
    // Drafts of an answer stay hidden until it is finished.
    x.busy=true;precondition(x.reply.isEmpty);x.busy=false
    // Nothing on a timer takes a reply away.
    x.conversation=true;x.listening=true;x.showReply("Still here");RunLoop.current.run(until:Date().addingTimeInterval(0.2))
    precondition(x.replyText=="Still here");x.showReply("Your PIN is 2019.");precondition(x.replyText==Agent.hiddenReply && x.hiddenText.contains("2019"))
    x.hush();x.conversation=false
    precondition(SettingsTab.nook(0) == .memory && SettingsTab.nook(3) == .control && SettingsTab.nook(4) == .voice)
  }
  let stalled=Agent()
  stalled.privateMode=true;stalled.ready=true;stalled.busy=true;stalled.question="Draw a cat";stalled.status="Checking the drawing"
  stalled.expectProgress(after:0.01)
  stalled.expectProgress(after:1)
  RunLoop.current.run(until:Date().addingTimeInterval(0.04))
  precondition(stalled.busy && !stalled.paused)
  stalled.accessID=0;stalled.expectProgress(after:0.01)
  RunLoop.current.run(until:Date().addingTimeInterval(0.04))
  precondition(stalled.busy && !stalled.paused)
  // The second silence in one task stops it. The first would start it again, with a real model.
  stalled.accessID=nil;stalled.pickedUp=true;stalled.expectProgress(after:0.01)
  RunLoop.current.run(until:Date().addingTimeInterval(0.08))
  precondition(!stalled.busy && stalled.paused && stalled.checkpoint.hasPrefix("Draw a cat") && stalled.checkpoint.contains("different inspection tool") && stalled.answer.contains("Checking the drawing"))
  print("Passed scoped persistence, privacy, intent, collection, dictation, outcome tests")
  if CommandLine.arguments.contains("--preview") {
   app.setActivationPolicy(.accessory);a.privateMode=false;a.conversation=false;a.focus="Finder"
   controller.openSettings(.memory)
   if let directory=ProcessInfo.processInfo.environment["FLICK_UI_CHECK"] {
    for (i,theme) in [NSAppearance.Name.aqua,.darkAqua].enumerated(){
     DispatchQueue.main.asyncAfter(deadline:.now()+Double(i)*2){
        controller.settings.appearance=NSAppearance(named:theme)
        DispatchQueue.main.asyncAfter(deadline:.now()+0.8) {
            let capture=Process()
            capture.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture")
            capture.arguments=["-x","-l",String(controller.settings.windowNumber),directory+"/memory-"+String(i)+".png"]
            try? capture.run();capture.waitUntilExit()
        }
     }
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+4){app.terminate(nil)}
   } else {DispatchQueue.main.asyncAfter(deadline:.now()+35){app.terminate(nil)}}
   app.run()
  }
 }
}
