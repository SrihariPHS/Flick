import SwiftUI
import AppKit
import WebKit

// The little apps make.py writes, each in a window of its own. The page is sealed: it is served from memory, its policy
// lets nothing in from outside, and every way out of the page is refused, so it can neither send nor fetch anything.

final class Made:NSObject,WKURLSchemeHandler,WKNavigationDelegate,WKUIDelegate,NSWindowDelegate {
    static let shared=Made(),scheme="flick-made"
    static let policy="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; form-action 'none'; base-uri 'none'; frame-src 'none'; connect-src 'none'; webrtc 'block'"
    private var windows=[String:NSWindow](),pages=[String:Data]()
    private var sealed:WKContentRuleList?
    /// Each app keeps its own things: its name is its address.
    static func host(_ name:String)->String {name.utf8.map{String(format:"%02x",$0)}.joined()}

    func open(_ name:String,_ path:String,_ said:@escaping(String?)->Void){
        guard let html=try? Data(contentsOf:URL(fileURLWithPath:path)),html.count<2_000_000 else{said("That app is not there.");return}
        let rules="["+["https?","wss?","ftp","file"].map{#"{"trigger":{"url-filter":"^\#($0):"},"action":{"type":"block"}}"#}.joined(separator:",")+"]"
        func ready(){
            let host=Self.host(name);self.pages[host]=html
            if let w=windows[name],let web=w.contentView as? WKWebView {web.reload();w.makeKeyAndOrderFront(nil);NSApp.activate();said(nil);return}
            let c=WKWebViewConfiguration();c.setURLSchemeHandler(self,forURLScheme:Self.scheme);c.userContentController.add(sealed!)
            c.preferences.javaScriptCanOpenWindowsAutomatically=false
            let web=WKWebView(frame:NSRect(x:0,y:0,width:420,height:620),configuration:c);web.navigationDelegate=self;web.uiDelegate=self
            let w=NSWindow(contentRect:web.frame,styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
            w.title=name;w.contentView=web;w.contentMinSize=NSSize(width:320,height:320);w.isReleasedWhenClosed=false;w.delegate=self
            w.center();w.setFrameAutosaveName("made-"+host);windows[name]=w
            web.load(URLRequest(url:URL(string:"\(Self.scheme)://\(host)/")!));w.makeKeyAndOrderFront(nil);NSApp.activate();said(nil)
        }
        if sealed != nil {ready();return}
        // Without the seal there is no window.
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier:"flick-made",encodedContentRuleList:rules){list,_ in
            DispatchQueue.main.async{guard let list else{said("The app could not be sealed off, so it was not opened.");return};self.sealed=list;ready()}
        }
    }
    func window(_ name:String)->NSWindow? {windows[name]}
    func windowWillClose(_ n:Notification){
        guard let w=n.object as? NSWindow else{return}
        (w.contentView as? WKWebView)?.stopLoading();windows=windows.filter{$0.value !== w}
        pages.removeValue(forKey:Self.host(w.title))
    }
    func webView(_ v:WKWebView,start t:WKURLSchemeTask){
        guard let url=t.request.url,url.path=="/" || url.path.isEmpty,let page=pages[url.host() ?? ""],
              let r=HTTPURLResponse(url:url,statusCode:200,httpVersion:"HTTP/1.1",headerFields:["Content-Type":"text/html; charset=utf-8","Content-Security-Policy":Self.policy,"Cache-Control":"no-store"]) else{t.didFailWithError(URLError(.fileDoesNotExist));return}
        t.didReceive(r);t.didReceive(page);t.didFinish()
    }
    func webView(_ v:WKWebView,stop t:WKURLSchemeTask){}
    func webView(_ v:WKWebView,decidePolicyFor a:WKNavigationAction,decisionHandler:@escaping(WKNavigationActionPolicy)->Void){
        let own=a.request.url?.scheme==Self.scheme && a.request.url?.host()==(v.url?.host() ?? a.request.url?.host())
        decisionHandler(own && a.targetFrame?.isMainFrame==true && !a.shouldPerformDownload ? .allow:.cancel)
    }
    func webView(_ v:WKWebView,createWebViewWith c:WKWebViewConfiguration,for a:WKNavigationAction,windowFeatures:WKWindowFeatures)->WKWebView? {nil}
    func webView(_ v:WKWebView,requestMediaCapturePermissionFor o:WKSecurityOrigin,initiatedByFrame f:WKFrameInfo,type:WKMediaCaptureType,decisionHandler:@escaping(WKPermissionDecision)->Void){decisionHandler(.deny)}
}
