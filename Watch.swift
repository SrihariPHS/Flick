import SwiftUI
import AppKit

/// “Watch me do this.” Flick notes which control each click landed on and what ended up in each field, so the same
/// work can be found again after windows move and layouts change. It keeps no pointer positions, no key presses, no
/// pictures, no passwords, and nothing at all from a password manager. The steps stay in memory until the next thing
/// they ask, go along with it, and are gone. Stop forgets them on the spot.
final class Watch:ObservableObject {
    static let shared=Watch()
    struct Step:Equatable {
        enum Act:String {case click,menu,type,secret,key,say}
        var act:Act,app="",on="",role="",value=""
        var row:[String:String] {["act":act.rawValue,"app":app,"on":on,"role":role,"value":value].filter{!$0.value.isEmpty}}
        /// For the card, where someone else may be looking: what was used, never what was typed.
        var line:String {
            let name=on.isEmpty ? (role.isEmpty ? "something":Watch.kind(role)):"“\(on.prefix(40))”"
            switch act {
            case .click:return "Clicked "+name
            case .menu:return "Chose "+name
            case .type:return "Filled in "+name
            case .secret:return "Skipped something private"
            case .key:return "Pressed "+value
            case .say:return "Heard you explain"
            }
        }
    }
    /// What a control says about itself.
    struct Thing:Equatable {var app="",bundle="",role="",label="",path=[String](),secure=false,value:String?=nil}

    @Published private(set) var steps=[Step]()
    @Published private(set) var full=false
    private weak var owner:Agent?
    private var card:NSPanel?,monitors=[Any](),idle:Timer?
    private let queue=DispatchQueue(label:"flick.watch",qos:.userInitiated)
    // Only on the queue.
    private var log=Log(),field:(e:AXUIElement,thing:Thing)?,round=0
    static let most=60,patience:TimeInterval=300
    var on:Bool {owner != nil}
    func on(for a:Agent)->Bool {owner===a}

    // MARK: Starting and ending

