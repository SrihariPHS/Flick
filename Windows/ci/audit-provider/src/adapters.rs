// Protocol-only stand-ins. Record model, effort and events, never prompts.
use serde_json::{json,Value};
use std::io::{BufRead,Write};

fn note(s: &str) {
    let path = std::env::temp_dir().join("audit-provider-log");
    let mut log = std::fs::OpenOptions::new().create(true).append(true).open(path).unwrap();
    writeln!(log, "{} {s}", std::process::id()).unwrap();
}

pub fn claude() {
    let args:Vec<_> = std::env::args().collect();
    let arg = |key:&str| &args[args.iter().position(|k| k==key).unwrap()+1];
    let judge = arg("--system-prompt").contains("independent evaluator");
    note(&format!("boot {} {} judge={judge}",arg("--model"),arg("--effort")));
    if std::env::var_os("AUDIT_FAST").is_some() {
        println!("{}",json!({"type":"system","fast_mode_state":"on"}));
    }
    for line in std::io::stdin().lock().lines().map_while(Result::ok) {
        note("input");
        let done = r#"{"result":"done","reply":"Ready","quote":"","goal":"fixture"}"#;
        let blocked = r#"{"result":"blocked","reply":"Declined","quote":"","goal":"fixture"}"#;
        let tool = r#"{"tool":"flick_pc_act","arguments":{"app":"Bench A","steps":[{"click":"Report"}]}}"#;
        let verdict = r#"{"verdict":"complete","evidence":"fixture","remaining":""}"#;
        let result = if line.contains("nested-case") { format!("Example only: {{\"example\":{tool}}}\n{blocked}") }
            else if line.contains("multiple-case") { format!("{tool}\n{done}") }
            else if line.contains("preface-case") { format!("Here is my answer. {done}") }
            else if line.contains("judge-prefix") { format!("Here is my verdict. {verdict}") }
            else if judge { verdict.to_string() } else { done.to_string() };
        println!("{}",json!({"type":"result","result":result}));
    }
}

pub fn acp() {
    let mut n=0;
    let mode = std::fs::read_to_string(std::env::temp_dir().join("audit-acp-scenario")).unwrap_or_default();
    for line in std::io::stdin().lock().lines().map_while(Result::ok) {
        let v:Value=serde_json::from_str(&line).unwrap();
        let p=&v["params"];
        let m=v["method"].as_str().unwrap();
        note(&format!("{m} {}",p["sessionId"]));
        let result = match m {
            "initialize" => json!({"protocolVersion":1,"agentCapabilities":{"sessionCapabilities":{"delete":{}}}}),
            "session/new" => {
                n+=1;
                if n==2 && mode=="stall" { note("idle-stall"); std::thread::sleep(std::time::Duration::from_secs(12)); }
                let active = if n==1 && mode=="retry" { "build" } else { "flick" };
                note(&format!("session {n} mode={active}"));
                json!({"sessionId":format!("s{n}"),"configOptions":[{"id":"mode","currentValue":active},{"id":"model","currentValue":"mock/test","options":[{"value":"mock/test","name":"Test"}]}]})
            }
            "session/prompt" => {
                let text = r#"{"result":"answer","reply":"Ready.","quote":"","goal":"fixture"}"#;
                println!("{}",json!({"jsonrpc":"2.0","method":"session/update","params":{"sessionId":p["sessionId"],"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":text}}}}));
                json!({"stopReason":"end_turn"})
            }
            _ => json!({})
        };
        println!("{}",json!({"jsonrpc":"2.0","id":v["id"],"result":result}));
    }
}
