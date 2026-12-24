import AppKit

// Plays a Nook that is opened with a nook:// link: writes down what it was asked, and joins Flick if it is told to.
final class Nook:NSObject,NSApplicationDelegate {
    let folder=Bundle.main.bundleURL.deletingLastPathComponent()
    func application(_ app:NSApplication,open urls:[URL]){
        let old=(try? String(contentsOf:folder.appendingPathComponent("heard"),encoding:.utf8)) ?? ""
        try? (old+urls.map(\.absoluteString).joined(separator:"\n")+"\n").write(to:folder.appendingPathComponent("heard"),atomically:true,encoding:.utf8)
        if FileManager.default.fileExists(atPath:folder.appendingPathComponent("joins").path) {join(5)}
    }
    func join(_ tries:Int){
        var address=sockaddr_un();address.sun_family=sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of:&address.sun_path){raw in for (i,b) in folder.appendingPathComponent("s").path.utf8.enumerated(){raw[i]=b}}
        let fd=socket(AF_UNIX,SOCK_STREAM,0)
        let ok=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){connect(fd,$0,socklen_t(MemoryLayout<sockaddr_un>.size))}}
        if ok != 0,tries>0 {close(fd);DispatchQueue.main.asyncAfter(deadline:.now()+0.3){self.join(tries-1)}}
    }
}
let nook=Nook();NSApplication.shared.delegate=nook;NSApplication.shared.setActivationPolicy(.prohibited)
// Never left behind.
DispatchQueue.main.asyncAfter(deadline:.now()+20){exit(0)}
NSApplication.shared.run()
