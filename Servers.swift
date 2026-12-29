import SwiftUI
import Security

/// Model servers of your own: Ollama, LM Studio, or an address you give.
enum Servers {
    static let usual=[("Ollama","http://127.0.0.1:11434/v1"),("LM Studio","http://127.0.0.1:1234/v1")]
    static var address:String {defaults.string(forKey:"localURL") ?? usual[0].1}
    static func here(_ url:URL)->Bool {["localhost","127.0.0.1","::1","[::1]"].contains(url.host ?? "")}
    /// As typed, made into the address the models live under. Without https only this Mac will do.
    static func clean(_ typed:String)->String? {
        var t=typed.trimmingCharacters(in:.whitespacesAndNewlines)
        if !t.contains("://") {t=(t.hasPrefix("localhost") || t.hasPrefix("127.0.0.1") ? "http://":"https://")+t}
        while t.hasSuffix("/") {t.removeLast()}
        if t.hasSuffix("/chat/completions") {t.removeLast(17)}
        guard let url=URL(string:t),let host=url.host,!host.isEmpty,url.user==nil,url.query==nil,url.scheme=="https" || url.scheme=="http" && here(url) else{return nil}
        return url.path.isEmpty ? t+"/v1":t
    }
    private final class Stay:NSObject,URLSessionTaskDelegate {
        func urlSession(_ s:URLSession,task:URLSessionTask,willPerformHTTPRedirection r:HTTPURLResponse,newRequest:URLRequest,completionHandler:@escaping(URLRequest?)->Void) {completionHandler(nil)}
    }
    /// The models an address offers. Nil if there is no model server.
    static func models(_ address:String)async->[String]? {
        guard let url=URL(string:address+"/models") else{return nil}
        var r=URLRequest(url:url);r.timeoutInterval=here(url) ? 1.5:8
        if let key=key(for:address) {r.setValue("Bearer "+key,forHTTPHeaderField:"Authorization")}
        guard let (data,response)=try? await URLSession(configuration:.ephemeral,delegate:Stay(),delegateQueue:nil).data(for:r),(response as? HTTPURLResponse)?.statusCode==200 else{return nil}
        return read(data)
    }
    static func read(_ data:Data)->[String]? {
        ((try? JSONSerialization.jsonObject(with:data)) as? [String:Any])?["data"].flatMap{$0 as? [[String:Any]]}?.compactMap{$0["id"] as? String}.filter{!$0.contains("embed")}
    }
    // One key for each address, so it can only go to the server it was given for.
    private static func item(_ address:String)->[String:Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"Flick model server",kSecAttrAccount as String:address]
    }
    static func key(for address:String)->String? {
        var q=item(address),found:CFTypeRef?;q[kSecReturnData as String]=true
        guard SecItemCopyMatching(q as CFDictionary,&found)==errSecSuccess,let d=found as? Data else{return nil}
        return String(data:d,encoding:.utf8)
    }
    static func keep(_ key:String,for address:String)->Bool {
        SecItemDelete(item(address) as CFDictionary)
        guard !key.isEmpty else{return true}
        var q=item(address);q[kSecValueData as String]=Data(key.utf8)
        return SecItemAdd(q as CFDictionary,nil)==errSecSuccess
    }
}

struct LocalSettings:View {
    @ObservedObject var a:Agent
    @State private var address=Servers.address
    @State private var typed=""
    @State private var key=""
    @State private var note=""
    @State private var models:[String]?
    @State private var looking=true
    private var custom:Bool {!Servers.usual.contains{$0.1==address}}
    private var about:String {
        if looking {return "Looking for models…"}
        guard let models else{return custom ? "No model server answers there.":"Not running. Open \(Servers.usual.first{$0.1==address}?.0 ?? "it") on this Mac, then press Look again."}
        if models.isEmpty {return "It has no models yet. Download one there first."}
        if a.localModel.hasSuffix("cloud") {return "This one runs on Ollama’s servers, not on this Mac."}
        return "Choose one that can use tools. Small ones make more mistakes."
    }
    var body:some View {
        Group {
            SettingRow(title:"Server",about:custom ? "What you ask and what is on the screen goes to this address.":"Runs on this Mac."){
                Picker("Server",selection:Binding(get:{custom ? "":address},set:{pick($0)})){
                    ForEach(Servers.usual,id:\.1){Text($0.0).tag($0.1)}
                    Text("Other").tag("")
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if custom {
                SettingRow(title:"Address",about:note){
                    HStack(spacing:8){
                        TextField("https://…/v1",text:$typed).textFieldStyle(.roundedBorder).frame(width:190)
                        SecureField(Servers.key(for:address)==nil ? "Key, if needed":"Key saved",text:$key).textFieldStyle(.roundedBorder).frame(width:110)
                        Button("Use"){use()}
                    }
                }
            }
            SettingRow(title:"Model",about:about){
                HStack(spacing:8){
                    if let models,!models.isEmpty {
                        Picker("Model",selection:Binding(get:{a.localModel},set:{a.localModel=$0;a.boot()})){
                            if !models.contains(a.localModel) {Text("Choose").tag(a.localModel)}
                            ForEach(models,id:\.self){Text($0).tag($0)}
                        }.labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    Button("Look again"){Task{await look()}}.disabled(looking)
                }
            }
        }.task(id:address){typed=custom ? address:"";await look()}
    }
    private func pick(_ to:String){
        note=""
        if to.isEmpty {address="";models=nil;return}
        address=to;defaults.set(to,forKey:"localURL");a.localModel="";a.boot()
    }
    private func use(){
        guard let to=Servers.clean(typed) else{note="Another computer needs an address that starts with https://.";return}
        if !key.isEmpty,!Servers.keep(key.trimmingCharacters(in:.whitespacesAndNewlines),for:to) {note="Couldn’t save the key in your keychain.";return}
        key="";note="";defaults.set(to,forKey:"localURL");a.localModel="";a.boot()
        if address==to {Task{await look()}} else {address=to}
    }
    private func look()async {
        guard !address.isEmpty else{models=nil;looking=false;return}
        looking=true;let asked=address,found=await Servers.models(asked)
        guard asked==address else{return}
        models=found;looking=false
        if a.localModel.isEmpty,let first=found?.first {a.localModel=first;a.boot()}
    }
}
