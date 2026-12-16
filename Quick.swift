import AppKit

enum Quick:Equatable {
    case thread, site(String,URL), fullscreen(Bool), openBundle(String,String), tile(String), destination(URL), open(String), quit(String), tab, youtube(String), window(pid_t,String), minimizeAll
    static let installed:[String:String] = {
        let folders=["/Applications","/System/Applications","/System/Applications/Utilities",NSHomeDirectory()+"/Applications"]
        var index=[String:Set<String>]()
        for folder in folders {
            let urls=(try? FileManager.default.contentsOfDirectory(at:URL(fileURLWithPath:folder),includingPropertiesForKeys:nil,options:.skipsHiddenFiles)) ?? []
            for url in urls where url.pathExtension=="app" {
                guard let id=Bundle(url:url)?.bundleIdentifier,id != Bundle.main.bundleIdentifier else{continue}
                let name=url.deletingPathExtension().lastPathComponent.lowercased().split(whereSeparator:{!$0.isLetter && !$0.isNumber}).joined(separator:" ")
                index[name,default:[]].insert(id)
                index[name.replacingOccurrences(of:" ",with:""),default:[]].insert(id)
                let display=FileManager.default.displayName(atPath:url.path).lowercased()
                index[display,default:[]].insert(id)
            }
        }
        return index.compactMapValues{$0.count==1 ? $0.first:nil}
    }()
    static let ids=["chrome":"com.google.Chrome","safari":"com.apple.Safari","finder":"com.apple.finder","t3":"com.t3tools.t3code"]
    static func clean(_ text:String)->String {
        text.replacingOccurrences(of:#"(?i)^(?:(?:yo|hey|cool|i m|your(?= open )|and then|um+|uh+|yeah|okay|ok|so|alright|please|flick|can you|could you|like|how about this|let s see|let[’']s see)\b[\s,.!?]+)+"#,with:"",options:.regularExpression)
    }
    static let sites=["docs":"docs.google.com","google docs":"docs.google.com","x":"x.com","twitter":"x.com","youtube":"www.youtube.com","you tube":"www.youtube.com","gmail":"mail.google.com","github":"github.com","google drive":"drive.google.com","google sheets":"sheets.google.com","google maps":"maps.google.com","reddit":"www.reddit.com"]
    static func destination(_ name:String)->Quick? {
        if let folder=["documents":"Documents","downloads":"Downloads","desktop":"Desktop","applications":"Applications","pictures":"Pictures"][name] {
            return .destination(folder=="Applications" ? URL(fileURLWithPath:"/Applications"):FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(folder))
        }
        let host=sites[name] ?? name.replacingOccurrences(of:" dot ",with:".")
        guard host.count<254,matches(host,#"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,24}$"#),let url=URL(string:"https://"+host+"/") else{return nil}
        return .destination(url)
    }
    static func appName(_ name:String)->String? {
        if ids[name] != nil {return name}
        if ["t three","t 3","t3 code"].contains(name) {return "t3"}
        if name=="clocks" {return "clock"}
        if name=="google chrome" {return "chrome"}
        if installed[name]==nil && name.count>=6 {
            let similar=Set(ids.keys).union(installed.keys).filter{ $0.count==name.count && zip($0,name).filter{$0 != $1}.count==1 }
            if similar.count==1 {return similar.first}
        }
        if installed[name] != nil {return name}
        let compact=name.replacingOccurrences(of:" ",with:"")
        if installed[compact] != nil {return compact}
        if name.hasSuffix("s"),installed[String(name.dropLast())] != nil {return String(name.dropLast())}
        return nil
    }
    static func parse(_ input:String)->[Quick] {
        let cmd=clean(input).replacingOccurrences(of:"^you know what ",with:"",options:.regularExpression)
        if !cmd.contains(" and ") {
            for prefix in ["exit full screen","exit fullscreen","full screen","fullscreen","enter full screen"] where cmd==prefix || cmd.hasPrefix(prefix+" ") {
                let target=clean(String(cmd.dropFirst(prefix.count)).trimmingCharacters(in:.whitespaces))
                let action=Quick.fullscreen(!prefix.hasPrefix("exit"))
                if ["","it","this","this window"].contains(target) {return [action]}
                if let name=appName(target) {return [.open(name),action]}
            }
        }
        let layout=layout(cmd)
        if !layout.isEmpty {return layout}
        if let repeated=cmd.range(of:#"^open (?:the )?(.+?)(?: app)? (?:um )?open (?:the )?\1(?: app)?$"#,options:.regularExpression),repeated==cmd.startIndex..<cmd.endIndex {
            let first=cmd.components(separatedBy:" open ")[0]
            let key=first.replacingOccurrences(of:#"^open (?:the )?|(?: app)?(?: um)?$"#,with:"",options:.regularExpression)
            if let name=appName(key) {return [.open(name)]}
        }
        if let verb=["open ","launch ","switch to ","go to ","show ","start "].first(where:cmd.hasPrefix) {
            let requested=clean(String(cmd.dropFirst(verb.count)))
            if let action=destination(requested) {return [action]}
            if let key=appName(requested) {return [.open(key)]}
        }
        if cmd.contains(" and ") {
            let clauses=cmd.components(separatedBy:" and ")
            guard clauses.count<=4 else{return []}
            let parts=clauses.map{parse($0.hasPrefix("then ") ? String($0.dropFirst(5)):$0)}
            guard parts.allSatisfy({!$0.isEmpty}),parts.flatMap({$0}).count<=4 else{return []}
            return parts.flatMap{$0}
        }
        var words=cmd.split(separator:" ").map(String.init)[...]
        if words.first=="actually" {words.removeFirst()}
        var result=[Quick]()
        while !words.isEmpty {
            if words.first=="please" {words.removeFirst()}
            guard let verb=words.popFirst(),["open","launch","quit","start","switch","go"].contains(verb) else{return []}
            if (verb=="switch" || verb=="go") && words.popFirst() != "to" {return []}
            if words.first=="google" {words.removeFirst();guard words.first=="chrome" else{return []}}
            if words.first=="a" {words.removeFirst()}
            guard let name=words.popFirst() else{return []}
            if name=="new" && verb=="open" && words.popFirst()=="tab" {result.append(.tab)}
            else if ids[name] != nil && !(verb=="quit" && ["finder","t3"].contains(name)) {result.append(verb=="quit" ? .quit(name):.open(name))}
            else {return []}
            if words.first=="and" {words.removeFirst();if words.isEmpty{return []}}
            if words.first=="then" {words.removeFirst();if words.isEmpty{return []}}
        }
        return result.count<=4 ? result:[]
    }
}
extension Agent {
    static func visibleWindow(_ pid:pid_t)->Bool {
        let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
        return rows.contains { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid,
                  row[kCGWindowLayer as String] as? Int == 0,
                  let box=row[kCGWindowBounds as String] as? NSDictionary,
                  let rect=CGRect(dictionaryRepresentation:box) else{return false}
            return rect.width>40 && rect.height>40 && NSScreen.screens.contains { screen in
                guard let number=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else{return false}
                return CGDisplayBounds(number.uint32Value).intersects(rect)
            }
        }
    }
    func noteAppActivity(_ result:String) {
        recentAppActions=Array((recentAppActions+[String(result.prefix(300))]).suffix(4))
        history=String((history+"\nLocal actions already attempted, do not repeat: "+result).suffix(8000))
        saveRecent()
    }
    func runQuick(_ text:String)->Bool {
        guard !Quick.backgroundRequested(text),!reviewOnly,!paused,!hasContext,pinned.isEmpty,!pending else{return false}
        let cmd=normalized(text)
        let replay=previousSetup(cmd)
        if Quick.replayPhrases.contains(Quick.clean(cmd)) && replay==nil && !busy && !quickRunning {
            answer="No saved app setup is available here. Open two apps together to learn one."
            question=text;outcome="reply";unread=true;controller.finished();showReply(answer)
            return true
        }
        var actions=runRoutine(cmd) ?? replay ?? Quick.appCommands(cmd)
        if actions.isEmpty,let local=Quick.workflow(cmd) {actions=local}
        if actions.isEmpty && cmd.hasPrefix("run "),book.facts.contains(where:{$0.trigger==String(cmd.dropFirst(4))}) {
            answer="Shortcut unavailable in this context.";outcome="blocked";showReply(answer);controller.finished();return true
        }
        if actions.isEmpty && !busy && AXIsProcessTrusted() && !cmd.contains(" and then ") {
            let layout=Quick.layout(cmd)
            if layout.count==4 || layout.count==2 {actions=layout}
        }
        if actions.isEmpty && ["open youtube","go to youtube"].contains(Quick.clean(cmd)),let id=NSWorkspace.shared.frontmostApplication?.bundleIdentifier,["com.apple.Safari","com.google.Chrome"].contains(id) {actions=[.youtube(id)]}
        if actions.isEmpty {
            let parts=Quick.clauses(text).map(normalized)
            let steps=Quick.openingSteps(parts)
            if steps.count==parts.count {actions=steps}
            else if let learned=learnedAction(cmd) {actions=[learned]}
        }
        guard !actions.isEmpty else{return false}
        if busy {
            guard conversation,voiceBacklog.count<8,actions.allSatisfy({if case .open=$0{return true};return false}) else{return false}
            prepareLaunches(actions)
            voiceBacklog.append(text)
            return true
        }
        return enqueueQuick(actions,text)
    }
    func enqueueQuick(_ actions:[Quick],_ text:String)->Bool {
        quickQueue.append(contentsOf:actions)
        if !quickRunning {
            quickRunning=true;quickID+=1;setupCandidate=actions
            prepareLaunches(Array(actions.dropFirst()))
            question=text;started=Date();answer="";outcome="";failed=false;unread=false;trail=[]
            if controller.shown {controller.hide()}
            controller.presentActivity()
            advanceQuick(quickID)
        } else {setupCandidate=[];prepareLaunches(actions);question+=" • "+text}
        return true
    }
    func stopQuick(){
        streamed=[];streamRun=nil;preparedURLs.removeAll();quickID+=1;quickQueue=[];quickRunning=false;quickTarget=nil;outcome="stopped";answer="Stopped.";controller.finished()
    }
    func advanceQuick(_ id:Int){
        guard id==quickID else{return}
        if quickQueue.isEmpty {
            rememberSetup(setupCandidate);setupCandidate=[];preparedURLs.removeAll()
            quickRunning=false;quickTarget=nil
            answer=trail.joined(separator:". ")+"."
            outcome="reported";unread=true;record(outcome)
            noteAppActivity(answer)
            controller.finished();drainSpeech();return
        }
        let action=quickQueue.removeFirst()
        switch action {
        case .tile:status="Arranging windows"
        case .window:status="Controlling window"
        case .destination:status="Opening destination"
        default:break
        }
        let ws=NSWorkspace.shared
        func proceed(_ label:String){
            guard self.quickID==id else{return}
            self.event(label)
            DispatchQueue.main.async {self.advanceQuick(id)}
        }
        func block(_ reason:String){
            guard self.quickID==id else{return}
            self.preparedURLs.removeAll();self.streamRun=nil
            self.quickRunning=false;self.quickQueue=[];self.quickTarget=nil;self.answer=(self.trail+[reason]).joined(separator:". ")
            let mayRecover:Bool
            switch action {
            case .window,.tile,.fullscreen,.open,.openBundle:mayRecover=true
            default:mayRecover=false
            }
            if mayRecover && self.ready && !self.busy && !self.reviewOnly && !self.paused && !self.hasContext && !self.question.contains(" • ") {
                let request=self.question,progress=self.answer
                DispatchQueue.main.async {
                    guard self.quickID==id,!self.busy,!self.quickRunning,self.draft.isEmpty else{return}
                    self.draft="Use computer use to complete this request: "+request+"\nLocal progress: "+progress+". Inspect the actual windows first. Do not repeat completed actions. Try visible window controls or the Window menu, and verify the result."
                    self.send(modelOnly:true)
                }
                return
            }
            self.outcome="blocked";self.unread=true;self.record("blocked");controller.finished();self.showReply(self.answer)
            if !self.voiceBacklog.isEmpty {self.queue+=self.voiceBacklog;self.voiceBacklog=[]}
        }
        switch action {
        case .thread:
            guard let front=ws.frontmostApplication,front.bundleIdentifier==Quick.ids["t3"],AXIsProcessTrusted() else{block("Bring T3 forward and enable Accessibility.");return}
            status="Opening thread"
            let pid=front.processIdentifier
            DispatchQueue.global(qos:.userInitiated).async {
                let root=AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(root,0.15)
                let raw=Quick.attribute(root,kAXFocusedWindowAttribute)
                let window=raw.map { $0 as! AXUIElement }
                let title=window.flatMap { Quick.attribute($0,kAXTitleAttribute) as? String } ?? ""
                let project=title.components(separatedBy:" / ").first ?? ""
                var found:AXUIElement?, picker:AXUIElement?
                var remaining=350
                func visit(_ e:AXUIElement){
                    guard remaining>0,found==nil else{return};remaining-=1
                    if Quick.attribute(e,kAXRoleAttribute) as? String=="AXButton" {
                        let labels=[kAXTitleAttribute,kAXDescriptionAttribute].compactMap{Quick.attribute(e,$0) as? String}
                        if title.contains(" / "),labels.contains("New thread in "+project){found=e;return}
                        if labels.contains("New thread"){picker=e}
                    }
                    for child in Quick.attribute(e,kAXChildrenAttribute) as? [AXUIElement] ?? [] {visit(child)}
                }
                if let window {visit(window)}
                DispatchQueue.main.async {
                    guard id==self.quickID else{return}
                    guard front.isActive,let raw,let now=Quick.attribute(root,kAXFocusedWindowAttribute),CFEqual(raw,now),let button=found ?? picker,AXUIElementPerformAction(button,kAXPressAction as CFString) == .success else{block("Couldn’t press New thread in T3.");return}
                    func verifyComposer(_ retries:Int){
                        guard id==self.quickID else{return}
                        guard front.isActive else{block("T3 lost focus.");return}
                        var budget=500
                        func blank(_ field:AXUIElement)->Bool {
                            guard budget>0 else{return false};budget-=1
                            if Quick.attribute(field,kAXRoleAttribute) as? String=="AXTextArea",
                               Quick.attribute(field,kAXFocusedAttribute) as? Bool==true,
                               [kAXTitleAttribute,kAXDescriptionAttribute].contains(where:{Quick.attribute(field,$0) as? String=="Message New thread"}),
                               (Quick.attribute(field,kAXValueAttribute) as? String)?.trimmingCharacters(in:.whitespacesAndNewlines)=="" {return true}
                            return (Quick.attribute(field,kAXChildrenAttribute) as? [AXUIElement] ?? []).contains(where:blank)
                        }
                        if let current=Quick.attribute(root,kAXFocusedWindowAttribute),CFEqual(raw,current),blank(current as! AXUIElement){
                            proceed("Opened a blank thread in T3");return
                        }
                        guard retries>0 else{block("Couldn’t confirm a blank thread. Check the project picker in T3.");return}
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.1){verifyComposer(retries-1)}
                    }
                    verifyComposer(12)
                }
            }
        case .fullscreen(let desired):
            status=desired ? "Entering full screen":"Leaving full screen"
            guard AXIsProcessTrusted(),let app=ws.frontmostApplication,app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  quickTarget==nil || quickTarget==app.bundleIdentifier,
                  let raw=Quick.attribute(AXUIElementCreateApplication(app.processIdentifier),kAXFocusedWindowAttribute) else{block("No accessible foreground window.");return}
            let window=raw as! AXUIElement
            let label=app.localizedName ?? "Window"
            func state()->Bool? { Quick.attribute(window,"AXFullScreen") as? Bool }
            guard let before=state() else{block("Full screen unavailable for "+label);return}
            let result=label+(desired ? " in full screen":" out of full screen")
            if before==desired {proceed(result);return}
            guard AXUIElementSetAttributeValue(window,"AXFullScreen" as CFString,desired ? kCFBooleanTrue:kCFBooleanFalse) == .success else{block("Couldn’t change full screen for "+label);return}
            DispatchQueue.main.asyncAfter(deadline:.now()+0.95) {
                guard self.quickID==id else{return}
                if state()==desired {proceed(result)} else {block("Couldn’t confirm full screen for "+label)}
            }
        case .tile(let side):
            guard let app=ws.frontmostApplication,app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                  quickTarget==nil || quickTarget==app.bundleIdentifier else{block("Cannot identify the window to resize.");return}
            if !AXIsProcessTrusted() {
                helperWindow(app,side,id){ok in if ok {proceed("Positioned "+(app.localizedName ?? "window")+" "+side)} else {block("Couldn’t tile this window. Check Flick Accessibility access.")}}
                return
            }
            Quick.tileWindow(app,side,preferMenu:windowMethod(app,side)=="Window menu",current:{self.quickID==id}){method in
                if let method {self.rememberMethod(app,side,method);proceed("Positioned "+(app.localizedName ?? "window")+" "+side)}
                else {block("Window did not fit. Check full screen, minimum size or Accessibility.")}
            }
        case .site(let bundle,let url):
            guard let browser=ws.urlForApplication(withBundleIdentifier:bundle) else{block("Browser unavailable");return}
            quickTarget=bundle
            ws.open([url],withApplicationAt:browser,configuration:NSWorkspace.OpenConfiguration()){app,error in DispatchQueue.main.async {
                guard error==nil,app?.bundleIdentifier==bundle else{block("Couldn’t open website");return}
                proceed("Opened "+(url.host ?? "website"))
            }}
        case .destination(let url):
            let title=url.host ?? url.lastPathComponent
            if !url.isFileURL,let target=quickTarget,["com.apple.Safari","com.google.Chrome"].contains(target),let browser=ws.urlForApplication(withBundleIdentifier:target) {
                ws.open([url],withApplicationAt:browser,configuration:NSWorkspace.OpenConfiguration()){app,error in DispatchQueue.main.async {
                    guard app?.bundleIdentifier==target,error==nil else{block("Couldn’t open "+title);return}
                    proceed("Opened "+title)
                }}
            } else if ws.open(url) {proceed("Opened "+title)} else {block("Couldn’t open "+title)}
        case .minimizeAll:
            guard AXIsProcessTrusted() else {block("Enable Flick in System Settings → Privacy & Security → Accessibility to minimize windows.");return}
            status="Minimizing windows"
            let apps=ws.runningApplications.filter{$0.activationPolicy == .regular && !$0.isHidden}
            var total=0
            func step(_ index:Int){
                guard self.quickID==id else{return}
                if index==apps.count {
                    if total==0 {block("No windows could be minimized")} else {proceed("Minimized "+String(total)+" windows")}
                    return
                }
                total+=Quick.setMinimized(apps[index],true,all:true)
                DispatchQueue.main.async {step(index+1)}
            }
            step(0)
        case .window(let pid,let op):
            guard let app=NSRunningApplication(processIdentifier:pid) else{block("That app closed");return}
            let title=app.localizedName ?? "App"
            if op=="back" {
                guard app.isActive else {proceed(title+" is already in the background");return}
                let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
                let next=windows.compactMap { row -> NSRunningApplication? in
                    guard row[kCGWindowLayer as String] as? Int==0,
                          let other=row[kCGWindowOwnerPID as String] as? Int32,other != pid,
                          let candidate=NSRunningApplication(processIdentifier:other),
                          candidate.activationPolicy == .regular,!candidate.isHidden else{return nil}
                    return candidate
                }.first
                guard let next else {block("No other visible app to bring forward.");return}
                next.activate(options:[])
                if AXIsProcessTrusted() {_=Quick.setMinimized(next,false)}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.32){
                    if !app.isActive && next.isActive {proceed("Sent "+title+" behind "+(next.localizedName ?? "the next app"))}
                    else {block("Couldn’t move "+title+" behind the next app")}
                }
            } else if op=="hide" {
                _=app.hide()
                if AXIsProcessTrusted() {
                    AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid),kAXHiddenAttribute as CFString,kCFBooleanTrue)
                }
                DispatchQueue.main.asyncAfter(deadline:.now()+0.18){
                    if app.isHidden {proceed("Hid "+title)} else {block("Couldn’t hide "+title)}
                }
            } else if op=="minimize" {
                if !AXIsProcessTrusted() {
                    helperWindow(app,"minimize",id){ok in if ok {proceed("Minimized "+title)} else {block("Couldn’t verify minimize. Check Flick Accessibility access.")}}
                    return
                }
                minimizeWindow(app,id){ok in if ok {proceed("Minimized "+title)} else {block("Couldn’t minimize "+title)}}
            } else {
                if !AXIsProcessTrusted(),let url=app.bundleURL {
                    let config=NSWorkspace.OpenConfiguration();config.activates=true
                    ws.openApplication(at:url,configuration:config){_,_ in DispatchQueue.main.asyncAfter(deadline:.now()+0.3){
                        if app.isActive && !app.isHidden {proceed("Raised "+title)} else {block("Couldn’t raise "+title)}
                    }}
                    return
                }
                app.unhide();app.activate(options:[.activateAllWindows])
                if AXIsProcessTrusted() {_=Quick.setMinimized(app,false)}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.18){
                    if app.isActive {proceed("Raised "+title)} else {block("Couldn’t raise "+title)}
                }
            }
        case .quit(let name):
            status="Quitting "+name.capitalized
            guard let bundle=Quick.ids[name] ?? Quick.installed[name] else{block("Unknown application");return}
            guard let running=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first else{proceed(name.capitalized+" already closed");return}
            if quickTarget==running.bundleIdentifier {quickTarget=nil}
            if !running.isActive || !Self.visibleWindow(running.processIdentifier) {
                running.unhide();running.activate(options:[])
                if AXIsProcessTrusted() {_=Quick.setMinimized(running,false)}
            }
            func requestQuit(_ attempts:Int){
                guard self.quickID==id else{return}
                if running.isTerminated {proceed(name.capitalized+" already closed");return}
                guard running.isActive && Self.visibleWindow(running.processIdentifier) else{
                    if attempts==0 {block("Bring "+name.capitalized+" into view to quit.");return}
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.1){requestQuit(attempts-1)}
                    return
                }
                guard running.terminate() else{block("Couldn’t request quit for "+name.capitalized);return}
                checkExit(30)
            }
            func checkExit(_ attempts:Int){
                guard self.quickID==id else{return}
                if running.isTerminated {proceed(name.capitalized+" quit");return}
                if attempts==0 {block(name.capitalized+" is still open. Check for a confirmation.");return}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.1){checkExit(attempts-1)}
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.2){requestQuit(15)}
        case .open(let name),.openBundle(_,let name):
            status="Opening "+name.capitalized
            let destination:String?
            if case .openBundle(let id,_) = action {destination=id} else {destination=Quick.ids[name] ?? Quick.installed[name]}
            guard let bundle=destination else{block("App unavailable");return}
            quickTarget=bundle
            let cached=preparedURLs.removeValue(forKey:bundle)
            let valid=cached.flatMap{Bundle(url:$0)?.bundleIdentifier==bundle ? $0:nil}
            guard let url=valid ?? ws.urlForApplication(withBundleIdentifier:bundle) else{block("Can’t find "+name.capitalized);return}
            let config=NSWorkspace.OpenConfiguration();config.activates=true;config.hides=false
            ws.openApplication(at:url,configuration:config){app,error in DispatchQueue.main.async {
                guard app?.bundleIdentifier==bundle,error==nil else{block("Couldn’t open "+name.capitalized);return}
                guard id==self.quickID,let app else{return}
                app.unhide()
                app.activate(options:[.activateAllWindows])
                if AXIsProcessTrusted() {
                    let element=AXUIElementCreateApplication(app.processIdentifier)
                    AXUIElementSetMessagingTimeout(element,0.25)
                    var value:CFTypeRef?
                    if AXUIElementCopyAttributeValue(element,kAXWindowsAttribute as CFString,&value) == .success,
                       let windows=value as? [AXUIElement],let window=windows.first {
                        var minimized:CFTypeRef?
                        if AXUIElementCopyAttributeValue(window,kAXMinimizedAttribute as CFString,&minimized) == .success,minimized as? Bool==true {
                            AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
                        }
                        AXUIElementPerformAction(window,kAXRaiseAction as CFString)
                    }
                }
                func verifyLaunch(_ remaining:Int){
                    guard id==self.quickID else{return}
                    if app.isActive && (app.activationPolicy != .regular || Self.visibleWindow(app.processIdentifier)) {
                        proceed("Opened "+name.capitalized)
                    } else if remaining>0 {
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.12){verifyLaunch(remaining-1)}
                    } else {
                        block(name.capitalized+" is running but no foreground window was confirmed. Restore an existing window or open one if none exists.")
                    }
                }
                verifyLaunch(12)
            }}
        case .youtube(let bundle):
            guard let appURL=ws.urlForApplication(withBundleIdentifier:bundle),let url=URL(string:"https://www.youtube.com/") else{block("Couldn’t find the browser");return}
            status="Opening YouTube";quickTarget=bundle
            ws.open([url],withApplicationAt:appURL,configuration:NSWorkspace.OpenConfiguration()){app,error in DispatchQueue.main.async {
                guard error==nil,app?.bundleIdentifier==bundle else{block("Couldn’t open YouTube");return}
                proceed("Opened YouTube")
            }}
        case .tab:
            status="Opening a tab"
            let target=quickTarget ?? ws.frontmostApplication?.bundleIdentifier
            guard let target,["com.apple.Safari","com.google.Chrome"].contains(target) else{block("Choose a browser first");return}
            func tryTab(_ remaining:Int){
                guard self.quickID==id else{return}
                guard let front=ws.frontmostApplication,front.bundleIdentifier==target else{
                    if remaining>0 {DispatchQueue.main.asyncAfter(deadline:.now()+0.1){tryTab(remaining-1)}}
                    else {block("Bring the browser forward to open a tab")}
                    return
                }
                guard AXIsProcessTrusted(),let down=CGEvent(keyboardEventSource:nil,virtualKey:17,keyDown:true),let up=CGEvent(keyboardEventSource:nil,virtualKey:17,keyDown:false) else {block("Opening a tab needs Accessibility access for Flick");return}
                for event in [down,up] {event.flags = .maskCommand;event.postToPid(front.processIdentifier)}
                proceed("Requested a new tab in "+(front.localizedName ?? "the browser"))
            }
            tryTab(12)
        }
    }
    func drainSpeech(){
        guard conversation,!muted,!quickRunning,!pending,ready,draft.isEmpty,!voiceBacklog.isEmpty,(!busy || steerable) else{return}
        if busy && !Quick.appCommands(normalized(voiceBacklog[0])).isEmpty {return}
        let next=voiceBacklog.removeFirst()
        deliver(next)
    }
}

