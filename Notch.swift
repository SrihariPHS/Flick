import Carbon
import AppKit
import Security

/// Shows Flick in the Mac's notch, for people who use Nook. Flick still hears, thinks and acts. Nook draws what
/// this sends and returns what was pressed. Without Nook it is one waiting socket, and Flick looks as it always has.
///
/// Whatever is on the other end can make Flick act, so it is trusted by its code signature, once, by you. A Flick that
/// comes inside Nook was put there by Nook, so it needs no asking: turning Flick on in Nook is the answer.
///
/// Version 2 of the link also carries the words the pill shows and every Flick in the row. Either end can be the
/// older one: what it doesn't know it leaves out.
final class NotchLink {
    static let shared=NotchLink()
    static let key="notchLink",peerKey="notchPeer"
    static var folder:URL {Home.folder}
    static var path:String {ProcessInfo.processInfo.environment["FLICK_NOTCH_SOCKET"] ?? folder.appendingPathComponent("notch.sock").path}
    /// On unless you turn it off. Nothing is shared until you also approve Nook.
    static var allowed:Bool {
        get {defaults.object(forKey:key) as? Bool ?? true}
        set {defaults.set(newValue,forKey:key);if newValue {shared.start()} else {shared.stop();defaults.removeObject(forKey:peerKey)}}
    }
    private(set) var attached=false
    private var door:Int32 = -1,client:Int32 = -1
    private var doorSource:DispatchSourceRead?,source:DispatchSourceRead?
    /// The file this copy put there, so it never removes another copy's, and the folder it is in.
    private var mark:ino_t=0,folderWatch:DispatchSourceFileSystemObject?,otherWatch:DispatchSourceProcess?
    private var buffer=Data(),last=Data(),lastLevel = -1.0
    private var watching=false,front=false,peer:pid_t=0
    /// The question about a Nook it doesn't know is on screen, or was answered with no.
    private(set) var asking=false,refused=false
    private var draftNumber=0
    /// What the other end can draw. An older Nook shows one Flick.
    private(set) var version=1
    /// The app this Flick came inside, if it did.
    static let home:URL? = {
        let outer=Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return outer.pathExtension=="app" ? outer:nil
    }()

