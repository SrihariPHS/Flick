import SwiftUI

@main struct LaunchCorpus {
    static func main() {
        let installed=Quick.installed.keys.sorted()
        precondition(installed.count > 0, "No installed app catalogue")
        let naturalForms=[
            { (name:String) in "please open "+name },
            { (name:String) in "can you open "+name+" please" },
            { (name:String) in "launch the "+name+" app" },
            { (name:String) in "start "+name+" please" },
            { (name:String) in "open "+name+" for me" }
        ]
        var plain=0,natural=0,typo=0,falsePositive=0
        for name in installed {
            plain += Quick.exactLaunch("open "+name) == nil ? 0:1
            natural += naturalForms.filter { Quick.exactLaunch($0(name)) != nil }.count
            typo += Quick.exactLaunch("opne "+name) == nil ? 0:1
            falsePositive += [
                "open "+name+" and go to bbc",
                "don't open "+name,
                "open "+name+"'s settings"
            ].filter { Quick.exactLaunch($0) != nil }.count
        }
        precondition(plain == installed.count, "plain launches \(plain)/\(installed.count)")
        precondition(natural == installed.count * naturalForms.count, "natural launches \(natural)/\(installed.count * naturalForms.count)")
        precondition(typo == installed.count, "verb typos \(typo)/\(installed.count)")
        precondition(falsePositive == 0, "negative false positives \(falsePositive)")
        let fixed:[(String,Quick)]=[
            ("open chrome ofr me",.open("chrome")),
            ("can you open up chrome pls",.open("chrome")),
            ("launch the notes app",.open("notes")),
            ("start notes please",.open("notes")),
            ("open apple maps",.open("maps"))
        ]
        for (text,want) in fixed { precondition(Quick.exactLaunch(text)==want,text) }
        print("Launch corpus passed",installed.count,"apps",plain,"plain",natural,"natural",typo,"verb typos",falsePositive,"negative false positives")
    }
}
