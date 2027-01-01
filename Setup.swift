import AppKit
import CryptoKit
import Darwin

// What a new Mac doesn't have yet: the assistant Flick thinks with, and the model that turns speech into words.
// Flick gets both itself, checks them against a fixed checksum and says how far it is.

/// One file, always the same one.
struct Supply {
    let url:URL,sum:String,size:Int64,to:URL
    /// The one program to take out of it, when it comes packed.
    var inside:String?=nil
    /// A program is ready only at its installed size, with permission to run.
    var executableSize:Int64?=nil
    var unpackedSum:String?=nil
    /// Free space to have before starting.
    var room:Int64 {inside==nil ? size+100_000_000:size*5}
    var ready:Bool {
        let files=FileManager.default
        guard inside != nil || executableSize != nil else{return files.fileExists(atPath:to.path)}
        guard files.isExecutableFile(atPath:to.path),let info=try? to.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              info.isRegularFile==true,let bytes=info.fileSize,bytes>0 else{return false}
        return executableSize==nil || Int64(bytes)==executableSize
    }
}
enum Fetch:Equatable {
    case idle,getting(Double,String),done,failed(String)
    var busy:Bool {if case .getting=self {true} else {false}}
}
/// What to tell the person.
struct Trouble:LocalizedError {
    let say:String
    var errorDescription:String? {say}
    static let offline=Trouble(say:"Flick couldn’t get online. Check your internet connection, then try again.")
    static let damaged=Trouble(say:"The download came through damaged. Try again, or try another network.")
    static func full(_ need:Int64)->Trouble {Trouble(say:"Flick needs \(max(1,(need+99_999_999)/100_000_000)*100) MB of free space on this Mac. Make some room, then try again.")}
    static let unsaved=Trouble(say:"Flick couldn’t save a file it needs. Check there is free space on this Mac, then try again.")
}

/// Fetches one supply on the thread it is called from. It carries on from where an earlier try stopped, and only a
/// file with the right checksum ever appears under its real name.
final class Fetcher:NSObject,URLSessionDataDelegate {
    private var file:FileHandle?,done:Int64=0,first:Int64=0,trouble:Error?
    private var progress:(Int64)->Void={_ in}
    private let finished=DispatchSemaphore(value:0)

