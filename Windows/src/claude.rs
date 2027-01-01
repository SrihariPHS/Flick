//! Adapter for the user's native Claude CLI. No built-in tools and no persistent history.
//! Flick's own controls are real tools to it, as on the Mac: Claude starts `Flick.exe --controls`, which passes every
//! call on to the program here. So it can ask for several at once, and no step has to be written out as an answer.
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

impl Cli {
    fn command(&self) -> Command {
        let mut cmd = Command::new(&self.program);
        cmd.args(&self.script).current_dir(std::env::temp_dir()).creation_flags(CREATE_NO_WINDOW.0);
        cmd
    }

    pub fn signed_in(&self) -> Option<bool> {
        crate::login::signed_in(self.command())
    }
}

pub fn find() -> Option<Cli> {
    if crate::helper::claude_ready() {
        return Some(Cli { program: crate::helper::claude_exe(), script: None });
    }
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
    Login(u64, crate::login::Notice),
    Line(u64, Value),
    Closed(u64),
    /// Claude's side of the controls: who asks, for which conversation, and where the reply goes.
    Control(u64, Value, std::sync::Arc<std::net::TcpStream>),
    Quit,
}

/// Where the controls are reached, and the word that proves who asks.
struct Door { port: u16, word: String }
const DOOR: &str = "FLICK_CONTROLS";

/// `Flick.exe --controls`: what Claude says goes to the Flick that started it, and back.
pub fn controls() {
    let Some((port, word)) = std::env::var(DOOR).ok().and_then(|d| d.split_once(':').map(|(p, w)| (p.parse::<u16>().unwrap_or(0), w.to_string()))) else { return };
    let Ok(mut to) = std::net::TcpStream::connect(("127.0.0.1", port)) else { return };
    let _ = to.set_nodelay(true);
    if writeln!(to, "{word}").is_err() { return; }
    let Ok(from) = to.try_clone() else { return };
    std::thread::spawn(move || {
        for line in std::io::BufReader::new(from).lines().map_while(Result::ok) { println!("{line}"); }
        std::process::exit(0);
    });
    for line in std::io::stdin().lock().lines().map_while(Result::ok) {
        if writeln!(to, "{line}").is_err() { return; }
    }
}

