import AppKit

enum Quick:Equatable {
    case thread, site(String,URL), fullscreen(Bool), openBundle(String,String), tile(String), destination(URL), open(String), quit(String), tab, window(pid_t,String), minimizeAll, gesture(String,String)
    /// Whole-sentence navigation that needs no model: what it is called when done, and the engine step.
    /// Anything longer or with a target in it is a task and goes to the model.
    static func gesture(_ text:String,last:Quick?=nil)->Quick? {
        var t=clean(text.lowercased()).split(whereSeparator:{!$0.isLetter && !$0.isNumber}).joined(separator:" ")
        t=t.replacingOccurrences(of:#"^(?:(?:can|could) you|please|just|now) | (?:please|now|for me|thanks?)$"#,with:"",options:.regularExpression)
        if let last,matches(t,#"^(?:again|more|(?:a (?:little |bit )?|some )?more|keep going|once more|do (?:that|it) again)$"#) {return last}
        if let m=t.wholeMatch(of:#/(?:scroll|page) (up|down)(?: (?:a (?:little|bit|little bit|page|lot)|more|further|again))?|scroll/#) {
            let up=m.1=="up",small=t.contains("little") || t.contains("bit"),large=t.contains("lot") || t.hasPrefix("page") || t.contains(" page")
            let amount=(small ? 200:large ? 900:500)*(up ? -1:1)
            return .gesture("Scrolled "+(up ? "up":"down"),"scroll:"+String(amount))
        }
        let keys:[(String,String,String)]=[
            (#"(?:scroll|go) (?:all the way )?(?:to the )?(?:very )?(?:top|up to the top)(?: of (?:the|this) page)?"#,"Went to the top","home"),
            (#"(?:scroll|go) (?:all the way )?(?:down )?(?:to the )?(?:very )?bottom(?: of (?:the|this) page)?"#,"Went to the bottom","end"),
            (#"(?:go )?back(?: a page)?|previous page"#,"Went back","cmd+["),(#"(?:go )?forward(?: a page)?"#,"Went forward","cmd+]"),
            (#"(?:reload|refresh)(?: (?:the|this) (?:page|tab))?"#,"Reloaded","cmd+r"),
            (#"(?:go to )?(?:the )?next tab"#,"Next tab","ctrl+tab"),(#"(?:go to )?(?:the )?(?:previous|last) tab"#,"Previous tab","ctrl+shift+tab"),
            (#"(?:reopen|bring back) (?:the |that )?(?:last |closed |last closed )?tab"#,"Reopened the tab","cmd+shift+t"),
            (#"(?:find|search) (?:on |in )?(?:(?:this|the) )?page"#,"Find on page","cmd+f"),
            (#"(?:reset zoom|actual size|zoom to (?:100|one hundred)(?: percent)?)"#,"Reset zoom","cmd+0"),
            (#"zoom in(?: (?:a (?:little|bit)|more))?"#,"Zoomed in","cmd+="),(#"zoom out(?: (?:a (?:little|bit)|more))?"#,"Zoomed out","cmd+-"),
            (#"select (?:all|everything)(?: of it)?"#,"Selected everything","cmd+a"),(#"copy(?: (?:this|that|it))?"#,"Copied","cmd+c"),
            (#"redo(?: (?:that|it))?"#,"Redid it","cmd+shift+z")]
        guard let hit=keys.first(where:{matches(t,"^(?:"+$0.0+")$")}) else{return nil}
        return .gesture(hit.1,"key:"+hit.2)
    }
    // Parse the entire request before dispatch. An unfinished tail (such as
    // "to this chat") needs the original selection and goes to computer use.
    static func chain(_ text:String, browser:Bool, host:()->String?, resolve:(String)->String? = Quick.bundle)->[Quick]? {
        let words=clean(text.lowercased()).replacingOccurrences(of:"’",with:"'")
            .split(whereSeparator:{!$0.isLetter && !$0.isNumber && $0 != "'"}).joined(separator:" ")
        let parts=words.replacingOccurrences(of:#" (?:and then|and|then|also) (?=open |launch |also open )"#,with:"|",options:.regularExpression)
            .components(separatedBy:"|")
        guard parts.count<=5 else{return nil}
        var actions=[Quick](),lastID:String?
        for (i,part) in parts.enumerated() {
            if i==0,part.hasPrefix("zoom ") {
                guard browser,let m=part.wholeMatch(of:#/zoom (in|out)(?: (?:of |on )?(?:(?:this|the|my|your) )?(?:window|page|tab))?(?: (?:of |on )?(?:(?:this|the|your|my) )?([a-z0-9]+(?: [a-z0-9]+)?)(?: window| tab| page)?)?(?: (?:don't|dont|do not) make (?:it|this|that) full ?screen)?/#) else{return nil}
                if let site=m.2 {
                    let name=String(site).replacingOccurrences(of:#" (window|tab|page)$"#,with:"",options:.regularExpression)
                    guard let expected=sites[name],sameHost(host(),expected) else{return nil}
                }
                actions.append(m.1=="in" ? .gesture("Zoomed in","key:cmd+="):.gesture("Zoomed out","key:cmd+-"))
            } else if i==0, matches(part,#"^(?:exit|leave|get out of|take (?:it|this|this window) out of) full ?screen(?: mode)?$"#) {
                actions.append(.fullscreen(false))
            } else {
                guard parts.count>1,let m=part.wholeMatch(of:#/(?:also )?(?:open|launch) (.+)/#) else{return nil}
                let name=String(m.1)
                guard let id=resolve(name) else{return nil}
                if lastID != id {actions.append(.open(name))}
                lastID=id
            }
        }
        return actions.isEmpty ? nil:actions
    }
    /// Page navigation keys mean something else outside browsers.
    static func gestureFits(_ action:Quick,_ bundle:String?)->Bool {
        guard case .gesture(_,let step)=action else{return false}
        let browser=["com.apple.Safari","com.google.Chrome","company.thebrowser.Browser","com.microsoft.edgemac","com.brave.Browser","org.mozilla.firefox"].contains(bundle ?? "")
        return browser || !["key:cmd+f","key:cmd+0","key:cmd+[","key:cmd+]","key:cmd+r","key:ctrl+tab","key:ctrl+shift+tab","key:cmd+shift+t"].contains(step)
    }
    // Fixed navigation keys only. No arbitrary keystrokes, Return or Send.
    static func navigationEvents(_ key:String)->(CGEvent,CGEvent)? {
        let spec:(CGKeyCode,CGEventFlags)
        switch key {
        case "cmd+f":spec=(3,.maskCommand)
        case "cmd+0":spec=(29,.maskCommand)
        case "cmd+=":spec=(24,.maskCommand)
        case "cmd+-":spec=(27,.maskCommand)
        case "ctrl+tab":spec=(48,.maskControl)
        case "ctrl+shift+tab":spec=(48,[.maskControl,.maskShift])
        case "home":spec=(115,[])
        case "end":spec=(119,[])
        default:return nil
        }
        guard let down=CGEvent(keyboardEventSource:nil,virtualKey:spec.0,keyDown:true),
              let up=CGEvent(keyboardEventSource:nil,virtualKey:spec.0,keyDown:false) else{return nil}
        down.flags=spec.1;up.flags=spec.1
        return (down,up)
    }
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
    // Remove speech disfluencies only inside preference grammar, preserving URLs and negation.
    static func preferenceText(_ input:String)->String {
        let words=input.lowercased().split{ $0.isWhitespace || ",!?".contains($0) }
        return clean(words.filter{!matches(String($0),#"^(?:uh+|um+|erm+|like|also)$"#)}.joined(separator:" ").trimmingCharacters(in:.punctuationCharacters))
            .replacingOccurrences(of:#"\blet[’']?s see\s+"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#" (?:from now (?:on|n)|by default|in future)$"#,with:"",options:.regularExpression)
    }
    static func teaching(_ input:String)->Bool {
        matches(input,#"\b(?:always|never|from now on|by default|i prefer|when i say|remember to|in future)\b"#)
    }
    static func resolvedSite(_ input:String)->String? {
        if let url=webDestination("open "+input){return url.host}
        // A single omitted character is recoverable only with a unique domain.
        guard input.count>=5,input.allSatisfy({$0.isLetter}) else{return nil}
        let hosts=Set(sites.compactMap { key,value -> String? in
            guard key.count==input.count+1 else{return nil}
            return key.indices.contains{var copy=key;copy.remove(at:$0);return copy==input} ? value:nil
        })
        return hosts.count==1 ? hosts.first:nil
    }
    static func siteName(_ host:String)->String? {
        sites.keys.filter{sites[$0]==host}.sorted{($0.count,$0)<($1.count,$1)}.first ?? host
    }
    static func webDestination(_ cmd:String)->URL? {
        guard let verb=["open ","go to ","show ","launch ","visit "].first(where:cmd.hasPrefix),
              case .destination(let url)?=destination(String(cmd.dropFirst(verb.count))),
              url.scheme=="https",url.host != nil else{return nil}
        return url
    }
    static func sameHost(_ a:String?,_ b:String)->Bool {
        func canonical(_ s:String)->String {s.lowercased().replacingOccurrences(of:"^www[.]",with:"",options:.regularExpression)}
        return a.map{canonical($0)==canonical(b)} ?? false
    }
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

    /// Return a canonical app key only for a self-contained launch request.
    /// The fast path must be forgiving about speech fillers and small
    /// transcription errors, while refusing anything that contains a second
    /// task or a target we cannot resolve unambiguously.
    static func oneAdjacentSwap(_ a:String,_ b:String)->Bool {
        let x=Array(a),y=Array(b)
        guard x.count==y.count else{return false}
        let differences=(0..<x.count).filter{x[$0] != y[$0]}
        guard differences.count==2 else{return a==b}
        let i=differences[0],j=differences[1]
        return j==i+1 && x[i]==y[j] && x[j]==y[i]
    }
    static func near(_ word:String,_ choices:[String],distance:Int=1)->String? {
        guard !word.isEmpty else{return nil}
        func edit(_ a:[Character],_ b:[Character])->Int {
            var row=Array(0...b.count)
            for (i,ca) in a.enumerated() {
                var next=[i+1]
                for (j,cb) in b.enumerated() {next.append(min(next[j]+1,row[j+1]+1,row[j]+(ca==cb ? 0:1)))}
                row=next
            }
            return row.last!
        }
        return choices.filter{edit(Array(word),Array($0))<=distance}.min{($0.count,$0)<($1.count,$1)}
    }
    static func launchName(_ input:String)->String? {
        guard !input.contains("\n"), input.count < 160 else{return nil}
        var text=input.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        text=text.replacingOccurrences(of:"’",with:"'")
        guard !matches(text,#"^(?:cool\s+i\s+m|your)\b"#) else{return nil}
        text=clean(text)
        text=text.replacingOccurrences(of:#"^(?:(?:please|just|hey|hi|okay|ok|um+|uh+|flick)[, ]+)+"#,with:"",options:.regularExpression)
        text=text.replacingOccurrences(of:#"^(?:can|could) you[, ]+"#,with:"",options:.regularExpression)
        text=text.replacingOccurrences(of:#"^would you mind (?:if you )?"#,with:"",options:.regularExpression)
        text=text.trimmingCharacters(in:.whitespacesAndNewlines)
        let words=text.split(whereSeparator:{$0.isWhitespace}).map(String.init)
        guard !words.isEmpty else{return nil}
        var verb=words[0],restStart=1
        if verb == "bring", words.count>2, words[1] == "up" {verb="bring up";restStart=2}
        else if ["open","launch","start"].contains(verb), words.count>2, words[1] == "up" {restStart=2}
        else if !["open","launch","start"].contains(verb),let fixed=["open","launch","start"].first(where:{oneAdjacentSwap(verb,$0)}) {verb=fixed}
        guard ["open","launch","start","bring up"].contains(verb),words.count>restStart else{return nil}
        var name=words[restStart...].joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
        name=name.replacingOccurrences(of:#"[.!]+$"#,with:"",options:.regularExpression)
        while true {
            let before=name
            name=name.replacingOccurrences(of:#"[, ]+(?:please|pls|thanks|thank you|now)$"#,with:"",options:.regularExpression)
            let tail=name.split(whereSeparator:{$0.isWhitespace}).map(String.init)
            if let last=tail.last,near(last,["please"],distance:1)=="please" {
                name=tail.dropLast().joined(separator:" ")
                continue
            }
            if tail.count>=2,tail.last=="me",
               (near(tail[tail.count-2],["for"],distance:1)=="for" || oneAdjacentSwap(tail[tail.count-2],"for")) {
                name=tail.dropLast(2).joined(separator:" ")
            }
            if name==before {break}
        }
        name=name.trimmingCharacters(in:.whitespacesAndNewlines)
        name=name.replacingOccurrences(of:#"^(?:the|my)\s+"#,with:"",options:.regularExpression)
        name=name.replacingOccurrences(of:#"\s+(?:app|application)$"#,with:"",options:.regularExpression)
        guard !name.isEmpty,
              !name.contains("?"),
              name.range(of:#"[,;:]"#,options:.regularExpression)==nil else{return nil}
        let key=name.replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
        let resolved=key=="apple maps" ? "maps" : (appName(key) ?? fullName(key))
        guard let resolved else{return nil}
        return resolved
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
        history=String((history+"\nUser: "+question+"\nLocal actions already attempted, do not repeat: "+result).suffix(8000))
        saveRecent()
    }
    func browserChoice(_ text:String,teaching:Bool=false)->(String,String)? {
        let cmd=Quick.clean(text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters)))
        guard let verb=["open ","go to ","show ","launch ","visit "].first(where:cmd.hasPrefix) else{return nil}
        let parts=String(cmd.dropFirst(verb.count)).components(separatedBy:" in ")
        guard parts.count==2,let host=Quick.webDestination("open "+parts[0])?.host ?? (teaching ? Quick.resolvedSite(parts[0]):nil),let browser=Quick.appName(parts[1]),["safari","chrome"].contains(browser) else{return nil}
        return (host,browser)
    }
    func sitePreference(_ text:String)->(String,String)? {
        let cmd=Quick.preferenceText(text).replacingOccurrences(of:#"^(?:i told you to |from now on |remember to |remember that i |please )"#,with:"",options:.regularExpression)
        for prefix in ["always ","in future ","by default ","i prefer to "] where cmd.hasPrefix(prefix) {
            return browserChoice(String(cmd.dropFirst(prefix.count)),teaching:true)
        }
        if Quick.teaching(text),let choice=browserChoice(cmd){return choice}
        if cmd.hasPrefix("when i say "),let sep=cmd.range(of:#" (?=(?:always )?(?:open|visit|go to|launch|show) )"#,options:.regularExpression,range:cmd.index(cmd.startIndex,offsetBy:11)..<cmd.endIndex) {
            let trigger=String(cmd[..<sep.lowerBound].dropFirst(11))
            let action=String(cmd[sep.upperBound...]).replacingOccurrences(of:"^always ",with:"",options:.regularExpression)
            if let url=Quick.webDestination(trigger),let host=url.host,
               let choice=browserChoice(action.replacingOccurrences(of:" it in ",with:" "+host+" in ")),Quick.sameHost(choice.0,host){return choice}
        }
        if let r=cmd.range(of:" when i say ") {
            let trigger=String(cmd[r.upperBound...])
            if let choice=browserChoice(String(cmd[..<r.lowerBound])),browserChoice(trigger+" in "+choice.1)?.0==choice.0 {return choice}
        }
        return nil
    }
    func preferredSite(_ url:URL)->Quick? {
        guard !privateMode,!bookLocked,learn else{return nil}
        for kind in ["Preference","Inferred","Learned browser"] {
            for area in [scope,"Everywhere"] {
                let facts=book.facts.filter{$0.kind==kind && $0.scope==area}
                for fact in facts {
                    if let saved=fact.destination,let host=saved.url?.host,Quick.sameHost(url.host,host) {return .site(saved.bundle,url)}
                    if let (host,browser)=sitePreference(fact.text),Quick.sameHost(url.host,host),let id=Quick.ids[browser] {return .site(id,url)}
                }
                if let id=facts.first(where:{$0.dimension=="default browser"})?.browserID {return .site(id,url)}
            }
        }
        return nil
    }
    func observeBrowser(_ bundle:String,host:String) {
        guard let browser=Quick.ids.first(where:{$0.value==bundle})?.key else{return}
        learnDecision(["basis":"repeated","risk":"reversible","browser":browser,"host":host,
                       "alias":Quick.siteName(host) ?? host,"choice":"Open "+host+" in "+browser.capitalized])
    }
    func browserAction(_ text:String)->Quick? {
        let cmd=Quick.clean(text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(.punctuationCharacters)))
        if let (host,browser)=browserChoice(cmd),let bundle=Quick.ids[browser],let url=URL(string:"https://"+host+"/"){return .site(bundle,url)}
        guard let url=Quick.webDestination(cmd) else{return nil}
        if let preferred=preferredSite(url){return preferred}
        if let app=NSWorkspace.shared.urlForApplication(toOpen: url),let id=Bundle(url:app)?.bundleIdentifier{return .site(id,url)}
        return .destination(url)
    }
    func fastSite(_ command:String)->Quick? {
        guard command.hasPrefix("open ") || command.hasPrefix("launch ") || command.hasPrefix("go to ") || command.hasPrefix("visit "),
              !command.contains("\n"),!command.contains("?"),!command.contains(",") else{return nil}
        if let (_,browser)=browserChoice(command) {
            guard command.hasSuffix(" in "+browser) || (browser=="chrome" && command.hasSuffix(" in google chrome")) else{return nil}
            return browserAction(command)
        }
        if let action=learnedAction(command) {return action}
        guard Quick.exactLaunch(command)==nil,Quick.webDestination(command) != nil else{return nil}
        return browserAction(command)
    }
    /// "Minimize Safari", "hide Notes", "send Safari to the dock", "minimize this".
    /// A running app's windows need no model, so this answers at once.
    static func windowCommand(_ text:String,running:@autoclosure ()->[NSRunningApplication],front:@autoclosure ()->NSRunningApplication?)->(app:NSRunningApplication,op:String)? {
        let s=Quick.clean(text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"!.?"))))
        let shapes:[(String,String)]=[
            (#"^(?:minimi[sz]e|minimi[sz]ed) (.+?)$"#,"minimize"),
            (#"^(?:send|move|put|drop) (.+?) (?:back |down )?(?:in|into|to) (?:the )?(?:dock|duck|doc|dok)$"#,"minimize"),
            (#"^hide (.+?)$"#,"hide")]
        for (shape,op) in shapes {
            guard let m=try? NSRegularExpression(pattern:shape).firstMatch(in:s,range:NSRange(s.startIndex...,in:s)),
                  let r=Range(m.range(at:1),in:s) else{continue}
            var name=String(s[r]).replacingOccurrences(of:#"^(?:the|my|this|that) (?=\S)"#,with:"",options:.regularExpression)
            name=name.replacingOccurrences(of:#" (?:window|windows|app|application)$"#,with:"",options:.regularExpression)
            if ["this","it","that","window","this window","that window","the window","everything","all","all windows","windows"].contains(name) {
                // "Minimize this" means the app in front. "Minimize everything" is not one app.
                guard name.count<12,!name.contains("all"),!name.contains("every"),let front=front(),front.activationPolicy == .regular,front.bundleIdentifier != Bundle.main.bundleIdentifier else{return nil}
                return (front,op)
            }
            let id=Quick.bundle(name)
            let match=running().first{$0.activationPolicy == .regular && ($0.localizedName?.lowercased()==name || (id != nil && $0.bundleIdentifier==id))}
            if let match {return (match,op)}
        }
        return nil
    }
    // Only normalize the launch candidate. Preserve the complete request for
    // chat, chains, corrections and any fallback to the model.
    static func voiceLaunchCandidate(_ raw:String)->String {
        guard !raw.contains("?"),!raw.contains("\n") else{return raw}
        if let name=Quick.launchName(raw) {return "open "+name}
        let cleaned=Quick.clean(raw).replacingOccurrences(of:#"^(?:actually|let[’']s|to)[, ]+(?=(?:open|launch|go to|visit) )"#,with:"",options:.regularExpression)
        guard matches(cleaned,#"^(open|launch|go to|visit) "#) else{return raw}
        return cleaned
    }
    /// Opening an app needs no AI, so a task waiting for its allowance doesn't stand in the way, and still waits after.
    /// Anything more than that one launch could be about the paused task, and in a call it is held for review.
    func launchBesidePause(_ text:String)->Quick? {
        paused && !conversation ? Quick.exactLaunch(text):nil
    }
    /// What the paused task had got to goes with it when it is resumed, so the launch doesn't leave its own in its place.
    func returnToPause(){
        if let kept=pausedActivity {activity=kept;pausedActivity=nil}
    }
    func runQuick(_ text:String)->Bool {
        guard !Quick.backgroundRequested(text),!reviewOnly,!hasContext,pinned.isEmpty,!pending else{return false}
        guard !busy,!quickRunning else{return false}
        if paused {
            guard let action=launchBesidePause(text),case .open(let name)=action else{return false}
            pausedActivity=activity
            activity=["goal":text,"target":name,"outcome":"pending"]
            return enqueueQuick([action],text)
        }
        if defaults.bool(forKey:"allowComputerUseApps"),let action=OutputVolume.parse(text) {
            question=text;started=Date();trail=[];callLaunch=nil
            let result=OutputVolume.run(action)
            answer=result.0;failed = !result.1;outcome=result.1 ? "verified":"blocked"
            activity=["goal":text,"target":"Mac output volume","outcome":outcome,"lastResult":answer]
            unread=true;record(outcome);controller.finished(self);presentCallResult();drainSpeech();return true
        }
        if defaults.bool(forKey:"allowComputerUseApps"),let (url,_,_)=Quick.mapDetails(text) {
            activity=["goal":text,"target":"Maps","outcome":"pending"]
            return enqueueQuick([.destination(url)],text)
        }
        // In a call “back” can mean the current game's own control.
        if conversation && matches(normalized(text),#"^(?:please )?(?:(?:can|could) you )?(?:go )?back(?: please)?$"#) {return false}
        if let replay=previousSetup(normalized(text)) {return enqueueQuick(replay,text)}
        if let routine=runRoutine(normalized(text)) {return enqueueQuick(routine,text)}
        let raw=text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"!. ")))
        // Keep the launch grammar identical for typed and spoken requests.
        // Anything that does not match remains unchanged and follows the
        // ordinary model route.
        let command=Self.voiceLaunchCandidate(raw)
        if defaults.bool(forKey:"allowComputerUseApps"),let action=fastSite(command),case .site(_,let url)=action {
            activity=["goal":text,"target":url.host ?? "","outcome":"pending"]
            return enqueueQuick([action],text)
        }
        if defaults.bool(forKey:"allowComputerUseApps"),AXIsProcessTrusted(),
           let action=Quick.gesture(text,last:Date().timeIntervalSince(lastGestureAt)<20 ? lastGesture:nil),
           Quick.gestureFits(action,NSWorkspace.shared.frontmostApplication?.bundleIdentifier) {
            activity=["goal":text,"target":NSWorkspace.shared.frontmostApplication?.localizedName ?? "","outcome":"pending"]
            lastGesture=action;lastGestureAt=Date()
            return enqueueQuick([action],text)
        }
        if defaults.bool(forKey:"allowComputerUseApps"),
           let hit=Agent.windowCommand(text,running:NSWorkspace.shared.runningApplications,front:visibleFront) {
            activity=["goal":text,"target":hit.app.localizedName ?? "","outcome":"pending"]
            return enqueueQuick([.window(hit.app.processIdentifier,hit.op)],text)
        }
        if defaults.bool(forKey:"allowComputerUseApps"),let front=NSWorkspace.shared.frontmostApplication,
           let actions=Quick.chain(text,browser:Self.webHandlers.contains(front.bundleIdentifier ?? "") && AXIsProcessTrusted(),
                                   host:{DestinationMemory.activeHost(front)}),front.isActive {
            warmLaunches(actions)
            activity=["goal":text,"target":front.localizedName ?? "","outcome":"pending"]
            return enqueueQuick(actions,text)
        }
        if conversation,let pair=spokenLaunch(command) {
            activity=["goal":text,"target":pair.1.host ?? "","outcome":"pending"]
            return enqueueQuick([.site(pair.0,pair.1)],text)
        }
        guard let action=Quick.exactLaunch(conversation ? command:text),case .open(let name)=action else{return false}
        activity=["goal":text,"target":name,"outcome":"pending"]
        return enqueueQuick([action],text)
    }
    func acceptPlan(_ plan:[String:String]) {
        let actions=Quick.capabilities(plan)
        guard !actions.isEmpty,!reviewOnly,!backgroundTurn,defaults.bool(forKey:"allowComputerUseApps") else {
            draft=question;send(modelOnly:true);return
        }
        nativeDecision=plan
        _=enqueueQuick(actions,question)
    }
    func enqueueQuick(_ actions:[Quick],_ text:String)->Bool {
        let actions=actions.map { step -> Quick in
            if case .destination(let url)=step,!url.isFileURL,url.scheme != "maps",!(url.host=="www.google.com" && url.path.hasPrefix("/maps/")) {
                if let preferred=preferredSite(url){return preferred}
                if let app=NSWorkspace.shared.urlForApplication(toOpen:url),let id=Bundle(url:app)?.bundleIdentifier{return .site(id,url)}
            }
            return step
        }
        quickQueue.append(contentsOf:actions)
        if !quickRunning {
            quickRunning=true;quickID+=1;setupCandidate=actions
            // Whichever Flick is working in front has to bring its window back after this.
            if controller.flock.several {try? Data("flick".utf8).write(to:URL(fileURLWithPath:NSTemporaryDirectory()+"flick-screen"))}
            callLaunch=nil
            if conversation,actions.count==1,case .open(let name)=actions[0],let bundle=Quick.bundle(name) {
                callLaunch=CallLaunch(bundle:bundle,id:quickID)
            }
            prepareLaunches(Array(actions.dropFirst()))
            question=text;started=Date();answer="";outcome="";failed=false;unread=false;trail=[]
            controller.presentActivity()
            advanceQuick(quickID)
        } else {setupCandidate=[];prepareLaunches(actions);question+=" • "+text}
        return true
    }
    func stopQuick(){
        returnTyped();clearCallContext();nativeDecision=nil;activity["outcome"]="stopped";returnToPause();preparedURLs.removeAll();quickID+=1;quickQueue=[];quickRunning=false;quickTarget=nil;outcome="stopped";answer="Stopped.";controller.finished(self)
    }
    func advanceQuick(_ id:Int){
        guard id==quickID else{return}
        if quickQueue.isEmpty {
            if !Quick.finalPlacement(setupCandidate) {
                quickRunning=false;quickTarget=nil;nativeDecision=nil
                draft=question;activity["remaining"]="Final window geometry not confirmed. Inspect before continuing."
                send(modelOnly:true);return
            }
            rememberSetup(setupCandidate);preparedURLs.removeAll()
            if callLaunch?.id==id {callLaunch?.completed=ProcessInfo.processInfo.systemUptime}
            quickRunning=false;quickTarget=nil
            answer=trail.joined(separator:". ")+"."
            let verifiedLaunch:Bool
            switch setupCandidate.last {
            case .site:verifiedLaunch=activity["siteHost"] != nil
            case .open:verifiedLaunch=setupCandidate.count==1
            case .gesture:verifiedLaunch=false
            default:verifiedLaunch=false
            }
            outcome=nativeDecision != nil || verifiedLaunch ? "verified":"reported"
            setupCandidate=[];activity["outcome"]=outcome;activity["lastResult"]=answer;activity["remaining"]=""
            if let plan=nativeDecision {learnDecision(plan);nativeDecision=nil}
            unread=true;record(outcome);returnToPause()
            noteAppActivity(answer)
            controller.finished(self);drainSpeech();return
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
            self.callLaunch=nil;self.nativeDecision=nil;self.activity["remaining"]=reason;self.preparedURLs.removeAll()
            self.quickRunning=false;self.quickQueue=[];self.quickTarget=nil;self.returnTyped();self.answer=(self.trail+[reason]).joined(separator:". ")
            let mayRecover:Bool
            switch action {
            case .window,.tile,.fullscreen,.open,.openBundle:mayRecover=true
            default:mayRecover=false
            }
            if mayRecover && self.ready && !self.busy && !self.reviewOnly && !self.paused && !self.hasContext && !self.question.contains(" • ") {
                let request=self.question,progress=self.answer
                guard self.draft.isEmpty else{self.outcome="partial";controller.finished(self);return}
                self.activity["lastResult"]=progress;self.draft=request
                self.send(modelOnly:true)
                return
            }
            self.outcome="blocked";self.unread=true;self.record("blocked");self.returnToPause();self.noteAppActivity(self.answer);controller.finished(self);self.showReply(self.answer)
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
            func verifySpace(_ remaining:Int) {
                guard self.quickID==id else{return}
                if state()==desired {proceed(result);return}
                guard remaining>0 else{block("Couldn’t confirm full screen for "+label);return}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.08){verifySpace(remaining-1)}
            }
            verifySpace(24)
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
            guard let host=url.host else{block("No browser window");return}
            let userChoice=self.browserChoice(self.question)?.0==host
            func checkSite(_ app:NSRunningApplication,_ attempts:Int,reused:Bool){
                guard self.quickID==id else{return}
                if app.isActive,Self.visibleWindow(app.processIdentifier),Quick.sameHost(DestinationMemory.activeHost(app),host) {
                    self.activity["siteHost"]=host
                    self.activity["siteBrowser"]=app.localizedName ?? bundle
                    if userChoice && self.setupCandidate.count==1 {
                        self.outcome="verified";self.observeBrowser(bundle,host:host)
                    }
                    let place=host+" in "+(app.localizedName ?? "browser")
                    proceed(reused ? "Switched to "+place+", already open":"Opened "+place)
                } else if attempts>0 {DispatchQueue.main.asyncAfter(deadline:.now()+0.12){checkSite(app,attempts-1,reused:reused)}}
                else if reused {launch()}
                else {block("Browser launch accepted but the destination was not verified. No preference learned.")}
            }
            func launch(){
                ws.open([url],withApplicationAt:browser,configuration:NSWorkspace.OpenConfiguration()){app,error in DispatchQueue.main.async {
                    guard self.quickID==id else{return}
                    guard error==nil,let app,app.bundleIdentifier==bundle else{block("Couldn’t open website");return}
                    checkSite(app,30,reused:false)
                }}
            }
            if let (app,window)=DestinationMemory.openWindow(bundle,url) {
                AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
                AXUIElementSetAttributeValue(window,kAXMainAttribute as CFString,kCFBooleanTrue)
                AXUIElementPerformAction(window,kAXRaiseAction as CFString)
                app.unhide();app.activate(options:[])
                checkSite(app,8,reused:true)
            } else {launch()}
        case .destination(let url):
            if url.scheme=="maps" {
                guard ws.open(url) else{block("Couldn’t open Apple Maps");return}
                inspectMap(url,id:id);return
            }
            if (url.host=="www.google.com" && url.path.hasPrefix("/maps/")) {
                let service="Google Maps"
                guard ws.open(url) else{block("Couldn’t open "+service);return}
                proceed("Sent the "+(url.absoluteString.contains("daddr=") || url.path.contains("/dir") ? "route":"search")+" to "+service)
                return
            }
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
            let cold=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty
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
                    if (!arranging || remaining<=61) && app.isActive && (app.activationPolicy != .regular || Self.visibleWindow(app.processIdentifier)) {
                        proceed("Opened "+name.capitalized)
                    } else if remaining>0 {
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.12){verifyLaunch(remaining-1)}
                    } else {
                        block(name.capitalized+" is running but no foreground window was confirmed. Restore an existing window or open one if none exists.")
                    }
                }
                // A cold launch can finish registration seconds before the first window.
                let arranging=self.quickQueue.first.map { if case .tile = $0 {return true};return false } ?? false
                verifyLaunch(arranging || (cold && app.activationPolicy == .regular) ? 65:12)
            }}
        case .gesture(let label,let step):
            status=label.hasPrefix("Scrolled") ? "Scrolling":label
            guard let front=ws.frontmostApplication,let engine=Bundle.main.url(forResource:"cu",withExtension:nil) else{block("No app is in front");return}
            let steps:[[String:Any]]
            let pid=front.processIdentifier
            guard Quick.gestureFits(action,front.bundleIdentifier),AXIsProcessTrusted(),pid != ProcessInfo.processInfo.processIdentifier else {block("Choose the app again");return}
            if step.hasPrefix("key:"),let (down,up)=Quick.navigationEvents(String(step.dropFirst(4))) {
                guard ws.frontmostApplication?.processIdentifier==pid else {block("The active app changed");return}
                down.postToPid(pid);up.postToPid(pid)
                proceed("Sent shortcut · "+label);return
            }
            if step.hasPrefix("scroll:") {
                // Scroll what the pointer is over, or the middle of the front window.
                let rows=(CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]]) ?? []
                guard let row=rows.first(where:{($0[kCGWindowOwnerPID as String] as? pid_t)==front.processIdentifier && ($0[kCGWindowLayer as String] as? Int)==0}),
                      let b=row[kCGWindowBounds as String] as? NSDictionary,let rect=CGRect(dictionaryRepresentation:b) else{block("No window to scroll");return}
                let mouse=CGEvent(source:nil)?.location ?? .zero,p=rect.contains(mouse) ? mouse:CGPoint(x:rect.midX,y:rect.midY)
                guard let amount=Int32(step.dropFirst(7)),(-900...900).contains(amount),
                      let wheel=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:-amount,wheel2:0,wheel3:0),
                      ws.frontmostApplication?.processIdentifier==pid else {block("The active app changed");return}
                wheel.location=p;wheel.postToPid(pid)
                proceed("Sent scroll · "+(amount>0 ? "down":"up"));return
            } else {steps=[["key":String(step.dropFirst(4))]]}
            guard let data=try? JSONSerialization.data(withJSONObject:steps),let json=String(data:data,encoding:.utf8) else{block("Couldn’t prepare that");return}
            let process=Process();process.executableURL=engine
            process.arguments=["act",String(front.processIdentifier),json]
            process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
            process.terminationHandler={p in DispatchQueue.main.async {
                if p.terminationStatus==0 {proceed(label)} else {block("That didn’t work in "+(front.localizedName ?? "this app"))}
            }}
            do {try process.run()} catch {block("Couldn’t reach the controls")}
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
        guard conversation,!muted,!quickRunning,!pending,ready,draft.isEmpty,!voiceBacklog.isEmpty,(!busy || steerable) else{drainTyped();return}
        let next=voiceBacklog.joined(separator:"\n")
        voiceBacklog=[]
        deliver(next)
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
    static func moveBehind(_ text:String)->Bool {
        matches(text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines),#"^(?:(?:can|could|would) you )?(?:please )?(?:(?:continue|keep working|work|run|do it|do this|continue working) in|(?:move(?: this| it)?|go|switch) to) the background(?: please)?[.?!]?$"#)
    }
    static func backgroundRequested(_ text:String)->Bool {
        let phrase=text.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        if matches(phrase,#"^(?:(?:please|can you|could you) )?(?:in the background|while i (?:keep )?work|without (?:taking focus|interrupting me))[, :]+\S"#) {return true}
        if matches(phrase,#"^(?:can|could|would) you (?:please )?(?:check|read|find|search|open|look|use) .+ in the background[?.!]?$"#) {return true}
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
        if let url=webDestination(clean),case .open(let browser)?=previous.last,
           ["chrome","safari"].contains(browser),let id=ids[browser] {
            return .site(id,url)
        }
        if let url=webDestination(clean){return .destination(url)}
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
    // Start independent cold apps together. Only the normal queue brings
    // windows forward, in spoken order. Never speculate past a UI operation.
    func warmLaunches(_ actions:[Quick]) {
        guard actions.count>1,actions.allSatisfy({if case .open = $0 {return true};return false}) else{return}
        var seen=Set<String>()
        for case .open(let name) in actions.dropFirst() {
            guard let bundle=Quick.bundle(name),seen.insert(bundle).inserted,
                  NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty,
                  let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:bundle) else{continue}
            let config=NSWorkspace.OpenConfiguration()
            config.activates=false
            NSWorkspace.shared.openApplication(at:url,configuration:config){_,_ in }
        }
    }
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
        guard earlyOpen,conversation,!muted,!reviewOnly,!busy,!paused else{return}
        // Partial recognition can be revised or negated. Only warm the app index.
        DispatchQueue.global(qos:.utility).async { _=Quick.installed }
    }
}
extension Quick {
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
    static func tileWindow(_ app:NSRunningApplication,_ side:String,preferMenu:Bool,current:@escaping ()->Bool,completion:@escaping (String?)->Void){
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.25)
        var raw:CFTypeRef?
        guard AXUIElementCopyAttributeValue(root,kAXFocusedWindowAttribute as CFString,&raw) == .success,let raw else{completion(nil);return}
        let window=raw as! AXUIElement
        // A native full-screen Space disables Move & Resize. Wait for the
        // original window to return to the desktop before measuring its screen.
        if attribute(window,"AXFullScreen") as? Bool == true {
            guard current(),app.isActive,AXUIElementSetAttributeValue(window,"AXFullScreen" as CFString,kCFBooleanFalse) == .success else{completion(nil);return}
            func waitForDesktop(_ remaining:Int){
                guard current() else{return}
                guard remaining>0 else{completion(nil);return}
                if app.isActive,let focused=attribute(root,kAXFocusedWindowAttribute),CFEqual(focused,window),
                   attribute(window,"AXFullScreen") as? Bool == false {
                    arrange()
                } else {
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.1){waitForDesktop(remaining-1)}
                }
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.95){waitForDesktop(25)}
        } else {arrange()}
        func arrange(){
            guard current(),app.isActive else{completion(nil);return}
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
            let path=side=="full" ? ["Fill"]:["Move & Resize",side.capitalized]
            func resize(){
                guard current(),app.isActive else {completion(nil);return}
                AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,dimensions)
                AXUIElementSetAttributeValue(window,kAXPositionAttribute as CFString,point)
                AXUIElementSetAttributeValue(window,kAXSizeAttribute as CFString,dimensions)
                DispatchQueue.main.asyncAfter(deadline:.now()+0.24){
                    guard current(),app.isActive,let focused=attribute(root,kAXFocusedWindowAttribute),CFEqual(focused,window) else{completion(nil);return}
                    if fits(12) {completion("Accessibility");return}
                    guard !preferMenu,pressWindowMenu(app,path) else{completion(nil);return}
                    DispatchQueue.main.asyncAfter(deadline:.now()+0.55) {
                        if current(){completion(app.isActive && fits(32) ? "Window menu":nil)}
                    }
                }
            }
            if preferMenu && pressWindowMenu(app,path) {
                DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                    guard current() else{return}
                    if fits(36) {completion("Window menu")} else {resize()}
                }
            } else {resize()}
        }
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
    // Some browsers expose the active URL only on the web area or toolbar.
    // Never inspect arbitrary page text, inactive tabs, or descendants of web content.
    static func activeHost(_ app:NSRunningApplication)->String? {
        guard app.isActive else{return nil}
        if let host=document(app)?.host{return host}
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.08)
        guard let window=Quick.attribute(root,kAXFocusedWindowAttribute) else{return nil}
        return page(window as! AXUIElement)?.host
    }
    // The page shown by one browser window, without reading its contents.
    static func page(_ window:AXUIElement)->URL? {
        if let text=Quick.attribute(window,kAXDocumentAttribute) as? String,let url=URL(string:text),url.host != nil {return url}
        var stack=[window]
        let deadline=ProcessInfo.processInfo.systemUptime+0.10
        var address:URL?
        for _ in 0..<180 {
            guard let node=stack.popLast(),ProcessInfo.processInfo.systemUptime<deadline else{break}
            let role=Quick.attribute(node,kAXRoleAttribute) as? String
            if role=="AXWebArea" {
                if let url=Quick.attribute(node,"AXURL") as? URL,url.host != nil{return url}
                continue
            }
            if role=="AXTextField" {
                guard Quick.attribute(node,"AXIdentifier") as? String=="WEB_BROWSER_ADDRESS_AND_SEARCH_FIELD" ||
                      Quick.attribute(node,"AXDescription") as? String=="Address and search bar",
                      let value=Quick.attribute(node,"AXValue") as? String else{continue}
                address=URL(string:value.contains("://") ? value:"https://"+value)
                continue
            }
            if let children=Quick.attribute(node,kAXChildrenAttribute) as? [AXUIElement] {
                stack.append(contentsOf:children.prefix(80).reversed())
            }
        }
        return address
    }
    static func samePage(_ a:URL?,_ b:URL)->Bool {
        func path(_ u:URL)->String {u.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))}
        guard let a else{return false}
        return Quick.sameHost(a.host,b.host ?? "") && path(a)==path(b) && (a.query ?? "")==(b.query ?? "")
    }
    // Switch to a window already showing this page instead of opening a copy.
    static func openWindow(_ bundle:String,_ url:URL)->(NSRunningApplication,AXUIElement)? {
        guard AXIsProcessTrusted(),let app=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first else{return nil}
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.08)
        let deadline=ProcessInfo.processInfo.systemUptime+0.35
        for window in (Quick.attribute(root,kAXWindowsAttribute) as? [AXUIElement] ?? []).prefix(12) {
            guard ProcessInfo.processInfo.systemUptime<deadline else{return nil}
            if samePage(page(window),url) {return (app,window)}
        }
        return nil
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
    func learnedAction(_ cmd:String)->Quick? {
        guard learn,!privateMode,!bookLocked,!reviewOnly,let phrase=DestinationMemory.key(cmd) else{return nil}
        for kind in ["Preference","Inferred"] {
            for area in [scope,"Everywhere"] {
                guard let saved=book.facts.first(where:{$0.kind==kind && $0.scope==area && $0.destination?.phrase==phrase})?.destination,
                      let url=saved.url,url.scheme=="https",DestinationMemory.valid(url),
                      NSWorkspace.shared.urlForApplication(withBundleIdentifier:saved.bundle) != nil else{continue}
                return preferredSite(url) ?? .site(saved.bundle,url)
            }
        }
        return nil
    }
}

extension Quick {
    static func attribute(_ element:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,key as CFString,&value) == .success else{return nil}
        return value
    }
    // Point inspection never reads editable text, opens menus or dispatches clicks.
    static func control(at point:CGPoint,pid:pid_t)->(String,CGRect)? {
        let system=AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system,0.12)
        var hit:AXUIElement?
        guard AXUIElementCopyElementAtPosition(system,Float(point.x),Float(point.y),&hit) == .success, var item=hit else{return nil}
        for _ in 0..<4 {
            var owner:pid_t=0
            AXUIElementSetMessagingTimeout(item,0.12)
            guard AXUIElementGetPid(item,&owner) == .success,owner==pid,
                  let role=attribute(item,kAXRoleAttribute) as? String else{return nil}
            if ["AXButton","AXPopUpButton","AXCheckBox","AXRadioButton","AXMenuButton"].contains(role) {
                var pos=CGPoint.zero,size=CGSize.zero
                guard let name=[kAXTitleAttribute,kAXDescriptionAttribute].compactMap({attribute(item,$0) as? String}).first(where:{!$0.isEmpty && $0.count<=80}),
                      let p=attribute(item,kAXPositionAttribute),CFGetTypeID(p)==AXValueGetTypeID(),
                      let s=attribute(item,kAXSizeAttribute),CFGetTypeID(s)==AXValueGetTypeID(),
                      AXValueGetValue(p as! AXValue,.cgPoint,&pos),AXValueGetValue(s as! AXValue,.cgSize,&size) else{return nil}
                let box=CGRect(origin:pos,size:size)
                return box.contains(point) ? (name,box):nil
            }
            guard ["AXGroup","AXImage","AXStaticText"].contains(role),let parent=attribute(item,kAXParentAttribute),CFGetTypeID(parent)==AXUIElementGetTypeID() else{return nil}
            item=parent as! AXUIElement
        }
        return nil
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
            guard app.isActive,index<routes.count,!app.isTerminated,let data=try? JSONSerialization.data(withJSONObject:routes[index].1),let json=String(data:data,encoding:.utf8) else{done(false);return}
            let process=Process()
            process.executableURL=Bundle.main.url(forResource:"cu",withExtension:nil) ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin/cu")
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
            if let url=webDestination(cmd) {
                if case .open(let name)?=steps.last,let id=ids[name],["chrome","safari"].contains(name) {steps.append(.site(id,url))}
                else {steps.append(.destination(url))}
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

extension Quick {
    static func exactLaunch(_ input:String)->Quick? {
        launchName(input).map{.open($0)}
    }
    // People drop the first word of a name. Accept the ending of exactly one
    // installed application's name and nothing looser.
    static func fullName(_ key:String)->String? {
        guard key.count>=5,key.allSatisfy({$0.isLetter || $0==" "}) else{return nil}
        let found=installed.filter{$0.key.hasSuffix(" "+key)}
        guard Set(found.values).count==1 else{return nil}
        return found.keys.min{($0.count,$0)<($1.count,$1)}
    }
    static func capabilities(_ plan:[String:String])->[Quick] {
        guard plan["risk"]=="reversible",plan["route"]=="windows",
              let name=plan["first"]?.lowercased(),let first=bundle(name),
              let side=plan["placement"],let other=plan["second"]?.lowercased() else{return []}
        if !other.isEmpty {
            guard let second=bundle(other),first != second,["left","right"].contains(side) else{return []}
            return [.open(name),.tile(side),.open(other),.tile(side=="left" ? "right":"left")]
        }
        switch side {
        case "none":return [.open(name)]
        case "full","left","right":return [.open(name),.tile(side)]
        case "fullscreen","desktop":return [.open(name),.fullscreen(side=="fullscreen")]
        default:return []
        }
    }
    static func finalPlacement(_ actions:[Quick])->Bool {
        guard actions.contains(where:{if case .tile=$0{return true};return false}) else{return true}
        guard let top=NSScreen.screens.first?.frame.maxY,
              let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] else{return false}
        return NSScreen.screens.contains { screen in
            let area=screen.visibleFrame
            for (index,step) in actions.enumerated() {
                guard case .tile(let side)=step else{continue}
                guard index>0,case .open(let name)=actions[index-1],let id=bundle(name),
                      let row=rows.first(where:{ row in
                          guard row[kCGWindowLayer as String] as? Int==0,let pid=row[kCGWindowOwnerPID as String] as? Int32 else{return false}
                          return NSRunningApplication(processIdentifier:pid)?.bundleIdentifier==id
                      }),let raw=row[kCGWindowBounds as String] as? NSDictionary,
                      let box=CGRect(dictionaryRepresentation:raw) else{return false}
                let width=side=="full" ? area.width:floor(area.width/2)
                let x=side=="right" ? area.maxX-width:area.minX
                if abs(box.minX-x)>24 || abs(box.minY-(top-area.maxY))>24 ||
                    abs(box.width-width)>32 || abs(box.height-area.height)>32 {return false}
            }
            return true
        }
    }
}

extension Quick {
    // Keep the installed catalogue on device. Only send aliases for matching
    // bundles to the local bridge, never the entire inventory to the provider.
    static let ordinaryAppWords:Set<String>=["messages","notes","photos","mail","music","calendar","reminders","contacts","maps","books","files","pages","numbers","preview","shortcuts","home","news","weather","stocks","settings","zoom"]
    static func appMention(_ name:String,in words:String)->Bool {
        guard ordinaryAppWords.contains(name) else{return true}
        let escaped=NSRegularExpression.escapedPattern(for:name)
        return matches(words,#" (?:open|launch|quit|close|activate|switch to|go to|bring up|in|into|from|using|on|to|via|with) (?:the |apple )?"#+escaped+#" (?!in |out )"#)
            || words.contains(" "+name+" app ")
    }
    static let appIndex=installed.merging(ids){_,id in id}
    static let appNames=appIndex.keys.sorted{$0.count>$1.count}
    static func namedApps(_ text:String)->Set<String> {
        var words=" "+text.lowercased().split{!$0.isLetter && !$0.isNumber}.joined(separator:" ")+" "
        let original=words
        let index=appIndex
        var found=Set<String>()
        for name in appNames where name.count>1 {
            let term=" "+name+" "
            if words.contains(term),appMention(name,in:original),let bundle=index[name] {
                found.insert(bundle)
                words=words.replacingOccurrences(of:term,with:" ")
            }
        }
        return found
    }
    static func aliases(in text:String)->[String:String] {
        let matches=namedApps(text)
        return appIndex.filter{matches.contains($0.value)}
    }
}

extension Quick {
    // Only complete, unambiguous requests. Leave comparisons, corrections,
    // multiple stops and follow-up questions to the full computer-use lane.
    static func mapRequest(_ raw:String)->URL? {
        let s=clean(raw.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"!."))))
        guard !matches(s,#"[?;\n]|\b(then|and|instead|actually|unless|don't|not|except|without|via|after|before|send|share|save|book|compare|tell me|zoom|avoid|which|how|why)\b"#) else{return nil}
        let place=#"[\p{L}\d][\p{L}\d .,'’&-]{1,89}"#
        let provider=#"(apple maps|google maps|maps)"#
        var service="",origin="",destination=""
        if let m=s.wholeMatch(of:try! Regex("(?:(?:get|show|give me) )?(?:directions|a route|route) from ("+place+") to ("+place+") (?:in|on|using) "+provider)) {
            origin=String(m[1].substring!);destination=String(m[2].substring!);service=String(m[3].substring!)
            if origin.contains(" to ") || destination.contains(" to "){return nil}
        } else if let m=s.wholeMatch(of:try! Regex("(?:find|show me|show|look up|search for|open) ("+place+") (?:in|on|using) "+provider)) {
            destination=String(m[1].substring!);service=String(m[2].substring!)
        } else if let m=s.wholeMatch(of:try! Regex("(?:search |(?:in |on )?)"+provider+"[, ]+(?:for |find |search for |look up )("+place+")")) {
            service=String(m[1].substring!);destination=String(m[2].substring!)
        } else {return nil}
        guard !matches(destination,#"\b(it|there|this|that|directions|route|selected|them|him|her)\b"#) else{return nil}
        var c=URLComponents()
        if service=="google maps" {
            c.scheme="https";c.host="www.google.com";c.path=origin.isEmpty ? "/maps/search/":"/maps/dir/"
            c.queryItems=[URLQueryItem(name:"api",value:"1"),URLQueryItem(name:origin.isEmpty ? "query":"destination",value:destination)]
            if !origin.isEmpty {c.queryItems?.append(URLQueryItem(name:"origin",value:origin))}
        } else {
            c.scheme="maps";c.host=""
            c.queryItems=[URLQueryItem(name:origin.isEmpty ? "q":"daddr",value:destination)]
            if !origin.isEmpty {c.queryItems?.append(URLQueryItem(name:"saddr",value:origin))}
        }
        return c.url
    }
}

extension Quick {
    static func mapDetails(_ raw:String)->(URL,Int,Bool)? {
        guard raw.localizedCaseInsensitiveContains("maps") else{return nil}
        let lower=raw.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"!.")))
        let tail=#/^(.+?)[, ]+(?:(?:and |then )?zoom in (twice|once|two times|three times|3 times|2 times))?(?:[, ]*(?:and |then )?(?:tell me|read|show me) (?:the |its )?(?:street )?address(?: shown)?(?: on the (?:place )?card)?)?$/#
        if let m=lower.wholeMatch(of:tail),let url=mapRequest(String(m.1)),url.scheme=="maps",url.absoluteString.contains("?q=") {
            let zoom=m.2.map{["once":1,"twice":2,"2 times":2,"two times":2,"three times":3,"3 times":3][String($0)] ?? 0} ?? 0
            return (url,zoom,lower.contains("address"))
        }
        return mapRequest(raw).map{($0,0,false)}
    }
}

extension Agent {
    /// Read Maps off the main thread. A search field alone is never proof of a place.
    func inspectMap(_ url:URL,id:Int,attempt:Int=0){
        guard id==quickID,quickRunning,let items=URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems else{return}
        let query=items.first{$0.name=="q"}?.value
        let details=Quick.mapDetails(question)
        status=attempt==0 ? "Opening Maps":"Checking Maps"
        let app=NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.Maps").first
        let pid=app?.processIdentifier ?? 0
        DispatchQueue.global(qos:.userInitiated).async {
            var headings=[String](),stops=[String](),descriptions=[String](),buttons=[AXUIElement]()
            var route=false,nodes=0,rows=[String]()
            let deadline=ProcessInfo.processInfo.systemUptime+0.45
            func visit(_ el:AXUIElement,_ depth:Int){
                guard depth<24,nodes<900,ProcessInfo.processInfo.systemUptime<deadline else{return}
                nodes+=1
                let role=Quick.attribute(el,"AXRole") as? String ?? ""
                if ["AXButton","AXHeading","AXGenericElement"].contains(role),let label=Quick.attribute(el,"AXDescription") as? String {
                    if role=="AXHeading" {headings.append(label)}
                    if role=="AXButton" && label.contains(" · ") {rows.append(label)}
                    if role=="AXButton" && label=="Zoom in" {buttons.append(el)}
                    if role=="AXButton" && label.hasPrefix("Reorder ") {stops.append(String(label.dropFirst(8)))}
                    if role=="AXGenericElement" && label.hasPrefix("Active route,") {route=true}
                }
                if role=="AXTextArea",let text=Quick.attribute(el,"AXValue") as? String {descriptions.append(text)}
                for c in Quick.attribute(el,"AXChildren") as? [AXUIElement] ?? [] {visit(c,depth+1)}
            }
            if pid>0 {
                let root=AXUIElementCreateApplication(pid);AXUIElementSetMessagingTimeout(root,0.12)
                if let win=Quick.attribute(root,"AXFocusedWindow"){visit(win as! AXUIElement,0)}
            }
            let choices=MapRead.categories(query ?? "",rows)
            let result=MapRead(headings:headings,stops:stops,descriptions:descriptions,buttons:buttons,route:route)
            DispatchQueue.main.async {
                guard self.quickID==id,self.quickRunning else{return}
                func finish(_ message:String,_ verified:Bool){
                    self.quickRunning=false;self.setupCandidate=[];self.quickQueue=[];self.quickTarget=nil
                    self.answer=message;self.outcome=verified ? "verified":"reported";self.unread=true
                    self.activity["outcome"]=self.outcome;self.activity["lastResult"]=message
                    self.record(self.outcome);self.controllerResult()
                }
                if pid>0,NSWorkspace.shared.frontmostApplication?.processIdentifier==pid {
                    if query != nil,attempt>=3,choices.count>1 {
                        return finish("Maps shows multiple matches. Which one do you mean? "+choices.prefix(4).joined(separator:" or ")+"?",false)
                    }
                    if let q=query,let title=result.title(q) {
                        let zoom=details?.1 ?? 0,needsAddress=details?.2==true
                        let address=needsAddress ? result.address:nil
                        if (!needsAddress || address != nil || attempt>=7) && (zoom==0 || result.buttons.count==1 || attempt>=7) {
                            var report=address.map{"\(title) · \($0)."} ?? "Opened \(title)."
                            if needsAddress && address==nil {report+=" I couldn’t read an address on the card."}
                            var count=0
                            if result.buttons.count==1 {
                                for _ in 0..<zoom {
                                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier==pid,AXUIElementPerformAction(result.buttons[0],kAXPressAction as CFString) == .success else{break}
                                    count+=1
                                }
                            }
                            if zoom>0 {report+=" Sent \(count) of \(zoom) zoom clicks."}
                            return finish(report,zoom==0 && (!needsAddress || address != nil))
                        }
                    } else if query==nil,result.route,result.stops.count==2,
                              items.allSatisfy({i in MapRead.related(i.value ?? "",result.stops[i.name=="saddr" ? 0:1])}) {
                        return finish("Maps shows a route from "+result.stops[0]+" to "+result.stops[1]+".",true)
                    }
                }
                if attempt>=10 {return finish(query==nil ? "Sent the route to Maps. I couldn’t confirm both stops.":"Sent the search to Maps. I couldn’t confirm a single place.",false)}
                DispatchQueue.main.asyncAfter(deadline:.now()+0.22){self.inspectMap(url,id:id,attempt:attempt+1)}
            }
        }
    }
    private func controllerResult(){controller.finished(self);presentCallResult();drainSpeech()}
}

struct MapRead {
    let headings:[String],stops:[String],descriptions:[String],buttons:[AXUIElement],route:Bool
    static func categories(_ query:String,_ rows:[String])->[String] {
        func name(_ text:String)->String {
            let s=text.lowercased().trimmingCharacters(in:.whitespaces)
            return s.hasPrefix("the ") ? String(s.dropFirst(4)):s
        }
        var choices=[String]()
        for row in rows {
            let parts=row.components(separatedBy:" · ")[0].components(separatedBy:", ")
            guard parts.count==2,name(parts[0])==name(query),!parts[1].isEmpty else{continue}
            if !choices.contains(parts[1]) {choices.append(parts[1])}
        }
        return choices
    }
    static func related(_ query:String,_ actual:String)->Bool {
        let a=query.lowercased().split(separator:" "),b=actual.lowercased().split(separator:" ")
        guard !a.isEmpty,!b.isEmpty else{return false}
        if a==b || a.sorted()==b.sorted(){return true}
        // A card can omit the city or include a venue type.
        return min(a.count,b.count)>=2 && (a.starts(with:b) || b.starts(with:a))
    }
    func title(_ q:String)->String? {
        let hits=headings.map{String($0.prefix{$0 != ","})}.filter{Self.related(q,$0)}
        return hits.count==1 ? hits[0]:nil
    }
    var address:String? {
        for text in descriptions {
            if let detector=try? NSDataDetector(types:NSTextCheckingResult.CheckingType.address.rawValue),
               let match=detector.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),let r=Range(match.range,in:text){return String(text[r])}
        }
        return nil
    }
}
