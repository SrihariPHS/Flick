//! The box for the person's own model server. Only Credential Manager and the
//! masked field supply keys. A check never blocks the box or changes a secret.
use crate::{keys, server};
use std::sync::mpsc::{self, Receiver, TryRecvError};
use windows::{
    core::{w, HSTRING, PCWSTR},
    Win32::{
        Foundation::*,
        Graphics::{Dwm::*, Gdi::*},
        System::LibraryLoader::GetModuleHandleW,
        UI::{Controls::*, Input::KeyboardAndMouse::EnableWindow, WindowsAndMessaging::*},
    },
};

const ADDRESS: i32 = 101;
const KEY: i32 = 102;
const FORGET: i32 = 103;
const NOTE: i32 = 104;
const TIMER: usize = 11;

struct Form {
    url: String,
    model: String,
    dark: bool,
    checking: Option<Receiver<Result<(String, String, String), String>>>,
}

/// The server's address and first model. An empty address means it was forgotten.
pub fn ask(owner: HWND, url: &str) -> Option<(String, String)> {
    let theme = crate::theme::Theme::current();
    let mut form = Form {
        url: url.into(),
        model: String::new(),
        dark: theme.dark && !theme.high_contrast,
        checking: None,
    };
    let code = unsafe {
        let instance = GetModuleHandleW(None).ok()?;
        DialogBoxParamW(
            Some(instance.into()),
            PCWSTR(201 as *const u16),
            Some(owner),
            Some(dialog),
            LPARAM(&mut form as *mut Form as isize),
        )
    };
    if code == -1 {
        crate::install::message("Windows couldn’t open the model server settings.");
    }
    (code == 1).then_some((form.url, form.model))
}

unsafe fn value(h: HWND, id: i32) -> String {
    let mut buf = [0u16; 4097];
    let n = GetDlgItemTextW(h, id, &mut buf) as usize;
    String::from_utf16_lossy(&buf[..n]).trim().to_owned()
}

unsafe fn note(h: HWND, text: &str) {
    let _ = SetDlgItemTextW(h, NOTE, &HSTRING::from(text));
}

unsafe fn enable(h: HWND, id: i32, on: bool) {
    if let Ok(field) = GetDlgItem(Some(h), id) {
        let _ = EnableWindow(field, on);
    }
}

unsafe fn status(h: HWND, old: &str) {
    let url = value(h, ADDRESS);
    let same = server::origin(&url) == server::origin(old);
    enable(h, FORGET, !old.is_empty());
    if same && keys::read(&url).is_some() {
        note(h, "A key is saved for this server. Leave the field blank to keep it, or enter a replacement.");
    } else if !same && keys::read(old).is_some() {
        note(
            h,
            "Connecting to another server removes the previous server’s saved key.",
        );
    } else {
        note(h, "Windows keeps the key safe. Press Connect to see which AIs the server has.");
    }
}

unsafe fn check(h: HWND, form: *mut Form) -> Result<(), String> {
    let url = value(h, ADDRESS);
    let entered = value(h, KEY);
    let mut key = entered.clone();
    let origin = server::origin(&url).ok_or(server::ADDRESS)?;
    if key.is_empty() && server::origin(&(*form).url).as_ref() == Some(&origin) {
        key = keys::read(&url).unwrap_or_default();
    }
    if !key.is_empty() && (!keys::valid(&key) || url.contains(&key)) {
        return Err("Enter the API key only in the key field, without spaces.".into());
    }
    let (tx, rx) = mpsc::channel();
    if SetTimer(Some(h), TIMER, 60, None) == 0 {
        return Err("Windows couldn’t start the server check.".into());
    }
    (*form).checking = Some(rx);
    for id in [ADDRESS, KEY, FORGET, IDOK.0] {
        enable(h, id, false);
    }
    note(h, "Checking the server…");
    std::thread::spawn(move || {
        let _ = tx.send(server::check_address(&url, &key).map(|(url, model)| (url, model, entered)));
    });
    Ok(())
}

fn finish(old: &str, url: &str, key: &str) -> Result<(), String> {
    if !key.is_empty() && !keys::save(url, key) {
        return Err("Windows couldn’t save this key. Try again.".into());
    }
    if server::origin(old).is_some()
        && server::origin(old) != server::origin(url)
        && !keys::forget(old)
    {
        return Err("Windows couldn’t remove the old key. Try again.".into());
    }
    Ok(())
}

