//! One exe that installs itself for the current user: no admin rights, a Start menu entry,
//! an entry in Settings → Apps → Installed apps, and a start at sign-in.

use std::path::{Path, PathBuf};

use windows::core::{w, Interface, HSTRING, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::StructuredStorage::PROPVARIANT;
use windows::Win32::System::Com::*;
use windows::Win32::System::Registry::*;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::Storage::EnhancedStorage::PKEY_AppUserModel_ID;
use windows::Win32::UI::Shell::PropertiesSystem::*;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::util::{self, log, pcw, wide};

pub const AUMID: &str = "SrihariPHS.Flick";
const UNINSTALL_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\Flick";
const RUN_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Run";
/// The Installed apps entry of Flick Beta 3, the earlier Python build. It lived in the same
/// folder, so its uninstaller would delete this Flick: installing takes its place instead.
const BETA3_KEY: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\FlickDesktop";
/// What Beta 3's uninstaller removed, apart from Flick.exe, which this install replaces.
const BETA3_FILES: [&str; 5] = ["Start here.txt", "Freefall-LICENSE.txt", "Freefall-NOTICE.txt", "Flick-LICENSE.txt", "Uninstall.exe"];

pub fn install_dir() -> PathBuf {
    util::local_app_data().join("Programs").join("Flick")
}

pub fn installed_exe() -> PathBuf {
    install_dir().join("Flick.exe")
}

pub fn is_installed_copy() -> bool {
    let me = util::exe_path();
    let me = std::fs::canonicalize(&me).unwrap_or(me);
    let there = std::fs::canonicalize(installed_exe()).unwrap_or_else(|_| installed_exe());
    me == there
}

pub fn message(text: &str) {
    let t = wide(text);
    unsafe {
        MessageBoxW(None, pcw(&t), w!("Flick"), MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND);
    }
}

/// A question that something else led to, such as Connect in Nook, opened behind it and only flashed on the taskbar.
unsafe extern "system" fn on_top(h: HWND, what: TASKDIALOG_NOTIFICATIONS, _: WPARAM, _: LPARAM, _: isize) -> windows::core::HRESULT {
    if what == TDN_CREATED {
        unsafe { let _ = SetWindowPos(h, Some(HWND_TOPMOST), 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE); }
        crate::desktop::bring(h);
    }
    S_OK
}

/// A task dialog with two named buttons. True for the first.
pub fn ask(title: &str, body: &str, yes: &str, no: &str) -> bool {
    ask_with(title, body, yes, no, None).0
}

pub fn ask_with(title: &str, body: &str, yes: &str, no: &str, check: Option<&str>) -> (bool, bool) {
    let (t, b, y, n) = (wide(title), wide(body), wide(yes), wide(no));
    let c = check.map(wide);
    let buttons = [TASKDIALOG_BUTTON { nButtonID: 100, pszButtonText: pcw(&y) }, TASKDIALOG_BUTTON { nButtonID: 101, pszButtonText: pcw(&n) }];
    let cfg = TASKDIALOGCONFIG {
        cbSize: std::mem::size_of::<TASKDIALOGCONFIG>() as u32,
        dwFlags: TDF_ALLOW_DIALOG_CANCELLATION | TDF_POSITION_RELATIVE_TO_WINDOW,
        pszWindowTitle: w!("Flick"),
        pszMainInstruction: pcw(&t),
        pszContent: pcw(&b),
        cButtons: 2,
        pButtons: buttons.as_ptr(),
        nDefaultButton: 100,
        pfCallback: Some(on_top),
        pszVerificationText: c.as_ref().map(|c| pcw(c)).unwrap_or(PCWSTR::null()),
        ..Default::default()
    };
    let mut pressed = 0;
    let mut checked = BOOL(0);
    let r = unsafe { TaskDialogIndirect(&cfg, Some(&mut pressed), None, Some(&mut checked)) };
    if r.is_err() {
        // Without the v6 common controls, fall back to a plain box.
        let text = wide(&format!("{title}\n\n{body}"));
        let answer = unsafe { MessageBoxW(None, pcw(&text), w!("Flick"), MB_OKCANCEL | MB_ICONQUESTION | MB_SETFOREGROUND) };
        return (answer == IDOK, false);
    }
    (pressed == 100, checked.as_bool())
}

use windows::core::BOOL;

fn set_string(root: HKEY, key: &str, name: &str, value: &str) -> bool {
    let (k, n, v) = (wide(key), wide(name), wide(value));
    unsafe {
        let mut h = HKEY::default();
        if RegCreateKeyExW(root, pcw(&k), None, None, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, None, &mut h, None) != ERROR_SUCCESS {
            return false;
        }
        let bytes = std::slice::from_raw_parts(v.as_ptr() as *const u8, v.len() * 2);
        let ok = RegSetValueExW(h, pcw(&n), None, REG_SZ, Some(bytes)) == ERROR_SUCCESS;
        let _ = RegCloseKey(h);
        ok
    }
}

fn set_dword(root: HKEY, key: &str, name: &str, value: u32) -> bool {
    let (k, n) = (wide(key), wide(name));
    unsafe {
        let mut h = HKEY::default();
        if RegCreateKeyExW(root, pcw(&k), None, None, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, None, &mut h, None) != ERROR_SUCCESS {
            return false;
        }
        let ok = RegSetValueExW(h, pcw(&n), None, REG_DWORD, Some(&value.to_le_bytes())) == ERROR_SUCCESS;
        let _ = RegCloseKey(h);
        ok
    }
}

fn get_string(key: &str, name: &str) -> Option<String> {
    let (k, n) = (wide(key), wide(name));
    let mut b = [0u16; 256];
    let mut len = std::mem::size_of_val(&b) as u32;
    let ok = unsafe { RegGetValueW(HKEY_CURRENT_USER, pcw(&k), pcw(&n), RRF_RT_REG_SZ, None, Some(b.as_mut_ptr().cast()), Some(&mut len)) };
    ok.is_ok().then(|| util::from_wide(&b))
}

/// Whether version `a` comes after `b`.
fn newer(a: &str, b: &str) -> bool {
    let n = |v: &str| v.split('.').map(|p| p.parse::<u32>().unwrap_or(0)).collect::<Vec<_>>();
    n(a) > n(b)
}

fn key_exists(key: &str) -> bool {
    let k = wide(key);
    unsafe {
        let mut h = HKEY::default();
        let ok = RegOpenKeyExW(HKEY_CURRENT_USER, pcw(&k), None, KEY_READ, &mut h) == ERROR_SUCCESS;
        if ok {
            let _ = RegCloseKey(h);
        }
        ok
    }
}

fn value_exists(key: &str, name: &str) -> bool {
    let (k, n) = (wide(key), wide(name));
    unsafe { RegGetValueW(HKEY_CURRENT_USER, pcw(&k), pcw(&n), RRF_RT_ANY, None, None, None) == ERROR_SUCCESS }
}

fn unregister() {
    let _ = std::fs::remove_file(util::programs_menu().join("Flick.lnk"));
    let _ = std::fs::remove_file(util::desktop().join("Flick.lnk"));
    delete_value(RUN_KEY, "Flick");
    let k = wide(UNINSTALL_KEY);
    unsafe {
        let _ = RegDeleteTreeW(HKEY_CURRENT_USER, pcw(&k));
    }
}

/// What is still registered or on disk after an uninstall, in plain words.
fn leftovers(include_program: bool) -> Vec<&'static str> {
    let mut left = vec![];
    if util::programs_menu().join("Flick.lnk").exists() {
        left.push("Start menu entry");
    }
    if value_exists(RUN_KEY, "Flick") {
        left.push("start at sign-in");
    }
    if key_exists(UNINSTALL_KEY) {
        left.push("Installed apps entry");
    }
    // An empty folder some other app is still working from isn't Flick any more.
    if include_program && std::fs::read_dir(install_dir()).is_ok_and(|mut d| d.next().is_some()) {
        left.push("program folder");
    }
    left
}

