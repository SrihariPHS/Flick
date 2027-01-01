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
    /// Free space to have before starting.
    var room:Int64 {inside==nil ? size+100_000_000:size*5}
    var ready:Bool {FileManager.default.fileExists(atPath:to.path)}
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
        if s.ready {return}
        let folder=s.to.deletingLastPathComponent(),part=folder.appendingPathComponent(s.to.lastPathComponent+".part")
        try? FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        // Two Flicks never write the same file. The second waits, then finds it there.
        let lock=open(folder.appendingPathComponent(".lock").path,O_CREAT|O_RDWR|O_CLOEXEC,0o600)
        guard lock>=0 else{throw Trouble.unsaved}
        defer {flock(lock,LOCK_UN);close(lock)}
        flock(lock,LOCK_EX)
        if s.ready {return}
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
        guard let inside=s.inside else {try files.moveItem(at:part,to:s.to);return}
        let work=s.to.deletingLastPathComponent().appendingPathComponent(".unpacking")
        try? files.removeItem(at:work);try files.createDirectory(at:work,withIntermediateDirectories:true)
        defer {try? files.removeItem(at:work)}
        let tar=Process();tar.executableURL=URL(fileURLWithPath:"/usr/bin/tar")
        tar.arguments=["-xzf",part.path,"-C",work.path,inside];tar.standardError=FileHandle.nullDevice
        try tar.run();tar.waitUntilExit()
        guard tar.terminationStatus==0 else{throw Trouble.unsaved}
        let program=work.appendingPathComponent(inside)
        try files.setAttributes([.posixPermissions:0o755],ofItemAtPath:program.path)
        try files.moveItem(at:program,to:s.to)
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
    func getHelper(){run(\.helper,helper,Codex.find()==nil ? [Codex.supply]:[])}
    /// Flick's own copy, whatever else is on this Mac.
    func replaceHelper(){defaults.set(true,forKey:"ownCodex");run(\.helper,helper,[Codex.supply])}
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
        guard files.contains(where:{!$0.ready}) else {self[keyPath:path] = .done;return}
        self[keyPath:path] = .getting(0,"You only do this once.")
        line.async {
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
                             sum:"c7e92880aeee66abf06d4f53c00a4ef601601625d4801d3c54d11fbdedf1ed4a",size:90_658_812,to:own,inside:"codex-app-server-aarch64-apple-darwin")
    /// The same places Flick looks when it starts the model.
    static func tool(_ name:String)->String? {
        [NSHomeDirectory()+"/.local/bin","/opt/homebrew/bin","/usr/local/bin"].map{$0+"/"+name}.first{FileManager.default.isExecutableFile(atPath:$0)}
    }
    /// Flick's own copy is only the server, so it has no command to choose.
    static func find()->(path:String,arguments:[String])? {
        if let path=ProcessInfo.processInfo.environment["FLICK_CODEX"] {return (path,[])}
        // The same one that requests go to.
        if let path=tool("codex"),!(FileManager.default.isExecutableFile(atPath:own.path) && defaults.bool(forKey:"ownCodex")) {return (path,["app-server"])}
        return FileManager.default.isExecutableFile(atPath:own.path) ? (own.path,[]):nil
    }
    /// Copies from earlier versions of Flick.
    static func tidy(){
        let folder=own.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath:own.path) else{return}
        for f in (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? [] where f.lastPathComponent.hasPrefix("codex-app-server-") && f.lastPathComponent != own.lastPathComponent {
            try? FileManager.default.removeItem(at:f)
        }
    }
    /// The provider turned a request down because nobody is signed in.
    static func signedOut(_ reason:String)->Bool {
        matches(reason,#"(?i)\b401\b|not (?:logged|signed) in|(?:log|sign) ?in again|(?:access|refresh) token|missing bearer"#)
    }
}

/// Signing in happens in the browser, between the person and OpenAI. Flick asks Codex for the page, opens it and is told
/// when it is done. It never sees or keeps the password or the key.
final class Account:ObservableObject {
    enum State:Equatable {case unknown,signedOut(String),opening,waiting,signedIn,broken}
    @Published private(set) var state=State.unknown
    private(set) var page:URL?
    var open:(URL)->Void={NSWorkspace.shared.open($0)}
    private var process:Process?,input:FileHandle?,turn=0
    private var wants=false

