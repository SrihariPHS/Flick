import SwiftUI
import AVFoundation

// Used only on the speaker worker or, during setup, on the idle speech queue.
final class SpeakerModel {
    private let handle:UnsafeMutablePointer<FlickMatcher>
    init?(root:URL=Bundle.main.bundleURL.appendingPathComponent("Contents")) {
        guard let m=flick_open(root.appendingPathComponent("Frameworks/libsherpa-onnx-c-api.dylib").path,
                               root.appendingPathComponent("Resources/speaker.onnx").path) else{return nil}
        handle=m
    }
    deinit {flick_free(handle)}
    static func unit(_ vector:[Float])->[Float]? {
        let norm=sqrt(vector.reduce(Float(0)){$0+$1*$1})
        guard vector.count==512,norm.isFinite,norm>0.00001 else{return nil}
        return vector.map{$0/norm}
    }
    func extract(_ samples:[Float])->[Float]? {
        guard samples.count>=16000 else{return nil}
        var v=[Float](repeating:0,count:Int(handle.pointee.dim))
        guard flick_embed(handle,samples,Int32(samples.count),&v)==1 else{return nil}
        return Self.unit(v)
    }
    static func similarity(_ x:[Float],_ y:[Float])->Float {
        zip(x,y).reduce(Float(0)){$0+$1.0*$1.1}
    }
}

enum SpeakerProfile {
    static var file:URL {Parakeet.shelf.deletingLastPathComponent().appendingPathComponent("speaker-camp-v1.dat")}
    static func load(_ url:URL=file)->[Float]? {
        guard let data=try? Data(contentsOf:url),data.count==2048 else{return nil}
        var v=[Float](repeating:0,count:512)
        _=v.withUnsafeMutableBytes{data.copyBytes(to:$0)}
        return SpeakerModel.unit(v)
    }
    static func save(_ v:[Float],to url:URL=file)throws {
        guard let v=SpeakerModel.unit(v) else {throw CocoaError(.fileWriteUnknown)}
        let folder=url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let temp=folder.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath:temp.path,contents:v.withUnsafeBytes{Data($0)},attributes:[.posixPermissions:0o600]) else{throw CocoaError(.fileWriteUnknown)}
        defer {try? FileManager.default.removeItem(at:temp)}
        guard rename(temp.path,url.path)==0 else{throw CocoaError(.fileWriteUnknown)}
    }
}

// Results belong to one phrase. Neither the audio tap nor decoding waits for inference.
final class SpeakerCheck {
    private let lock=NSLock()
    private var scores=[Float]()
    func add(_ score:Float){lock.lock();scores.append(score);lock.unlock()}
    var best:Float? {lock.lock();defer{lock.unlock()};return scores.max()}
    var rejected:Bool {
        lock.lock();defer{lock.unlock()}
        guard let best=scores.max() else{return false}
        return best < (scores.count>1 ? 0.27:0.19)
    }
}
final class SpeakerWorker {
    private let queue=DispatchQueue(label:"Flick.localSpeaker",qos:.utility)
    private var model:SpeakerModel?
    private let limit=DispatchSemaphore(value:1)
    func warm(failed:@escaping ()->Void={}){
        queue.async {
            if self.model==nil {self.model=SpeakerModel()}
            if self.model==nil {failed()}
        }
    }
    func submit(_ x:[Float],profile:[Float],check:SpeakerCheck){
        guard limit.wait(timeout:.now()) == .success else{return}
        queue.async {
            defer {self.limit.signal()}
            if let vector=self.model?.extract(x) {check.add(SpeakerModel.similarity(profile,vector))}
        }
    }
}

final class SpeakerTraining {
    private var model:SpeakerModel?
    private var audio=[Float](),vectors=[[Float]]()
    private var finished=false
    var progress:(Int)->Void={_ in}
    var complete:([Float]?,String)->Void={_,_ in}
    func take(_ block:[Float],probability:Float,level:Float){
        guard !finished,probability>0.7,level>0.001 else{return}
        audio+=block
        if audio.count%4096==0 {progress(vectors.count*8+audio.count/4096)}
        guard audio.count>=32768 else{return}
        if model==nil {model=SpeakerModel()}
        guard let vector=model?.extract(audio) else {finished=true;complete(nil,"Couldn’t load the voice model. Try again.");return}
        audio.removeAll(keepingCapacity:true)
        if vectors.contains(where:{SpeakerModel.similarity($0,vector)<0.32}) {
            finished=true;complete(nil,"The samples sounded different. Try again with the TV turned down.");return
        }
        vectors.append(vector)
        if vectors.count==3 {
            finished=true
            let sum=vectors.reduce([Float](repeating:0,count:512)){zip($0,$1).map(+)}
            complete(SpeakerModel.unit(sum),"Voice profile saved on this Mac.")
        }
    }
}