    static func get(_ s:Supply,tries:Int=5,pause:Double=0.5,progress:@escaping(Int64)->Void={_ in}) throws {
        // A failed launch may be a damaged copy with the right length. Check on
        // this worker, never on the main thread during normal discovery.
        func intact()->Bool {s.ready && (s.executableSize==nil || sum(s.to)==(s.unpackedSum ?? s.sum))}
        if s.executableSize==nil && s.ready {return}
        let folder=s.to.deletingLastPathComponent(),part=folder.appendingPathComponent(s.to.lastPathComponent+".part")
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        // Two Flicks never write the same file. The second waits, then finds it there.
        let lock=open(folder.appendingPathComponent(".lock").path,O_CREAT|O_RDWR|O_CLOEXEC,0o600)
        guard lock>=0 else{throw Trouble.unsaved}
        defer {flock(lock,LOCK_UN);close(lock)}
        flock(lock,LOCK_EX)
        if intact() {return}
        // What macOS would make room for. Some disks and virtual Macs say 0 to that, so then what is free right now.
        let disk=try? folder.resourceValues(forKeys:[.volumeAvailableCapacityForImportantUsageKey,.volumeAvailableCapacityKey])
        let free=max(disk?.volumeAvailableCapacityForImportantUsage ?? 0,Int64(disk?.volumeAvailableCapacity ?? 0))
        if free>0,free<s.room {throw Trouble.full(s.room)}
        var last=Trouble.offline
        for n in 0..<tries {
            if n>0 {Thread.sleep(forTimeInterval:pause*Double(1<<n))}
            let have=Int64((try? part.resourceValues(forKeys:[.fileSizeKey]))?.fileSize ?? 0)
            if have != s.size {
                do {try Fetcher().download(s.url,to:part,from:have,size:s.size,progress)} catch let e as Trouble {throw e} catch {last = .offline;continue}
            }
            guard sum(part)==s.sum else {try? FileManager.default.removeItem(at:part);last = .damaged;continue}
            do {try place(part,s)} catch {throw Trouble.unsaved}
            return
        }
        throw last
    }
    static func sum(_ url:URL)->String {
        guard let f=try? FileHandle(forReadingFrom:url) else{return ""}
        defer {try? f.close()}
        var hash=SHA256()
        while let data=try? f.read(upToCount:1<<20),!data.isEmpty {hash.update(data:data)}
        return hash.finalize().map{String(format:"%02x",$0)}.joined()
    }
    private static func place(_ part:URL,_ s:Supply) throws {
        let files=FileManager.default
        guard let inside=s.inside else {
            if s.executableSize != nil {
                try files.setAttributes([.posixPermissions:0o755],ofItemAtPath:part.path)
                guard rename(part.path,s.to.path)==0 else{throw Trouble.unsaved}
            } else {try files.moveItem(at:part,to:s.to)}
            return
        }
        let work=s.to.deletingLastPathComponent().appendingPathComponent(".unpacking")
        try? files.removeItem(at:work);try files.createDirectory(at:work,withIntermediateDirectories:true)
        defer {try? files.removeItem(at:work)}
        let tar=Process();tar.executableURL=URL(fileURLWithPath:"/usr/bin/tar")
        tar.arguments=["-xzf",part.path,"-C",work.path,inside];tar.standardError=FileHandle.nullDevice
        try tar.run();tar.waitUntilExit()
        guard tar.terminationStatus==0 else{throw Trouble.unsaved}
        let program=work.appendingPathComponent(inside)
        try files.setAttributes([.posixPermissions:0o755],ofItemAtPath:program.path)
        guard rename(program.path,s.to.path)==0 else{throw Trouble.unsaved}
        try? files.removeItem(at:part)
    }
    private func download(_ url:URL,to part:URL,from:Int64,size:Int64,_ progress:@escaping(Int64)->Void) throws {
        if !FileManager.default.fileExists(atPath:part.path) {
            guard FileManager.default.createFile(atPath:part.path,contents:nil) else{throw Trouble.unsaved}
        }
        guard let handle=try? FileHandle(forWritingTo:part) else{throw Trouble.unsaved}
        defer {try? handle.close()}
        file=handle;first=from<size ? from:0;self.progress=progress
        let config=URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest=30;config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session=URLSession(configuration:config,delegate:self,delegateQueue:nil)
        var request=URLRequest(url:url)
        if first>0 {request.setValue("bytes=\(first)-",forHTTPHeaderField:"Range")}
        session.dataTask(with:request).resume();finished.wait();session.finishTasksAndInvalidate()
        if let trouble {throw trouble}
        guard done==size else{throw URLError(.networkConnectionLost)}
    }
    func urlSession(_:URLSession,dataTask:URLSessionDataTask,didReceive r:URLResponse,completionHandler go:@escaping(URLSession.ResponseDisposition)->Void){
        let status=(r as? HTTPURLResponse)?.statusCode ?? 0
        guard status==200 || status==206 else {trouble=URLError(.badServerResponse);if status==416 {try? file?.truncate(atOffset:0)};go(.cancel);return}
        done=status==206 ? first:0
        do {try file?.truncate(atOffset:UInt64(done));try file?.seek(toOffset:UInt64(done))} catch {trouble=Trouble.unsaved;go(.cancel);return}
        go(.allow)
    }
    func urlSession(_:URLSession,dataTask task:URLSessionDataTask,didReceive data:Data){
        do {try file?.write(contentsOf:data);done+=Int64(data.count);progress(done)} catch {trouble=Trouble.unsaved;task.cancel()}
    }
    func urlSession(_:URLSession,task:URLSessionTask,didCompleteWithError error:Error?){
        if trouble==nil {trouble=error}
        finished.signal()
    }
}

final class Supplies:ObservableObject {
    static let shared=Supplies()
    static let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick")
    @Published private(set) var helper=Fetch.idle
    @Published private(set) var claude=Fetch.idle
    @Published private(set) var speech=Fetch.idle
    @Published private(set) var better=Fetch.idle
    /// One after the other, so what is needed first gets the whole connection.
    private let line=DispatchQueue(label:"Flick.supplies",qos:.utility)

