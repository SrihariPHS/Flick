import AppKit
import ApplicationServices

// Goes through setup on a clean Mac the way a person does: presses Flick's real buttons, drags the real icon into the
// real System Settings, and keeps a picture of each step. Only for a throwaway Mac: it changes privacy settings.
//   drive OUT step…

setvbuf(stdout,nil,_IOLBF,0)
let args=Array(CommandLine.arguments.dropFirst()),out=args[0]
var failures=0
var looked=0
func check(_ ok:Bool,_ name:String,_ detail:String=""){
    // What Flick was doing when something didn't come: waiting, or stuck, and where.
    if !ok,looked<4,let p=pid(flick) {looked+=1;shell("sudo sample \(p) 2 -mayDie -file '\(out)/stuck-\(args[1])-\(looked).txt' >/dev/null 2>&1; sudo chmod a+r '\(out)'/stuck-*.txt")}
    let line=(ok ? "PASS ":"FAIL ")+name+(detail.isEmpty ? "":"  ["+detail+"]");print(line)
    if !ok {failures+=1}
    let url=URL(fileURLWithPath:out+"/results.txt");let old=(try? String(contentsOf:url,encoding:.utf8)) ?? "";try? (old+line+"\n").write(to:url,atomically:true,encoding:.utf8)
}
@discardableResult func shell(_ s:String)->(Int32,String) {
    let p=Process(),o=Pipe();p.executableURL=URL(fileURLWithPath:"/bin/bash");p.arguments=["-c",s];p.standardOutput=o;p.standardError=o
    try! p.run();let d=o.fileHandleForReading.readDataToEndOfFile();p.waitUntilExit();return (p.terminationStatus,String(decoding:d,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines))
}
func wait(_ s:Double,_ done:()->Bool)->Bool {let end=Date()+s;repeat {if done() {return true};RunLoop.current.run(until:Date()+0.15)} while Date()<end;return false}
func pause(_ s:Double){RunLoop.current.run(until:Date()+s)}
var number=0
func shot(_ name:String){number+=1;shell("screencapture -x '\(out)/\(String(format:"%02d",number))-\(name).png'")}

