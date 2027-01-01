import Foundation

// Plays Nook: joins Flick's socket, sends what Nook sends and checks what comes back.
setbuf(stdout,nil)
let path=ProcessInfo.processInfo.environment["FLICK_NOTCH_SOCKET"]!,old=ProcessInfo.processInfo.environment["LINK_MODE"]=="old"
var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
withUnsafeMutableBytes(of:&address.sun_path){raw in for (i,b) in path.utf8.enumerated(){raw[i]=b}}
let fd=socket(AF_UNIX,SOCK_STREAM,0)
let joined=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
guard joined==0 else{print("FAIL  could not join");exit(1)}
var wait=timeval(tv_sec:4,tv_usec:0);setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&wait,socklen_t(MemoryLayout<timeval>.size))
var buffer=Data(),state=[String:Any](),bad=0
func say(_ d:[String:Any]){let b=try! JSONSerialization.data(withJSONObject:d)+Data([10]);b.withUnsafeBytes{_=write(fd,$0.baseAddress!,b.count)}}
func line()->[String:Any]? {
    while true {
        if let end=buffer.firstIndex(of:10) {
            let l=Data(buffer[buffer.startIndex..<end]);buffer=Data(buffer[buffer.index(after:end)...])
            return try? JSONSerialization.jsonObject(with:l) as? [String:Any]
        }
        var bytes=[UInt8](repeating:0,count:65536);let n=read(fd,&bytes,bytes.count)
        if n<=0 {return nil}
        buffer.append(contentsOf:bytes[0..<n])
    }
}
func until(_ name:String,_ ok:([String:Any])->Bool){
    if ok(state) {print("  ok  ",name);return}
    let end=Date()+4
    while Date()<end,let d=line() {if let s=d["state"] as? [String:Any] {state=s;if ok(s) {print("  ok  ",name);return}}}
    print("FAIL  ",name,state["title"] ?? "",state["row"] ?? "");bad+=1
}
func text(_ k:String)->String {state[k] as? String ?? ""}
func row()->[[String:Any]] {state["row"] as? [[String:Any]] ?? []}
guard line()?["hello"] as? String=="flick" else{print("FAIL  no hello");exit(1)}
if old {
    until("an older Nook gets what it always has"){$0["phase"] != nil && $0["ready"] as? Bool==true}
    if state["title"] != nil {print("FAIL  it was sent more than it knows");bad+=1}
    say(["do":"draft","text":"hi","number":1]);until("and its words arrive"){$0["draftNumber"] as? Int==1}
    exit(bad==0 ? 0:1)
}
say(["do":"hello","version":2])
until("the pill's own words"){$0["title"] as? String=="Ready" && ($0["row"] as? [Any])?.count==1}
say(["do":"submit","text":"begin","number":1])
say(["do":"draft","text":"begin","number":2]);until("working"){$0["title"] as? String=="Working…" && $0["busy"] as? Bool==true}
say(["do":"steps"]);until("its steps, once asked for"){($0["steps"] as? [String])?.last=="Moved 3 files"}
say(["do":"submit","text":"and empty the bin","number":3]);until("words for a busy Flick wait"){$0["note"] as? String=="Added · this is next" && $0["draft"] as? String==""}
say(["do":"add"]);until("a second Flick, open"){($0["row"] as? [Any])?.count==2 && $0["busy"] as? Bool==false}
let first=row()[0]["id"] as! String,second=row()[1]["id"] as! String
until("the first works on beside it"){_ in row()[0]["working"] as? Bool==true && row()[0]["open"] as? Bool==false}
say(["do":"close","id":"nobody"]);say(["do":"turn","id":first]);until("back to the first"){$0["busy"] as? Bool==true}
say(["do":"draft","text":"ask","number":4]);until("a permission"){$0["title"] as? String=="Needs your OK" && $0["access"] as? String=="Let Flick use Mail?" && $0["accessLines"] as? [String]==["To Sarah"]}
if state["lasting"] as? Bool != false {print("FAIL  claims this answer is kept");bad+=1}
say(["do":"answer","key":"6","allow":true]);usleep(300_000);say(["do":"behindNext","on":true]);until("an answer to another question does nothing"){$0["behindNext"] as? Bool==true && $0["access"] as? String != ""}
say(["do":"close","id":second]);until("the other one closed"){($0["row"] as? [Any])?.count==1}
say(["do":"close","id":first]);usleep(200_000);say(["do":"behindNext","on":false]);until("the last one can't be"){$0["behindNext"] as? Bool==false && ($0["row"] as? [Any])?.count==1}
exit(bad==0 ? 0:1)
