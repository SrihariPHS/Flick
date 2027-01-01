//! The boxes for the person's own model server and for a sign-in code. Only Credential Manager and the
//! masked field supply keys. A check never blocks the box or changes a secret.
use crate::card::{self, enable, say, value, Card, Event, Field, EXTRA, NOTE};
use crate::{keys, server};
use std::sync::mpsc::{self, Receiver, TryRecvError};
use windows::Win32::{Foundation::*, UI::WindowsAndMessaging::*};

const ADDRESS: i32 = card::FIELD;
const KEY: i32 = card::FIELD + 1;
const TIMER: usize = 11;
const SAFE: &str = "Windows keeps the key safe. Press Connect to see which AIs the server has.";

struct Form {
    url: String,
    model: String,
    checking: Option<Receiver<Result<(String, String, String), String>>>,
}

/// The server's address and first model. An empty address means it was forgotten.
pub fn ask(owner: HWND, url: &str) -> Option<(String, String)> {
    let mut form = Form { url: url.into(), model: String::new(), checking: None };
    let fields = [
        Field { label: "Server &address", hint: "On your own network, http:// works too, without a key.", cue: "http://localhost:11434/v1", text: url, secret: false },
        Field { label: "API &key (optional)", secret: true, ..Default::default() },
    ];
    let card = Card { name: "Model server", title: "Use your own AI server", body: "For Ollama, LM Studio or any server that works like them.", fields: &fields, note: Some(SAFE),
        extra: (!url.is_empty()).then_some("&Forget this server"), yes: "&Connect", no: Some("Cancel"), ..Default::default() };
    let code = card::show(Some(owner), &card, &mut |h, e| unsafe { form.on(h, e) });
    if code.is_none() {
        crate::install::message("Windows couldn’t open the model server settings.");
    }
    (code == Some(1)).then_some((form.url, form.model))
}

unsafe fn status(h: HWND, old: &str) {
    let url = value(h, ADDRESS);
    let same = server::origin(&url) == server::origin(old);
    enable(h, EXTRA, true);
    if same && keys::read(&url).is_some() {
        say(h, NOTE, "A key is saved for this server. Leave the field blank to keep it, or enter a replacement.");
    } else if !same && keys::read(old).is_some() {
        say(
            h,
            NOTE,
            "Connecting to another server removes the previous server’s saved key.",
        );
    } else {
        say(h, NOTE, SAFE);
    }
}

impl Form {
    unsafe fn on(&mut self, h: HWND, e: Event) -> Option<isize> {
        match e {
            Event::Open => status(h, &self.url),
            Event::Timer => return self.checked(h),
            _ if self.checking.is_some() => {}
            Event::Edit(ADDRESS) => {
                // A typed key never follows an address edit.
                say(h, KEY, "");
                status(h, &self.url);
            }
            Event::Edit(_) => {}
            Event::Press(EXTRA) => {
                if keys::forget(&self.url) {
                    self.url.clear();
                    return Some(1);
                }
                say(h, NOTE, "Windows couldn’t remove the key. Try again.");
            }
            Event::Press(_) => {
                if let Err(e) = self.check(h) {
                    say(h, NOTE, &e);
                }
            }
        }
        None
    }

    unsafe fn check(&mut self, h: HWND) -> Result<(), String> {
        let url = value(h, ADDRESS);
        let entered = value(h, KEY);
        let mut key = entered.clone();
        let origin = server::origin(&url).ok_or(server::ADDRESS)?;
        if key.is_empty() && server::origin(&self.url).as_ref() == Some(&origin) {
            key = keys::read(&url).unwrap_or_default();
        }
        if !key.is_empty() && (!keys::valid(&key) || url.contains(&key)) {
            return Err("Enter the API key only in the key field, without spaces.".into());
        }
        let (tx, rx) = mpsc::channel();
        if SetTimer(Some(h), TIMER, 60, None) == 0 {
            return Err("Windows couldn’t start the server check.".into());
        }
        self.checking = Some(rx);
        for id in [ADDRESS, KEY, EXTRA, IDOK.0] {
            enable(h, id, false);
        }
        say(h, NOTE, "Checking the server…");
        std::thread::spawn(move || {
            let _ = tx.send(server::check_address(&url, &key).map(|(url, model)| (url, model, entered)));
        });
        Ok(())
    }

    unsafe fn checked(&mut self, h: HWND) -> Option<isize> {
        let checked = match self.checking.as_ref()?.try_recv() {
            Err(TryRecvError::Empty) => return None,
            Err(_) => Err("The check ended early. Try again.".into()),
            Ok(result) => result,
        };
        let _ = KillTimer(Some(h), TIMER);
        self.checking = None;
        match checked.and_then(|(url, model, key)| finish(&self.url, &url, &key).map(|_| (url, model))) {
            Ok((url, model)) => {
                (self.url, self.model) = (url, model);
                return Some(1);
            }
            Err(reason) => {
                for id in [ADDRESS, KEY, IDOK.0] {
                    enable(h, id, true);
                }
                status(h, &self.url);
                say(h, NOTE, &reason);
                // Fields that were switched off lost the keyboard. The address is what to change next.
                if let Ok(field) = GetDlgItem(Some(h), ADDRESS) {
                    SendMessageW(h, WM_NEXTDLGCTL, Some(WPARAM(field.0 as usize)), Some(LPARAM(1)));
                }
            }
        }
        None
    }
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

/// A one-time code goes straight to the waiting login process, never to Settings.
pub fn login_code(owner: HWND) -> Option<String> {
    let fields = [Field { cue: "Paste it here", secret: true, ..Default::default() }];
    let card = Card { name: "Sign in with Claude", title: "Paste your code", body: "Copy the code from Claude’s page in your browser, then paste it here.",
        fields: &fields, yes: "&Continue", no: Some("Cancel"), ..Default::default() };
    let mut code = String::new();
    let r = card::show(Some(owner), &card, &mut |h, e| unsafe {
        code = value(h, ADDRESS);
        enable(h, IDOK.0, !code.is_empty());
        (matches!(e, Event::Press(_)) && !code.is_empty()).then_some(1)
    });
    (r == Some(1)).then_some(code)
}