    func start(){
        guard Self.allowed,door<0 else{return}
        try? FileManager.default.createDirectory(at:Self.folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
        let path=Self.path,room=MemoryLayout.size(ofValue:address.sun_path)
        guard path.utf8.count<room else{return}
        withUnsafeMutableBytes(of:&address.sun_path){raw in for (i,b) in path.utf8.enumerated(){raw[i]=b}}
        // Another Flick is open and answering there. It keeps its place, and this one takes it once that one has gone.
        if let other=Self.answering(&address) {keepDoor();follow(other);return}
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else{return}
        unlink(path)
        let mask=umask(0o077)
        let bound=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){bind(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        umask(mask)
        guard bound==0,listen(fd,4)==0 else{close(fd);return}
        chmod(path,0o600)
        door=fd;mark=Self.node(path) ?? 0
        let s=DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        s.setEventHandler{[weak self] in self?.knock()}
        s.setCancelHandler{close(fd)}
        s.resume();doorSource=s
        keepDoor()
    }
    func stop(){
        letGo()
        folderWatch?.cancel();folderWatch=nil
        otherWatch?.cancel();otherWatch=nil
        shutDoor()
    }
    /// The process that answers at that place, or nil when nobody does, as after a crash.
    private static func answering(_ address:inout sockaddr_un)->pid_t? {
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        guard fd>=0 else{return nil}
        defer{close(fd)}
        let there=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        guard there==0 else{return nil}
        var pid:pid_t=0,size=socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&pid,&size)==0 && pid>0 ? pid:nil
    }
    /// One that crashes leaves its file behind, so its going is watched for as well as the file's.
    private func follow(_ other:pid_t){
        otherWatch?.cancel();otherWatch=nil
        guard other != getpid() else{return}
        let s=DispatchSource.makeProcessSource(identifier:other,eventMask:.exit,queue:.main)
        s.setEventHandler{[weak self] in self?.otherWatch?.cancel();self?.otherWatch=nil;self?.start()}
        s.resume();otherWatch=s
    }
    private func shutDoor(){
        guard door>=0 else{return}
        doorSource?.cancel();doorSource=nil;door = -1
        if Self.node(Self.path)==mark {unlink(Self.path)}
    }
    private static func node(_ path:String)->ino_t? {var s=stat();return lstat(path,&s)==0 ? s.st_ino:nil}
    /// Another copy that was open for a moment, or a tidy-up of the folder, takes the file away. This one would then wait
    /// at a door nobody can find, and Nook would say Flick is too old. So when it goes, it is put back.
    private func keepDoor(){
        guard folderWatch==nil else{return}
        let folder=open(URL(fileURLWithPath:Self.path).deletingLastPathComponent().path,O_EVTONLY)
        guard folder>=0 else{return}
        let s=DispatchSource.makeFileSystemObjectSource(fileDescriptor:folder,eventMask:.write,queue:.main)
        s.setEventHandler{[weak self] in
            guard let self,Self.node(Self.path)==nil else{return}
            self.shutDoor();self.start()
        }
        s.setCancelHandler{close(folder)}
        s.resume();folderWatch=s
    }

    // MARK: Who is it?

    private func knock(){
        let fd=accept(door,nil,nil)
        guard fd>=0 else{return}
        guard let peer=Peer(fd) else{close(fd);return}
        if let saved=defaults.string(forKey:Self.peerKey),peer.matches(saved) {attach(fd,peer.pid);return}
        if peer.id=="app.nook.Nook",let home=Self.home,peer.path==home.path {attach(fd,peer.pid);return}
        // Only Nook may ask, and once until Flick next opens.
        guard peer.id=="app.nook.Nook",!asking,!refused else{close(fd);return}
        asking=true
        DispatchQueue.main.async {
            let alert=NSAlert()
            alert.messageText="Show Flick in Nook’s notch?"
            alert.informativeText="You can then type, talk and answer Flick from the notch. Nook will see your requests and Flick’s replies, and can send requests to Flick. You can turn this off in Flick under Settings → General."
            alert.addButton(withTitle:"Allow");alert.addButton(withTitle:"Don’t Allow")
            NSApp.activate(ignoringOtherApps:true)
            let yes=alert.runModal() == .alertFirstButtonReturn
            self.asking=false
            if yes && Self.allowed && self.door>=0 {defaults.set(peer.requirement,forKey:Self.peerKey);self.attach(fd,peer.pid)} else {self.refused=true;close(fd)}
        }
    }

    /// The process on the other end, as macOS knows it. A process ID could be reused, so this uses its audit token.
    private struct Peer {
        let id:String,requirement:String,path:String,pid:pid_t
        private let code:SecCode
        init?(_ fd:Int32){
            var uid=uid_t(),gid=gid_t()
            guard getpeereid(fd,&uid,&gid)==0,uid==getuid() else{return nil}
            var token=audit_token_t(),size=socklen_t(MemoryLayout<audit_token_t>.size)
            guard getsockopt(fd,SOL_LOCAL,LOCAL_PEERTOKEN,&token,&size)==0 else{return nil}
            let data=withUnsafeBytes(of:&token){Data($0)}
            var code:SecCode?,fixed:SecStaticCode?,rule:SecRequirement?,text:CFString?,info:CFDictionary?,place:CFURL?
            guard SecCodeCopyGuestWithAttributes(nil,[kSecGuestAttributeAudit:data] as CFDictionary,[],&code)==errSecSuccess,let code,
                  SecCodeCheckValidity(code,[],nil)==errSecSuccess,
                  SecCodeCopyStaticCode(code,[],&fixed)==errSecSuccess,let fixed,
                  SecCodeCopyDesignatedRequirement(fixed,[],&rule)==errSecSuccess,let rule,
                  SecRequirementCopyString(rule,[],&text)==errSecSuccess,let text,
                  SecCodeCopySigningInformation(fixed,[],&info)==errSecSuccess,
                  SecCodeCopyPath(fixed,[],&place)==errSecSuccess,let place,
                  let id=(info as? [String:Any])?[kSecCodeInfoIdentifier as String] as? String else{return nil}
            self.code=code;self.id=id;requirement=text as String;path=(place as URL).resolvingSymlinksInPath().path
            var other=pid_t(),length=socklen_t(MemoryLayout<pid_t>.size)
            pid=getsockopt(fd,SOL_LOCAL,LOCAL_PEERPID,&other,&length)==0 ? other:0
        }
        func matches(_ saved:String)->Bool {
            var rule:SecRequirement?
            return SecRequirementCreateWithString(saved as CFString,[],&rule)==errSecSuccess && rule != nil && SecCodeCheckValidity(code,[],rule)==errSecSuccess
        }
    }

    /// Using Flick from the notch isn’t taking the Mac back from it.
    func owns(_ e:NSEvent)->Bool {
        guard attached,front else{return false}
        if e.type == .keyDown {return true}
        let window=NSWindow.windowNumber(at:NSEvent.mouseLocation,belowWindowWithWindowNumber:0)
        let info=(CGWindowListCopyWindowInfo([.optionIncludingWindow],CGWindowID(window)) as? [[String:Any]])?.first
        return info?[kCGWindowOwnerPID as String] as? pid_t==peer
    }

    // MARK: The link

    private func attach(_ fd:Int32,_ pid:pid_t){
        letGo()
        var on:Int32=1;setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&on,socklen_t(MemoryLayout<Int32>.size))
        _=fcntl(fd,F_SETFL,O_NONBLOCK)
        client=fd;peer=pid;attached=true;version=1;buffer=Data();last=Data();lastLevel = -1
        let s=DispatchSource.makeReadSource(fileDescriptor:fd,queue:.main)
        s.setEventHandler{[weak self] in self?.read()}
        s.setCancelHandler{close(fd)}
        s.resume();source=s
        controller.a.inline=false
        controller.a.pillVisible=false;controller.pill.orderOut(nil);controller.syncEscape()
        controller.item.isVisible=false
        write(["hello":"flick","version":2]);push()
    }
    private func letGo(){
        guard attached else{return}
        shutdown(client,SHUT_RDWR)
        attached=false;watching=false;front=false;client = -1;source?.cancel();source=nil
        controller.item.isVisible=true
        // Back to Flick's own look.
        controller.presentActivity()
    }
    private func read(){
        var bytes=[UInt8](repeating:0,count:65536)
        while true {
            let n=Darwin.read(client,&bytes,bytes.count)
            if n>0 {
                buffer.append(contentsOf:bytes[0..<n])
                guard buffer.count<1_000_000 else{letGo();return}
            } else if n<0 && (errno==EAGAIN || errno==EINTR) {break}
            else {letGo();return}
        }
        while let end=buffer.firstIndex(of:10) {
            let line=Data(buffer[buffer.startIndex..<end]);buffer=Data(buffer[buffer.index(after:end)...])
            if let d=try? JSONSerialization.jsonObject(with:line) as? [String:Any] {act(d)}
            guard attached else{return}
        }
    }
    private func write(_ object:[String:Any]){
        guard attached,let body=try? JSONSerialization.data(withJSONObject:object,options:.sortedKeys) else{return}
        send(body+Data([10]))
    }
    private func send(_ data:Data){
        var sent=0,tries=0
        data.withUnsafeBytes{raw in
            while sent<data.count && tries<50 {
                let n=Darwin.write(client,raw.baseAddress!+sent,data.count-sent)
                if n>0 {sent+=n}
                else if n<0 && errno==EAGAIN {var p=pollfd(fd:client,events:Int16(POLLOUT),revents:0);_=poll(&p,1,10);tries+=1}
                else if n<0 && errno==EINTR {continue}
                else {break}
            }
        }
        // A reader that has stopped reading must not hold Flick up.
        if sent<data.count {DispatchQueue.main.async {self.letGo()}}
    }

