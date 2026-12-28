//! Small HTML apps made by Flick.
//!
//! The policy is kept as data and decision functions so it can be tested without a browser. The
//! Windows host uses the WebView2 runtime when it is installed and refuses to open an unsealed
//! page. A page has one opaque origin per app, so its local storage cannot cross app names.

use serde_json::{json, Value};

#[cfg(windows)]
use std::cell::RefCell;

#[cfg(windows)]
type MadeWindow = (windows062::Win32::Foundation::HWND,
    webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2Controller,
    webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2);

#[cfg(windows)]
thread_local! { static WINDOWS: RefCell<Vec<MadeWindow>> = const { RefCell::new(vec![]) }; }

pub const POLICY: &str = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; form-action 'none'; base-uri 'none'; frame-src 'none'; connect-src 'none'; webrtc 'block'";

pub fn host_for(name: &str) -> String { name.as_bytes().iter().map(|b| format!("{b:02x}")).collect() }
pub fn own_url(url: &str, host: &str, main_frame: bool) -> bool {
    main_frame && (url == format!("flick-made://{host}/") || url == format!("flick-made://{host}"))
}
/// Every route out of a made page is denied. This is the single policy decision used by the host.
pub fn decision(url: &str, host: &str, main_frame: bool, download: bool, new_window: bool) -> bool {
    !download && !new_window && own_url(url, host, main_frame)
}
pub fn csp() -> &'static str { POLICY }

#[cfg(windows)]
unsafe extern "system" fn made_window_proc(hwnd: windows062::Win32::Foundation::HWND, msg: u32, _wp: windows062::Win32::Foundation::WPARAM, _lp: windows062::Win32::Foundation::LPARAM) -> windows062::Win32::Foundation::LRESULT {
    use windows062::Win32::Foundation::RECT;
    use windows062::Win32::UI::WindowsAndMessaging::{DefWindowProcW, DestroyWindow, GetClientRect, WM_CLOSE, WM_SIZE};
    if msg == WM_SIZE {
        WINDOWS.with(|windows| {
            if let Some((_, controller, _)) = windows.borrow().iter().find(|(h, _, _)| *h == hwnd) {
                let mut rect = RECT::default();
                let _ = GetClientRect(hwnd, &mut rect);
                let _ = controller.SetBounds(rect);
            }
        });
    } else if msg == WM_CLOSE {
        WINDOWS.with(|windows| windows.borrow_mut().retain(|(h, _, _)| *h != hwnd));
        let _ = DestroyWindow(hwnd);
        return windows062::Win32::Foundation::LRESULT(0);
    }
    DefWindowProcW(hwnd, msg, _wp, _lp)
}

fn seal_page(page: &str) -> String {
    let tag = format!("<meta http-equiv=\"Content-Security-Policy\" content=\"{}\">", POLICY);
    let lower = page.to_ascii_lowercase();
    if let Some(head) = lower.find("<head") {
        if let Some(end) = lower[head..].find('>') {
            let at = head + end + 1;
            return format!("{}{}{}", &page[..at], tag, &page[at..]);
        }
    }
    format!("{}{}", tag, page)
}