    private static func model(_ repo:String,_ version:String,_ name:String,_ sum:String,_ size:Int64)->Supply {
        Supply(url:URL(string:"https://huggingface.co/handy-computer/\(repo)/resolve/\(version)/\(name)")!,sum:sum,size:size,to:Parakeet.shelf.appendingPathComponent(name))
    }
    static let detector=model("silero-vad-v6.2-gguf","a9b2d61c20ae4ddf3644edb34969e8185a485448","silero-vad-v6.2-F32.gguf","0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6",1_241_056)
    static let small=model("parakeet-tdt_ctc-110m-gguf","1c3f0d5378fdd358905cc410a93ed9e64f52d170","parakeet-tdt_ctc-110m-Q8_0.gguf","7dd44c74a331d788a4e5f8b16913b3feb29ced22cf5613aad0e0f6cd30516296",135_373_280)
    static let large=model("parakeet-unified-en-0.6b-gguf","843b1b175ace04f5a89d379c79e2518c0d065b25","parakeet-unified-en-0.6b-Q8_0.gguf","4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795",731_357_568)
    /// What speech still needs here. Either model will do.
    static var missingSpeech:[Supply] {
        (Parakeet.detectorPath==nil ? [detector]:[])+(Parakeet.find(false)==nil && Parakeet.find(true)==nil ? [small]:[])
    }
    func getHelper(claude useClaude:Bool,replace:Bool=false){
        if replace {defaults.set(true,forKey:useClaude ? "ownClaude":"ownCodex")}
        if useClaude {run(\.claude,claude,replace || Claude.find()==nil ? [Claude.supply]:[])}
        else {run(\.helper,helper,replace || Codex.find()==nil ? [Codex.supply]:[])}
    }
    func getSpeech(){run(\.speech,speech,Self.missingSpeech)}
    func getBetter(){run(\.better,better,[Self.large])}
    /// For the start of a call, which waits here until speech can be understood.
    static func restoreSpeech() throws {
        let files=missingSpeech,all=files.reduce(0){$0+$1.size};var before:Int64=0
        defer {DispatchQueue.main.async {if shared.speech.busy {shared.speech=missingSpeech.isEmpty ? .done:.idle}}}
        for f in files {
            let base=before
            try Fetcher.get(f,tries:3){n in shared.tell(\.speech,Double(base+n)/Double(all),"")}
            before+=f.size
        }
    }
    private func tell(_ path:ReferenceWritableKeyPath<Supplies,Fetch>,_ part:Double,_ left:String){
        DispatchQueue.main.async {
            // A few times a second is plenty to look at.
            if case .getting(let old,_)=self[keyPath:path],part<1,part>=old,part-old<0.005 {return}
            self[keyPath:path] = .getting(min(1,part),left)
        }
    }
    private func run(_ path:ReferenceWritableKeyPath<Supplies,Fetch>,_ now:Fetch,_ files:[Supply]){
        guard !now.busy else{return}
        guard files.contains(where:{$0.executableSize != nil || !$0.ready}) else {self[keyPath:path] = .done;return}
        self[keyPath:path] = .getting(0,"You only do this once.")
        let queue=(path == \.helper || path == \.claude) ? DispatchQueue.global(qos:.utility):line
        queue.async {
            let all=files.reduce(0){$0+$1.size};var before:Int64=0,result=Fetch.done
            for f in files {
                let base=before,began=Date();var first:Int64 = -1
                do {
                    try Fetcher.get(f){n in
                        if first<0 {first=n}
                        self.tell(path,Double(base+n)/Double(all)*0.98,Self.left(n-first,all-base-first,Date().timeIntervalSince(began)))
                    }
                } catch {result = .failed(error.localizedDescription);break}
                before+=f.size
            }
            DispatchQueue.main.async {self[keyPath:path]=result}
        }
    }
    /// “About 2 minutes left”, from what has come so far.
    static func left(_ done:Int64,_ all:Int64,_ seconds:Double)->String {
        guard done>0,seconds>=3 else{return "You only do this once."}
        let s=Double(max(0,all-done))*seconds/Double(done)
        return s<20 ? "Nearly there.":s<75 ? "Less than a minute left.":"About \(max(2,Int((s/60).rounded()))) minutes left."
    }
}