func pid(_ bundle:String)->pid_t? {NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first{!$0.isTerminated}?.processIdentifier}
let flick="local.srihari.Flick",settings="com.apple.systempreferences"
func get(_ e:AXUIElement,_ k:String)->AnyObject? {var v:AnyObject?;return AXUIElementCopyAttributeValue(e,k as CFString,&v) == .success ? v:nil}
func text(_ e:AXUIElement)->String {[kAXTitleAttribute,kAXValueAttribute,kAXDescriptionAttribute].compactMap{get(e,$0) as? String}.joined(separator:" ")}
func frame(_ e:AXUIElement)->CGRect {
    var p=CGPoint.zero,s=CGSize.zero
    if let v=get(e,kAXPositionAttribute) {AXValueGetValue(v as! AXValue,.cgPoint,&p)}
    if let v=get(e,kAXSizeAttribute) {AXValueGetValue(v as! AXValue,.cgSize,&s)}
    return CGRect(origin:p,size:s)
}
func all(_ e:AXUIElement,_ depth:Int=0)->[AXUIElement] {
    guard depth<40 else{return []}
    let kids=(get(e,kAXChildrenAttribute) as? [AXUIElement]) ?? []
    return [e]+kids.flatMap{all($0,depth+1)}
}
func tree(_ bundle:String)->[AXUIElement] {
    guard let p=pid(bundle) else{return []}
    let app=AXUIElementCreateApplication(p);AXUIElementSetMessagingTimeout(app,3)
    return ((get(app,kAXWindowsAttribute) as? [AXUIElement]) ?? []).flatMap{all($0)}
}
func find(_ words:String,_ role:String?=nil,in bundle:String=flick)->AXUIElement? {
    tree(bundle).first{e in (role==nil || get(e,kAXRoleAttribute) as? String==role) && text(e).contains(words)}
}
func see(_ words:String,_ s:Double=12,in bundle:String=flick)->Bool {wait(s){find(words,in:bundle) != nil}}
func press(_ words:String,_ s:Double=12)->Bool {
    var hit=false
    _=wait(s){guard let b=find(words,kAXButtonRole),get(b,kAXEnabledAttribute) as? Bool != false else{return false};hit=AXUIElementPerformAction(b,kAXPressAction as CFString) == .success;return hit}
    return hit
}
struct Win {let name:String,layer:Int,rect:CGRect}
func windows(_ bundle:String)->[Win] {
    guard let p=pid(bundle),let list=CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as? [[String:Any]] else{return []}
    return list.filter{$0[kCGWindowOwnerPID as String] as? pid_t==p}.map{Win(name:$0[kCGWindowName as String] as? String ?? "",layer:$0[kCGWindowLayer as String] as? Int ?? 0,rect:CGRect(dictionaryRepresentation:$0[kCGWindowBounds as String] as! NSDictionary)!)}
}
/// The bar, without its shadow's margin.
func bar()->CGRect? {windows(flick).first{$0.layer==3 && $0.rect.width==488}?.rect.insetBy(dx:18,dy:18)}
func list()->CGRect? {windows(settings).filter{$0.layer==0 && $0.rect.width>320 && $0.rect.height>240}.max{$0.rect.width*$0.rect.height<$1.rect.width*$1.rect.height}?.rect}
func mouse(_ t:CGEventType,_ p:CGPoint){CGEvent(mouseEventSource:nil,mouseType:t,mouseCursorPosition:p,mouseButton:.left)?.post(tap:.cghidEventTap);usleep(12000)}
func click(_ p:CGPoint){mouse(.mouseMoved,p);usleep(80000);mouse(.leftMouseDown,p);usleep(60000);mouse(.leftMouseUp,p)}
func drag(_ a:CGPoint,_ b:CGPoint,midway:()->Void={}){
    mouse(.mouseMoved,a);usleep(200000);mouse(.leftMouseDown,a);usleep(150000)
    for i in 1...40 {let t=CGFloat(i)/40;mouse(.leftMouseDragged,CGPoint(x:a.x+(b.x-a.x)*t,y:a.y+(b.y-a.y)*t));if i==25 {midway()}}
    usleep(500000);mouse(.leftMouseDragged,CGPoint(x:b.x+1,y:b.y));usleep(300000);mouse(.leftMouseUp,b)
}
func type(_ s:String){for c in s.utf16 {for down in [true,false] {var u=c;let e=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:down);e?.flags=[];e?.keyboardSetUnicodeString(stringLength:1,unicodeString:&u);e?.post(tap:.cghidEventTap);usleep(15000)}}}
/// The flags are always said, even when there are none: left out, macOS goes on holding the ⌘ of the key before.
func key(_ k:CGKeyCode,_ held:CGEventFlags=[]){for down in [true,false] {let e=CGEvent(keyboardEventSource:nil,virtualKey:k,keyDown:down);e?.flags=held;e?.post(tap:.cghidEventTap);usleep(20000)}}
let env=ProcessInfo.processInfo.environment
/// macOS takes any administrator. This one was made for the test, so its password is known.
/// Without a name, it is the one macOS filled in: whoever is signed in, whose password this is.
func password(){
    if let name=env["FLICK_ADMIN"],!name.isEmpty,let w=windows(settings).first(where:{$0.rect.width<320 && $0.rect.height>300})?.rect {
        click(CGPoint(x:w.midX,y:w.minY+224));pause(0.3);key(0,.maskCommand);pause(0.2);type(name);click(CGPoint(x:w.midX,y:w.minY+261));pause(0.3);key(0,.maskCommand);pause(0.2)
    }
    type(env["FLICK_PASSWORD"] ?? "");pause(0.3);shot("password");key(36)
}
/// macOS asking about the microphone: small, near the middle, and neither Flick's nor System Settings'.
func question()->CGRect? {
    let ours=[pid(flick),pid(settings)].compactMap{$0}
    return ((CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as? [[String:Any]]) ?? []).filter{!ours.contains($0[kCGWindowOwnerPID as String] as? pid_t ?? 0)}
        .compactMap{CGRect(dictionaryRepresentation:$0[kCGWindowBounds as String] as! NSDictionary)}.first{(230...330).contains($0.width) && (180...340).contains($0.height)}
}
/// Everything small in front, for reading later when something isn't as expected.
func inFront()->String {
    ((CGWindowListCopyWindowInfo([.optionOnScreenOnly],0) as? [[String:Any]]) ?? []).prefix(12).map{"\($0[kCGWindowOwnerName as String] ?? "")@\($0[kCGWindowLayer as String] ?? "") \(CGRect(dictionaryRepresentation:$0[kCGWindowBounds as String] as! NSDictionary)!)"}.joined(separator:"; ")
}
let tcc="/Library/Application Support/com.apple.TCC/TCC.db"
func rows(_ service:String,_ db:String=tcc)->String {shell("sudo sqlite3 '\(db)' \"select auth_value from access where client='\(flick)' and service='\(service)'\"").1}
func relaunch(_ env:String=""){
    if let p=pid(flick) {kill(p,SIGTERM);_=wait(8){pid(flick)==nil}}
    shell("open --env FLICK_SETUP_NOTES='\(out)/guide.txt' \(env) \"$FLICK_APP\"");_=wait(10){pid(flick) != nil}
}
func onlyBar(_ file:String){
    guard let b=bar() else{return}
    let r=b.insetBy(dx:-26,dy:-26);shell("screencapture -x -R\(Int(r.minX)),\(Int(r.minY)),\(Int(r.width)),\(Int(r.height)) '\(out)/bar-\(file).png'")
}

