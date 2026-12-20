import AVFoundation
@main struct Replay {
    static func main() throws {
        let r=Parakeet()
        r.partial={_ in}
        r.fault={print("ERROR",$0)}
        try r.load(useLarge:true)
        for path in CommandLine.arguments.dropFirst() {
            r.reset()
            var words=[String]()
            r.decoded={words.append($0)}
            let file=try AVAudioFile(forReading:URL(fileURLWithPath:path))
            let b=AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:1536)!
            while file.framePosition<file.length {try file.read(into:b);r.accept(b)}
            r.feed(Array(repeating:0,count:32000))
            print(URL(fileURLWithPath:path).lastPathComponent,words.joined(separator:" | "))
        }
    }
}
