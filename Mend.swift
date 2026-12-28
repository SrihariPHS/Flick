import AppKit
import CoreAudio

// Sound devices, and asking an app to quit, for mend.py. macOS has no command for either. Prints one line of JSON.
func say(_ d:[String:Any],_ code:Int32=0)->Never {
    if let data=try? JSONSerialization.data(withJSONObject:d,options:[.sortedKeys]) {print(String(decoding:data,as:UTF8.self))}
    exit(code)
}
let system=AudioObjectID(kAudioObjectSystemObject)
func address(_ what:AudioObjectPropertySelector,_ scope:AudioObjectPropertyScope=kAudioObjectPropertyScopeGlobal,_ element:UInt32=0)->AudioObjectPropertyAddress {
    AudioObjectPropertyAddress(mSelector:what,mScope:scope,mElement:element)
}
func read<T:BitwiseCopyable>(_ id:AudioObjectID,_ a:AudioObjectPropertyAddress,_ start:T)->T? {
    var a=a,value=start,size=UInt32(MemoryLayout<T>.size)
    guard AudioObjectHasProperty(id,&a),AudioObjectGetPropertyData(id,&a,0,nil,&size,&value)==noErr else{return nil}
    return value
}
func write<T:BitwiseCopyable>(_ id:AudioObjectID,_ a:AudioObjectPropertyAddress,_ value:T)->Bool {
    var a=a,value=value,can=DarwinBoolean(false)
    guard AudioObjectHasProperty(id,&a),AudioObjectIsPropertySettable(id,&a,&can)==noErr,can.boolValue else{return false}
    return AudioObjectSetPropertyData(id,&a,0,nil,UInt32(MemoryLayout<T>.size),&value)==noErr
}
func name(_ id:AudioObjectID)->String {
    var a=address(kAudioObjectPropertyName),size=UInt32(MemoryLayout<CFString?>.size),s:Unmanaged<CFString>?
    guard AudioObjectGetPropertyData(id,&a,0,nil,&size,&s)==noErr,let s else{return ""}
    return s.takeRetainedValue() as String
}
func channels(_ id:AudioObjectID,_ scope:AudioObjectPropertyScope)->Int {
    var a=address(kAudioDevicePropertyStreamConfiguration,scope),size:UInt32=0
    guard AudioObjectGetPropertyDataSize(id,&a,0,nil,&size)==noErr,size>0 else{return 0}
    let raw=UnsafeMutableRawPointer.allocate(byteCount:Int(size),alignment:16);defer{raw.deallocate()}
    guard AudioObjectGetPropertyData(id,&a,0,nil,&size,raw)==noErr else{return 0}
    return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to:AudioBufferList.self)).reduce(0){$0+Int($1.mNumberChannels)}
}
/// Some devices have one volume, others one for each channel.
func volume(_ id:AudioObjectID,_ scope:AudioObjectPropertyScope)->Float? {
    if let v=read(id,address(kAudioDevicePropertyVolumeScalar,scope),Float(0)) {return v}
    let each=(1...2).compactMap{read(id,address(kAudioDevicePropertyVolumeScalar,scope,UInt32($0)),Float(0))}
    return each.isEmpty ? nil:each.max()
}
func setVolume(_ id:AudioObjectID,_ scope:AudioObjectPropertyScope,_ v:Float)->Bool {
    if write(id,address(kAudioDevicePropertyVolumeScalar,scope),v) {return true}
    return (1...2).map{write(id,address(kAudioDevicePropertyVolumeScalar,scope,UInt32($0)),v)}.contains(true)
}
let output=kAudioObjectPropertyScopeOutput,input=kAudioObjectPropertyScopeInput
func devices()->[AudioObjectID] {
    var a=address(kAudioHardwarePropertyDevices),size:UInt32=0
    guard AudioObjectGetPropertyDataSize(system,&a,0,nil,&size)==noErr else{return []}
    var ids=[AudioObjectID](repeating:0,count:Int(size)/MemoryLayout<AudioObjectID>.size)
    return AudioObjectGetPropertyData(system,&a,0,nil,&size,&ids)==noErr ? ids:[]
}
func current(_ out:Bool)->AudioObjectID {read(system,address(out ? kAudioHardwarePropertyDefaultOutputDevice:kAudioHardwarePropertyDefaultInputDevice),AudioObjectID(0)) ?? 0}
func kind(_ id:AudioObjectID)->String {
    switch read(id,address(kAudioDevicePropertyTransportType),UInt32(0)) ?? 0 {
    case kAudioDeviceTransportTypeBuiltIn:"builtin"
    case kAudioDeviceTransportTypeBluetooth,kAudioDeviceTransportTypeBluetoothLE:"bluetooth"
    case kAudioDeviceTransportTypeUSB:"usb"
    case kAudioDeviceTransportTypeVirtual:"virtual"
    case kAudioDeviceTransportTypeAggregate,kAudioDeviceTransportTypeAutoAggregate:"aggregate"
    case kAudioDeviceTransportTypeHDMI,kAudioDeviceTransportTypeDisplayPort:"display"
    case kAudioDeviceTransportTypeAirPlay:"airplay"
    default:"other"
    }
}
/// Only a real app with a window or a Dock icon, matched by its whole name.
func apps(_ wanted:String)->[NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter{a in
        a.activationPolicy != .prohibited && [a.localizedName,a.bundleIdentifier,a.bundleURL?.deletingPathExtension().lastPathComponent].compactMap{$0?.lowercased()}.contains(wanted.lowercased())
    }
}
func symbol(_ library:String,_ name:String)->UnsafeMutableRawPointer? {dlopen(library,RTLD_NOW).flatMap{dlsym($0,name)}}
let args=Array(CommandLine.arguments.dropFirst()),what=args.count>1 ? args[1]:""
switch args.first {
case "audio":
    let list:[[String:Any]]=devices().map{id in
        let o=channels(id,output)>0,i=channels(id,input)>0
        var d:[String:Any]=["id":Int(id),"name":name(id),"transport":kind(id),"output":o,"input":i]
        if o,let v=volume(id,output) {d["volume"]=Double(v)}
        if o,let m=read(id,address(kAudioDevicePropertyMute,output),UInt32(0)) {d["muted"]=m==1}
        if i,let v=volume(id,input) {d["inputVolume"]=Double(v)}
        return d
    }
    say(["devices":list,"output":Int(current(true)),"input":Int(current(false))])
case "output","input":
    let out=args[0]=="output"
    let found=devices().filter{name($0)==what && channels($0,out ? output:input)>0}
    guard found.count==1 else{say(["error":found.isEmpty ? "no such device":"two devices share that name"],1)}
    let ok=write(system,address(out ? kAudioHardwarePropertyDefaultOutputDevice:kAudioHardwarePropertyDefaultInputDevice),found[0])
    say(["set":ok],ok ? 0:1)
case "mute":
    let ok=write(current(true),address(kAudioDevicePropertyMute,output),UInt32(what=="on" ? 1:0));say(["set":ok],ok ? 0:1)
case "volume","level":
    guard let n=Int(what),(0...100).contains(n) else{say(["error":"0 to 100"],2)}
    let out=args[0]=="volume",ok=setVolume(current(out),out ? output:input,Float(n)/100);say(["set":ok],ok ? 0:1)
case "running":
    let found=apps(what);say(["running":!found.isEmpty,"pid":Int(found.first?.processIdentifier ?? 0)])
case "quit":
    let found=apps(what);guard !found.isEmpty else{say(["error":"not running"],1)}
    // The polite request, which lets it ask about unsaved work. Never forced.
    for a in found {a.terminate()}
    let end=Date().addingTimeInterval(8)
    while Date()<end,!apps(what).isEmpty {RunLoop.current.run(until:Date().addingTimeInterval(0.1))}
    let left = !apps(what).isEmpty
    say(left ? ["error":"still open, it may be asking about unsaved work"]:["quit":true],left ? 1:0)
case "dark":
    // The switch behind Settings → Appearance. There is no public one.
    guard let get=symbol("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight","SLSGetAppearanceThemeLegacy"),
          let set=symbol("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight","SLSSetAppearanceThemeLegacy") else{say(["error":"unknown"],2)}
    if what=="on" || what=="off" {unsafeBitCast(set,to:(@convention(c)(Bool)->Void).self)(what=="on");say(["set":true])}
    say(["is":unsafeBitCast(get,to:(@convention(c)()->Bool).self)()])
case "brightness":
    let place="/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"
    guard let get=symbol(place,"DisplayServicesGetBrightness"),let set=symbol(place,"DisplayServicesSetBrightness") else{say(["error":"unknown"],2)}
    let screen=CGMainDisplayID();var level:Float = -1
    if let n=Int(what),(0...100).contains(n) {let ok=unsafeBitCast(set,to:(@convention(c)(UInt32,Float)->Int32).self)(screen,Float(n)/100)==0;say(["set":ok],ok ? 0:1)}
    let ok=unsafeBitCast(get,to:(@convention(c)(UInt32,UnsafeMutablePointer<Float>)->Int32).self)(screen,&level)==0 && level>=0
    say(ok ? ["is":Int((level*100).rounded())]:["error":"this screen has its own buttons"],ok ? 0:1)
default:say(["error":"unknown"],2)
}