func permission(_ look:String,granting:Bool){
    // Film the bar on its way.
    check(press("Open System Settings"),"open System Settings (\(look))")
    var path=[CGRect]()
    let came=wait(25){if let b=bar() {path.append(b);return path.count>14};return false}
    check(came,"the bar arrives (\(look))",path.first.map{"\($0.origin)"} ?? "\(windows(flick).map{($0.layer,$0.rect)})")
    pause(1.2);shot("bar-\(look)");onlyBar(look)
    guard let b=bar(),let w=list() else {check(false,"System Settings and the bar are both there (\(look))");return}
    check(find(granting ? "Accessibility":"",in:settings) != nil,"the right list is open (\(look))")
    check(abs(b.midX-w.midX)<w.width,"the bar is beside the list (\(look))","bar \(b) window \(w)")
    if path.count>2,let first=path.first {
        let moved=hypot(first.minX-b.minX,first.minY-b.minY)
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {check(moved<1,"with Reduced Motion it is simply there (\(look))","\(first.origin) to \(b.origin)")}
        // After the first time it can be there before a busy Mac gives us a look at it. The first time is the one that has to be seen.
        else if moved<=8 && look != "light" {print("INFO the bar had already arrived (\(look))")}
        else {check(moved>8,"it moved into place (\(look))","\(first.origin) to \(b.origin)")}
    }
}

