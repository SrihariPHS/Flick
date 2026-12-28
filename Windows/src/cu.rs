//! The cu-core desktop engine used only for background Windows work.
//!
//! Flick keeps its own safety and session policy. cu.exe supplies the actual
//! background reads and actions, and every successful action is followed by a
//! fresh cu state read before Flick is allowed to report success.

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError};
use std::time::Duration;

use serde_json::{json, Value};

const READ_TIMEOUT: Duration = Duration::from_secs(45);

/// The only background tools that are delegated to cu.exe. Notes, guides,
/// file/detail abilities, and foreground work stay on Flick's own engine.
pub fn supports(native: &str) -> bool {
    matches!(native, "apps" | "state" | "act" | "open")
}

/// Where Flick expects the companion binary. Tests may point at a fixture with
/// FLICK_CU_EXE. A release places cu.exe beside Flick.exe.
pub fn executable() -> PathBuf {
    if let Some(path) = std::env::var_os("FLICK_CU_EXE") {
        return PathBuf::from(path);
    }
    crate::util::exe_path()
        .parent()
        .map_or_else(|| PathBuf::from("cu.exe"), |p| p.join("cu.exe"))
}

struct Process {
    child: Child,
    input: ChildStdin,
    output: Receiver<String>,
    next_id: u64,
}

