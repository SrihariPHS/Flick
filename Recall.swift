import Foundation
import SwiftUI

extension Agent {
    var cache:URL {
        let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Flick")
        return folder.appendingPathComponent(local ? "local-recent.json":claude ? "sonnet-recent.json":"luna-recent.json")
    }
    func recall(){
        activity=[:];recentAppActions=[];history="";question="";answer=""
        guard !privateMode,remember,let data=try? Data(contentsOf:cache),
              let record=try? JSONDecoder().decode([String:String].self,from:data) else{return}
        if let raw=record["activity"] {activity=(try? JSONDecoder().decode([String:String].self,from:Data(raw.utf8))) ?? [:]}
        history=record["history"] ?? "";question=record["question"] ?? "";answer=record["answer"] ?? ""
    }
    func saveRecent(){
        guard !privateMode,remember,!extra else{return}
        guard !sensitive(history),!sensitive(question),!sensitive(answer) else {return}
        do {
            let summary=String(decoding:try JSONEncoder().encode(activity),as:UTF8.self)
            let data=try JSONEncoder().encode(["activity":sensitive(summary) ? "":summary,"history":history,"question":String(question.prefix(1000)),"answer":String(answer.prefix(4000))])
            try FileManager.default.createDirectory(at:cache.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            try data.write(to:cache,options:.atomic)
            try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:cache.path)
        } catch {hint="Couldn’t save recent chat on this Mac."}
    }
    func clearRecent(){
        guard !privateMode,!extra else{return}
        if FileManager.default.fileExists(atPath:cache.path) {
            do {try FileManager.default.removeItem(at:cache)} catch {hint="Couldn’t remove the saved chat."}
        }
    }
    var formatted:AttributedString {
        (try? AttributedString(markdown:answer,options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace))) ?? AttributedString(answer)
    }
}
