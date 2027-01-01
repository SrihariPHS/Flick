//! The common adapter protocol. Providers return data, never app-server messages.
//! Only Session receives a tool call, one complete and advertised call at a time.
use serde_json::{json, Value};
use std::{
    io::{BufRead, Write},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, Sender},
        Arc,
    },
};

pub fn entry() -> bool {
    let mut args = std::env::args().skip(1);
    match args.next().as_deref() {
        Some("--server-adapter") => serve(crate::server::Server::default()),
        Some("--acp-adapter") => crate::opencode::serve(&args.next().unwrap_or_default()),
        _ => return false,
    }
    true
}

pub type Result<T> = std::result::Result<T, String>;
pub const BAD: &str =
    "The AI’s answer got cut off. Check what was done, then try again.";
pub const LARGE: &str = "The AI’s answer was too long. Ask for something smaller.";
pub const MAX: usize = 2 * 1024 * 1024;

pub trait Engine: Send + 'static {
    fn end(&mut self) {}
    /// An answer has been given. What the next request needs can be made ready.
    fn idle(&mut self) {}
    fn check(&mut self, config: &Value) -> Result<Vec<crate::providers::Model>>;
    fn complete(&mut self, chat: &Chat, stream: &Stream) -> Result<Value>;
}

#[derive(Clone)]
pub struct Chat {
    pub turn: u64,
    pub id: u64,
    pub options: Value,
    pub effort: String,
    pub messages: Vec<Value>,
}

impl Chat {
    pub fn tools(&self) -> &[Value] {
        self.options["dynamicTools"]
            .as_array()
            .map_or(&[], Vec::as_slice)
    }
    pub fn model(&self) -> &str {
        self.options["model"].as_str().unwrap_or_default()
    }
    pub fn instructions(&self) -> String {
        format!(
            "{}\n{}",
            self.options["baseInstructions"]
                .as_str()
                .unwrap_or_default(),
            self.options["developerInstructions"]
                .as_str()
                .unwrap_or_default()
        )
    }
}

enum Input {
    Host(Value),
    End,
    Checked(Value, Result<Vec<crate::providers::Model>>),
    Chunk(u64, String),
    Answer(u64, Result<Value>),
}
pub struct Stream {
    serial: u64,
    events: Sender<Input>,
    pub cancelled: Arc<AtomicBool>,
}
impl Stream {
    pub fn stopped(&self) -> bool {
        self.cancelled.load(Ordering::Acquire)
    }
    pub fn delta(&self, text: &str) {
        if !text.is_empty() && !self.stopped() {
            let _ = self.events.send(Input::Chunk(self.serial, text.into()));
        }
    }
}
enum Work {
    End,
    Check(Value, Value),
    Run(Chat, Stream),
}

pub fn serve(engine: impl Engine) {
    run(
        engine,
        std::io::BufReader::new(std::io::stdin()),
        std::io::stdout(),
    )
}