/// Only for this PC and only with the word, which is new each time.
fn open_door(tx: &std::sync::mpsc::Sender<Input>) -> Option<Door> {
    let listener = std::net::TcpListener::bind(("127.0.0.1", 0)).ok()?;
    let word: String = (0..2).map(|_| format!("{:032x}", windows::core::GUID::new().map(|g| g.to_u128()).unwrap_or_default())).collect();
    let door = Door { port: listener.local_addr().ok()?.port(), word: word.clone() };
    let tx = tx.clone();
    std::thread::spawn(move || {
        for link in listener.incoming().flatten() {
            let (tx, word) = (tx.clone(), word.clone());
            std::thread::spawn(move || {
                let _ = link.set_nodelay(true);
                let Ok(reading) = link.try_clone() else { return };
                let mut lines = std::io::BufReader::new(reading.take(64 << 20)).lines().map_while(Result::ok);
                // "word number": the number is the conversation it belongs to.
                let Some(n) = lines.next().and_then(|l| l.strip_prefix(&word).and_then(|n| n.strip_prefix('-')).and_then(|n| n.parse().ok())) else { return };
                let link = std::sync::Arc::new(link);
                for line in lines {
                    let Ok(v) = serde_json::from_str(&line) else { continue };
                    if tx.send(Input::Control(n, v, link.clone())).is_err() { return; }
                }
            });
        }
    });
    Some(door)
}
fn tell(link: &std::net::TcpStream, v: Value) {
    let mut link = link;
    let _ = writeln!(link, "{v}");
}
/// Why Claude stopped, in plain words. Only a real limit is called one: then Flick keeps the request for later.
fn trouble(said: &str) -> String {
    let low = said.to_ascii_lowercase();
    if low.contains("context") { return "That got too long for Claude. Ask for the rest as a new request.".into(); }
    if ["usage limit", "limit reached", "hit your limit", "out of credit", "credit balance"].iter().any(|w| low.contains(w)) {
        return format!("Claude’s usage limit is reached{}.", low.find("reset").map(|i| format!(", it {}", crate::text::clip(said[i..].trim_end_matches('.'), 60))).unwrap_or_default());
    }
    if ["/login", "log in", "not logged in", "authenticat", "401", "oauth", "invalid api key", "sign in again", "token expired"].iter().any(|w| low.contains(w)) { return "Sign in to Claude again, then ask once more.".into(); }
    if ["overloaded", "529", "500", "503"].iter().any(|w| low.contains(w)) { return "Claude is busy right now. Try again in a moment.".into(); }
    "Claude couldn’t answer. Try again.".into()
}
#[test]
fn only_a_limit_is_called_a_limit() {
    assert_eq!(trouble("You've hit your limit · resets 6pm."), "Claude’s usage limit is reached, it resets 6pm.");
    assert!(trouble("Invalid API key · Please run /login").starts_with("Sign in"));
    assert!(!trouble("Context limit reached").contains("usage"));
    assert!(!trouble("API Error: 400 tools.3: bad schema").contains("limit"));
}
/// Flick's controls as Claude reads them.
fn listed(tools: &Value) -> Value {
    json!({"tools": tools.as_array().into_iter().flatten().map(|t| json!({"name": t["name"], "description": t["description"], "inputSchema": t["inputSchema"]})).collect::<Vec<_>>()})
}
const STALE: &str = "Not run. A wait failed or the user corrected or denied a step. Check the result and the current request. Never retry a denied step.";
fn refused(why: &str) -> Value { json!({"content": [{"type": "text", "text": why}], "isError": true}) }
/// What came of a control, and what the person added meanwhile.
fn outcome(result: &Value, added: Vec<Value>) -> Value {
    let mut content = vec![];
    for item in result["contentItems"].as_array().into_iter().flatten() {
        if let Some(text) = item["text"].as_str() { content.push(json!({"type":"text","text":text})); }
        if let Some((kind, data)) = item["imageUrl"].as_str().and_then(|x| x.strip_prefix("data:")).and_then(|x| x.split_once(";base64,")) {
            content.push(json!({"type":"image","mimeType":kind,"data":data}));
        }
    }
    for text in added.iter().filter_map(|a| a["text"].as_str()) {
        content.push(json!({"type":"text","text":format!("The user says now, and it counts more than what they said before: {text}")}));
    }
    if content.is_empty() { content.push(json!({"type":"text","text":"done"})); }
    json!({"content": content, "isError": result["success"] == false})
}

