import SwiftUI
/// Opens every Settings page with every AI and model, and checks that no control or row is pushed out of the window.
///   settings-test.sh [DIR]     also saves a picture of each
@main struct SettingsTest {
    @MainActor static func main() {
        _=NSApplication.shared
        let out=CommandLine.arguments.dropFirst().first;var bad=0
        let a=Agent();a.claude=true
        func look(_ name:String) {
            let size=NSSize(width:SettingsPanel.size.width+SettingsPanel.margin*2,height:SettingsPanel.size.height+SettingsPanel.margin*2)
            let window=NSWindow(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless],backing:.buffered,defer:false)
            window.appearance=NSAppearance(named:.darkAqua)
            let host=NSHostingView(rootView:SettingsView(a:a).background(Color(white:0.15)).environment(\.colorScheme,.dark))
            window.contentView=host;window.setFrameOrigin(NSPoint(x:-8000,y:-8000));window.orderBack(nil)
            RunLoop.main.run(until:Date()+0.5);host.layoutSubtreeIfNeeded()
            // The page lies between the line beside the tabs and the right edge.
            let page=NSRect(x:SettingsPanel.margin+168+22,y:-1e5,width:SettingsPanel.size.width-168-22-18+1,height:2e5)
            var seen=0,out_=[String]()
            func walk(_ v:NSView) {
                if let c=v as? NSControl,!(v is NSScroller),!v.isHiddenOrHasHiddenAncestor,v.bounds.width>1 {
                    seen+=1;let r=v.convert(v.bounds,to:host)
                    if r.minX<page.minX-3 || r.maxX>page.maxX+3 {out_.append("\(type(of:c)) \(Int(r.minX))…\(Int(r.maxX))")}
                }
                // A row squeezed to nothing makes a page as tall as its words are many.
                if let s=v as? NSScrollView,let d=s.documentView,d.frame.height>2600 {out_.append("page \(Int(d.frame.height)) tall")}
                v.subviews.forEach(walk)
            }
            walk(host)
            if let out,let b=host.bitmapImageRepForCachingDisplay(in:host.bounds) {
                host.cacheDisplay(in:host.bounds,to:b);try? b.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:out+"/"+name.replacingOccurrences(of:" ",with:"-")+".png"))
            }
            window.orderOut(nil)
            print(out_.isEmpty ? "  ok  ":"FAIL  ",name,"\(seen) controls",out_.joined(separator:", "));if !out_.isEmpty {bad+=1}
        }
        a.settingsTab = .model
        for m in Model.claude {a.claudeModel=m.id;look("AI Claude "+m.name)}
        a.claude=false;look("AI Codex")
        a.local=true;for (name,to) in [("OpenCode",Servers.openCode),("My own",Servers.usual[0].1)] {defaults.set(to,forKey:"localURL");look("AI "+name)}
        a.local=false;a.claude=true
        for t in SettingsTab.allCases where t != .model {a.settingsTab=t;look(t.rawValue)}
        print(bad==0 ? "Settings fit":"\(bad) pages are cut off");exit(bad==0 ? 0:1)
    }
}