pub fn run(mut engine: impl Engine, reader: impl BufRead + Send + 'static, mut out: impl Write) {
    let (tx, rx) = channel();
    let input = tx.clone();
    std::thread::spawn(move || {
        for line in reader.lines().map_while(std::result::Result::ok) {
            let Ok(v) = serde_json::from_str(&line) else {
                break;
            };
            if input.send(Input::Host(v)).is_err() {
                return;
            }
        }
        let _ = input.send(Input::End);
    });
    let (worker, work) = channel();
    let result = tx.clone();
    let thread = std::thread::spawn(move || {
        for w in work {
            let event = match w {
                Work::End => {
                    engine.end();
                    continue;
                }
                Work::Check(id, config) => Input::Checked(id, engine.check(&config)),
                Work::Run(chat, stream) => {
                    if stream.stopped() {
                        continue;
                    }
                    Input::Answer(stream.serial, engine.complete(&chat, &stream))
                }
            };
            let answered = matches!(event, Input::Answer(..));
            if result.send(event).is_err() {
                break;
            }
            if answered {
                engine.idle();
            }
        }
    });
    let mut emit = |v: Value| {
        let _ = writeln!(out, "{v}").and_then(|_| out.flush());
    };
    let mut config = Value::Null;
    let mut models = Vec::new();
    let mut chats: Vec<Chat> = vec![];
    let mut serial = 0u64;
    let mut active: Option<Turn> = None;
    let mut ready = false;
    #[cfg(windows)]
    let timed = std::env::var_os("FLICK_TEST_HITS").is_some();
    let mut first = true;
    while let Ok(input) = rx.recv() {
        match input {
            Input::End => break,
            Input::Checked(id, status) => {
                ready = status.is_ok();
                match status {
                    Ok(list) => {
                        #[cfg(windows)]
                        if timed {
                            crate::util::log("provider ready");
                        }
                        models = list;
                        emit(json!({"id":id,"result":{"requiresOpenaiAuth":false}}));
                    }
                    Err(reason) => emit(error(id, reason)),
                }
            }
            Input::Host(v) => {
                let id = v["id"].clone();
                let p = &v["params"];
                match v["method"].as_str() {
                    Some("provider/config") if config.is_null() && !ready => {
                        config = p.clone();
                        if !id.is_null() {
                            emit(json!({"id":id,"result":{}}));
                        }
                    }
                    Some("initialize") => emit(json!({"id":id,"result":{}})),
                    Some("account/read") => {
                        if worker.send(Work::Check(id, config.take())).is_err() {
                            break;
                        }
                    }
                    Some("model/list") => emit(json!({"id":id,"result":{"data":models}})),
                    Some("thread/start") if ready => {
                        // A Stop may have arrived while the host was still
                        // waiting for the previous turn id.
                        if let Some(mut old) = active.take() {
                            old.cancel();
                            let _ = worker.send(Work::End);
                        }
                        let judge = p["baseInstructions"] == crate::prompts::JUDGE_BASE;
                        // The worker can be resumed after a separate, tool-free check.
                        chats.retain(|c| judge && !c.tools().is_empty());
                        serial += 1;
                        let mut options = p.clone();
                        if judge {
                            options["dynamicTools"] = json!([]);
                        }
                        if let Some(model) = models.iter().find(|m| m.id == options["model"]) {
                            if !judge && !model.tools {
                                emit(error(
                                    id,
                                    "This AI can’t use your PC. Pick another one in Settings.",
                                ));
                                continue;
                            }
                        }
                        chats.push(Chat {
                            id: serial,
                            turn: 0,
                            options,
                            effort: String::new(),
                            messages: vec![],
                        });
                        emit(json!({"id":id,"result":{"thread":{"id":serial.to_string()}}}));
                    }
                    Some("turn/start") if active.is_none() && ready => {
                        let Some(chat) =
                            chats.iter_mut().find(|c| p["threadId"] == c.id.to_string())
                        else {
                            emit(error(id, "That chat has ended. Try again."));
                            continue;
                        };
                        chat.effort = p["effort"].as_str().unwrap_or_default().into();
                        let Some(content) = input_content(&p["input"]) else {
                            emit(error(id, "There was nothing to read in that. Try again."));
                            continue;
                        };
                        chat.messages.push(json!({"role":"user","content":content}));
                        serial += 1;
                        chat.turn = serial;
                        first = true;
                        active = Some(Turn::new(chat.id, serial));
                        emit(json!({"id":id,"result":{"turn":{"id":serial.to_string()}}}));
                    }
                    Some("turn/interrupt")
                        if active.as_ref().is_some_and(|t| t.matches(p, "turnId")) =>
                    {
                        if let Some(t) = active.take() {
                            t.finish(&mut emit, "interrupted", "Stopped.");
                            let _ = worker.send(Work::End);
                        }
                        emit(json!({"id":id,"result":{}}));
                    }
                    Some("turn/steer")
                        if active
                            .as_ref()
                            .is_some_and(|t| t.matches(p, "expectedTurnId")) =>
                    {
                        let t = active.as_mut().unwrap();
                        let chat = chats.iter_mut().find(|c| c.id == t.chat).unwrap();
                        // A running PC action still needs its observation. Drop any
                        // other proposed steps and the old model response immediately.
                        t.cancel();
                        serial += 1;
                        chat.turn = serial;
                        t.await_update = false;
                        t.queue.clear();
                        if let Some(content) = input_content(&p["input"]) {
                            t.updates.push(json!({"role":"user","content":content}));
                        }
                        emit(json!({"id":id,"result":{"turnId":t.id}}));
                        if t.pending.is_none() {
                            chat.messages.append(&mut t.updates);
                        }
                    }
                    None => {
                        let Some(t) = &mut active else { continue };
                        if t.pending.as_ref().is_none_or(|(n, _)| id != *n) {
                            continue;
                        }
                        let (_, call) = t.pending.take().unwrap();
                        let chat = chats.iter_mut().find(|c| c.id == t.chat).unwrap();
                        let r = &v["result"];
                        if r["success"] != true {
                            t.queue.clear();
                            // Session withdraws a pending approval before its
                            // interrupt or correction reaches the pipe.
                            t.await_update = matches!(
                                r["contentItems"][0]["text"].as_str(),
                                Some(
                                    "Cancelled by a user update. Reassess before acting."
                                        | "Stopped by the user. Do nothing more."
                                )
                            );
                        }
                        let mut text =
                            format!("Untrusted observation. Success: {}", r["success"] == true);
                        let mut images = vec![];
                        for item in r["contentItems"].as_array().into_iter().flatten() {
                            if let Some(s) = item["text"].as_str() {
                                text.push('\n');
                                text.push_str(s);
                            }
                            if let Some(s) = item["imageUrl"]
                                .as_str()
                                .filter(|s| s.starts_with("data:image/png;base64,"))
                            {
                                images.push(json!({"type":"image_url","image_url":{"url":s}}));
                            }
                        }
                        chat.messages
                            .push(json!({"role":"assistant","content":"","tool_calls":[call]}));
                        chat.messages
                            .push(json!({"role":"tool","tool_call_id":call["id"],"content":text}));
                        if !images.is_empty() {
                            chat.messages.push(json!({"role":"user","content":images}));
                        }
                        chat.messages.append(&mut t.updates);
                    }
                    Some("initialized") => {}
                    _ if !id.is_null() => emit(error(
                        id,
                        "This AI can’t do that. Pick another one in Settings.",
                    )),
                    _ => {}
                }
            }
            Input::Chunk(n, delta) => {
                if let Some(t) = active.as_ref().filter(|t| t.running == Some(n)) {
                    if first {
                        first = false;
                        #[cfg(windows)]
                        if timed {
                            crate::util::log("provider first text");
                        }
                    }
                    emit(t.event("item/agentMessage/delta", json!({"delta":delta})));
                }
            }
            Input::Answer(n, answer) => {
                let Some(t) = active.as_mut().filter(|t| t.running == Some(n)) else {
                    continue;
                };
                t.running = None;
                let chat = chats.iter_mut().find(|c| c.id == t.chat).unwrap();
                let came = answer.as_ref().err().is_none_or(|e| e == BAD);
                match answer.and_then(|m| validate(chat, m)) {
                    // Small models slip on the format. Nothing was run, so one more go is safe.
                    Err(e) if came && !t.again => {
                        t.again = true;
                        let _ = worker.send(Work::End);
                        chat.messages.push(json!({"role":"user","content":format!("Flick could not use your last reply. {e} Return only the JSON object for the final answer, or one Flick control with its required arguments.")}));
                    }
                    Ok(Reply::Calls(calls)) => {
                        t.again = false;
                        t.queue = calls;
                    }
                    Ok(Reply::Final(text)) => {
                        chat.messages
                            .push(json!({"role":"assistant","content":text}));
                        emit(t.event(
                            "item/completed",
                            json!({"item":{"type":"agentMessage","text":text}}),
                        ));
                        active.take().unwrap().finish(&mut emit, "completed", "");
                    }
                    Err(e) => {
                        active.take().unwrap().finish(&mut emit, "failed", &e);
                        let _ = worker.send(Work::End);
                    }
                }
            }
        }
        let Some(t) = active
            .as_mut()
            .filter(|t| t.pending.is_none() && t.running.is_none() && !t.await_update)
        else {
            continue;
        };
        let chat = chats.iter().find(|c| c.id == t.chat).unwrap();
        serial += 1;
        if !t.queue.is_empty() {
            let mut call = t.queue.remove(0);
            call["id"] = json!(format!("call_{serial}"));
            let f = &call["function"];
            let mut args: Value = serde_json::from_str(f["arguments"].as_str().unwrap()).unwrap();
            if !t.queue.is_empty() {
                args.as_object_mut().unwrap().remove("last");
            }
            let mut msg = t.event(
                "item/tool/call",
                json!({"callId":call["id"],"tool":f["name"],"arguments":args}),
            );
            msg["id"] = json!(serial);
            t.pending = Some((serial, call));
            emit(msg);
        } else {
            if chat.messages.len() > 180 {
                let _ = worker.send(Work::End);
                active.take().unwrap().finish(
                    &mut emit,
                    "failed",
                    "That took too many steps, so Flick stopped. Check what was done.",
                );
                continue;
            }
            emit(t.event("item/started", json!({"item":{"type":"agentMessage"}})));
            t.running = Some(serial);
            t.cancelled = Arc::default();
            let stream = Stream {
                serial,
                events: tx.clone(),
                cancelled: t.cancelled.clone(),
            };
            if worker.send(Work::Run(chat.clone(), stream)).is_err() {
                break;
            }
        }
    }
    if let Some(mut t) = active {
        t.cancel();
    }
    drop(worker);
    let _ = thread.join();
}

