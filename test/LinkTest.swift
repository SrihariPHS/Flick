import SwiftUI
import AppKit

/// Flick as Nook sees it. LinkPeer plays Nook on the other end of the real socket, from inside the app that holds
/// this one, and from somewhere else. No model, no microphone, no windows.
@main struct LinkTest {
    @MainActor static func pump(_ s:Double){
        let end=Date()+s
        while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.02),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}
    }
    static func main(){MainActor.assumeIsolated{run()}}
    /// Flick opened by itself, with a Nook that has a Flick inside, one that joins, one that never does, and none.
    @MainActor static func opened(_ link:NotchLink){
        let e=ProcessInfo.processInfo.environment,want=e["LINK_WANT"]!,heard=URL(fileURLWithPath:e["LINK_HEARD"]!)
        func said()->String {(try? String(contentsOf:heard,encoding:.utf8)) ?? ""}
        func check(_ ok:Bool,_ name:String){print(ok ? "  ok  ":"FAIL  ",name);if !ok {print("       Nook heard:",said());exit(1)}}
        defaults.set(true,forKey:"welcomed");defaults.set(e["LINK_TRUST"],forKey:NotchLink.peerKey)
        var begun=false
        // For the first, quitting is the answer: the script looks at what is left.
        Handoff.start{begun=true;link.start();controller.presentActivity()}
        if want=="none" {check(begun && controller.a.pillVisible,"without Nook, Flick opens as it always has");exit(0)}
        if want=="inside" {pump(12);check(false,"it should have stepped aside")}
        check(begun && !controller.a.pillVisible,"its own pill waits for Nook")
        pump(want=="joins" ? 3:1)
        check(said().contains("nook://flick/open"),"Nook is asked to show it")
        if want=="joins" {check(link.attached && !controller.a.pillVisible && !controller.pill.isVisible,"Nook shows it, and there is one pill");exit(0)}
        check(!controller.a.pillVisible,"and it is given a few seconds");pump(8)
        check(controller.a.pillVisible,"Nook never came, so Flick shows its own");exit(0)
    }
    @MainActor static func run(){
        setbuf(stdout,nil);app.setActivationPolicy(.prohibited)
        let a=controller.a,link=NotchLink.shared
        if ProcessInfo.processInfo.environment["LINK_MODE"]=="opened" {return opened(link)}
        a.ready=true;controller.follow(a);link.start()
        func peer(_ path:String)->Process {let p=Process();p.executableURL=URL(fileURLWithPath:path);try! p.run();return p}
        if ProcessInfo.processInfo.environment["LINK_MODE"]=="new" {
            // Another copy opened, took the place and quit. Nook has to find this one all the same.
            unlink(NotchLink.path);pump(0.3)
            let back=FileManager.default.fileExists(atPath:NotchLink.path)
            print(back ? "  ok   its place is put back when another copy takes it away":"FAIL  its place is gone and Nook can't find it");if !back {exit(1)}
            unlink(NotchLink.path);FileManager.default.createFile(atPath:NotchLink.path,contents:nil);pump(0.1)
            link.stop();let kept=FileManager.default.fileExists(atPath:NotchLink.path)
            print(kept ? "  ok   and quitting leaves another copy's place alone":"FAIL  quitting took another copy's place away");if !kept {exit(1)}
            link.start()
            // A second Flick opens while this one is answering: it leaves the place alone, and has it once this one quits.
            let node={()->UInt64 in ((try? FileManager.default.attributesOfItem(atPath:NotchLink.path))?[.systemFileNumber] as? UInt64) ?? 0}
            let mine=node(),second=NotchLink();second.start();pump(0.3)
            let left=mine != 0 && node()==mine
            print(left ? "  ok   a second copy leaves a place that is answered alone":"FAIL  a second copy took the place of one that is open");if !left {exit(1)}
            link.stop();pump(0.4);let took=node() != 0
            print(took ? "  ok   and takes it over once the first has gone":"FAIL  nobody answers once the first has gone");if !took {exit(1)}
            second.stop();pump(0.1);link.start()
        }
        let nook=ProcessInfo.processInfo.environment["LINK_NOOK"]!,mode=ProcessInfo.processInfo.environment["LINK_MODE"]!
        if mode=="stranger" {
            // It has Nook's name but isn't the app this came in, so it is asked about and gets nothing.
            let p=peer(nook)
            // Flick's question holds the main queue, so this looks from another.
            DispatchQueue.global().asyncAfter(deadline:.now()+2){
                let asked=NSApp.modalWindow != nil
                print(link.attached || !asked ? "FAIL  a stranger was let in":"  ok   a stranger has to be allowed first")
                p.terminate();_exit(link.attached || !asked ? 1:0)
            }
            pump(5);exit(1)
        }
        let p=peer(nook)
        // What Flick does by itself, for the peer to see.
        a.question="Tidy my desktop"
        var stepped=false
        while p.isRunning {
            pump(0.05)
            if a.draft=="begin" {a.draft="";a.busy=true;a.status="Working"}
            if a.draft=="ask" {a.draft="";a.accessMessage="Let Flick use Mail?";a.accessLines=["To Sarah"];a.accessID=7}
            if a.draft=="finish" {a.draft="";a.busy=false;a.answer="All tidy.";a.outcome="verified"}
            if a.showSteps && !stepped {stepped=true;a.trail=["Opened Finder","Moved 3 files"]}
        }
        exit(p.terminationStatus)
    }
}
