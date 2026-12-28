//! Flick for Windows. A native port of the Mac app: Rust on raw Win32, drawn with
//! Direct2D and DirectWrite through the Windows compositor, with real backdrop blur.
#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]
#![recursion_limit = "512"]

mod agent;
mod call;
mod editor;
mod fake;
mod files;
#[cfg_attr(not(windows), allow(dead_code))]
mod kit;
#[cfg_attr(not(windows), allow(dead_code))]
mod handoff;
#[cfg(test)]
mod live;
// test-engines only: not part of the app.
#[cfg(all(test, windows))]
mod engine_stdio;
mod mend;
mod notes;
mod unpack;
mod turn;
mod outcome;
mod sums;
mod prompts;
mod safety;
mod settings;
mod state;
mod shortcuts;
mod snap;
#[cfg(windows)]
mod speaker;
mod swap;
mod text;

#[cfg(windows)]
mod app;
#[cfg(windows)]
mod edges;
#[cfg(windows)]
mod extras;
#[cfg(windows)]
mod codex;
#[cfg_attr(not(windows), allow(dead_code))]
mod reply;
#[cfg(windows)]
mod claude;
#[cfg(windows)]
mod desktop;
#[cfg(windows)]
mod gfx;
#[cfg(windows)]
mod icons;
#[cfg(windows)]
mod guide;
#[cfg(windows)]
mod helper;
#[cfg(windows)]
mod picture;
#[cfg(windows)]
mod watch;
#[cfg(windows)]
mod install;
#[cfg(windows)]
mod marks;
#[cfg(windows)]
mod mic;
#[cfg(windows)]
mod reader;
#[cfg(windows)]
mod nook;
#[cfg(windows)]
mod pill;
#[cfg(windows)]
mod panel;
#[cfg(windows)]
mod setup;
#[cfg(windows)]
mod theme;
#[cfg(windows)]
mod ui;
#[cfg(windows)]
mod util;
#[cfg(windows)]
mod voice;
#[cfg(windows)]
mod offline;

#[cfg(not(windows))]
mod paths {
    pub fn data_dir() -> std::path::PathBuf {
        let d = std::env::temp_dir().join("flick-test");
        let _ = std::fs::create_dir_all(&d);
        d
    }
    pub fn kept_dir() -> std::path::PathBuf { data_dir().join("kept") }
}
#[cfg(windows)]
mod paths {
    pub use crate::util::data_dir;
    /// What the person saved and taught, and the way back from changes to files. It is locked to this PC and account, so it
    /// never roams. Another folder given for testing holds this too.
    pub fn kept_dir() -> std::path::PathBuf { if std::env::var_os("FLICK_DATA").is_some() { data_dir() } else { crate::util::local_dir().join("data") } }
}

#[cfg(not(windows))]
fn main() {
    if std::env::args().any(|a| a == "--fake-codex") {
        fake::serve(std::io::BufReader::new(std::io::stdin()), std::io::stdout(), std::env::var_os("FLICK_FAKE_SIGNED_OUT").is_some());
        return;
    }
    eprintln!("Flick for Windows only runs on Windows. Run `cargo test` here for the shared logic.");
}

#[cfg(windows)]
fn main() {
    let has = |flag: &str| std::env::args().any(|a| a == flag);
    if has("--claude-adapter") { claude::serve(); return; }
    if has("--fake-codex") {
        fake::serve(std::io::BufReader::new(std::io::stdin()), std::io::stdout(), std::env::var_os("FLICK_FAKE_SIGNED_OUT").is_some());
        return;
    }
    if let Some(at) = std::env::args().position(|a| a == "--picture") {
        std::process::exit(picture::serve(&std::env::args().skip(at + 1).collect::<Vec<_>>()));
    }
    if has("--local-speech-check") { std::process::exit(if offline::probe(){0}else{2}); }
    if has("--voice-pack-check") {
        std::process::exit(if speaker::probe() { 0 } else { 1 });
    }
    if has("--version") {
        println!("Flick {}", env!("CARGO_PKG_VERSION"));
        return;
    }
    if has("--nook-probe") {
        std::process::exit(nook::probe());
    }
    if has("--uninstall") {
        std::process::exit(install::uninstall(has("--quiet")));
    }
    let portable = has("--portable") || std::env::var("FLICK_PORTABLE").is_ok();
    if !portable && !install::is_installed_copy() {
        std::process::exit(install::install(has("--quiet"), has("--from-nook")));
    }
    // What Flick opens starts where Flick is. In its own folder, that would keep the folder from being removed.
    if let Some(home) = std::env::var_os("USERPROFILE") {
        let _ = std::env::set_current_dir(home);
    }
    // One Flick per user session. A second launch opens the window of the first.
    unsafe {
        use windows::core::w;
        use windows::Win32::Foundation::*;
        use windows::Win32::System::Threading::{CreateMutexW, WaitForSingleObject};
        use windows::Win32::UI::WindowsAndMessaging::*;
        let m = CreateMutexW(None, true, w!("Local\\Flick.SingleInstance.v1"));
        if let (Ok(m), ERROR_ALREADY_EXISTS) = (&m, GetLastError()) {
            // The other one may still be starting, or on its way out. Once it has left, this one is Flick.
            let mut mine = false;
            for _ in 0..50 {
                if let Ok(h) = FindWindowW(w!("Flick.Host"), None) {
                    // Windows gets round to what starts at sign-in minutes later. Nobody asked for that one, so nothing comes up.
                    if has("--login") { return; }
                    // You opened this one, so the one already here may come forward.
                    let _ = AllowSetForegroundWindow(ASFW_ANY);
                    let _ = PostMessageW(Some(h), app::WM_SHOW_FLICK, WPARAM(0), LPARAM(0));
                    return;
                }
                mine = matches!(WaitForSingleObject(*m, 100), WAIT_OBJECT_0 | WAIT_ABANDONED);
                if mine {
                    break;
                }
            }
            if !mine {
                return;
            }
        }
        std::mem::forget(m);
    }
    util::log(&format!("Flick {} starting", env!("CARGO_PKG_VERSION")));
    util::leave(app::run());
}