    /// Why it can't, or nil once it is watching.
    func start(for a:Agent)->String? {
        guard !a.privateMode else{return "Private mode is on, so Flick can’t watch and learn. Turn it off first."}
        guard AXIsProcessTrusted() else{return "Flick needs Accessibility access to see which buttons you use."}
        clear();owner=a;steps=[];full=false
        queue.async{self.log=Log();self.field=nil}
        listen();show();rest();return nil
    }
    /// The steps, for the request that ends the watching.
    func take(for a:Agent)->[[String:String]] {
        guard owner===a else{return []}
        let rows=queue.sync{()->[[String:String]] in self.settle();return self.log.steps.map(\.row)}
        clear();return rows
    }
    func clear(for a:Agent?=nil){
        guard a==nil || a===owner else{return}
        owner=nil;idle?.invalidate();idle=nil
        for m in monitors {NSEvent.removeMonitor(m)};monitors=[]
        card?.orderOut(nil);card=nil;steps=[]
        queue.async{self.round+=1;self.log=Log();self.field=nil}
    }
    /// In a call people talk while they work. That explains the steps, and only words that end it, end it.
    func hears(_ words:String,for a:Agent)->Bool {
        guard owner===a,!Self.ends(words) else{return false}
        let said=words.trimmingCharacters(in:.whitespacesAndNewlines);guard !said.isEmpty else{return true}
        queue.async{self.settle();self.note(Step(act:.say,value:String(said.prefix(200))))}
        return true
    }
    static func ends(_ words:String)->Bool {
        words.range(of:#"(?i)\b(?:done|finished|that['’]?s (?:it|all|how|everything)|stop|cancel|never ?mind|forget (?:it|that)|every (?:day|week|month|morning|evening|night|mon|tues|wednes|thurs|fri|satur|sun)\w*|whenever|each time|learn (?:it|that|this)|save (?:it|that|this)|remember (?:it|that|this|how)|do (?:that|this|it) (?:for me|again|every|when)|hey flick)\b"#,options:.regularExpression) != nil
    }
    static func dropped(_ words:String)->Bool {
        words.range(of:#"(?i)^\W*(?:(?:no|ok|okay|hey flick|actually)\W+)*(?:stop(?: (?:watching|it|that))?|cancel(?: (?:it|that))?|never ?mind|forget (?:it|that))\W*$"#,options:.regularExpression) != nil
    }
    func finish(){guard let a=owner else{return};a.draft="That’s how I do it. Learn it.";a.submit()}
    func stop(){let a=owner;clear();a?.hint="Stopped watching. Nothing was kept."}
    private func rest(){
        idle?.invalidate()
        idle=Timer.scheduledTimer(withTimeInterval:Self.patience,repeats:false){[weak self] _ in self?.stop()}
    }

    // MARK: Watching

    /// The Flick that was watching may have been closed.
    private func still()->Bool {if !on {clear()};return on}
    private func listen(){
        // Other apps only: what they do in Flick itself never reaches these.
        if let m=NSEvent.addGlobalMonitorForEvents(matching:[.leftMouseDown,.rightMouseDown],handler:{[weak self] _ in
            guard let self,self.still(),let at=CGEvent(source:nil)?.location else{return}
            self.queue.async{self.settle();self.clicked(at)};self.rest()
        }) {monitors.append(m)}
        if let m=NSEvent.addGlobalMonitorForEvents(matching:.keyDown,handler:{[weak self] e in
            guard let self,self.still() else{return}
            let name=Self.key(e.keyCode,e.modifierFlags,e.charactersIgnoringModifiers ?? "");self.rest()
            self.queue.async{self.typed(name)}
        }) {monitors.append(m)}
    }
    /// Only shortcuts and the keys that move on have names here. Any other press just says that something was typed.
    static func key(_ code:UInt16,_ flags:NSEvent.ModifierFlags,_ plain:String)->String {
        let special=[36:"return",76:"return",48:"tab",53:"escape"][Int(code)] ?? ""
        guard flags.contains(.command) || flags.contains(.control) else{return special}
        let letter=special.isEmpty ? plain.lowercased():special
        guard letter.count==1 && letter.first!.isASCII && !letter.first!.isWhitespace || !special.isEmpty else{return ""}
        return [(NSEvent.ModifierFlags.command,"cmd"),(.control,"ctrl"),(.option,"opt"),(.shift,"shift")].filter{flags.contains($0.0)}.map(\.1).joined(separator:"+")+"+"+letter
    }
    private func clicked(_ p:CGPoint){
        let all=AXUIElementCreateSystemWide();AXUIElementSetMessagingTimeout(all,0.25)
        var e:AXUIElement?;guard AXUIElementCopyElementAtPosition(all,Float(p.x),Float(p.y),&e) == .success,let e else{return}
        guard let t=Self.describe(e,named:true) else{return}
        note(Log.step(clicked:t))
    }
    private func typed(_ name:String){
        // Pasting changes a field too, and is not a step of its own.
        if !name.isEmpty,!["cmd+v","cmd+a","cmd+z","cmd+x"].contains(name) {settle();note(Step(act:.key,app:Self.front(),value:name));return}
        if field==nil {
            let all=AXUIElementCreateSystemWide();AXUIElementSetMessagingTimeout(all,0.25)
            var v:CFTypeRef?;guard AXUIElementCopyAttributeValue(all,kAXFocusedUIElementAttribute as CFString,&v) == .success,let v,CFGetTypeID(v)==AXUIElementGetTypeID() else{return}
            let e=v as! AXUIElement;guard let t=Self.describe(e,named:false) else{return}
            field=(e,t);log.typing(t)
        }
        // A chat box is empty again the moment it is sent, so what is in it is read at each pause.
        round+=1;let mine=round
        queue.asyncAfter(deadline:.now()+0.35){[weak self] in guard let self,self.round==mine else{return};self.read()}
    }
    private func read(){
        guard let f=field,!f.thing.secure else{return}
        log.holds(Self.text(f.e,kAXValueAttribute))
    }
    private func settle(){
        guard field != nil else{return}
        round+=1;read();field=nil;if let s=log.typedStep() {note(s)}
    }
    private func note(_ s:Step?){
        guard let s else{return}
        log.add(s);let rows=log.steps,limit=rows.count>=Self.most
        DispatchQueue.main.async{guard self.on else{return};withAnimation(.easeOut(duration:0.2)){self.steps=rows;self.full=limit}}
    }

    // MARK: Reading a control

    private static func text(_ e:AXUIElement,_ key:String)->String {
        var v:CFTypeRef?;guard AXUIElementCopyAttributeValue(e,key as CFString,&v) == .success else{return ""}
        return v as? String ?? ""
    }
    private static func parent(_ e:AXUIElement)->AXUIElement? {
        var v:CFTypeRef?;guard AXUIElementCopyAttributeValue(e,kAXParentAttribute as CFString,&v) == .success,let v,CFGetTypeID(v)==AXUIElementGetTypeID() else{return nil}
        return (v as! AXUIElement)
    }
    private static func label(_ e:AXUIElement)->String {
        for key in [kAXTitleAttribute,kAXDescriptionAttribute,"AXPlaceholderValue",kAXHelpAttribute] {let s=text(e,key);if !s.isEmpty {return s}}
        var v:CFTypeRef?
        if AXUIElementCopyAttributeValue(e,kAXTitleUIElementAttribute as CFString,&v) == .success,let v,CFGetTypeID(v)==AXUIElementGetTypeID() {let t=v as! AXUIElement;let s=text(t,kAXValueAttribute);return s.isEmpty ? text(t,kAXTitleAttribute):s}
        return ""
    }
    private static func front()->String {NSWorkspace.shared.frontmostApplication?.localizedName ?? ""}
    static let pressed:Set<String>=["AXButton","AXCheckBox","AXRadioButton","AXPopUpButton","AXMenuButton","AXMenuItem","AXMenuBarItem","AXLink","AXTab","AXDisclosureTriangle","AXSlider","AXComboBox","AXTextField","AXTextArea","AXSearchField","AXCell","AXRow","AXIncrementor","AXSwitch"]
    private static func describe(_ start:AXUIElement,named:Bool)->Thing? {
        var pid:pid_t=0;AXUIElementGetPid(start,&pid);guard pid != getpid(),let app=NSRunningApplication(processIdentifier:pid) else{return nil}
        var e=start,t=Thing(app:app.localizedName ?? "",bundle:app.bundleIdentifier ?? "")
        // The words on a button are often a part of it. The button is what was pressed.
        var inner=""
        for _ in 0..<6 {
            t.role=text(e,kAXRoleAttribute);t.label=label(e)
            if inner.isEmpty {inner=t.label.isEmpty && t.role=="AXStaticText" ? text(e,kAXValueAttribute):t.label}
            if !named || pressed.contains(t.role) {break}
            guard let up=parent(e),!["AXWindow","AXApplication","AXSheet","AXWebArea"].contains(text(up,kAXRoleAttribute)) else{break}
            e=up
        }
        if named && !pressed.contains(t.role) {t.role=text(start,kAXRoleAttribute)}
        if t.label.isEmpty {t.label=inner}
        t.secure=text(e,kAXSubroleAttribute)==kAXSecureTextFieldSubrole
        if t.role=="AXMenuItem" {
            t.path=[t.label];var at=e
            for _ in 0..<12 {guard let up=parent(at) else{break};at=up;let r=text(at,kAXRoleAttribute);if ["AXMenuItem","AXMenuBarItem"].contains(r) {t.path.insert(text(at,kAXTitleAttribute),at:0)};if r=="AXMenuBar" {break}}
        }
        if !named && !t.secure {t.value=text(e,kAXValueAttribute)}
        return t
    }
    static func kind(_ role:String)->String {
        ["AXButton":"a button","AXTextField":"a text field","AXTextArea":"the text","AXSearchField":"the search field","AXCheckBox":"a tick box","AXLink":"a link","AXImage":"a picture","AXRow":"a row","AXCell":"a cell","AXPopUpButton":"a list"][role] ?? "something"
    }

    /// The rules for what is kept, apart from the Mac so they can be tested.
    struct Log {
        private(set) var steps=[Step]()
        private var into:Thing?,last=""
        static func hidden(_ t:Thing)->Bool {
            t.secure || t.bundle.range(of:#"(?i)1password|agilebits|bitwarden|lastpass|dashlane|keepass|enpass|nordpass|protonpass|proton\.pass|keychainaccess|com\.apple\.passwords|SecurityAgent|LocalAuthentication"#,options:.regularExpression) != nil
                || t.label.range(of:#"(?i)\b(?:pass(?:word|code|phrase)|pin|cvv|cvc|security code|card number|one.?time code|verification code|secret|recovery (?:key|code))\b"#,options:.regularExpression) != nil
        }
        static func step(clicked t:Thing)->Step? {
            if hidden(t) {return Step(act:.secret,app:t.app)}
            let label=tidy(t.label,90)
            if t.role=="AXMenuItem" {return Step(act:.menu,app:t.app,on:t.path.map{tidy($0,60)}.filter{!$0.isEmpty}.joined(separator:" > "))}
            return Step(act:.click,app:t.app,on:label,role:t.role)
        }
        static func tidy(_ s:String,_ n:Int)->String {String(s.split(whereSeparator:\.isWhitespace).joined(separator:" ").prefix(n))}
        mutating func typing(_ t:Thing){into=t;last=t.value ?? ""}
        mutating func holds(_ now:String){if !now.isEmpty {last=now}}
        mutating func typedStep()->Step? {
            guard let t=into else{return nil};into=nil
            if Self.hidden(t) {return Step(act:.secret,app:t.app)}
            let before=t.value ?? "";guard last != before || last.isEmpty else{return nil}
            // In a long document only what was added is theirs to show, not the rest of the page.
            return Step(act:.type,app:t.app,on:Self.tidy(t.label,90),role:t.role,value:String((last.count<=160 ? last:Self.added(before,last)).prefix(400)))
        }
        static func added(_ a:String,_ b:String)->String {
            let a=Array(a),b=Array(b);var i=0,j=0
            while i<a.count,i<b.count,a[i]==b[i] {i+=1}
            while j<a.count-i,j<b.count-i,a[a.count-1-j]==b[b.count-1-j] {j+=1}
            return String(b[i..<(b.count-j)])
        }
        mutating func add(_ s:Step){
            guard steps.count<Watch.most else{return}
            if let was=steps.last {
                // Opening a menu is part of choosing from it, and clicking into a field is part of filling it in.
                if s.act == .menu,was.app==s.app,was.role=="AXMenuBarItem" || was.act == .menu && s.on.hasPrefix(was.on+" > ") {steps.removeLast()}
                else if s.act == .type,was.act == .click,was.app==s.app,was.on==s.on,was.role==s.role {steps.removeLast()}
                else if s.act == .secret,was==s {return}
                else if s.act == .type,was.act == .type,was.app==s.app,was.on==s.on,was.role==s.role,s.value.hasPrefix(was.value) {steps.removeLast()}
            }
            steps.append(s)
        }
    }

    // MARK: The card

    private func show(){
        guard let area=(controller.pill.isVisible ? controller.pill.screen:nil)?.visibleFrame ?? NSScreen.main?.visibleFrame else{return}
        let host=FirstClickHost(rootView:WatchCard(w:self,tint:owner?.signal(.dark) ?? .mint));host.sizingOptions=[]
        let p=NSPanel(contentRect:CGRect(x:area.maxX-292,y:area.maxY-124,width:280,height:112),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.isOpaque=false;p.backgroundColor = .clear;p.hasShadow=true;p.level = .statusBar;p.hidesOnDeactivate=false;p.isMovableByWindowBackground=true
        p.collectionBehavior=[.fullScreenAuxiliary,.canJoinAllSpaces,.stationary,.ignoresCycle];p.contentView=host
        p.orderFrontRegardless();card=p
        if NSWorkspace.shared.isVoiceOverEnabled {NSAccessibility.post(element:NSApp as Any,notification:.announcementRequested,userInfo:[.announcement:"Flick is watching you work",.priority:NSAccessibilityPriorityLevel.high.rawValue])}
    }
}

struct WatchCard:View {
    @ObservedObject var w:Watch
    let tint:Color
    var body:some View {
        let shape=RoundedRectangle(cornerRadius:16,style:.continuous),n=w.steps.count
        VStack(alignment:.leading,spacing:0){
            HStack(alignment:.top,spacing:10){
                Image(systemName:"eye.fill").font(.system(size:13,weight:.semibold)).foregroundStyle(Color(white:0.07)).frame(width:24,height:24).background(tint,in:Circle()).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:3){
                    Text(w.full ? "That’s as much as Flick can hold":"Watching what you do").font(.system(size:15,weight:.semibold)).foregroundStyle(.white)
                    Text(w.steps.last.map{"\(n) step\(n==1 ? "":"s") · \($0.line)"} ?? "Do it the way you usually do. Passwords are skipped.").font(.system(size:13)).foregroundStyle(.white.opacity(0.86)).lineLimit(2).truncationMode(.middle)
                }.accessibilityElement(children:.combine)
            }.padding(.horizontal,14).padding(.top,13)
            Spacer(minLength:0)
            HStack(spacing:0){
                Button("Done"){w.finish()}.buttonStyle(CoachKey(tint:tint)).disabled(n==0).opacity(n==0 ? 0.45:1).accessibilityHint("Flick learns the steps and asks before saving them")
                Spacer(minLength:0)
                Button("Stop and forget"){w.stop()}.buttonStyle(CoachKey(tint:.white.opacity(0.7)))
            }.padding(.horizontal,6).padding(.bottom,7)
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(Color(white:0.1),in:shape)
        .overlay{shape.strokeBorder(.white.opacity(0.18),lineWidth:0.75)}.clipShape(shape)
    }
}
