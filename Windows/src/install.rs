//! One exe that installs itself for the current user: no admin rights, a Start menu entry,
//! an entry in Settings → Apps → Installed apps, and a start at sign-in.

use std::path::{Path, PathBuf};
use std::io::Read;

use windows::core::{w, Interface, HSTRING, IUnknown, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::StructuredStorage::PROPVARIANT;
use windows::Win32::System::Com::*;
use windows::Win32::System::Registry::*;
use windows::Win32::System::Threading::*;
use windows::Win32::UI::Controls::*;
use windows::Win32::Storage::EnhancedStorage::{PKEY_AppUserModel_ID, PKEY_Title};
use windows::Win32::UI::Shell::PropertiesSystem::*;
use windows::Win32::UI::Shell::Common::{IObjectArray, IObjectCollection};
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

/// Keep installer questions in front of the downloaded file's Explorer window. A task
/// dialog that opens behind Explorer is indistinguishable from a hung installer.
unsafe extern "system" fn on_top(h: HWND, what: TASKDIALOG_NOTIFICATIONS, _: WPARAM, _: LPARAM, _: isize) -> windows::core::HRESULT {
    if what == TDN_CREATED {
        unsafe {
            let _ = SetForegroundWindow(h);
        }
    }
    windows::core::HRESULT(0)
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
    let list: windows::core::Result<ICustomDestinationList> = unsafe { CoCreateInstance(&DestinationList, None, CLSCTX_INPROC_SERVER) };
    if let Ok(list) = list {
        let _ = unsafe { list.DeleteList(&HSTRING::from(AUMID)) };
    }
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

/// Start the candidate and check its own expected version within ten seconds.
fn runs(exe: &Path, stage: &str, version: &str) -> bool {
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
            Ok(Some(code)) if code.success() => break,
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
    out.trim() == format!("Flick {version}")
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
        // Keep sign-in launches quiet. A launch from the Start menu or taskbar is
        // an explicit request and is handled differently by `main`.
        set_string(HKEY_CURRENT_USER, RUN_KEY, "Flick", &format!("\"{}\" --startup", exe.display()));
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

/// Adds the small set of actions shown when Flick is right-clicked on the taskbar.
/// Windows owns the menu and starts the same installed executable, so the taskbar pin,
/// Start menu and these actions all share one AUMID and one update path.
fn jump_list(target: &Path) -> windows::core::Result<()> {
    let list: ICustomDestinationList = unsafe { CoCreateInstance(&DestinationList, None, CLSCTX_INPROC_SERVER)? };
    unsafe { list.SetAppID(&HSTRING::from(AUMID))?; }
    let mut slots = 0u32;
    let _removed: IObjectArray = unsafe { list.BeginList(&mut slots)? };
    let tasks: IObjectCollection = unsafe { CoCreateInstance(&EnumerableObjectCollection, None, CLSCTX_INPROC_SERVER)? };
    for (args, title) in [("--settings", "Settings"), ("--new", "New request"), ("--talk", "Start a call")] {
        let link: IShellLinkW = unsafe { CoCreateInstance(&ShellLink, None, CLSCTX_INPROC_SERVER)? };
        let path = HSTRING::from(target.as_os_str());
        unsafe {
            link.SetPath(&path)?;
            link.SetArguments(&HSTRING::from(args))?;
            link.SetDescription(&HSTRING::from(title))?;
            link.SetIconLocation(&path, 0)?;
            let store: IPropertyStore = link.cast()?;
            store.SetValue(&PKEY_Title, &PROPVARIANT::from(title))?;
            store.Commit()?;
            let unknown: IUnknown = link.cast()?;
            tasks.AddObject(&unknown)?;
        }
    }
    unsafe {
        list.AddUserTasks(&tasks)?;
        list.CommitList()
    }
}

/// Windows lets no app pin itself. It may only ask, from the front, just after something you
/// clicked, and then Windows shows its own Yes or No. Not waited for: the box is Windows'.
pub fn ask_to_pin() -> windows::core::Result<bool> {
    let bar = windows::UI::Shell::TaskbarManager::GetDefault()?;
    if !bar.IsPinningAllowed()? {
        return Ok(false);
    }
    bar.RequestPinCurrentAppAsync()?;
    Ok(true)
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
    use windows::Win32::System::ProcessStatus::EnumProcesses;
    let root = dir.display().to_string().to_lowercase();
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
                if path.starts_with(&format!("{root}\\")) {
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

fn launch_args() -> impl Iterator<Item = String> {
    std::env::args().filter(|a| matches!(a.as_str(), "--startup" | "--settings" | "--talk" | "--new"))
}

fn launch(exe: &Path) {
    if std::env::var_os("FLICK_NO_LAUNCH").is_none() {
        if let Err(e) = std::process::Command::new(exe).args(launch_args()).spawn() {
            log(&format!("could not start installed Flick: {e}"));
        }
    }
}

pub(crate) fn checksum(path: &Path) -> std::io::Result<String> {
    use sha2::Digest;
    let mut hash = sha2::Sha256::new();
    let mut file = std::fs::File::open(path)?;
    let mut buf = vec![0u8; 128 * 1024];
    loop {
        let n = file.read(&mut buf)?;
        if n == 0 { break; }
        hash.update(&buf[..n]);
    }
    Ok(hash.finalize().iter().map(|b| format!("{b:02x}")).collect())
}

// Ask and close in the same window message. On a timeout, leave the app alone.
fn quit_if_idle() -> bool {
    unsafe {
        let Ok(h) = FindWindowW(w!("Flick.Host"), None) else { return true };
        let mut pid = 0;
        GetWindowThreadProcessId(h, Some(&mut pid));
        let Ok(process) = OpenProcess(PROCESS_SYNCHRONIZE, false, pid) else { return false };
        let mut result = 0usize;
        let sent = SendMessageTimeoutW(h, crate::app::WM_FLICK_BUSY, WPARAM(1), LPARAM(0),
            SMTO_ABORTIFHUNG | SMTO_BLOCK, 1500, Some(&mut result));
        // An older Flick doesn't implement the idle handshake and returns zero.
        let closing = sent.0 != 0 && (result == 2 || (result == 0 && PostMessageW(Some(h), WM_CLOSE, WPARAM(0), LPARAM(0)).is_ok()));
        let stopped = closing && WaitForSingleObject(process, 5000) == WAIT_OBJECT_0;
        let _ = CloseHandle(process);
        stopped
    }
}

fn pending() -> PathBuf { installed_exe().with_extension("pending.exe") }
fn marker() -> PathBuf { installed_exe().with_extension("pending.sha256") }

pub fn update_ready() -> bool {
    marker().is_file() && pending().is_file()
}

// The marker is committed last. Partial downloads never share a name with the
// installer's swap or backup, and can never start on the next launch.
fn stage_update(part: &Path, version: &str, expected: &str) -> bool {
    let stamp = part.with_extension("sha256.tmp");
    let ok = checksum(part).is_ok_and(|sum| sum == expected)
        && std::fs::write(&stamp, format!("{version} {expected}")).is_ok()
        && std::fs::rename(part, pending()).is_ok()
        && std::fs::rename(&stamp, marker()).is_ok();
    let _ = std::fs::remove_file(part);
    let _ = std::fs::remove_file(stamp);
    if ok { log("verified update ready for restart"); }
    ok
}

fn version_number(s: &str) -> Option<[u32; 3]> {
    let mut parts = s.split('.');
    let n = [parts.next()?.parse().ok()?, parts.next()?.parse().ok()?, parts.next()?.parse().ok()?];
    parts.next().is_none().then_some(n)
}

pub fn finish_staged() -> bool {
    if !is_installed_copy() { return false; }
    let Ok(stamp) = std::fs::read_to_string(marker()) else { return false };
    let file = pending();
    let (version, expected) = stamp.split_once(' ').unwrap_or_default();
    // Prevent another writer from changing the checked bytes before launch.
    use std::os::windows::fs::OpenOptionsExt;
    let guard = std::fs::OpenOptions::new().read(true).share_mode(1).open(&file);
    if guard.is_err() || version_number(version) < version_number(env!("CARGO_PKG_VERSION"))
        || !checksum(&file).is_ok_and(|sum| sum == expected)
        || !runs(&file, "pending", version)
    {
        drop(guard);
        log("discarding invalid pending update");
        let _ = std::fs::remove_file(marker());
        let _ = std::fs::remove_file(file);
        return false;
    }
    // Consume the marker before starting the installer so rollback cannot loop.
    if std::fs::remove_file(marker()).is_err() { return false; }
    let result = std::process::Command::new(&file).args(["--quiet", "--apply-update"])
        .arg(std::process::id().to_string()).args(launch_args()).spawn();
    if result.is_err() {
        let _ = std::fs::write(marker(), stamp);
        return false;
    }
    true
}

// The pending exe is an ordinary installer. Once the old process has saved and
// exited, it can use the same checked swap and rollback as a manual update.
fn wait_for_parent(pid: u32) -> bool {
    unsafe {
        let Ok(process) = OpenProcess(PROCESS_SYNCHRONIZE, false, pid) else { return true };
        let left = WaitForSingleObject(process, 15000) == WAIT_OBJECT_0;
        let _ = CloseHandle(process);
        left
    }
}

pub fn check_for_update() {
    use std::sync::atomic::{AtomicBool, Ordering};
    static CHECKING: AtomicBool = AtomicBool::new(false);
    if !is_installed_copy() || update_ready() || CHECKING.swap(true, Ordering::AcqRel) { return; }
    util::spawn("update", || {
        // Clean up the last installer after it has released its own image.
        let _ = std::fs::remove_file(pending());
        if std::env::var_os("FLICK_TEST_HITS").is_none() && std::env::var_os("FLICK_FAKE_AGENT").is_none() {
            let _ = fetch_update();
        }
        CHECKING.store(false, Ordering::Release);
    });
}

fn newer_x64<'a>(listing: &'a str, current: &str) -> Option<(&'a str, &'a str, &'a str)> {
    let mut rows = listing.lines().filter(|line| line.starts_with("windows-x64 "));
    let row = rows.next()?;
    if rows.next().is_some() { return None; }
    let fields: Vec<_> = row.split_ascii_whitespace().collect();
    let ["windows-x64", version, tag, expected, "Flick-Windows-x64.exe"] = fields.as_slice() else { return None };
    let release = tag.strip_prefix("windows-native-")?;
    if version_number(version)? <= version_number(current)? || release.is_empty()
        || !release.bytes().all(|b| b.is_ascii_digit())
        || expected.len() != 64 || !expected.bytes().all(|b| b.is_ascii_hexdigit()) { return None; }
    Some((version, tag, expected))
}

#[test]
fn only_one_strictly_newer_x64_release_is_eligible() {
    let sum = "e4".repeat(32);
    let row = format!("windows-x64 0.10.0 windows-native-14 {sum} Flick-Windows-x64.exe");
    assert_eq!(newer_x64(&row, "0.9.9"), Some(("0.10.0", "windows-native-14", sum.as_str())));
    assert_eq!(newer_x64(&row, "0.10.0"), None);
    assert_eq!(newer_x64(&row, "1.0.0"), None);
    for bad in [row.replace("x64", "arm64"), row.replace(&sum, "broken"), row.replace("-14", "-../14"),
                row.replace("0.10.0", "0.10.0.1"), format!("{row}\n{row}")] {
        assert_eq!(newer_x64(&bad, "0.9.2"), None);
    }
}

fn fetch_update() -> Option<()> {
    let mut list = Vec::new();
    download("raw.githubusercontent.com", "/SrihariPHS/Flick/main/latest.txt", &mut list, 64 * 1024)?;
    let listing = std::str::from_utf8(&list).ok()?;
    let (version, tag, expected) = newer_x64(listing, env!("CARGO_PKG_VERSION"))?;
    let part = installed_exe().with_extension("download.part");
    let path = format!("/SrihariPHS/Flick/releases/download/{tag}/Flick-Windows-x64.exe");
    let mut out = std::fs::File::create(&part).ok()?;
    let done = download("github.com", &path, &mut out, 256 * 1024 * 1024).is_some() && out.sync_all().is_ok();
    drop(out);
    if done && !update_ready() && crate::settings::Settings::load().automatic_updates {
        stage_update(&part, version, &expected.to_ascii_lowercase());
    } else {
        let _ = std::fs::remove_file(part);
    }
    Some(())
}

fn download(host: &str, path: &str, out: &mut impl std::io::Write, limit: usize) -> Option<()> {
    use windows::Win32::Networking::WinHttp::*;
    struct Http(*mut core::ffi::c_void);
    impl Drop for Http {
        fn drop(&mut self) { unsafe { let _ = WinHttpCloseHandle(self.0); } }
    }
    let handle = |h: *mut core::ffi::c_void| (!h.is_null()).then(|| Http(h));
    unsafe {
        let session = handle(WinHttpOpen(w!("Flick"), WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY, PCWSTR::null(), PCWSTR::null(), 0))?;
        WinHttpSetTimeouts(session.0, 5000, 10000, 15000, 20000).ok()?;
        let site = handle(WinHttpConnect(session.0, &HSTRING::from(host), INTERNET_DEFAULT_HTTPS_PORT, 0))?;
        let request = handle(WinHttpOpenRequest(site.0, w!("GET"), &HSTRING::from(path), PCWSTR::null(), PCWSTR::null(), std::ptr::null(), WINHTTP_FLAG_SECURE))?;
        WinHttpSendRequest(request.0, None, None, 0, 0, 0).ok()?;
        WinHttpReceiveResponse(request.0, std::ptr::null_mut()).ok()?;
        let (mut status, mut size) = (0u32, 4u32);
        WinHttpQueryHeaders(request.0, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, PCWSTR::null(), Some(&mut status as *mut u32 as _), &mut size, std::ptr::null_mut()).ok()?;
        if status != 200 { return None; }
        let mut left = limit;
        let mut buf = vec![0u8; 64 * 1024];
        loop {
            let mut n = 0;
            WinHttpReadData(request.0, buf.as_mut_ptr() as _, buf.len() as u32, &mut n).ok()?;
            if n == 0 { return Some(()); }
            left = left.checked_sub(n as usize)?;
            out.write_all(&buf[..n as usize]).ok()?;
        }
    }
}

/// Copies this exe into place, registers it and starts the installed copy.
pub fn install(quiet: bool) -> i32 {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_APARTMENTTHREADED);
    }
    let parent = std::env::args().skip_while(|a| a != "--apply-update").nth(1).and_then(|p| p.parse().ok());
    if parent.is_some_and(|pid| !wait_for_parent(pid)) { return 3; }
    let updating = installed_exe().is_file();
    let beta3 = key_exists(BETA3_KEY);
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
    if updating && !quit_if_idle() {
        let part = installed_exe().with_extension(format!("{}.part", std::process::id()));
        let src = util::exe_path();
        let ready = checksum(&src).is_ok_and(|sum| std::fs::copy(&src, &part).is_ok()
            && stage_update(&part, env!("CARGO_PKG_VERSION"), &sum));
        if !quiet {
            message(if ready { "Flick is busy. The update will finish the next time you open Flick." }
                else { "Flick is busy. Finish your request and run this installer again." });
        }
        return if ready { 5 } else { 3 };
    }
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
    if let Err(f) = crate::swap::replace(&me, &dest, 20, |p| runs(p, if p == dest.as_path() { "placed" } else { "staged" }, env!("CARGO_PKG_VERSION"))) {
        use crate::swap::Failure;
        log(&format!("install failed: {f:?}"));
        if parent.is_some() { launch(&dest); }
        if !updating {
            let _ = std::fs::remove_dir_all(&dir);
        }
        if !quiet {
            message(match f {
            Failure::Copy => "Flick couldn't write its program file. Check there's free space, then run the installer again.",
            Failure::Busy => "Flick couldn't replace its program file. Quit Flick and run the installer again.",
            Failure::Check | Failure::Place => if updating { "This copy of Flick didn't start correctly, so your installed Flick was kept as it was." } else { "This copy of Flick didn't start correctly, so nothing was installed." },
        });
        }
        return 3;
    }
    let link = util::programs_menu().join("Flick.lnk");
    if let Err(e) = shortcut(&dest, &link) {
        log(&format!("shortcut: {e}"));
    }
    if let Err(e) = jump_list(&dest) {
        // A policy or an older shell can reject jump lists without making installation
        // unsafe. The Start menu link remains the fallback entry point.
        log(&format!("jump list: {e}"));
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
        if parent.is_some() { launch(&dest); }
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
    if !settings.desktop_icon {
        match shortcut(&dest, &util::desktop().join("Flick.lnk")) {
            Ok(()) => { settings.desktop_icon = true; settings.save(); }
            Err(e) => log(&format!("desktop shortcut: {e}")),
        }
    }
    if settings.start_with_windows {
        set_autostart(true);
    }
    let _ = std::fs::remove_file(marker());
    launch(&dest);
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
    unregister();
    // Large, and fetched again if Flick comes back. The sign-in is kept elsewhere.
    let _ = std::fs::remove_dir_all(crate::helper::dir());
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
        for _ in 0..20 {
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