func step(_ s:String){
    switch s {
    case "hello":
        check(see("Say it. Flick does it.",25),"Flick opens by itself with the guide")
        pause(2.6);shot("hello")
        check(press("Set up Flick"),"start setting up")
        check(see("Let Flick use your Mac"),"it asks for one thing first")
        pause(3.2);shot("control")
    case "bar":
        check(rows("kTCCServiceAccessibility")=="2","an old Flick signed by someone else is in the list to begin with",rows("kTCCServiceAccessibility"))
        permission("light",granting:true)
        check(rows("kTCCServiceAccessibility")=="","the old entry was cleared, so there is one thing to do",rows("kTCCServiceAccessibility"))
        // It stays with the window.
        if let before=bar(),let w=tree(settings).first(where:{get($0,kAXRoleAttribute) as? String==kAXWindowRole}) {
            let from=frame(w).origin;var to=CGPoint(x:from.x+90,y:max(40,from.y-30))
            AXUIElementSetAttributeValue(w,kAXPositionAttribute as CFString,AXValueCreate(.cgPoint,&to)!);pause(1.4)
            let after=bar() ?? .zero,now=frame(w).origin
            check(hypot(after.minX-before.minX,after.minY-before.minY)>20,"the bar follows System Settings when it moves","window \(from) to \(now), bar \(before.origin) to \(after.origin)")
            shot("bar-followed")
        }
        // Closing System Settings halfway.
        NSRunningApplication.runningApplications(withBundleIdentifier:settings).first?.terminate()
        check(see("Flick isn’t allowed yet",12),"closing System Settings brings the guide back, and it says so")
        check(bar()==nil,"and the bar has gone");shot("control-closed")
    case "drag":
        permission("again",granting:true)
        guard let b=bar(),let w=list() else{return}
        let from=CGPoint(x:b.minX+47,y:b.midY)
        // Dropped somewhere else, it only goes back.
        drag(from,CGPoint(x:b.midX,y:max(30,w.minY-6)));pause(1)
        check(bar() != nil && see("Drag Flick into the list",2),"dropped outside the list, nothing is lost")
        check(shell("ls ~/Desktop").1.contains("Flick")==false,"and no second Flick is left on the desktop",shell("ls ~/Desktop").1)
        let target=CGPoint(x:w.minX+216+(w.width-216)/2,y:w.minY+min(240,w.height*0.4))
        drag(from,target){shot("dragging")}
        pause(1.5);shot("dropped");onlyBar("dropped")
        if !wait(4,{see("Let Flick hear you",0.1)}) {
            print("INFO in front: \(inFront())")
            pause(9);check(see("Nearly there",1),"taking a while over the password, it still says so");shot("slow-password")
            // Thought better of it, then dragged it again.
            key(53);check(see("Drag Flick into the list",9),"cancelled, the icon is there to drag again","in the list: "+rows("kTCCServiceAccessibility"));shot("cancelled")
            if let b=bar(),let w=list() {drag(CGPoint(x:b.minX+47,y:b.midY),CGPoint(x:w.minX+216+(w.width-216)/2,y:w.minY+min(240,w.height*0.4)));pause(3)}
            password()
        }
        let real=wait(12){rows("kTCCServiceAccessibility")=="2"}
        check(real,"dragging the icon into the list allows Flick",rows("kTCCServiceAccessibility"))
        // The rest is worth knowing even so.
        if !real {print("INFO in front: \(inFront())");shot("not-allowed");key(53);pause(1);print("INFO allowed by hand: \(shell("\"$FLICK_GRANT\""))")}
        onlyBar("done")
        check(see("Let Flick hear you",10),"it notices by itself and goes on to the next step")
        check(wait(4){pid(settings)==nil},"System Settings is put away again")
        pause(1);shot("microphone")
    case "microphone":
        check(press("Allow the microphone"),"ask for the microphone")
        pause(2.5);shot("microphone-asked")
        // The question is a window of macOS' own that not every version lets another program read, so Allow is clicked where it is.
        let asked=question();print("INFO the question: \(asked.map{"\($0)"} ?? "not found; "+inFront())")
        if let q=asked {click(CGPoint(x:q.midX+59,y:q.maxY-30))}
        check(wait(5){question()==nil},"the question is answered")
        check(see("Sign in with ChatGPT",15),"it notices and goes on to signing in")
    case "account":
        check(see("Getting Flick ready",3) || see("Sign in with ChatGPT",3),"the sign-in step is there");shot("account")
        check(wait(150){find("Sign in with ChatGPT",kAXButtonRole) != nil},"what Flick needs arrives by itself")
        let folder=shell("ls -la \"$HOME/Library/Application Support/Flick/codex\"").1
        check(folder.contains("codex-app-server-") && !folder.contains(".part"),"and is in place",folder.split(separator:"\n").last.map(String.init) ?? "")
        pause(0.5);shot("sign-in")
        check(press("Sign in with ChatGPT"),"press the one button")
        check(see("Sign in using your browser",20),"the real sign-in page is asked for");pause(4);shot("browser")
        shell("osascript -e 'tell application \"Safari\" to quit'; pkill -x Safari; true");pause(1);shot("waiting")
    case "resume":
        // Flick quits halfway, and a sign-in that works comes next.
        relaunch("--env FLICK_CODEX=\"$FAKE_CODEX\"")
        check(see("Sign in with ChatGPT",15),"after a restart it carries on where it was")
        check(find("Say it. Flick does it.")==nil,"and doesn’t start again")
        check(press("Sign in with ChatGPT",20),"sign in")
        check(see("You’re ready. Try one.",20),"signing in finishes setup by itself");pause(0.8);shot("ready")
        check(press("Just open Flick"),"open Flick");pause(1.5);shot("open")
        check(windows(flick).allSatisfy{!$0.name.contains("Welcome")},"the guide has gone")
    case "first":
        // Someone who skips everything still gets something real.
        shell("defaults delete \(flick) welcomed; defaults delete \(flick) hadControl; tccutil reset Accessibility \(flick)")
        relaunch("--env FLICK_CODEX=\"$FAKE_CODEX\"")
        check(press("Set up Flick",20),"start again without a permission")
        check(see("Let Flick use your Mac"),"what was allowed already is passed over, what was taken away is asked for");check(press("Not now"),"skip it")
        check(see("Sign in with ChatGPT"),"the microphone is still allowed, so it isn’t asked");check(press("Not now"),"skip signing in")
        check(see("Try one"),"it still ends with something to try");pause(0.6);shot("ready-skipped")
        check(press("Open Calculator"),"try it")
        check(wait(12){pid("com.apple.calculator") != nil},"and Flick really does it: Calculator opens");pause(1.5);shot("first-success")
        NSRunningApplication.runningApplications(withBundleIdentifier:"com.apple.calculator").first?.terminate()
    case "removed":
        shell("defaults write \(flick) hadControl -bool YES")
        relaunch("--env FLICK_CODEX=\"$FAKE_CODEX\"")
        check(see("Let Flick use your Mac",15),"a permission taken away later is asked for again, by itself")
        permission("dark",granting:true)
        check(press("I can’t drag it"),"there is a way without dragging");pause(3);shot("no-drag");onlyBar("flip")
        check(see("Turn on Flick in the list",3),"it says what is left to do")
        check(wait(6){rows("kTCCServiceAccessibility") != ""},"macOS has put Flick in the list",rows("kTCCServiceAccessibility"))
        // Its switch, for someone who can't drag.
        let name=tree(settings).first{(get($0,kAXRoleAttribute) as? String==kAXStaticTextRole) && text($0).trimmingCharacters(in:.whitespaces)=="Flick"}
        check(name != nil && list() != nil,"its switch is there to turn on",name.map{"\(frame($0))"} ?? "settings open: \(pid(settings) != nil), "+tree(settings).map(text).filter{!$0.isEmpty}.suffix(30).joined(separator:" | "))
        if let n=name,let w=list() {click(CGPoint(x:w.maxX-49,y:frame(n).midY))}
        pause(3);if wait(4,{rows("kTCCServiceAccessibility")=="2"}) == false {password()}
        check(wait(12){rows("kTCCServiceAccessibility")=="2"},"turning it on allows Flick",rows("kTCCServiceAccessibility"));shot("switched-on")
        check(wait(10){bar()==nil},"and it notices that too")
    case "updated":
        check(wait(15){pid(flick) != nil},"the new Flick is open");pause(3);shot("updated")
        check(find("Let Flick use your Mac")==nil && windows(flick).allSatisfy{!$0.name.contains("Welcome")},"the update keeps its permission, so nothing is asked again")
    default:print("unknown step \(s)");exit(2)
    }
}
guard AXIsProcessTrusted() else {print("FAIL drive has no Accessibility here");exit(3)}
for s in args.dropFirst() {print("== \(s)");step(s)}
exit(failures==0 ? 0:1)
