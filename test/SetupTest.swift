import AppKit
import SwiftUI

/// Setting up a new Mac, without one: downloads from a server here, a Codex that is a script, and no permission asked for.
///   SetupTest SERVER CODEX            the checks
///   SetupTest --shots DIR [dark]      pictures of every step and every state of the bar
@main struct SetupTest {
    nonisolated(unsafe) static var failures=[String]()
    @MainActor static func check(_ ok:Bool,_ name:String,_ detail:String=""){print(ok ? "  ok  ":"FAIL  ",name,detail);if !ok {failures.append(name)}}
    @MainActor static func pump(_ s:Double,until done:()->Bool={false}){
        let end=Date()+s
        while Date()<end,!done() {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.02),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}
    }
    @MainActor static func main() throws {
        _=NSApplication.shared;app.setActivationPolicy(.accessory);NSApp.finishLaunching()
        let args=CommandLine.arguments
        if args.count>2,args[1]=="--shots" {try shots(args[2],dark:args.contains("dark"));return}
        path();places();versions();signIn(args[2]);try downloads(args[1])
        print(failures.isEmpty ? "All passed":"\(failures.count) failed");exit(failures.isEmpty ? 0:1)
    }
    @MainActor static func path(){
        print("What comes next")
        check(Stop.next(after:.hello,met:[],skipped:[])==Stop.control,"a new Mac starts with control")
        check(Stop.next(after:.hello,met:[.control,.microphone],skipped:[])==Stop.account,"what is already allowed is passed over")
        check(Stop.next(after:.hello,met:[.control],skipped:[.microphone])==Stop.account,"what was skipped isn’t asked again")
        check(Stop.next(after:.control,met:[.control,.microphone,.account],skipped:[])==Stop.ready,"nothing left goes to the end")
        check(Stop.back(from:.account,met:[.control])==Stop.microphone && Stop.back(from:.account,met:[.control,.microphone])==Stop.hello,"back goes to the last thing not done")
        let key="allowComputerUseApps"
        Setup.trust(false);check(defaults.object(forKey:key)==nil,"without control, nothing about apps is decided")
        Setup.trust(true);check(defaults.bool(forKey:key),"allowing control lets Flick use apps without a question for each")
        Setup.trust(false);check(defaults.bool(forKey:key),"a saved yes survives a missing permission")
        let was=(defaults.object(forKey:"welcomed"),defaults.object(forKey:"decidedAtSetup"))
        for (welcomed,decided,saved,now) in [(true,false,nil,true),(true,false,false,false),(true,true,nil,nil),(false,false,nil,nil)] as [(Bool,Bool,Bool?,Bool?)] {
            defaults.set(welcomed,forKey:"welcomed");defaults.set(decided,forKey:"decidedAtSetup");defaults.set(saved,forKey:key)
            Setup.carryOver();check(defaults.object(forKey:key) as? Bool == now,"an update keeps what was chosen or was so before (\(welcomed),\(decided),\(String(describing:saved)))")
        }
        defaults.set(was.0,forKey:"welcomed");defaults.set(was.1,forKey:"decidedAtSetup")
        defaults.set(false,forKey:key);Setup.trust(true);check(defaults.object(forKey:key) as? Bool == false,"someone who turned that off keeps it off")
        defaults.removeObject(forKey:key)
    }
    @MainActor static func places(){
        print("Where the bar rests")
        let desk=CGRect(x:0,y:0,width:1440,height:900),open=CGRect(x:300,y:200,width:720,height:560)
        for (name,hole) in [("in the middle",open),("against an edge",CGRect(x:900,y:400,width:720,height:560)),("on another screen",CGRect(x:3000,y:0,width:720,height:560))] {
            let out=OutOfBounds.around(hole,desk),inside=hole.intersection(desk)
            let area=out.reduce(0){$0+$1.width*$1.height}+(inside.isNull ? 0:inside.width*inside.height)
            check(area==desk.width*desk.height && !out.contains{$0.intersects(hole)},"only the list takes the icon, with System Settings \(name)")
        }
        check(SettingsWindow.asks(CGRect(x:530,y:300,width:260,height:370),over:open),"knows a password question")
        check(!SettingsWindow.asks(CGRect(x:1090,y:840,width:340,height:60),over:open) && !SettingsWindow.asks(CGRect(x:320,y:220,width:700,height:520),over:open),"and not a notification or another window")
        let size=PermissionBar.size
        let cases:[(String,CGRect,CGRect,BarPlace)]=[
            ("a large display",CGRect(x:0,y:0,width:2560,height:1410),CGRect(x:900,y:500,width:715,height:620),.below),
            ("a window near the foot of a wide display",CGRect(x:0,y:0,width:1920,height:1050),CGRect(x:300,y:60,width:715,height:900),.right),
            ("a window at the right edge",CGRect(x:0,y:0,width:1920,height:1050),CGRect(x:1200,y:40,width:715,height:900),.left),
            ("a small MacBook",CGRect(x:0,y:70,width:1280,height:707),CGRect(x:282,y:90,width:715,height:640),.inside),
            ("a display to the left",CGRect(x:-1920,y:200,width:1920,height:1050),CGRect(x:-1500,y:500,width:715,height:600),.below),
            ("a window half off the screen",CGRect(x:0,y:0,width:1440,height:875),CGRect(x:-400,y:300,width:715,height:560),.below)]
        for (name,screen,window,want) in cases {
            let (place,p)=BarPlace.rest(window,screen,size),bar=CGRect(origin:p,size:size)
            check(place==want && screen.contains(bar),name,"\(place) \(bar)")
            if place != .inside {check(!bar.intersects(window),"  and it covers nothing")}
        }
    }
    @MainActor static func versions(){
        print("Versions")
        let list="# comment\nwindows-x64 0.9.0 v1 aa\nmac-arm64 1.10.0 v2 bb\n"
        check(Release.version(in:list)=="1.10.0" && Release.version(in:"mac-arm64 1.0")==nil && Release.version(in:"")==nil,"reads the newest version")
        check(Release.newer("1.10.0",than:"1.9.2") && !Release.newer("1.0.0",than:"1.0.0") && !Release.newer("0.9",than:"1.0"),"1.10 is newer than 1.9")
        check(Release.nested("/Applications/Nook.app/Contents/Helpers/Flick.app") && !Release.nested("/Applications/Flick.app"),"knows when it is inside another app")
        check(Codex.signedOut("unexpected status 401 Unauthorized: Missing bearer") && Codex.signedOut("Your access token could not be refreshed. Please log out and sign in again.") && !Codex.signedOut("You hit your usage limit") && !Codex.signedOut("The document has 1401 words"),"tells signed out from anything else")
        check(Supplies.left(0,100,9)=="You only do this once." && Supplies.left(10,100,30)=="About 5 minutes left." && Supplies.left(90,100,30)=="Nearly there.","says how long is left")
    }
    @MainActor static func signIn(_ codex:String){
        print("Signing in")
        setenv("FLICK_CODEX",codex,1)
        func run(_ how:String,_ body:(Account)->Void){
            setenv("FAKE_CODEX",how,1);try? how.write(toFile:codex+".how",atomically:true,encoding:.utf8)
            let a=Account();var pages=[URL]();a.open={pages.append($0)}
            a.check();pump(8){a.state != .unknown};body(a)
            if how=="yes" {check(pages.map(\.absoluteString)==["https://sign-in.example/"],"the page opened once",pages.description)}
            a.stop()
        }
        run("yes"){a in
            check(a.state == .signedOut(""),"nobody is signed in on a new Mac","\(a.state)")
            a.signIn();pump(5){a.state == .waiting};check(a.state == .waiting,"one press opens the page and waits")
            pump(5){a.state == .signedIn};check(a.state == .signedIn,"it notices when the sign-in is done")
        }
        run("no"){a in
            a.signIn();pump(5){a.state == .waiting};pump(5){a.state != .waiting}
            check(a.state == .signedOut("That didn’t finish. Press the button to try again."),"a sign-in that is turned down can be tried again","\(a.state)")
        }
        run("already"){a in check(a.state == .signedIn,"somebody already signed in isn’t asked");pump(3){false};check(a.state == .signedIn,"  and stays signed in after Codex has gone")}
        run("broken"){a in check(a.state == .broken,"a Codex that won’t start is noticed","\(a.state)")}
        for how in ["error","malformed","revoked","empty"] {
            run(how){a in check(a.state != .signedIn,"an account reply needs proof (\(how))","\(a.state)")}
        }
        for how in ["port","died","unconfirmed"] {
            run(how){a in
                a.signIn();pump(2){if case .signedOut=a.state {return true};return false}
                if case .signedOut=a.state {check(a.page==nil,"a failed page is cleared (\(how))")}
                else {check(false,"can retry after \(how)","\(a.state)")}
            }
        }
        run("device"){a in
            a.signIn();pump(2){a.state == .waiting}
            check(a.page?.path=="/device" && a.deviceCode=="TEST-ONLY","a busy callback port falls back to browser sign-in with a code")
            pump(3){a.state == .signedIn};check(a.state == .signedIn && a.deviceCode==nil,"device sign-in checks the account and clears the code")
        }
        run("already"){a in
            a.reset(claude:false,renew:true);a.check();pump(2){a.state != .unknown}
            check(a.state != .signedIn,"a rejected Codex account cannot skip sign-in")
        }
        run("stale"){a in
            a.signIn();a.signIn();pump(3){a.state == .signedIn}
            check(a.state == .signedIn,"a stale callback cannot cancel this attempt")
        }
        run("race"){a in
            a.signIn();pump(6){a.state == .signedIn}
            check(a.state == .signedIn,"a callback can arrive while checking for sign-in elsewhere")
        }
        run("elsewhere"){a in
            a.signIn();pump(3){a.state == .waiting}
            FileManager.default.createFile(atPath:codex+".signed",contents:nil)
            pump(6){a.state == .signedIn};check(a.state == .signedIn,"a sign-in elsewhere is noticed")
        }
        try? "silent".write(toFile:codex+".how",atomically:true,encoding:.utf8)
        let cold=Account();cold.startupLimit=0.5;cold.signIn()
        pump(2){cold.state != .opening}
        check(cold.state != .opening,"a cold helper that never answers can be retried")
        cold.stop()
        run("never"){a in
            a.loginLimit=0.4;a.signIn();pump(2){a.state == .waiting}
            a.signIn();pump(2){a.state != .waiting}
            check(a.page==nil && a.state != .waiting,"closing a browser cannot hold setup open forever")
            try? "yes".write(toFile:codex+".how",atomically:true,encoding:.utf8)
            a.signIn();pump(4){a.state == .signedIn || a.page != nil}
            a.stop()
            check(a.page==nil,"a cancelled attempt forgets its page")
            a.reset(claude:false);a.loginLimit=3;a.signIn();pump(4){a.state == .signedIn}
            check(a.state == .signedIn,"a second try starts a clean session")
        }
        run("stall"){a in
            a.startupLimit=0.4;a.signIn();pump(2){a.state != .opening}
            check(a.state != .opening,"a login request with no reply times out")
        }
        let setup=Setup.shared
        setup.claude=true
        setup.pretend(.init(stop:.account,helper:.done,account:.signedOut("")))
        check(!setup.met.contains(.account),"having Codex is no proof of a Claude account")
        let claude=ProcessInfo.processInfo.environment["FLICK_CLAUDE_BIN"]!
        try? "never".write(toFile:claude+".how",atomically:true,encoding:.utf8)
        try? "already".write(toFile:codex+".how",atomically:true,encoding:.utf8)
        setup.account.open={_ in}
        setup.atSignIn();pump(3){setup.account.state != .unknown}
        check(setup.account.state == .signedOut(""),"the guide checks Claude even with a signed-in Codex")
        setup.close()
        setup.claude=false
        setup.pretend(.init(stop:.account,helper:.done,account:.signedOut("")))
        try? "no".write(toFile:codex+".how",atomically:true,encoding:.utf8)
        setup.atSignIn();pump(3){setup.account.state != .unknown}
        setup.go(.ready);setup.fix(.account);setup.signIn();pump(2){setup.account.state == .waiting}
        check(setup.account.state == .waiting,"a skipped account can be opened and signed in again")
        setup.close()
        let c=Account();var opened=0;c.open={_ in opened+=1}
        func mode(_ how:String){
            try? how.write(toFile:claude+".how",atomically:true,encoding:.utf8)
            c.reset(claude:true);c.check();pump(3){c.state != .unknown}
        }
        mode("old");check(c.state == .broken,"an old Claude cannot pretend to be ready")
        for how in ["offline","unconfirmed"] {
            mode(how);c.signIn();pump(3){if case .signedOut=c.state {return true};return false}
            if case .signedOut=c.state {check(c.page==nil,"Claude can retry after \(how)")}
            else {check(false,"Claude needs proof after \(how)")}
        }
        mode("link-first");c.signIn();pump(1.4){false}
        check(c.page?.host=="claude.com" && opened==0,"a later browser announcement does not open two pages")
        opened=0;mode("did-not-open");c.signIn();pump(1.2){false}
        check(c.page != nil && opened==0,"a browser fallback address does not open a duplicate tab")
        opened=0;mode("link-only");c.signIn();pump(2){opened>0}
        check(c.page?.host=="platform.claude.com" && opened==1,"Flick opens a link Claude leaves to it")
        opened=0
        mode("code");c.signIn();pump(3){c.state == .waiting}
        check(c.page?.host=="claude.ai" && opened==0,"Claude opens its own page only once")
        c.signIn();check(opened==1,"Claude’s page can be opened again")
        c.submit("wrong");pump(3){c.state != .waiting}
        check(c.page==nil && c.state != .signedIn,"a wrong code does not count")
        c.signIn();pump(3){c.state == .waiting};c.submit(" example\n")
        pump(4){c.state == .signedIn}
        check(c.state == .signedIn,"Claude receives a code privately and confirms the account")
        mode("never");check(c.state == .signedIn,"Claude can already be signed in")
        c.reset(claude:true,renew:true);c.check();pump(3){c.state != .unknown}
        check(c.state != .signedIn,"a rejected account cannot skip sign-in")
        c.stop()
        try? FileManager.default.removeItem(atPath:claude+".signed")
        mode("never");c.signIn();pump(3){c.state == .waiting}
        FileManager.default.createFile(atPath:claude+".signed",contents:nil)
        pump(6){c.state == .signedIn};check(c.state == .signedIn,"Claude signed in elsewhere while waiting")
        c.stop()
        check(Codex.signedOut("Invalid API key · Please run /login"),"Claude can ask for a fresh sign-in")
        // The guide itself, with a window: it goes on by itself, and is never seen to stand still.
        setenv("FAKE_CODEX","yes",1);try? "yes".write(toFile:codex+".how",atomically:true,encoding:.utf8)
        let s=Setup.shared,w=NSWindow(contentRect:NSRect(origin:NSPoint(x:-9000,y:-9000),size:Welcome.size),styleMask:[.borderless],backing:.buffered,defer:false)
        w.isReleasedWhenClosed=false;w.contentView=NSHostingView(rootView:Welcome(a:Agent()));w.orderBack(nil)
        var back=0;s.comeBack={back+=1};s.account.open={_ in}
        s.atSignIn();pump(20){s.account.state == .signedOut("")}
        s.signIn();pump(8){s.account.state == .signedIn};check(s.account.state == .signedIn,"signed in from the guide","\(s.account.state)")
        pump(6){s.stop == .ready};check(s.stop == .ready && back==1,"  and it goes on to the end by itself","\(s.stop), came back \(back), passed \(s.passed)")
        pump(2){s.shown};check(s.shown,"  and the window shows it")
        // Every step, a few times over: the window once stayed on the step before.
        var stuck=0
        for _ in 0..<4 {for to in Stop.allCases {
            s.pretend(.init(stop:.account,helper:.done,account:.signedIn,speech:.done,passed:true));pump(0.12){false}
            s.go(to);pump(0.5){s.shown};if !s.shown {stuck+=1}
        }}
        check(stuck==0,"  as it does every step","\(stuck) stuck")
        s.close();w.contentView=nil;w.orderOut(nil)
        unsetenv("FLICK_CODEX")
    }
    @MainActor static func downloads(_ base:String) throws {
        print("Downloads")
        let work=FileManager.default.temporaryDirectory.appendingPathComponent("flick-setup-\(getpid())")
        try FileManager.default.createDirectory(at:work,withIntermediateDirectories:true);defer {try? FileManager.default.removeItem(at:work)}
        let real=try Data(contentsOf:URL(string:base+"/file.bin")!),sum=try String(contentsOf:URL(string:base+"/file.sum")!,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines)
        func supply(_ how:String,_ name:String)->Supply {Supply(url:URL(string:base+"/"+how+"file.bin")!,sum:sum,size:Int64(real.count),to:work.appendingPathComponent(name))}
        func said(_ s:Supply,tries:Int=2)->String {do {try Fetcher.get(s,tries:tries,pause:0.05);return "ok"} catch {return error.localizedDescription}}
        check(said(supply("","a"))=="ok" && (try? Data(contentsOf:work.appendingPathComponent("a")))==real,"a file comes through whole")
        check(said(supply("drop/","b"))=="ok" && (try? Data(contentsOf:work.appendingPathComponent("b")))==real,"one that breaks off is carried on, not started again")
        let log=try String(contentsOf:URL(string:base+"/log.txt")!,encoding:.utf8)
        check(log.split(separator:"\n").filter{$0.hasPrefix("/drop/")}.last?.hasSuffix(" 0")==false,"  from about where it stopped",log.split(separator:"\n").filter{$0.hasPrefix("/drop/")}.joined(separator:", "))
        check(said(supply("bad/","c"))==Trouble.damaged.say && !FileManager.default.fileExists(atPath:work.appendingPathComponent("c").path),"a damaged one is never used")
        var none=supply("","d");none=Supply(url:URL(string:"http://127.0.0.1:9/x")!,sum:none.sum,size:none.size,to:none.to)
        check(said(none)==Trouble.offline.say,"no connection says so")
        var huge=supply("","e");huge=Supply(url:huge.url,sum:huge.sum,size:Int64.max/8,to:huge.to)
        check(said(huge).contains("free space"),"a full disk says so")
        try Data(real.prefix(1000)).write(to:work.appendingPathComponent("f.part"))
        check(said(supply("","f"))=="ok","a download from before Flick was closed is finished")
        let twice=supply("slow/","g"),group=DispatchGroup();var parts=0
        for _ in 0..<2 {DispatchQueue.global().async(group:group){try? Fetcher.get(twice){_ in DispatchQueue.main.async {parts+=1}}}}
        pump(8){twice.ready};group.wait()
        let asked=try String(contentsOf:URL(string:base+"/log.txt")!,encoding:.utf8).components(separatedBy:"/slow/file.bin 0\n").count-1
        check(twice.ready && asked==1,"two at once fetch it once","\(asked)");check(parts>3,"  and say how far it is")
        let packed=Supply(url:URL(string:base+"/tool.tar.gz")!,sum:try String(contentsOf:URL(string:base+"/tool.sum")!,encoding:.utf8).trimmingCharacters(in:.whitespacesAndNewlines),
                          size:Int64(try Data(contentsOf:URL(string:base+"/tool.tar.gz")!).count),to:work.appendingPathComponent("tool"),inside:"tool")
        check(said(packed)=="ok" && FileManager.default.isExecutableFile(atPath:packed.to.path),"a packed program is taken out and can be run")
        try Data().write(to:packed.to)
        check(said(packed)=="ok" && (try? Data(contentsOf:packed.to).count) ?? 0 > 0,"a broken helper is repaired")
        var native=supply("","native");native.executableSize=native.size
        try Data(repeating:1,count:real.count).write(to:native.to)
        try FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:native.to.path)
        try Fetcher.get(native)
        check((try? Data(contentsOf:native.to))==real,"a damaged program at full size can be repaired")
        check((try? FileManager.default.contentsOfDirectory(atPath:work.path).filter{$0.hasSuffix(".part") && !$0.hasPrefix("d") && !$0.hasPrefix("c")})==[],"nothing half done is left")
    }

    // MARK: pictures
    @MainActor static func shots(_ out:String,dark:Bool) throws {
        try FileManager.default.createDirectory(atPath:out,withIntermediateDirectories:true)
        app.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
        let name=dark ? "dark":"light"
        func save<V:View>(_ view:V,_ size:CGSize,_ file:String,after:Double=0.6){
            let w=NSWindow(contentRect:NSRect(origin:NSPoint(x:-9000,y:-9000),size:size),styleMask:[.borderless],backing:.buffered,defer:false)
            w.appearance=app.appearance;w.isReleasedWhenClosed=false
            let host=NSHostingView(rootView:view.background(Color(nsColor:.windowBackgroundColor)).environment(\.controlActiveState,.key));w.contentView=host;w.orderBack(nil)
            pump(after);host.layoutSubtreeIfNeeded()
            if let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds) {host.cacheDisplay(in:host.bounds,to:rep);try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:"\(out)/\(name)-\(file).png"))}
            w.orderOut(nil)
        }
        let a=Agent(),s=Setup.shared
        func step(_ file:String,_ p:Setup.Pretend,after:Double=0.6){s.pretend(p);save(Welcome(a:a),Welcome.size,file,after:after)}
        step("1-hello",.init(stop:.hello),after:2.4)
        step("2-control",.init(stop:.control),after:3.4)
        step("2-control-moving",.init(stop:.control),after:1.35)
        step("2-control-closed",.init(stop:.control,left:true))
        step("3-microphone",.init(stop:.microphone,speech:.getting(0.43,"")),after:1.2)
        step("3-microphone-off",.init(stop:.microphone,mic:.denied,speech:.done),after:1.2)
        step("4-getting",.init(stop:.account,helper:.getting(0.62,"About 2 minutes left.")))
        step("4-offline",.init(stop:.account,helper:.failed(Trouble.offline.say)))
        step("4-sign-in",.init(stop:.account,helper:.done,account:.signedOut("")))
        step("4-waiting",.init(stop:.account,helper:.done,account:.waiting))
        s.claude=true
        step("4-claude",.init(stop:.account,helper:.done,account:.waiting))
        s.claude=false
        step("4-signed-in",.init(stop:.account,helper:.done,account:.signedIn,passed:true))
        step("5-ready",.init(stop:.ready,helper:.done,account:.signedIn,control:true,mic:.authorized))
        step("5-ready-missing",.init(stop:.ready,helper:.done,account:.signedOut("")))
        let bar=PermissionBar.shared,size=CGSize(width:PermissionBar.size.width+PermissionBar.margin*2,height:PermissionBar.size.height+PermissionBar.margin*2)
        for (file,say,place) in [("drag",PermissionBar.Say.drag,BarPlace.below),("drag-right",.drag,.right),("flip",.flip,.below),("wait",.wait,.below),("done",.done,.below)] {
            bar.pretend(say,place);save(BarView(bar:bar),size,"bar-"+file,after:0.3)
        }
        exit(0)
    }
}