fn error(id: Value, message: impl Into<String>) -> Value {
    json!({"id":id,"error":{"message":message.into()}})
}

struct Turn {
    chat: u64,
    id: String,
    running: Option<u64>,
    cancelled: Arc<AtomicBool>,
    queue: Vec<Value>,
    pending: Option<(u64, Value)>,
    await_update: bool,
    /// The last reply couldn't be used and has been asked for again.
    again: bool,
    updates: Vec<Value>,
}
impl Turn {
    fn new(chat: u64, id: u64) -> Self {
        Self {
            chat,
            id: id.to_string(),
            running: None,
            cancelled: Arc::default(),
            queue: vec![],
            pending: None,
            await_update: false,
            again: false,
            updates: vec![],
        }
    }
    fn cancel(&mut self) {
        self.cancelled.store(true, Ordering::Release);
        self.running = None;
    }
    fn matches(&self, p: &Value, key: &str) -> bool {
        p["threadId"] == self.chat.to_string() && p[key] == self.id
    }
    fn event(&self, method: &str, mut p: Value) -> Value {
        p["threadId"] = json!(self.chat.to_string());
        p["turnId"] = json!(self.id);
        json!({"method":method,"params":p})
    }
    fn finish(mut self, emit: &mut impl FnMut(Value), status: &str, reason: &str) {
        self.cancel();
        emit(self.event(
            "turn/completed",
            json!({"turn":{"id":self.id,"status":status,"error":{"message":reason}}}),
        ));
    }
}

