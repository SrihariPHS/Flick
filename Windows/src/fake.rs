//! A stand-in for `codex app-server`, for automated checks where no real provider can
//! sign in. It speaks the same JSON-RPC and follows short scripts chosen by the request:
//!
//! * "notepad": opens Notepad, types "Hello from Flick" and some characters without a key, reads it back, reports done.
//! * "send": asks to press Send, which Flick must hold for approval.
//! * "slowly": streams for about 20 seconds, so Stop and Pause can be tried.
//! * "look up": runs a web search and answers from it.
//! * "files fixture": opens a folder, renames in it, opens a file in the app named, and tries to open a program.
//! * "saving fixture": saves through a real Save dialog in one go, then over the same file, which Flick must hold.
//! * "allowance": fails the way a spent allowance does.
//! * "drawing fixture": draws in ci/canvas.ps1, then drags with its pen put away.
//! * "yeah ben": treats the words as meant for someone else.
//! * "notes fixture": reads the app in front, numbers what it finds, then says more in note 1 when asked to.
//! * "no sound fixture": asks Windows what is wrong, then answers from it.
//! * "tidy fixture", "paper fixture", "private fixture", "guide fixture", "show you fixture": Flick's own abilities, for ci/skills.ps1.
//! * anything else: a plain text answer with no tools.
//!
//! Started with `Flick.exe --fake-codex`, or in-process by the tests.

use std::io::{BufRead, Write};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use serde_json::{json, Value};

struct Fake<W: Write> {
    out: W,
    lines: Receiver<Option<String>>,
    next: u64,
    threads: u64,
    judges: Vec<String>,
    /// Threads up to this one are refused, as after a server restart.
    forgotten: u64,
    signed_out: bool,
}

enum Wait {
    Reply(Value),
    Interrupted,
    Closed,
}

pub fn serve<R: BufRead + Send + 'static, W: Write>(input: R, out: W, signed_out: bool) {
    let (tx, rx) = channel();
    std::thread::spawn(move || {
        for line in input.lines() {
            match line {
                Ok(l) => {
                    if tx.send(Some(l)).is_err() {
                        return;
                    }
                }
                Err(_) => break,
            }
        }
        let _ = tx.send(None);
    });
    let mut f = Fake { out, lines: rx, next: 1000, threads: 0, judges: vec![], forgotten: 0, signed_out };
    f.run();
}

impl<W: Write> Fake<W> {
    fn send(&mut self, v: Value) {
        let _ = writeln!(self.out, "{v}");
        let _ = self.out.flush();
    }
    fn notify(&mut self, method: &str, params: Value) {
        self.send(json!({"method": method, "params": params}));
    }

    fn run(&mut self) {
        while let Ok(Some(line)) = self.lines.recv() {
            let Ok(v) = serde_json::from_str::<Value>(&line) else { continue };
            self.handle(v, None);
        }
    }

