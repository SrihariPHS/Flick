import SwiftUI
import AppKit
/// Flick's real pill with its real bridge and model, on made-up files. Says one thing, answers its questions, and takes it
/// back when asked to. Used to see a whole request on screen, and to film it.
///   test/show.sh "what to say" [undo] [no]
@main struct ShowTest {
    @MainActor static func wait(_ s:Double){let end=Date()+s;while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.02),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}}
    @MainActor static func main(){
        let a=CommandLine.arguments,words=a[1],undo=a.contains("undo"),agree = !a.contains("no")
        setvbuf(stdout,nil,_IOLBF,0);app.setActivationPolicy(.accessory);app.finishLaunching();app.appearance=NSAppearance(named:.darkAqua)
        controller.dressPill();app.delegate=nil
        let f=controller.a;f.privateMode=false;defaults.set(true,forKey:"allowComputerUseApps")
        if let model=ProcessInfo.processInfo.environment["FLICK_CLAUDE"] {f.claudeModel=model;f.claude=true} else {f.claude=false;f.model="gpt-6-luna"}
        f.boot(connect:true)
        let screen=NSScreen.screens[0].visibleFrame
        for k in defaults.dictionaryRepresentation().keys where k.hasPrefix("pillPosition") {defaults.removeObject(forKey:k)}
        controller.show();wait(0.5)
        controller.pill.setFrameOrigin(NSPoint(x:screen.minX+80,y:screen.maxY-260));controller.placeActivity(save:true);wait(0.3)
        let p=controller.pill.frame,top=NSScreen.screens[0].frame.maxY
        print("pill",Int(p.minX),Int(top-p.maxY),Int(p.width))
        var began=Date();while !f.ready && Date().timeIntervalSince(began)<20 {wait(0.1)}
        guard f.ready else{print("FAIL  never ready");exit(1)}
        wait(Double(ProcessInfo.processInfo.environment["SHOW_WAIT"] ?? "") ?? 0.5)
        for c in words {f.draft.append(c);wait(0.028)};wait(0.5)
        f.submit();began=Date();var last="",asked=false
        while Date().timeIntervalSince(began)<75 {
            wait(0.05)
            let now=f.accessMessage.isEmpty ? f.status:"? "+f.accessMessage
            if now != last,f.busy {last=now;print(String(format:"  %4.1fs  %@",Date().timeIntervalSince(began),now))}
            if !f.accessMessage.isEmpty,!asked {asked=true;for l in f.accessLines {print("           ",l)};wait(2.6);f.answerAccess(agree)}
            else if f.accessMessage.isEmpty {asked=false}
            if !f.busy,!f.answer.isEmpty {break}
        }
        print(String(format:"  %4.1fs  %@: %@",Date().timeIntervalSince(began),f.outcome,f.answer),f.undoable.isEmpty ? "":"[Undo]")
        wait(3)
        if undo,!f.undoable.isEmpty {f.takeBack();let t=Date();while f.busy,Date().timeIntervalSince(t)<20 {wait(0.05)};print("  undo:",f.answer);wait(2.5)}
        f.process?.terminate();exit(f.busy ? 1:0)
    }
}
