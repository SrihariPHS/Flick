import SwiftUI
import AppKit
import AVFoundation

/// Where the call happens. It sets how sure Flick must be that a sound is you talking to it.
enum Room:String,CaseIterable,Identifiable {
    case quiet,normal,noisy
    var id:String {rawValue}
    var title:String {["quiet":"Quiet room","normal":"Everyday","noisy":"Noisy"][rawValue]!}
    var about:String {["quiet":"Hears soft speech from further away.","normal":"Skips fans, typing and traffic.","noisy":"Follows your voice and skips quieter ones behind it."][rawValue]!}
    var symbol:String {["quiet":"moon.zzz","normal":"house","noisy":"person.3"][rawValue]!}
    /// Detector confidence needed to start, and then to keep going.
    var start:Float {self == .quiet ? 0.5 : self == .normal ? 0.62 : 0.75}
    var stay:Float {self == .quiet ? 0.28 : self == .normal ? 0.35 : 0.45}
    /// Share of your usual loudness that still counts as you. Zero accepts any level.
    var near:Float {self == .noisy ? 0.4 : 0}
}

extension Agent {
    var room:Room {
        get {Room(rawValue:defaults.string(forKey:"room") ?? "") ?? .quiet}
        set {objectWillChange.send();defaults.set(newValue.rawValue,forKey:"room");speechQueue.async {self.recognizer.room=newValue}}
    }
    /// Answer only to speech that starts with "Flick", so other talk is never sent.
    var onlyNamed:Bool {
        get {defaults.bool(forKey:"onlyNamed")}
        set {objectWillChange.send();defaults.set(newValue,forKey:"onlyNamed");addressedUntil = .distantPast}
    }
    /// Keep a local ear open while muted, for the word "unmute" and nothing else.
    var voiceUnmute:Bool {
        get {defaults.object(forKey:"voiceUnmute") as? Bool ?? true}
        set {
            objectWillChange.send();defaults.set(newValue,forKey:"voiceUnmute")
            if conversation && muted && !parked {if newValue {startListening()} else {disconnectMic()}}
        }
    }
    /// macOS removes this Mac's own sound from the microphone and lowers it while you talk.
    var videoMode:Bool {
        get {defaults.bool(forKey:"videoMode")}
        set {
            guard newValue != videoMode else{return}
            objectWillChange.send();defaults.set(newValue,forKey:"videoMode")
            if conversation && !parked && (listening || preparing) {disconnectMic(keepDraft:true);startListening()}
        }
    }
    /// True while speech should count as meant for Flick.
    /// While something plays aloud, its words must not become requests.
    var needsName:Bool {onlyNamed || (!videoMode && Playing.aloud())}
    var attentive:Bool {!muted && (!needsName || Date()<addressedUntil)}