#[test]
fn a_control_answers_with_words_pictures_and_what_was_added() {
    let said = outcome(&json!({"success": true, "contentItems": [{"type":"inputText","text":"did: 1"}, {"type":"inputImage","imageUrl":"data:image/png;base64,AAAA"}]}), vec![json!({"type":"text","text":"blue instead"})]);
    assert_eq!(said["content"][1], json!({"type":"image","mimeType":"image/png","data":"AAAA"}));
    assert!(said["content"][2]["text"].as_str().unwrap().ends_with("blue instead") && said["isError"] == false);
    assert_eq!(listed(&json!([{"name":"flick_pc_act","description":"d","inputSchema":{"type":"object"},"type":"function"}]))["tools"][0], json!({"name":"flick_pc_act","description":"d","inputSchema":{"type":"object"}}));
}
#[test]
fn only_the_one_with_the_word_gets_in() {
    let (tx, rx) = channel();
    let door = open_door(&tx).unwrap();
    for (word, gets) in [(format!("{}-7", door.word), true), ("guess-7".to_string(), false), (format!("{}x-7", door.word), false)] {
        let mut link = std::net::TcpStream::connect(("127.0.0.1", door.port)).unwrap();
        writeln!(link, "{word}\n{}", json!({"id":1,"method":"ping"})).unwrap();
        let got = rx.recv_timeout(std::time::Duration::from_millis(if gets { 3000 } else { 300 }));
        assert_eq!(matches!(got, Ok(Input::Control(7, ..))), gets, "{word}");
    }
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
fn spawn(exe: &Cli, opts: &Value, params: &Value, door: Option<&Door>, n: u64) -> std::io::Result<Child> {
    let model = match opts["model"].as_str() {
        Some("claude-opus") => "opus",
        Some("claude-haiku") => "haiku",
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
    let mut command = exe.command();
    let mut controls: Vec<String> = vec![];
    if let (Some(door), true) = (door, opts["dynamicTools"].as_array().is_some_and(|a| !a.is_empty())) {
        prompt.push_str("\nThe controls are your tools. Ask for several at once when none of them needs to see what another one did. For a command such as open, type, set, move or make, put last:true on the one call that completes it, also when it is the very first: Flick then sees for itself that it worked and ends the request at once, which saves the user seconds. Not for a question, or when you have to judge what comes back. Otherwise the final answer is one JSON object of that schema and nothing else, with goal left empty and quote only for an answer you read somewhere.");
        let me = std::env::current_exe()?;
        let servers = json!({"mcpServers": {"pc": {"command": me, "args": ["--controls"], "env": {DOOR: format!("${{{DOOR}}}")}}}});
        // The word is handed over where other programs cannot read it, unlike a command line.
        command.env(DOOR, format!("{}:{}-{n}", door.port, door.word));
        controls = vec!["--mcp-config".into(), servers.to_string(), "--allowedTools".into(), "mcp__pc".into()];
    }
    command
        .env("CLAUDE_CODE_DISABLE_FAST_MODE", "1")
        // Their own settings must not slow every step down, and nothing is asked of a model but the request itself.
        // (Learned from BUA Dive, MIT, github.com/AliSharjeell/BUADive.)
        .env("CLAUDE_CODE_EFFORT_LEVEL", effort)
        .env("DISABLE_NON_ESSENTIAL_MODEL_CALLS", "1")
        // A control may wait for the person's yes, or for two hours for something to happen on screen.
        .env("MCP_TOOL_TIMEOUT", "7500000")
        .env("CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT", "7500000")
        .env("MAX_MCP_OUTPUT_TOKENS", "60000")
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
            "--disable-slash-commands",
            "--no-session-persistence",
            "--system-prompt",
            &prompt,
        ])
        .args(&controls)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
}
/// Claude as a running program, whose lines come in through `tx`.
fn launch(exe: &Cli, config: &Value, params: &Value, tx: &std::sync::mpsc::Sender<Input>, door: Option<&Door>, current: u64) -> Option<Child> {
    let mut process = spawn(exe, config, params, door, current).ok()?;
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
    let door = open_door(&tx);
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
    let mut login: Option<crate::login::Login> = None;
    let mut login_request = Value::Null;
    let mut attempt = 0u64;
    let mut config = Value::Null;
    let (mut generation, mut serial) = (0u64, 0u64);
    let (mut thread, mut turn) = (String::new(), String::new());
    let mut child = None;
    // The independent check has no tools. Keep the original CLI session for
    // the next turn, including its history, instead of sending work to the judge.
    let mut worker: Option<(String, Value, u64, Option<Child>)> = None;
    // Flick's number, Claude's, where the reply goes, and whether later steps depend on a wait.
    let mut pending: Vec<(u64, Value, std::sync::Arc<std::net::TcpStream>, bool)> = vec![];
    let mut tools = Value::Null;
    // Calls that wait for the one before. Each is judged by what that one came to, and only one can wait for a yes.
    let mut queue: std::collections::VecDeque<(Value, Value, Value, std::sync::Arc<std::net::TcpStream>)> = Default::default();
    // They said something, or said no, since Claude last thought: what it had planned before that is off.
    let mut stale = false;
    // The message its newest calls came in, and how many there were.
    let mut batch = (String::new(), 0usize);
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
            Input::Login(n, notice) if n == attempt && login.is_some() => {
                let key = n.to_string();
                match notice {
                    crate::login::Notice::Page(url, opened) => {
                        send(json!({"id":login_request.take(),"result":{"loginId":key,"authUrl":url,"browserOpened":opened}}));
                    }
                    crate::login::Notice::Finished => {
                        let success = login.take().is_some_and(|mut p| p.success());
                        if login_request.is_null() {
                            send(json!({"method":"account/login/completed","params":{"loginId":key,"success":success}}));
                        } else if success {
                            // No page was needed. Let the host verify with auth status as usual.
                            send(json!({"id":login_request.take(),"result":{"checkAccount":true}}));
                        } else {
                            send(json!({"id":login_request.take(),"error":{"message":"Sign-in didn’t finish."}}));
                        }
                    }
                }
            }
            Input::Host(v) => {
                let id = &v["id"];
                let params = &v["params"];
                match v["method"].as_str() {
                    Some("initialize") => send(json!({"id":id,"result":{}})),
                    Some("account/read") => match exe.signed_in() {
                        Some(true) => {
                            login = None;
                            send(json!({"id":id,"result":{"account":{"type":"claude"},"requiresOpenaiAuth":true}}));
                        }
                        Some(false) => send(json!({"id":id,"result":{"account":null,"requiresOpenaiAuth":true}})),
                        None => send(json!({"id":id,"error":{"message":"Claude couldn’t check your account."}})),
                    },
                    Some("account/login/start") => {
                        // The old model process must not keep a rejected sign-in.
                        stop(&mut child);
                        if let Some((_, _, _, mut previous)) = worker.take() { stop(&mut previous); }
                        attempt += 1;
                        let (n, output) = (attempt, tx.clone());
                        login_request = id.clone();
                        login = crate::login::Login::start(exe.command(), move |notice| {
                            let _ = output.send(Input::Login(n, notice));
                        }).ok();
                        if login.is_none() {
                            send(json!({"id":login_request.take(),"error":{"message":"Claude couldn’t start."}}));
                        }
                    }
                    Some("account/login/code") => {
                        if params["loginId"] == attempt.to_string() {
                            if let (Some(p), Some(code)) = (login.as_mut(), params["code"].as_str()) {
                                if p.submit(code).is_err() {
                                    login = None;
                                    send(json!({"method":"account/login/completed","params":{"loginId":params["loginId"],"success":false}}));
                                }
                            }
                        }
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
                        if config["dynamicTools"].as_array().is_some_and(|a| !a.is_empty()) { tools = config["dynamicTools"].clone(); }
                        pending.clear();
                        for (asked, _, _, link) in queue.drain(..) { tell(&link, json!({"jsonrpc":"2.0","id":asked,"result":refused("Stopped. Do nothing more.")})); }
                        stale = false;
                        correction.clear();
                        send(json!({"id":id,"result":{"thread":{"id":thread}}}));
                        // Asked for ahead of the request, which then finds it ready.
                        if params["effort"].is_string() {
                            child = launch(&exe, &config, params, &tx, door.as_ref(), generation);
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
                            child = launch(&exe, &config, params, &tx, door.as_ref(), generation);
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
                        pending.clear();
                        for (asked, _, _, link) in queue.drain(..) { tell(&link, json!({"jsonrpc":"2.0","id":asked,"result":refused("Stopped. Do nothing more.")})); }
                        stale = false;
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
                    None => {
                        let Some(at) = pending.iter().position(|p| Some(p.0) == id.as_u64()) else { continue };
                        let (_, asked, link, watch) = pending.remove(at);
                        // Pictures they added wait for the end of the turn, where they fit.
                        let (words, rest) = std::mem::take(&mut correction).into_iter().partition(|c: &Value| c["text"].is_string());
                        correction = rest;
                        let changed = !words.is_empty();
                        let result = if v["error"].is_object() { json!({"success": false, "contentItems": [{"text": v["error"]["message"]}]}) } else { v["result"].clone() };
                        let no = result["success"] == false && result["contentItems"][0]["text"].as_str().is_some_and(|t| t.contains("The user denied it"));
                        tell(&link, json!({"jsonrpc":"2.0","id":asked,"result":outcome(&result, words)}));
                        stale |= changed || no || watch && result["success"] != true;
                        if stale {
                            for (asked, _, _, link) in queue.drain(..) { tell(&link, json!({"jsonrpc":"2.0","id":asked,"result":refused(STALE)})); }
                        } else if let Some((asked, name, args, link)) = queue.pop_front() {
                            serial += 1;
                            pending.push((serial, asked, link, name == "flick_pc_watch"));
                            send(json!({"id":serial,"method":"item/tool/call","params":{"threadId":thread,"turnId":turn,"callId":format!("c{serial}"),"tool":name,"arguments":args}}));
                        }
                    }
                    _ => {}
                }
            }
            Input::Control(n, v, link) => {
                let id = v["id"].clone();
                let answer = |result: Value| tell(&link, json!({"jsonrpc":"2.0","id":id,"result":result}));
                match v["method"].as_str() {
                    _ if id.is_null() => {}
                    Some("initialize") => answer(json!({"protocolVersion": v["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "flick", "version": env!("CARGO_PKG_VERSION")}})),
                    Some("tools/list") => answer(listed(&tools)),
                    Some("tools/call") => {
                        let (name, args) = (v["params"]["name"].clone(), &v["params"]["arguments"]);
                        if n != generation || turn.is_empty() {
                            answer(refused("Stopped. Do nothing more."));
                        } else if !tools.as_array().is_some_and(|a| a.iter().any(|x| x["name"] == name)) {
                            answer(refused("There is no such control."));
                        } else if stale {
                            answer(refused(STALE));
                        } else {
                            let mut args = if args.is_object() { args.clone() } else { json!({}) };
                            // One of several is not the end of it.
                            if batch.1 > 1 { if let Some(a) = args.as_object_mut() { a.remove("last"); } }
                            if !pending.is_empty() { queue.push_back((id.clone(), name, args, link.clone())); continue; }
                            serial += 1;
                            pending.push((serial, id.clone(), link.clone(), name == "flick_pc_watch"));
                            send(json!({"id":serial,"method":"item/tool/call","params":{"threadId":thread,"turnId":turn,"callId":format!("c{serial}"),"tool":name,"arguments":args}}));
                        }
                    }
                    Some("ping") => answer(json!({})),
                    _ => tell(&link, json!({"jsonrpc":"2.0","id":id,"error":{"code":-32601,"message":"Not available"}})),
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
                if data["type"] == "assistant" {
                    let (m, calls) = (&data["message"], data["message"]["content"].as_array().map_or(0, |c| c.iter().filter(|c| c["type"] == "tool_use").count()));
                    let of = m["id"].as_str().unwrap_or("");
                    if batch.0 != of { batch = (of.to_string(), 0); stale = false; }
                    batch.1 += calls;
                }
                if data["type"] != "result" {
                    continue;
                }
                if data["is_error"] == true {
                    let said = data["result"].as_str().unwrap_or("").trim();
                    finish(&thread, &turn, "failed", &trouble(said));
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
                // Plain words are an answer too: what it said is what it means.
                let body = match crate::turn::answer(body) {
                    Some((said, body)) if said["tool"].is_null() => body,
                    _ if config["dynamicTools"].as_array().is_none_or(|a| a.is_empty()) => body.to_string(),
                    _ if body.is_empty() || body.starts_with('{') => {
                        // Once per request it may send its answer again.
                        if again != turn && write(&mut child, json!("That was not one complete JSON object of the schema. Send the final answer again as one JSON object and nothing else. Controls are used as tools, never written out.")) {
                            again = turn.clone();
                            continue;
                        }
                        finish(&thread, &turn, "failed", "Claude’s answer got garbled. Try again.");
                        turn.clear();
                        continue;
                    }
                    _ => json!({"result": if body.ends_with('?') { "ask" } else { "done" }, "reply": body, "quote": "", "goal": ""}).to_string(),
                };
                send(json!({"method":"item/completed","params":{"threadId":thread,"turnId":turn,"item":{"type":"agentMessage","text":body}}}));
                finish(&thread, &turn, "completed", "");
                turn.clear();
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
