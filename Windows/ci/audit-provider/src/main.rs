// Isolated round-two stand-in from audit@62dfb04. No product code is patched.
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
                let n=std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_micros();
                let _=std::fs::write(std::env::temp_dir().join(format!("turn-audit-steer-{n}")),v["params"]["input"][0]["text"].as_str().unwrap_or_default());
                std::thread::sleep(Duration::from_millis(2200));
                self.send(json!({"id":id, "error":{"message":"cannot steer"}}));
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
                if name == "screenshot" && args["app"] == "Bench A" {
                    if let Some(data) = v["result"]["contentItems"][1]["imageUrl"].as_str().and_then(|u| u.strip_prefix("data:image/png;base64,")) {
                        let _ = std::fs::write(std::env::temp_dir().join("audit-base64"), data);
                    }
                }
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
        let _=std::fs::write(std::env::temp_dir().join(format!("turn-audit-{}-{}",std::process::id(),self.next)),&request);
        let interrupted = |f: &mut Self| {
            f.complete(thread, turn, "interrupted");
        };
        if self.pause(300, turn) {
            return interrupted(self);
        }
        if request.contains("host loss fixture") {
            self.notify("warning", json!({"message":"Code Mode is unavailable: host did not start"}));
            if self.pause(500, turn) { return interrupted(self); }
            return self.say(thread,turn,json!({"result":"blocked","reply":"No tools.","quote":"","goal":"test"}));
        }
        if request.contains("audit fixture") {
            let dir = std::env::temp_dir();
            let spec: Value = serde_json::from_str(&std::fs::read_to_string(dir.join("audit.json")).unwrap()).unwrap();
            let mut report = vec![];
            let mut passed = true;
            for action in spec["calls"].as_array().unwrap() {
                let name = action["tool"].as_str().unwrap();
                if self.pause(action["delay"].as_u64().unwrap_or(0), turn) { return interrupted(self); }
                let Some((ok, reply)) = self.tool(thread, turn, name, action["args"].clone()) else { return interrupted(self) };
                let line = if name == "act" || name == "mark" { reply.lines().next().unwrap_or("").chars().take(180).collect::<String>() } else { String::new() };
                if name=="open" || name=="state" {
                    // Record only the synthetic target names and evidence of selection.
                    let kinds = ["Bench A","Bench B","Bench C","AuditFolder","TreeItem","ListItem","Tree draft","List draft","selected","put on the screen","ReadyEditor","was not opened","also open now"];
                    let flags = kinds.iter().filter(|k|reply.contains(**k)).copied().collect::<Vec<_>>().join(",");
                    report.push(format!("{name}={ok} [{flags}]"));
                } else {
                    report.push(format!("{name}={ok} {line}"));
                }
                let _ = std::fs::write(dir.join("audit-response.txt"), report.join(" / "));
                passed &= ok;
            }
            if self.pause(180, turn) { return interrupted(self); }
            return self.say(thread, turn, json!({"result": if passed { "done" } else { "blocked" }, "reply":"Fixture returned.", "goal":"audit", "quote":spec["quote"].as_str().unwrap_or("")}));
        }
        if request.contains("another flick") {
            let Some((ok, said)) = self.tool(thread, turn, "new_flick", json!({"task": "count slowly"})) else { return interrupted(self) };
            return self.say(thread, turn, json!({"result": if ok { "done" } else { "blocked" }, "reply": said, "quote": "", "goal": ""}));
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

mod adapters;
fn main() {
    match std::env::current_exe().unwrap().file_stem().unwrap().to_str().unwrap() {
        "claude" => return adapters::claude(),
        "opencode" => return adapters::acp(),
        _ => {}
    }
    serve(std::io::BufReader::new(std::io::stdin()), std::io::stdout(), false)
}