    /// Asks whether anybody is signed in. Leaves Codex running only while a sign-in may follow.
    func check(){
        guard process==nil else {send(2,"account/read",["refreshToken":false]);return}
        guard let codex=Codex.find() else{return}
        turn+=1
        let id=turn,p=Process(),i=Pipe(),o=Pipe()
        p.executableURL=URL(fileURLWithPath:codex.path);p.arguments=codex.arguments
        var env=["PATH":NSHomeDirectory()+"/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin","HOME":NSHomeDirectory(),"USER":NSUserName(),"LANG":"en_US.UTF-8","TMPDIR":NSTemporaryDirectory()]
        env["CODEX_HOME"]=ProcessInfo.processInfo.environment["CODEX_HOME"]
        p.environment=env;p.currentDirectoryURL=FileManager.default.temporaryDirectory
        p.standardInput=i;p.standardOutput=o;p.standardError=FileHandle.nullDevice
        do {try p.run()} catch {state = .broken;return}
        _=fcntl(i.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)
        process=p;input=i.fileHandleForWriting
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
            DispatchQueue.main.async {if self.turn==id {self.ended()}}
        }
        // One that hasn't answered by now isn't going to.
        DispatchQueue.main.asyncAfter(deadline:.now()+20){[weak self] in if let self,self.turn==id,self.state == .unknown {self.stop();self.state = .broken}}
        send(1,"initialize",["capabilities":["experimentalApi":true],"clientInfo":["name":"flick","title":"Flick","version":"1.0"]])
    }
    func signIn(){
        if state == .waiting,let page {open(page);return}
        guard state != .opening,state != .signedIn else{return}
        state = .opening
        if process==nil {wants=true;check();return}
        send(3,"account/login/start",["type":"chatgpt"])
        let id=turn
        DispatchQueue.main.asyncAfter(deadline:.now()+20){[weak self] in if let self,self.turn==id,self.state == .opening {self.state = .signedOut(Self.again)}}
    }
    func stop(){
        turn+=1;wants=false;page=nil
        if state == .waiting || state == .opening {state = .unknown}
        if let p=process,p.isRunning {p.terminate()}
        process=nil;input=nil
    }
    private static let again="That didn’t finish. Press the button to try again."
    private func send(_ id:Int?,_ method:String,_ params:[String:Any]){
        var d:[String:Any]=["method":method,"params":params];d["id"]=id
        guard let data=try? JSONSerialization.data(withJSONObject:d) else{return}
        try? input?.write(contentsOf:data+Data([10]))
    }
    private func ended(){
        process=nil;input=nil
        switch state {
        case .signedIn:break
        case .waiting,.opening:state = .signedOut(Self.again)
        default:state = .broken
        }
    }
    private func heard(_ d:[String:Any]){
        let result=d["result"] as? [String:Any]
        if d["method"] as? String=="account/login/completed" {
            page=nil
            if (d["params"] as? [String:Any])?["success"] as? Bool==true {send(2,"account/read",["refreshToken":false])} else {state = .signedOut(Self.again)}
            return
        }
        guard d["method"]==nil,let id=d["id"] as? Int else{return}
        switch id {
        case 1:
            guard d["error"]==nil else {stop();state = .broken;return}
            send(nil,"initialized",[:]);send(2,"account/read",["refreshToken":false])
        case 2:
            if d["error"]==nil,!(result?["account"] is [String:Any]),result?["requiresOpenaiAuth"] as? Bool != false {
                if state != .waiting && state != .opening {state = .signedOut("")}
                if wants {wants=false;state = .signedOut("");signIn()}
            } else {
                // The list of models this sign-in has is saved by asking for it, and Flick picks its own from there.
                state = .signedIn;send(4,"model/list",[:])
                let id=turn
                DispatchQueue.main.asyncAfter(deadline:.now()+10){[weak self] in if let self,self.turn==id {self.stop()}}
            }
        case 3:
            guard state == .opening else{return}
            if let text=result?["authUrl"] as? String,let url=URL(string:text),url.scheme=="https" {page=url;state = .waiting;open(url)}
            else {state = .signedOut(Self.again)}
        case 4:stop()
        default:break
        }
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
