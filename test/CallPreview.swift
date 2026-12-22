import SwiftUI
@main struct CallPreview {
    @MainActor static func main() throws {
        _=NSApplication.shared
        // Only send test events to this process. Never type into the front app.
        NSApp.finishLaunching()
        var times=[Double](),sent=0.0
        let token=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.keyUp,.scrollWheel]) { e in
            if e.type != .keyUp {times.append((ProcessInfo.processInfo.systemUptime-sent)*1000)}
            return nil
        }!
        let pid=ProcessInfo.processInfo.processIdentifier
        for n in 0..<20 {
            sent=ProcessInfo.processInfo.systemUptime
            if n%2==0 {
                let (down,up)=Quick.navigationEvents("cmd+f")!
                down.postToPid(pid);up.postToPid(pid)
            } else {
                let wheel=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:-500,wheel2:0,wheel3:0)!
                wheel.postToPid(pid)
            }
            let end=Date()+0.08
            while Date()<end,let e=NSApp.nextEvent(matching:.any,until:end,inMode:.default,dequeue:true) {NSApp.sendEvent(e)}
        }
        NSEvent.removeMonitor(token)
        print("Navigation events received",times.count,"latency ms",times.sorted())
        precondition(times.count==20)
        let a=Agent()
        a.conversation=true;a.listening=true;a.pillVisible=true
        a.showReply("Ready.")
        precondition(a.replyText=="Ready." && a.listening)
        a.replyText="The round started with no bots and 3,000 chips."
        for dark in [true,false] {
            let scheme:ColorScheme=dark ? .dark:.light
            let preview=VStack(spacing:12){
                Welcome(a:a,step:1,access:false,mic:.denied).frame(width:650,height:550)
                FlickCell(a:a,flock:controller.flock,open:true)
                CallSettings(a:a).frame(width:540,height:610)
            }.padding(20).background(dark ? Color(white:0.12):Color(white:0.95)).environment(\.colorScheme,scheme)
            let window=NSWindow(contentRect:NSRect(x:0,y:0,width:700,height:1400),styleMask:[.borderless],backing:.buffered,defer:false)
            window.appearance=NSAppearance(named:dark ? .darkAqua:.aqua)
            let host=NSHostingView(rootView:preview)
            window.contentView=host
            window.setFrameOrigin(NSPoint(x:-8000,y:-8000))
            window.orderBack(nil)
            RunLoop.main.run(until:Date()+0.55)
            host.layoutSubtreeIfNeeded()
            let bitmap=host.bitmapImageRepForCachingDisplay(in:host.bounds)!
            host.cacheDisplay(in:host.bounds,to:bitmap)
            let primary=NSScreen.screens.first!
            Aim.shared.spotlight(CGPoint(x:-7800,y:primary.frame.maxY+7800))
            RunLoop.main.run(until:Date()+0.45)
            if let overlay=NSApp.windows.first(where:{$0.isVisible && $0.frame.width==64 && $0.ignoresMouseEvents}),let layer=overlay.contentView?.layer {
                let picture=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:192,pixelsHigh:192,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
                let cg=NSGraphicsContext(bitmapImageRep:picture)!.cgContext
                cg.setFillColor((dark ? NSColor.black:NSColor.white).cgColor);cg.fill(CGRect(x:0,y:0,width:192,height:192))
                cg.translateBy(x:32,y:32);cg.scaleBy(x:2,y:2);layer.render(in:cg)
                try picture.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/flick-spot-\(dark).png"))
            }
            Aim.shared.dismiss()
            window.orderOut(nil)
            try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:"/tmp/flick-preview-\(dark).png"))
        }
    }
}
