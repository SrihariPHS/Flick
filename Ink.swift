import AppKit

struct InkPlan:Decodable {
    let pid:Int32
    let title:String
    let rect:[Double]
    let strokes:[[[Double]]]
    func paths()->[[CGPoint]]? {
        guard rect.count==4,rect.allSatisfy({$0.isFinite && abs($0)<100000}),rect[2]>=350,rect[3]>=350,!strokes.isEmpty,strokes.count<=32,strokes.reduce(0,{$0+$1.count})<=400 else{return nil}
        var result=[[CGPoint]](),count=0
        for line in strokes {
            guard (2...64).contains(line.count) else{return nil}
            var path=[CGPoint]()
            for pair in line {
                guard pair.count==2,(70...rect[2]-70).contains(pair[0]),(110...rect[3]-110).contains(pair[1]) else{return nil}
                let end=CGPoint(x:rect[0]+pair[0],y:rect[1]+pair[1])
                if let start=path.last {
                    let dx=end.x-start.x,dy=end.y-start.y
                    let n=max(1,Int(ceil(hypot(dx,dy)/7)))
                    guard count+n<=2000 else{return nil}
                    for i in 1...n {path.append(CGPoint(x:start.x+dx*Double(i)/Double(n),y:start.y+dy*Double(i)/Double(n)))}
                    count+=n
                } else {path.append(end)}
            }
            result.append(path)
        }
        return result
    }
    func current()->Bool {
        guard let app=NSWorkspace.shared.frontmostApplication,app.bundleIdentifier=="com.apple.freeform",app.processIdentifier==pid else{return false}
        let ax=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax,0.2)
        var window:CFTypeRef?,name:CFTypeRef?
        guard AXUIElementCopyAttributeValue(ax,kAXFocusedWindowAttribute as CFString,&window) == .success,let window,
              AXUIElementCopyAttributeValue(window as! AXUIElement,kAXTitleAttribute as CFString,&name) == .success,name as? String==title else{return false}
        let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]]
        guard let row=rows?.first(where:{$0["kCGWindowLayer"] as? Int==0}),row["kCGWindowOwnerPID"] as? Int32==pid,
              let box=row["kCGWindowBounds"] as? NSDictionary,let r=CGRect(dictionaryRepresentation:box) else{return false}
        return [r.minX,r.minY,r.width,r.height]==rect
    }
    func draw(active:@escaping ()->Bool,done:@escaping (Int)->Void){
        guard AXIsProcessTrusted(),let lines=paths(),current() else{done(0);return}
        var line=0,index=0,last:CGPoint?
        func post(_ type:CGEventType,_ point:CGPoint){
            let e=CGEvent(mouseEventSource:nil,mouseType:type,mouseCursorPosition:point,mouseButton:.left)
            e?.setIntegerValueField(.mouseEventClickState,value:1)
            e?.post(tap:.cghidEventTap)
        }
        func step(){
            guard active(),NSWorkspace.shared.frontmostApplication?.processIdentifier==pid,
                  (index % 6 != 0 || current()),(index != 0 || !CGEventSource.buttonState(.hidSystemState,button:.left)),
                  CGEventSource.secondsSinceLastEventType(.hidSystemState,eventType:.mouseMoved)>0.06 else{
                if let last {post(.leftMouseUp,last)}
                done(line);return
            }
            let path=lines[line],pt=path[index]
            if index==0 {post(.mouseMoved,pt)}
            post(index==0 ? .leftMouseDown:.leftMouseDragged,pt)
            last=pt;index+=1
            if index==path.count {
                post(.leftMouseUp,pt);last=nil;index=0;line+=1
                if line==lines.count {done(line);return}
            }
            DispatchQueue.main.asyncAfter(deadline:.now()+(index==0 ? 0.09:(index==1 ? 0.055:0.008))){step()}
        }
        step()
    }
}

/// Paths arrive one by one while the model is still writing. Each is drawn as soon as it lands.
final class InkStream {
    let pid:Int32,title:String,rect:[Double]
    private var waiting=[[[Double]]](),drawing=false,drawn=0,total:Int?,stopped=false
    init(pid:Int32,title:String,rect:[Double]){self.pid=pid;self.title=title;self.rect=rect}
    func add(_ line:[[Double]],active:@escaping ()->Bool,report:@escaping (Int)->Void){
        guard !stopped else{return}
        waiting.append(line);next(active,report)
    }
    func finish(_ count:Int,report:@escaping (Int)->Void){
        total=count
        if !drawing && (waiting.isEmpty || stopped) {stopped=true;report(drawn)}
    }
    private func next(_ active:@escaping ()->Bool,_ report:@escaping (Int)->Void){
        guard !drawing,!stopped,!waiting.isEmpty else{return}
        drawing=true
        InkPlan(pid:pid,title:title,rect:rect,strokes:[waiting.removeFirst()]).draw(active:active){[self] done in
            drawing=false
            // A path that could not be drawn ends the drawing, so nothing lands out of place.
            if done==0 {stopped=true;waiting=[];if total != nil {report(drawn)};return}
            drawn+=done
            if let total,waiting.isEmpty,drawn>=total {stopped=true;report(drawn);return}
            next(active,report)
        }
    }
}
