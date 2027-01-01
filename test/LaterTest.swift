import SwiftUI
import AppKit
import WebKit

/// The clock and the little apps, without a model: when things come round, that they start once, and that a made app is
/// sealed. Needs no screen or mouse.
@main struct LaterTest {
    nonisolated(unsafe) static var failures=0
    @MainActor static func check(_ ok:Bool,_ name:String,_ detail:String=""){print(ok ? "  ok  ":"FAIL  ",name,detail);if !ok {failures+=1}}
    @MainActor static func pump(_ s:Double){
        let end=Date()+s
        while Date()<end {if let e=NSApp.nextEvent(matching:.any,until:min(end,Date()+0.01),inMode:.default,dequeue:true) {NSApp.sendEvent(e)}}
    }
    static func day(_ s:String)->Date {let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.dateFormat="yyyy-MM-dd HH:mm";return f.date(from:s)!}
    @MainActor static func main(){
        _=NSApplication.shared;NSApp.setActivationPolicy(.accessory)
        let l=Later.shared,a=controller.a
        func next(_ i:Later.Item,_ now:String)->String {i.next(after:day(now)).map{let f=DateFormatter();f.locale=Locale(identifier:"en_US_POSIX");f.dateFormat="yyyy-MM-dd HH:mm";return f.string(from:$0)} ?? "never"}
        let week=Later.Item(say:"mail",job:"open mail",at:day("2026-12-31 09:00"),days:[0,1,2,3,4])
        check(next(week,"2026-12-31 09:00")=="2027-01-01 09:00" && next(week,"2027-01-01 09:00")=="2027-01-04 09:00","every weekday skips the weekend",next(week,"2027-01-01 09:00"))
        let month=Later.Item(say:"rent",at:day("2027-01-31 08:00"),monthly:true)
        check(next(month,"2027-01-31 08:00")=="2027-02-28 08:00" && next(month,"2027-02-28 08:00")=="2027-03-31 08:00","the 31st is the last day of a short month",next(month,"2027-01-31 08:00"))
        let hours=Later.Item(say:"drink",at:day("2026-12-28 22:00"),seconds:7200)
        check(next(hours,"2026-12-29 07:10")=="2026-12-29 08:00","every two hours keeps its beat after a night asleep",next(hours,"2026-12-29 07:10"))

        var now=day("2026-12-28 10:00");l.clock={now};a.ready=true;a.input=Pipe()
        check(l.host(["op":"add","say":"take the bins out","at":day("2026-12-28 10:20").timeIntervalSince1970])["ok"] as? Bool==true && l.items.count==1,"a reminder is kept")
        l.tick();check(a.answer.isEmpty && l.items.count==1,"nothing happens before its time")
        a.draft="half a sentence";now=day("2026-12-28 10:20");l.tick();check(a.answer.isEmpty && l.items.count==1 && l.due.count==1,"it waits while they are typing");l.tick();check(l.due.count==1,"and is taken only once");l.load();check(l.due.count==1 && l.items.count==1,"a crash before it starts loses nothing")
        a.draft="";l.tick();check(a.answer=="Take the bins out." && l.due.isEmpty,"then it is said, once",a.answer);a.answer="";l.tick();check(a.answer.isEmpty,"and never again")
        _=l.host(["op":"add","say":"open mail","job":"Open Mail and say what is new","words":"every weekday at 9 open my mail","at":day("2026-12-29 09:00").timeIntervalSince1970,"days":[0,1,2,3,4]])
        now=day("2026-12-29 09:00");l.tick();pump(0.3)
        check(a.busy && a.question=="open mail" && l.items.first?.at==day("2026-12-30 09:00"),"a job starts by itself and is set for the next day",a.question)
        a.busy=false;a.input=Pipe();a.outcome="";a.answer=""
        now=day("2026-12-30 13:00");l.tick();check(!a.busy && a.outcome=="ask" && a.answer.contains("Shall I do it now?") && a.history.contains("Open Mail and say what is new"),"one that was slept through is asked about, not done hours late",a.answer)
        a.outcome="";a.answer=""
        check(l.host(["op":"remove","which":"holiday"])["ok"] as? Bool==false && l.items.count==1,"taking off something else changes nothing")
        check(l.host(["op":"remove","which":"mail"])["ok"] as? Bool==true && l.items.isEmpty,"and the right one goes")
        _=l.host(["op":"add","say":"saved","at":day("2027-02-01 09:00").timeIntervalSince1970]);l.load();check(l.items.count==1,"the list is still there after a restart");l.remove(l.items[0].id)

        let page=NSTemporaryDirectory()+"made-test-\(getpid()).html"
        try? """
        <!doctype html><body><p id=o>start</p><script>
        const got=[];document.addEventListener('securitypolicyviolation',e=>got.push(e.violatedDirective));
        (async()=>{let out=[];
        for(const u of ['https://example.com/','http://127.0.0.1:9/','file:///etc/hosts']){try{await fetch(u);out.push('IN '+u)}catch(e){out.push('no')}}
        try{localStorage.n=(+localStorage.n||0)+1;out.push('kept '+localStorage.n)}catch(e){out.push('nostore')}
        const i=new Image();await new Promise(r=>{i.onload=()=>{out.push('IMG');r()};i.onerror=()=>{out.push('noimg');r()};i.src='https://example.com/a.png'});
        out.push(window.open('https://example.com')?'OPENED':'noopen');
        document.title='done '+out.join(',');location.href='https://example.com/';})()
        </script></body>
        """.write(toFile:page,atomically:true,encoding:.utf8)
        var no:String?="waiting";Made.shared.open("Seal test \(getpid())",page){no=$0}
        let end=Date()+8;while Date()<end,(Made.shared.window("Seal test \(getpid())")?.contentView as? WKWebView)?.title?.hasPrefix("done") != true {pump(0.05)}
        pump(0.6);let web=Made.shared.window("Seal test \(getpid())")?.contentView as? WKWebView
        check(no==nil && web?.title=="done no,no,no,kept 1,noimg,noopen","a made app reaches nothing outside and keeps its own list",(web?.title ?? "no page")+" "+(no ?? ""))
        check(web?.url?.scheme==Made.scheme,"and can’t be led away",web?.url?.absoluteString ?? "")
        try? FileManager.default.removeItem(atPath:page)
        // With a page and a folder, a picture of one that was made.
        if CommandLine.arguments.count>2 {
            Made.shared.open("Picture",CommandLine.arguments[1]){_ in};pump(1.5)
            if let web=Made.shared.window("Picture")?.contentView as? WKWebView {
                var got=false;web.takeSnapshot(with:nil){image,_ in
                    if let t=image?.tiffRepresentation {try? NSBitmapImageRep(data:t)?.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:CommandLine.arguments[2]))};got=true}
                let end=Date()+5;while !got,Date()<end {pump(0.05)}
            }
        }
        print(failures==0 ? "Later passed":"Later FAILED");exit(failures==0 ? 0:1)
    }
}
