import SwiftUI
import AppKit
import Darwin

// “Every weekday at 9, open my mail”, “remind me in 20 minutes”. later.py works out what was meant; the list and the
// clock are here. A job starts as an ordinary request once the pill is free, and never in the middle of something.

final class Later:ObservableObject {
    struct Item:Codable,Identifiable,Equatable {
        var id=UUID()
        var say:String
        var job=""
        var words=""
        var at:Date
        var days:[Int]?=nil // Monday is 0
        var seconds:Double?=nil
        var monthly=false
        var monthDay:Int?=nil
        var inFlight=false
        var repeats:Bool {days != nil || seconds != nil || monthly}
        /// The next time after `now`. What was missed in between is not made up for.
        func next(after now:Date,_ c:Calendar = .current)->Date? {
            if let seconds {return at.addingTimeInterval((max(0,(now.timeIntervalSince(at)/seconds).rounded(.down))+1)*seconds)}
            let t=c.dateComponents([.hour,.minute,.day],from:at)
            if monthly {
                // The 31st is the last day in a shorter month.
                var month=c.dateInterval(of:.month,for:now)!.start
                for _ in 0..<3 {
                    let last=c.range(of:.day,in:.month,for:month)!.count
                    let wanted=monthDay ?? t.day!
                    if let d=c.date(byAdding:.day,value:min(wanted,last)-1,to:month),let when=c.date(bySettingHour:t.hour!,minute:t.minute!,second:0,of:d),when>now {return when}
                    month=c.date(byAdding:.month,value:1,to:month)!
                }
                return nil
            }
            return days?.compactMap{c.nextDate(after:now,matching:DateComponents(hour:t.hour,minute:t.minute,second:0,weekday:($0+1)%7+1),matchingPolicy:.nextTime)}.min()
        }
        var when:String {
            let clock=at.formatted(date:.omitted,time:.shortened)
            if let seconds {return seconds.truncatingRemainder(dividingBy:3600)==0 ? (seconds==3600 ? "Every hour":"Every \(Int(seconds/3600)) hours"):"Every \(Int(seconds/60)) minutes"}
            if monthly {return "Every month, next \(at.formatted(.dateTime.day().month())) at \(clock)"}
            if let days {
                let names=Calendar.current.shortWeekdaySymbols
                return (days.count==7 ? "Every day":days==[0,1,2,3,4] ? "Every weekday":days==[5,6] ? "Every weekend day":days.map{names[($0+1)%7]}.joined(separator:", "))+" at "+clock
            }
            return at.formatted(.dateTime.weekday().day().month().hour().minute())
        }
    }
    static let shared=Later()
    static let fired="It is time for something they asked for earlier" // later.py knows a started job by this
    @Published private(set) var items=[Item]()
    /// Waiting for the pill to be free.
    private(set) var due=[(item:Item,late:Bool)]()
    private var timer:Timer?
    private var store:UserDefaults {defaults}
    var clock:()->Date={Date()}
    private init(){load()}
    func load(){
        guard let d=store.data(forKey:"later"),let all=try? JSONDecoder().decode([Item].self,from:d) else{return}
        items=all.map{var i=$0;if i.monthly && i.monthDay==nil {i.monthDay=Calendar.current.component(.day,from:i.at)};return i}
        // Taken just before Flick went away, and never started.
        due=items.filter(\.inFlight).map{($0,$0.repeats || clock().timeIntervalSince($0.at)>1800)}
    }
    private func save(){items.sort{$0.at<$1.at};store.set(try? JSONEncoder().encode(items),forKey:"later")}

