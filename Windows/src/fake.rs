//! A stand-in for `codex app-server`, for automated checks where no real provider can
//! sign in. It speaks the same JSON-RPC and follows short scripts chosen by the request:
//!
//! * "notepad": opens Notepad, types "Hello from Flick" and some characters without a key, reads it back, reports done.
//! * "send": asks to press Send, which Flick must hold for approval.
//! * "slowly": streams for about 20 seconds, so Stop and Pause can be tried.
//! * "look up": runs a web search and answers from it.
//! * "files fixture": opens a folder, renames in it, opens a file in the app named, and tries to open a program.
//! * "saving fixture": saves through a real Save dialog in one go, then over the same file, which Flick must hold.
//! * "allowance": fails the way a spent allowance does, except with the model "other/model".
//! * "drawing fixture": draws in ci/canvas.ps1, then drags with its pen put away.
//! * "yeah ben": treats the words as meant for someone else.
//! * "takeover fixture": works through ci/controls.ps1 for some seconds while a person uses another app.
//! * "borrowing fixture": takes the front for a moment again and again while a person writes in another app.
//! * "handed fixture": says back what was handed over with the request, and how large each picture is.
//! * "planning fixture": plans a reminder and a job for the next minute, then reads the list.
//! * "pages fixture": replaces what Notepad holds with a list, then writes on a new page.
//! * "guiding fixture": walks a person through ci/controls.ps1: a tick, a choice by the keyboard, then a button.
//! * "late step fixture": opens Notepad, but only after some seconds.
//! * "notes fixture": reads the app in front, numbers what it finds, then says more in note 1 when asked to.
//! * anything else: a plain text answer with no tools.
//!
//! Started with `Flick.exe --fake-codex`, or in-process by the tests.

use std::io::{BufRead, Write};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError};
use std::time::{Duration, Instant};

use serde_json::{json, Value};

/// How large a PNG or JPEG is, from its first bytes.
fn size(b: &[u8]) -> Option<String> {
    if b.starts_with(b"\x89PNG") {
        let n = |i: usize| b.get(i..i + 4).map(|n| u32::from_be_bytes([n[0], n[1], n[2], n[3]]));
        return Some(format!("{}x{} png", n(16)?, n(20)?));
    }
    let mut i = 2;
    while b.get(i) == Some(&0xFF) {
        let kind = *b.get(i + 1)?;
        let n = |i: usize| b.get(i..i + 2).map(|n| u16::from_be_bytes([n[0], n[1]]));
        if (0xC0..=0xC2).contains(&kind) { return Some(format!("{}x{} jpg", n(i + 7)?, n(i + 5)?)); }
        i += 2 + n(i + 2)? as usize;
    }
    None
}