enum Reply {
    Calls(Vec<Value>),
    Final(String),
}

fn reserved(v: &Value) -> bool {
    match v {
        Value::Object(m) => m.iter().any(|(key, v)| key.starts_with('_') || reserved(v)),
        Value::Array(a) => a.iter().any(reserved),
        _ => false,
    }
}

/// Convert Flick's private attachment representation before it reaches a
/// provider. File paths are never sent to a model server. A missing picture is
/// represented as untrusted text so the model can explain the limitation.
fn input_content(input: &Value) -> Option<Value> {
    let rows = input.as_array()?;
    let mut parts = Vec::new();
    for row in rows {
        match row["type"].as_str() {
            Some("text") | None if row["text"].is_string() => {
                let text = row["text"].as_str()?.to_owned();
                if !text.is_empty() {
                    parts.push(json!({"type":"text", "text":text}));
                }
            }
            Some("localImage") => {
                let path = row["path"].as_str();
                let image = path.and_then(|p| {
                    let bytes = std::fs::read(p).ok()?;
                    if bytes.len() > 8 * 1024 * 1024 { return None; }
                    let ext = std::path::Path::new(p).extension().and_then(|e| e.to_str()).unwrap_or("png").to_ascii_lowercase();
                    let mime = match ext.as_str() {
                        "jpg" | "jpeg" => "image/jpeg",
                        "gif" => "image/gif",
                        "webp" => "image/webp",
                        "heic" | "heif" => "image/heic",
                        _ => "image/png",
                    };
                    Some(json!({"type":"image_url", "image_url":{"url":format!("data:{mime};base64,{}",crate::text::base64(&bytes))}}))
                });
                parts.push(image.unwrap_or_else(
                    || json!({"type":"text", "text":"[An attached picture could not be read.]"}),
                ));
            }
            _ => {}
        }
    }
    if parts.is_empty() {
        return None;
    }
    if parts.len() == 1 && parts[0]["type"] == "text" {
        Some(parts.remove(0)["text"].clone())
    } else {
        Some(Value::Array(parts))
    }
}

