//! Hears that something was clicked or typed: while a guide waits for its step, and while you show Flick how you do
//! something. It runs only then.
//!
//! For a guide it is where a click was, and that something was typed. For learning it is the name of what was clicked and
//! what a field holds afterwards. Letters are never listened to: only Enter, and a shortcut held with Ctrl, have a name here.

use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde_json::{json, Value};
use windows::Win32::Foundation::POINT;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::app::{post, AppEvent};
use crate::desktop::{describe, Node, Uia};
use crate::util;

/// Ends when it is dropped.
pub struct Eye { over: Arc<AtomicBool> }
impl Drop for Eye { fn drop(&mut self) { self.over.store(true, Ordering::Release); } }

static ROUND: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
/// Which watch counts. What an earlier one still has to say is dropped.
pub fn round() -> u64 { ROUND.load(Ordering::Acquire) }
pub fn given_up() { ROUND.fetch_add(1, Ordering::AcqRel); }

impl Eye {
    pub fn on_step() -> Eye { Eye::open(false) }
    pub fn learning() -> Eye { given_up(); Eye::open(true) }
    fn open(learn: bool) -> Eye {
        let over = Arc::new(AtomicBool::new(false));
        let (end, mine) = (over.clone(), round());
        util::spawn("watch", move || {
            unsafe { let _ = windows::Win32::System::Com::CoInitializeEx(None, windows::Win32::System::Com::COINIT_MULTITHREADED); }
            run(learn, mine, &end);
        });
        Eye { over }
    }
}

/// More than anybody shows in one go.
const MOST: usize = 60;
/// They forgot about it.
const PATIENCE: Duration = Duration::from_secs(600);

fn down(k: VIRTUAL_KEY) -> bool { unsafe { GetAsyncKeyState(k.0 as i32) < 0 } }
/// Whether it is held now, and whether it was pressed since the last look. A tap on a touchpad is over before anybody can look twice.
fn state(k: VIRTUAL_KEY) -> (bool, bool) { let s = unsafe { GetAsyncKeyState(k.0 as i32) }; (s < 0, s & 1 != 0) }
fn last_input() -> u32 {
    let mut i = LASTINPUTINFO { cbSize: std::mem::size_of::<LASTINPUTINFO>() as u32, dwTime: 0 };
    unsafe { let _ = GetLastInputInfo(&mut i); }
    i.dwTime
}
fn pointer() -> POINT { let mut p = POINT::default(); unsafe { let _ = GetCursorPos(&mut p); } p }
fn mine(e: &IUIAutomationElement) -> bool { unsafe { e.CurrentProcessId() }.is_ok_and(|p| p as u32 == std::process::id()) }

