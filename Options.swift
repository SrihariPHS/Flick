import SwiftUI
import AppKit

// Real things to pick from, found on the web by web.py: what it is, what sets it apart and what it costs. Picking one is
// an ordinary request in the person's own name, so saying “the second one” does exactly the same.

struct Options:Equatable {
    struct Item:Equatable {var name:String,price:String,note:String,url:URL?}
    var title:String,items:[Item],day=false,people=false
    init?(_ d:Any?){
        guard let d=d as? [String:Any],let rows=d["items"] as? [[String:Any]] else{return nil}
        items=rows.compactMap{r in
            guard let name=r["name"] as? String,!name.isEmpty,case let said=r["url"] as? String ?? "" else{return nil}
            // From the page in front there is no address of its own. One that isn't a web page is never offered.
            let url=URL(string:said);guard said.isEmpty || ["http","https"].contains(url?.scheme?.lowercased() ?? "") else{return nil}
            return Item(name:name,price:r["price"] as? String ?? "",note:r["note"] as? String ?? "",url:url)
        }
        guard !items.isEmpty else{return nil}
        title=d["title"] as? String ?? "";let needs=d["needs"] as? [String] ?? []
        day=needs.contains("day");people=needs.contains("people")
    }
    /// For what is said next: “the cheaper one” only means something to a model that knows what was shown.
    var spoken:String {
        "\nOptions shown:"+items.enumerated().map{"\n\($0+1). \($1.name)"+($1.price.isEmpty ? "":": "+$1.price)+". "+($1.url?.absoluteString ?? "On the page in front.")}.joined()
    }
    func request(_ n:Int,day date:Date?,people count:Int?,also:String)->String {
        var said="Option \(n+1), "+items[n].name
        if let date {said+=", on "+date.formatted(.dateTime.weekday(.wide).day().month(.wide).year().locale(Locale(identifier:"en_AU")))}
        if let count {said+=", for \(count) "+(count==1 ? "person":"people")}
        return said+(also.isEmpty ? "":". "+also)
    }
}

extension Agent {
    func pick(_ n:Int,day:Date?=nil,people:Int?=nil){
        guard let options,options.items.indices.contains(n),!underway || conversation,!pending else{return}
        // The card came from a page. Keep the person's request as the authority, and use the card only as data.
        let asked=authority.isEmpty ? question:authority
        draft=options.request(n,day:day,people:people,also:draft.trimmingCharacters(in:.whitespacesAndNewlines))
        lent=asked
        controller.sendInline()
    }
}

struct OptionCards:View {
    @ObservedObject var a:Agent
    let options:Options
    @State private var chosen:Int?
    @State private var day=Calendar.current.date(byAdding:.day,value:1,to:Date()) ?? Date()
    @State private var people=2
    private var asks:Bool {options.day || options.people}
    var body:some View {
        VStack(alignment:.leading,spacing:4){
            ForEach(Array(options.items.enumerated()),id:\.offset){n,item in
                OptionRow(n:n,item:item,chosen:chosen==n){
                    if asks {chosen=chosen==n ? nil:n} else {a.pick(n)}
                }
            }
            if asks {
                HStack(spacing:10){
                    if options.day {
                        DatePicker("Day",selection:$day,in:Date()...,displayedComponents:.date).labelsHidden().datePickerStyle(.compact).fixedSize().accessibilityLabel("Day")
                    }
                    if options.people {
                        HStack(spacing:2){
                            Button {people=max(1,people-1)} label:{Image(systemName:"minus")}.buttonStyle(PillKey()).disabled(people==1).accessibilityLabel("Fewer people")
                            Text("\(people)").font(.system(size:14,weight:.semibold)).monospacedDigit().frame(minWidth:18)
                                .accessibilityLabel(people==1 ? "1 person":"\(people) people")
                            Button {people=min(20,people+1)} label:{Image(systemName:"plus")}.buttonStyle(PillKey()).disabled(people==20).accessibilityLabel("More people")
                            Image(systemName:people==1 ? "person.fill":"person.2.fill").font(.system(size:12)).foregroundStyle(Pill.quiet).accessibilityHidden(true)
                        }
                    }
                    Spacer(minLength:0)
                    Button {if let chosen {a.pick(chosen,day:options.day ? day:nil,people:options.people ? people:nil)}} label:{Text("Continue").padding(.horizontal,14)}
                        .buttonStyle(Choice(main:true)).disabled(chosen==nil).help(chosen==nil ? "Pick one first":"Flick fills in the booking. You do the paying.")
                }.padding(.horizontal,8).padding(.top,6)
            }
        }.padding(.horizontal,8).padding(.bottom,12)
    }
}

struct OptionRow:View {
    let n:Int,item:Options.Item,chosen:Bool,act:()->Void
    @State private var over=false
    var body:some View {
        HStack(spacing:0){
            Button(action:act){
                HStack(alignment:.firstTextBaseline,spacing:10){
                    Group {if chosen {Image(systemName:"checkmark")} else {Text("\(n+1)")}}
                        .font(.system(size:12,weight:.semibold)).monospacedDigit().foregroundStyle(chosen ? Color.white:Pill.quiet).frame(width:20,height:20)
                        .background(chosen ? Color.accentColor:Color.primary.opacity(0.1),in:Circle())
                    VStack(alignment:.leading,spacing:2){
                        Text(item.name).font(.system(size:14,weight:.semibold)).lineLimit(2).fixedSize(horizontal:false,vertical:true)
                        if !item.note.isEmpty {Text(item.note).font(.system(size:12)).foregroundStyle(Pill.quiet).lineLimit(2).fixedSize(horizontal:false,vertical:true)}
                        Text(item.price.isEmpty ? "Price on their page":item.price).font(.system(size:13,weight:item.price.isEmpty ? .regular:.semibold)).foregroundStyle(item.price.isEmpty ? Pill.quiet:Color.primary)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                }.padding(.leading,8).padding(.vertical,6).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel("Option \(n+1). \(item.name). \(item.price). \(item.note)").accessibilityAddTraits(chosen ? .isSelected:[])
            if let url=item.url {Button {NSWorkspace.shared.open(url)} label:{Image(systemName:"arrow.up.right")}
                .buttonStyle(PillKey()).help("Open "+(url.host() ?? "the page")).accessibilityLabel("Open the page for "+item.name)}
        }
        .background(Color.primary.opacity(chosen ? 0.12:over ? 0.08:0),in:RoundedRectangle(cornerRadius:12,style:.continuous))
        .onHover{over=$0}
        .animation(.easeOut(duration:0.12),value:over).animation(.easeOut(duration:0.12),value:chosen)
    }
}
