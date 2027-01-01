import Foundation
import AVFoundation

// One serial queue owns both models, the detector's rolling state and the audio converter.
final class Parakeet {
    private var decoder:OpaquePointer?
    // Optional whole-phrase decoder. Parakeet remains the live caption path.
    private var nanoDecoder:OpaquePointer?
    private var detector:OpaquePointer?
    private var vadModel:OpaquePointer?
    private var pending=[Float](), phrase=[Float]()
    private var voiced=0, quiet=0
    var snap:()->Void = {}
    private var snaps=SnapPair()
    var partial:((String)->Void)?
    private var lastPreview=0
    private var streaming=false,streamFailed=false
    private var previous=""
    private var finalText:String?
    private var early=false
    private var parked:String?
    private var loudness=[Float](),latest:Float=0
    var training:SpeakerTraining?
    var profile:[Float]?
    let worker=SpeakerWorker()
    private var speaker=SpeakerCheck()
    var room=Room.quiet
    var behind=false
    private var background:Float=0
    private var ambientFrames=0
    // Learn from non-speech only. Cap the gate so soft syllables survive.
    func isSpeech(probability:Float,level:Float,continuing:Bool)->Bool {
        if !continuing && probability<0.18 {
            ambientFrames=min(64,ambientFrames+1)
            background += (level-background)*(level<background ? 0.18:0.065)
        }
        let noisy=ambientFrames>=10 && background>0.002
        let profile=noisy && room == .quiet ? Room.normal:room
        let minimum=continuing ? profile.stay:profile.start
        let floor=noisy ? min(background*1.1,voice>0 ? voice*0.32:0.007):0
        // With a profile, let quieter speech reach the matcher before judging it.
        let gate=max(floor,voice*near*(self.profile == nil ? 0.8:0.5))
        return probability>minimum && level >= gate*(continuing ? 0.40:1)
    }
    /// A video is playing, so follow the loudest usual voice whatever the room.
    var overVideo=false
    private var near:Float {overVideo ? Room.noisy.near:room.near}
    /// How loud this person usually is, learned from what they say. Zero until known.
    var voice:Float=0
    var ignored:()->Void = {}
    /// The last phrase was really for Flick, so it says how loud this person is.
    func trust(){if latest>0 {voice=voice==0 ? latest:voice*0.8+latest*0.2};latest=0}
    /// Requests that are hard to take back get the longer pause, in case more is coming.
    // 512 samples at 16 kHz per block. Only complete, reversible phrases
    // leave early. Never act on a partial transcript or a guessed target.
    static func navigation(_ text:String)->Bool {
        text.range(of:#"(?i)^\s*(?:please )?(?:(?:scroll|page) (?:up|down)(?: a (?:little|bit|lot))?|zoom (?:in|out)|(?:next|previous) tab|find on page|show (?:my )?(?:cursor|pointer)|stop talking|mute microphone)[.!?]?\s*$"#,options:.regularExpression) != nil
    }
    static func weighty(_ text:String)->Bool {
        text.range(of:#"(?i)\b(delete|erase|remove|discard|send|submit|post|publish|pay|buy|order|close|quit|log out|sign out|shut down|restart)\b"#,options:.regularExpression) != nil
    }
    static func unfinished(_ text:String)->Bool {
        let words=text.lowercased().split(whereSeparator:{!$0.isLetter && $0 != "'"})
        guard let last=words.last else{return true}
        return ["a","an","the","to","and","or","but","of","in","on","at","for","with","from","by","into","my","your","is","are","um","umm","uh","uhh","like","so","then","because","if","when","called","named","saying","says","about","as","actually","it's","i","i'm","also"].contains(String(last))
            || text.hasSuffix(",") || text.hasSuffix("…")
    }
    // Never replay a good stream. An empty endpoint gets one local batch
    // decode of the same voice-gated audio, never a stale partial transcript.
    static func endpoint(_ stream:String?,retry:()->String?)->String? {
        if let stream,!stream.isEmpty {return stream}
        return retry()
    }
    /// The whole phrase so far, decoded during the pause so a finished sentence need not wait longer.
    private func previewText()->String? {
        var params=transcribe_run_params()
        transcribe_run_params_init(&params)
        let result="en".withCString {lang in params.language=lang;return transcribe_run(decoder,phrase,Int32(phrase.count),&params)}
        guard result.rawValue==0 else{return nil}
        let text=(transcribe_full_text(decoder).map{String(cString:$0)} ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        finalText=text.isEmpty ? nil:text
        return text
    }
    private func preview(_ final:Bool){
        guard let decoder,large,partial != nil,!streamFailed else{return}
        if !streaming {
            var run=transcribe_run_params();transcribe_run_params_init(&run)
            var config=transcribe_stream_params();transcribe_stream_params_init(&config)
            var ext=transcribe_parakeet_buffered_stream_ext();transcribe_parakeet_buffered_stream_ext_init(&ext)
            ext.chunk_ms=behind ? 1040:560;ext.right_ms=160
            let result=withUnsafePointer(to:&ext){ptr in
                config.family=UnsafeRawPointer(ptr).assumingMemoryBound(to:transcribe_ext.self)
                return "en".withCString{run.language=$0;return transcribe_stream_begin(decoder,&run,&config)}
            }
            guard result.rawValue==0 else{streamFailed=true;return}
            streaming=true
        }
        if final {
            var update=transcribe_stream_update();transcribe_stream_update_init(&update)
            let count=phrase.count-lastPreview
            let ok=count==0 || phrase.withUnsafeBufferPointer{transcribe_stream_feed(decoder,$0.baseAddress!+lastPreview,Int32(count),&update)}.rawValue==0
            if ok && transcribe_stream_finalize(decoder,&update).rawValue==0 {
                finalText=transcribe_full_text(decoder).map{String(cString:$0).trimmingCharacters(in:.whitespacesAndNewlines)}
            }
            transcribe_stream_reset(decoder);streaming=false;previous="";return
        }
        let n=phrase.count-lastPreview
        guard n>=2048 else{return}
        var update=transcribe_stream_update();transcribe_stream_update_init(&update)
        let result=phrase.withUnsafeBufferPointer{transcribe_stream_feed(decoder,$0.baseAddress!+lastPreview,Int32(n),&update)}
        lastPreview=phrase.count
        guard result.rawValue==0 else {transcribe_stream_reset(decoder);streaming=false;streamFailed=true;return}
        let text=(transcribe_full_text(decoder).map{String(cString:$0)} ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        if !behind && (profile == nil || !speaker.rejected) && !text.isEmpty && text != previous {previous=text;partial?(text)}
    }
    var began:()->Void = {}
    var decoded:(String)->Void = {_ in}
    var fault:(String)->Void = {_ in}
    private var converter:AVAudioConverter?
    private let mono=AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
    private var large=false,wanted=false
    static let shelf=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick/models")
    /// The speech model on this Mac, from Flick's own folder or from Handy.
    static func find(_ large:Bool)->String? {
        let name=large ? "parakeet-unified-en-0.6b":"parakeet-tdt_ctc-110m"
        let own=shelf.appendingPathComponent(name+"-Q8_0.gguf").path
        if FileManager.default.isReadableFile(atPath:own) {return own}
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub/models--handy-computer--\(name)-gguf/snapshots")
        let subdirs=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        return subdirs.map{$0.appendingPathComponent("\(name)-Q8_0.gguf").path}.first{FileManager.default.isReadableFile(atPath:$0)}
    }
    private static var nanoPath:String? {
        let name="cohere-transcribe-2.0-nano"
        let own=shelf.appendingPathComponent(name+"-Q8_0.gguf").path
        if FileManager.default.isReadableFile(atPath:own) {return own}
        let root=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache/huggingface/hub/models--handy-computer-\(name)-gguf/snapshots")
        let subdirs=(try? FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:nil)) ?? []
        return subdirs.map{$0.appendingPathComponent(name+"-Q8_0.gguf").path}.first{FileManager.default.isReadableFile(atPath:$0)}
    }
    static var detectorPath:String? {
        let name="silero-vad-v6.2-F32.gguf"
        return [shelf.appendingPathComponent(name).path,
                "/Applications/Handy.app/Contents/Resources/resources/models/"+name]
            .first {FileManager.default.isReadableFile(atPath:$0)}
    }

    // Runs on the serial speech queue before microphone capture starts.
    private func restoreSpeech(missingModel:Bool) throws {
        guard let script=Bundle.main.url(forResource:"install",withExtension:"sh") else {
            throw failure("Flick is missing what it needs to hear you. Install Flick again.")
        }
        let task=Process()
        task.executableURL=URL(fileURLWithPath:"/bin/bash")
        task.arguments=[script.path,"--repair-speech",Self.shelf.path,missingModel ? "small":"detector"]
        task.standardInput=FileHandle.nullDevice
        try task.run()
        task.waitUntilExit()
        guard task.terminationStatus==0 else {
            throw failure("The download for hearing you didn’t work. Check your internet and free space, then try the mic again.")
        }
    }

    private func open(_ path:String, backend:transcribe_backend_request, threads:Int)->OpaquePointer? {
        var load=transcribe_model_load_params()
        transcribe_model_load_params_init(&load);load.backend=backend
        var params=transcribe_session_params()
        transcribe_session_params_init(&params);params.n_threads=Int32(threads)
        var model:OpaquePointer?
        guard transcribe_open(path,&load,&params,&model).rawValue==0 else{return nil}
        return model
    }
    /// Decode a complete phrase with Nano when it is installed. Any failure falls back to Parakeet.
    private func nanoText(_ samples:[Float])->String? {
        guard let nanoDecoder,samples.count >= 512 else{return nil}
        var params=transcribe_run_params();transcribe_run_params_init(&params)
        let result="en".withCString {lang in params.language=lang;return transcribe_run(nanoDecoder,samples,Int32(samples.count),&params)}
        guard result.rawValue==0 else{return nil}
        let text=(transcribe_full_text(nanoDecoder).map{String(cString:$0)} ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
        return text.isEmpty ? nil:text
    }
    private func finalPhraseText()->String? {
        nanoText(phrase) ?? (large ? Self.endpoint(finalText){self.previewText()} : previewText())
    }

    func load(useLarge:Bool=false) throws {
        // Runs on the serial speech queue before microphone capture starts.
        if !Supplies.missingSpeech.isEmpty {
            do {try Supplies.restoreSpeech()} catch {throw failure("Speech isn’t ready yet. "+error.localizedDescription)}
        }
        if wanted != useLarge {
            if let decoder {transcribe_session_free(decoder);self.decoder=nil}
            large=useLarge;wanted=useLarge
        }
        // Either model will do if only one is here.
        var path=Parakeet.find(large)
        if path==nil {
            path=Parakeet.find(!large)
            if path != nil {if let decoder {transcribe_session_free(decoder);self.decoder=nil};large.toggle()}
        }
        guard let path else {throw failure("Flick couldn’t get ready to hear you. Try the mic again.")}
        if decoder==nil {
            decoder=open(path,backend:TRANSCRIBE_BACKEND_METAL,threads:4) ?? open(path,backend:TRANSCRIBE_BACKEND_CPU,threads:4)
            guard decoder != nil else {throw failure("Flick couldn’t get ready to hear you. Try the mic again.")}
        }
        // Nano is deliberately optional. Old installs continue with Parakeet finals.
        if nanoDecoder==nil,let nano=Self.nanoPath {
            nanoDecoder=open(nano,backend:TRANSCRIBE_BACKEND_METAL,threads:4) ?? open(nano,backend:TRANSCRIBE_BACKEND_CPU,threads:4)
            if nanoDecoder != nil { _ = nanoText(Array(repeating:Float(0),count:1600)) }
        }
        if vadModel==nil {
            guard let vad=Self.detectorPath else {throw failure("Flick couldn’t get ready to hear you. Try the mic again.")}
            var detectorLoad=transcribe_model_load_params();transcribe_model_load_params_init(&detectorLoad)
            detectorLoad.backend=TRANSCRIBE_BACKEND_CPU
            guard transcribe_model_load_file(vad,&detectorLoad,&vadModel).rawValue==0 else {throw failure("Flick couldn’t get ready to hear you. Install Flick again.")}
        }
        if detector==nil {
            var config=transcribe_vad_session_params()
            transcribe_vad_session_params_init(&config);config.n_threads=1
            guard transcribe_vad_session_init(vadModel,&config,&detector).rawValue==0 else {throw failure("Flick couldn’t get ready to hear you. Try the mic again.")}
        }
        reset()
    }
    private func failure(_ text:String)->NSError {NSError(domain:"FlickSpeech",code:1,userInfo:[NSLocalizedDescriptionKey:text])}
    func reset(){
        speaker=SpeakerCheck()
        snaps=SnapPair();background=0;ambientFrames=0;behind=false;latest=0;early=false
        if let decoder,streaming {transcribe_stream_reset(decoder)}
        streaming=false;streamFailed=false;previous=""
        if let detector {transcribe_vad_stream_reset(detector)}
        pending=[];phrase=[];lastPreview=0;quiet=0;voiced=0;converter=nil;parked=nil;finalText=nil;loudness=[]
    }
    deinit {
        if let detector {transcribe_vad_session_free(detector)}
        if let vadModel {transcribe_model_free(vadModel)}
        if let decoder {transcribe_session_free(decoder)}
        if let nanoDecoder {transcribe_session_free(nanoDecoder)}
    }
    func accept(_ audio:AVAudioPCMBuffer) {
        if converter?.inputFormat != audio.format {converter=AVAudioConverter(from:audio.format,to:mono)}
        let capacity=AVAudioFrameCount(ceil(Double(audio.frameLength)*16000/audio.format.sampleRate))+32
        guard let converter,let output=AVAudioPCMBuffer(pcmFormat:mono,frameCapacity:capacity) else {fault("Flick can’t use this microphone. Try another one.");return}
        var given=false
        var error:NSError?
        converter.convert(to:output,error:&error){_,status in
            if given {status.pointee = .noDataNow;return nil}
            given=true;status.pointee = .haveData;return audio
        }
        if let error {fault(error.localizedDescription);return}
        if let data=output.floatChannelData?[0] {feed(Array(UnsafeBufferPointer(start:data,count:Int(output.frameLength))))}
    }
    func finishPending()->String? {
        guard voiced>=5,detector != nil else{return nil}
        var result:String?
        let original=decoded
        decoded={if !$0.isEmpty {result=$0}}
        feed(Array(repeating:0,count:16000))
        decoded=original
        return result
    }
    private func drop(){
        if profile != nil {speaker=SpeakerCheck()}
        if let decoder,streaming {transcribe_stream_reset(decoder)}
        streaming=false;previous="";phrase=[];voiced=0;quiet=0;lastPreview=0;finalText=nil;parked=nil;loudness=[]
    }
    func feed(_ samples:[Float]){
        pending.append(contentsOf:samples)
        var offset=0
        while pending.count-offset>=512 {
            let block=Array(pending[offset..<(offset+512)]);offset+=512
            guard transcribe_vad_stream_feed(detector,block,512).rawValue==0,let probability=transcribe_vad_probs(detector) else {fault("Flick stopped hearing you. Try the mic again.");return}
            var energy:Float=0
            for x in block {energy+=x*x}
            let level=(energy/512).squareRoot()
            if let training {training.take(block,probability:probability.pointee,level:level);continue}
            if voiced<3 {if snaps.consume(block[...]) {snap()}} else {snaps=SnapPair()}
            phrase.append(contentsOf:block)
            // In a noisy place, a voice well below the usual one is someone else.
            if isSpeech(probability:probability.pointee,level:level,continuing:voiced>2) {
                voiced+=1;quiet=0;parked=nil;loudness.append(level)
                if voiced==5 {began()}
                if let profile,voiced==38 || voiced==74 || (voiced>74 && voiced%90==0) {
                    worker.submit(Array(phrase.suffix(32000)),profile:profile,check:speaker)
                }
            } else {quiet+=1}
            if voiced<5 {
                if quiet>=3 {voiced=0;loudness=[]}
                if phrase.count>8192 {phrase.removeFirst(phrase.count-8192)}
                continue
            }
            // Allow a longer pause for unfinished phrases and consequential commands.
            let long=phrase.count>=16000*40
            // Avoid finalizing then replaying the entire stream on a short hesitation.
            if quiet==10,!long {
                let usual=loudness.sorted().suffix(max(1,loudness.count/2)),mine=usual.reduce(0,+)/Float(usual.count)
                if profile != nil && speaker.rejected {
                    drop();ignored();continue
                }
                if voice>0,mine<voice*near,(speaker.best ?? 0)<0.4 {
                    // Ease off very slowly. A quieter day gets through in the end, a TV does not for long.
                    voice*=0.99;drop();ignored();continue
                }
                latest=mine
                if large {
                    preview(true)
                    parked=Self.endpoint(finalText){self.previewText()}
                    lastPreview=0
                } else {parked=previewText()}
                finalText=nil
                early=(!large || parked.map(Self.navigation)==true) && parked.map{Parakeet.unfinished($0) || Parakeet.weighty($0)} == false
            }
            let final=early || (large && quiet>=12 && parked.map{!Parakeet.unfinished($0) && !Parakeet.weighty($0)} == true) || quiet>=26 || long
            early=false
            if long && profile != nil && speaker.rejected {drop();ignored();continue}
            if final,let text=parked {drop();decoded(text);continue}
            // Feed every sample, but skip obsolete previews while catching up.
            if behind && !final && parked == nil && (!large || streamFailed) {continue}
            if parked == nil {preview(final)} else {continue}
            if final,let text=finalText,!text.isEmpty {drop();decoded(text);continue}
            if final || ((!large || streamFailed) && partial != nil && phrase.count-lastPreview >= (large ? (lastPreview==0 ? 14800:24000):11200) && quiet<6) {
                lastPreview=phrase.count
                var params=transcribe_run_params()
                transcribe_run_params_init(&params)
                let samples=final ? phrase:Array(phrase.suffix(96000))
                let result="en".withCString {lang in
                    params.language=lang
                    return transcribe_run(decoder,samples,Int32(samples.count),&params)
                }
                if final {drop()}
                guard result.rawValue==0 else {fault("Flick couldn’t make out the words. Try again.");return}
                let text=(transcribe_full_text(decoder).map{String(cString:$0)} ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                if final {decoded(text)} else if !text.isEmpty {partial?(text)}
            }
        }
        pending.removeFirst(offset)
    }
}

// Two short, high-crest transients separated by quiet. Runs on the existing
// 16 kHz stream. This is a convenience signal, never an authorization.
struct SnapPair {
    private var tick=0,first = -100,blockedUntil=0
    private var floor:Float=0.003
    mutating func consume(_ samples:ArraySlice<Float>)->Bool {
        var square:Float=0,peak:Float=0,edges:Float=0,previous:Float=0
        for x in samples {peak=max(peak,abs(x));square+=x*x;edges+=abs(x-previous);previous=x}
        let rms=(square/512).squareRoot()
        tick+=1
        defer {floor=0.95*floor+0.05*min(rms,0.025)}
        guard tick>=blockedUntil else{return false}
        if peak>max(0.045,floor*10),peak>5*rms,edges>peak*4 {
            let gap=tick-first
            if (6...21).contains(gap) {first = -100;blockedUntil=tick+32;return true}
            if gap>21 {first=tick}
        } else if tick-first>2 && rms>max(0.012,3*floor) {first = -100}
        return false
    }
}