/// Starts `exe --version` and checks it reports this version within ten seconds.
fn runs(exe: &Path, stage: &str) -> bool {
    if std::env::var("FLICK_TEST_INSTALL_FAIL").map(|v| v == stage).unwrap_or(false) {
        log(&format!("install check failed on purpose: {stage}"));
        return false;
    }
    use std::os::windows::process::CommandExt;
    let Ok(mut child) = std::process::Command::new(exe)
        .arg("--version")
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null())
        .creation_flags(0x0800_0000)
        .spawn()
    else {
        return false;
    };
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        match child.try_wait() {
            Ok(Some(_)) => break,
            Ok(None) if std::time::Instant::now() < deadline => std::thread::sleep(std::time::Duration::from_millis(50)),
            _ => {
                let _ = child.kill();
                return false;
            }
        }
    }
    let mut out = String::new();
    if let Some(mut so) = child.stdout.take() {
        use std::io::Read;
        let _ = so.read_to_string(&mut out);
    }
    out.trim() == format!("Flick {}", env!("CARGO_PKG_VERSION"))
}

fn delete_value(key: &str, name: &str) {
    let (k, n) = (wide(key), wide(name));
    unsafe {
        let _ = RegDeleteKeyValueW(HKEY_CURRENT_USER, pcw(&k), pcw(&n));
    }
}

