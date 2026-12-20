import Foundation
import CoreAudio
import AudioToolbox

struct OutputVolume {
    enum Action:Equatable {case read, set(Int), move(Int)}
    static func parse(_ input:String)->Action? {
        var s=input.lowercased().trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:"!?.,")))
        s=s.replacingOccurrences(of:#"^(?:(?:hey flick|okay|ok|please|can you|could you)[ ,]+)+"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#"\b(?:my|the|mac[’']?s?|system|output|speaker|computer) +"#,with:"",options:.regularExpression)
            .replacingOccurrences(of:#" (?:percent|per cent)"#,with:"%",options:.regularExpression)
            .replacingOccurrences(of:" please$",with:"",options:.regularExpression)
        if ["what is volume","what’s volume","what's volume","check volume","how loud is it","current volume"].contains(s){return .read}
        let words=s.split(separator:" ").map(String.init)
        let n=words.last.flatMap{Int($0.hasSuffix("%") ? String($0.dropLast()):$0)}
        let prefix=n == nil ? s:words.dropLast().joined(separator:" ")
        if let n,!(0...100).contains(n){return nil}
        if let n,["volume","volume to","set volume","set volume to","turn volume to","increase volume to","decrease volume to","raise volume to","lower volume to","turn volume up to","turn volume down to"].contains(prefix){return .set(n)}
        if ["max volume","maximum volume","set volume to max","turn volume all the way up"].contains(s){return .set(100)}
        let verb=prefix.hasSuffix(" by") ? String(prefix.dropLast(3)):prefix
        if n==nil && verb != prefix{return nil}
        if ["increase volume","raise volume","turn up volume","turn volume up","volume up"].contains(verb){return .move(n ?? 10)}
        if ["decrease volume","lower volume","turn down volume","turn volume down","volume down","reduce volume"].contains(verb){return .move(-(n ?? 10))}
        return nil
    }
    static func device()->AudioDeviceID? {
        var a=AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,mScope:kAudioObjectPropertyScopeGlobal,mElement:0)
        var id:UInt32=0,n:UInt32=4
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject),&a,0,nil,&n,&id)==0,id != 0 else{return nil}
        return id
    }
    static func run(_ action:Action)->(String,Bool){
        let unavailable=("I couldn’t read the current Mac output volume.",false)
        guard let id=device() else{return unavailable}
        var a=AudioObjectPropertyAddress(mSelector:kAudioHardwareServiceDeviceProperty_VirtualMainVolume,mScope:kAudioDevicePropertyScopeOutput,mElement:0)
        func read()->Int? {
            var n:UInt32=4,v:Float=0
            guard AudioObjectGetPropertyData(id,&a,0,nil,&n,&v)==0,(0...1).contains(v),device()==id else{return nil}
            return Int((v*100).rounded())
        }
        guard let before=read() else{return unavailable}
        let target:Int
        switch action {
        case .read:target=before
        case .move(let delta):target=max(0,min(100,before+delta))
        case .set(let value):target=value
        }
        if target != before {
            var value=Float(target)/100
            guard device()==id,AudioObjectSetPropertyData(id,&a,0,nil,4,&value)==0 else{return ("This output didn’t accept the volume change.",false)}
        }
        guard let actual=read() else{return unavailable}
        var mute=AudioObjectPropertyAddress(mSelector:kAudioDevicePropertyMute,mScope:kAudioDevicePropertyScopeOutput,mElement:0)
        var muted:UInt32=0,size:UInt32=4
        let silent=AudioObjectGetPropertyData(id,&mute,0,nil,&size,&muted)==0 && muted != 0
        let message="Mac output is at \(actual)%"+(silent ? " and muted.":".")
        return (message+(actual==target ? "":" I couldn’t confirm \(target)%."),actual==target)
    }
}
