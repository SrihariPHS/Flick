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

use crate::agent::{Event, Input, Session};
use crate::app::{post, AppEvent};
use crate::util::{self, log};

pub fn on_path(name: &str) -> Option<PathBuf> {
    std::env::var_os("PATH").and_then(|p| std::env::split_paths(&p).map(|d| d.join(name)).find(|f| f.is_file()))
}

/// The other AI, when it is on this PC and signed in: what to carry on with when the chosen one can't go on.
pub fn works_too(claude: bool) -> &'static str {
    if std::env::var_os("FLICK_FAKE_AGENT").is_some() { return if claude { "ChatGPT" } else { "Claude" }; }
    if claude {
        let home = std::env::var_os("CODEX_HOME").map(PathBuf::from).or_else(|| std::env::var_os("USERPROFILE").map(|p| PathBuf::from(p).join(".codex")));
        return if find().is_some() && home.is_some_and(|h| h.join("auth.json").is_file()) { "ChatGPT" } else { "" };
    }
    use std::os::windows::process::CommandExt;
    let Some(exe) = crate::claude::find() else { return "" };
    let Ok(mut c) = Command::new(exe).args(["auth", "status"]).stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).creation_flags(windows::Win32::System::Threading::CREATE_NO_WINDOW.0).spawn() else { return "" };
    // The person is waiting for what to do next, so this never holds them up for long.
    let end = std::time::Instant::now() + std::time::Duration::from_secs(5);
    while matches!(c.try_wait(), Ok(None)) {
        if std::time::Instant::now() > end { let _ = c.kill(); }
        std::thread::sleep(std::time::Duration::from_millis(30));
    }
    let known = c.wait_with_output().ok().and_then(|o| serde_json::from_slice::<serde_json::Value>(&o.stdout).ok()).is_some_and(|v| v["loggedIn"] == true);
    if known { "Claude" } else { "" }
}
/// Codex on this PC: the helper Flick fetched, or one that was there already. The native codex.exe is also behind npm's `codex.cmd` shim.
pub fn find() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("FLICK_CODEX") {
        return Some(PathBuf::from(p));
    }
    let ours = crate::helper::exe();
    if ours.is_file() {
        return Some(ours);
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
    for p in [util::local_app_data().join("Microsoft").join("WinGet").join("Links").join("codex.exe"), util::local_app_data().join("Programs").join("codex").join("codex.exe"),
        util::local_app_data().join("Programs").join("OpenAI").join("Codex").join("bin").join("codex.exe")] {
        if p.is_file() {
            return Some(p);
        }
    }
    None
}

/// Ties a child to Flick: when Flick ends, for any reason, so does the child.
pub fn bind(child: &std::process::Child) {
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

/// Settings this Codex doesn't know. Each release drops a few, and one it doesn't know keeps it from starting at all,
/// so they are left out the next time.
static REFUSED: std::sync::Mutex<(Vec<String>, bool)> = std::sync::Mutex::new((Vec::new(), false));

/// Whether it stopped over a setting that will now be left out, so starting it again is worth it.
pub fn again() -> bool {
    REFUSED.lock().is_ok_and(|mut r| std::mem::take(&mut r.1))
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
            return Err("Flick isn’t set up yet.".into());
        };
        let mut args = crate::prompts::codex_args();
        if codex == crate::helper::exe() {
            // This one is only the app server, so it has no command to choose.
            args.pop();
        }
        if let Ok(r) = REFUSED.lock() {
            for field in &r.0 { args = crate::prompts::without(args, field); }
        }
        (codex, args)
    };
    let provider = if model.starts_with("claude-") { "Claude" } else { "Codex" };
    let mut child = Command::new(&program)
        .args(&args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .current_dir(util::local_dir())
        .creation_flags(CREATE_NO_WINDOW.0)
        .spawn()
        .map_err(|e| format!("{provider} didn't start: {e}"))?;
    bind(&child);
    log(if fake { "started the fake agent" } else if model.starts_with("claude-") { "started the Claude adapter" } else { "started codex app-server" });
    let stdin = child.stdin.take().ok_or_else(|| format!("{provider} has no input"))?;
    let stdout = child.stdout.take().ok_or_else(|| format!("{provider} has no output"))?;
    let stderr = child.stderr.take();
    let errors = std::thread::spawn(move || {
        // Read to the end, so it is never held up. Only what stopped it from starting is of interest.
        let mut first = true;
        for line in stderr.into_iter().flat_map(|e| std::io::BufReader::new(e).lines().map_while(Result::ok)) {
            if let Some(field) = line.split_once("unknown configuration field `").and_then(|(_, r)| r.split_once('`')).map(|(f, _)| f.to_string()) {
                log(&format!("this Codex has no setting {field}"));
                if let Ok(mut r) = REFUSED.lock() {
                    if !r.0.contains(&field) { r.0.push(field); r.1 = true; }
                }
            } else if std::mem::take(&mut first) && line.to_lowercase().starts_with("error") {
                log(&format!("codex: {}", util::clip(&line, 200)));
            }
        }
    });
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
        let _ = errors.join();
        let _ = reader.send(Input::Server(None));
    });
    let me = tx.clone();
    util::spawn("agent", move || {
        unsafe {
            let _ = windows::Win32::System::Com::CoInitializeEx(None, windows::Win32::System::Com::COINIT_MULTITHREADED);
        }
        let desk = crate::desktop::Desk::new();
        let (id, epoch) = (desk.id, desk.epoch.clone());
        let tell = {
            let epoch = epoch.clone();
            move |e: Event| {
                let ended = matches!(e, Event::Done { .. } | Event::Failed(_) | Event::Spent { .. } | Event::Unavailable(_));
                if ended { epoch.fetch_add(1, std::sync::atomic::Ordering::AcqRel); }
                // Another Flick can have the screen while this one waits for the person.
                if ended || matches!(e, Event::Ask(_)) { crate::turn::leave(id); }
                post(AppEvent::Agent(generation, e));
            }
        };
        let mut s = Session::new(stdin, Box::new(tell), Box::new(desk), me, model, fast, effort);
        s.run(rx);
        epoch.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
        crate::turn::leave(id);
        post(AppEvent::AgentGone(generation,"The provider stopped. Flick will reconnect on your next request.".into()));
    });
    Ok((tx, Some(child)))
}