/// OpenAI's Codex, which Flick thinks with: one that is on this Mac already, or the exact version Flick was tested with.
enum Codex {
    static let version="0.179.0"
    static let own=Supplies.folder.appendingPathComponent("codex/codex-app-server-"+version)
    static let supply=Supply(url:URL(string:"https://github.com/openai/codex/releases/download/rust-v\(version)/codex-app-server-aarch64-apple-darwin.tar.gz")!,
                             sum:"c7e92880aeee66abf06d4f53c00a4ef601601625d4801d3c54d11fbdedf1ed4a",size:90_658_812,to:own,inside:"codex-app-server-aarch64-apple-darwin",executableSize:228_809_904,unpackedSum:"bdee884d9c391655f9b85034bf39774fe6abcdeb1ad2dc4d47a08524dcd13ef0")
    /// The same places Flick looks when it starts the model.
    static func tool(_ name:String)->String? {
        [NSHomeDirectory()+"/.local/bin","/opt/homebrew/bin","/usr/local/bin"].map{$0+"/"+name}.first{FileManager.default.isExecutableFile(atPath:$0)}
    }
    /// Flick's own copy is only the server, so it has no command to choose.
    static func find()->(path:String,arguments:[String])? {
        if let path=ProcessInfo.processInfo.environment["FLICK_CODEX"] {return FileManager.default.isExecutableFile(atPath:path) ? (path,[]):nil}
        // The same one that requests go to.
        if let path=tool("codex"),!(supply.ready && defaults.bool(forKey:"ownCodex")) {return (path,["app-server"])}
        return supply.ready ? (own.path,[]):nil
    }
    /// Copies from earlier versions of Flick.
    static func tidy(){
        let folder=own.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath:own.path) else{return}
        for f in (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? [] where f.lastPathComponent.hasPrefix("codex-app-server-") && f.lastPathComponent != own.lastPathComponent && f.pathExtension != "part" {
            try? FileManager.default.removeItem(at:f)
        }
    }
    /// The provider turned a request down because nobody is signed in.
    static func signedOut(_ reason:String)->Bool {
        matches(reason,#"(?i)\b401\b|not (?:logged|signed) in|(?:log|sign) ?in again|(?:access|refresh) token|missing bearer|unauthori[sz]ed|/login\b|invalid api key|authentication[_ ]error|(?:login|token) (?:has )?(?:expired|revoked)"#)
    }
}

/// Anthropic's native Claude Code. A missing or incompatible installation stays untouched.
/// Size and SHA-256 from the release's manifest.json, just as for Codex above.
enum Claude {
    static let supply=Supply(url:URL(string:"https://storage.googleapis.com/claude-code-dist-86c565f3-f756-42ad-8dfa-d59b1c096819/claude-code-releases/2.1.358/darwin-arm64/claude")!,
        sum:"82c0947e258f28cc8531d6d37fb367f06f2731c9bc06368a54038250c34b8d89",size:339_743_312,
        to:Supplies.folder.appendingPathComponent("claude/2.1.358/claude"),executableSize:339_743_312)
    static func find()->String? {
        if let path=ProcessInfo.processInfo.environment["FLICK_CLAUDE_BIN"] {return FileManager.default.isExecutableFile(atPath:path) ? path:nil}
        if let path=Codex.tool("claude"),!(supply.ready && defaults.bool(forKey:"ownClaude")) {return path}
        return supply.ready ? supply.to.path:nil
    }
    /// Wait for a complete line. A pipe can break a long address anywhere.
    static func link(_ output:String)->URL? {
        let clean=output.replacingOccurrences(of:#"\x1b\[[0-9;]*[a-zA-Z]"#,with:"",options:.regularExpression)
        guard let r=clean.range(of:#"https://(?:claude\.ai|(?:platform\.)?claude\.com|console\.anthropic\.com)/[^\s\x1b]+(?=\s)"#,options:.regularExpression) else{return nil}
        return URL(string:String(clean[r]))
    }
}

/// Only the provider handles credentials. Each attempt owns its child, callback and timers.
final class Account:ObservableObject {
    enum State:Equatable {case unknown,signedOut(String),opening,waiting,signedIn,broken}
    @Published private(set) var state=State.unknown
    private(set) var page:URL?,deviceCode:String?
    var open:(URL)->Void={NSWorkspace.shared.open($0)}
    private var process:Process?,probe:Process?,input:FileHandle?,turn=0
    private var claude=false,wants=false,renew=false,loginID:String?
    private var checking=false,needsBrowser=false
    var startupLimit=20.0,loginLimit=300.0
    private var alarm=0
    private static let again="That didn’t finish. Press the button to try again."

    func reset(claude:Bool,renew:Bool=false){
        stop();self.claude=claude;self.renew=renew;state = .unknown
    }
    func restart(){reset(claude:claude,renew:renew)}
    private func end(_ outcome:State){
        stop();state=outcome
    }
    func stop(){
        turn+=1;wants=false;page=nil;loginID=nil;deviceCode=nil;checking=false;needsBrowser=false
        if state == .waiting || state == .opening {state = .unknown}
        try? input?.close()
        for p in [process,probe].compactMap({$0}) where p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline:.now()+1){if p.isRunning {kill(p.processIdentifier,SIGKILL)}}
        }
        process=nil;probe=nil;input=nil
    }
    private func program(_ path:String,_ args:[String])->Process {
        let p=Process()
        p.executableURL=URL(fileURLWithPath:path);p.arguments=args
        var env=["PATH":NSHomeDirectory()+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin","HOME":NSHomeDirectory(),"USER":NSUserName(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory()]
        for key in ["CODEX_HOME","CLAUDE_CONFIG_DIR"] {env[key]=ProcessInfo.processInfo.environment[key]}
        p.environment=env;p.currentDirectoryURL=FileManager.default.temporaryDirectory
        p.standardInput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        return p
    }
    /// A cold start and a login started on an existing connection both need a deadline.
    private func deadline(_ seconds:Double,_ expected:State){
        alarm+=1
        let id=turn,token=alarm
        DispatchQueue.main.asyncAfter(deadline:.now()+seconds){[weak self] in
            guard let self,self.turn==id,self.alarm==token,self.state==expected else{return}
            self.end(expected == .unknown ? .broken:.signedOut(expected == .waiting ? "That page expired. Sign in again.":Self.again))
        }
    }
    func check(){
        guard process==nil,probe==nil else{return}
        if claude {checkClaude();return}
        guard let codex=Codex.find() else{end(.broken);return}
        let p=program(codex.path,codex.arguments),i=Pipe(),o=Pipe()
        p.standardInput=i;p.standardOutput=o
        guard launch(p,i) else{return}
        let id=turn
        DispatchQueue.global(qos:.userInitiated).async {
            var buffer=Data()
            while true {
                let data=o.fileHandleForReading.availableData
                if data.isEmpty {break}
                buffer.append(data)
                while let n=buffer.firstIndex(of:10) {
                    let line=buffer.prefix(upTo:n);buffer.removeSubrange(...n)
                    guard let d=try? JSONSerialization.jsonObject(with:line) as? [String:Any] else{continue}
                    DispatchQueue.main.async {if self.turn==id {self.heard(d)}}
                }
            }
            DispatchQueue.main.async {
                guard self.turn==id else{return}
                if self.state == .signedIn {self.stop()}
                else {self.end(self.state == .unknown ? .broken:.signedOut(Self.again))}
            }
        }
        send(1,"initialize",["capabilities":["experimentalApi":true],"clientInfo":["name":"flick","title":"Flick","version":"1.0"]])
    }
    private func launch(_ p:Process,_ i:Pipe)->Bool {
        do {try p.run()} catch {end(.broken);return false}
        _=fcntl(i.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        process=p;input=i.fileHandleForWriting
        deadline(startupLimit,state)
        return true
    }
    func signIn(){
        if state == .waiting,let page {needsBrowser=false;open(page);return}
        guard state != .opening,state != .signedIn else{return}
        state = .opening
        if claude {loginClaude();return}
        if process==nil {wants=true;check();return}
        send(3,"account/login/start",["type":"chatgpt"])
        deadline(startupLimit,.opening)
    }
    private func wait(_ url:URL,alreadyOpened:Bool=false){
        page=url;state = .waiting
        if !alreadyOpened {open(url)}
        deadline(loginLimit,.waiting);poll()
    }
    /// A login from a different window may have no callback here. A negative poll
    /// leaves this page usable. Never let a cached, rejected account satisfy a renewal.
    private func poll(){
        let id=turn
        DispatchQueue.main.asyncAfter(deadline:.now()+3){[weak self] in
            guard let self,self.turn==id,self.state == .waiting else{return}
            if !self.renew {
                if self.claude {self.checkClaude()}
                else if !self.checking {self.checking=true;self.send(5,"account/read",["refreshToken":false])}
            }
            self.poll()
        }
    }
    private func send(_ id:Int?,_ method:String,_ params:[String:Any]){
        var d:[String:Any]=["method":method,"params":params];d["id"]=id
        guard let data=try? JSONSerialization.data(withJSONObject:d) else{return}
        do {try input?.write(contentsOf:data+Data([10]))} catch {end(.signedOut(Self.again))}
    }
    private func heard(_ d:[String:Any]){
        let result=d["result"] as? [String:Any]
        if d["method"] as? String=="account/login/completed" {
            guard state == .waiting,let loginID,let params=d["params"] as? [String:Any],params["loginId"] as? String==loginID else{return}
            guard params["success"] as? Bool==true else {end(.signedOut(Self.again));return}
            self.loginID=nil;page=nil;deviceCode=nil;state = .opening;deadline(startupLimit,.opening)
            send(6,"account/read",["refreshToken":false])
            return
        }
        guard d["method"]==nil,let id=d["id"] as? Int else{return}
        switch id {
        case 1:
            guard d["error"]==nil,result != nil else {end(.broken);return}
            send(nil,"initialized",[:]);send(2,"account/read",["refreshToken":false])
        case 2,5,6:
            if id==5 {checking=false;if state != .waiting {return}}
            let error=d["error"] as? [String:Any],reason=error?["message"] as? String ?? ""
            let kind=(result?["account"] as? [String:Any])?["type"] as? String
            let authenticated=d["error"]==nil && (kind?.isEmpty==false || result?["requiresOpenaiAuth"] as? Bool==false)
            if authenticated && (!renew || id==6) {
                renew=false;state = .signedIn;page=nil;deviceCode=nil
                send(4,"model/list",[:])
                let current=turn
                DispatchQueue.main.asyncAfter(deadline:.now()+10){[weak self] in if let self,self.turn==current {self.stop()}}
            } else if id==5 {return}
            else if id==6 {end(.signedOut(Self.again))}
            else if d["error"] != nil && !Codex.signedOut(reason) {
                end(matches(reason,"(?i)offline|network|connection|timed? out") ? .signedOut(Trouble.offline.say):.broken)
            } else if renew || Codex.signedOut(reason) || result?["account"] is NSNull {
                state = .signedOut(renew ? "Sign in again to continue.":"")
                if wants {wants=false;signIn()}
            } else {end(.broken)}
        case 3,7:
            guard state == .opening else{return}
            let error=d["error"] as? [String:Any],reason=error?["message"] as? String ?? ""
            if id==3,matches(reason,"(?i)already in use|address in use|failed to bind|EADDRINUSE") {
                // Codex's device flow doesn't need a callback port on this Mac.
                send(7,"account/login/start",["type":"chatgptDeviceCode"])
                deadline(startupLimit,.opening);return
            }
            guard d["error"]==nil,let key=result?["loginId"] as? String,!key.isEmpty,
                  let text=result?[id==7 ? "verificationUrl":"authUrl"] as? String,
                  let url=URL(string:text),url.scheme=="https",url.host != nil else {
                end(error?["code"] as? Int == -32601 ? .broken:.signedOut("Sign-in didn’t open. Check your connection and try again."));return
            }
            if id==7 {
                guard let code=result?["userCode"] as? String,!code.isEmpty,code.count<=32 else {end(.signedOut(Self.again));return}
                deviceCode=code
            }
            loginID=key;wait(url)
        case 4:stop()
        default:break
        }
    }

    /// Claude exits with 1 and a valid loggedIn:false on a signed-out machine.
    private func checkClaude(afterLogin:Bool=false){
        guard probe==nil else{return}
        guard let path=Claude.find() else {end(.broken);return}
        let p=program(path,["auth","status","--json"]),o=Pipe(),id=turn
        p.standardOutput=o
        do {try p.run()} catch {end(.broken);return}
        probe=p
        DispatchQueue.main.asyncAfter(deadline:.now()+startupLimit){[weak self] in
            guard let self,self.probe===p else{return}
            self.end(.broken)
        }
        DispatchQueue.global(qos:.userInitiated).async {
            let bytes=o.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            let reply=try? JSONSerialization.jsonObject(with:bytes) as? [String:Any]
            DispatchQueue.main.async {
                guard self.turn==id,self.probe===p else{return}
                self.probe=nil
                if reply?["loggedIn"] as? Bool==true,p.terminationStatus==0,(!self.renew || afterLogin) {
                    self.renew=false;self.end(.signedIn)
                } else if self.state == .waiting {return}
                else if afterLogin {self.end(.signedOut(Self.again))}
                else if reply?["loggedIn"] is Bool {self.state = .signedOut(self.renew ? "Sign in again to continue.":"")}
                else {self.end(.broken)}
            }
        }
    }
    private func loginClaude(){
        guard let path=Claude.find() else{end(.broken);return}
        let p=program(path,["auth","login"]),i=Pipe(),o=Pipe()
        p.standardInput=i;p.standardOutput=o;p.standardError=o
        guard launch(p,i) else{return}
        let id=turn
        DispatchQueue.global(qos:.userInitiated).async {
            var output=Data(),found=false
            while true {
                let data=o.fileHandleForReading.availableData
                if data.isEmpty {break}
                guard output.count<65536 else{continue}
                output.append(data)
                let text=String(decoding:output,as:UTF8.self)
                let opened=matches(text,"(?i)opening (?:your )?browser|browser (?:did|does)(?:n.t| not) open")
                if !found,let url=Claude.link(text) {
                    found=true
                    DispatchQueue.main.async {
                        guard self.turn==id else{return}
                        self.wait(url,alreadyOpened:true)
                        // Claude can announce the browser after it prints the link.
                        self.needsBrowser = !opened
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.6){
                            guard self.turn==id,self.needsBrowser,self.state == .waiting else{return}
                            self.needsBrowser=false;self.open(url)
                        }
                    }
                } else if found,opened {
                    DispatchQueue.main.async {if self.turn==id {self.needsBrowser=false}}
                }
            }
            p.waitUntilExit()
            DispatchQueue.main.async {
                guard self.turn==id else{return}
                self.stop()
                if p.terminationStatus==0 {self.state = .opening;self.checkClaude(afterLogin:true)}
                else {self.state = .signedOut("Sign-in didn’t finish. Check your connection and try again.")}
            }
        }
    }
    func submit(_ code:String){
        let text=code.trimmingCharacters(in:.whitespacesAndNewlines)
        guard claude,state == .waiting,!text.isEmpty,text.utf8.count<=4096,!text.contains(where:{$0.isNewline}) else{return}
        do {try input?.write(contentsOf:Data((text+"\n").utf8))} catch {end(.signedOut(Self.again))}
    }
}

/// The ready-made Flick on GitHub, and whether it is newer than this one.
enum Release {
    static let current=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    /// Inside another app, that app brings the updates.
    static func nested(_ path:String)->Bool {URL(fileURLWithPath:path).deletingLastPathComponent().pathComponents.contains{$0.hasSuffix(".app")}}
    static var list:URL {URL(string:ProcessInfo.processInfo.environment["FLICK_LATEST"] ?? "https://raw.githubusercontent.com/SrihariPHS/Flick/main/latest.txt")!}
    static func version(in text:String)->String? {
        let rows:[[Substring]]=text.split(separator:"\n").map{$0.split(separator:" ")}
        return rows.first{$0.first=="mac-arm64" && $0.count>=4}.map{String($0[1])}
    }
    static func newer(_ a:String,than b:String)->Bool {a.compare(b,options:.numeric) == .orderedDescending}
    static func available() async->String? {
        guard !nested(Bundle.main.bundlePath),!current.isEmpty else{return nil}
        var request=URLRequest(url:list);request.cachePolicy = .reloadIgnoringLocalCacheData;request.timeoutInterval=15
        guard let (data,reply)=try? await URLSession.shared.data(for:request),(reply as? HTTPURLResponse)?.statusCode==200,
              let found=version(in:String(decoding:data,as:UTF8.self)),newer(found,than:current) else{return nil}
        return found
    }
    /// The installer Flick came with puts the new copy in place, then opens it. This one quits when asked to.
    static func install() throws {
        guard let script=Bundle.main.url(forResource:"install",withExtension:"sh") else{throw Trouble.unsaved}
        let copy=FileManager.default.temporaryDirectory.appendingPathComponent("flick-update-\(UUID().uuidString).sh")
        try FileManager.default.copyItem(at:script,to:copy)
        let p=Process();p.executableURL=URL(fileURLWithPath:"/bin/bash");p.arguments=[copy.path]
        var env=ProcessInfo.processInfo.environment;env["FLICK_DEST"]=Bundle.main.bundlePath;p.environment=env
        p.standardInput=FileHandle.nullDevice;p.standardOutput=FileHandle.nullDevice;p.standardError=FileHandle.nullDevice
        try p.run()
    }
}

#if SETUP_TEST
extension Supplies {func pretend(_ helper:Fetch,_ speech:Fetch){self.helper=helper;self.speech=speech}}
extension Account {func pretend(_ state:State){self.state=state}}
#endif
