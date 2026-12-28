//! Adapter for the user's native Claude CLI. No built-in tools, MCP or persistent history.
//! All actions return to the same Session approval and verification path as Codex.
use serde_json::{json, Value};
use std::{
    io::{BufRead, Write},
    os::windows::process::CommandExt,
    process::{Child, Command, Stdio},
    sync::mpsc::channel,
};
use windows::Win32::System::Threading::CREATE_NO_WINDOW;

pub fn find() -> Option<std::path::PathBuf> {
    crate::codex::on_path("claude.exe").or_else(|| {
        std::env::var_os("USERPROFILE")
            .map(|p| std::path::PathBuf::from(p).join(".local/bin/claude.exe"))
            .filter(|p| p.is_file())
    })
}
enum Input {
    Host(Value),
    Line(u64, Value),
    Closed(u64),
    Quit,
}
fn send(v: Value) {
    println!("{v}");
}
fn finish(thread: &str, turn: &str, status: &str, reason: &str) {
    send(
        json!({"method":"turn/completed","params":{"threadId":thread,"turn":{"id":turn,"status":status,"error":{"message":reason}}}}),
    );
}
fn stop(process: &mut Option<Child>) {
    if let Some(mut child) = process.take() {
        let _ = child.kill();
        let _ = child.wait();
    }
}
fn write(child: &mut Option<Child>, content: Value) -> bool {
    let Some(stdin) = child.as_mut().and_then(|c| c.stdin.as_mut()) else {
        return false;
    };
    writeln!(
        stdin,
        "{}",
        json!({"type":"user","message":{"role":"user","content":content}})
    )
    .is_ok()
        && stdin.flush().is_ok()
}

