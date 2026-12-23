import AppKit
/// A window to follow: a long list of buttons on the left, and a made-up map on the right that nothing describes.
final class Map:NSView {
    var at=CGPoint(x:300,y:300),zoom:CGFloat=1
    override var isFlipped:Bool {true}
    override func isAccessibilityElement()->Bool {true}
    override func accessibilityRole()->NSAccessibility.Role? {.image}
    override func accessibilityLabel()->String? {"Map"}
    override func draw(_ r:NSRect){
        NSColor(srgbRed:0.88,green:0.93,blue:0.86,alpha:1).setFill();r.fill()
        let t=NSAffineTransform();t.scale(by:zoom);t.translateX(by:-at.x,yBy:-at.y);t.concat()
        var seed:UInt64=7
        func next(_ n:CGFloat)->CGFloat {seed=seed &* 6364136223846793005 &+ 1442695040888963407;return CGFloat(seed>>40).truncatingRemainder(dividingBy:n)}
        for i in 0..<240 {
            NSColor(hue:next(100)/100,saturation:0.35,brightness:0.55+next(40)/100,alpha:1).setFill()
            let b=NSRect(x:next(1600),y:next(1400),width:12+next(90),height:12+next(70))
            if i%3==0 {NSBezierPath(ovalIn:b).fill()} else {b.fill()}
        }
        NSColor.white.setStroke()
        for _ in 0..<26 {let p=NSBezierPath();p.lineWidth=5;p.move(to:NSPoint(x:next(1600),y:next(1400)));p.line(to:NSPoint(x:next(1600),y:next(1400)));p.stroke()}
    }
}
final class List:NSView {override var isFlipped:Bool {true}}
let app=NSApplication.shared;app.setActivationPolicy(.accessory)
let window=NSWindow(contentRect:NSRect(x:120,y:160,width:900,height:560),styleMask:[.titled,.closable],backing:.buffered,defer:false)
window.title="Follow fixture"
let scroll=NSScrollView(frame:NSRect(x:0,y:0,width:300,height:560)),list=List(frame:NSRect(x:0,y:0,width:280,height:2400))
for i in 0..<60 {let b=NSButton(title:"Row \(i)",target:nil,action:nil);b.frame=NSRect(x:20,y:10+CGFloat(i)*40,width:180,height:30);list.addSubview(b)}
scroll.documentView=list;scroll.hasVerticalScroller=true
let map=Map(frame:NSRect(x:300,y:0,width:600,height:560))
window.contentView!.addSubview(scroll);window.contentView!.addSubview(map)
let cover=NSWindow(contentRect:NSRect(x:0,y:0,width:10,height:10),styleMask:[.titled],backing:.buffered,defer:false);cover.isReleasedWhenClosed=false;window.isReleasedWhenClosed=false
window.level = .normal;window.orderFrontRegardless()
func corner(_ v:NSView)->String {let s=window.convertToScreen(v.convert(v.bounds,to:nil));return "\(s.minX) \(NSScreen.screens[0].frame.maxY-s.maxY)"}
setvbuf(stdout,nil,_IOLBF,0)
DispatchQueue.global().async {
    while let line=readLine() {
        let w=line.split(separator:" ").map(String.init),n=w.dropFirst().compactMap{Double($0)}.map{CGFloat($0)}
        DispatchQueue.main.async {
            switch w[0] {
            case "scroll":scroll.contentView.scroll(to:NSPoint(x:0,y:n[0]));scroll.reflectScrolledClipView(scroll.contentView)
            case "pan":map.at.x+=n[0];map.at.y+=n[1];map.needsDisplay=true
            case "zoom":let c=CGPoint(x:300,y:280);map.at.x+=c.x/map.zoom-c.x/n[0];map.at.y+=c.y/map.zoom-c.y/n[0];map.zoom=n[0];map.needsDisplay=true
            case "move":window.setFrameOrigin(NSPoint(x:window.frame.minX+n[0],y:window.frame.minY+n[1]))
            case "relabel":for v in list.subviews {(v as? NSButton)?.title="Other"}
            case "renew":
                for (i,v) in Array(list.subviews).enumerated() {let b=NSButton(title:"Row \(i)",target:nil,action:nil);b.frame=v.frame;v.removeFromSuperview();list.addSubview(b)}
            case "cover":cover.setFrame(window.frame,display:true);cover.orderFrontRegardless()
            case "uncover":cover.orderOut(nil)
            case "close":window.close()
            case "quit":exit(0)
            default:break
            }
            window.displayIfNeeded()
            print("ok",corner(list.subviews[5]),corner(map),map.at.x,map.at.y,map.zoom)
        }
    }
    exit(0)
}
app.run()