    /// Flick wants its typing box. The notch is where it is now.
    func show(_ how:String="show"){write(["show":how])}

    /// Sends what changed. Called whenever Flick redraws itself, so nothing has to ask.
    func pushLevel(_ level:Double){
        guard attached,watching,abs(level-lastLevel)>0.04 else{return}
        lastLevel=level;write(["level":(level*100).rounded()/100])
    }
    func push(){
        guard attached else{return}
        let a=controller.a
        if a.conversation {pushLevel(a.level)}
        var state:[String:Any]=["phase":a.phase,"mark":a.mark,"busy":a.busy,"quick":a.quickRunning,"call":a.conversation,"paused":a.paused,"failed":a.failed,"muted":a.muted,
            "hearing":a.hearing,"listening":a.listening,"preparing":a.preparing,"ready":a.ready,"pending":a.pending,"canSubmit":a.ready && !a.pending && !a.quickRunning && (!a.busy || a.steerable),
            "question":String(a.question.prefix(1000)),"answer":String(a.answer.prefix(20000)),"reply":a.replyText,"caption":a.muted || ((a.busy || a.quickRunning) && !a.hearing) ? a.taskDetail:a.caption,"hint":a.hint,"attachment":a.hasContext ? a.attachmentName:"","pinned":!a.pinned.isEmpty,
            "focus":a.privateMode ? "Private":a.focus,"private":a.privateMode,"draft":a.draft,"draftNumber":draftNumber,"outcome":a.outcome,"unread":a.unread,"queue":a.queue.count,
            "started":a.started.timeIntervalSince1970,"callStarted":a.callStarted.timeIntervalSince1970,"access":a.accessMessage,"accessLines":a.accessMessage.isEmpty ? []:a.accessLines,"accessKey":a.accessID.map{String(describing:$0)} ?? "",
            "engine":a.engineName,"claude":a.claude,"model":a.claude ? a.claudeModel:a.runningModel,"fast":a.runningFast,"effort":Int(a.effort),
            "room":a.room.rawValue,"onlyNamed":a.onlyNamed,"videoMode":a.videoMode,"voiceUnmute":a.voiceUnmute,"tuck":true,"control":AXIsProcessTrusted()]
        if version>1 {for (k,v) in pill(a) {state[k]=v}}
        state["models"]=(a.claude ? Model.claude:a.offered).map{["id":$0.id,"name":$0.name]}
        guard let body=try? JSONSerialization.data(withJSONObject:["state":state],options:.sortedKeys),body != last else{return}
        last=body;send(body+Data([10]))
    }