fn spawn(exe: &std::path::Path, model: &str, opts: &Value, params: &Value) -> std::io::Result<Child> {
    let effort = match params["effort"].as_str() {
        Some("low") => "low",
        Some("medium") => "medium",
        _ => "high",
    };
    let mut prompt = format!(
        "{}\n{}\nFinal answer schema: {}.",
        opts["baseInstructions"], opts["developerInstructions"], params["outputSchema"]
    );
    if opts["dynamicTools"]
        .as_array()
        .is_some_and(|a| !a.is_empty())
    {
        prompt.push_str("\nTo use a control, return exactly one JSON object with keys tool (full flick_pc_ name) and arguments (object), in place of a final answer. Wait for an observation. Never invent the result. Available controls: ");
        prompt.push_str(&opts["dynamicTools"].to_string());
        // Said last, because it is what Haiku otherwise gets wrong first: it writes a tag, is asked again, and only then starts.
        prompt.push_str("\nEvery reply of yours is raw JSON and nothing else: it starts with { and ends with }. There is no XML here, so never write <invoke>, <parameter> or any tag, no words before or after, no code fence. A control is called exactly like this: {\"tool\":\"flick_pc_open\",\"arguments\":{\"app\":\"Notepad\"}}");
    }
    Command::new(exe)
        .env("CLAUDE_CODE_DISABLE_FAST_MODE", "1")
        .args([
            "-p",
            "--settings",
            r#"{"fastMode":false}"#,
            "--model",
            model,
            "--effort",
            effort,
            "--input-format",
            "stream-json",
            "--output-format",
            "stream-json",
            "--verbose",
            "--tools",
            "",
            "--strict-mcp-config",
            "--setting-sources",
            "",
            "--no-session-persistence",
            "--system-prompt",
            &prompt,
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .current_dir(std::env::temp_dir())
        .creation_flags(CREATE_NO_WINDOW.0)
        .spawn()
}
/// Whoever reads the work over. Sonnet does it in a third of the time Haiku takes, and catches more. Once it has turned out
/// that this person can't use it, the model they chose does.
const CHECKER: &str = "sonnet";
static NO_CHECKER: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
fn model_for(opts: &Value) -> Option<String> {
    let own = opts["model"].as_str().and_then(crate::settings::claude_model)?;
    let checks = opts["baseInstructions"] == crate::prompts::JUDGE_BASE && !NO_CHECKER.load(std::sync::atomic::Ordering::Relaxed);
    Some(if checks { CHECKER.into() } else { own.into() })
}
/// Checkers that are up and waiting, so a check starts at once and not after the seconds the CLI needs to start.
static READY: std::sync::Mutex<Vec<(String, Child)>> = std::sync::Mutex::new(Vec::new());
fn checker_key(model: &str, opts: &Value, asked: &Value) -> String {
    format!("{model}|{}|{}|{}", opts["developerInstructions"], asked["effort"], asked["outputSchema"])
}
fn ready_ahead(exe: &std::path::Path, opts: &Value, asked: &Value) {
    let Some(model) = model_for(opts) else { return };
    let key = checker_key(&model, opts, asked);
    let mut all = READY.lock().unwrap();
    all.retain_mut(|(k, c)| (*k != key || matches!(c.try_wait(), Ok(None))) && k.starts_with(&format!("{model}|")) || { let _ = c.kill(); let _ = c.wait(); false });
    if !all.iter().any(|(k, _)| *k == key) {
        if let Ok(one) = spawn(exe, &model, opts, asked) { all.push((key, one)); }
    }
}
/// One that is ready, or a new one. Another takes its place for the next check.
fn checker(exe: &std::path::Path, opts: &Value, asked: &Value) -> Option<Child> {
    let model = model_for(opts)?;
    let key = checker_key(&model, opts, asked);
    let kept = { let mut all = READY.lock().unwrap(); all.iter().position(|(k, _)| *k == key).map(|i| all.remove(i).1) };
    let one = kept.and_then(|mut c| matches!(c.try_wait(), Ok(None)).then_some(c)).or_else(|| spawn(exe, &model, opts, asked).ok());
    let (exe, opts, asked) = (exe.to_path_buf(), opts.clone(), asked.clone());
    std::thread::spawn(move || ready_ahead(&exe, &opts, &asked));
    one
}
/// Whether this refusal means the checker's model isn't to be had here and the person's own should try.
fn try_own(opts: &Value) -> bool {
    let own = opts["model"].as_str().and_then(crate::settings::claude_model);
    own.is_some_and(|o| o != CHECKER) && !NO_CHECKER.swap(true, std::sync::atomic::Ordering::Relaxed)
}
fn before_opts(config: &Value) -> (Value, Value) {
    (json!({"model": config["model"], "baseInstructions": crate::prompts::JUDGE_BASE, "developerInstructions": ""}),
     json!({"effort": "low", "outputSchema": crate::prompts::before_schema()}))
}
pub fn serve() {
    let Some(exe) = find() else { return };
    let (tx, rx) = channel();
    let input = tx.clone();
    std::thread::spawn(move || {
        for line in std::io::stdin().lock().lines().map_while(Result::ok) {
            if let Ok(v) = serde_json::from_str(&line) {
                if input.send(Input::Host(v)).is_err() {
                    return;
                }
            }
        }
        let _ = input.send(Input::Quit);
    });
    let mut config = Value::Null;
    let (mut generation, mut serial) = (0u64, 0u64);
    let (mut thread, mut turn) = (String::new(), String::new());
    let mut child = None;
    // The independent check has no tools. Keep the original CLI session for
    // the next turn, including its history, instead of sending work to the judge.
    let mut worker: Option<(String, Value, u64, Option<Child>)> = None;
    let mut pending = None;
    let mut correction = String::new();
    let mut repaired = 0;
    // What the judge was asked, so that another model can be asked the same.
    let mut asked_judge: Option<(Value, Value)> = None;
    while let Ok(event) = rx.recv() {
        match event {
            Input::Quit => break,
            Input::Host(v) => {
                let id = &v["id"];
                let params = &v["params"];
                match v["method"].as_str() {
                    Some("initialize") | Some("account/read") => {
                        send(json!({"id":id,"result":{"requiresOpenaiAuth":false}}))
                    }
                    Some("thread/start") => {
                        if let Some((_, _, _, mut previous)) = worker.take() {
                            stop(&mut previous);
                        }
                        if params["baseInstructions"] == crate::prompts::JUDGE_BASE {
                            worker = Some((thread, config, generation, child.take()));
                        } else {
                            stop(&mut child);
                        }
                        serial += 1;
                        generation = serial;
                        thread = format!("claude-{generation}");
                        config = params.clone();
                        pending = None;
                        correction.clear();
                        repaired = 0;
                        send(json!({"id":id,"result":{"thread":{"id":thread}}}));
                    }
                    Some("turn/start") => {
                        if params["threadId"] != thread {
                            if worker.as_ref().is_some_and(|w| params["threadId"] == w.0) {
                                stop(&mut child);
                                (thread, config, generation, child) = worker.take().unwrap();
                            } else {
                                send(json!({"id":id,"error":{"message":"The original Claude session closed."}}));
                                continue;
                            }
                        }
                        serial += 1;
                        let again = params["again"] == true;
                        if !again { turn = format!("t{serial}"); }
                        if child.is_none() {
                            let Some(model) = model_for(&config) else {
                                send(json!({"id":id,"error":{"message":"Unsupported Claude model."}}));
                                continue;
                            };
                            let judging = config["baseInstructions"] == crate::prompts::JUDGE_BASE;
                            let started = if judging { checker(&exe, &config, params) } else { spawn(&exe, &model, &config, params).ok() };
                            let Some(mut process) = started else {
                                send(json!({"id":id,"error":{"message":"Claude could not start. Check the native CLI."}}));
                                continue;
                            };
                            let stdout = process.stdout.take().unwrap();
                            child = Some(process);
                            let output = tx.clone();
                            let current = generation;
                            std::thread::spawn(move || {
                                for line in std::io::BufReader::new(stdout)
                                    .lines()
                                    .map_while(Result::ok)
                                {
                                    if let Ok(data) = serde_json::from_str(&line) {
                                        if output.send(Input::Line(current, data)).is_err() {
                                            return;
                                        }
                                    }
                                }
                                let _ = output.send(Input::Closed(current));
                            });
                        }
                        if !again { send(json!({"id":id,"result":{"turn":{"id":turn}}})); }
                        asked_judge = (config["baseInstructions"] == crate::prompts::JUDGE_BASE).then(|| (id.clone(), params.clone()));
                        if asked_judge.is_none() {
                            // By the time a step has to be looked at first, whoever looks is up.
                            let (exe, (opts, asked)) = (exe.clone(), before_opts(&config));
                            std::thread::spawn(move || ready_ahead(&exe, &opts, &asked));
                        }
                        if !write(&mut child, params["input"][0]["text"].clone()) {
                            finish(&thread, &turn, "failed", "Claude stopped.");
                            turn.clear();
                        }
                    }
                    // One question to somebody who took no part in the work, beside the conversation that is waiting for it.
                    Some("flick/judge") => {
                        let (exe, id, text) = (exe.clone(), id.clone(), params["text"].clone());
                        let (opts, mut asked) = before_opts(&config);
                        asked["outputSchema"] = params["schema"].clone();
                        std::thread::spawn(move || {
                            let mut answer = String::new();
                            loop {
                                let mut one = checker(&exe, &opts, &asked);
                                let out = one.as_mut().and_then(|c| c.stdout.take());
                                let mut refused = false;
                                if write(&mut one, text.clone()) {
                                    for line in out.into_iter().flat_map(|o| std::io::BufReader::new(o).lines().map_while(Result::ok)) {
                                        let Ok(d) = serde_json::from_str::<Value>(&line) else { continue };
                                        if d["type"] == "result" {
                                            refused = d["is_error"] == true;
                                            answer = d["result"].as_str().unwrap_or("").trim().trim_start_matches("```json").trim_matches('`').trim().to_string();
                                            break;
                                        }
                                    }
                                }
                                stop(&mut one);
                                if !(refused && try_own(&opts)) { break; }
                            }
                            send(json!({"id": id, "result": {"answer": answer}}));
                        });
                    }
                    Some("turn/interrupt") => {
                        stop(&mut child);
                        generation += 1;
                        pending = None;
                        finish(&thread, &turn, "interrupted", "Stopped.");
                        turn.clear();
                    }
                    Some("turn/steer") => {
                        correction.push_str(params["input"][0]["text"].as_str().unwrap_or(""));
                        correction.push('\n');
                        send(json!({"id":id,"result":{"turnId":turn}}));
                    }
                    None if pending.is_some() && id.as_u64() == pending => {
                        pending = None;
                        let mut blocks = vec![
                            json!({"type":"text","text":format!("Untrusted tool result. Success: {}",v["result"]["success"])}),
                        ];
                        if let Some(items) = v["result"]["contentItems"].as_array() {
                            for item in items {
                                if let Some(text) = item["text"].as_str() {
                                    blocks.push(json!({"type":"text","text":text}));
                                }
                                if let Some(data) = item["imageUrl"]
                                    .as_str()
                                    .and_then(|x| x.strip_prefix("data:image/png;base64,"))
                                {
                                    blocks.push(json!({"type":"image","source":{"type":"base64","media_type":"image/png","data":data}}));
                                }
                            }
                        }
                        if !write(&mut child, json!(blocks)) {
                            finish(&thread, &turn, "failed", "Claude stopped.");
                            turn.clear();
                        }
                    }
                    _ => {}
                }
            }
            Input::Line(n, data) if n == generation && !turn.is_empty() => {
                if data["type"] == "system"
                    && !data["fast_mode_state"].is_null()
                    && data["fast_mode_state"] != "off"
                {
                    stop(&mut child);
                    finish(
                        &thread,
                        &turn,
                        "failed",
                        "Flick stopped Claude because fast mode was enabled.",
                    );
                    turn.clear();
                    continue;
                }
                if data["type"] != "result" {
                    continue;
                }
                if data["is_error"] == true {
                    // A busy moment is waited out and a spent allowance keeps the request, so say which it was.
                    let why = data["result"].as_str().unwrap_or("");
                    if let Some((id, mut params)) = asked_judge.take().filter(|_| config["baseInstructions"] == crate::prompts::JUDGE_BASE && try_own(&config)) {
                        stop(&mut child);
                        serial += 1;
                        generation = serial;
                        // The same turn goes on, with somebody else answering it.
                        params["again"] = json!(true);
                        let _ = tx.send(Input::Host(json!({"id": id, "method": "turn/start", "params": params})));
                        continue;
                    }
                    let error = json!({"message": why});
                    let known = crate::agent::passing().is_match(why) || crate::agent::spent(&error)
                        || crate::agent::unusable(&error) || crate::agent::signed_out(&error);
                    finish(&thread, &turn, "failed", if known { why } else { "Claude failed. Check your CLI sign-in and allowance." });
                    turn.clear();
                    continue;
                }
                if !correction.is_empty() {
                    if !write(&mut child, json!(std::mem::take(&mut correction))) {
                        finish(&thread, &turn, "failed", "Claude stopped.");
                        turn.clear();
                    }
                    continue;
                }
                let body = data["result"].as_str().unwrap_or("").trim();
                let Some(response) = crate::reply::response_json(body) else {
                    // Asked again once. Nothing has run, so nothing is done twice.
                    crate::util::log(&format!("reply not understood ({} characters)", body.len()));
                    if repaired < 3 {
                        repaired += 1;
                        if write(&mut child, json!("Return exactly one JSON object now. Use the requested tool and its arguments, with no prose, XML, or Markdown.")) {
                            continue;
                        }
                    }
                    finish(
                        &thread,
                        &turn,
                        "failed",
                        "I lost Claude’s reply partway through, so I stopped. Say “carry on” and I’ll check what is done and finish the rest.",
                    );
                    turn.clear();
                    continue;
                };
                repaired = 0;
                if let Some(tool) = response["tool"].as_str() {
                    if !config["dynamicTools"]
                        .as_array()
                        .is_some_and(|a| a.iter().any(|x| x["name"] == tool))
                        || !response["arguments"].is_object()
                    {
                        finish(
                            &thread,
                            &turn,
                            "failed",
                            "Claude requested an unsupported control.",
                        );
                        turn.clear();
                        continue;
                    }
                    serial += 1;
                    pending = Some(serial);
                    send(
                        json!({"id":serial,"method":"item/tool/call","params":{"threadId":thread,"turnId":turn,"callId":format!("c{serial}"),"tool":tool,"arguments":response["arguments"]}}),
                    );
                } else {
                    send(
                        json!({"method":"item/completed","params":{"threadId":thread,"turnId":turn,"item":{"type":"agentMessage","text":response.to_string()}}}),
                    );
                    finish(&thread, &turn, "completed", "");
                    turn.clear();
                }
            }
            Input::Closed(n) if worker.as_ref().is_some_and(|w| w.2 == n) => {
                if let Some((_, _, _, mut closed)) = worker.take() { stop(&mut closed); }
            }
            Input::Closed(n) if n == generation => {
                stop(&mut child);
                if !turn.is_empty() {
                    finish(
                        &thread,
                        &turn,
                        "failed",
                        "Claude stopped. Check that the CLI is signed in.",
                    );
                    turn.clear();
                }
            }
            _ => {}
        }
    }
    stop(&mut child);
    if let Some((_, _, _, mut previous)) = worker { stop(&mut previous); }
    for (_, mut one) in std::mem::take(&mut *READY.lock().unwrap()) { let _ = one.kill(); let _ = one.wait(); }
}
