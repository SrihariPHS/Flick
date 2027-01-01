import SwiftUI
import AppKit

/// Quiet completion and background-card rules without a model, screen or pointer.
@main struct QuietViewTest {
    static var failures=0
    static func check(_ ok:Bool,_ name:String){print(ok ? "  ok  ":"FAIL ",name);if !ok {failures+=1}}
    @MainActor static func shot(_ view:some View,_ path:String,_ dark:Bool,size:NSSize=NSSize(width:408,height:64)){
        let host=NSHostingView(rootView:view.environment(\.colorScheme,dark ? .dark:.light).background(dark ? Color(white:0.13):Color(white:0.96)))
        host.frame=NSRect(origin:.zero,size:size);host.layoutSubtreeIfNeeded()
        guard let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds) else{return}
        host.cacheDisplay(in:host.bounds,to:rep);try? FileManager.default.createDirectory(atPath:(path as NSString).deletingLastPathComponent,withIntermediateDirectories:true)
        try? rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:path))
    }
    @MainActor static func main(){
        let done=Agent();done.outcome="verified";done.question="open Safari";done.answer="Opened Safari."
        check(done.saysNothing,"a confirmed action gets no words")
        let question=Agent();question.outcome="verified";question.question="what time is it";question.answer="3 pm"
        check(!question.saysNothing,"an answer to a real question stays")
        for said in ["Saturday 16 January for 2 people, $758 in all. Only paying is left.","There is already a folder called “Tax”, so nothing was changed.","It is open. Sign in and I’ll carry on."] {
            let left=Agent();left.outcome="verified";left.question="book it";left.answer=said
            check(!left.saysNothing,"what is left to them is said: "+said)
            left.conversation=true;left.presentCallResult();check(left.replyText==said,"and on a call too")
        }
        check(["yo","yoo","yooo","Hi","hey flick","hello there","what's up","whats up bro","sup","wassup","yo what's up","good morning","G'day mate","thanks","thank you so much","ok thanks","cheers mate","bye","good night","you there?","are you there","testing 1 2 3","is this working?","how are you","how's it going"].allSatisfy{Quick.hello($0) != nil},"a greeting is answered at once")
        check(["yo open chrome","hey can you play music","hi mum","what's up with my wifi","test the printer","thanks giving recipes","how are you going to do it","later today remind me","this","no","yes","ok","good","up","working","say hi to mum","hello kitty","remind me later","is it raining"].allSatisfy{Quick.hello($0)==nil},"anything to do is left alone")
        check(["huu","lol nice","you are awesome"].allSatisfy{Quick.hello($0,typed:true) != nil && Quick.hello($0)==nil},"noise and praise only when typed")
        check(["nice restaurant near me","great wall of china","ok"].allSatisfy{Quick.hello($0,typed:true)==nil},"and never a real request")
        let yo=Agent();check(yo.runQuick("yo") && yo.answer=="Hey! What do you need?" && yo.outcome=="answer" && !yo.busy,"yo needs no model")
        check(!Controller.chimes(after:0.1) && !Controller.chimes(after:12) && Controller.chimes(after:45),"only a long job ends with a sound")
        let call=Agent();call.conversation=true;call.outcome="verified";call.question="open Safari";call.answer="Opened Safari.";call.presentCallResult()
        check(call.replyText.isEmpty,"a confirmed action stays quiet on a call")
        let ask=Agent();ask.outcome="ask";ask.question="choose one";ask.answer="Which one?";ask.options=Options(["items":[["name":"One","url":"https://one.example"]]])
        check(!ask.saysNothing,"options stay open")
        let undo=Agent();undo.outcome="verified";undo.question="rename it";undo.answer="Renamed it.";undo.undoable="the old name"
        check(!undo.saysNothing,"Undo stays available")
        let stopped=Agent();stopped.outcome="stopped";stopped.question="open Safari";stopped.answer="Stopped."
        check(!stopped.saysNothing,"stopped work stays visible")
        let partial=Agent();partial.outcome="partial";partial.question="organise files";partial.answer="Some files remain."
        check(!partial.saysNothing,"partial work stays visible")
        let behind=Agent();behind.busy=true;behind.backgroundTurn=true
        let front=Agent();front.busy=true;front.backgroundTurn=false
        check(BackgroundView.shouldShow(behind) && !BackgroundView.shouldShow(front),"only background jobs get a card")
        check(Activity.shape(done).first == false,"a quiet result has a foldable tick shape")
        if let out=ProcessInfo.processInfo.environment["QUIET_SHOTS"] {
            done.tick=true
            for dark in [false,true] {shot(Activity(a:done),"\(out)/quiet-\(dark ? "dark":"light").png",dark)}
            BackgroundView.shared.sync([behind]);BackgroundView.shared.folded=false
            for dark in [false,true] {shot(BackgroundCard(manager:BackgroundView.shared),"\(out)/background-\(dark ? "dark":"light").png",dark,size:NSSize(width:280,height:180))}
            BackgroundView.shared.close();check(BackgroundView.shared.jobs.isEmpty && behind.busy,"the card's ✕ hides it and the job carries on")
            BackgroundView.shared.sync([behind]);check(BackgroundView.shared.jobs.isEmpty,"and it stays hidden")
            BackgroundView.shared.sync([]);BackgroundView.shared.sync([behind]);check(BackgroundView.shared.jobs.count==1,"the next one shows again")
            BackgroundView.shared.sync([])
        }
        print(failures==0 ? "Quiet view passed":"Quiet view FAILED")
        exit(failures==0 ? 0:1)
    }
}
