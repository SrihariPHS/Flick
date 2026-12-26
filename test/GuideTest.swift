import AppKit
import SwiftUI
/// The whole guide at once: the real model, bridge, engine and outline, on a real app. A pretend person reads the card
/// and clicks inside the outline. Nothing is clicked unless the app being taught is what lies there.
///   test/guide-test.sh "Watch Fixture" "show me how to make the text large" "Text size is Large" [pictures folder]
@main struct GuideTest {
    /// Waits as an app does. What Flick hears of other apps only arrives while events are being taken.
    static func wait(_ s:Double){let end=Date()+s;while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:end,inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}}
    static func owner(_ at:CGPoint)->pid_t {
        var e:AXUIElement?,pid:pid_t=0;let all=AXUIElementCreateSystemWide()
        if AXUIElementCopyElementAtPosition(all,Float(at.x),Float(at.y),&e) == .success,let e {AXUIElementGetPid(e,&pid)};return pid
    }
    static func main(){
        setvbuf(stdout,nil,_IOLBF,0);_=NSApplication.shared;NSApp.setActivationPolicy(.accessory);NSApp.finishLaunching()
        let a=CommandLine.arguments,home=a[1],target=a[2],words=a[3],pictures=a.count>4 ? a[4]:""
        guard AXIsProcessTrusted(),let app=NSWorkspace.shared.runningApplications.first(where:{$0.localizedName==target}) else{print("SKIP  no Accessibility, or \(target) is not open");exit(2)}
        app.activate();wait(1)
        let agent=Agent(),p=Process(),i=Pipe(),o=Pipe();p.executableURL=URL(fileURLWithPath:"/usr/bin/python3");p.arguments=["bridge.py"];p.currentDirectoryURL=URL(fileURLWithPath:home)
        p.standardInput=i;p.standardOutput=o;var env=ProcessInfo.processInfo.environment;env["PATH"]=home+":"+(env["PATH"] ?? "");env["FLICK_DATA"]=home+"/data";env["TMPDIR"]=home;p.environment=env
        try! p.run();agent.input=i
        func send(_ d:[String:Any]){i.fileHandleForWriting.write(try! JSONSerialization.data(withJSONObject:d)+Data([10]))}
        let old=CGEvent(source:nil)?.location ?? .zero,began=Date();var steps=0,ended="",buffer=Data(),asked=Date()
        func over(_ code:Int32)->Never {Coach.shared.clear();p.terminate();CGWarpMouseCursorPosition(old);print(ended);exit(code)}
        func click(_ box:[Double]){
            let at=CGPoint(x:box[0]+box[2]/2,y:box[1]+box[3]/2)
            guard owner(at)==app.processIdentifier else{ended="STOPPED  something else lies at \(at)";over(3)}
            if !pictures.isEmpty {for w in NSApp.windows {w.sharingType = .readOnly};wait(0.2);let shot=Process();shot.executableURL=URL(fileURLWithPath:"/usr/sbin/screencapture");shot.arguments=["-x",pictures+"/step\(steps).png"];try? shot.run();shot.waitUntilExit()}
            for k in [CGEventType.mouseMoved,.leftMouseDown,.leftMouseUp] {CGEvent(mouseEventSource:nil,mouseType:k,mouseCursorPosition:at,mouseButton:.left)?.post(tap:.cghidEventTap);if k == .leftMouseDown {usleep(8000)} else {wait(0.05)}}   // a longer press is a hold, and macOS closes the menu when it ends
        }
        func take(_ d:[String:Any]){
            if d["ready"] != nil,asked<=began || steps==0 {asked=Date();send(["text":words,"utterance":words,"focus":target,"direct":true,"voice":false,"effort":"low","claude":ProcessInfo.processInfo.environment["FLICK_CLAUDE"] != nil,"notes":"","history":""])}
            if ProcessInfo.processInfo.environment["VERBOSE"] != nil,let t=d["status"] as? String {print(String(format:"  %4.1fs    %@",Date().timeIntervalSince(asked),t))}
            if let id=d["accessID"] {send(["accessID":id,"allow":d["confirm"] as? Bool != true])}
            if let c=d["coach"] as? [String:Any],let box=c["box"] as? [Double] {
                steps+=1;Coach.shared.show(c,for:agent);if !pictures.isEmpty {for w in NSApp.windows {w.sharingType = .readOnly}}
                print(String(format:"  %4.1fs  step %d: %@",Date().timeIntervalSince(asked),steps,c["text"] as? String ?? ""))
                // The outline's own ears report the click, as in the app.
                DispatchQueue.main.asyncAfter(deadline:.now()+1){click(box)}
            }
            if let h=d["coachHint"] as? String {print("        hint:",h);Coach.shared.nudge(h,for:agent)}
            if d["coachEnd"] != nil {Coach.shared.clear(for:agent)}
            if let said=(d["done"] ?? d["error"]) as? String {ended=String(format:"  %4.1fs  %@: %@",Date().timeIntervalSince(asked),d["outcome"] as? String ?? "error",said);over(0)}
        }
        o.fileHandleForReading.readabilityHandler={h in let d=h.availableData;DispatchQueue.main.async{
            buffer.append(d);while let n=buffer.firstIndex(of:10) {let l=buffer[buffer.startIndex..<n];if let j=try? JSONSerialization.jsonObject(with:l) as? [String:Any] {take(j)};buffer.removeSubrange(buffer.startIndex...n)}
        }}
        while Date().timeIntervalSince(began)<60 {wait(0.2)}
        ended="FAIL  nothing for a minute";over(1)
    }
}