pub fn set_autostart(on: bool) {
    if on {
        let exe = if installed_exe().is_file() { installed_exe() } else { util::exe_path() };
        set_string(HKEY_CURRENT_USER, RUN_KEY, "Flick", &format!("\"{}\" --login", exe.display()));
    } else {
        delete_value(RUN_KEY, "Flick");
    }
}

fn shortcut(target: &Path, link: &Path) -> windows::core::Result<()> {
    unsafe {
        let sl: IShellLinkW = CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER)?;
        sl.SetPath(&HSTRING::from(target.as_os_str()))?;
        sl.SetDescription(w!("Talk or type to Flick, which can use your PC for you"))?;
        sl.SetIconLocation(&HSTRING::from(target.as_os_str()), 0)?;
        if let Some(dir) = target.parent() {
            sl.SetWorkingDirectory(&HSTRING::from(dir.as_os_str()))?;
        }
        let store: IPropertyStore = sl.cast()?;
        let v = PROPVARIANT::from(AUMID);
        store.SetValue(&PKEY_AppUserModel_ID, &v)?;
        store.Commit()?;
        let file: IPersistFile = sl.cast()?;
        file.Save(&HSTRING::from(link.as_os_str()), true)?;
        Ok(())
    }
}

/// Asks a running Flick to quit and waits for it, so its exe can be replaced.
pub fn close_running() {
    unsafe {
        for _ in 0..3 {
            let Ok(h) = FindWindowW(w!("Flick.Host"), None) else { return };
            if h.is_invalid() {
                return;
            }
            let mut pid = 0;
            GetWindowThreadProcessId(h, Some(&mut pid));
            if pid == std::process::id() {
                return;
            }
            let _ = PostMessageW(Some(h), WM_CLOSE, WPARAM(0), LPARAM(0));
            if let Ok(p) = OpenProcess(PROCESS_SYNCHRONIZE | PROCESS_TERMINATE, false, pid) {
                if WaitForSingleObject(p, 5000) != WAIT_OBJECT_0 {
                    let _ = TerminateProcess(p, 0);
                    let _ = WaitForSingleObject(p, 2000);
                }
                let _ = CloseHandle(p);
            }
        }
    }
}

/// Stops every process whose program is inside `dir`, apart from this one: Beta 3 ran a
/// launcher and a Python runtime from there, and neither has Flick's window to ask.
fn stop_programs_in(dir: &Path) {
    stop_programs(|path| path.starts_with(&format!("{}\\", dir.display().to_string().to_lowercase())), 0)
}
/// Flick's connection to an AI is a second Flick.exe without a window. It goes by itself once the first has, but a moment
/// later, and until then it holds on to the program that is being replaced.
fn helpers_gone() {
    let exe = installed_exe().display().to_string().to_lowercase();
    stop_programs(|path| path == exe, 3000)
}
/// `patience` is how long, in milliseconds, one may take to end by itself.
fn stop_programs(ours: impl Fn(&str) -> bool, patience: u32) {
    use windows::Win32::System::ProcessStatus::EnumProcesses;
    let mut pids = vec![0u32; 4096];
    let mut got = 0u32;
    unsafe {
        if EnumProcesses(pids.as_mut_ptr(), (pids.len() * 4) as u32, &mut got).is_err() {
            return;
        }
        for &pid in &pids[..got as usize / 4] {
            if pid == 0 || pid == std::process::id() {
                continue;
            }
            let Ok(p) = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION | PROCESS_TERMINATE | PROCESS_SYNCHRONIZE, false, pid) else { continue };
            let mut buf = [0u16; 1024];
            let mut n = buf.len() as u32;
            if QueryFullProcessImageNameW(p, PROCESS_NAME_WIN32, windows::core::PWSTR(buf.as_mut_ptr()), &mut n).is_ok() {
                let path = String::from_utf16_lossy(&buf[..n as usize]).to_lowercase();
                if ours(&path) && WaitForSingleObject(p, patience) != WAIT_OBJECT_0 {
                    log(&format!("stopping an earlier Flick process: {pid}"));
                    let _ = TerminateProcess(p, 0);
                    let _ = WaitForSingleObject(p, 3000);
                }
            }
            let _ = CloseHandle(p);
        }
    }
}