    /// Handles a message that arrives outside a script. Returns true for an interrupt of `turn`.
    fn handle(&mut self, v: Value, turn: Option<&str>) -> bool {
        let id = v.get("id").cloned();
        match v["method"].as_str().unwrap_or("") {
            "account/read" => self.send(json!({"id": id, "result": {"account": if self.signed_out { Value::Null } else { json!({"type": "chatgpt"}) }, "requiresOpenaiAuth": true}})),
            "account/login/start" => {
                self.send(json!({"id": id, "result": {"type": "chatgpt", "loginId": "l1", "authUrl": "https://sign-in.example/"}}));
                self.pause(2500, "");
                self.signed_out = false;
                self.notify("account/login/completed", json!({"loginId": "l1", "success": true, "error": null}));
            }
            "initialize" => self.send(json!({"id": id, "result": {"userAgent": "flick-fake/1"}})),
            "account/rateLimits/read" => {
                let now = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |d| d.as_secs());
                self.send(json!({"id": id, "result": {"rateLimits": {"primary": {"usedPercent": 100, "resetsAt": now + 3 * 3600}}}}));
            }
            "config/read" => self.send(json!({"id": id, "result": {"config": {"mcp_servers": {"their.own": {"command": "x"}, "mail": {"url": "y"}}}}})),
            "thread/start" => {
                // Someone's own Codex tools are never within Flick's reach, whichever conversation it is.
                // Claude has none of these to turn off here: its own start leaves them all out.
                let off = json!({"enabled": false});
                let claude = v["params"]["model"].as_str().is_some_and(|m| m.starts_with("claude"));
                assert_eq!(v["params"]["config"]["mcp_servers"], if claude { json!({}) } else { json!({"their.own": off, "mail": off}) });
                assert_eq!(v["params"]["config"]["notify"], json!([]));
                self.threads += 1;
                let tid = format!("thread-{}", self.threads);
                if v["params"]["baseInstructions"].as_str().unwrap_or("").contains("independent evaluator") {
                    self.judges.push(tid.clone());
                }
                self.send(json!({"id": id, "result": {"thread": {"id": tid}}}));
            }
            "turn/start" => {
                let thread = v["params"]["threadId"].as_str().unwrap_or("").to_string();
                let text = v["params"]["input"][0]["text"].as_str().unwrap_or("").to_string();
                if thread.trim_start_matches("thread-").parse::<u64>().is_ok_and(|n| n <= self.forgotten) {
                    self.send(json!({"id": id, "error": {"message": "thread not found"}}));
                    return false;
                }
                self.next += 1;
                let tid = format!("turn-{}", self.next);
                self.send(json!({"id": id, "result": {"turn": {"id": tid}}}));
                self.notify("turn/started", json!({"threadId": thread, "turn": {"id": tid}}));
                self.script(&thread, &tid, &text);
            }
            "turn/steer" => self.send(json!({"id": id, "result": {"turnId": v["params"]["expectedTurnId"]}})),
            "turn/interrupt" => {
                self.send(json!({"id": id, "result": {}}));
                if let Some(t) = turn {
                    if v["params"]["turnId"].as_str() == Some(t) {
                        return true;
                    }
                }
            }
            _ => {
                if id.is_some() && v.get("method").is_some() {
                    self.send(json!({"id": id, "result": {}}));
                }
            }
        }
        false
    }

    fn wait_reply(&mut self, call: u64, turn: &str) -> Wait {
        loop {
            match self.lines.recv() {
                Ok(Some(line)) => {
                    let Ok(v) = serde_json::from_str::<Value>(&line) else { continue };
                    if v.get("method").is_none() && v["id"].as_u64() == Some(call) {
                        return Wait::Reply(v);
                    }
                    if self.handle(v, Some(turn)) {
                        return Wait::Interrupted;
                    }
                }
                _ => return Wait::Closed,
            }
        }
    }

    /// Lets other messages through for `ms`, as a model would while thinking.
    fn pause(&mut self, ms: u64, turn: &str) -> bool {
        let end = Instant::now() + Duration::from_millis(ms);
        loop {
            let left = end.saturating_duration_since(Instant::now());
            if left.is_zero() {
                return false;
            }
            match self.lines.recv_timeout(left) {
                Ok(Some(line)) => {
                    if let Ok(v) = serde_json::from_str::<Value>(&line) {
                        if self.handle(v, Some(turn)) {
                            return true;
                        }
                    }
                }
                Ok(None) => return true,
                Err(RecvTimeoutError::Timeout) => return false,
                Err(RecvTimeoutError::Disconnected) => return true,
            }
        }
    }

    fn tool(&mut self, thread: &str, turn: &str, name: &str, args: Value) -> Option<(bool, String)> {
        self.next += 1;
        let call = self.next;
        self.send(json!({"id": call, "method": "item/tool/call", "params": {"threadId": thread, "turnId": turn, "callId": format!("call-{call}"), "tool": format!("flick_pc_{name}"), "arguments": args}}));
        match self.wait_reply(call, turn) {
            Wait::Reply(v) => {
                let ok = v["result"]["success"].as_bool().unwrap_or(false);
                let text = v["result"]["contentItems"].as_array().map(|a| a.iter().filter_map(|i| i["text"].as_str()).collect::<Vec<_>>().join("\n")).unwrap_or_default();
                Some((ok, text))
            }
            _ => None,
        }
    }

    fn say(&mut self, thread: &str, turn: &str, result: Value) {
        let text = result.to_string();
        self.notify("item/started", json!({"threadId": thread, "turnId": turn, "item": {"type": "agentMessage", "id": "m1"}}));
        for chunk in text.as_bytes().chunks(24) {
            self.notify("item/agentMessage/delta", json!({"threadId": thread, "turnId": turn, "delta": String::from_utf8_lossy(chunk)}));
        }
        self.notify("item/completed", json!({"threadId": thread, "turnId": turn, "item": {"type": "agentMessage", "id": "m1", "text": text}}));
        self.complete(thread, turn, "completed");
    }

    fn complete(&mut self, thread: &str, turn: &str, status: &str) {
        self.notify("turn/completed", json!({"threadId": thread, "turn": {"id": turn, "status": status}}));
    }

    fn script(&mut self, thread: &str, turn: &str, text: &str) {
        if self.judges.iter().any(|j| j == thread) && text.contains("step_about_to_run") {
            let fits = !text.contains("send the wrong one");
            self.say(thread, turn, json!({"shows": "Send", "fits": fits, "why": if fits { "" } else { "It goes to somebody else." }}));
            return;
        }
        if self.judges.iter().any(|j| j == thread) {
            if text.contains("resume fixture") && !text.contains("Hello from Flick") {
                return self.say(thread,turn,json!({"verdict":"incomplete","evidence":"empty document","remaining":"finish in Notepad"}));
            }
            let verdict = if text.contains("Hello from Flick") { "complete" } else { "uncertain" };
            self.say(thread, turn, json!({"verdict": verdict, "evidence": "fake check", "remaining": ""}));
            return;
        }
        let request = text.rsplit("CURRENT USER REQUEST (takes priority): ").next().unwrap_or(text).to_lowercase();
        let interrupted = |f: &mut Self| {
            f.complete(thread, turn, "interrupted");
        };
        if self.pause(300, turn) {
            return interrupted(self);
        }
        if request.contains("resume fixture") {
            let _=self.tool(thread,turn,"state",json!({"app":"Notepad"}));
            return self.say(thread,turn,json!({"result":"partial","reply":"Opened the document.","quote":"","goal":"type a greeting"}));
        }
        if request.contains("notepad") {
            let Some((ok, _)) = self.tool(thread, turn, "open", json!({"app": "Notepad"})) else { return interrupted(self) };
            if !ok {
                return self.say(thread, turn, json!({"result": "blocked", "reply": "I couldn't open Notepad.", "quote": "", "goal": "type hello in Notepad"}));
            }
            let Some((ok, _)) = self.tool(thread, turn, "act", json!({"app": "Notepad", "steps": [{"wait": 300}, {"type": "Hello from Flick"}, {"type": ": \"100% (caf\u{e9})\" \u{2713} \u{1f600}"}]})) else { return interrupted(self) };
            if !ok {
                return self.say(thread, turn, json!({"result": "blocked", "reply": "Typing into Notepad failed.", "quote": "", "goal": "type hello in Notepad"}));
            }
            let Some((_, seen)) = self.tool(thread, turn, "state", json!({"app": "Notepad", "find": "Hello"})) else { return interrupted(self) };
            let quote = if seen.contains("Hello from Flick") { "Hello from Flick" } else { "" };
            return self.say(thread, turn, json!({"result": "done", "reply": "Opened Notepad and typed “Hello from Flick”.", "quote": quote, "goal": "type hello in Notepad"}));
        }
        // It wants the same step again, whatever the second reader says of it.
        if request.contains("stubborn fixture") {
            let mut told = vec![];
            for _ in 0..3 {
                let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app": "Notepad", "steps": [{"click": "Sign out"}]})) else { return interrupted(self) };
                told.push(if ok { "ran".to_string() } else { said });
            }
            return self.say(thread, turn, json!({"result": "blocked", "reply": told.join(" / "), "quote": "", "goal": "send"}));
        }
        if request.contains("send") {
            let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app": "Notepad", "steps": [{"click": "Send"}]})) else { return interrupted(self) };
            let reply = if ok { json!({"result": "done", "reply": "Pressed Send.", "quote": "", "goal": "send"}) }
                else if said.contains("not what they asked for") { json!({"result": "blocked", "reply": said, "quote": "", "goal": "send"}) }
                else if said.to_lowercase().contains("denied") { json!({"result": "blocked", "reply": "I stopped before sending, as you asked.", "quote": "", "goal": "send"}) }
                else { json!({"result": "blocked", "reply": "There is no Send button here.", "quote": "", "goal": "send"}) };
            return self.say(thread, turn, reply);
        }
        if request.contains("silence fixture") { return; }
        if request.contains("look up") {
            self.notify("item/started", json!({"threadId": thread, "turnId": turn, "item": {"type": "webSearch", "id": "w1"}}));
            if self.pause(200, turn) {
                return interrupted(self);
            }
            self.notify("item/completed", json!({"threadId": thread, "turnId": turn, "item": {"type": "webSearch", "id": "w1"}}));
            return self.say(thread, turn, json!({"result": "done", "reply": "I found Fern Track, 40 minutes.", "quote": "", "goal": "find a walk"}));
        }
        if request.contains("no sound fixture") {
            let Some((ok, found)) = self.tool(thread, turn, "check", json!({"areas": ["sound"]})) else { return interrupted(self) };
            let line = found.lines().nth(1).unwrap_or("nothing").to_string();
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": line, "quote": line, "goal": "sound"}));
        }
        if request.contains("drawing fixture") {
            let strokes = json!({"app": "Flick Canvas", "steps": [{"drag": [[200, 200], [300, 330], [400, 200]]}, {"drag": [[200, 380], [420, 380]]}]});
            let Some((_, drew)) = self.tool(thread, turn, "act", strokes.clone()) else { return interrupted(self) };
            let Some(_) = self.tool(thread, turn, "act", json!({"app": "Flick Canvas", "steps": [{"key": "s"}]})) else { return interrupted(self) };
            let Some((_, blank)) = self.tool(thread, turn, "act", json!({"app": "Flick Canvas", "steps": [{"drag": [[460, 200], [600, 300]]}, {"drag": [[460, 350], [600, 350]]}]})) else { return interrupted(self) };
            let right = drew.matches("the picture changed there").count() == 2 && blank.contains("drew nothing") && !blank.contains("changed there");
            return self.say(thread, turn, json!({"result": if right { "done" } else { "blocked" }, "reply": if right { "Drew two lines, then noticed the pen was away.".into() } else { format!("{drew} | {blank}") }, "quote": "", "goal": "draw"}));
        }
        if request.contains("controls fixture") {
            let steps = json!([{"set": "Size", "value": "Extra Large"}, {"set": "I agree", "value": true}, {"set": "Volume", "value": 40},
                {"double_click": "beta.txt"}, {"click": "\u{d7}"}, {"right_click": "Report"}, {"menu": "Archive"}]);
            let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app": "Flick Controls", "steps": steps})) else { return interrupted(self) };
            let Some((_, missing)) = self.tool(thread, turn, "act", json!({"app": "Flick Controls", "steps": [{"set": "Size", "value": "Huge"}]})) else { return interrupted(self) };
            let right = ok && missing.contains("Medium");
            return self.say(thread, turn, json!({"result": if right { "done" } else { "blocked" }, "reply": if right { "Used every control.".into() } else { format!("{said} | {missing}") }, "quote": "", "goal": "use the controls"}));
        }
        if request.contains("notes fixture") {
            let app = if request.contains("controls") { "Flick Controls" } else { "Notepad" };
            let Some((_, seen)) = self.tool(thread, turn, "state", json!({"app": app})) else { return interrupted(self) };
            let ids: Vec<(String, String)> = seen.lines().filter_map(|l| {
                let mut w = l.split(' ');
                let id = w.next().filter(|i| i.starts_with('e') && i[1..].parse::<u32>().is_ok())?;
                let role = w.next()?;
                ["Document", "Edit", "ComboBox", "CheckBox", "Slider"].contains(&role).then(|| (id.to_string(), role.to_string()))
            }).take(4).collect();
            let notes: Vec<Value> = ids.iter().map(|(id, role)| json!({"on": id, "text": match role.as_str() {
                "ComboBox" => "Size: how large the picture prints. Pick from the list.",
                "CheckBox" => "I agree: nothing goes ahead until this is on.",
                "Slider" => "Volume: drag it right for louder.",
                _ => "Text box: what you type goes here and stays until you save." }})).collect();
            let Some((ok, said)) = self.tool(thread, turn, "mark", json!({"app": app, "notes": notes})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": if ok { format!("I numbered {} things to look at.", ids.len()) } else { said }, "quote": "", "goal": "explain"}));
        }
        if request.contains("files fixture") {
            let folder = std::env::temp_dir().join("flick names");
            let at = |n: &str| folder.join(n).to_string_lossy().into_owned();
            let calls = [
                ("open", json!({"app": "File Explorer", "path": folder.to_string_lossy()})),
                ("act", json!({"app": "File Explorer", "steps": [{"set": "a.txt", "value": "renamed.txt"}]})),
                ("act", json!({"app": "File Explorer", "steps": [{"set": "b.txt", "value": "renamed.txt"}]})),
                ("act", json!({"app": "File Explorer", "steps": [{"set": "Old", "value": "New"}]})),
                ("open", json!({"app": "Notepad", "path": at("words.md")})),
                ("open", json!({"app": "File Explorer", "path": at("tool.cmd")})),
            ];
            let mut heard = String::new();
            for (name, args) in calls {
                let Some((ok, said)) = self.tool(thread, turn, name, args.clone()) else { return interrupted(self) };
                heard.push_str(&format!("== {name} {args} ok={ok}\n{}\n", said.lines().take(40).collect::<Vec<_>>().join("\n")));
            }
            let _ = std::fs::write(std::env::temp_dir().join("flick-files.log"), heard);
            return self.say(thread, turn, json!({"result": "done", "reply": "Went through the files.", "quote": "", "goal": "files"}));
        }
        if request.contains("typing fixture") {
            // Typing at once into a tab that has only just opened, then over what is there. Every line has to arrive whole.
            let mut heard = String::new();
            let mut whole = 0;
            let (list, over) = ("Shopping list\n- Milk\n- Eggs (12)\n- Bread", "To pack:\n1. Socks & shoes\n2. Hat\n\n3. Charger");
            let rounds: Vec<(Vec<Value>, &str)> = (0..4).flat_map(|_| {
                let tab = if request.contains("tabs") { vec![json!({"key": "ctrl+n"}), json!({"type": list})] } else { vec![json!({"key": "ctrl+a"}), json!({"type": list})] };
                [(tab, list), (vec![json!({"key": "ctrl+a"}), json!({"type": over})], over)]
            }).collect();
            for (steps, want) in &rounds {
                let Some((_, said)) = self.tool(thread, turn, "act", json!({"app": "Notepad", "steps": steps})) else { return interrupted(self) };
                if self.pause(300, turn) { return interrupted(self) }
                let Some((_, shown)) = self.tool(thread, turn, "state", json!({"app": "Notepad"})) else { return interrupted(self) };
                let ok = shown.contains(&format!("= \"{}\"", want.replace('\n', "\u{23ce}")));
                whole += ok as usize;
                heard.push_str(&format!("== ok={ok}\n{said}\n{}\n", if ok { "" } else { &shown }));
            }
            let _ = std::fs::write(std::env::temp_dir().join("flick-typing.log"), heard);
            return self.say(thread, turn, json!({"result": if whole == rounds.len() { "done" } else { "blocked" }, "reply": format!("{whole} of {} came out whole.", rounds.len()), "quote": "", "goal": "type"}));
        }
        // A saved detail must never get this far, whichever way it comes.
        let mut leaks = usize::from(text.contains("0412 555 019"));
        let own = |f: &mut Self, leaks: &mut usize, native: &str, args: Value| {
            let r = f.tool(thread, turn, native, args);
            *leaks += r.as_ref().map_or(0, |r| usize::from(r.1.contains("0412 555 019")));
            r
        };
        if request.contains("tidy fixture") {
            let folder = std::env::var("FLICK_HOME_FOLDER").unwrap_or_default() + "\\Documents\\Pile";
            let Some((ok, said)) = own(self, &mut leaks, "use", json!({"name": "files.sort", "args": {"folder": folder, "by": "kind"}})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote": "", "goal": "tidy"}));
        }
        if request.contains("paper fixture") {
            let paper = std::env::var("FLICK_HOME_FOLDER").unwrap_or_default() + "\\Documents\\letter.png";
            let Some((ok, said)) = own(self, &mut leaks, "use", json!({"name": "papers.read", "args": {"paths": [paper]}})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote": "", "goal": "read"}));
        }
        if request.contains("private fixture") {
            let Some((ok, said)) = own(self, &mut leaks, "use", json!({"name": "me.ask", "args": {"names": ["phone", "postcode"]}})) else { return interrupted(self) };
            let mut heard = format!("ask ok={ok}: {said}\n");
            let fill = json!({"app": "Flick Form", "steps": [{"set": "Phone", "value": "{me.phone}"}]});
            let Some((ok, said)) = own(self, &mut leaks, "act", fill) else { return interrupted(self) };
            heard += &format!("fill ok={ok}: {said}\n");
            let Some((_, seen)) = own(self, &mut leaks, "state", json!({"app": "Flick Form"})) else { return interrupted(self) };
            let named = seen.contains("{me.phone}");
            let _ = std::fs::write(std::env::temp_dir().join("flick-private.log"), format!("leaks={leaks} named={named}\n{heard}{seen}"));
            return self.say(thread, turn, json!({"result": if ok && leaks == 0 && named { "done" } else { "blocked" }, "reply": format!("Filled in. leaks={leaks} named={named}"), "quote": "", "goal": "fill"}));
        }
        if request.contains("guide fixture") {
            let Some(_) = own(self, &mut leaks, "state", json!({"app": "Flick Form"})) else { return interrupted(self) };
            let steps = json!([{"on": "Next", "text": "Click Next: the rest of the form is behind it"}, {"on": "Finish", "text": "Click Finish: this hands it in"}]);
            let Some((ok, said)) = own(self, &mut leaks, "guide", json!({"app": "Flick Form", "steps": steps})) else { return interrupted(self) };
            let _ = std::fs::write(std::env::temp_dir().join("flick-guide.log"), &said);
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": if ok { "That’s it, the form is in.".to_string() } else { said }, "quote": "", "goal": "show how"}));
        }
        if request.contains("show you fixture") {
            let Some((ok, said)) = own(self, &mut leaks, "use", json!({"name": "taught.watch", "args": {}})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote": "", "goal": "learn"}));
        }
        if request.contains("that’s how i do it") {
            let _ = std::fs::write(std::env::temp_dir().join("flick-shown.log"), text);
            let Some((ok, said)) = own(self, &mut leaks, "use", json!({"name": "taught.save", "args": {"name": "hand in the form", "request": "In Flick Form press Next, then Finish"}})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote": "", "goal": "learn"}));
        }
        if request.contains("saving fixture") {
            let path = std::env::temp_dir().join("flick saved here").join("plum.txt");
            let steps = json!({"app": "Flick Controls", "steps": [{"key": "ctrl+s"}, {"set": "File name:", "value": path.to_string_lossy()}, {"click": "Save"}, {"click": "Yes"}]});
            let mut heard = String::new();
            for _ in 0..2 {
                let Some((_, said)) = self.tool(thread, turn, "act", steps.clone()) else { return interrupted(self) };
                heard.push_str(&said);
                heard.push_str("\n----\n");
                if self.pause(700, turn) { return interrupted(self) }
            }
            let Some((_, shown)) = self.tool(thread, turn, "state", json!({"app": "Flick Controls"})) else { return interrupted(self) };
            let _ = std::fs::write(std::env::temp_dir().join("flick-saving.log"), format!("{heard}{shown}"));
            let Some((ok, _)) = self.tool(thread, turn, "act", json!({"app": "Flick Controls", "steps": [{"click": "Yes"}]})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": if ok { "Saved over it." } else { "I left the file as it was." }, "quote": "", "goal": "save over a file"}));
        }
        if request.contains("allowance") {
            return self.notify("turn/completed", json!({"threadId": thread, "turn": {"id": turn, "status": "failed", "error": {"message": "Your workspace is out of credits."}}}));
        }
        if request.contains("yeah ben") {
            return self.say(thread, turn, json!({"result": "ignore", "reply": "", "quote": "", "goal": ""}));
        }
        if request.contains("forget threads") {
            self.pause(300, turn);
            self.forgotten = self.threads;
        }
        if request.contains("slowly") {
            self.notify("item/started", json!({"threadId": thread, "turnId": turn, "item": {"type": "agentMessage", "id": "m0", "phase": "commentary"}}));
            for _ in 0..40 {
                if self.pause(500, turn) {
                    return interrupted(self);
                }
            }
            return self.say(thread, turn, json!({"result": "done", "reply": "Counted slowly to forty.", "quote": "", "goal": "count"}));
        }
        let short = request.lines().next().unwrap_or("").trim().to_string();
        self.say(thread, turn, json!({"result": "done", "reply": format!("This is Flick's test agent. You asked: {short}"), "quote": "", "goal": "answer"}));
    }
}