    /// The pill in Flick's own words, so Nook says exactly what Flick would, and the others in the row.
    private func pill(_ a:Agent)->[String:Any] {
        let flock=controller.flock
        var d:[String:Any]=["title":a.pillTitle,"note":a.pillNote,"sign":a.pillMark,"attention":a.needsHelp || a.spent,"words":String(a.reply.prefix(20000)),
            "lasting":a.lasting,"behind":a.backgroundTurn,"behindNext":a.backgroundNext,
            "image":a.imageURL?.path ?? "","pinnedText":String(a.pinned.prefix(40)),"collecting":a.mode=="Listen only" && a.conversation,"held":String(a.held.suffix(160)),
            "veiled":a.conversation && a.replyText==Agent.hiddenReply,"learned":a.lastLearned==nil || !a.hint.isEmpty ? "":a.memoryNotice.isEmpty ? "Saved to memory":a.memoryNotice,
            "watching":a.watchURL?.lastPathComponent ?? "","steps":a.showSteps && a.working ? a.trail.suffix(4).map{String($0.prefix(200))}:[],"showSteps":a.showSteps,
            "past":a.privateMode ? []:a.book.entries.prefix(10).map{["id":$0.id.uuidString,"title":String($0.title.prefix(48))]}]
        d["row"]=flock.all.map{f in ["id":f.ident.uuidString,"title":f.parkedTitle,"hue":f.hue,"open":f===a,"working":f.working,"call":f.conversation,"alert":!f.accessMessage.isEmpty,
            "sign":f.pillMark,"attention":f.needsHelp || f.spent,"unread":f.unread,"quiet":f.reply.isEmpty && !f.paused && !f.needsHelp,"stopped":f.outcome=="stopped"] as [String:Any]}
        d["full"]=flock.full
        return d
    }
    /// The Flick a message names. One that has gone since is nobody.
    private func named(_ d:[String:Any])->Agent? {controller.flock.all.first{$0.ident.uuidString==d["id"] as? String}}