/// A field somebody is typing in.
struct Typing { el: IUIAutomationElement, app: String, on: String, role: &'static str, secret: bool, was: String, now: String }

fn run(learn: bool, mine: u64, over: &AtomicBool) {
    let uia = if learn { Uia::new().ok() } else { None };
    let button = if unsafe { GetSystemMetrics(SM_SWAPBUTTON) } != 0 { VK_RBUTTON } else { VK_LBUTTON };
    let (mut pressed, mut enter, mut combo) = (state(button).0, state(VK_RETURN).0, false);
    let (mut tick, mut at, mut typed) = (last_input(), pointer(), None::<Instant>);
    let (mut rows, mut field, mut quiet): (Vec<Value>, Option<Typing>, Instant) = (vec![], None, Instant::now());
    while !over.load(Ordering::Acquire) {
        std::thread::sleep(Duration::from_millis(12));
        let p = pointer();
        let (click, since) = state(button);
        let tap = since && !click && !pressed;
        if click != pressed || tap {
            pressed = click;
            quiet = Instant::now();
            if let (true, Some(u)) = (click || tap, &uia) {
                settle(&mut field, &mut rows);
                if let Some(r) = clicked(u, p) { rows.push(r); }
            }
            if !click && !learn { post(AppEvent::Tried { at: Some((p.x, p.y)), typed: false, enter: false }); }
        }
        let (held, since) = state(VK_RETURN);
        let ret = held || since && !enter;
        if ret && !enter {
            typed = None;
            quiet = Instant::now();
            if learn { settle(&mut field, &mut rows); rows.push(json!({"act": "key", "app": front(), "value": "return"})); }
            else { post(AppEvent::Tried { at: None, typed: false, enter: true }); }
        }
        enter = held;
        if learn {
            let ctrl = down(VK_CONTROL) && !down(VK_MENU);
            let letter = ctrl.then(|| (b'A'..=b'Z').find(|k| down(VIRTUAL_KEY(*k as u16)))).flatten();
            // Pasting changes a field too, and is not a step of its own.
            if let (Some(k), false) = (letter, combo) {
                if !b"VAZX".contains(&k) {
                    settle(&mut field, &mut rows);
                    rows.push(json!({"act": "key", "app": front(), "value": format!("ctrl+{}{}", if down(VK_SHIFT) { "shift+" } else { "" }, (k as char).to_ascii_lowercase())}));
                }
            }
            combo = letter.is_some();
        }
        // Something came in and it was not the mouse, so it was the keyboard.
        let now = last_input();
        if now != tick && p.x == at.x && p.y == at.y && !click && !tap && !ret {
            typed = Some(Instant::now());
            quiet = Instant::now();
            if let (Some(u), None) = (&uia, &field) { field = begin(u); }
        }
        (tick, at) = (now, p);
        // Once they pause, so a half-written word is not taken for the answer.
        if typed.is_some_and(|t| t.elapsed() > Duration::from_millis(if learn { 350 } else { 1100 })) {
            typed = None;
            if let Some(f) = field.as_mut().filter(|f| !f.secret) { f.now = value(&f.el); }
            if !learn { post(AppEvent::Tried { at: None, typed: true, enter: false }); }
        }
        if learn && (rows.len() >= MOST || quiet.elapsed() > PATIENCE) { break; }
    }
    if learn {
        settle(&mut field, &mut rows);
        rows.truncate(MOST);
        post(AppEvent::Shown(mine, rows));
    }
}

fn front() -> String { describe(unsafe { GetAncestor(GetForegroundWindow(), GA_ROOTOWNER) }).app }
fn owner(p: POINT) -> String { describe(unsafe { GetAncestor(WindowFromPoint(p), GA_ROOTOWNER) }).app }

fn role(n: &Node) -> Option<&'static str> {
    Some(match n.role {
        "Button" | "SplitButton" => "AXButton", "CheckBox" => "AXCheckBox", "RadioButton" => "AXRadioButton", "ComboBox" => "AXPopUpButton", "Link" | "Hyperlink" => "AXLink", "Tab" | "TabItem" => "AXTab",
        "Edit" => "AXTextField", "Document" => "AXTextArea", "ListItem" | "DataItem" | "TreeItem" | "Row" => "AXRow", "Slider" => "AXSlider", "MenuItem" => "AXMenuItem", _ => return None,
    })
}
/// The thing under the pointer that a person would name: the button, not the words on it.
fn clicked(u: &Uia, p: POINT) -> Option<Value> {
    let mut e = unsafe { u.a.ElementFromPointBuildCache(p, &u.cache) }.ok()?;
    if mine(&e) { return None; }
    let walk = unsafe { u.a.ControlViewWalker() }.ok()?;
    let mut words = String::new();
    for _ in 0..7 {
        let n = u.node(e.clone())?;
        if words.is_empty() { words = n.name.clone(); }
        if let Some(r) = role(&n) {
            let on = if n.name.is_empty() { words } else { n.name.clone() };
            return Some(if r == "AXMenuItem" { json!({"act": "menu", "app": owner(p), "on": on}) } else { json!({"act": "click", "app": owner(p), "on": on, "role": r}) });
        }
        e = unsafe { walk.GetParentElementBuildCache(&e, &u.cache) }.ok()?;
    }
    (!words.is_empty()).then(|| json!({"act": "click", "app": owner(p), "on": words}))
}
fn begin(u: &Uia) -> Option<Typing> {
    let e = unsafe { u.a.GetFocusedElementBuildCache(&u.cache) }.ok()?;
    if mine(&e) { return None; }
    let n = u.node(e.clone())?;
    let role = role(&n).filter(|r| matches!(*r, "AXTextField" | "AXTextArea" | "AXPopUpButton"))?;
    let secret = unsafe { e.CurrentIsPassword() }.map_or(true, |b| b.as_bool());
    Some(Typing { el: e, app: front(), on: n.name, role, secret, was: n.value.unwrap_or_default(), now: String::new() })
}
fn value(e: &IUIAutomationElement) -> String {
    unsafe {
        if let Ok(v) = e.GetCurrentPatternAs::<IUIAutomationValuePattern>(UIA_ValuePatternId).and_then(|v| v.CurrentValue()) { return util::clip(&v.to_string(), 400); }
        e.GetCurrentPatternAs::<IUIAutomationTextPattern>(UIA_TextPatternId).and_then(|t| t.DocumentRange()).and_then(|r| r.GetText(400)).map(|t| t.to_string()).unwrap_or_default()
    }
}
fn settle(field: &mut Option<Typing>, rows: &mut Vec<Value>) {
    let Some(mut f) = field.take() else { return };
    if f.secret { rows.push(json!({"act": "secret", "app": f.app})); return; }
    let now = value(&f.el);
    // A chat box is empty again the moment it is sent, so the last thing seen in it counts.
    if !now.is_empty() { f.now = now; }
    if !f.now.is_empty() && f.now != f.was { rows.push(json!({"act": "type", "app": f.app, "on": f.on, "role": f.role, "value": f.now})); }
}
