import AppKit

// A short-lived guard for one MCP step. Only the first step may activate a window.
let args=CommandLine.arguments
guard args.count==3 else{exit(2)}
let target=args[1].lowercased(),expected=args[2]
let workspace=NSWorkspace.shared
let candidates=workspace.runningApplications.filter{ app in
    [app.localizedName,app.bundleIdentifier,app.bundleURL?.deletingPathExtension().lastPathComponent,String(app.processIdentifier)].compactMap{$0?.lowercased()}.contains(target)
}
guard candidates.count==1,let app=candidates.first else{exit(3)}
let pid=app.processIdentifier
func visible()->String? {
    guard workspace.frontmostApplication?.processIdentifier==pid,!app.isHidden,
          let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] else{return nil}
    for row in rows where row[kCGWindowLayer as String] as? Int==0 {
        guard let bounds=row[kCGWindowBounds as String] as? NSDictionary,let rect=CGRect(dictionaryRepresentation:bounds),
          rect.width>40,rect.height>40,(row[kCGWindowAlpha as String] as? Double ?? 1)>0,
          NSScreen.screens.contains(where:{screen in
              guard let n=screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else{return false}
              return CGDisplayBounds(n.uint32Value).intersects(rect)
          }) else{continue}
        guard row[kCGWindowOwnerPID as String] as? Int32==pid,let number=row[kCGWindowNumber as String] as? Int else{return nil}
        return "\(pid)/\(number)"
    }
    return nil
}
// Observation must never bring a background app to the front.
if expected == "observe" {
    guard let id=visible() else{exit(4)}
    print(id);exit(0)
}
// Report the app's own front window after an action, or that it has none left.
if expected == "now" {
    if let id=visible(){print(id);exit(0)}
    let rows=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] ?? []
    guard workspace.frontmostApplication?.processIdentifier==pid,
          !rows.contains(where:{$0[kCGWindowOwnerPID as String] as? Int32==pid && $0[kCGWindowLayer as String] as? Int==0}) else{exit(4)}
    print("\(pid)/none");exit(0)
}
if expected != "-" {
    guard visible()==expected else{exit(4)}
    print(expected);exit(0)
}
if let id=visible(){print(id);exit(0)}
app.unhide()
app.activate(options:[])
RunLoop.current.run(until:Date().addingTimeInterval(0.08))
if visible()==nil && AXIsProcessTrusted(){
    let root=AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(root,0.2)
    var raw:CFTypeRef?
    if AXUIElementCopyAttributeValue(root,kAXWindowsAttribute as CFString,&raw) == .success,
       let windows=raw as? [AXUIElement],let window=windows.first {
        AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
        AXUIElementPerformAction(window,kAXRaiseAction as CFString)
    }
}
for _ in 0..<35 {
    RunLoop.current.run(until:Date().addingTimeInterval(0.045))
    if let id=visible(){
        RunLoop.current.run(until:Date().addingTimeInterval(0.12))
        guard visible()==id else{exit(4)}
        print(id);exit(0)
    }
}
exit(5)