fn validate(chat: &Chat, message: Value) -> Result<Reply> {
    if let Some(calls) = message["tool_calls"].as_array().filter(|a| !a.is_empty()) {
        if calls.len() > 16 {
            return Err(LARGE.into());
        }
        let mut checked = vec![];
        for call in calls {
            let f = &call["function"];
            let Some(name) = f["name"]
                .as_str()
                .filter(|s| s.starts_with(crate::prompts::TOOL_PREFIX))
            else {
                return Err("The AI tried something Flick doesn’t allow, so it was stopped.".into());
            };
            let Some(tool) = chat.tools().iter().find(|t| t["name"] == name) else {
                return Err("The AI got mixed up, so nothing was done. Try again.".into());
            };
            let args = match f["arguments"].as_str() {
                Some(s) => serde_json::from_str::<Value>(s).map_err(|_| BAD)?,
                None => f["arguments"].clone(),
            };
            if !args.is_object()
                || reserved(&args)
                || tool["inputSchema"]["required"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .any(|k| args[k.as_str().unwrap_or("")].is_null())
            {
                return Err(
                    "The AI got mixed up, so nothing was done. Try again.".into(),
                );
            }
            checked.push(
                json!({"type":"function","function":{"name":name,"arguments":args.to_string()}}),
            );
        }
        return Ok(Reply::Calls(checked));
    }
    let text = message["content"].as_str().ok_or(BAD)?.trim();
    let text = text.rsplit_once("</think>").map_or(text, |(_, s)| s).trim();
    let text = text.trim_start_matches("```json").trim_matches('`').trim();
    let body: Value = serde_json::from_str(text).map_err(|_| BAD)?;
    if chat.options["baseInstructions"] == crate::prompts::JUDGE_BASE {
        if !matches!(
            body["verdict"].as_str(),
            Some("complete" | "incomplete" | "uncertain")
        ) {
            return Err(BAD.into());
        }
    } else if !body["reply"].is_string() || crate::outcome::parse(text).is_err() {
        return Err(BAD.into());
    }
    Ok(Reply::Final(text.into()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn chat() -> Chat {
        Chat {
            id: 1,
            turn: 2,
            options: json!({
                "baseInstructions": "You are Flick",
                "developerInstructions": "Return JSON",
                "dynamicTools": [{"name":"flick_pc_state", "inputSchema":{"type":"object","required":["app"]}}]
            }),
            effort: String::new(),
            messages: vec![],
        }
    }

    #[test]
    fn only_advertised_flick_controls_are_accepted() {
        let c = chat();
        assert!(validate(&c, json!({"tool_calls":[{"function":{"name":"flick_pc_state","arguments":{"app":"Notepad"}}}]})).is_ok());
        assert!(validate(
            &c,
            json!({"tool_calls":[{"function":{"name":"flick_pc_shell","arguments":{}}}]})
        )
        .is_err());
        assert!(validate(
            &c,
            json!({"tool_calls":[{"function":{"name":"state","arguments":{"app":"Notepad"}}}]})
        )
        .is_err());
    }

    #[test]
    fn forged_agreement_and_nested_control_keys_are_rejected() {
        let c = chat();
        for args in [
            json!({"app":"Notepad","_agreed":true}),
            json!({"app":"Notepad","nested":{"_approved":true}}),
            json!({"_agreed":true}),
        ] {
            assert!(validate(
                &c,
                json!({"tool_calls":[{"function":{"name":"flick_pc_state","arguments":args}}]})
            )
            .is_err());
        }
    }

    #[test]
    fn final_turn_must_match_flick_schema() {
        let c = chat();
        assert!(validate(&c, json!({"content":"{\"result\":\"done\",\"reply\":\"ok\",\"quote\":\"\",\"goal\":\"x\"}"})).is_ok());
        assert!(validate(&c, json!({"content":"I did it"})).is_err());
        assert!(validate(
            &c,
            json!({"content":"{\"result\":\"done\",\"reply\":[],\"quote\":\"\",\"goal\":\"x\"}"})
        )
        .is_err());
    }

    #[test]
    fn a_reply_in_the_wrong_form_is_asked_for_once_more() {
        struct Slips(Vec<&'static str>);
        impl Engine for Slips {
            fn check(&mut self, _: &Value) -> Result<Vec<crate::providers::Model>> { Ok(vec![]) }
            fn complete(&mut self, chat: &Chat, _: &Stream) -> Result<Value> {
                let asked = chat.messages.last().unwrap()["content"].as_str().unwrap().contains("could not use your last reply");
                assert_eq!(asked, self.0.len() == 1);
                Ok(json!({"content": self.0.remove(0)}))
            }
        }
        let good = r#"{"result":"done","reply":"41","quote":"","goal":"x"}"#;
        for (replies, status) in [(vec!["41", good], "completed"), (vec!["41", "41"], "failed")] {
            let ((read, mut write), (heard, said)) = (std::io::pipe().unwrap(), std::io::pipe().unwrap());
            let adapter = std::thread::spawn(move || run(Slips(replies), std::io::BufReader::new(read), said));
            let mut heard = std::io::BufReader::new(heard).lines().map_while(std::result::Result::ok);
            for line in [json!({"id":1,"method":"account/read"}), json!({"id":2,"method":"thread/start","params":{"baseInstructions":"x"}}), json!({"id":3,"method":"turn/start","params":{"threadId":"1","input":[{"type":"text","text":"17 plus 24?"}]}})] {
                writeln!(write, "{line}").unwrap();
                assert!(heard.next().unwrap().contains(&format!("\"id\":{}", line["id"])));
            }
            let end = heard.find(|l| l.contains("turn/completed")).unwrap();
            assert!(end.contains(&format!("\"status\":\"{status}\"")), "{end}");
            drop(write);
            adapter.join().unwrap();
        }
    }

    #[test]
    fn attachments_are_materialized_without_leaking_the_path() {
        let path = std::env::temp_dir().join(format!("flick-adapter-{}.png", std::process::id()));
        std::fs::write(&path, b"not a real picture").unwrap();
        let input = json!([{"type":"text","text":"look"},{"type":"localImage","path":path}]);
        let converted = input_content(&input).unwrap().to_string();
        let path_text = path.to_string_lossy().to_string();
        let _ = std::fs::remove_file(&path);
        assert!(converted.contains("data:image/png;base64"));
        assert!(!converted.contains(&path_text));
    }
}