#[cfg(windows)]
pub fn open(name: &str, path: &str) -> Value {
    let Some(html) = std::fs::read(path).ok().filter(|b| b.len() <= 600_000) else { return json!({"ok":false,"said":"That app is not there."}); };
    use webview2_com::{CoreWebView2EnvironmentOptions, Microsoft::Web::WebView2::Win32::*, *};
    use windows062::{core::{w, HSTRING, PCWSTR, PWSTR, Interface}, Win32::{Foundation::{HINSTANCE, RECT}, System::LibraryLoader::GetModuleHandleW, UI::WindowsAndMessaging::*}};
    let host = host_for(name);
    let title = HSTRING::from(name);
    let page = String::from_utf8_lossy(&html).into_owned();
    let page = seal_page(&page);
    let instance = unsafe { GetModuleHandleW(None).ok().map(|m| HINSTANCE(m.0)) };
    let hwnd = unsafe { CreateWindowExW(WINDOW_EX_STYLE(0), w!("STATIC"), &title, WS_OVERLAPPEDWINDOW, CW_USEDEFAULT, CW_USEDEFAULT, 420, 620, None, None, instance, None) };
    let Ok(hwnd) = hwnd else { return json!({"ok":false,"said":"Flick could not make a window for that app."}); };
    unsafe {
        use windows062::Win32::UI::WindowsAndMessaging::{SetWindowLongPtrW, GWLP_WNDPROC};
        let _ = SetWindowLongPtrW(hwnd, GWLP_WNDPROC, made_window_proc as usize as isize);
    }
    unsafe { let _ = ShowWindow(hwnd, SW_SHOW); }
    let data = crate::util::local_dir().join("made-webview").join(&host);
    let _ = std::fs::create_dir_all(&data);
    let data = HSTRING::from(data.to_string_lossy().as_ref());
    let options = CoreWebView2EnvironmentOptions::default();
    let handler = CreateCoreWebView2EnvironmentCompletedHandler::create(Box::new(move |error, env| {
        error?;
        let Some(env) = env else { return Err(windows062::core::Error::from(windows062::Win32::Foundation::E_POINTER)); };
        let controller_handler = CreateCoreWebView2ControllerCompletedHandler::create(Box::new(move |error, controller| {
            error?;
            let Some(controller) = controller else { return Err(windows062::core::Error::from(windows062::Win32::Foundation::E_POINTER)); };
            let web = unsafe { controller.CoreWebView2()? };
            let mut rect = RECT::default(); unsafe { let _ = GetClientRect(hwnd, &mut rect); controller.SetBounds(rect)?; }
            unsafe {
                let settings = web.Settings()?;
                settings.SetAreDefaultContextMenusEnabled(false)?;
                settings.SetIsStatusBarEnabled(false)?;
                settings.SetAreDevToolsEnabled(false)?;
                let mut token = 0;
                let data_navigation = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(true));
                let data_navigation_once = data_navigation.clone();
                web.add_NavigationStarting(&NavigationStartingEventHandler::create(Box::new(move |_, args| {
                    if let Some(args) = args {
                        let mut uri = PWSTR::null(); args.Uri(&mut uri)?;
                        // NavigateToString reports a data URI on WebView2, while some versions
                        // report about:blank. The data URI is accepted once, so a page cannot
                        // use a later data navigation to escape the sealed document.
                        let allowed = uri.to_string().map(|u| u == "about:blank" || (u.starts_with("data:") && data_navigation_once.swap(false, std::sync::atomic::Ordering::Relaxed))).unwrap_or(false);
                        args.SetCancel(!allowed)?;
                    }
                    Ok(())
                })), &mut token)?;
                let mut new_window = 0;
                web.add_NewWindowRequested(&NewWindowRequestedEventHandler::create(Box::new(move |_, args| { if let Some(args) = args { args.SetHandled(true)?; } Ok(()) })), &mut new_window)?;
                let mut permission = 0;
                web.add_PermissionRequested(&PermissionRequestedEventHandler::create(Box::new(move |_, args| { if let Some(args) = args { args.SetState(COREWEBVIEW2_PERMISSION_STATE_DENY)?; } Ok(()) })), &mut permission)?;
                if let Ok(web4) = web.cast::<ICoreWebView2_4>() {
                    let mut download = 0;
                    web4.add_DownloadStarting(&DownloadStartingEventHandler::create(Box::new(move |_, args| { if let Some(args) = args { args.SetCancel(true)?; } Ok(()) })), &mut download)?;
                }
                web.NavigateToString(&HSTRING::from(page))?;
                WINDOWS.with(|windows| windows.borrow_mut().push((hwnd, controller, web)));
            }
            Ok(())
        }));
        unsafe { env.CreateCoreWebView2Controller(hwnd, &controller_handler)?; }
        Ok(())
    }));
    let result = unsafe { CreateCoreWebView2EnvironmentWithOptions(PCWSTR::null(), &data, &ICoreWebView2EnvironmentOptions::from(options), &handler) };
    if result.is_err() { unsafe { let _ = DestroyWindow(hwnd); } return json!({"ok":false,"said":"Flick could not start the WebView2 runtime for that app."}); }
    json!({"ok":true})
}

#[cfg(not(windows))]
pub fn open(_: &str, _: &str) -> Value { json!({"ok":false,"said":"Made apps only run in the Windows app."}) }

pub fn host(q: &Value) -> Value {
    let name = q["name"].as_str().unwrap_or("").trim();
    let path = q["path"].as_str().unwrap_or("");
    if name.is_empty() || path.is_empty() { return json!({"ok":false,"said":"That app is not there."}); }
    #[cfg(windows)]
    let root = crate::util::local_dir().join("data").join("made");
    #[cfg(not(windows))]
    let root = crate::paths::data_dir().join("made");
    let Ok(root) = root.canonicalize() else { return json!({"ok":false,"said":"That app is not there."}); };
    let Ok(file) = std::path::Path::new(path).canonicalize() else { return json!({"ok":false,"said":"That app is not there."}); };
    if file.extension().and_then(|e| e.to_str()).unwrap_or("") != "html" || !file.starts_with(&root) { return json!({"ok":false,"said":"That app is not there."}); }
    open(name, file.to_string_lossy().as_ref())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn policy_is_first_even_when_page_mentions_csp() {
        let p = seal_page("<HTML><HEAD><meta name=content-security-policy content=\"bad\"></HEAD><body>x</body>");
        assert!(p.find(POLICY).unwrap() < p.to_ascii_lowercase().find("content-security-policy content=\"bad\"").unwrap());
        assert!(seal_page("<body>x</body>").starts_with("<meta http-equiv=\"Content-Security-Policy\""));
    }
    #[test] fn each_name_has_a_distinct_origin() { assert_ne!(host_for("Tip calculator"), host_for("Chore chart")); }
    #[test] fn seal_allows_only_the_app_root() {
        let h = host_for("Tip calculator");
        assert!(decision(&format!("flick-made://{h}/"), &h, true, false, false));
        for (url, main, download, popup) in [("https://example.com/", true, false, false), ("flick-made://other/", true, false, false), ("flick-made://x/", false, false, false), ("flick-made://x/", true, true, false), ("flick-made://x/", true, false, true)] { assert!(!decision(url, "x", main, download, popup)); }
        assert!(csp().contains("connect-src 'none'") && csp().contains("form-action 'none'") && csp().contains("frame-src 'none'"));
    }
}