extension Agent {
    func beginTraining(){
        guard !conversation,!listening,!preparing,!busy,!quickRunning,training==nil else{return}
        guard AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else{openMicPermission();return}
        let session=SpeakerTraining()
        training=session;trainingCount=0;trainingNote=""
        session.progress={ [weak self,weak session] n in DispatchQueue.main.async {
            guard let self,let session,self.training===session else{return}
            self.trainingCount=n
        }}
        session.complete={ [weak self,weak session] vector,note in DispatchQueue.main.async {
            guard let self,let session,self.training===session else{return}
            self.endTraining()
            self.trainingNote=note
            if let vector {
                do {try SpeakerProfile.save(vector);self.hasVoiceProfile=true;self.useVoiceProfile=true}
                catch {self.trainingNote="Couldn’t save this voice profile."}
            }
        }}
        fallbackInput=false
        startListening()
        DispatchQueue.main.asyncAfter(deadline:.now()+45){[weak self,weak session] in
            guard let self,let session,self.training===session else{return}
            self.endTraining();self.trainingNote="I didn’t hear enough clear speech. Try again closer to the mic."
        }
    }
    private func openMicPermission(){
        AVCaptureDevice.requestAccess(for:.audio){[weak self] ok in DispatchQueue.main.async {
            self?.trainingNote=ok ? "Microphone ready. Start setup when you’re ready.":"Enable microphone access in System Settings."
            if !ok {Agent.openMicrophoneSettings()}
        }}
    }
    func endTraining(){
        guard training != nil else{return}
        training=nil;trainingCount=0;disconnectMic()
    }
    func forgetSpeaker(){
        do {
            if FileManager.default.fileExists(atPath:SpeakerProfile.file.path) {try FileManager.default.removeItem(at:SpeakerProfile.file)}
            hasVoiceProfile=false;useVoiceProfile=false;trainingNote="Voice profile deleted."
        } catch {trainingNote="Couldn’t delete this voice profile."}
    }
}

struct VoiceSetup:View {
    @ObservedObject var a:Agent
    var body:some View {
        VStack(alignment:.leading,spacing:8){
            HStack {
                Label("Personal voice focus",systemImage:"waveform").fontWeight(.medium)
                Spacer()
                if a.hasVoiceProfile {Toggle("Use voice profile",isOn:$a.useVoiceProfile).labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(a.training != nil || a.conversation)}
            }
            if a.training != nil {
                Text(a.listening ? "Read aloud at your usual volume.":"Preparing the microphone…").foregroundStyle(.secondary)
                Text("“The blue umbrella is beside the green window. There are seven purple flowers on the kitchen table. Tomorrow morning I’ll walk down to the park and back again.”").fixedSize(horizontal:false,vertical:true)
                HStack {
                    ProgressView(value:Double(a.trainingCount),total:24).accessibilityLabel("Clear speech captured")
                    Button("Cancel"){a.endTraining()}
                }
            } else {
                Text(a.hasVoiceProfile ? "Filters voices that sound different from yours. Short or uncertain phrases still get through.":"Turn the TV down for setup. Read a short passage aloud. Only a voice profile is saved on this Mac, never the recording.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button(a.hasVoiceProfile ? "Record again":"Set up my voice"){a.beginTraining()}
                    if a.hasVoiceProfile {Button("Delete profile",role:.destructive){a.forgetSpeaker()}}
                    if a.conversation {Text("End the call first.").font(.caption)}
                }.disabled(a.conversation || a.busy || a.quickRunning || a.preparing)
            }
            if !a.trainingNote.isEmpty {Text(a.trainingNote).font(.callout).foregroundStyle(.secondary)}
        }.onDisappear {a.endTraining()}
    }
}