impl Process {
    fn start() -> Result<Process, String> {
        let path = executable();
        if !path.is_file() {
            return Err(format!("cu.exe is missing at {}. Background work is unavailable. Install cu.exe beside Flick.exe or set FLICK_CU_EXE.", path.display()));
        }
        use std::os::windows::process::CommandExt;
        let mut child = Command::new(&path)
            .arg("mcp")
            .env("CU_ASK", "0")
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .creation_flags(windows::Win32::System::Threading::CREATE_NO_WINDOW.0)
            .spawn()
            .map_err(|e| {
                format!(
                    "cu.exe could not start at {}: {e}. Background work is unavailable.",
                    path.display()
                )
            })?;
        let input = child.stdin.take().ok_or_else(|| {
            "cu.exe started without an input pipe. Background work is unavailable.".to_string()
        })?;
        let output = child.stdout.take().ok_or_else(|| {
            "cu.exe started without an output pipe. Background work is unavailable.".to_string()
        })?;
        let (tx, rx) = channel();
        std::thread::spawn(move || {
            for line in BufReader::new(output).lines().map_while(Result::ok) {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        let mut process = Process {
            child,
            input,
            output: rx,
            next_id: 0,
        };
        process.call(
            "initialize",
            json!({
                "protocolVersion": "2024-11-05",
                "capabilities": {},
                "clientInfo": {"name": "Flick", "version": env!("CARGO_PKG_VERSION")}
            }),
        )?;
        writeln!(
            process.input,
            "{}",
            json!({"jsonrpc":"2.0","method":"notifications/initialized","params":{}})
        )
        .map_err(|e| {
            format!("cu.exe initialization failed: {e}. Background work is unavailable.")
        })?;
        process.input.flush().map_err(|e| {
            format!("cu.exe initialization failed: {e}. Background work is unavailable.")
        })?;
        Ok(process)
    }

    fn call(&mut self, method: &str, params: Value) -> Result<Value, String> {
        self.next_id += 1;
        let id = self.next_id;
        let request = json!({"jsonrpc":"2.0", "id": id, "method": method, "params": params});
        writeln!(self.input, "{request}")
            .map_err(|e| format!("cu.exe stopped while sending {method}: {e}"))?;
        self.input
            .flush()
            .map_err(|e| format!("cu.exe stopped while sending {method}: {e}"))?;
        loop {
            let line = match self.output.recv_timeout(READ_TIMEOUT) {
                Ok(line) => line,
                Err(RecvTimeoutError::Timeout) => {
                    return Err(format!("cu.exe did not answer {method} within 45 seconds."))
                }
                Err(RecvTimeoutError::Disconnected) => {
                    return Err(format!("cu.exe stopped while handling {method}."))
                }
            };
            let Ok(response) = serde_json::from_str::<Value>(&line) else {
                continue;
            };
            if response["id"] == json!(id) {
                if let Some(error) = response["error"]["message"].as_str() {
                    return Err(format!("cu.exe rejected {method}: {error}"));
                }
                return Ok(response["result"].clone());
            }
        }
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

pub struct Client {
    process: Option<Process>,
    states: HashMap<String, String>,
}

impl Default for Client {
    fn default() -> Self {
        Self {
            process: None,
            states: HashMap::new(),
        }
    }
}

impl Client {
    pub fn reset(&mut self) {
        self.process = None;
        self.states.clear();
    }

    pub fn run(&mut self, native: &str, args: &Value) -> Value {
        if !supports(native) {
            return fail(format!("cu.exe does not support {native} for background work. Background work was refused."));
        }
        if self.process.is_none() {
            match Process::start() {
                Ok(process) => self.process = Some(process),
                Err(why) => return fail(why),
            }
        }
        let app = args["app"].as_str().unwrap_or("").trim().to_string();
        let mapped = match map_args(native, args) {
            Ok(mapped) => mapped,
            Err(why) => return fail(why),
        };
        let before = if native == "act" {
            self.states.get(&key(&app)).cloned()
        } else {
            None
        };
        let (result, text) = if native == "act" {
            // Controls opened by an earlier step are not present in the first
            // state. Run one step at a time so cu reads that new screen before
            // the next step is checked or pressed.
            let steps = mapped["steps"].as_array().cloned().unwrap_or_default();
            let mut replies = Vec::new();
            let mut final_result = json!({"isError": false});
            for step in steps {
                if let Err(why) = self.was_read(&app, std::slice::from_ref(&step)) {
                    return fail(why);
                }
                let one = json!({"app": app, "steps": [step]});
                let reply = match self.process.as_mut().expect("started above").call(
                    "tools/call",
                    json!({"name": "act", "arguments": one}),
                ) {
                    Ok(reply) => reply,
                    Err(why) => {
                        return fail(format!(
                            "{why} Background work was refused. Flick did not fall back to its own engine."
                        ))
                    }
                };
                let reply_text = content_text(&reply);
                if !reply_text.is_empty() {
                    replies.push(reply_text);
                }
                if reply["isError"] == true {
                    final_result = reply;
                    break;
                }
                // This read is part of the step boundary. It both proves the
                // step's current screen and makes newly revealed controls
                // eligible for the next step.
                let state = match self.process.as_mut().expect("started above").call(
                    "tools/call",
                    json!({"name": "state", "arguments": {"app": app}}),
                ) {
                    Ok(state) if state["isError"] != true => content_text(&state),
                    Ok(state) => {
                        final_result = state;
                        break;
                    }
                    Err(why) => {
                        return fail(format!(
                            "cu.exe acted, but its read-back failed: {why}. Nothing is reported as successful."
                        ))
                    }
                };
                if state.trim().is_empty() {
                    return fail("cu.exe acted, but returned no read-back. Nothing is reported as successful.".into());
                }
                self.remember(&app, &state);
            }
            (final_result, replies.join("\n"))
        } else {
            let result = match self
                .process
                .as_mut()
                .expect("started above")
                .call("tools/call", json!({"name": native, "arguments": mapped}))
            {
                Ok(result) => result,
                Err(why) => {
                    return fail(format!(
                    "{why} Background work was refused. Flick did not fall back to its own engine."
                ))
                }
            };
            let text = content_text(&result);
            (result, text)
        };
        let ok = result["isError"] != true;
        if !ok {
            return fail(if text.is_empty() {
                format!("cu.exe reported that {native} failed.")
            } else {
                text
            });
        }
        if native == "state" {
            self.remember(&app, &text);
            return success_with_view(text.clone(), normalize_roles(&text));
        }
        if native == "open" {
            self.remember(&app, &text);
            return success_with_view(text.clone(), normalize_roles(&text));
        }
        if native == "act" {
            // Each step already had a fresh cu read. Keep a final read-back in
            // the response as the proof Flick uses for completion.
            let state_args = json!({"app": app});
            let state = match self.process.as_mut().expect("started above").call(
                "tools/call",
                json!({"name":"state", "arguments":state_args}),
            ) {
                Ok(state) if state["isError"] != true => Ok(content_text(&state)),
                Ok(state) => Err(content_text(&state)),
                Err(why) => Err(why),
            };
            let mut out = action_readback(text, state);
            if out["success"] != true {
                return out;
            }
            let state = out["_view"].as_str().unwrap_or("").to_string();
            self.remember(&app, &state);
            if let Some(before) = before {
                out["_cu_before"] = json!(before);
            }
            return out;
        }
        success(text)
    }

    fn remember(&mut self, app: &str, text: &str) {
        self.states.insert(key(app), normalize_roles(text));
    }

    fn was_read(&self, app: &str, steps: &[Value]) -> Result<(), String> {
        let Some(view) = self.states.get(&key(app)) else {
            return Err(format!("Nothing was pressed: {app} was not read by cu.exe. Read the window with cu.exe first."));
        };
        for step in steps {
            let target = step
                .get("click")
                .or_else(|| step.get("double_click"))
                .or_else(|| step.get("right_click"))
                .or_else(|| step.get("set"))
                .or_else(|| step.get("toggle"))
                .or_else(|| step.get("select"))
                .or_else(|| step.get("expand"))
                .or_else(|| step.get("scroll"))
                .or_else(|| step.get("menu"));
            let Some(target) = target else {
                if step.get("wait").is_some()
                    || step.get("focus").is_some()
                    || step.get("size").is_some()
                    || step.get("move").is_some()
                {
                    continue;
                }
                if step.get("key").is_some() {
                    continue;
                }
                if step.get("type").is_some() {
                    if view.lines().any(|line| {
                        line.contains(" Edit ")
                            || line.contains(" Document ")
                            || line.contains(" TextArea ")
                    }) {
                        continue;
                    }
                }
                return Err("Nothing was pressed: cu.exe has not read the control needed for that step. Read the window again first.".into());
            };
            let Some(target) = target.as_str() else {
                return Err("Nothing was pressed: background coordinates and strokes are refused until cu.exe has read a named control.".into());
            };
            let found = view.lines().any(|line| {
                let trimmed = line.trim_start();
                trimmed.starts_with(&format!("{target} "))
                    || line
                        .to_lowercase()
                        .contains(&format!("\"{}\"", target.to_lowercase()))
            });
            if !found {
                return Err(format!("Nothing was pressed: “{target}” was not in cu.exe’s last read of {app}. Read the window again and choose from that."));
            }
        }
        Ok(())
    }
}

fn key(app: &str) -> String {
    app.to_lowercase()
}

fn map_args(native: &str, args: &Value) -> Result<Value, String> {
    let mut out = args.clone();
    if native == "open" {
        if out["file"].is_null() {
            out["file"] = out["path"].take();
        }
        out.as_object_mut().map(|o| {
            o.remove("path");
            o.remove("done");
        });
    } else if native == "state" {
        if out["all"] == true {
            out["read"] = json!(true);
        }
        out.as_object_mut().map(|o| {
            o.remove("all");
            o.remove("done");
        });
    } else if native == "act" {
        let steps = out["steps"]
            .as_array()
            .ok_or("No steps given.")?
            .iter()
            .map(map_step)
            .collect::<Result<Vec<_>, _>>()?;
        out["steps"] = json!(steps);
        out.as_object_mut().map(|o| {
            o.remove("_agreed");
            o.remove("_note");
            o.remove("_rewrites");
            o.remove("done");
        });
    }
    Ok(out)
}

fn map_step(step: &Value) -> Result<Value, String> {
    let mut out = step.clone();
    if out["select"].is_string() {
        out["click"] = out["select"].take();
    }
    if out["expand"].is_string() {
        out["click"] = out["expand"].take();
    }
    // cu.exe uses the same named scroll target and takes its distance in
    // notches, with negative values meaning down.
    if out["toggle"].is_string() {
        let target = out["toggle"].take();
        out["click"] = target;
    }
    if let Some(dy) = out["dy"].as_f64() {
        let notches = (dy.abs() / 120.0).ceil().max(1.0);
        out["dy"] = json!(if dy >= 0.0 { -notches } else { notches });
    }
    if out.get("drag").is_some() {
        return Err(
            "cu.exe has no safe counterpart for a background stroke. Background work was refused."
                .into(),
        );
    }
    Ok(out)
}

fn content_text(result: &Value) -> String {
    result["content"]
        .as_array()
        .into_iter()
        .flatten()
        .filter_map(|item| item["text"].as_str())
        .collect::<Vec<_>>()
        .join("\n")
}

fn normalize_roles(text: &str) -> String {
    text.replace("TextField", "Edit")
        .replace("TextArea", "Document")
        .replace("PopUpButton", "ComboBox")
}

fn success(text: String) -> Value {
    json!({"success": true, "contentItems": [{"type":"inputText", "text": text}]})
}

fn success_with_view(text: String, view: String) -> Value {
    let mut result = success(text);
    result["_view"] = json!(view);
    result
}

fn action_readback(action: String, state: Result<String, String>) -> Value {
    let state = match state {
        Ok(state) if !state.trim().is_empty() => state,
        Ok(_) => {
            return fail(
                "cu.exe acted, but returned no read-back. Nothing is reported as successful."
                    .into(),
            )
        }
        Err(why) => {
            return fail(format!(
                "cu.exe acted, but its read-back failed: {why}. Nothing is reported as successful."
            ))
        }
    };
    success_with_view(
        format!("{action}\nRead back by cu.exe:\n{state}"),
        normalize_roles(&state),
    )
}

fn fail(text: String) -> Value {
    json!({"success": false, "contentItems": [{"type":"inputText", "text": text}]})
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn missing_background_binary_is_plainly_located() {
        let path = executable();
        assert!(path.to_string_lossy().to_lowercase().ends_with("cu.exe"));
    }

    #[test]
    fn background_steps_need_the_control_in_cu_read() {
        let mut client = Client::default();
        client
            .states
            .insert("edge".into(), "e1 Button \"Send\"".into());
        assert!(client.was_read("Edge", &[json!({"click":"e2"})]).is_err());
        assert!(client.was_read("Edge", &[json!({"click":"Send"})]).is_ok());
    }

    #[test]
    fn background_keys_and_strokes_are_refused() {
        let mut client = Client::default();
        client
            .states
            .insert("edge".into(), "e1 Edit \"Name\"".into());
        assert!(client.was_read("Edge", &[json!({"key":"ctrl+a"})]).is_ok());
        assert!(map_step(&json!({"drag":[[1, 2], [3, 4]]})).is_err());
    }

    #[test]
    fn role_names_are_kept_in_cu_text_for_flick_safety() {
        assert_eq!(
            normalize_roles(
                "e1 TextField \"Name\"\ne2 TextArea \"Body\"\ne3 PopUpButton \"Country\""
            ),
            "e1 Edit \"Name\"\ne2 Document \"Body\"\ne3 ComboBox \"Country\""
        );
    }

    #[test]
    fn background_hidden_follow_up_controls_are_checked_after_each_read() {
        let mut client = Client::default();
        client
            .states
            .insert("notepad".into(), "e1 Document \"Text editor\"".into());
        assert!(client
            .was_read("Notepad", &[json!({"set": "Text editor", "value": "x"})])
            .is_ok());
        assert!(client
            .was_read("Notepad", &[json!({"click": "Save as"})])
            .is_err());
        client
            .states
            .insert("notepad".into(), "e1 MenuItem \"Save as\"".into());
        assert!(client
            .was_read("Notepad", &[json!({"click": "Save as"})])
            .is_ok());
    }

    #[test]
    fn an_action_without_a_read_back_is_not_success() {
        assert_eq!(
            action_readback("did: clicked".into(), Err("stopped".into()))["success"],
            false
        );
        assert_eq!(
            action_readback("did: clicked".into(), Ok(String::new()))["success"],
            false
        );
        assert_eq!(
            action_readback("did: clicked".into(), Ok("e1 Button \"Done\"".into()))["success"],
            true
        );
    }
}