extension Quick {
    static func openingPrefix(_ text:String)->String? {
        let words=text.split(separator:" ").map(String.init)
        let start=words.first=="please" ? 1:0
        guard words.count>=start+2,words[start]=="open",ids[words[start+1]] != nil,
              words.count==start+2 || ["and","then"].contains(words[start+2]) else{return nil}
        return words[start+1]
    }
}
struct SpokenRoute {
    var app:String?
    var youtube=false
    var rest:String
    init(_ text:String){
        rest=Quick.clean(text.trimmingCharacters(in:.whitespacesAndNewlines))
        rest=rest.replacingOccurrences(of:#"(?i)^(safari|chrome)[, ]+open \1\b"#,with:"Open $1",options:.regularExpression)
        func match(_ pattern:String,_ text:String)->Range<String.Index>? {text.range(of:pattern,options:[.regularExpression,.caseInsensitive])}
        if let r=match(#"^(?:actually[, ]+)?(?:please\s+)?(?:open|go to|switch to|launch)\s+(?:google\s+chrome|safari|chrome|finder)\b"#,rest) {
            app=rest[r].lowercased().split(separator:" ").last.map(String.init)
            rest=String(rest[r.upperBound...])
            if let name=app {
                rest=rest.replacingOccurrences(of:"(?i)^[\\s,.!?]+(?:open (?:it in )?"+name+"\\b[\\s,.!?]*)+",with:"",options:.regularExpression)
            }
        }
        if let r=match(#"^[\s,.!?]*(?:(?:and|then|uh|um|please)\s+)*(?:open|go to)\s+you\s*tube\b(?![./]\w)"#,rest) {
            youtube=true;rest=String(rest[r.upperBound...])
        }
        if app != nil || youtube {
            rest=rest.replacingOccurrences(of:#"(?i)^[\s,.!?]*(?:(?:and|then)\b[\s,.!?]*)*"#,with:"",options:.regularExpression)
        }
    }
}
struct LaunchSetup:Codable {
    let names:[String]
    let bundles:[String]
    var actions:[Quick]? {
        guard (2...4).contains(names.count),names.count==bundles.count else{return nil}
        for (name,id) in zip(names,bundles) {
            guard Quick.bundle(name)==id,NSWorkspace.shared.urlForApplication(withBundleIdentifier:id) != nil else{return nil}
        }
        return zip(bundles,names).map{.openBundle($0,$1)}
    }
}
extension Quick {
    static func backgroundRequested(_ text:String)->Bool {
        let phrase=text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        guard !phrase.contains("?"),!matches(phrase,#"\b(?:not|never|don.t|avoid|without|instead|unless|whether|example|quote|say|type|write|explain|ask|why|what|how)\b"#) else{return false}
        return matches(phrase,#"^(?:please |can you |could you )?(?:(?:do (?:this|it) |run (?:this|it) )?in the background[, :]+\S|(?:open|launch|run|check|read|find|do|use|look|search|update|work|keep|play|perform|switch|go|close|quit)\b.+ in the background[.!]?$)"#)
    }
    static let replayPhrases=["repeat my last setup","open my last setup","reopen my last setup"]
    static func bundle(_ name:String)->String? {ids[name] ?? installed[name]}
    static func clauses(_ text:String)->[String] {
        let separator=try! NSRegularExpression(pattern:#"(?i)\s+\b(?:and\s+then|and|then)\b[\s,]*"#)
        var start=text.startIndex,parts=[String]()
        for match in separator.matches(in:text,range:NSRange(text.startIndex...,in:text)) {
            guard let r=Range(match.range,in:text) else{continue}
            parts.append(String(text[start..<r.lowerBound]));start=r.upperBound
        }
        return parts+[String(text[start...])]
    }
    // Speculative launches require exact names. Never guess from a partial transcript.
    static func prefixAction(_ cmd:String,after previous:[Quick])->Quick? {
        let clean=Quick.clean(cmd)
        guard let verb=["open ","launch ","start ","switch to ","go to "].first(where:clean.hasPrefix) else{return nil}
        var name=String(clean.dropFirst(verb.count))
        if name.hasPrefix("the ") {name=String(name.dropFirst(4))}
        if name=="google chrome" {name="chrome"}
        if let host=sites[name],case .open(let browser)?=previous.last,
           ["chrome","safari"].contains(browser),let id=ids[browser],let url=URL(string:"https://"+host+"/") {
            return .site(id,url)
        }
        guard bundle(name) != nil else{return nil}
        return .open(name)
    }
    static func openingSteps(_ clauses:[String])->[Quick] {
        var steps=[Quick]()
        for clause in clauses.prefix(4) {
            guard let step=prefixAction(clause,after:steps) else{break}
            steps.append(step)
        }
        return steps
    }
}
extension Agent {
    func prepareLaunches(_ actions:[Quick]){
        let token=quickID
        for case .open(let name) in actions {
            guard let id=Quick.bundle(name),preparedURLs[id]==nil else{continue}
            DispatchQueue.global(qos:.userInitiated).async {
                guard let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:id) else{return}
                DispatchQueue.main.async {
                    if (self.quickRunning || self.busy) && self.quickID==token {self.preparedURLs[id]=url}
                }
            }
        }
    }
    func rememberSetup(_ actions:[Quick]){
        guard learn,remember,!privateMode,!reviewOnly,!bookLocked,(2...4).contains(actions.count) else{return}
        let names=actions.compactMap{if case .open(let n)=$0{return n};return nil}
        let ids=names.compactMap(Quick.bundle)
        let label=names.map{$0.capitalized}.joined(separator:" → ")
        guard names.count==actions.count,ids.count==names.count,Set(ids).count==ids.count,durable(label) else{return}
        let key=project.isEmpty ? "Everywhere":project
        book.facts.removeAll{$0.scope==key && $0.setup?.bundles==ids}
        var fact=Fact(scope:key,text:label,kind:"App setup")
        fact.setup=LaunchSetup(names:names,bundles:ids)
        book.facts.insert(fact,at:0)
        let excess=Set(book.facts.filter{$0.setup != nil}.dropFirst(20).map(\.id))
        book.facts.removeAll{excess.contains($0.id)}
        saveBook()
    }
    func previousSetup(_ cmd:String)->[Quick]? {
        guard Quick.replayPhrases.contains(Quick.clean(cmd)),
              learn,remember,!privateMode,!bookLocked,!reviewOnly else{return nil}
        let key=project.isEmpty ? "Everywhere":project
        return book.facts.first{$0.setup != nil && $0.scope==key}?.setup?.actions
    }
    func previewOpening(_ text:String){
        guard !Quick.backgroundRequested(text),earlyOpen,conversation,!muted,mode=="Talk",!busy,!reviewOnly,!paused,!inline,!pending,
              draft.isEmpty,waitingPhrase.isEmpty,!hasContext,pinned.isEmpty,!sensitive(text) else{return}
        let parts=Quick.clauses(text)
        guard parts.count>1,!matches(text,#"\b(?:don't|don’t|do not|never|instead|cancel|scratch that|actually|wait)\b"#) else{return}
        let steps=Quick.openingSteps(parts.dropLast().map(normalized))
        guard steps.starts(with:streamed),steps.count>streamed.count else{return}
        guard streamed.isEmpty || streamRun==quickID else{return}
        let next=Array(steps.dropFirst(streamed.count))
        streamed=steps
        _=enqueueQuick(next,parts.dropFirst(steps.count-next.count).prefix(next.count).joined(separator:" and "))
        streamRun=quickID
        setupCandidate=[]
        if let pending=parts.last,let action=Quick.prefixAction(normalized(pending),after:steps) {prepareLaunches([action])}
    }
    func finishOpening(_ text:String)->Bool {
        let sent=streamed
        streamed=[]
        let validRun=streamRun==quickID
        streamRun=nil
        guard !sent.isEmpty else{return false}
        let parts=Quick.clauses(text)
        let steps=Quick.openingSteps(parts.map(normalized))
        guard validRun,steps.starts(with:sent) else{
            if !validRun {return true}
            // A revised transcript can change the next step. Skip the matching prefix only.
            let count=zip(steps,sent).prefix(while:{$0==$1}).count
            let correction=parts.dropFirst(count).joined(separator:" and ")
            if !correction.isEmpty {handleVoice(correction)}
            return true
        }
        if steps.count>sent.count && !paused && !reviewOnly && !busy && !hasContext && draft.isEmpty {
            _=enqueueQuick(Array(steps.dropFirst(sent.count)),parts.dropFirst(sent.count).prefix(steps.count-sent.count).joined(separator:" and "))
        } else if steps.count>sent.count {
            handleVoice(parts.dropFirst(sent.count).joined(separator:" and "));return true
        }
        let rest=parts.dropFirst(steps.count).joined(separator:" and ")
        if !normalized(rest).isEmpty {handleVoice(rest)}
        else if quickRunning {setupCandidate=steps}
        else {rememberSetup(steps)}
        return true
    }
}
extension Quick {
    static func singleApp(_ input:String)->Quick? {
        let cmd=clean(input).replacingOccurrences(of:#"^(?:actually |then |you know what )+"#,with:"",options:.regularExpression)
        guard let verb=["switch to ","go to ","open","launch","start","quit","close"].first(where:cmd.hasPrefix) else{return nil}
        let suffix=String(cmd.dropFirst(verb.count))
        let closing=["quit","close"].contains(verb)
        if closing && !suffix.hasPrefix(" ") {return nil}
        var name=clean(suffix.trimmingCharacters(in:.whitespaces))
        if name.hasPrefix("the ") {name=String(name.dropFirst(4))}
        if name.hasSuffix(" app") {name=String(name.dropLast(4))}
        guard !name.isEmpty,let key=appName(name) else{return nil}
        if closing {
            guard key==name || ["google chrome","t3 code"].contains(name), (ids[key] ?? installed[key]) != Bundle.main.bundleIdentifier else{return nil}
            return .quit(key)
        }
        return .open(key)
    }
    static func appCommands(_ cmd:String)->[Quick] {
        if let action=singleApp(cmd) {return [action]}
        let chunks=cmd.replacingOccurrences(of:#" (?:and (?:then )?|then )?(?=(?:open|launch|quit|close|start) )"#,with:" and ",options:.regularExpression).components(separatedBy:" and ")
        guard chunks.count>1,chunks.count<=4 else{return []}
        let actions=chunks.compactMap(singleApp)
        return actions.count==chunks.count ? actions:[]
    }
}

extension Quick {
    static func windowCommand(_ input:String)->Quick? {
        var cmd=clean(input).replacingOccurrences(of:"^you know what ",with:"",options:.regularExpression)
        if ["minimize","minimise","hide","restore"].contains(cmd) {cmd+=" this window"}
        if ["minimize everything","minimize all windows","minimize all apps","minimise everything","minimise all apps","minimise all windows"].contains(cmd) {return .minimizeAll}
        let verbs=["bring ","move ","put ","push ","take ","show ","open ","switch to ","go to ","hide ","send ","minimize ","minimise ","restore "]
        guard let verb=verbs.first(where:cmd.hasPrefix) else{return nil}
        var name=clean(String(cmd.dropFirst(verb.count)))
        if verb=="send " && !matches(name,#" (?:to (?:the )?back|back|backward|to the background)$"#) {return nil}
        let back=matches(name,#" (?:back|backward|background)$"#)
        if ["move ","put ","push ","take "].contains(verb) && !back && !matches(name,#" (?:front|forward)$"#) {return nil}
        name=name.replacingOccurrences(of:#" (?:to (?:the )?(?:front|back|background)|back|backward|forward)$"#,with:"",options:.regularExpression)
        let front=NSWorkspace.shared.frontmostApplication
        let running=NSWorkspace.shared.runningApplications.filter{$0.activationPolicy == .regular}
        let app:NSRunningApplication?
        if ["this","this app","this window","it","the window","the current window"].contains(name) {app=front}
        else {
            let resolved=appName(name) ?? name
            let bundle=ids[resolved] ?? installed[resolved]
            let candidates=running.filter{candidate in
                let label=(candidate.localizedName ?? "").lowercased().replacingOccurrences(of:" (nightly)",with:"")
                return label==name || (candidate.bundleIdentifier != nil && bundle==candidate.bundleIdentifier)
            }
            guard candidates.count==1 else{return nil}
            app=candidates.first
        }
        guard let app,app.processIdentifier != ProcessInfo.processInfo.processIdentifier else{return nil}
        let op=verb=="hide " ? "hide":back ? "back":verb.hasPrefix("mini") ? "minimize":"raise"
        return .window(app.processIdentifier,op)
    }
    static func setMinimized(_ app:NSRunningApplication,_ flag:Bool,all:Bool=false)->Int {
        let ax=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax,0.15)
        var raw:CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax,kAXWindowsAttribute as CFString,&raw) == .success,let windows=raw as? [AXUIElement] else{return 0}
        var count=0
        for window in windows.prefix(all ? windows.count:1) {
            if AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,flag ? kCFBooleanTrue:kCFBooleanFalse) == .success {count+=1}
            if !flag {AXUIElementPerformAction(window,kAXRaiseAction as CFString)}
        }
        return count
    }
}

extension Quick {
    static func layout(_ command:String)->[Quick] {
        let cmd=clean(command).replacingOccurrences(of:"^and (then )?",with:"",options:.regularExpression)
        if ["split screen","split screen these two","split these two windows"].contains(cmd) {
            let windows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            var keys=[String]()
            for row in windows where row[kCGWindowLayer as String] as? Int==0 {
                guard let pid=row[kCGWindowOwnerPID as String] as? Int32,let app=NSRunningApplication(processIdentifier:pid),
                      app.activationPolicy == .regular,let label=app.localizedName,let key=appName(label.lowercased()),
                      (ids[key] ?? installed[key])==app.bundleIdentifier,!keys.contains(key) else{continue}
                keys.append(key)
                if keys.count==2 {return [.open(keys[0]),.tile("left"),.open(keys[1]),.tile("right")]}
            }
        }
        func place(_ name:String,_ side:String)->[Quick] {
            if ["it","this","this window","the window",""].contains(name) {return [.tile(side)]}
            guard let key=appName(name) else{return []}
            return [.open(key),.tile(side)]
        }
        for prefix in ["split screen ","split ","tile ","snap ","put ","move ","open "] where cmd.hasPrefix(prefix) {
            let body=String(cmd.dropFirst(prefix.count))
            if ["split screen ","split ","tile "].contains(prefix) {
                // A spoken "and" can arrive as a separate n or attach to the next app.
                for join in [" and "," with "," n "," n"] {
                    let pair=body.components(separatedBy:join)
                    guard pair.count==2 else{continue}
                    if join==" n" {
                        let suffix="n"+pair[1]
                        if appName(suffix) != nil || appName(body) != nil {continue}
                    }
                    if let one=appName(pair[0]),let two=appName(pair[1]),one != two {
                        return [.open(one),.tile("left"),.open(two),.tile("right")]
                    }
                }
            }
            for side in ["left","right"] {
                if let range=body.range(of:"(?:^| )(?:(?:on|to|in) )?(?:the )?"+side+"(?: side| half)?(?: of (?:the )?screen)?$",options:.regularExpression) {
                    return place(String(body[..<range.lowerBound]),side)
                }
            }
        }
        if cmd=="maximize" || cmd=="maximise" {return [.tile("full")]}
        if cmd.hasPrefix("maximize ") {return place(String(cmd.dropFirst(9)),"full")}
        return []
    }
    static func tileWindow(_ app:NSRunningApplication,_ side:String,preferMenu:Bool,current:@escaping ()->Bool,completion:@escaping (String?)->Void){
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        var raw:CFTypeRef?
        guard AXUIElementCopyAttributeValue(root,kAXFocusedWindowAttribute as CFString,&raw) == .success,let raw else{completion(nil);return}
        let window=raw as! AXUIElement
        func frame()->CGRect? {
            var p:CFTypeRef?,s:CFTypeRef?,point=CGPoint.zero,size=CGSize.zero
            guard AXUIElementCopyAttributeValue(window,kAXPositionAttribute as CFString,&p) == .success,
                  AXUIElementCopyAttributeValue(window,kAXSizeAttribute as CFString,&s) == .success,
                  let p,let s,AXValueGetValue(p as! AXValue,.cgPoint,&point),AXValueGetValue(s as! AXValue,.cgSize,&size) else{return nil}
            return CGRect(origin:point,size:size)
        }
        guard let before=frame(),let first=NSScreen.screens.first else{completion(nil);return}
        let top=first.frame.maxY
        let screen=NSScreen.screens.first{$0.frame.contains(CGPoint(x:before.midX,y:top-before.midY))} ?? first
        let area=screen.visibleFrame
        let width=side=="full" ? area.width:floor(area.width/2)
        var pos=CGPoint(x:side=="right" ? area.maxX-width:area.minX,y:top-area.maxY)
        var size=CGSize(width:width,height:area.height)
        let point=AXValueCreate(.cgPoint,&pos)!,dimensions=AXValueCreate(.cgSize,&size)!
        func fits(_ tolerance:CGFloat)->Bool {
            guard let actual=frame() else{return false}
            return abs(actual.minX-pos.x)<tolerance && abs(actual.minY-pos.y)<tolerance && abs(actual.width-size.width)<tolerance && abs(actual.height-size.height)<tolerance
        }
        func resize(){
            guard current(),app.isActive else {completion(nil);return}
            AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,dimensions)
            AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,point)
            AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,dimensions)
            DispatchQueue.main.asyncAfter(deadline:.now()+0.24){
                if current(){completion(fits(12) ? "Accessibility":nil)}
            }
        }
        let path=side=="full" ? ["Fill"]:["Move & Resize",side.capitalized]
        if preferMenu && pressWindowMenu(app,path) {
            DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                guard current() else{return}
                if fits(36) {completion("Window menu")} else {resize()}
            }
        } else {resize()}
    }
}

struct DestinationMemory:Codable {
    let phrase:String
    let bundle:String
    let url:URL?
    static func key(_ text:String)->String? {
        let command=Quick.clean(text)
        guard durable(command),command.count<100,
              let verb=["open ","launch ","show ","go to ","take me to ","pull up ","bring up "].first(where:command.hasPrefix) else{return nil}
        let name=String(command.dropFirst(verb.count))
        guard !name.isEmpty,!matches(name,#"\b(and|then|it|this|that|them|current|last|latest|new|recent|today|yesterday|tomorrow|first|second|other|next|again|not|instead|delete|close|quit|play|send|change|post|share|submit|buy|click|type|download|search)\b"#) else{return nil}
        return name
    }
    static func document(_ app:NSRunningApplication)->URL? {
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.15)
        var window:CFTypeRef?,doc:CFTypeRef?
        guard AXUIElementCopyAttributeValue(root,kAXFocusedWindowAttribute as CFString,&window) == .success,let window,
              AXUIElementCopyAttributeValue(window as! AXUIElement,kAXDocumentAttribute as CFString,&doc) == .success,
              let text=doc as? String else{return nil}
        return URL(string:text)
    }
    static func valid(_ url:URL)->Bool {
        guard url.query==nil,url.fragment==nil,url.user==nil,url.password==nil,
              !sensitive(url.lastPathComponent),!matches(url.path,#"(?i)\b(logout|signout|delete|unsubscribe|authorize|invite|checkout|oauth|login|reset|confirm|accept)\b"#) else{return false}
        if url.isFileURL {
            return ["pdf","txt","rtf","docx","xlsx","pages","numbers","key","pptx","md"].contains(url.pathExtension.lowercased()) && FileManager.default.fileExists(atPath:url.path)
        }
        return url.scheme=="https" && url.host != nil && url.port==nil && url.path.count<150 && !sensitive(url.path)
    }
}
extension Agent {
    func learnDestination(){
        guard learn,remember,!privateMode,!reviewOnly,!bookLocked,!failed,hadTool,updates.isEmpty,
              !hasContext,pinned.isEmpty,["verified","reported"].contains(outcome),
              let phrase=DestinationMemory.key(normalized(question)),
              let app=NSWorkspace.shared.frontmostApplication,let id=app.bundleIdentifier,
              let label=app.localizedName,app.processIdentifier != ProcessInfo.processInfo.processIdentifier else{return}
        let words=Set(phrase.split(separator:" ").map(String.init)).subtracting(["my","the","a","app","please","website","document","file","me"])
        guard !words.isEmpty else{return}
        let appWords=Set(normalized(label).split(separator:" ").map(String.init))
        var url:URL?
        if !words.isSubset(of:appWords) {
            guard let doc=DestinationMemory.document(app),DestinationMemory.valid(doc) else{return}
            let parts=Set(normalized((doc.host ?? "")+" "+doc.path).split(separator:" ").map(String.init))
            guard words.isSubset(of:parts) else{return}
            url=doc
        } else if firstApp==label && outcome != "verified" {return}
        let memory=DestinationMemory(phrase:phrase,bundle:id,url:url)
        let scope=project.isEmpty ? "Everywhere":project
        book.facts.removeAll{$0.destination?.phrase==phrase && $0.scope==scope}
        var fact=Fact(scope:scope,text:"Open "+phrase+" → "+(url?.host ?? url?.lastPathComponent ?? label),kind:"Shortcut")
        fact.destination=memory
        book.facts.insert(fact,at:0);saveBook()
    }
    func learnedAction(_ cmd:String)->Quick? {
        guard learn,remember,!privateMode,!reviewOnly,let phrase=DestinationMemory.key(cmd),
              let fact=book.facts.first(where:{$0.destination?.phrase==phrase && $0.scope==(project.isEmpty ? "Everywhere":project)}),
              let target=fact.destination else{return nil}
        guard NSWorkspace.shared.urlForApplication(withBundleIdentifier:target.bundle) != nil,
              target.url.map(DestinationMemory.valid) ?? true else{
            book.facts.removeAll{$0.id==fact.id};saveBook();return nil
        }
        if let url=target.url {return .destination(url)}
        return .openBundle(target.bundle,phrase)
    }
}

extension Quick {
    static func attribute(_ element:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else{return nil}
        return value
    }
    static func pressWindowMenu(_ app:NSRunningApplication,_ path:[String])->Bool {
        guard app.isActive,let bar=attribute(AXUIElementCreateApplication(app.processIdentifier),kAXMenuBarAttribute) else{return false}
        var current=bar as! AXUIElement
        for label in ["Window"]+path {
            var children=attribute(current,kAXChildrenAttribute) as? [AXUIElement] ?? []
            if let menu=children.first,attribute(menu,kAXRoleAttribute) as? String==kAXMenuRole {
                children=attribute(menu,kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            guard let match=children.first(where:{attribute($0,kAXTitleAttribute) as? String==label}) else{return false}
            current=match
        }
        return app.isActive && AXUIElementPerformAction(current,kAXPressAction as CFString) == .success
    }
}
extension Agent {
    func windowMethod(_ app:NSRunningApplication,_ action:String)->String? {
        guard learn,remember,!privateMode,let bundle=app.bundleIdentifier else{return nil}
        return book.facts.first{$0.controlApp==bundle && $0.controlAction==action}?.controlMethod
    }
    func rememberMethod(_ app:NSRunningApplication,_ action:String,_ method:String) {
        guard learn,remember,!privateMode,!bookLocked,let bundle=app.bundleIdentifier,let name=app.localizedName,
              windowMethod(app,action) != method else{return}
        book.facts.removeAll{$0.controlApp==bundle && $0.controlAction==action}
        var fact=Fact(scope:name,text:action.capitalized+" → "+method,kind:"Window shortcut")
        fact.controlApp=bundle;fact.controlAction=action;fact.controlMethod=method
        book.facts.insert(fact,at:0);saveBook()
    }
    func minimizeWindow(_ app:NSRunningApplication,_ id:Int,done:@escaping (Bool)->Void) {
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        guard let window=(Quick.attribute(root,kAXWindowsAttribute) as? [AXUIElement])?.first(where:{Quick.attribute($0,kAXMinimizedAttribute) as? Bool==false}) else{done(false);return}
        var methods=["Yellow button","Window menu","Accessibility"]
        if let saved=windowMethod(app,"minimize"),methods.contains(saved) {methods.removeAll{$0==saved};methods.insert(saved,at:0)}
        func attempt(_ index:Int){
            guard self.quickID==id else{return}
            guard index<methods.count else{done(false);return}
            let method=methods[index]
            let pressed:Bool
            switch method {
            case "Yellow button":
                if let button=Quick.attribute(window,kAXMinimizeButtonAttribute) {
                    pressed=AXUIElementPerformAction(button as! AXUIElement,kAXPressAction as CFString) == .success
                } else {pressed=false}
            case "Window menu":
                pressed=Quick.pressWindowMenu(app,["Minimise"]) || Quick.pressWindowMenu(app,["Minimize"])
            default:
                pressed=AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanTrue) == .success
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+(pressed ? 0.43:0.03)){
                guard self.quickID==id else{return}
                if Quick.attribute(window,kAXMinimizedAttribute) as? Bool==true {
                    self.rememberMethod(app,"minimize",method);done(true)
                } else if pressed && method != "Accessibility" {done(false)}
                else {attempt(index+1)}
            }
        }
        attempt(0)
    }
}

extension Agent {
    // Only fixed Window menu actions and geometry go to the installed cu-core helper.
    func helperWindow(_ app:NSRunningApplication,_ op:String,_ id:Int,_ done:@escaping(Bool)->Void) {
        let pid=app.processIdentifier
        var trackedWindow:Int?
        func frame()->CGRect? {
            let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]] ?? []
            for row in rows where row[kCGWindowOwnerPID as String] as? Int32==pid && row[kCGWindowLayer as String] as? Int==0 {
                guard let number=row[kCGWindowNumber as String] as? Int,trackedWindow==nil || trackedWindow==number else{continue}
                if let bounds=row[kCGWindowBounds as String] as? NSDictionary,let rect=CGRect(dictionaryRepresentation:bounds),rect.width>100,rect.height>70 {trackedWindow=number;return rect}
            }
            return nil
        }
        guard let initial=frame(),let primary=NSScreen.screens.first else{done(false);return}
        let top=primary.frame.maxY
        let area=(NSScreen.screens.first{$0.frame.contains(CGPoint(x:initial.midX,y:top-initial.midY))} ?? primary).visibleFrame
        let width=op=="full" ? area.width:floor(area.width/2)
        let rect=CGRect(x:op=="right" ? area.maxX-width:area.minX,y:top-area.maxY,width:width,height:area.height)
        let menu=op=="full" ? "Fill":"Move & Resize > "+op.capitalized
        let resize:[[String:Any]]=[["size":[width,area.height]],["move":[rect.minX,rect.minY],"size":[width,area.height]]]
        var routes:[(String,[[String:Any]])]=op=="minimize" ?
            [("Minimise",[["menu":"Window > Minimise"]]),("Minimize",[["menu":"Window > Minimize"]])] :
            [("Window menu",[["menu":"Window > "+menu]]),("Move & resize",resize)]
        if windowMethod(app,op)==routes.last?.0 {routes.reverse()}
        func attempt(_ index:Int) {
            guard self.quickID==id else{return}
            guard index<routes.count,!app.isTerminated,let data=try? JSONSerialization.data(withJSONObject:routes[index].1),let json=String(data:data,encoding:.utf8) else{done(false);return}
            let process=Process()
            process.executableURL=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/cu")
            process.arguments=["act",String(pid),json]
            process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
            process.terminationHandler={p in DispatchQueue.main.asyncAfter(deadline:.now()+0.44) {
                guard self.quickID==id else{return}
                let result=frame()
                let success=op=="minimize" ? result==nil && p.terminationStatus==0 && !app.isHidden :
                    result.map{abs($0.minX-rect.minX)<36 && abs($0.minY-rect.minY)<36 && abs($0.width-rect.width)<36 && abs($0.height-rect.height)<36} ?? false
                if success && !app.isTerminated {self.rememberMethod(app,op,routes[index].0);done(true)}
                else if op=="minimize" && p.terminationStatus==0 {done(false)}
                else {attempt(index+1)}
            }}
            do {try process.run()} catch {done(false)}
        }
        attempt(0)
    }
}

extension Quick {
    static func workflow(_ text:String)->[Quick]? {
        let parts=clauses(text)
        guard (1...6).contains(parts.count) else{return nil}
        var steps=[Quick]()
        for part in parts {
            let cmd=clean(part.lowercased().trimmingCharacters(in:.whitespacesAndNewlines))
            if ["open youtube","go to youtube"].contains(cmd) {
                if case .open(let name)?=steps.last,let id=ids[name],["chrome","safari"].contains(name) {steps.append(.youtube(id))}
                else {steps.append(.destination(URL(string:"https://www.youtube.com/")!))}
            } else if ["new thread in t3","open a new thread in t3","open a new thread in t3 code","new t3 thread","open a new thread in t three"].contains(cmd) {
                steps += [.open("t3"),.thread]
            } else if case .open(let name)?=prefixAction(cmd,after:[]) {steps.append(.open(name))}
            else {return nil}
        }
        return steps
    }
}
extension Agent {
    func saveRoutine(_ name:String,_ commands:String,_ scope:String)->Bool {
        let key=normalized(name)
        guard !privateMode,!bookLocked,!key.isEmpty,durable(name),durable(commands),Quick.workflow(commands) != nil else{
            memoryNotice="Use app launches, Open YouTube or Open a new thread in T3, joined by and.";return false
        }
        var fact=Fact(scope:scope,text:name+" → "+commands,kind:"Shortcut")
        fact.trigger=key;fact.commands=commands
        let old=book.facts
        book.facts.removeAll{$0.trigger==key && $0.scope==scope}
        book.facts.insert(fact,at:0);saveBook()
        if !memoryError.isEmpty {book.facts=old;return false}
        memoryNotice="Saved shortcut · Run "+name
        return true
    }
    func runRoutine(_ cmd:String)->[Quick]? {
        guard !privateMode,!bookLocked,cmd.hasPrefix("run ") else{return nil}
        let key=String(cmd.dropFirst(4))
        for context in [scope,"Everywhere"] {
            if let commands=book.facts.first(where:{$0.trigger==key && $0.scope==context})?.commands {return Quick.workflow(commands)}
        }
        return nil
    }
}