    func begin(){
        guard timer==nil else{return}
        let t=Timer(timeInterval:5,repeats:true){[weak self] _ in self?.tick()};t.tolerance=2
        RunLoop.main.add(t,forMode:.common);timer=t
        NSWorkspace.shared.notificationCenter.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main){[weak self] _ in self?.tick()}
        tick()
    }
    func tick(){
        let now=clock()
        for item in items where item.at<=now && !item.inFlight {
            let mine=claim(item.id,item.at)
            if let i=items.firstIndex(where:{$0.id==item.id}) {
                // It stays on the list as taken until it has started, so a crash in between loses nothing. Taken by another Flick, it is only moved on.
                if item.repeats,let next=item.next(after:now) {items[i].at=next;items[i].inFlight=mine} else if mine {items[i].inFlight=true} else {items.remove(at:i)}
            }
            if mine {
                // An hourly job that waited through the night is wanted once.
                due.removeAll{$0.item.id==item.id};due.append((item,now.timeIntervalSince(item.at)>1800))
            }
            save()
        }
        start()
    }
    /// It has started: off the list, unless it comes round again.
    private func settle(_ item:Item){
        guard let i=items.firstIndex(where:{$0.id==item.id}) else{return}
        if item.repeats {items[i].inFlight=false} else {items.remove(at:i)}
        save()
    }
    private func start(){
        guard let (item,late)=due.first else{return}
        let a=controller.a
        guard !a.underway,a.draft.isEmpty,!a.hasContext,a.ready || item.job.isEmpty else{return} // looked at again at the next tick
        due.removeFirst();settle(item);NSSound(named:"Glass")?.play()
        if item.job.isEmpty || late {
            let missed=late ? " This was for "+item.at.formatted(.dateTime.weekday().hour().minute())+", when the Mac was asleep or Flick was closed.":""
            tell(a,item,item.say.prefix(1).uppercased()+item.say.dropFirst()+"."+missed+(late && !item.job.isEmpty ? " Shall I do it now?":""),ask:late && !item.job.isEmpty);return
        }
        a.draft=Self.fired+(item.words.isEmpty ? "":" (“\(item.words)”)")+". Do this now, once, and plan nothing: "+item.job
        a.lent=item.job;a.submit();a.question=item.say;a.planned=true
    }
    private func claim(_ id:UUID,_ at:Date)->Bool {
        let dir=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick",isDirectory:true)
        try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        for old in (try? FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:[.creationDateKey])) ?? [] where old.pathExtension=="claim" {
            if let made=try? old.resourceValues(forKeys:[.creationDateKey]).creationDate,made.timeIntervalSinceNow < -172800 {try? FileManager.default.removeItem(at:old)}
        }
        let key="later-\(id.uuidString)-\(Int(at.timeIntervalSince1970)).claim"
        let fd=open(dir.appendingPathComponent(key).path,O_CREAT|O_EXCL|O_WRONLY,0o600);if fd>=0 {close(fd);return true};return false
    }
    private func tell(_ a:Agent,_ item:Item,_ text:String,ask:Bool){
        a.question=ask ? "Planned job":"Reminder";a.answer=text;a.outcome=ask ? "ask":"answer";a.failed=false;a.started=Date();a.record("answer");a.unread=true
        a.history=String((a.history+"\nAssistant (\(a.outcome)): "+text+(ask ? " (the job: \(item.job))":"")).suffix(8000))
        controller.finished(a);a.presentCallResult()
    }
    func remove(_ id:UUID){items.removeAll{$0.id==id};due.removeAll{$0.item.id==id};save()}

    /// What later.py asks for.
    func host(_ q:[String:Any])->[String:Any] {
        func s(_ k:String)->String {q[k] as? String ?? ""}
        switch s("op") {
        case "add":
            guard let at=q["at"] as? Double,!s("say").isEmpty else{return ["ok":false,"said":"It needs a name and a time."]}
            guard items.count<60 else{return ["ok":false,"said":"That is as much as Flick can plan. Take something off the list first."]}
            let seconds=(q["seconds"] as? NSNumber)?.doubleValue
            let date=Date(timeIntervalSince1970:at);let monthly=q["monthly"] as? Bool ?? false
            items.append(Item(say:s("say"),job:s("job"),words:s("words"),at:date,days:q["days"] as? [Int],seconds:seconds.map{max(300,$0)},monthly:monthly,monthDay:monthly ? q["monthday"] as? Int ?? Calendar.current.component(.day,from:date):nil));save();return ["ok":true]
        case "list":return ["ok":true,"said":items.map{"\($0.say): \($0.when)"+($0.job.isEmpty ? " (a reminder)":" (a job: \($0.job))")}.joined(separator:"\n")]
        case "remove":
            let want=s("which").lowercased().split(whereSeparator:{!$0.isLetter && !$0.isNumber}).filter{$0.count>2}
            let hits=items.filter{i in !want.isEmpty && want.allSatisfy{(i.say+" "+i.job+" "+i.words).lowercased().contains($0)}}
            guard hits.count==1 else{return ["ok":false,"said":hits.isEmpty ? (items.isEmpty ? "Nothing is planned.":"Nothing planned fits that. Planned: "+items.map(\.say).joined(separator:"; ")):"More than one fits: "+hits.map(\.say).joined(separator:"; ")+". Ask which."]}
            remove(hits[0].id);return ["ok":true,"said":"Took “\(hits[0].say)” off the list."]
        default:return ["ok":false]
        }
    }
}

struct LaterSettings:View {
    @ObservedObject var later=Later.shared
    @State private var open=false
    var body:some View {
        DisclosureGroup(isExpanded:$open){
            VStack(alignment:.leading,spacing:8){
                if later.items.isEmpty {Text("Say “remind me at 5 to ring Mum” or “every weekday at 9, open my mail”.").font(.system(size:12)).foregroundStyle(Pill.quiet)}
                ForEach(later.items){i in
                    HStack(alignment:.top,spacing:10){
                        VStack(alignment:.leading,spacing:3){
                            Text(i.say).font(.system(size:13,weight:.medium))
                            Text(i.when).font(.system(size:12)).foregroundStyle(Pill.quiet)
                        }
                        Spacer(minLength:0)
                        Button {later.remove(i.id)} label:{Image(systemName:"trash")}.help("Take it off the list").accessibilityLabel("Remove "+i.say)
                    }.controlSize(.small)
                }
            }.padding(.top,8).frame(maxWidth:.infinity,alignment:.leading)
        } label:{Text("Planned for later").font(.system(size:13,weight:.semibold))}
    }
}
