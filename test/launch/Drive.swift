// The hands and eyes of the launch benchmark. It types into Flick the way a person does, then watches macOS itself for
// the app that was asked for. One command a line on standard input, one JSON line back.
import AppKit
import ApplicationServices
setvbuf(stdout,nil,_IOLBF,0)
let ws=NSWorkspace.shared
func pump(_ s:Double){RunLoop.main.run(until:Date().addingTimeInterval(s))}
func now()->Double{Date().timeIntervalSince1970}
func say(_ d:[String:Any]){print(String(data:try! JSONSerialization.data(withJSONObject:d,options:.sortedKeys),encoding:.utf8)!)}
func flick()->NSRunningApplication?{NSRunningApplication.runningApplications(withBundleIdentifier:"local.srihari.Flick").first{!$0.isTerminated}}
func get(_ e:AXUIElement,_ k:String)->CFTypeRef?{var v:CFTypeRef?;return AXUIElementCopyAttributeValue(e,k as CFString,&v) == .success ? v:nil}
func walk(_ e:AXUIElement,_ depth:Int=0,_ f:(AXUIElement)->Bool)->AXUIElement?{
    if f(e){return e};guard depth<14 else{return nil}
    for c in get(e,kAXChildrenAttribute) as? [AXUIElement] ?? []{if let hit=walk(c,depth+1,f){return hit}}
    return nil
}
/// Flick's typing row, when it holds the keyboard.
func field()->AXUIElement?{
    guard let p=flick()?.processIdentifier else{return nil}
    let app=AXUIElementCreateApplication(p);AXUIElementSetMessagingTimeout(app,0.5)
    guard let v=get(app,kAXFocusedUIElementAttribute),CFGetTypeID(v)==AXUIElementGetTypeID() else{return nil}
    let e=v as! AXUIElement,role=get(e,kAXRoleAttribute) as? String ?? ""
    return ["AXTextField","AXTextArea"].contains(role) ? e:nil
}
func key(_ code:CGKeyCode,_ plain:CGEventFlags=[]){
    // Arrow keys always carry these two, and a shortcut on one isn't recognised without them.
    let flags=(123...126).contains(code) ? plain.union([.maskSecondaryFn,.maskNumericPad]):plain
    for down in [true,false]{let e=CGEvent(keyboardEventSource:nil,virtualKey:code,keyDown:down)!;e.flags=flags;e.post(tap:.cghidEventTap)}
}
func type(_ s:String){
    for ch in s{
        let u=Array(String(ch).utf16)
        for down in [true,false]{let e=CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:down)!;e.flags=[];e.keyboardSetUnicodeString(stringLength:u.count,unicodeString:u);e.post(tap:.cghidEventTap)}
        pump(0.012)
    }
}
func windows(_ pid:pid_t)->Bool{
    (CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] ?? []).contains{
        guard $0[kCGWindowOwnerPID as String] as? pid_t==pid,$0[kCGWindowLayer as String] as? Int==0,let b=$0[kCGWindowBounds as String] as? [String:Double] else{return false}
        return b["Width"]!>40 && b["Height"]!>40
    }
}
func running(_ id:String)->NSRunningApplication?{NSRunningApplication.runningApplications(withBundleIdentifier:id).first{!$0.isTerminated}}
func text()->[String]{
    guard let p=flick()?.processIdentifier else{return []}
    var out=[String]()
    for w in get(AXUIElementCreateApplication(p),kAXWindowsAttribute) as? [AXUIElement] ?? []{
        _=walk(w){e in for k in [kAXValueAttribute,kAXDescriptionAttribute]{if let s=get(e,k) as? String,!s.isEmpty{out.append(s)}};return false}
    }
    return out
}
while let line=readLine(){
    guard let d=try? JSONSerialization.jsonObject(with:Data(line.utf8)) as? [String:Any],let what=d["do"] as? String else{say(["error":"bad line"]);continue}
    let id=d["app"] as? String ?? "",limit=d["limit"] as? Double ?? 10
    pump(0.01)
    switch what{
    case "quit": // politely, as ⌘Q does
        running(id)?.terminate();let end=now()+limit
        while running(id) != nil && now()<end{pump(0.05)}
        say(["gone":running(id)==nil])
    case "front":
        if let a=running(id){a.activate(options:[.activateAllWindows])}
        let end=now()+limit
        while ws.frontmostApplication?.bundleIdentifier != id && now()<end{pump(0.02)}
        say(["front":ws.frontmostApplication?.bundleIdentifier ?? ""])
    case "state":
        say(["front":ws.frontmostApplication?.bundleIdentifier ?? "","running":running(id) != nil,"window":running(id).map{windows($0.processIdentifier)} ?? false,"flick":flick()?.processIdentifier ?? 0,"path":flick()?.bundleURL?.path ?? "","idle":CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:CGEventType(rawValue:~0)!)])
    case "ask": // the shortcut, the words, Return
        let want=d["text"] as! String,t=now()
        if field()==nil{key(124,.maskCommand)}
        let end=t+limit
        while field()==nil && now()<end{pump(0.01)}
        guard let f=field() else{say(["error":"typing row never took the keyboard"]);continue}
        let ready=now()
        if let old=get(f,kAXValueAttribute) as? String,!old.isEmpty{key(0,.maskCommand);key(51);pump(0.1)}
        type(want)
        while get(field() ?? f,kAXValueAttribute) as? String != want && now()<ready+5{pump(0.01)}
        let shown=get(field() ?? f,kAXValueAttribute) as? String ?? ""
        guard shown==want else{key(0,.maskCommand);key(51);say(["error":"typed text did not arrive","shown":shown]);continue}
        let before=now();if d["send"] as? Bool != false{key(36)}
        say(["row":ready-t,"typed":before-ready,"sent":before])
    case "watch": // until the app is in front with a window on screen, timed from `since`
        let since=d["since"] as! Double;var r:[String:Any]=[:]
        while now()<since+limit{
            if let a=running(id){
                if r["process"]==nil{r["process"]=now()-since}
                if ws.frontmostApplication?.processIdentifier==a.processIdentifier && windows(a.processIdentifier){r["open"]=now()-since;break}
            }
            pump(0.01)
        }
        say(r)
    case "stopall":key(124,[.maskControl,.maskAlternate]);say(["ok":true])
    case "text":say(["text":text()])
    default:say(["error":"unknown"])
    }
}