/// Removes what Flick Beta 3 left once this Flick has taken its place.
fn retire_beta3(dir: &Path) {
    for f in BETA3_FILES {
        let _ = std::fs::remove_file(dir.join(f));
    }
    let _ = std::fs::remove_dir_all(dir.join("runtime"));
    let k = wide(BETA3_KEY);
    unsafe {
        let _ = RegDeleteTreeW(HKEY_CURRENT_USER, pcw(&k));
    }
    log("replaced Flick Beta 3");
}

fn launch(exe: &Path, quietly: bool) {
    let p = wide(&exe.display().to_string());
    unsafe {
        ShellExecuteW(None, w!("open"), pcw(&p), if quietly { w!("--login") } else { PCWSTR::null() }, PCWSTR::null(), SW_SHOWNORMAL);
    }
}

/// The copy an update took the place of, for `Install.ps1 -Previous`.
fn previous() -> PathBuf { util::local_dir().join("previous").join("Flick.exe") }

/// Copies this exe into place, registers it and starts the installed copy. `nook` is when it came inside Nook, which shows
/// Flick itself: Flick then starts quietly, and a newer Flick that is already here stays.
pub fn install(quiet: bool, nook: bool) -> i32 {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    let updating = installed_exe().is_file();
    let beta3 = key_exists(BETA3_KEY);
    if nook && updating && get_string(UNINSTALL_KEY, "DisplayVersion").is_some_and(|v| newer(&v, env!("CARGO_PKG_VERSION"))) {
        log("a newer Flick is already here");
        launch(&installed_exe(), true);
        return 0;
    }
    if !quiet {
        let body = if beta3 {
            "This replaces the earlier Flick for Windows (Beta 3) with the native Flick. Its program files are removed; your Codex sign-in is kept."
        } else if updating {
            "Flick is already installed. This replaces it with this version and keeps your settings."
        } else {
            "It takes a few seconds. You’ll find Flick on your desktop and in the Start menu."
        };
        if !ask(if updating { "Update Flick?" } else { "Install Flick?" }, body, if updating { "Update" } else { "Install" }, "Cancel") {
            return 1;
        }
    }
    close_running();
    helpers_gone();
    let dir = install_dir();
    if beta3 {
        stop_programs_in(&dir);
    }
    if std::fs::create_dir_all(&dir).is_err() {
        if !quiet {
            message("Flick couldn't create its folder in your user profile.");
        }
        return 2;
    }
    let me = util::exe_path();
    let dest = installed_exe();
    // The new copy is checked before and after it takes the old one's place; the old one
    // stays as a backup until then and goes back if anything fails.
    if let Err(f) = crate::swap::replace(&me, &dest, Some(&previous()), 20, |p| runs(p, if p == dest.as_path() { "placed" } else { "staged" })) {
        use crate::swap::Failure;
        log(&format!("install failed: {f:?}"));
        if !updating {
            let _ = std::fs::remove_dir_all(&dir);
        }
        if !quiet {
            message(match f {
            Failure::Copy => "Flick couldn't write its program file. Check there's free space, then run the installer again.",
            Failure::Busy => "Flick couldn't replace its program file. Quit Flick from the notification area and run the installer again.",
            Failure::Check | Failure::Place => if updating { "This copy of Flick didn't start correctly, so your installed Flick was kept as it was." } else { "This copy of Flick didn't start correctly, so nothing was installed." },
        });
        }
        return 3;
    }
    let link = util::programs_menu().join("Flick.lnk");
    if let Err(e) = shortcut(&dest, &link) {
        log(&format!("shortcut: {e}"));
    }
    let size = std::fs::metadata(&dest).map(|m| (m.len() / 1024) as u32).unwrap_or(0);
    let d = dest.display().to_string();
    let mut ok = true;
    for (name, value) in [
        ("DisplayName", "Flick".to_string()),
        ("DisplayVersion", env!("CARGO_PKG_VERSION").to_string()),
        ("Publisher", "Flick (open source)".to_string()),
        ("DisplayIcon", format!("{d},0")),
        ("UninstallString", format!("\"{d}\" --uninstall")),
        ("QuietUninstallString", format!("\"{d}\" --uninstall --quiet")),
        ("InstallLocation", dir.display().to_string()),
        ("URLInfoAbout", "https://github.com/SrihariPHS/Flick".to_string()),
    ] {
        ok &= set_string(HKEY_CURRENT_USER, UNINSTALL_KEY, name, &value);
    }
    ok &= set_dword(HKEY_CURRENT_USER, UNINSTALL_KEY, "EstimatedSize", size);
    ok &= set_dword(HKEY_CURRENT_USER, UNINSTALL_KEY, "NoModify", 1);
    ok &= set_dword(HKEY_CURRENT_USER, UNINSTALL_KEY, "NoRepair", 1);
    if !ok || !link.exists() {
        log("install failed: registration");
        if !updating {
            unregister();
            let _ = std::fs::remove_dir_all(&dir);
        }
        if !quiet {
            message("Flick couldn't add itself to the Start menu and Installed apps. Run the installer again.");
        }
        return 4;
    }
    if beta3 {
        retire_beta3(&dir);
    }
    let mut settings = crate::settings::Settings::load();
    // Once. If you take it off your desktop, an update doesn't put it back.
    if !settings.desktop_icon && !nook {
        match shortcut(&dest, &util::desktop().join("Flick.lnk")) {
            Ok(()) => { settings.desktop_icon = true; settings.save(); }
            Err(e) => log(&format!("desktop shortcut: {e}")),
        }
    }
    if settings.start_with_windows {
        set_autostart(true);
    }
    if std::env::var("FLICK_NO_LAUNCH").is_err() {
        launch(&dest, nook);
    }
    0
}

