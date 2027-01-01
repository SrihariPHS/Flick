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

/// Codex on this PC: the helper Flick fetched, or one that was there already. The native codex.exe is also behind npm's `codex.cmd` shim.
pub fn find() -> Option<PathBuf> {
    if let Ok(p) = std::env::var("FLICK_CODEX") {
        return Some(PathBuf::from(p));
    }
    let ours = crate::helper::exe();
    if crate::helper::ready() {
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

/// The provider process and the Job Object that owns it.
///
/// Keeping the Job handle alive is important. `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`
/// only applies while a handle remains open, so dropping it at the end of
/// `bind` would leave Codex running after Flick crashed.
pub struct ManagedProcess {
    child: std::process::Child,
    job: HANDLE,
    since: std::time::Instant,
}

// A job's handle belongs to the whole process, not to the thread that made it.
unsafe impl Send for ManagedProcess {}

impl ManagedProcess {
    pub fn kill(&mut self) {
        let _ = self.child.kill();
    }
}

impl Drop for ManagedProcess {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseHandle(self.job);
        }
    }
}

/// Ties a child to Flick: when Flick ends, for any reason, so does the child.
fn bind(child: &std::process::Child) -> Result<HANDLE, String> {
    use std::os::windows::io::AsRawHandle;
    unsafe {
        let job = CreateJobObjectW(None, None).map_err(|e| format!("Could not create the provider job: {e}"))?;
        let mut info = JOBOBJECT_EXTENDED_LIMIT_INFORMATION::default();
        info.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        if let Err(e) = SetInformationJobObject(job, JobObjectExtendedLimitInformation, &info as *const _ as _, std::mem::size_of_val(&info) as u32) {
            let _ = CloseHandle(job);
            return Err(format!("Could not configure the provider job: {e}"));
        }
        if let Err(e) = AssignProcessToJobObject(job, HANDLE(child.as_raw_handle())) {
            let _ = CloseHandle(job);
            return Err(format!("Could not attach the provider to Flick: {e}"));
        }
        Ok(job)
    }
}

/// The provider while it is being started and after. Starting can take long: Windows looks a new program over before
/// it runs, minutes for one this size on a slow PC, and nothing on screen may wait for that.
#[derive(Clone, Default)]
pub struct Running(std::sync::Arc<std::sync::Mutex<(Option<ManagedProcess>, bool)>>);

impl Running {
    /// False when it is no longer wanted. What was started then ends with its job.
    fn put(&self, p: ManagedProcess) -> bool {
        let mut slot = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if slot.1 { let mut p = p; p.kill(); return false; }
        slot.0 = Some(p);
        true
    }
    pub fn kill(&self) {
        let mut slot = self.0.lock().unwrap_or_else(|e| e.into_inner());
        slot.1 = true;
        if let Some(p) = slot.0.as_mut() { p.kill(); }
    }
}

/// Held by whoever uses the provider: when that goes, so does the provider.
pub struct Link(Running);
impl Link {
    pub fn kill(&self) { self.0.kill(); }
    /// For how many seconds it has run. None while Windows still looks it over.
    pub fn runs(&self) -> Option<f64> {
        self.0.0.lock().unwrap_or_else(|e| e.into_inner()).0.as_ref().map(|p| p.since.elapsed().as_secs_f64())
    }
}
impl Drop for Link {
    fn drop(&mut self) {
        let mut slot = self.0.0.lock().unwrap_or_else(|e| e.into_inner());
        slot.1 = true;
        slot.0 = None;
    }
}

fn abort_unmanaged(child: &mut std::process::Child, job: HANDLE, reason: &str) -> String {
    let _ = child.kill();
    let _ = child.wait();
    unsafe {
        let _ = CloseHandle(job);
    }
    format!("Codex has no {reason}")
}

/// Settings this Codex doesn't know. Each release drops a few, and one it doesn't know keeps it from starting at all,
/// so they are left out the next time.
static REFUSED: std::sync::Mutex<(Vec<String>, bool)> = std::sync::Mutex::new((Vec::new(), false));

/// Whether it stopped over a setting that will now be left out, so starting it again is worth it.
pub fn again() -> bool {
    REFUSED.lock().is_ok_and(|mut r| std::mem::take(&mut r.1))
}

/// Who is asked, and with what.
#[derive(Clone, Debug, Default)]
pub struct Choice {
    pub provider: String,
    pub model: String,
    pub server_url: String,
}