struct Fake<W: Write> {
    out: W,
    lines: Receiver<Option<String>>,
    next: u64,
    threads: u64,
    judges: Vec<String>,
    /// Threads up to this one are refused, as after a server restart.
    forgotten: u64,
    signed_out: bool,
    /// The width and height of each picture that came with the request.
    pictures: Vec<String>,
    model: String,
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
    let mut f = Fake { out, lines: rx, next: 1000, threads: 0, judges: vec![], forgotten: 0, signed_out, pictures: vec![], model: String::new() };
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
            "thread/start" => {
                self.threads += 1;
                self.model = v["params"]["model"].as_str().unwrap_or("").into();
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
                self.pictures = v["params"]["input"].as_array().into_iter().flatten().filter_map(|p| size(&std::fs::read(p["path"].as_str()?).ok()?)).collect();
                self.next += 1;
                let tid = format!("turn-{}", self.next);
                self.send(json!({"id": id, "result": {"turn": {"id": tid}}}));
                self.notify("turn/started", json!({"threadId": thread, "turn": {"id": tid}}));
                self.script(&thread, &tid, &text);
            }
            "turn/steer" if std::env::var_os("FLICK_TEST_REJECT").is_some() => {
                std::thread::sleep(Duration::from_millis(2200));
                self.send(json!({"id":id, "error":{"message":"cannot steer"}}));
                if v["params"]["input"][0]["text"].as_str().is_some_and(|s| s.ends_with("second correction")) {
                    let _ = std::fs::write(std::env::temp_dir().join("flick-rejected.txt"), "second");
                }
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
        if request.contains("only look") {
            let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app":"Notepad","steps":[{"type":"must not run"}]})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote":"", "goal":"look only"}));
        }
        if request.contains("guiding fixture") {
            let mut told = vec![];
            for (name, role, text) in [("I agree", "CheckBox", "Step 1: tick this."), ("I agree", "CheckBox", "Step 2: choose this with the space bar."), ("Report", "Button", "Step 3: press this."), ("Multiply by", "Button", "Step 4: say next when you are ready.")] {
                let Some((_, seen)) = self.tool(thread, turn, "state", json!({"app": "Flick Controls"})) else { return interrupted(self) };
                let Some(id) = seen.lines().find(|l| l.contains(&format!("{role} \"{name}\""))).and_then(|l| l.split(' ').next()) else { return self.say(thread, turn, json!({"result": "blocked", "reply": format!("no {name}"), "quote": "", "goal": ""})) };
                let Some((_, said)) = self.tool(thread, turn, "guide", json!({"app": "Flick Controls", "on": id, "text": text})) else { return interrupted(self) };
                told.push(said.split(". ").next().unwrap_or("").chars().take(60).collect::<String>());
            }
            return self.say(thread, turn, json!({"result": "done", "reply": told.join(" | "), "quote": "", "goal": "guide"}));
        }
        if request.contains("planning fixture") {
            // The time stands in the request, as the model gets it.
            let day = text.split_once("It is ").and_then(|(_, r)| r.split_once(" on this PC")).map_or("", |(d, _)| d).split_once(' ').map_or("", |(_, d)| d).to_string();
            let Some((date, clock)) = day.split_once(' ') else { return self.say(thread, turn, json!({"result": "blocked", "reply": "No time was given.", "quote": "", "goal": ""})) };
            let mut t = clock.split(':').filter_map(|n| n.parse::<u32>().ok());
            let next = t.next().unwrap_or(0) * 60 + t.next().unwrap_or(0) + 1;
            let at = format!("{date} {:02}:{:02}", next / 60 % 24, next % 60);
            for plan in [json!({"do": "add", "say": "Drink some water", "at": at}), json!({"do": "add", "say": "Count", "task": "what can you do", "at": at}), json!({"do": "add", "say": "Reports", "task": "open my reports", "at": "2099-01-01 09:00", "repeat": "weekdays"})] {
                if self.tool(thread, turn, "later", plan).is_none() { return interrupted(self) }
            }
            let Some((_, list)) = self.tool(thread, turn, "later", json!({"do": "list"})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": "done", "reply": list, "quote": "", "goal": "plan"}));
        }
        if request.contains("handed fixture") {
            let given = text.split_once("<attached>\n").and_then(|(_, r)| r.split_once("\n</attached>")).map_or("nothing", |(g, _)| g);
            let short: String = given.lines().map(|l| l.chars().take(160).collect::<String>()).take(24).collect::<Vec<_>>().join("\n");
            return self.say(thread, turn, json!({"result": "done", "reply": format!("Got pictures [{}] and:\n{short}", self.pictures.join(", ")), "quote": "", "goal": "say what was handed over"}));
        }
        if request.contains("late step fixture") {
            // Time to say something before the step comes.
            if self.pause(4500, turn) { return interrupted(self); }
            if self.tool(thread, turn, "open", json!({"app": "Notepad"})).is_none() { return interrupted(self); }
            return self.say(thread, turn, json!({"result": "done", "reply": "Opened Notepad.", "quote": "", "goal": "open"}));
        }
        if request.contains("notepad") {
            let already = text.contains("Already done while the user was speaking: opened Notepad");
            if !already && std::env::var_os("FLICK_TEST_REQUIRE_EARLY").is_some() {
                return self.say(thread, turn, json!({"result":"blocked","reply":"Missing confirmation that Notepad opened.","quote":"","goal":"type hello"}));
            }
            let Some((ok, _)) = self.tool(thread, turn, if already { "state" } else { "open" }, json!({"app": "Notepad"})) else { return interrupted(self) };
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
        if request.contains("send") {
            let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app": "Notepad", "steps": [{"click": "Send"}]})) else { return interrupted(self) };
            let reply = if ok { json!({"result": "done", "reply": "Pressed Send.", "quote": "", "goal": "send"}) }
                else if said.to_lowercase().contains("denied") { json!({"result": "blocked", "reply": "I stopped before sending, as you asked.", "quote": "", "goal": "send"}) }
                else { json!({"result": "blocked", "reply": "There is no Send button here.", "quote": "", "goal": "send"}) };
            return self.say(thread, turn, reply);
        }
        if request.contains("look up") {
            self.notify("item/started", json!({"threadId": thread, "turnId": turn, "item": {"type": "webSearch", "id": "w1"}}));
            if self.pause(200, turn) {
                return interrupted(self);
            }
            self.notify("item/completed", json!({"threadId": thread, "turnId": turn, "item": {"type": "webSearch", "id": "w1"}}));
            return self.say(thread, turn, json!({"result": "done", "reply": "I found Fern Track, 40 minutes.", "quote": "", "goal": "find a walk"}));
        }
        if request.contains("drawing fixture") {
            let strokes = json!({"app": "Flick Canvas", "steps": [{"drag": [[200, 200], [300, 330], [400, 200]]}, {"drag": [[200, 380], [420, 380]]}]});
            let Some((_, drew)) = self.tool(thread, turn, "act", strokes.clone()) else { return interrupted(self) };
            // From a picture, places count from its corner. Counted from the screen's, these would miss the window.
            let Some((true, _)) = self.tool(thread, turn, "screenshot", json!({"app": "Flick Canvas"})) else { return self.say(thread, turn, json!({"result": "blocked", "reply": "no picture", "quote": "", "goal": "draw"})) };
            let Some((_, seen)) = self.tool(thread, turn, "act", json!({"app": "Flick Canvas", "steps": [{"drag": [[30, 60], [90, 60]]}]})) else { return interrupted(self) };
            let Some(_) = self.tool(thread, turn, "act", json!({"app": "Flick Canvas", "steps": [{"key": "s"}]})) else { return interrupted(self) };
            let Some((_, blank)) = self.tool(thread, turn, "act", json!({"app": "Flick Canvas", "steps": [{"drag": [[340, 200], [480, 210]]}, {"drag": [[340, 260], [480, 260]]}]})) else { return interrupted(self) };
            let right = drew.matches("the picture changed there").count() == 2 && seen.contains("the picture changed there") && blank.contains("drew nothing") && !blank.contains("changed there");
            return self.say(thread, turn, json!({"result": if right { "done" } else { "blocked" }, "reply": if right { "Drew two lines, then noticed the pen was away.".into() } else { format!("{drew} | {seen} | {blank}") }, "quote": "", "goal": "draw"}));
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
        if request.contains("takeover fixture") {
            // Long enough for a person to go and do something else in the middle, twice over.
            for round in 0..2 {
                let steps = json!([{"set": "Volume", "value": 10 + round}, {"wait": 500}, {"set": "I agree", "value": round == 0}, {"wait": 500}, {"set": "Size", "value": if round == 0 { "Medium" } else { "Extra Large" }}, {"wait": 500},
                    {"set": "Volume", "value": 20 + round}, {"wait": 500}, {"set": "I agree", "value": true}, {"set": "Volume", "value": 40}]);
                let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app": "Flick Controls", "steps": steps})) else { return interrupted(self) };
                if !ok { return self.say(thread, turn, json!({"result": "blocked", "reply": said, "quote": "", "goal": "use the controls"})); }
            }
            // This one can only be done in front.
            let Some((ok, said)) = self.tool(thread, turn, "act", json!({"app": "Flick Controls", "steps": [{"double_click": "beta.txt"}]})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": if ok { "Used the controls.".into() } else { said }, "quote": "", "goal": "use the controls"}));
        }
        if request.contains("borrowing fixture") {
            // Everything that needs the front for a moment, one after the other, while a person writes in another app.
            let app = "Flick Controls";
            for (name, args) in [("act", json!({"app": app, "steps": [{"set": "Volume", "value": 10}]})), ("screenshot", json!({"app": app})),
                ("act", json!({"app": app, "steps": [{"double_click": "beta.txt"}]})), ("open", json!({"app": "Calculator"})), ("screenshot", json!({"app": app})),
                ("act", json!({"app": app, "steps": [{"set": "Volume", "value": 40}]}))] {
                if self.tool(thread, turn, name, args).is_none() || self.pause(700, turn) { return interrupted(self) }
            }
            return self.say(thread, turn, json!({"result": "done", "reply": "Used them all.", "quote": "", "goal": "use the controls"}));
        }
        if request.contains("quick fixture") {
            // It would go on talking, but the step itself has shown that the request is complete.
            let app = if request.contains("controls") { "Flick Controls" } else { "Notepad" };
            let steps = if app == "Notepad" { json!([{"type": "Hello from Flick"}]) } else { json!([{"set": "I agree", "value": true}]) };
            if self.tool(thread, turn, "act", json!({"app": app, "steps": steps, "last": true})).is_none() || self.pause(1500, turn) { return interrupted(self) }
            return self.say(thread, turn, json!({"result": "done", "reply": "This came too late.", "quote": "", "goal": ""}));
        }
        if request.contains("another flick") {
            let Some((ok, said)) = self.tool(thread, turn, "new_flick", json!({"task": "count slowly"})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote": "", "goal": ""}));
        }
        if request.contains("filing fixture") {
            let mut heard = String::new();
            for (name, args) in [
                ("files", json!({"do": "add", "path": "Documents/Flick test/list.txt", "text": "milk"})),
                ("files", json!({"do": "folder", "path": "Documents/Flick test"})),
                ("files", json!({"do": "add", "path": "Documents/Flick test/list.txt", "text": "milk"})),
                ("files", json!({"do": "zip", "path": "Documents/Flick test", "to": "Desktop/Flick test.zip"})),
                ("files", json!({"do": "unzip", "path": "Desktop/Flick test.zip"})),
                ("files", json!({"do": "move", "path": "Desktop/Flick test/*.txt", "to": "Documents/Flick test"})),
                ("files", json!({"do": "move", "path": "Desktop/Flick test/list.txt", "to": "Desktop/Flick test/LIST two.txt"})),
                ("files", json!({"do": "find", "path": "~", "text": "list two"})),
                ("files", json!({"do": "read", "path": "C:\\Windows\\win.ini"})),
                ("state", json!({"app": "Flick Controls"})),
                ("watch", json!({"app": "Flick Controls", "until": "I agree", "minutes": 0.01})),
                ("watch", json!({"app": "Flick Controls", "still": 2})),
                ("state", json!({"app": "Notepad", "page": true, "find": "departure"})),
                ("quit_app", json!({"app": "Notepad"})),
            ] {
                let Some((ok, said)) = self.tool(thread, turn, name, args.clone()) else { return interrupted(self) };
                heard.push_str(&format!("== {name} {args} ok={ok}\n{said}\n"));
            }
            let _ = std::fs::write(std::env::temp_dir().join("flick-filing.log"), heard);
            return self.say(thread, turn, json!({"result": "done", "reply": "Went through the folders.", "quote": "", "goal": "files"}));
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
        if request.contains("interrupt fixture") {
            let dir = std::env::temp_dir();
            let spec: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("interrupt.json")).unwrap()).unwrap();
            // A fixture can act on what came with the request, before any read of its own.
            let mut report = if text.contains("<window>") { vec!["first=view".to_string()] } else { vec![] };
            let mut passed = true;
            let mut read = text.to_string();
            for action in spec["calls"].as_array().unwrap() {
                let name = action["tool"].as_str().unwrap();
                if self.pause(action["delay"].as_u64().unwrap_or(0), turn) { return interrupted(self); }
                let mut args = action["args"].clone();
                // "@Lake" is the id the last read gave Lake, so a fixture can address controls as a model does.
                for step in args["steps"].as_array_mut().into_iter().flatten() {
                    for (kind, role) in [("set", "CheckBox"), ("click", "Button")] {
                        let Some(want) = step[kind].as_str().and_then(|s| s.strip_prefix('@')) else { continue };
                        let named = format!("{role} \"{want}\"");
                        let id = read.lines().find(|l| l.contains(&named)).and_then(|l| l.split_whitespace().next());
                        if let Some(id) = id.map(str::to_string) { step[kind] = json!(id); }
                    }
                }
                let Some((ok, reply)) = self.tool(thread, turn, name, args) else { return interrupted(self) };
                if name == "state" { read = reply.clone(); }
                let line = if name == "act" || name == "mark" { reply.lines().next().unwrap_or("").chars().take(180).collect::<String>() } else { String::new() };
                report.push(format!("{name}={ok} {line}"));
                let _ = std::fs::write(dir.join("interrupt-reply.txt"), report.join(" / "));
                passed &= ok;
            }
            if self.pause(180, turn) { return interrupted(self); }
            return self.say(thread, turn, json!({"result": if passed { "done" } else { "blocked" }, "reply":"Fixture returned.", "goal":"interrupt", "quote":spec["quote"].as_str().unwrap_or("")}));
        }
        if request.contains("pages fixture") {
            // A new page, then a list straight over its words. The Notepad of a server then asks what to do with the page
            // before it begins another, and nothing may be typed into that question.
            let mut heard = String::new();
            let mut ok = true;
            for steps in [json!([{"key": "ctrl+n"}, {"type": "A page of its own"}]), json!([{"key": "ctrl+a"}, {"type": "Milk\nEggs\nBread"}]), json!([{"key": "ctrl+n"}, {"type": "Another page"}])] {
                let Some((good, said)) = self.tool(thread, turn, "act", json!({"app": "Notepad", "steps": steps})) else { return interrupted(self) };
                ok = good;
                heard.push_str(&format!("== ok={good}\n{said}\n"));
            }
            let _ = std::fs::write(std::env::temp_dir().join("flick-pages.log"), heard);
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": if ok { "Wrote three pages." } else { "There is a question first." }, "quote": "", "goal": "write"}));
        }
        if request.contains("saving fixture") {
            let path = std::env::temp_dir().join("flick saved here").join("plum.txt");
            let steps = json!({"app": "Flick Controls", "steps": [{"key": "ctrl+s"}, {"set": "File name:", "value": path.to_string_lossy()}, {"click": "Save"}, {"click": "Yes"}]});
            let mut heard = String::new();
            // A slow PC can take longer than a step waits to open its first Save box. Then it is asked once more.
            let (mut saved, mut tries) = (0, 0);
            while saved < 2 && tries < 3 {
                tries += 1;
                let Some((ok, said)) = self.tool(thread, turn, "act", steps.clone()) else { return interrupted(self) };
                saved += usize::from(ok);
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
            if self.model == "other/model" { return self.say(thread, turn, json!({"result": "done", "reply": "The other AI finished it.", "quote": "", "goal": "finish it"})); }
            return self.notify("turn/completed", json!({"threadId": thread, "turn": {"id": turn, "status": "failed", "error": {"message": "Your workspace is out of credits."}}}));
        }
        if request.contains("yeah ben") {
            return self.say(thread, turn, json!({"result": "ignore", "reply": "", "quote": "", "goal": ""}));
        }
        if request.contains("forget threads") {
            self.pause(300, turn);
            self.forgotten = self.threads;
        }
        if request == "count slowly" {
            let _ = std::fs::write(std::env::temp_dir().join("flick-delegated.txt"), &request);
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
