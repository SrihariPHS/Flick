//! Flick for Windows. A native port of the Mac app: Rust on raw Win32, drawn with
//! Direct2D and DirectWrite through the Windows compositor, with real backdrop blur.
#![cfg_attr(all(windows, not(test)), windows_subsystem = "windows")]
#![recursion_limit = "512"]

mod agent;
mod call;
mod editor;
mod fake;
mod files;
mod given;
mod hearing;
mod filing;
#[cfg(test)]
mod live;
mod notes;
mod unpack;
mod turn;
mod hidden;
mod later;
mod outcome;
mod page;
mod watching;
mod prompts;
mod quick;
mod safety;
mod settings;
mod state;
mod glass;
mod shortcuts;
mod snap;
#[cfg(windows)]
mod speaker;
mod swap;
#[cfg(windows)]
mod boxed;
#[cfg(windows)]
mod card;
#[cfg(windows)]
mod frames;
#[cfg(windows)]
mod hands;
#[cfg(windows)]
mod taskbar;
mod text;
mod providers;
mod login;
mod keys;
#[cfg(windows)]
mod provider_ui;
mod server;
mod adapter;
mod opencode;

#[cfg(windows)]
mod app;
#[cfg(windows)]
mod edges;
#[cfg(windows)]
mod extras;
mod cohere;
#[cfg(windows)]
mod codex;
#[cfg(windows)]
mod claude;
#[cfg(windows)]
mod chromium;
#[cfg(windows)]
mod desktop;
#[cfg(windows)]
mod gfx;
#[cfg(windows)]
mod icons;
#[cfg(windows)]
mod helper;
#[cfg(windows)]
mod install;
#[cfg(windows)]
mod menu;
#[cfg(windows)]
mod marks;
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
#[cfg(windows)]
mod replay;

#[cfg(not(windows))]
mod paths {
    pub fn data_dir() -> std::path::PathBuf {
        let d = std::env::temp_dir().join("flick-test");
        let _ = std::fs::create_dir_all(&d);
        d
    }
}
#[cfg(windows)]
mod paths {
    pub use crate::util::data_dir;
}

#[cfg(not(windows))]
fn main() {
    if adapter::entry() { return; }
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
    if has("--controls") { claude::controls(); return; }
    if adapter::entry() { return; }
    if has("--fake-codex") {
        fake::serve(std::io::BufReader::new(std::io::stdin()), std::io::stdout(), std::env::var_os("FLICK_FAKE_SIGNED_OUT").is_some());
        return;
    }
    if has("--local-speech-check") { std::process::exit(if offline::probe(){0}else{2}); }
    if has("--cohere-check") {
        std::process::exit(cohere::check(&std::env::args().skip_while(|a| a != "--cohere-check").nth(1).unwrap_or_default()));
    }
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
    let startup = has("--startup");
    let ask = taskbar::Ask::from_args(std::env::args());
    let portable = has("--portable") || std::env::var("FLICK_PORTABLE").is_ok();
    if !portable && !install::is_installed_copy() {
        std::process::exit(install::install(has("--quiet")));
    }
    // The same name as the Start menu shortcut, so a taskbar pin and Flick are one app to Windows.
    unsafe {
        let _ = windows::Win32::UI::Shell::SetCurrentProcessExplicitAppUserModelID(&windows::core::HSTRING::from(install::AUMID));
    }
    // What Flick opens starts where Flick is. In its own folder, that would keep the folder from being removed.
    if let Some(home) = std::env::var_os("USERPROFILE") {
        let _ = std::env::set_current_dir(home);
    }
    // One Flick per user session. A second launch opens the pill of the first.
    unsafe {
        use windows::core::w;
        use windows::Win32::Foundation::*;
        use windows::Win32::System::Threading::CreateMutexW;
        use windows::Win32::UI::WindowsAndMessaging::*;
        let m = CreateMutexW(None, true, w!("Local\\Flick.SingleInstance.v1"));
        if let Ok(handle) = &m {
            if GetLastError() == ERROR_ALREADY_EXISTS {
                if startup { return; }
                // A double launch can beat creation of the host. Only the second copy waits.
                // If the first dies before showing anything, this one inherits the mutex.
                let until = std::time::Instant::now() + std::time::Duration::from_secs(3);
                loop {
                    if let Ok(h) = FindWindowW(w!("Flick.Host"), None) {
                        let mut pid = 0;
                        GetWindowThreadProcessId(h, Some(&mut pid));
                        let _ = AllowSetForegroundWindow(pid);
                        if PostMessageW(Some(h), app::WM_SHOW_FLICK, WPARAM(ask as usize), LPARAM(0)).is_ok() { return; }
                    }
                    match windows::Win32::System::Threading::WaitForSingleObject(*handle, 10) {
                        WAIT_ABANDONED | WAIT_OBJECT_0 => break,
                        WAIT_TIMEOUT if std::time::Instant::now() < until => continue,
                        _ => return,
                    }
                }
            }
        }
        std::mem::forget(m);
    }
    if !portable && install::finish_staged() { return; }
    util::log(&format!("Flick {} starting", env!("CARGO_PKG_VERSION")));
    let code = app::run(startup, ask);
    // Everything is saved and told by now. The ordinary way out also takes the composition engine apart while it is
    // still in use, which crashes inside Windows and leaves an error report each time Flick quits or updates.
    unsafe {
        use windows::Win32::System::Threading::{GetCurrentProcess, TerminateProcess};
        let _ = TerminateProcess(GetCurrentProcess(), code as u32);
    }
    std::process::exit(code);
}