pub fn start(generation:u64, choice: Choice, fast: bool, effort: usize) -> Result<(Sender<Input>, Link), String> {
    let fake = std::env::var("FLICK_FAKE_AGENT").is_ok();
    let Choice { provider, model, server_url } = choice;
    let provider = crate::providers::infer_id(&provider, &model).to_string();
    let (program, args) = if fake {
        (util::exe_path(), vec!["--fake-codex".to_string()])
    } else if provider != "codex" {
        (util::exe_path(), crate::providers::adapter(&provider)?)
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
    let (tx, rx) = channel();
    let running = Running::default();
    let link = Link(running.clone());
    let me = tx.clone();
    util::spawn("agent", move || {
        let why = match launch(&program, &args, fake, &provider, &server_url, &running, &me) {
            Ok(Some(stdin)) => {
                serve(generation, stdin, me, rx, model, fast, effort, provider);
                "The provider stopped. Flick will reconnect on your next request.".into()
            }
            Ok(None) => return,
            Err(e) => e,
        };
        post(AppEvent::AgentGone(generation, why));
    });
    Ok((tx, link))
}

/// Starts the program and reads what it says. None when nobody wants it any more.
fn launch(program: &std::path::Path, args: &[String], fake: bool, provider: &str, server_url: &str, running: &Running, tx: &Sender<Input>) -> Result<Option<std::process::ChildStdin>, String> {
    // As on a PC whose virus scanner takes its time. The checks' PCs have none.
    if let Some(ms) = std::env::var("FLICK_TEST_SCAN").ok().and_then(|v| v.parse().ok()) { std::thread::sleep(std::time::Duration::from_millis(ms)); }
    let mut child = Command::new(program)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .current_dir(util::local_dir())
        .creation_flags(CREATE_NO_WINDOW.0)
        .spawn()
        .map_err(|e| format!("Codex didn't start: {e}"))?;
    let job = match bind(&child) {
        Ok(job) => job,
        Err(e) => {
            let _ = child.kill();
            let _ = child.wait();
            return Err(e);
        }
    };
    log(&if fake { "started the fake agent".to_string() } else { format!("started {provider}") });
    let mut stdin = match child.stdin.take() {
        Some(stdin) => stdin,
        None => return Err(abort_unmanaged(&mut child, job, "input")),
    };
    let stdout = match child.stdout.take() {
        Some(stdout) => stdout,
        None => return Err(abort_unmanaged(&mut child, job, "output")),
    };
    let stderr = child.stderr.take();
    if !fake && provider == "server" {
        // The address and the key go this way and no other: arguments and the environment can be read by other programs.
        use std::io::Write;
        let line = serde_json::json!({"method": "provider/config", "params": {"url": server_url, "key": crate::providers::server_key(server_url)}});
        if writeln!(stdin, "{line}").and_then(|_| stdin.flush()).is_err() {
            return Err(abort_unmanaged(&mut child, job, "input"));
        }
    }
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
    if !running.put(ManagedProcess { child, job, since: std::time::Instant::now() }) { return Ok(None); }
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
    Ok(Some(stdin))
}

#[allow(clippy::too_many_arguments)]
fn serve(generation: u64, stdin: std::process::ChildStdin, me: Sender<Input>, rx: std::sync::mpsc::Receiver<Input>, model: String, fast: bool, effort: usize, provider: String) {
    unsafe {
        let _ = windows::Win32::System::Com::CoInitializeEx(None, windows::Win32::System::Com::COINIT_MULTITHREADED);
    }
    let desk = crate::desktop::Desk::new();
    let (id, epoch) = (desk.id, desk.epoch.clone());
    let tell = {
        let epoch = epoch.clone();
        move |e: Event| {
            let ended = matches!(e, Event::Done { .. } | Event::Failed(_) | Event::Spent(_) | Event::Unavailable(_));
            if ended { epoch.fetch_add(1, std::sync::atomic::Ordering::AcqRel); }
            // Another Flick can have the screen while this one waits for the person.
            if ended || matches!(e, Event::Ask(_)) { crate::turn::leave(id); }
            post(AppEvent::Agent(generation, e));
        }
    };
    let mut s = Session::new(stdin, Box::new(tell), Box::new(desk), me, model, fast, effort);
    s.provider = provider;
    s.run(rx);
    epoch.fetch_add(1, std::sync::atomic::Ordering::AcqRel);
    crate::turn::leave(id);
}
