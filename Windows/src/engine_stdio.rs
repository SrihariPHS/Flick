//! Test only (test-engines): Flick's own engine, spoken to over stdin, one JSON call per line, so that a script can drive it
//! the way the model does. In: {"id":1,"desk":0,"native":"act","args":{..},"background":false}; native "task" starts a request and "end" ends it, as
//! codex.rs does. Each desk is one of Flick's tasks, and they share the screen as they do in the app. Out: "@@" {"id","result"}.
use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::sync::mpsc::channel;

use serde_json::{json, Value};

use crate::agent::{Input, Tools};

#[test]
#[ignore]
fn engine_stdio() {
    unsafe { let _ = windows::Win32::UI::HiDpi::SetProcessDpiAwarenessContext(windows::Win32::UI::HiDpi::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2); }
    fn say(v: &Value) { let mut o = std::io::stdout().lock(); let _ = writeln!(o, "\n@@{v}"); let _ = o.flush(); }
    let mut desks: HashMap<u64, crate::desktop::Desk> = HashMap::new();
    say(&json!({"ready": true}));
    for line in std::io::stdin().lock().lines() {
        let Ok(line) = line else { break };
        let Ok(call) = serde_json::from_str::<Value>(line.trim_start_matches('\u{feff}')) else { continue };
        let (id, native) = (call["id"].clone(), call["native"].as_str().unwrap_or("").to_string());
        let desk = desks.entry(call["desk"].as_u64().unwrap_or(0)).or_insert_with(crate::desktop::Desk::new);
        if native == "task" || native == "end" {
            if native == "task" { let _ = desk.prepare(0); } else { crate::turn::leave(desk.id); }
            say(&json!({"id": id, "result": {"success": true, "contentItems": []}}));
            continue;
        }
        let (tx, rx) = channel();
        desk.run(id.clone(), native, call["args"].clone(), call["background"].as_bool() == Some(true), tx);
        std::thread::spawn(move || {
            let result = loop {
                match rx.recv() {
                    Ok(Input::ToolDone { result, .. }) => break result,
                    Ok(_) => continue,
                    Err(_) => break json!({"success": false, "contentItems": [{"type": "inputText", "text": "the engine went away"}]}),
                }
            };
            say(&json!({"id": id, "result": result}));
        });
    }
}
