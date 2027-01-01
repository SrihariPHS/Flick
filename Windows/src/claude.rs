//! Adapter for the user's native Claude CLI. No built-in tools, MCP or persistent history.
//! All actions return to the same Session approval and verification path as Codex.
use serde_json::{json, Value};
use std::{
    io::{BufRead, Read, Write},
    path::{Path, PathBuf},
    os::windows::process::CommandExt,
    process::{Child, Command, Stdio},
    sync::mpsc::channel,
};
use windows::Win32::System::Threading::CREATE_NO_WINDOW;

pub struct Cli {
    program: PathBuf,
    script: Option<PathBuf>,
}

pub fn find() -> Option<Cli> {
    let native = crate::codex::on_path("claude.exe").or_else(|| {
        std::env::var_os("USERPROFILE")
            .map(|p| PathBuf::from(p).join(".local/bin/claude.exe"))
            .filter(|p| p.is_file())
    });
    if let Some(program) = native { return Some(Cli { program, script: None }); }
    let shim = crate::codex::on_path("claude.cmd").unwrap_or_else(|| crate::util::roaming_app_data().join("npm/claude.cmd"));
    npm(&shim)
}

// Never pass the system prompt through cmd.exe. Look up what npm installed behind its
// shim, keeping the prompt and the two empty arguments intact even on long requests.
fn npm(shim: &Path) -> Option<Cli> {
    if !shim.is_file() { return None; }
    let dir = shim.parent()?;
    let modules = if dir.ends_with(".bin") { dir.parent()?.to_path_buf() } else { dir.join("node_modules") };
    let package = modules.join("@anthropic-ai/claude-code");
    let program = package.join("bin/claude.exe");
    // The package starts with a text placeholder until its install script has run.
    let mut magic = [0; 2];
    if std::fs::File::open(&program).and_then(|mut f| f.read_exact(&mut magic)).is_ok() && &magic == b"MZ" {
        return Some(Cli { program, script: None });
    }
    let script = package.join("cli.js");
    if !script.is_file() { return None; }
    let node = dir.join("node.exe");
    let program = if node.is_file() { node } else { crate::codex::on_path("node.exe")? };
    Some(Cli { program, script: Some(script) })
}

#[test]
fn npm_local_bin_finds_the_installed_program_and_skips_the_placeholder() {
    let root = std::env::temp_dir().join(format!("flick-claude-{}", std::process::id()));
    let shim = root.join(".bin/claude.cmd");
    let exe = root.join("@anthropic-ai/claude-code/bin/claude.exe");
    for p in [&shim, &exe] {
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(p, b"placeholder").unwrap();
    }
    assert!(npm(&shim).is_none());
    std::fs::write(&exe, b"MZ").unwrap();
    let cli = npm(&shim).unwrap();
    assert_eq!(cli.program, exe);
    assert!(cli.script.is_none());
    std::fs::remove_dir_all(root).unwrap();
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
fn spawn(exe: &Cli, opts: &Value, params: &Value) -> std::io::Result<Child> {
    let model = match opts["model"].as_str() {
        Some("claude-opus") => "opus",
        _ => "sonnet",
    };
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
    }
    Command::new(&exe.program)
        .args(&exe.script)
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
/// Claude as a running program, whose lines come in through `tx`.
fn launch(exe: &Cli, config: &Value, params: &Value, tx: &std::sync::mpsc::Sender<Input>, current: u64) -> Option<Child> {
    let mut process = spawn(exe, config, params).ok()?;
    let stdout = process.stdout.take()?;
    let output = tx.clone();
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
    Some(process)
}
/// How long a Claude with nothing to do is kept.
const IDLE: std::time::Duration = std::time::Duration::from_secs(600);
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
    let mut correction: Vec<Value> = vec![];
    let mut again = String::new();
    loop {
        let event = match rx.recv_timeout(IDLE) {
            Ok(event) => event,
            Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {
                if turn.is_empty() {
                    stop(&mut child);
                    // The one that waits beside the independent check, too. It is started again if it is needed.
                    // The end of that program is then no longer the end of its conversation.
                    if let Some(w) = worker.as_mut() { stop(&mut w.3); w.2 = 0; }
                }
                continue;
            }
            Err(_) => break,
        };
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
                        send(json!({"id":id,"result":{"thread":{"id":thread}}}));
                        // Asked for ahead of the request, which then finds it ready.
                        if params["effort"].is_string() {
                            child = launch(&exe, &config, params, &tx, generation);
                        }
                    }
                    Some("turn/start") => {
                        if params["threadId"] != thread {
                            if worker.as_ref().is_some_and(|w| params["threadId"] == w.0) {
                                stop(&mut child);
                                (thread, config, generation, child) = worker.take().unwrap();
                            } else {
                                send(json!({"id":id,"error":{"message":"Claude disconnected. Just ask again."}}));
                                continue;
                            }
                        }
                        serial += 1;
                        turn = format!("t{serial}");
                        // One started ahead may have ended while it waited.
                        if child.as_mut().is_some_and(|c| !matches!(c.try_wait(), Ok(None))) {
                            stop(&mut child);
                        }
                        if child.is_none() {
                            serial += 1;
                            generation = serial;
                            child = launch(&exe, &config, params, &tx, generation);
                            if child.is_none() {
                                send(
                                    json!({"id":id,"error":{"message":"Claude couldn’t start. Try installing Claude Code again."}}),
                                );
                                continue;
                            }
                        }
                        send(json!({"id":id,"result":{"turn":{"id":turn}}}));
                        if !write(&mut child, crate::given::for_claude(&params["input"])) {
                            finish(&thread, &turn, "failed", "Claude stopped.");
                            turn.clear();
                        }
                    }
                    Some("turn/interrupt") => {
                        stop(&mut child);
                        generation += 1;
                        pending = None;
                        finish(&thread, &turn, "interrupted", "Stopped.");
                        turn.clear();
                    }
                    Some("turn/steer") => {
                        match crate::given::for_claude(&params["input"]) {
                            Value::Array(parts) => correction.extend(parts),
                            words => correction.push(json!({"type":"text","text":words})),
                        }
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
                        "Claude’s fast mode costs extra, so Flick stopped. Turn it off in Claude, then try again.",
                    );
                    turn.clear();
                    continue;
                }
                if data["type"] != "result" {
                    continue;
                }
                if data["is_error"] == true {
                    finish(
                        &thread,
                        &turn,
                        "failed",
                        "Claude couldn’t answer. Check that you’re signed in and haven’t hit your limit.",
                    );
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
                let body = data["result"]
                    .as_str()
                    .unwrap_or("")
                    .trim()
                    .trim_start_matches("```json")
                    .trim_matches('`')
                    .trim();
                let Some((response, body)) = crate::turn::answer(body) else {
                    // Once per request it may send its answer again.
                    if again != turn && write(&mut child, json!("That was not one complete JSON object, so nothing of it was done. Send the same answer again as one JSON object and nothing else.")) {
                        again = turn.clone();
                        continue;
                    }
                    finish(
                        &thread,
                        &turn,
                        "failed",
                        "Claude’s answer got garbled. Try again.",
                    );
                    turn.clear();
                    continue;
                };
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
                            "Claude got mixed up, so nothing was done. Try again.",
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
                        json!({"method":"item/completed","params":{"threadId":thread,"turnId":turn,"item":{"type":"agentMessage","text":body}}}),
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
                        "Claude stopped. Check that you’re signed in to it.",
                    );
                    turn.clear();
                }
            }
            _ => {}
        }
    }
    stop(&mut child);
    if let Some((_, _, _, mut previous)) = worker { stop(&mut previous); }
}
