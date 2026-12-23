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
    @MainActor static func run(){
        setbuf(stdout,nil);app.setActivationPolicy(.prohibited)
        let a=controller.a,link=NotchLink.shared
        a.ready=true;controller.follow(a);link.start()
        func peer(_ path:String)->Process {let p=Process();p.executableURL=URL(fileURLWithPath:path);try! p.run();return p}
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
