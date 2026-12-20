//! One exe that installs itself for the current user: no admin rights, a Start menu entry,
//! an entry in Settings → Apps → Installed apps, and a start at sign-in.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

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

static DIALOG: AtomicBool = AtomicBool::new(false);

pub fn dialog_open() -> bool {
    DIALOG.load(Ordering::Relaxed)
}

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
    DIALOG.store(true, Ordering::Relaxed);
    unsafe {
        MessageBoxW(None, pcw(&t), w!("Flick"), MB_OK | MB_ICONINFORMATION | MB_SETFOREGROUND);
    }
    DIALOG.store(false, Ordering::Relaxed);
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
        pszVerificationText: c.as_ref().map(|c| pcw(c)).unwrap_or(PCWSTR::null()),
        ..Default::default()
    };
    let mut pressed = 0;
    let mut checked = BOOL(0);
    DIALOG.store(true, Ordering::Relaxed);
    let r = unsafe { TaskDialogIndirect(&cfg, Some(&mut pressed), None, Some(&mut checked)) };
    DIALOG.store(false, Ordering::Relaxed);
    if r.is_err() {
        // Without the v6 common controls, fall back to a plain box.
        let text = wide(&format!("{title}\n\n{body}"));
        let answer = unsafe { MessageBoxW(None, pcw(&text), w!("Flick"), MB_OKCANCEL | MB_ICONQUESTION | MB_SETFOREGROUND) };
        return (answer == IDOK, false);
    }
    (pressed == 100, checked.as_bool())
}

use windows::core::BOOL;

fn set_string(root: HKEY, key: &str, name: &str, value: &str) {
    let (k, n, v) = (wide(key), wide(name), wide(value));
    unsafe {
        let mut h = HKEY::default();
        if RegCreateKeyExW(root, pcw(&k), None, None, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, None, &mut h, None) == ERROR_SUCCESS {
            let bytes = std::slice::from_raw_parts(v.as_ptr() as *const u8, v.len() * 2);
            let _ = RegSetValueExW(h, pcw(&n), None, REG_SZ, Some(bytes));
            let _ = RegCloseKey(h);
        }
    }
}

fn set_dword(root: HKEY, key: &str, name: &str, value: u32) {
    let (k, n) = (wide(key), wide(name));
    unsafe {
        let mut h = HKEY::default();
        if RegCreateKeyExW(root, pcw(&k), None, None, REG_OPTION_NON_VOLATILE, KEY_SET_VALUE, None, &mut h, None) == ERROR_SUCCESS {
            let _ = RegSetValueExW(h, pcw(&n), None, REG_DWORD, Some(&value.to_le_bytes()));
            let _ = RegCloseKey(h);
        }
    }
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
        set_string(HKEY_CURRENT_USER, RUN_KEY, "Flick", &format!("\"{}\"", exe.display()));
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

fn launch(exe: &Path) {
    let p = wide(&exe.display().to_string());
    unsafe {
        ShellExecuteW(None, w!("open"), pcw(&p), PCWSTR::null(), PCWSTR::null(), SW_SHOWNORMAL);
    }
}

/// Copies this exe into place, registers it and starts the installed copy.
pub fn install(quiet: bool) -> i32 {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    let updating = installed_exe().is_file();
    if !quiet {
        let body = if updating {
            "Flick is already installed. This replaces it with this version and keeps your settings."
        } else {
            "Flick installs for you only, in your user folder. No administrator rights are needed. It adds Flick to the Start menu and to Installed apps, and starts it when you sign in. You can turn that off in Flick's menu."
        };
        if !ask(if updating { "Update Flick?" } else { "Install Flick?" }, body, if updating { "Update" } else { "Install" }, "Cancel") {
            return 1;
        }
    }
    close_running();
    let dir = install_dir();
    if std::fs::create_dir_all(&dir).is_err() {
        message("Flick couldn't create its folder in your user profile.");
        return 2;
    }
    let me = util::exe_path();
    let dest = installed_exe();
    let mut copied = false;
    for _ in 0..20 {
        if std::fs::copy(&me, &dest).is_ok() {
            copied = true;
            break;
        }
        std::thread::sleep(std::time::Duration::from_millis(250));
    }
    if !copied {
        message("Flick couldn't replace its program file. Quit Flick from the notification area and run the installer again.");
        return 3;
    }
    let link = util::programs_menu().join("Flick.lnk");
    if let Err(e) = shortcut(&dest, &link) {
        log(&format!("shortcut: {e}"));
    }
    let size = std::fs::metadata(&dest).map(|m| (m.len() / 1024) as u32).unwrap_or(0);
    let d = dest.display().to_string();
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
        set_string(HKEY_CURRENT_USER, UNINSTALL_KEY, name, &value);
    }
    set_dword(HKEY_CURRENT_USER, UNINSTALL_KEY, "EstimatedSize", size);
    set_dword(HKEY_CURRENT_USER, UNINSTALL_KEY, "NoModify", 1);
    set_dword(HKEY_CURRENT_USER, UNINSTALL_KEY, "NoRepair", 1);
    let settings = crate::settings::Settings::load();
    if settings.start_with_windows {
        set_autostart(true);
    }
    if std::env::var("FLICK_NO_LAUNCH").is_err() {
        launch(&dest);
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
    let _ = std::fs::remove_file(util::programs_menu().join("Flick.lnk"));
    delete_value(RUN_KEY, "Flick");
    let k = wide(UNINSTALL_KEY);
    unsafe {
        let _ = RegDeleteTreeW(HKEY_CURRENT_USER, pcw(&k));
    }
    if wipe {
        let _ = std::fs::remove_dir_all(util::data_dir());
        let _ = std::fs::remove_dir_all(util::local_dir());
    }
    // A running exe can't delete itself, so a hidden shell does it once Flick has exited.
    let dir = install_dir();
    if dir.exists() {
        let cmd = format!("/c ping 127.0.0.1 -n 3 >nul & rmdir /s /q \"{}\"", dir.display());
        let c = wide(&cmd);
        unsafe {
            ShellExecuteW(None, w!("open"), w!("cmd.exe"), pcw(&c), PCWSTR::null(), SW_HIDE);
        }
    }
    if !quiet {
        message("Flick was removed.");
    }
    0
}

pub fn uninstall_from_menu() {
    let exe = installed_exe();
    let target = if exe.is_file() { exe } else { util::exe_path() };
    let p = wide(&target.display().to_string());
    unsafe {
        ShellExecuteW(None, w!("open"), pcw(&p), w!("--uninstall"), PCWSTR::null(), SW_SHOWNORMAL);
    }
}