    private func act(_ d:[String:Any]){
        let a=controller.a,text=d["text"] as? String ?? ""
        switch d["do"] as? String {
        case "hello":version=max(1,min(2,d["version"] as? Int ?? 1));last=Data()
        case "watch":watching=d["on"] as? Bool ?? false
        case "front":front=d["on"] as? Bool ?? false
        case "opened":controller.prepareComposer()
        case "draft":
            a.draft=String(text.prefix(20000));draftNumber=d["number"] as? Int ?? 0
            if !a.draft.isEmpty && !a.busy && !a.paused && a.ready && a.input==nil {a.boot(connect:true)}
        case "submit":a.draft=String(text.prefix(20000));draftNumber=d["number"] as? Int ?? 0
            // The same as pressing Return in the pill: words for a busy Flick wait their turn, and “stop” stops.
            if version>1 {controller.sendInline()} else {a.submit()}
        case "talk":if !a.conversation {controller.talk()}
        case "hangup":a.stopVoice()
        case "mute":a.toggleMute()
        case "stop":controller.stop()
        case "pause":a.pauseWork()
        case "resume":a.resumeWork()
        case "discard":a.clearCheckpoint()
        case "answer":
            // Only the question that was on screen. A newer one needs its own answer.
            guard let key=d["key"] as? String,!key.isEmpty,a.accessID.map({String(describing:$0)})==key,let allow=d["allow"] as? Bool else{break}
            a.answerAccess(allow)
        case "new":if !a.busy {a.reset()}
        case "seen":a.unread=false;a.watchNotice=false;a.hush()
        case "attach":if let path=d["path"] as? String {a.attach(URL(fileURLWithPath:path))}
        case "clipboard":a.clipboard()
        case "pin":if a.pinned.isEmpty {a.pinSelection()} else {a.pinned="";a.hint=""}
        case "detach":a.detach()
        case "next":if !a.busy,a.draft.isEmpty,!a.queue.isEmpty {a.draft=a.queue.removeFirst()}
        case "library":controller.openSettings(SettingsTab.nook(d["tab"] as? Int ?? 0))
        case "engine":
            guard !a.busy,!a.conversation else{break}
            if let claude=d["claude"] as? Bool,claude != a.claude {a.claude=claude;a.recall()}
            if let model=d["model"] as? String {if a.claude {a.claudeModel=model} else {a.model=model}}
            if let fast=d["fast"] as? Bool {a.fast=fast}
            if let effort=d["effort"] as? Int,levels.indices.contains(effort) {a.effort=Double(effort)}
            a.offered=Model.offered();a.boot()
        case "room":if let room=Room(rawValue:text) {a.room=room}
        case "onlyNamed":a.onlyNamed=d["on"] as? Bool ?? false
        case "videoMode":a.videoMode=d["on"] as? Bool ?? false
        case "voiceUnmute":a.voiceUnmute=d["on"] as? Bool ?? true
        // The row. A Flick is named, so a press can't land on one that took its place.
        case "add":controller.addFlick()
        case "turn":if let f=named(d) {controller.turn(to:f)}
        case "close":if let f=named(d),controller.flock.several {controller.closeFlick(f)}
        case "endCall":if let f=named(d) {controller.hangUp(f)}
        case "halt":if let f=named(d) {f.clearCallContext();f.voiceBacklog=[];if f.quickRunning {f.stopQuick()} else if f.busy {f.send()}}
        // The task.
        case "behind":a.moveBehind()
        case "behindNext":a.backgroundNext=d["on"] as? Bool ?? !a.backgroundNext
        case "steps":a.showSteps.toggle()
        case "go":if a.mode=="Listen only",a.conversation {a.handleVoice("go")}
        case "unveil":if a.conversation,a.replyText==Agent.hiddenReply {a.replyText=a.hiddenText}
        case "dropped":a.clearCheckpoint();if a.answer==Agent.pausedNote {a.answer="";a.outcome=""}
        // What goes with the words.
        case "capture":if !a.claude {a.captureScreen()}
        case "selection":a.useSelection()
        case "clearHint":a.hint="";a.lastLearned=nil
        case "forget":if let id=a.lastLearned {a.book.facts.removeAll{$0.id==id};a.lastLearned=nil;a.saveBook()}
        case "review":if let id=d["id"] as? String,let entry=a.book.entries.first(where:{$0.id.uuidString==id}) {a.review(entry)}
        case "queue":if !a.draft.isEmpty,!a.hasContext,!a.pending {a.queue.append(a.draft);a.draft=""}
        case "watchFile":a.watch()
        case "unwatch":a.watchURL=nil
        case "quit":controller.quit()
        default:break
        }
        push()
    }
}

// MARK: Opened by itself

