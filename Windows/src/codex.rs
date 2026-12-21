//! Finds and starts `codex app-server` with the same lean settings as the Mac, and wires it
//! to an agent session. `FLICK_FAKE_AGENT=1` starts Flick's own stand-in instead, for CI.

use std::io::BufRead;
use std::os::windows::process::CommandExt;
use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::sync::mpsc::{channel, Sender};

use windows::Win32::Foundation::*;
use windows::Win32::System::JobObjects::*;
use windows::Win32::System::Threading::CREATE_NO_WINDOW;

use crate::agent::{Input, Session};
use crate::app::{post, AppEvent};
use crate::util::{self, log};

pub fn on_path(name: &str) -> Option<PathBuf> {
    std::env::var_os("PATH").and_then(|p| std::env::split_paths(&p).map(|d| d.join(name)).find(|f| f.is_file()))
}

/// The native codex.exe, also behind npm's `codex.cmd` shim.
pub fn find() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("FLICK_CODEX") {
        return Some(PathBuf::from(p));
    }
    if let Some(p) = on_path("codex.exe") {
        return Some(p);
    }
    let triple = if cfg!(target_arch = "aarch64") { "aarch64-pc-windows-msvc" } else { "x86_64-pc-windows-msvc" };
    let mut roots = vec![util::roaming_app_data().join("npm")];
    if let Some(shim) = on_path("codex.cmd") {
        if let Some(d) = shim.parent() {
            roots.insert(0, d.to_path_buf());
        }
    }
    for root in roots {
        let base = root.join("node_modules").join("@openai").join("codex");
        for candidate in [
            base.join("vendor").join(triple).join("codex").join("codex.exe"),
            base.join("node_modules").join("@openai").join(format!("codex-win32-{}", if cfg!(target_arch = "aarch64") { "arm64" } else { "x64" })).join("vendor").join(triple).join("codex").join("codex.exe"),
        ] {
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    for p in [util::local_app_data().join("Microsoft").join("WinGet").join("Links").join("codex.exe"), util::local_app_data().join("Programs").join("codex").join("codex.exe")] {
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

fn args() -> Vec<String> {
    let mut a: Vec<String> = vec!["-c".into(), "features.shell_tool=false".into()];
    for f in ["apps", "plugins", "memories", "image_generation", "unified_exec", "multi_agent", "goals", "model_catalog_in_context", "model_catalog_lookup", "browser_use", "computer_use", "hooks"] {
        a.push("-c".into());
        a.push(format!("features.{f}=false"));
    }
    for s in ["node_repl", "cua_repl"] {
        a.push("-c".into());
        a.push(format!("mcp_servers.{s}={{command=\"cmd.exe\",enabled=false}}"));
    }
    for p in ["computer-use", "unified-computer-use", "chrome"] {
        a.push("-c".into());
        a.push(format!("plugins.\"{p}@openai-bundled\".enabled=false"));
    }
    a.push("app-server".into());
    a
}

/// Ties a child to Flick: when Flick ends, for any reason, so does the child.
fn bind(child: &std::process::Child) {
    use std::os::windows::io::AsRawHandle;
    unsafe {
        let Ok(job) = CreateJobObjectW(None, None) else { return };
        let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        let _ = SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info as *const _ as _, std::mem::size_of_val(&info) as u32);
        let _ = AssignProcessToJobObject(job, HANDLE(child.as_raw_handle()));
        // The handle is kept open for the life of Flick on purpose.
    }
}

pub fn start(generation:u64, model: String, fast: bool, effort: usize) -> Result<(Sender<Input>, Option<std::process::Child>), String> {
    let fake = std::env::var("FLICK_FAKE_AGENT").is_ok();
    let (program, args) = if fake {
        (util::exe_path(), vec!["--fake-codex".to_string()])
    } else if model.starts_with("claude-") {
        if crate::claude::find().is_none(){return Err("Install the native Claude CLI and sign in, or select Codex in Settings.".into());}
        (util::exe_path(),vec!["--claude-adapter".into()])
    } else {
        let Some(codex) = find() else {
            return Err("Install the Codex CLI and sign in to use Flick: run `npm install -g @openai/codex`, then `codex login`.".into());
        };
        (codex, args())
    };
    let mut child = Command::new(&program)
        .args(&args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .current_dir(util::local_dir())
        .creation_flags(CREATE_NO_WINDOW.0)
        .spawn()
        .map_err(|e| format!("Codex didn't start: {e}"))?;
    bind(&child);
    log(if fake { "started the fake agent" } else { "started codex app-server" });
    let stdin = child.stdin.take().ok_or("Codex has no input")?;
    let stdout = child.stdout.take().ok_or("Codex has no output")?;
    let (tx, rx) = channel();
    let reader = tx.clone();
    util::spawn("codex-reader", move || {
        for line in std::io::BufReader::new(stdout).lines() {
            match line {
                Ok(l) => {
                    if reader.send(Input::Server(Some(l))).is_err() {
                        return;
                    }
                }
                Err(_) => break,
            }
        }
        let _ = reader.send(Input::Server(None));
    });
    let me = tx.clone();
    util::spawn("agent", move || {
        unsafe {
            let _ = windows::Win32::System::Com::CoInitializeEx(None, windows::Win32::System::Com::COINIT_MULTITHREADED);
        }
        let mut s = Session::new(stdin, Box::new(move |e| post(AppEvent::Agent(generation,e))), Box::new(crate::desktop::Desk::new()), me, model, fast, effort);
        s.run(rx);
        post(AppEvent::AgentGone(generation,"The provider stopped. Flick will reconnect on your next request.".into()));
    });
    Ok((tx, Some(child)))
}