unsafe extern "system" fn dialog(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> isize {
    if msg == WM_INITDIALOG {
        let form = lp.0 as *mut Form;
        if (*form).dark {
            let yes = 1i32;
            let _ = DwmSetWindowAttribute(
                h,
                DWMWA_USE_IMMERSIVE_DARK_MODE,
                std::ptr::addr_of!(yes).cast(),
                4,
            );
            for id in [ADDRESS, KEY, FORGET, IDOK.0, IDCANCEL.0] {
                if let Ok(control) = GetDlgItem(Some(h), id) {
                    let look = if matches!(id, ADDRESS | KEY) { w!("DarkMode_CFD") } else { w!("DarkMode_Explorer") };
                    let _ = SetWindowTheme(control, look, PCWSTR::null());
                }
            }
        }
        let _ = SetDlgItemTextW(h, ADDRESS, &HSTRING::from(&(*form).url));
        SendDlgItemMessageW(
            h,
            ADDRESS,
            EM_SETCUEBANNER,
            WPARAM(0),
            LPARAM(w!("http://localhost:11434/v1").0 as isize),
        );
        for id in [ADDRESS, KEY] {
            SendDlgItemMessageW(h, id, EM_SETLIMITTEXT, WPARAM(4096), LPARAM(0));
        }
        status(h, &(*form).url);
        SetWindowLongPtrW(h, GWLP_USERDATA, lp.0);
        return 1;
    }
    let form = GetWindowLongPtrW(h, GWLP_USERDATA) as *mut Form;
    if form.is_null() {
        return 0;
    }
    match msg {
        WM_CTLCOLORDLG | WM_CTLCOLORSTATIC | WM_CTLCOLOREDIT if (*form).dark => {
            let dc = HDC(wp.0 as _);
            let bg = COLORREF(if msg == WM_CTLCOLOREDIT {
                0x383838
            } else {
                0x202020
            });
            SetBkColor(dc, bg);
            SetTextColor(dc, COLORREF(0xf5f5f5));
            SetDCBrushColor(dc, bg);
            return GetStockObject(DC_BRUSH).0 as isize;
        }
        WM_COMMAND => {
            let id = (wp.0 & 0xffff) as i32;
            if id == IDCANCEL.0 {
                let _ = EndDialog(h, 0);
            } else if (*form).checking.is_some() {
                return 0;
            } else if id == ADDRESS && (wp.0 >> 16) as u32 == EN_CHANGE {
                // A typed key never follows an address edit.
                let _ = SetDlgItemTextW(h, KEY, w!(""));
                status(h, &(*form).url);
            } else if id == FORGET {
                if keys::forget(&(*form).url) {
                    (*form).url.clear();
                    let _ = EndDialog(h, 1);
                } else {
                    note(
                        h,
                        "Windows couldn’t remove the key. Try again.",
                    );
                }
            } else if id == IDOK.0 {
                if let Err(e) = check(h, form) {
                    note(h, &e);
                }
            } else {
                return 0;
            }
        }
        WM_TIMER if wp.0 == TIMER => {
            let Some(rx) = (*form).checking.as_ref() else {
                return 0;
            };
            let checked = match rx.try_recv() {
                Err(TryRecvError::Empty) => return 1,
                Err(_) => Err("The check ended early. Try again.".into()),
                Ok(result) => result,
            };
            let _ = KillTimer(Some(h), TIMER);
            (*form).checking = None;
            let result =
                checked.and_then(|(url, model, key)| finish(&(*form).url, &url, &key).map(|_| (url, model)));
            match result {
                Ok((url, model)) => {
                    ((*form).url, (*form).model) = (url, model);
                    let _ = EndDialog(h, 1);
                }
                Err(reason) => {
                    for id in [ADDRESS, KEY, IDOK.0] {
                        enable(h, id, true);
                    }
                    status(h, &(*form).url);
                    note(h, &reason);
                    // Fields that were switched off lost the keyboard. The address is what to change next.
                    if let Ok(field) = GetDlgItem(Some(h), ADDRESS) {
                        SendMessageW(h, WM_NEXTDLGCTL, Some(WPARAM(field.0 as usize)), Some(LPARAM(1)));
                    }
                }
            }
        }
        _ => return 0,
    }
    1
}

/// A one-time code goes straight to the waiting login process, never to Settings.
pub fn login_code(owner: HWND) -> Option<String> {
    unsafe extern "system" fn code_dialog(h: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> isize {
        if msg == WM_INITDIALOG {
            SetWindowLongPtrW(h, GWLP_USERDATA, lp.0);
            SendDlgItemMessageW(h, KEY, EM_SETLIMITTEXT, WPARAM(4096), LPARAM(0));
            return 1;
        }
        if msg == WM_COMMAND {
            let id = (wp.0 & 0xffff) as i32;
            if id == IDOK.0 {
                let code = value(h, KEY);
                if !code.is_empty() {
                    *(GetWindowLongPtrW(h, GWLP_USERDATA) as *mut String) = code;
                    let _ = EndDialog(h, 1);
                }
                return 1;
            }
            if id == IDCANCEL.0 {
                let _ = EndDialog(h, 0);
                return 1;
            }
        }
        0
    }
    let mut code = String::new();
    let result = unsafe {
        let instance = GetModuleHandleW(None).ok()?;
        DialogBoxParamW(Some(instance.into()), PCWSTR(202 as *const u16), Some(owner), Some(code_dialog), LPARAM(&mut code as *mut String as isize))
    };
    (result == 1).then_some(code)
}
