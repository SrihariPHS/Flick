import SwiftUI
@main struct AgentTest {
 static func main(){
  precondition(Quick.appCommands("quit chrome open safari")==[.quit("chrome"),.open("safari")])
  precondition(Quick.appCommands("opent3 code")==[.open("t3")])
  precondition(Quick.appCommands("open calculator and then quit calculator")==[.open("calculator"),.quit("calculator")])
  for phrase in ["full screen chrome","exit full screen chrome","split screen safari and chrome","minimize calculator","open youtube","open safari and play a video","do not quit safari","quit chrode","send chrome to the back","open a new tab"] {precondition(Quick.appCommands(phrase).isEmpty,phrase)}

  precondition(Quick.parse("quit chrome open safari")==[.quit("chrome"),.open("safari")])
  precondition(Quick.parse("quit chrome and then open safari and open a new tab")==[.quit("chrome"),.open("safari"),.tab])
  precondition(Quick.parse("do not quit chrome").isEmpty)
  precondition(Quick.parse("open chrome and send a message").isEmpty)
  precondition(Quick.openingPrefix("open safari")=="safari")
  precondition(Quick.openingPrefix("open safari and read the page")=="safari")
  precondition(Quick.openingPrefix("for example open safari and read")==nil)
  precondition(Quick.openingPrefix("quit chrome and open safari")==nil)
  precondition(Quick.parse("actually go to chrome and then quit safari")==[.open("chrome"),.quit("safari")])
  precondition(Quick.parse("actually go to chrome and search for trains").isEmpty)
  precondition(SpokenRoute("Actually, go to Chrome.").app=="chrome")
  precondition(Quick.parse("okay you know what open the t3 um open the t3 app")==[.open("t3")])
  precondition(Quick.parse("open t3 code")==[.open("t3")])
  precondition(Quick.parse("open calculator and open textedit")==[.open("calculator"),.open("textedit")])
  precondition(Quick.parse("open docs and open x")==[.destination(URL(string:"https://docs.google.com/")!),.destination(URL(string:"https://x.com/")!)])
  precondition(Quick.parse("open example dot org")==[.destination(URL(string:"https://example.org/")!)])
  precondition(Quick.parse("open docs and share it").isEmpty)
  precondition(Quick.destination("evil.com/path")==nil)
  precondition(Quick.parse("quit t3").isEmpty)
  precondition(SpokenRoute("Yo, um yeah, open YouTube").youtube)
  let repeated=SpokenRoute("Safari, open Safari, open it in Safari.")
  precondition(repeated.app=="safari" && repeated.rest.isEmpty)
  precondition(!SpokenRoute("Hey, do not open YouTube").youtube)
  precondition(Quick.parse("uh can you like um quit safari")==[.quit("safari")])
  precondition(Quick.parse("okay um how about this let s see uh can you open clocks")==[.open("clock")])
  precondition(Quick.installed["clock"]=="com.apple.clock")
  precondition(Quick.parse("can you not quit safari").isEmpty)
  precondition(Quick.backgroundRequested("Open Notes in the background."))
  precondition(Quick.backgroundRequested("In the background, check Clock"))
  for text in ["Open Safari","Do not open Safari in the background","Tell me what is in the background","Move this to the background","Open the background image","Open Notes in the background?"] {
    precondition(!Quick.backgroundRequested(text),text)
  }
  let a=controller.a
  do {
    let x=Agent();x.conversation=true;x.paused=true;x.checkpoint="Existing task"
    x.deliver("Add more detail")
    precondition(!controller.shown && x.draft=="Add more detail" && x.checkpoint=="Existing task")
    x.deliver("Another detail");precondition(x.queue==["Another detail"])
    x.paused=false;x.draft="";x.question="Yo, click Home";x.outcome="done";x.finishCheck();precondition(x.outcome=="partial")
    precondition(x.saveRoutine("Studio","Open Safari and open YouTube","Everywhere"))
    precondition(x.runRoutine("run studio")==[.open("safari"),.youtube("com.apple.Safari")])
    precondition(x.selectedFacts.isEmpty && !x.saveRoutine("Oops","Quit Safari","Everywhere"))
    precondition(Quick.workflow("open a new thread in t3")==[.open("t3"),.thread])
    x.book=Book();x.saveBook()
  }
  do {
    let probe=Agent()
    probe.conversation=true;probe.listening=true;probe.answer="Finished.";probe.question="Can you open Safari?"
    for state in ["verified","reported","reply"] {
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
  // Hold the executor so routing, preparation and correction can be tested without opening apps.
  do {
    let probe=Agent()
    probe.conversation=true;probe.quickRunning=true;probe.privateMode=true
    probe.previewOpening("open safari and open youtube and find")
    probe.previewOpening("open safari and open youtube and find the video")
    precondition(probe.quickQueue==steps)
    probe.finishPhrase("Open Safari and open YouTube and find the latest video")
    precondition(probe.quickQueue==steps && probe.voiceBacklog==["find the latest video"])
    probe.quickQueue=[];probe.voiceBacklog=[]
    probe.previewOpening("open safari and open clock")
    let deadline=Date().addingTimeInterval(2)
    while probe.preparedURLs["com.apple.clock"]==nil && Date()<deadline {RunLoop.current.run(until:Date().addingTimeInterval(0.02))}
    precondition(probe.preparedURLs["com.apple.clock"] != nil && probe.quickQueue == [.open("safari")])
    probe.finishPhrase("open safari and open calculator")
    precondition(probe.quickQueue == [.open("safari"),.open("calculator")])
    probe.muted=true;probe.previewOpening("open clock and open safari")
    precondition(probe.streamed.isEmpty)
  }
  if CommandLine.arguments.contains("--stream-test") {
    a.ready=true;a.conversation=true;a.learn=true;a.remember=true;a.earlyOpen=true;a.privateMode=false
    a.project="Stream test"
    func settle(){
      let until=Date().addingTimeInterval(6)
      while a.quickRunning && Date()<until {RunLoop.current.run(until:Date().addingTimeInterval(0.03))}
      precondition(!a.quickRunning && !a.busy && a.outcome=="reported",a.answer)
    }
    a.previewOpening("Open Calculator and open")
    precondition(a.streamed == [.open("calculator")])
    let first=a.quickID
    a.previewOpening("Open Calculator and open")
    precondition(a.quickQueue.isEmpty && a.quickID==first)
    a.previewOpening("Open Calculator and open Clock and then check")
    precondition(a.quickQueue == [.open("clock")])
    a.finishPhrase("Open Calculator and open Clock")
    settle()
    precondition(a.trail.count==2 && a.book.facts.filter{$0.setup != nil}.count==1)
    print("Streamed before final transcript:",a.trail)
    a.book=Book();a.loadBook()
    precondition(a.previousSetup("repeat my last setup")?.count==2)
    a.project="Other";precondition(a.previousSetup("repeat my last setup")==nil)
    a.project="Stream test";a.privateMode=true;precondition(a.previousSetup("repeat my last setup")==nil)
    a.privateMode=false;a.finishPhrase("Repeat my last setup");settle()
    precondition(a.trail.count==2)
    print("Replayed after reloading:",a.trail)
    return
  }
  precondition(Quick.parse("open chrode")==[.open("chrome")])
  precondition(Quick.parse("quit chrode").isEmpty)
  precondition(Quick.parse("open app store")==[.open("app store")])
  precondition(Quick.appName("find my").flatMap{Quick.installed[$0]}=="com.apple.findmy")
  precondition(Quick.parse("okay can you split screen safari nt3 code")==[.open("safari"),.tile("left"),.open("t3"),.tile("right")])
  precondition(Quick.parse("split screen safari n chrome")==[.open("safari"),.tile("left"),.open("chrome"),.tile("right")])
  precondition(Quick.parse("split screen safari notes").isEmpty)
  precondition(Quick.parse("okay can you full screen safari and full screen t3 code")==[.open("safari"),.fullscreen(true),.open("t3"),.fullscreen(true)])
  precondition(Quick.parse("exit full screen")==[.fullscreen(false)])
  precondition(Quick.parse("open um freeform")==[.open("freeform")])
  precondition(Quick.windowCommand("okay um can you um minimize uh t3 code")==Quick.windowCommand("minimize t3 code"))
  precondition(Quick.parse("and split screen it on the left side")==[.tile("left")])
  precondition(Quick.parse("split screen safari and chrome")==[.open("safari"),.tile("left"),.open("chrome"),.tile("right")])
  precondition(Quick.parse("your open safari")==[.open("safari")])
  precondition(Quick.parse("cool i m open safari")==[.open("safari")])
  precondition(DestinationMemory.key("open my timetable")=="my timetable")
  precondition(DestinationMemory.key("open the latest file")==nil)
  precondition(DestinationMemory.key("open mail and send it")==nil)
  precondition(!DestinationMemory.valid(URL(string:"https://example.org/path?token=abc")!))
  if CommandLine.arguments.contains("--routes") {
    _=NSApplication.shared
    a.ready=true;a.privateMode=true;a.conversation=true
    func run(_ text:String) {
      a.finishPhrase(text)
      let limit=Date().addingTimeInterval(5)
      while a.quickRunning && Date()<limit {RunLoop.current.run(until:Date().addingTimeInterval(0.05))}
      print(text,a.answer.prefix(90),a.busy,a.draft)
    }
    a.busy=true
    run("Your open Safari")
    run("And split screen it on the left side")
    run("Send Safari to the back")
    run("Bring Safari to the front")
    a.privateMode=false;a.learn=true;a.remember=true
    run("Minimize Safari")
    run("Restore Safari")
    run("Hide Safari")
    run("Bring Safari to the front")
    run("Split screen Safari and Chrome")
    print(a.book.facts.filter{$0.controlApp != nil}.map{$0.text})
    a.privateMode=false;a.remember=true;a.learn=true;a.question="Pull up my Google Chrome";a.hadTool=true;a.outcome="reported";a.firstApp="Safari"
    a.learnDestination()
    precondition(a.learnedAction("open my google chrome") != nil)
    a.book=Book();a.loadBook();precondition(a.learnedAction("open my google chrome") != nil)
    a.privateMode=true;precondition(a.learnedAction("open my google chrome")==nil)
    print("Shortcut learned, persisted, reloaded, private mode suppressed replay")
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
    precondition(a.process==nil && a.input==nil && a.ready && controller.pointerTimer==nil)
    print("Released bridge and timers")
    return
  }
  if CommandLine.arguments.contains("--foreground") {
    _ = NSApplication.shared
    for (text,bundle) in [("Open App Store","com.apple.AppStore"),("Open Find My","com.apple.findmy"),("Bring App Store to the front","com.apple.AppStore"),("Open Chrode","com.google.Chrome")] {
      let start=Date()
      precondition(a.runQuick(text))
      while a.quickRunning && Date().timeIntervalSince(start)<6 {RunLoop.current.run(until:Date().addingTimeInterval(0.04))}
      let result=NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
      print(text,result,Date().timeIntervalSince(start),result==bundle)
    }
    return
  }
  if CommandLine.arguments.contains("--launch-clock") {
    _ = NSApplication.shared
    precondition(a.runQuick("Okay, um, how about this? Let's see. Uh, can you open clocks"))
    let end=Date().addingTimeInterval(5)
    while a.quickRunning && Date()<end {RunLoop.current.run(until:Date().addingTimeInterval(0.05))}
    print("Clock launch:",a.answer,NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "")
    precondition(!NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.clock").isEmpty)
    return
  }
  precondition(Quick.windowCommand("minimize all apps") == .minimizeAll)
  precondition(Quick.windowCommand("do not minimize all apps")==nil)
  a.conversation=true;a.handleVoice("I was thinking um");precondition(a.replyText.isEmpty && !a.waitingPhrase.isEmpty && a.mode=="Talk" && a.held.isEmpty);a.cancelPhrase();a.conversation=false
  let route=SpokenRoute("Open Safari, and then open YouTube and find the latest video")
  precondition(route.app=="safari" && route.youtube && route.rest=="find the latest video")
  precondition(SpokenRoute("For example open Safari").app==nil)
  precondition(!SpokenRoute("do not open YouTube").youtube)
  a.conversation=true;a.hearing=true;a.listening=true;a.showReply("Test reply");precondition(a.hearing && a.listening && a.replyText=="Test reply");a.hush();a.hearing=false;a.listening=false;a.conversation=false
  a.focus="Finder";a.ready=true;a.input=Pipe()
  a.recentAppActions=["Opened Notes"]
  a.draft="Draw a circle"
  precondition(a.requestText.contains("Opened Notes") && a.requestText.hasPrefix("Draw a circle"))
  a.draft=""
  a.conversation=true
  for phrase in ["Full screen Chrome","Exit full screen Chrome","Send Safari to the back","Explain a browser tab"] {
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
  a.learnFrom("Actually, always use list view just this once")
  a.learnFrom("I prefer password 1234")
  precondition(a.book.facts.isEmpty)
  a.learnFrom("Actually, always use list view")
  precondition(a.memoryText.contains("list view"))
  a.focus="Safari";precondition(!a.memoryText.contains("list view"))
  let b=Agent();b.loadBook();precondition(b.book.facts.count==1)
  a.learnFrom("No, use the toolbar instead of the menu")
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
  precondition(a.pending && a.draft=="Use the other window" && a.voiceBacklog==["Sort by size"])
  a.pending=false;a.draft="";a.voiceBacklog=[]
  a.busy=false;a.handleVoice("Mute");precondition(a.muted)
  a.muted=false;a.mode="Dictating";a.handleVoice("A test sentence");precondition(a.draft=="A test sentence" && !a.busy)
  a.question="Open Finder";a.outcome="done";a.finishCheck();precondition(["verified","reported"].contains(a.outcome))
  a.question="Explain rain";a.outcome="done";a.finishCheck();precondition(a.outcome=="reply")
  precondition(InkPlan.requested("Draw me a cat",focus:"Freeform"))
  precondition(InkPlan.requested("Add whiskers",focus:"Freeform"))
  for phrase in ["Do not draw", "Draw on a new board", "Draw and send", "drawing failed", "Withdraw"] {
      precondition(!InkPlan.requested(phrase,focus:"Freeform"))
  }
  precondition(!InkPlan.requested("Draw me a cat",focus:"Safari"))
  func plan(_ paths:[[[Double]]])->InkPlan { InkPlan(pid:0,title:"test",rect:[100,40,800,600],strokes:paths) }
  precondition(plan([[[110,140],[200,260]]]).paths()?.first?.first==CGPoint(x:210,y:180))
  precondition(plan([[[10,10],[300,300]]]).paths()==nil)
  precondition(plan([[[120,140],[320,350]],[[0,0]]]).paths()==nil)
  precondition(plan(Array(repeating:[[110,140],[200,260]],count:33)).paths()==nil)
  let stalled=Agent()
  stalled.privateMode=true;stalled.ready=true;stalled.busy=true;stalled.question="Draw a cat";stalled.status="Checking the drawing"
  stalled.expectProgress(after:0.01)
  stalled.expectProgress(after:1)
  RunLoop.current.run(until:Date().addingTimeInterval(0.04))
  precondition(stalled.busy && !stalled.paused)
  stalled.accessID=0;stalled.expectProgress(after:0.01)
  RunLoop.current.run(until:Date().addingTimeInterval(0.04))
  precondition(stalled.busy && !stalled.paused)
  stalled.accessID=nil;stalled.expectProgress(after:0.01)
  RunLoop.current.run(until:Date().addingTimeInterval(0.08))
  precondition(!stalled.busy && stalled.paused && stalled.checkpoint.hasPrefix("Draw a cat") && stalled.checkpoint.contains("different inspection tool") && stalled.answer.contains("Checking the drawing"))
  print("Passed scoped persistence, privacy, intent, collection, dictation, outcome tests")
  if CommandLine.arguments.contains("--preview") {
   app.setActivationPolicy(.accessory);a.privateMode=false;a.conversation=false;a.focus="Finder"
   controller.openLibrary()
   DispatchQueue.main.asyncAfter(deadline:.now()+35){app.terminate(nil)}
   app.run()
  }
 }
}