    static func named(_ text:String)->String? {
        guard let r=text.range(of:#"(?i)^\s*(?:(?:hey|hi|ok|okay|yo|um+|uh+|so|and)\b[\s,.!]*)*(?:flick|flicks|flik|flic)\b[\s,.!?:]*"#,options:.regularExpression) else{return nil}
        return String(text[r.upperBound...])
    }
    /// The request without Flick's name, or nil when the words were not meant for it.
    func addressed(_ text:String)->String? {
        var rest=Agent.named(text)
        // A video can run straight into the request: "…subscribe. Flick, scroll down".
        let needsName=needsName
        if rest==nil,needsName || videoMode || room == .noisy,let cut=text.range(of:#"(?i)[.!?]\s+(?=(?:(?:hey|ok|okay)[\s,]+)?fli(?:ck|k|c)\b)"#,options:[.regularExpression,.backwards]) {rest=Agent.named(String(text[cut.upperBound...]))}
        let words=rest ?? text
        // Stopping never needs the name.
        if [.stop,.mute,.hangup].contains(Intent.read(normalized(words))) {return words}
        guard needsName else{return (rest ?? "").isEmpty ? text:rest}
        // Only the name opens the window. Talk inside it never extends it, or a TV could hold it open.
        if rest != nil {addressedUntil=Date()+12;return words}
        return attentive ? words:nil
    }
    /// Only "unmute" said on its own counts, so talk about muting does nothing. The small
    /// speech model hears it as "unmewed" or "on mute", which only matters while muted.
    static func unmuted(_ text:String)->Bool {
        matches(named(text) ?? text,#"^\s*(?:(?:okay|ok|please|now|um+|uh+)[\s,]+)*(?:un|on|an|and)[\s-]?m(?:u|ew|oo)\w{0,3}(?:[\s,]+(?:me|yourself|flick|please|now|mic|microphone|the (?:mic|microphone)))*[\s,.!]*$"#)
    }
    /// "Allow" by voice. A bare "yes" is too easy for a video or another person to say,
    /// so it only counts where Flick is not already expecting other voices.
    func spokenApproval(_ cmd:String,named:Bool)->Bool? {
        guard let yes=Agent.spokenAnswer(cmd) else{return nil}
        guard yes else{return false}
        if named {return true}
        if needsName {return nil}
        return cmd.contains("allow") || (room != .noisy && !videoMode) ? true:nil
    }
    /// Call settings by voice, so the keyboard can stay out of reach.
    func callSetting(_ cmd:String)->Bool {
        let on = !matches(cmd,#"\b(off|stop|disable|leave|exit)\b"#)
        if matches(cmd,#"^(?:(?:turn|switch) (?:on|off) |start |stop |enable |disable |leave |exit )?(?:the )?video mode(?: on| off)?(?: please)?$"#) {videoMode=on;showReply(on ? "Video mode on":"Video mode off");return true}
        if matches(cmd,#"^(?:(?:turn|switch) (?:on|off) |leave |exit )?(?:the )?(?:noisy|loud) (?:mode|room)(?: on| off)?$|^it s (?:noisy|loud) (?:in )?here$"#) {room=on ? .noisy:.normal;showReply("Background noise: "+room.title);return true}
        if matches(cmd,#"^(?:(?:turn|switch) on )?(?:the )?quiet (?:mode|room)(?: on)?$"#) {room = .quiet;showReply("Background noise: "+room.title);return true}
        if matches(cmd,#"^only (?:listen|answer|reply)(?: to me)? when i say (?:flick|your name)$"#) {onlyNamed=true;showReply("I’ll wait for “Flick”");return true}
        if matches(cmd,#"^(?:listen|answer|reply) to everything(?: i say)?$"#) {onlyNamed=false;showReply("Listening to everything you say");return true}
        return false
    }
}

// Words this person uses. They are applied on this Mac before anything else reads the request.
extension Agent {
    private static let meaning=#"(?i)^(?:please )?(?:when(?:ever)?|if) i say [“"']?(.+?)[”"']?,? (?:then )?(?:i|it|that)(?: actually| really)? means? [“"']?(.+?)[”"']?[.!]*$"#
    private static let common:Set<String>=["open","close","stop","mute","unmute","yes","no","allow","deny","delete","send","the","this","that","it","and","save","go","back","pay","buy","cancel","confirm","flick"]
    static func readMeaning(_ text:String)->(heard:String,meant:String)? {
        guard let e=try? NSRegularExpression(pattern:meaning),let m=e.firstMatch(in:text,range:NSRange(text.startIndex...,in:text)),
              let a=Range(m.range(at:1),in:text),let b=Range(m.range(at:2),in:text) else{return nil}
        let heard=String(text[a]).trimmingCharacters(in:.whitespaces),meant=String(text[b]).trimmingCharacters(in:.whitespaces)
        guard heard.count>2,heard.count<40,!meant.isEmpty,meant.count<60,heard.lowercased() != meant.lowercased(),!common.contains(heard.lowercased()) else{return nil}
        return (heard,meant)
    }
    func applyMeanings(_ text:String)->String {
        guard !privateMode,Agent.readMeaning(text)==nil else{return text}
        var out=text
        for fact in book.facts where fact.kind=="Meaning" && (fact.scope=="Everywhere" || fact.scope==scope || fact.scope==focus) {
            guard let pair=Agent.readMeaning(fact.text) else{continue}
            let word=#"(?i)(?<![\p{L}\p{N}])"#+NSRegularExpression.escapedPattern(for:pair.heard)+#"(?![\p{L}\p{N}])"#
            out=out.replacingOccurrences(of:word,with:NSRegularExpression.escapedTemplate(for:pair.meant),options:.regularExpression)
        }
        return out
    }
    /// Save a plain "remember that…" here, at once, with no model call.
    func rememberLocally(_ raw:String)->Bool {
        let text=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !privateMode,!bookLocked,!reviewOnly else{return false}
        if ["forget that","forget what you just learned","don t remember that"].contains(normalized(text)),let id=lastLearned {
            book.facts.removeAll{$0.id==id};lastLearned=nil;saveBook();return settleMemory(text,"Forgotten.")
        }
        if let pair=Agent.readMeaning(text) {
            let fact="When I say “\(pair.heard)”, I mean “\(pair.meant)”."
            guard durable(fact) else{return false}
            book.facts.removeAll{$0.kind=="Meaning" && Agent.readMeaning($0.text)?.heard.lowercased()==pair.heard.lowercased()}
            addFact(fact,scope:"Everywhere",kind:"Meaning")
            return settleMemory(text,"Got it. “\(pair.heard)” means “\(pair.meant)”.")
        }
        guard let r=text.range(of:#"(?i)^(?:please )?(?:remember|keep in mind|note)(?: that|:|,)? (?=(?:i|i['’]m|my|we|our|always|never|when|for|the)\b)"#,options:.regularExpression) else{return false}
        let rest=String(text[r.upperBound...]).trimmingCharacters(in:.whitespacesAndNewlines)
        // Defaults for browsers, sites and apps need the fuller path, which checks them on this Mac.
        guard rest.split(separator:" ").count>2,durable(rest),!matches(rest,#"(?i)\b(browser|favou?rite|open|opens|launch|shortcut|safari|chrome|firefox|arc|edge|brave)\b"#) else{return false}
        addFact(rest.prefix(1).uppercased()+rest.dropFirst(),scope:"Everywhere",kind:"Preference")
        return settleMemory(text,"Saved. “\(rest)”")
    }
    private func settleMemory(_ asked:String,_ said:String)->Bool {
        let reply=memoryError.isEmpty ? said:memoryError
        // A task in progress keeps its own goal and result.
        if !busy && !quickRunning {question=asked;answer=reply;outcome=memoryError.isEmpty ? "verified":"blocked";unread=true;controller.finished(self)}
        if conversation {showReply(reply)} else {hint=reply}
        return true
    }
}

/// Everything about calls. The quick choices are also in the pill’s right-click menu.
struct CallSettings:View {
    @ObservedObject var a:Agent
    private func row(_ title:String,_ about:String,_ value:Binding<Bool>,beta:Bool=false)->some View {
        HStack(alignment:.top,spacing:16){
            VStack(alignment:.leading,spacing:3){
                HStack(spacing:7){
                    Text(title).font(.system(size:14,weight:.medium))
                    if beta {Text("Beta").font(.caption2.weight(.semibold)).padding(.horizontal,6).padding(.vertical,2).background(.tint.opacity(0.18),in:Capsule())}
                }
                Text(about).font(.system(size:12)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)
            }
            Spacer(minLength:0)
            Toggle(title,isOn:value).labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:18){
                VoiceSetup(a:a)
                Divider()
                VStack(alignment:.leading,spacing:8){
                    Text("Background noise").font(.system(size:14,weight:.medium))
                    Picker("Background noise",selection:Binding(get:{a.room},set:{a.room=$0})){ForEach(Room.allCases){Text($0.title).tag($0)}}.labelsHidden().pickerStyle(.segmented)
                    Text(a.room.about).font(.system(size:12)).foregroundStyle(Pill.quiet)
                }
                Divider()
                row("Only answer to “Flick”","Start with its name, like “Flick, scroll down”. Anything else stays on this Mac. After that it keeps listening for 12 seconds.",Binding(get:{a.onlyNamed},set:{a.onlyNamed=$0}))
                row("Ignore videos on this Mac","Follows your voice over a quieter video, ignores this Mac’s own sound, and turns it down while you talk.",Binding(get:{a.videoMode},set:{a.videoMode=$0}),beta:true)
                row("Say “unmute” to start again","While muted, the mic stays on, but only to hear that word, and nothing leaves this Mac. Turn this off and muting turns the mic off.",Binding(get:{a.voiceUnmute},set:{a.voiceUnmute=$0}))
                Divider()
                VStack(alignment:.leading,spacing:8){
                    Text("How Flick hears you").font(.system(size:14,weight:.medium))
                    Picker("How Flick hears you",selection:$a.largeSpeech){Text("Most accurate").tag(true);Text("Fastest").tag(false)}.labelsHidden().pickerStyle(.segmented).disabled(a.conversation)
                    Text(a.conversation ? "End the call to change this.":(Parakeet.find(a.largeSpeech) == nil ? "Not on this Mac yet, so Flick uses the other one. Install Flick again to add it.":"Runs on this Mac.")).font(.system(size:12)).foregroundStyle(Pill.quiet)
                }
                Text("By voice: “mute”, “unmute”, “video mode on”, “noisy mode”, “only listen when I say Flick”.").font(.system(size:12)).foregroundStyle(Pill.quiet)
            }.padding(.trailing,8).padding(.bottom,8)
        }.scrollBounceBehavior(.basedOnSize)
    }
}

/// Which speech model is here, and getting the more accurate one.
struct SpeechNote:View {
    @ObservedObject var a:Agent
    @ObservedObject private var supplies=Supplies.shared
    private var words:String {
        if a.conversation {return "End the call to change this."}
        if a.largeSpeech,case .getting(let part,let left)=supplies.better {return "Getting it · \(Int(part*100))%. \(left)"}
        if a.largeSpeech,case .failed(let why)=supplies.better {return why}
        return Parakeet.find(a.largeSpeech) != nil ? "Parakeet, running on this Mac.":"Not on this Mac yet, so Flick uses the other one."
    }
    var body:some View {
        HStack {
            Text(words).font(.system(size:12)).foregroundStyle(Pill.quiet).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:8)
            if a.largeSpeech,Parakeet.find(true)==nil,!supplies.better.busy {Button("Get it (730 MB)"){supplies.getBetter()}.controlSize(.small)}
        }
    }
}