/// For people who show Flick in Nook, opening Flick opens it there, and opens Nook first if it has to. Nook brings a Flick
/// of its own, so this one steps aside before it has a pill, a shortcut or a socket, and there are never two. A Nook
/// without one (on an Intel Mac there is none) shows this one. Without Nook, or if it doesn't come, Flick is as it always was.
enum Handoff {
    /// Nook has been asked to show this Flick and hasn't yet, so its own pill waits.
    private(set) static var waiting=false
    /// Where Nook is, if you show Flick in it. Nook's own settings say so. Checks bring a stand-in.
    static var nook:URL? {
        guard NotchLink.allowed,NotchLink.home==nil else{return nil}
        if let path=ProcessInfo.processInfo.environment["FLICK_NOOK"] {return path.isEmpty ? nil:URL(fileURLWithPath:path)}
        guard UserDefaults(suiteName:"app.nook.Nook")?.bool(forKey:"flick.show")==true,
              let app=NSWorkspace.shared.urlForApplication(withBundleIdentifier:"app.nook.Nook"),!app.path.contains("/.Trash/") else{return nil}
        return app
    }
    private static func carries(_ nook:URL)->Bool {FileManager.default.fileExists(atPath:nook.appendingPathComponent("Contents/Helpers/Flick.app").path)}
    /// Opened with the Mac rather than by you: nothing should come forward.
    private static var atLogin:Bool {
        let e=NSAppleEventManager.shared().currentAppleEvent
        return e?.eventID==kAEOpenApplication && e?.paramDescriptor(forKeyword:keyAEPropData)?.enumCodeValue==keyAELaunchedAsLogInItem
    }

    /// `go` is everything Flick does when it opens.
    static func start(_ go:@escaping()->Void){
        guard let nook else{return go()}
        let quiet=atLogin
        if carries(nook) {
            // Not even its icon, for the moment this takes.
            controller.item.isVisible=false
            tell(nook,quiet ? "handover?arg=quiet":"handover"){ok in if ok {app.terminate(nil)} else {controller.item.isVisible=true;go()}}
        } else if defaults.bool(forKey:"welcomed") {
            waiting=true;go();show(in:nook,quiet:quiet)
        } else {go()}
    }
    /// Opened again while it is running. False when there is no Nook to show it.
    static func again()->Bool {
        guard !NotchLink.shared.attached,!NotchLink.shared.refused,!waiting,let nook else{return false}
        waiting=true;show(in:nook,quiet:false);return true
    }
    /// Its own shortcut was pressed: that is answered here and now.
    static func cancel(){waiting=false}

    private static func show(in nook:URL,quiet:Bool){
        tell(nook,quiet ? "here":"open"){ok in ok ? wait(until:Date().addingTimeInterval(6),quiet):stay(quiet)}
    }
    /// Nook joins within a second or two. The question about a Nook it doesn't know takes as long as you take.
    private static func wait(until end:Date,_ quiet:Bool){
        let link=NotchLink.shared
        guard waiting else{return}
        if link.attached {waiting=false}
        else if link.refused || (Date()>end && !link.asking) {stay(quiet)}
        else {DispatchQueue.main.asyncAfter(deadline:.now()+0.2){wait(until:link.asking ? Date().addingTimeInterval(6):end,quiet)}}
    }
    private static func stay(_ quiet:Bool){
        guard waiting else{return}
        waiting=false
        if !quiet {controller.show()} else if defaults.object(forKey:"pillOpen") as? Bool ?? true {controller.presentActivity()}
    }
    private static func tell(_ nook:URL,_ words:String,_ done:@escaping(Bool)->Void){
        let how=NSWorkspace.OpenConfiguration();how.activates=false;how.addsToRecentItems=false
        NSWorkspace.shared.open([URL(string:"nook://flick/"+words)!],withApplicationAt:nook,configuration:how){_,error in
            DispatchQueue.main.async {done(error==nil)}
        }
    }
}

/// Where this Flick keeps its settings and files. A copy built under another name keeps its own.
enum Home {
    static let name=Bundle.main.object(forInfoDictionaryKey:"CFBundleName") as? String ?? "Flick"
    static let copy=name=="Flick Cua"
    static let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/"+(copy ? name:"Flick"))
    /// The copy adds Control and Option, so that both can be open and each answers only its own keys.
    static let ask=copy ? "⌃⌥⌘→":"⌘→",talk=copy ? "⌃⌥⌘.":"⌘.",stop=copy ? "⌃⌥⌘←":"⌃⌥→",add=copy ? "⌃⌥⌘,":"⌥⌘."
    static func spaced(_ keys:String)->String {keys.map(String.init).joined(separator:" ")}
    static func modifiers(_ usual:Int)->UInt32 {UInt32(copy ? controlKey|optionKey|cmdKey:usual)}
}