pub fn uninstall(quiet: bool) -> i32 {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    let mut wipe = false;
    if !quiet {
        let (yes, check) = ask_with("Remove Flick?", "This removes Flick from this PC, with its Start menu entry and its start at sign-in.", "Remove", "Cancel", Some("Also delete my Flick settings"));
        if !yes {
            return 1;
        }
        wipe = check;
    }
    close_running();
    helpers_gone();
    unregister();
    // Coming back puts it on the desktop again, as the first time did.
    let mut settings = crate::settings::Settings::load();
    if std::mem::take(&mut settings.desktop_icon) {
        settings.save();
    }
    // Large, and fetched again if Flick comes back. The sign-in is kept elsewhere.
    let _ = std::fs::remove_dir_all(crate::helper::dir());
    let _ = std::fs::remove_dir_all(crate::helper::kit_dir());
    let _ = std::fs::remove_file(previous());
    if wipe {
        let _ = std::fs::remove_dir_all(util::data_dir());
        let _ = std::fs::remove_dir_all(util::local_dir());
    }
    let dir = install_dir();
    let inside = util::exe_path().starts_with(&dir);
    // A folder can't go while anything is working from it, this copy included.
    let temp = std::env::temp_dir();
    let _ = std::env::set_current_dir(&temp);
    // A running exe can't be deleted, but it can be moved out, so the folder goes now.
    let aside = temp.join(format!("Flick-removed-{}.exe", std::process::id()));
    let moved = inside && std::fs::rename(util::exe_path(), &aside).is_ok();
    if !inside || moved {
        // Windows' virus check can hold a file that has only just arrived for several seconds.
        for _ in 0..70 {
            if !dir.exists() || std::fs::remove_dir_all(&dir).is_ok() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(150));
        }
    }
    let left = leftovers(!inside || moved);
    if !left.is_empty() {
        log(&format!("uninstall left: {}", left.join(", ")));
    } else if !wipe {
        log("uninstalled");
    }
    if !quiet {
        message(&if left.is_empty() { "Flick was removed.".into() } else { format!("Flick couldn't remove everything. Still there: {}.", left.join(", ")) });
    }
    // Last, because this copy has to be gone first: a hidden shell clears the last of it once this copy has exited. Something scanning the file can hold it for a
    // while, so it tries more than once.
    let last = if moved { Some(format!("del /f /q \"{0}\" 2>nul & rmdir \"{1}\" 2>nul & if not exist \"{0}\" if not exist \"{1}\" exit", aside.display(), dir.display())) }
        else if inside { Some(format!("rmdir /s /q \"{0}\" 2>nul & if not exist \"{0}\" exit", dir.display())) }
        else { None };
    if let Some(last) = last {
        let cmd = format!("/c for /l %i in (1,1,15) do @(ping 127.0.0.1 -n 2 >nul & {last})");
        let (c, tmp) = (wide(&cmd), wide(&temp.display().to_string()));
        unsafe {
            ShellExecuteW(None, w!("open"), w!("cmd.exe"), pcw(&c), pcw(&tmp), SW_HIDE);
        }
    }
    if left.is_empty() { 0 } else { 4 }
}

pub fn uninstall_from_menu() {
    let exe = installed_exe();
    let target = if exe.is_file() { exe } else { util::exe_path() };
    let p = wide(&target.display().to_string());
    unsafe {
        ShellExecuteW(None, w!("open"), pcw(&p), w!("--uninstall"), PCWSTR::null(), SW_SHOWNORMAL);
    }
}
