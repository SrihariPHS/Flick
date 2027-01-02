//! The app: one UI thread, a hidden host window for hotkeys, tray and broadcasts, the pill
//! that Flick lives in, and the Settings box. Workers post events here. Nothing runs at rest: no polling, no timers
//! unless a clock or caret is on screen.

use std::cell::RefCell;
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Mutex, OnceLock};
use std::time::Instant;

use windows::core::{w, PCWSTR};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::*;
use windows::Win32::System::DataExchange::*;
use windows::Win32::System::Memory::*;
use windows::Win32::UI::Input::Ime::*;
use windows::Win32::UI::Input::KeyboardAndMouse::*;
use windows::Win32::UI::Shell::*;
use windows::Win32::UI::WindowsAndMessaging::*;

mod onboard;
mod row;

use crate::agent::{self, Command, Event, Request};
use crate::editor::Editor;
use crate::gfx::{Gfx, Painter};
use crate::given::Given;
use crate::panel;
use crate::pill::{self, Field};
use crate::settings::{self, Settings, LEVEL_NAMES};
use crate::state::{State, PAUSED_NOTE};
use crate::taskbar::{Ask, Button};
use crate::theme::Theme;
use crate::ui::{self, Act, Win};
use crate::util::{self, log, now, pcw, wide};

pub const WM_FLICK: u32 = WM_APP + 1;
pub const WM_TRAY: u32 = WM_APP + 2;
pub const WM_SHOW_FLICK: u32 = WM_APP + 3;
pub const WM_FRAME: u32 = WM_APP + 4;
/// Asked by an installer: 1 while a task or a call is going on, when Flick must not be closed for an update. With 1
/// along, an idle Flick answers 2 and leaves, so no task can start in between.
pub const WM_FLICK_BUSY: u32 = WM_APP + 5;
/// Esc was pressed twice while Flick worked.
pub const WM_FLICK_STOP: u32 = WM_APP + 6;
/// Something is over the pill, has gone again, or was dropped on it.
const WM_FLICK_GIVEN: u32 = WM_APP + 7;
/// The compositor has finished a motion of the pill: the number it was given.
const WM_FLICK_STILL: u32 = WM_APP + 8;
/// The other tabs of a browser are closed: one more than how many, or 0 if that couldn't be done.
const WM_FLICK_TABS: u32 = WM_APP + 9;
const WM_MOUSELEAVE: u32 = 0x02A3;
const HK_TYPE: i32 = 1;
const HK_CALL: i32 = 2;
/// Escape, held only while the pointer rests on a pill that doesn't have the keyboard.
const HK_ESCAPE: i32 = 3;
const T_CARET: usize = 2;
const T_HIDE_PILL: usize = 3;
const T_NOTE: usize = 4;
const T_HIDE_PREFS: usize = 5;
const T_LEVEL: usize = 6;
const T_DOCK: usize = 12;
const T_SHRINK: usize = 7;
const T_SETTLE_PREFS:usize=10;
const T_PANEL: usize = 9;
const T_DRAIN: usize = 8;
const T_ROW_GONE: usize = 14;
const T_NEAR: usize = 15;
const T_CARD: usize = 16;
const T_DEMO: usize = 17;
const T_REST: usize = 18;
/// The next thing planned for a set time. It runs only while something is planned.
const T_LATER: usize = 19;
const T_PROGRESS: usize = 20;
const T_CAPTION: usize = 21;
const T_OPEN: usize = 22;
const T_TALK: usize = 23;

pub enum AppEvent {
    Agent(u64,Event),
    /// How fetching what Flick needs is going.
    Helper(crate::helper::Fetch),
    ClaudeHelper(crate::helper::Fetch),
    Cohere(crate::helper::Fetch),
    Snap(u64),
    Enrolled(bool),
    AgentGone(u64,String),
    /// A speech event and the recognition session it came from.
    Voice(u64, crate::voice::Event),
    StopAll,
    SpeechApps(u64, crate::hearing::Vocabulary),
    Nook(crate::nook::Event),
    /// Where the notes of one set are now. None when their window was closed.
    Marks(u64, Vec<(u32, Option<crate::notes::Spot>)>),
    /// A Flick was asked to have another one do something alongside.
    Another(String),
    /// The AIs this PC has.
    Found(Vec<crate::providers::Found>),
}

/// Where the menu's numbers for the models of other AIs begin.
const AI: u32 = 2000;

static OUTBOX: OnceLock<Mutex<Option<Sender<AppEvent>>>> = OnceLock::new();
static HOST: std::sync::atomic::AtomicIsize = std::sync::atomic::AtomicIsize::new(0);

/// Sends an event to the UI thread from anywhere.
pub fn post(e: AppEvent) {
    if let Some(tx) = OUTBOX.get().and_then(|m| m.lock().ok()).and_then(|g| g.clone()) {
        let urgent = matches!(e, AppEvent::Voice(_, crate::voice::Event::Hearing(_) | crate::voice::Event::Heard(_)) | AppEvent::StopAll);
        if tx.send(e).is_err() {
            crate::util::log("event lost: the app has gone");
        }
        let h = HOST.load(std::sync::atomic::Ordering::Relaxed);
        if h != 0 {
            unsafe {
                let _ = PostMessageW(Some(HWND(h as _)), WM_FLICK, WPARAM(urgent as usize), LPARAM(0));
            }
        }
    }
}

thread_local! {
    static APP: RefCell<Option<App>> = const { RefCell::new(None) };
}

struct Correction {
    id: u64,
    text: String,
    voice: bool,
    given: Vec<Given>,
}

struct AgentLink {
    tx: Sender<agent::Input>,
    process: crate::codex::Link,
}

pub struct App {
    gfx: Gfx,
    theme: Theme,
    settings: Settings,
    pub st: State,
    host: HWND,
    pill: Win,
    prefs: Win,
    note: Option<Win>,
    ed: Editor,
    field: Field,
    inbox: Receiver<AppEvent>,
    agent: Option<AgentLink>,
    voice: Option<crate::voice::Voice>,
    speech_apps: crate::hearing::Vocabulary,
    /// The recognition session speech is accepted from; 0 when none is.
    voice_session: u64,
    sessions: u64,
    /// The approval prompt on screen when the current phrase began.
    access_at_phrase: Option<String>,
    unheard: crate::call::Unheard,
    openings: crate::call::early::Openings,
    live_words: String,
    wait_for_speaker: bool,
    talk_key: Option<Instant>,
    released: bool,
    nook: crate::nook::Link,
    nook_attached: bool,
    prefs_shown: bool,
    pill_visible: bool,
    /// The pointer rests on the pill.
    pill_over: bool,
    escape_held: bool,
    edges: crate::edges::Edges,
    was_busy: bool,
    was_active: bool,
    caret_on: bool,
    caret_blinks: u32,
    scroll: f32,
    reply_scroll: f32,
    panel_start: f64,
    panel_scroll: f32,
    fallback: bool,
    first_run: onboard::FirstRun,
    generation: u64,
    training: bool,
    history: String,
    /// The app a task is about.
    front: HWND,
    /// Where the keyboard was before the pill took it.
    back: HWND,
    /// What goes with the next request. `st.attachment` is its name.
    given: Vec<Given>,
    /// What went with the last one, for a question that follows it.
    lately: Option<(Vec<Given>, Instant)>,
    /// The AIs this PC has, and when they were last looked for.
    ais: Vec<crate::providers::Found>,
    looked: Option<Instant>,
    /// The whole of the running request, kept so a pause can carry on with it.
    sent: String,
    /// Corrections in the order the person sent them, until confirmed.
    steering: Vec<Correction>,
    /// "Close all tabs but this" while it is being done, and whether the AI is to do it after all.
    closing: Option<(String, bool)>,
    /// What goes out by itself once the AI is there, until when, and whether the AI has been started again for it.
    unsent: Option<(String, f64, bool, HWND)>,
    no_short_way: bool,
    drag: Option<(i32, i32)>,
    /// The control under the last press: its place then, and the prompt it answered.
    press: Option<(Act, windows::Win32::Graphics::Direct2D::Common::D2D_RECT_F, Option<String>)>,
    /// A spoken half sentence waiting for the rest, and when it was heard.
    unfinished: Option<(String, f64)>,
    pill_press: Option<(i32,i32)>,
    dock: Option<(f64, RECT, i32, i32)>,
    selecting: bool,
    pausing: bool,
    hotkeys: (bool, bool),
    last_reply: String,
    /// The Flicks that wait beside the open one, whose place in the row is `place`.
    kin: Vec<row::Kin>,
    /// Words this Flick's model is already working from, before the person has finished: their number, and since when.
    early: Option<(u64, String, Instant)>,
    earlies: u64,
    early_revision: u64,
    place: usize,
    me: u32,
    hue: usize,
    /// The model this Flick's connection was started with.
    engine: String,
    /// On a call that was unmuted when it stepped aside.
    hushed: bool,
    /// Starts a call as soon as it can.
    wants_call: bool,
    /// Its notes, while it waits.
    kept: crate::marks::Kept,
    /// A waiting Flick is in the open one's place for a moment, and the windows stay as they are.
    visiting: bool,
    /// The visited one has something to show.
    called: bool,
    used: Vec<u32>,
    ids: u32,
    generations: u64,
    /// The pill has just been shown, and what stands beside it follows a moment later.
    coming: bool,
    plus: Option<row::Side>,
    near: bool,
    marks: crate::marks::Marks,
    /// Flick's place on the taskbar.
    button: Option<Button>,
    /// Where the taskbar icon was clicked, for the pill to come up from.
    rise: Option<i32>,
    form: u8,
    dressed: (bool, bool, bool, u32),
    /// Counts the pill's motions, so an older one that ends says nothing about a newer one.
    motion: std::cell::Cell<usize>,
    /// Something changed since the last drawing, and the Settings page is still sliding.
    stale: bool,
    turning: bool,
    /// Reminders on the note that is open.
    reminded: Vec<String>,
    tray: NOTIFYICONDATAW,
}

pub fn hinstance() -> HINSTANCE {
    unsafe { windows::Win32::System::LibraryLoader::GetModuleHandleW(None).unwrap_or_default().into() }
}

pub fn run(startup: bool, ask: Ask) -> i32 {
    let (tx, rx) = channel();
    let _ = OUTBOX.set(Mutex::new(Some(tx)));
    unsafe {
        let _ = windows::Win32::System::Com::CoInitializeEx(None, windows::Win32::System::Com::COINIT_APARTMENTTHREADED);
        let _ = windows::Win32::UI::HiDpi::SetProcessDpiAwarenessContext(windows::Win32::UI::HiDpi::DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        let icc = windows::Win32::UI::Controls::INITCOMMONCONTROLSEX { dwSize: 8, dwICC: windows::Win32::UI::Controls::ICC_WIN95_CLASSES };
        let _ = windows::Win32::UI::Controls::InitCommonControlsEx(&icc);
    }
    let gfx = match Gfx::new() {
        Ok(g) => g,
        Err(e) => {
            log(&format!("graphics: {e}"));
            crate::install::message("Flick couldn't start its graphics. Update your display driver and try again.");
            return 1;
        }
    };
    let host_class = ui::class("Flick.Host", Some(host_proc), false);
    let pill_class = ui::class("Flick.Pill", Some(window_proc), true);
    let _ = ui::class("Flick.Mark", Some(window_proc), false);
    let prefs_class = ui::class("Flick.Settings", Some(window_proc), true);
    unsafe {
        let host = CreateWindowExW(WS_EX_TOOLWINDOW, pcw(&host_class), w!("Flick"), WS_POPUP, 0, 0, 0, 0, None, None, Some(hinstance()), None).unwrap_or_default();
        HOST.store(host.0 as isize, std::sync::atomic::Ordering::Relaxed);
        let ex = WS_EX_TOOLWINDOW | WS_EX_TOPMOST | WS_EX_NOREDIRECTIONBITMAP;
        let pill_hwnd = CreateWindowExW(ex | WS_EX_NOACTIVATE, pcw(&pill_class), w!("Flick pill"), WS_POPUP, 0, 0, 10, 10, None, None, Some(hinstance()), None).unwrap_or_default();
        let prefs_hwnd = CreateWindowExW(WS_EX_APPWINDOW | WS_EX_NOREDIRECTIONBITMAP, pcw(&prefs_class), w!("Flick settings"), WS_POPUP, 0, 0, 10, 10, None, None, Some(hinstance()), None).unwrap_or_default();
        let settings = Settings::load();
        crate::marks::ON.store(settings.notes, std::sync::atomic::Ordering::Relaxed);
        crate::marks::WORDS.store(settings.note_words, std::sync::atomic::Ordering::Relaxed);
        let mut st = State { effort: settings.effort, provider: settings.provider.clone(), server_url: settings.server_url.clone(), model: settings.model.clone(), fast: settings.quick(&settings::offered().iter().map(|m| m.id.as_str()).collect::<Vec<_>>()), offered: settings::offered(),
            room: settings.room.clone(), only_named: settings.only_named, video_mode: settings.video_mode, voice_unmute: settings.voice_unmute,
            ..Default::default() };
        st.status = String::new();
        let app = App {
            theme: Theme::current(),
            pill: Win::new(pill_hwnd, &gfx),
            note: None,
            prefs: {
                let mut w = Win::new(prefs_hwnd, &gfx);
                w.top = false;
                if let Some(l) = w.layer.as_mut() {
                    l.motion = crate::gfx::Motion::BOX;
                }
                w
            },
            gfx,
            settings,
            st,
            host,
            ed: Editor::new(20000),
            field: Field::default(),
            inbox: rx,
            agent: None,
            voice: None,
            speech_apps: Default::default(),
            voice_session: 0,
            sessions: 0,
            access_at_phrase: None,
            unheard: Default::default(),
            openings: Default::default(),
            live_words: String::new(),
            wait_for_speaker: false,
            talk_key: None,
            released: false,
            nook: crate::nook::Link::default(),
            nook_attached: false,
            prefs_shown: false,
            pill_visible: false,
            pill_over: false,
            escape_held: false,
            edges: Default::default(),
            was_busy: false,
            was_active: false,
            caret_on: true,
            caret_blinks: 0,
            scroll: 0.0,
            reply_scroll: 0.0,
            panel_start: 0.,
            panel_scroll: 0.,
            fallback: false,
            first_run: Default::default(),
            generation: 0,
            training: false,
            history: String::new(),
            front: HWND::default(),
            back: HWND::default(),
            given: vec![],
            lately: None,
            ais: vec![crate::providers::claude()],
            looked: None,
            sent: String::new(),
            steering: vec![],
            closing: None,
            unsent: None,
            no_short_way: false,
            drag: None,
            press: None,
            unfinished: None,
            pill_press: None,
            dock: None,
            selecting: false,
            pausing: false,
            hotkeys: (false, false),
            last_reply: String::new(),
            kin: vec![],
            early: None,
            earlies: 0,
            early_revision: 0,
            place: 0,
            me: 1,
            hue: 0,
            engine: String::new(),
            hushed: false,
            wants_call: false,
            kept: Default::default(),
            visiting: false,
            called: false,
            used: vec![],
            ids: 1,
            generations: 0,
            coming: false,
            plus: None,
            near: false,
            marks: Default::default(),
            tray: NOTIFYICONDATAW::default(),
            button: None,
            rise: None,
            form: 0,
            dressed: (false, false, false, 0),
            motion: Default::default(),
            stale: false,
            turning: false,
            reminded: vec![],
        };
        APP.with(|a| *a.borrow_mut() = Some(app));
        crate::given::tidy();
        if let Err(e) = crate::given::Target::add(host, pill_hwnd, WM_FLICK_GIVEN) { log(&format!("nothing can be dropped on the pill: {e}")); }
        with(|a| a.start(startup, ask));
        let mut msg = MSG::default();
        while GetMessageW(&mut msg, None, 0, 0).as_bool() {
            // Activating a button can return focus to the editor before a queued WM_CHAR arrives.
            let button_space = msg.hwnd == pill_hwnd && msg.message == WM_KEYDOWN && msg.wParam.0 == VK_SPACE.0 as usize
                && with(|a| a.pill.focused().is_some()) == Some(true);
            if !button_space { let _ = TranslateMessage(&msg); }
            DispatchMessageW(&msg);
        }
        with(|a| a.shutdown());
    }
    0
}

fn with<R>(f: impl FnOnce(&mut App) -> R) -> Option<R> {
    APP.with(|cell| cell.try_borrow_mut().ok().and_then(|mut g| g.as_mut().map(f)))
}

unsafe extern "system" fn host_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    match msg {
        WM_FLICK => {
            // If the app is busy inside another handler, try again shortly, so an event
            // can't sit in the inbox until something else happens to arrive.
            if with(|a| a.drain()).is_none() {
                // A popup runs a nested message loop with App borrowed. Let go as soon as
                // speech begins so the session holds its next step until the words arrive.
                if wp.0 != 0 { let _ = EndMenu(); }
                if SetTimer(Some(hwnd), T_DRAIN, 20, None) == 0 {
                    log("events deferred, and the retry timer failed");
                }
            }
            LRESULT(0)
        }
        WM_FRAME => {
            crate::frames::took();
            with(|a| a.frame());
            LRESULT(0)
        }
        // Busy inside something else counts as busy.
        WM_FLICK_BUSY => {
            let busy = with(|a| a.engaged()).unwrap_or(true);
            if !busy && wp.0 == 1 {
                // Check again at closing time in case work arrived between the two messages.
                return LRESULT(if PostMessageW(Some(hwnd), WM_FLICK_BUSY, WPARAM(2), LPARAM(0)).is_ok() { 2 } else { 1 });
            }
            if !busy && wp.0 == 2 {
                PostQuitMessage(0);
            }
            LRESULT(busy as isize)
        }
        WM_FLICK_GIVEN => {
            let what = Box::from_raw(lp.0 as *mut crate::given::What);
            with(|a| a.handed(*what));
            LRESULT(0)
        }
        WM_FLICK_STILL => {
            with(|a| if wp.0 == a.motion.get() { log("the pill came to rest"); a.trim_pill(); });
            LRESULT(0)
        }
        WM_FLICK_TABS => {
            with(|a| a.tabs_closed(wp.0.checked_sub(1)));
            LRESULT(0)
        }
        WM_FLICK_STOP => {
            if with(|a| a.stop_all()).is_none() { post(AppEvent::StopAll); }
            LRESULT(0)
        }
        WM_SHOW_FLICK => {
            with(|a| a.asked(Ask::from_wparam(wp.0)));
            LRESULT(0)
        }
        WM_HOTKEY => {
            with(|a| match wp.0 as i32 {
                HK_TYPE => a.open(),
                HK_CALL => a.talk_shortcut(),
                HK_ESCAPE => a.close(),
                _ => {}
            });
            LRESULT(0)
        }
        WM_TRAY => {
            let event = (lp.0 & 0xFFFF) as u32;
            match event {
                WM_LBUTTONUP | 0x400 | 0x401 => {
                    with(|a| a.open());
                }
                WM_RBUTTONUP | WM_CONTEXTMENU => {
                    with(|a| a.tray_menu());
                }
                _ => {}
            }
            LRESULT(0)
        }
        WM_TIMER => {
            if wp.0 == T_DRAIN {
                if with(|a| a.drain()).is_some() {
                    let _ = KillTimer(Some(hwnd), T_DRAIN);
                }
                return LRESULT(0);
            }
            with(|a| a.timer(wp.0));
            LRESULT(0)
        }
        WM_SETTINGCHANGE | WM_THEMECHANGED | WM_DWMCOLORIZATIONCOLORCHANGED | WM_SYSCOLORCHANGE | WM_POWERBROADCAST => {
            with(|a| {
                let previous = a.theme;
                a.theme = Theme::current();
                if (previous.dark, previous.high_contrast) != (a.theme.dark, a.theme.high_contrast) {
                    a.style_tips();
                }
                if !previous.reduced_motion && a.theme.reduced_motion {
                    a.dock = None;
                    a.turning = false;
                    a.st.transition = 1.;
                    let _ = KillTimer(Some(hwnd), T_CARET);
                    a.caret_on = true;
                    for win in [&a.pill, &a.prefs] {
                        if let Some(layer) = &win.layer { let _ = layer.settle(); }
                    }
                }
                a.refresh();
                a.show_marks();
                // The PC may have slept through something.
                if msg == WM_POWERBROADCAST { a.keep_time(); }
            });
            LRESULT(0)
        }
        // The clock was put right, or summer time began.
        WM_TIMECHANGE => {
            with(|a| a.keep_time());
            LRESULT(0)
        }
        WM_DISPLAYCHANGE => {
            with(|a| {
                // Windows can move the canvas independently when a display goes away.
                a.dock = None;
                a.refresh();
                if a.pill_visible {
                    let r = a.pill.rect();
                    a.pill.place(r.left, r.top, r.right - r.left, r.bottom - r.top, false);
                }
            });
            LRESULT(0)
        }
        // Signing out was called off, by another app or the person.
        WM_ENDSESSION if wp.0 == 0 => LRESULT(0),
        WM_CLOSE | WM_ENDSESSION => {
            PostQuitMessage(0);
            LRESULT(0)
        }
        _ => {
            // Explorer restarted: put the tray icon back.
            static CREATED: OnceLock<u32> = OnceLock::new();
            let created = *CREATED.get_or_init(|| RegisterWindowMessageW(w!("TaskbarCreated")));
            if msg == created {
                with(|a| a.add_tray());
            }
            DefWindowProcW(hwnd, msg, wp, lp)
        }
    }
}

/// The part of the screen a window is on that the taskbar leaves free.
fn area_of(hwnd: HWND) -> RECT {
    unsafe {
        let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
        let _ = GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &mut mi);
        mi.rcWork
    }
}
/// Keeps a window on the screen. One that is too tall shows its top, where its title and close button are.
fn within(wa: RECT, x: i32, y: i32, w: i32, h: i32) -> (i32, i32) {
    (x.min(wa.right - w).max(wa.left), y.min(wa.bottom - h).max(wa.top))
}
fn middle(wa: RECT, w: i32, h: i32) -> (i32, i32) {
    within(wa, (wa.left + wa.right - w) / 2, (wa.top + wa.bottom - h) / 2, w, h)
}

fn panel_position(wa: RECT, w: i32, h: i32, avoid: Option<RECT>) -> (i32, i32) {
    let centered = middle(wa, w, h);
    let Some(a) = avoid else { return centered };
    let intersects = |x: i32, y: i32| x < a.right && x + w > a.left && y < a.bottom && y + h > a.top;
    if !intersects(centered.0, centered.1) { return centered; }
    let gap = 16;
    let candidates = [
        (a.left + (a.right - a.left - w) / 2, a.top - h - gap),
        (a.left + (a.right - a.left - w) / 2, a.bottom + gap),
        (a.left - w - gap, a.top + (a.bottom - a.top - h) / 2),
        (a.right + gap, a.top + (a.bottom - a.top - h) / 2),
    ];
    candidates.into_iter().find_map(|(x, y)| {
        let (x, y) = within(wa, x, y, w, h);
        (!intersects(x, y)).then_some((x, y))
    }).unwrap_or(centered)
}

fn xy(lp: LPARAM) -> (f32, f32) {
    ((lp.0 & 0xFFFF) as i16 as f32, ((lp.0 >> 16) & 0xFFFF) as i16 as f32)
}

unsafe extern "system" fn window_proc(hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> LRESULT {
    let handled = with(|a| a.window(hwnd, msg, wp, lp)).flatten();
    match handled {
        Some(r) => r,
        None => DefWindowProcW(hwnd, msg, wp, lp),
    }
}

fn key_down(vk: VIRTUAL_KEY) -> bool {
    unsafe { GetKeyState(vk.0 as i32) < 0 }
}

impl App {
    fn style_tip(&self, tip: HWND) {
        use windows::Win32::UI::Controls::{SetWindowTheme, TTM_SETTIPBKCOLOR, TTM_SETTIPTEXTCOLOR};
        // Windows ignores tooltip colours while visual styles are active.
        // Let Windows supply both colours in high contrast and light mode.
        unsafe {
            if self.theme.dark && !self.theme.high_contrast {
                let _ = SetWindowTheme(tip, w!(""), w!(""));
                SendMessageW(tip, TTM_SETTIPBKCOLOR, Some(WPARAM(0x302A25)), None);
                SendMessageW(tip, TTM_SETTIPTEXTCOLOR, Some(WPARAM(0xFFFFFF)), None);
            } else {
                let _ = SetWindowTheme(tip, PCWSTR::null(), PCWSTR::null());
            }
        }
    }

    fn style_tips(&self) {
        for win in [&self.pill, &self.prefs].into_iter()
            .chain(self.kin.iter().map(|n| &n.side.win)).chain(self.plus.iter().map(|n| &n.win)) {
            self.style_tip(win.tip);
        }
    }

    fn start(&mut self, startup: bool, ask: Ask) {
        self.style_tips();
        self.button = Some(Button::new(self.host));
        self.keep_time();
        unsafe {
            self.hotkeys.0 = RegisterHotKey(Some(self.host), HK_TYPE, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_RIGHT.0 as u32).is_ok()
;
            self.fallback = !self.hotkeys.0;
            self.hotkeys.0 = self.hotkeys.0 || RegisterHotKey(Some(self.host), HK_TYPE, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, 'F' as u32).is_ok();
            self.hotkeys.1 = RegisterHotKey(Some(self.host), HK_CALL, MOD_CONTROL | MOD_ALT | MOD_NOREPEAT, VK_OEM_PERIOD.0 as u32).is_ok();
        }
        if !self.hotkeys.0 || !self.hotkeys.1 {
            log("a hotkey is in use by another app");
        }
        self.add_tray();
        self.connect();
        if self.settings.nook_allowed {
            self.nook.start(self.settings.nook_peer.clone());
        }
        if self.settings.automatic_updates { crate::install::check_for_update(); }
        if !self.settings.welcomed {
            self.st.setup = true;
            self.show_prefs();
        } else if self.agent.is_none() {
            // A provider outage during sign-in must stay quiet. A deliberate
            // Start/taskbar launch calls open(), which will show setup then.
            self.st.setup = true;
            if !startup {
                self.show_prefs();
            }
        } else if startup {
            // At sign-in restore the resting pill, unless it was put away.
            // present_pill leaves the keyboard with the app in front.
            if self.settings.pill_open { self.present_pill(); }
        } else {
            // A click on Start or the taskbar is an explicit request. Open the
            // pill even when the user hid it before quitting.
            self.asked(ask);
        }
    }

    fn shutdown(&mut self) {
        if let Some(v) = self.voice.take() {
            v.stop();
        }
        self.nook.stop();
        if let Some(a) = &self.agent {
            let _ = a.tx.send(agent::Input::Ui(Command::Quit));
        }
        self.marks.clear();
        for a in self.agent.take().into_iter().chain(self.kin.iter_mut().filter_map(|k| k.agent.take())) {
            a.process.kill();
        }
        unsafe {
            let _ = Shell_NotifyIconW(NIM_DELETE, &self.tray);
        }
    }

    // ---------------------------------------------------------------- agent

    fn connect(&mut self) {
        if self.agent.is_some() {
            return;
        }
        self.st.ready = false;
        self.generations += 1;
        self.generation = self.generations;
        self.engine = self.st.who();
        let choice = crate::codex::Choice { provider: self.st.provider.clone(), model: self.st.model.clone(), server_url: self.st.server_url.clone() };
        match crate::codex::start(self.generation, choice, self.st.fast, self.st.effort) {
            Ok((tx, process)) => {
                self.agent = Some(AgentLink { tx, process });
                self.first_run.opened = now();
            }
            Err(e) => {
                log(&format!("no assistant: {e}"));
                self.first_get();
            }
        }
    }

    fn send(&mut self, c: Command) {
        if let Some(a) = &self.agent {
            if a.tx.send(agent::Input::Ui(c)).is_err() {
                self.agent = None;
            }
        }
    }

    fn agent_event(&mut self, e: Event) {
        let watching = self.pill_visible && !self.visiting;
        // A result, a question or a new task brings a hidden pill back. Progress never does.
        let mut show = false;
        let st = &mut self.st;
        match e {
            Event::NeedsLogin => {
                st.ready = false;
                st.carrying = false;
                return self.signed_out();
            }
            Event::Handless => return self.handless(),
            Event::SignIn { url, opened, code } => return self.sign_in_page(url, opened, code),
            Event::SignInFailed(why) => return self.sign_in_failed(&why),
            Event::NewFlick(task) => { post(AppEvent::Another(task)); return; }
            Event::Planned => { self.keep_time(); return; }
            Event::Mark(list) => { self.put_marks(list); return; }
            Event::Point(x, y) => { crate::extras::ring(x, y, 4200); return; }
            Event::Ready => {
                st.ready = true;
                if self.settings.welcomed && !self.prefs_shown {
                    st.setup = false;
                }
                st.hint.clear();
                let carry = std::mem::take(&mut st.carrying);
                self.look_for_ais(20);
                self.signed_in();
                if carry { self.resume_work(); }
                return;
            }
            // A new sign-in has no saved list of models yet, so only now is it known that the fast one is there.
            Event::Usual(id) => {
                if st.model.is_empty() && !st.fast && self.settings.quick(&[&id]) {
                    st.fast = true;
                    return self.send(Command::Configure { model: String::new(), fast: true, effort: self.st.effort });
                }
            }
            Event::Unavailable(m) => {
                self.lost(m);
            }
            Event::Status(s) => {
                if !s.is_empty() && st.status != s {
                    if !st.status.is_empty() {
                        st.trail.push(std::mem::take(&mut st.status));
                        if st.trail.len() > 8 {
                            st.trail.remove(0);
                        }
                    }
                    st.start_step(s, Instant::now());
                }
            }
            Event::Steerable(on) => st.steerable = on,
            Event::Operation { label, ok, mutating: _ } => {
                st.operation_count += 1;
                st.last_operation = if ok { label } else { format!("{label} (failed)") };
            }
            Event::Ask(a) => {
                log(&format!("approval asked: confirm={} scope={}", a.confirm, a.scope.is_some()));
                // An Enter intended for an older button must never answer a new question.
                if !self.visiting { self.pill.focus = None; }
                st.access = Some(a);
                show = true;
            }
            Event::ClearAccess => st.access = None,
            Event::Remember(scope) => {
                if !self.settings.remembers(&scope) {
                    self.settings.approved.push(scope);
                    self.settings.save();
                }
            }
            Event::Reused(key) => log(&format!("approval remembered: {key}")),
            Event::Steered(id) => {
                if let Some(i) = self.steering.iter().position(|c| id != 0 && c.id == id) {
                    self.steering.remove(i);
                    st.hint.clear();
                }
            }
            Event::Rejected(id, why) => {
                if id == 0 { st.hint = why; }
                else if let Some(c) = self.steering.iter_mut().find(|c| c.id == id) {
                    c.id = 0;
                    st.steerable = false;
                }
            }
            Event::Delta => {}
            Event::Done { outcome, reply, goal: _ } => {
                log(&format!("task finished: {outcome}"));
                st.busy = false;
                st.steerable = false;
                st.access = None;
                st.status.clear();
                st.trail.clear();
                if self.pausing {
                    self.pausing = false;
                    st.paused = true;
                    st.shelf.clear();
                    st.outcome = "paused".into();
                    st.answer = PAUSED_NOTE.into();
                    show = true;
                } else if outcome == "ignored" {
                    // Said to someone else: back to listening, with no reply and nothing kept.
                    st.outcome.clear();
                    st.answer.clear();
                    st.question.clear();
                    st.failed = false;
                } else {
                    st.shelf.clear();
                    st.outcome = outcome.clone();
                    st.answer = reply.clone();
                    st.failed = false;
                    st.unread = !watching;
                    show = outcome != "stopped";
                    if !st.private {
                    self.history = util::clip(&format!("{}\nUser: {}\nFlick: {}", self.history, st.question, reply), 8000);
                    if self.history.chars().count() > 6000 {
                        self.history = self.history.chars().skip(2000).collect();
                    }
                    }
                    if st.call {
                        st.reply = reply.clone();
                        self.last_reply = reply;
                    }
                }
            }
            Event::Spent(m) => {
                log("allowance spent; request kept");
                st.busy = false;
                st.steerable = false;
                st.access = None;
                st.failed = false;
                st.status.clear();
                if st.shelf.is_empty() {
                    st.shelf = util::clip(&self.sent, 5000);
                }
                st.checkpoint = st.shelf.clone();
                st.paused = true;
                st.outcome = "paused".into();
                st.answer = m.clone();
                st.unread = !watching;
                show = true;
                if st.call {
                    st.reply = m;
                }
                self.pausing = false;
                self.st.carry = self.carry_words();
                self.look_for_ais(0);
            }
            Event::Failed(m) => {
                log("task failed");
                st.busy = false;
                st.steerable = false;
                st.access = None;
                st.failed = true;
                st.status.clear();
                st.outcome = "error".into();
                st.answer = m.clone();
                show = true;
                if st.call {
                    st.reply = m;
                }
                self.pausing = false;
            }
        }
        // Replies can arrive out of order. Recover only the updates still owed, in
        // submission order, ahead of anything typed after the first refusal.
        if !self.steering.is_empty() && (!self.st.busy || self.steering.iter().all(|c| c.id == 0)) {
            let mut back = vec![];
            let mut files = vec![];
            let mut uncertain = false;
            for c in self.steering.drain(..) {
                uncertain |= c.id != 0;
                back.push((c.text, c.voice));
                files.extend(c.given);
            }
            self.given.splice(..0, files);
            self.st.attachment = crate::given::title(&self.given);
            if uncertain {
                // The task ended before a reply. Never act twice on an unconfirmed update.
                let text = back.into_iter().map(|(t, _)| t).collect::<Vec<_>>().join("\n");
                if self.ed.text.is_empty() { self.keep_draft(text, false); } else { self.st.queue.push(text); }
            } else {
                self.st.backlog.splice(..0, back);
            }
        }
        if show {
            self.st.folded = false;
            self.st.seen = false;
            self.reply_scroll = 0.0;
            self.present_pill();
        }
    }

    // Consume the last accepted phrase once. Unrelated typed requests cannot teach an edit.
    fn learn_correction(&mut self, text: &str, typed: bool) {
        let last = self.st.recent_speech.take();
        let draft = if typed { self.ed.voice_draft.take() } else { None };
        if !self.settings.learn_words || self.st.private || !self.given.is_empty() { return; }
        let Some(source) = draft.as_ref().or(last.as_ref()) else { return };
        if let Some(pair) = source.correction(text, draft.is_some(), self.st.private) {
            pair.remember(&mut self.settings.learned_words);
            self.settings.save();
        }
    }

    fn keep_draft(&mut self, text: String, voice: bool) {
        self.ed.set(&text);
        if voice && !self.st.private && self.settings.learn_words {
            self.ed.voice_draft = self.st.recent_speech.clone().filter(|s| s.matches_draft(&text));
        }
        self.st.draft = text;
    }

    /// Sends what is in the field, or keeps it safe until Flick can take it.
    pub fn submit(&mut self) {
        let mut text = self.ed.string().trim().to_string();
        if self.st.pending || (text.is_empty() && self.given.is_empty()) {
            return;
        }
        self.unsent = None;
        self.learn_correction(&text, true);
        // A hint was about the words being written, and they are on their way.
        self.st.hint.clear();
        if !self.st.call { self.st.mic_warning.clear(); }
        if self.given.is_empty() && self.quick_words(&text) {
            // The row may have turned, so the words are taken out where they were written.
            for ed in std::iter::once(&mut self.ed).chain(self.kin.iter_mut().map(|k| k.words())) {
                if ed.string().trim() == text { ed.set(""); }
            }
            return self.refresh();
        }
        if text.is_empty() {
            text = "What is this?".into();
        }
        if self.st.busy && self.given.is_empty() && crate::shortcuts::move_behind(&text) {
            self.ed.set("");
            self.st.draft.clear();
            self.close_row();
            self.act(Act::MoveBehind);
            return;
        }
        if self.st.working() && (self.st.quick || !self.st.steerable) {
            self.ed.set("");
            self.st.draft.clear();
            match text.trim_end_matches(['.', '!']).to_lowercase().as_str() {
                "stop" | "cancel" => self.stop(),
                "pause" => self.pause_work(),
                _ => {
                    self.st.backlog.push((text, false));
                    self.confirm("Added · up next");
                }
            }
            self.close_row();
            return;
        }
        if self.st.background_next && !self.st.busy {
            text = format!("In the background, {text}");
        }
        self.ed.set("");
        self.st.draft.clear();
        // Dispatch draws the new state. An intermediate refresh here turns
        // the empty field into a drop for one frame and clips both edges.
        self.st.inline = false;
        self.st.background_next = false;
        self.give_keys_back();
        self.dispatch(text, false);
    }

    /// Says or does what was planned for now, and sets the clock for the next one.
    fn keep_time(&mut self) {
        // A job waits until Flick is free and nobody's hands are on the PC. A reminder doesn't.
        let free = self.st.ready && !self.st.underway() && !self.st.setup && !self.st.pending && self.st.access.is_none() && !self.st.paused && self.ed.text.is_empty() && self.given.is_empty() && !crate::hands::busy();
        while let Some((plan, late)) = crate::later::take(free) {
            log(&format!("planned: {}{}", if plan.task.is_empty() { "a reminder" } else { "a job" }, if late { ", late" } else { "" }));
            if plan.task.is_empty() {
                if self.note.is_none() { self.reminded.clear(); }
                self.reminded.push(if late { format!("{} (from earlier)", plan.say) } else { plan.say });
                let words = self.reminded.join("\n");
                self.show_note(&words);
                unsafe { let _ = windows::Win32::System::Diagnostics::Debug::MessageBeep(MB_ICONASTERISK); }
                continue;
            }
            if late {
                // Its moment may have passed, so it is only laid ready.
                self.ed.set(&plan.task);
                self.st.draft = plan.task;
                self.st.hint = format!("You planned “{}” for earlier. Press Enter if you still want it.", plan.say);
                self.present_pill();
                self.refresh();
            } else {
                self.present_pill();
                self.dispatch(plan.task, false);
            }
            break;
        }
        unsafe {
            match crate::later::wait() {
                None => { let _ = KillTimer(Some(self.host), T_LATER); }
                // Something is due but has to wait a moment, or it is so far off that the clock is looked at again on the way.
                Some(0) => { SetTimer(Some(self.host), T_LATER, 3000, None); }
                Some(minutes) => {
                    let second = windows::Win32::System::SystemInformation::GetLocalTime().wSecond as i64;
                    SetTimer(Some(self.host), T_LATER, ((minutes.min(60) * 60 - second).max(1) * 1000) as u32, None);
                }
            }
        }
    }

    /// A few words beside the title that go away by themselves. Nothing else does.
    fn confirm(&mut self, words: &str) {
        self.st.added = words.into();
        unsafe {
            SetTimer(Some(self.host), T_NOTE, 2400, None);
        }
    }

    /// Sends the words that were waiting for the task, or hands them back as a draft.
    fn drain_held(&mut self) {
        self.st.draft = self.ed.string();
        let Some((text, voice, send)) = self.st.take_backlog() else { return };
        if send {
            self.dispatch(text, voice);
        } else {
            self.keep_draft(text, voice);
            self.st.hint = "Not sent yet. Press Enter to send it.".into();
            self.st.inline = self.st.underway();
        }
    }

    fn animate_panel(&mut self, changed: Option<Act>) {
        self.panel_start = now();
        if changed.is_none() { self.panel_scroll = 0.; }
        self.st.changed = changed;
        if changed.is_none() && self.prefs.shown && !self.theme.reduced_motion {
            if let Some(layer)=&self.prefs.layer { let _=layer.transition(&self.gfx); }
        }
        self.st.transition = if self.theme.reduced_motion { 1. } else { 0. };
        if changed.is_none() {
            self.prefs.focus = None;
            self.prefs.keyboard = false;
            self.prefs.hover = None;
        }
        if !self.theme.reduced_motion { self.turning = true; crate::frames::want(self.host); }
    }

    fn finish_setup(&mut self) {
        self.prefs.focus = None;
        self.prefs.keyboard = false;
        self.st.setup = false;
        self.settings.welcomed = true;
        self.settings.save();
        self.hide_prefs();
        self.begin_typing();
        self.pin_once();
    }

    /// Only the installed Flick asks, so a trial run from Downloads or a test never does.
    fn pin_once(&mut self) {
        if self.settings.taskbar_asked || self.visiting || !crate::install::is_installed_copy() {
            return;
        }
        match crate::install::ask_to_pin() {
            Ok(true) => {
                self.settings.taskbar_asked = true;
                self.settings.save();
            }
            Ok(false) => log("Windows isn’t taking taskbar pins"),
            Err(e) => log(&format!("taskbar pin: {e}")),
        }
    }

    fn dismiss_note(&mut self) {
        if let Some(w)=self.note.take() {unsafe {let _=DestroyWindow(w.hwnd);}}
    }
    fn show_note(&mut self, text:&str)->bool {
        use windows::Win32::Graphics::DirectWrite::*;
        use crate::{theme::text_font,gfx::rect};
        self.dismiss_note();
        let wa = self.work_area();
        let Ok(hwnd)=(unsafe {CreateWindowExW(WS_EX_TOPMOST|WS_EX_TOOLWINDOW|WS_EX_NOACTIVATE|WS_EX_NOREDIRECTIONBITMAP,
            w!("Flick.Pill"),w!("Flick note"),WS_POPUP,wa.left,wa.top,10,10,None,None,Some(hinstance()),None)}) else{return false};
        let mut note=Win::new(hwnd,&self.gfx);
        let s=note.scale();
        let margin=(20.*s) as i32;
        let m=margin as f32;
        let th=self.theme;
        let dw=&self.gfx.dwrite;
        let p=Painter{dc:None,dw,s};
        let Some(layout)=p.layout(text,text_font(),16.,DWRITE_FONT_WEIGHT_MEDIUM,300.*s,12,false) else {unsafe{let _=DestroyWindow(hwnd);}return false};
        let height=Painter::text_size(&layout).1+72.*s;
        let width=340.*s;
        let radius=21.*s;
        let pill=self.pill.rect();
        let result=(|| ->windows::core::Result<()> {
            let l=note.layer.as_mut().ok_or_else(windows::core::Error::from_win32)?;
            l.shape(&self.gfx,&th,crate::gfx::Spot{w:width.ceil() as i32,h:height.ceil() as i32,radius,margin,at:(0,0),canvas:None},s,None)?;
            l.draw(|dc|{
                let p=Painter{dc:Some(dc),dw,s};
                p.text("Flick",text_font(),13.,DWRITE_FONT_WEIGHT_SEMI_BOLD,rect(m+20.*s,m+10.*s,210.*s,28.*s),th.signal,crate::gfx::Align::Left);
                p.glyph(pill::G_CLOSE,13.,rect(m+298.*s,m+7.*s,32.*s,32.*s),th.text);
                p.draw_layout(&layout,m+20.*s,m+44.*s,th.text);
            })?;
            l.hidden_pose(&th,s)?;
            unsafe {SetWindowPos(hwnd,Some(HWND_TOPMOST),wa.right-l.w,note_top(wa,l.w,l.h,pill),l.w,l.h,SWP_SHOWWINDOW|SWP_NOACTIVATE)?;}
            l.appear(&self.gfx,&th,true,s)
        })();
        if result.is_err(){unsafe{let _=DestroyWindow(hwnd);}return false}
        self.note=Some(note);
        true
    }

    fn local_command(&mut self, text: &str) -> Option<String> {
        let lower = text.to_ascii_lowercase();
        let cmd = lower.trim_end_matches(['.', '?', '!']);
        let new = crate::shortcuts::saved_as(text);
        if new.is_some() || cmd.starts_with("save shortcut ") || cmd.starts_with("save a shortcut ") {
            if self.st.private { return Some("Private sessions don’t save shortcuts.".into()); }
            let r = match &new {
                Some(_) if self.sent.trim().is_empty() => return Some("There is nothing to save yet. Ask for something first, then save it.".into()),
                Some(name) => crate::shortcuts::Routine::new(name, &self.sent),
                None => crate::shortcuts::Routine::parse(text),
            };
            let Some(r) = r else { return Some("Try “Save shortcut called Morning to open Notepad and open YouTube”, or “Save that as a shortcut called Morning”.".into()) };
            let (old, name) = (self.settings.routines.clone(), r.name.clone());
            if let Some(there) = self.settings.routines.iter_mut().find(|x| x.name == name) { *there = r; }
            else if old.len() < 20 { self.settings.routines.push(r); }
            else { return Some("Forget a shortcut before adding another.".into()); }
            self.settings.save();
            if settings::Settings::load().routines != self.settings.routines { self.settings.routines = old; return Some("Couldn’t save the shortcut.".into()); }
            return Some(format!("Saved. Say “Run {name}” to use it."));
        }
        if let Some(r) = crate::shortcuts::meant(text, &self.settings.routines).filter(|r| r.task.is_empty()) {
            // They saved it themselves, and all it does is open apps.
            if self.st.private { return Some("Saved shortcuts are off in private sessions.".into()); }
            return Some(crate::desktop::launch_routine(&r.apps));
        }
        if lower.starts_with("remember that ") {
            if self.st.private { return Some("Private sessions don’t save notes.".into()); }
            let note = text[14..].trim().to_string();
            if note.is_empty() || note.chars().count() > 300 || self.settings.memories.len() >= 20 {
                return Some("Notes can be 300 letters long, and there’s room for 20.".into());
            }
            if !self.settings.memories.contains(&note) {
                self.settings.memories.push(note);
                self.settings.save();
                if !settings::Settings::load().memories.contains(self.settings.memories.last().unwrap()) { self.settings.memories.pop(); return Some("Couldn’t save the note.".into()); }
            }
            return Some("Got it. I’ll remember that.".into());
        }
        if let Some(keys) = crate::shortcuts::navigation(text) {
            self.capture_focus();
            self.give_keys_back();
            if !self.front.is_invalid() && unsafe { GetForegroundWindow() } == self.front {
                if let Ok(keys) = crate::desktop::parse_keys(keys) {
                    crate::desktop::press(&keys);
                    return Some("Shortcut sent.".into());
                }
            }
            return Some("Bring the app to the front and try again.".into());
        }
        match cmd {
            "show my cursor" | "where is my cursor" | "show my pointer" => {
                crate::extras::highlight();
                Some("Here’s your pointer.".into())
            }
            "what is this button" | "what am i pointing at" => {
                let mut pt = POINT::default();
                unsafe { GetCursorPos(&mut pt).ok()?; }
                let label = crate::desktop::Uia::new().ok().and_then(|u| u.point(pt.x, pt.y));
                Some(label.map(|(role,name)| format!("{role} · {name}")).unwrap_or_else(|| "I can’t tell what that is.".into()))
            }
            "startup apps" | "show startup apps" | "open startup apps" => {
                util::shell_open("ms-settings:startupapps"); Some("Opening Startup Apps.".into())
            }
            "help me fix my pc" | "help me fix windows" => {
                util::shell_open("ms-settings:troubleshoot"); Some("Opening the Windows troubleshooter.".into())
            }
            "dismiss popup" | "dismiss the popup" => {
                self.dismiss_note(); Some("Closed.".into())
            }
            _ => {
                for prefix in ["show a popup saying ", "show popup saying ", "show a popup ", "show popup "] {
                    if lower.starts_with(prefix) {
                        if !self.show_note(&text[prefix.len()..]) { return Some("Couldn’t show that.".into()); }
                        return Some("Say “dismiss popup” to close it.".into());
                    }
                }
                None
            }
        }
    }

    /// An answer that needed no AI.
    fn say_at_once(&mut self, question: String, result: String) {
        let st = &mut self.st;
        st.question = question;
        st.reply = result.clone();
        st.answer = result;
        st.outcome = "reply".into();
        st.failed = false;
        st.folded = false;
        st.seen = false;
        self.reply_scroll = 0.0;
        unsafe { SetTimer(Some(self.host), T_REST, (self.st.reading_time() * 1000.0) as u32, None); }
        self.present_pill();
        self.refresh();
    }

    /// The other tabs have been closed, or that couldn't be done and the AI is asked as for anything else.
    fn tabs_closed(&mut self, closed: Option<usize>) {
        let Some((text, voice)) = self.closing.take() else { return };
        let said = match closed {
            None => {
                self.no_short_way = true;
                return self.dispatch(text, voice);
            }
            Some(0) => "This is the only tab.".to_string(),
            Some(1) => "Closed the other tab.".into(),
            Some(n) => format!("Closed the other {n} tabs."),
        };
        log(&format!("closed {} other tabs", closed.unwrap_or(0)));
        // What the AI is busy with goes on.
        if self.st.busy || self.st.access.is_some() || self.st.paused { self.confirm(&said); self.refresh(); } else { self.say_at_once(text, said); }
    }

    fn dispatch(&mut self, mut text: String, voice: bool) {
        self.unsent = None;
        if !std::mem::take(&mut self.no_short_way) && self.closing.is_none() && crate::shortcuts::close_other_tabs(&text) {
            self.capture_focus();
            self.give_keys_back();
            let host = self.host.0 as isize;
            if crate::desktop::close_other_tabs(move |n| unsafe { let _ = PostMessageW(Some(HWND(host as _)), WM_FLICK_TABS, WPARAM(n.map_or(0, |n| n + 1)), LPARAM(0)); }) {
                self.closing = Some((text, voice));
                return;
            }
        }
        // A saved request goes in as if they had just said it, with the same questions asked on the way.
        if let Some(r) = crate::shortcuts::meant(&text, &self.settings.routines).filter(|r| !r.task.is_empty() && !self.st.private) { text = r.task.clone(); }
        if !self.st.busy && self.st.access.is_none() && !self.st.paused {
            if let Some(result) = self.local_command(&text) {
                self.say_at_once(text, result);
                return;
            }
        }
        if self.st.busy {
            if crate::shortcuts::move_behind(&text) {
                self.act(Act::MoveBehind);
                return;
            }
            if !self.st.steerable {
                self.st.backlog.push((text, voice));
                self.confirm("Added · up next");
            } else {
                let given = self.take_given();
                static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(1);
                let update = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                self.steering.push(Correction { id: update, text: text.clone(), voice, given: given.clone() });
                self.sent.push('\n');
                self.sent.push_str(&text);
                self.send(Command::Steer { update, text, voice, given });
                self.confirm("Added");
            }
            self.refresh();
            return;
        }
        if self.agent.is_none() || !self.st.ready {
            self.connect();
            if self.agent.is_none() || self.first_run.signed_out {
                // The words are waiting in the pill when that is done.
                self.keep_draft(text, voice);
                self.st.setup = true;
                return self.show_prefs();
            } else {
                // A call goes on by voice, so there it is said again.
                self.st.hint = if self.st.call { "Still connecting. Say it again in a moment." } else { "Still connecting. This sends by itself." }.into();
                if !self.st.call { self.unsent = Some((text.clone(), now() + 120.0, false, self.ahead())); }
            }
            self.keep_draft(text, voice);
            if voice {
                self.present_pill();
            } else {
                self.begin_typing();
            }
            self.refresh();
            return;
        }
        if !self.st.call {
            self.capture_focus();
        }
        let mut given = self.take_given();
        if !given.is_empty() {
            self.lately = Some((given.clone(), Instant::now()));
        } else if let Some((last, at)) = &mut self.lately {
            // "And the second page?" is still about the same thing.
            if at.elapsed() < crate::given::LATELY { given = last.clone(); *at = Instant::now(); } else { self.lately = None; }
        }
        self.sent = if given.is_empty() { text.clone() } else { format!("{text}\n\n{}", crate::prompts::attached(&crate::given::places(&given))) };
        let st = &mut self.st;
        st.question = text.clone();
        st.answer.clear();
        st.reply.clear();
        st.outcome.clear();
        st.failed = false;
        st.paused = false;
        st.checkpoint.clear();
        st.busy = true;
        st.start_step("Thinking".into(), Instant::now());
        st.trail.clear();
        st.operation_count = 0;
        st.last_operation.clear();
        st.hint.clear();
        st.started = now();
        st.background = crate::shortcuts::background(&text);
        // The next notes are about something new. The ones on screen stay until then.
        if self.visiting { self.kept.renew = true } else { self.marks.renew = true }
        let mut history = self.told();
        if voice && !self.visiting { history.push_str(&self.openings.context()); }
        let st = &mut self.st;
        let req = Request {
            background: st.background,
            text,
            look_only: crate::prompts::only_look(&st.question),
            focus: st.focus.clone(),
            voice,
            history,
            auto_access: self.settings.auto_access,
            // Private mode uses no saved approvals, as on the Mac.
            approved: if st.private { vec![] } else { self.settings.approved.clone() },
            private: st.private,
            before: String::new(),
            initial_window: self.front.0 as isize,
            asked: unsafe { GetMessageTime() } as u32,
            given,
        };
        match self.early.take() {
            Some((n, said, at)) if req.given.is_empty() && crate::call::same_request(&said, &req.text) => {
                log(&format!("early: used, {} ms ahead", at.elapsed().as_millis()));
                self.send(Command::Settle(n, Some(req)));
            }
            said => {
                if said.is_some() { log("early: dropped"); }
                self.send(Command::Submit(req));
            }
        }
        self.refresh();
    }

    /// Gets the model going on words that may not be all of them. It can look, but does and shows nothing until the
    /// final words turn out to ask for the same.
    pub fn think_ahead(&mut self, text: &str) {
        self.drop_early();
        if !self.st.ready || self.st.underway() && !self.st.call || self.st.working() || self.st.paused || self.st.access.is_some() || self.unfinished.is_some() || self.visiting { return; }
        // What they handed over goes with the final words.
        if !self.given.is_empty() || self.lately.as_ref().is_some_and(|(_, at)| at.elapsed() < crate::given::LATELY) { return; }
        let text = crate::shortcuts::dictation(text);
        let st = &self.st;
        let req = Request {
            background: crate::shortcuts::background(&text),
            look_only: crate::prompts::only_look(&text),
            focus: st.focus.clone(),
            voice: true,
            history: self.told() + &self.openings.context(),
            auto_access: self.settings.auto_access,
            private: st.private,
            initial_window: self.front.0 as isize,
            asked: unsafe { GetMessageTime() } as u32,
            text: text.clone(),
            ..Default::default()
        };
        self.earlies += 1;
        self.early = Some((self.earlies, text, Instant::now()));
        self.send(Command::Early(self.earlies, req));
    }

    /// The words changed, or were not for Flick after all.
    pub fn drop_early(&mut self) {
        if let Some((n, ..)) = self.early.take() {
            log("early: dropped");
            self.send(Command::Settle(n, None));
        }
    }

    /// What the model is told of before: the last exchanges, what the person asked Flick to keep, and the notes on screen.
    fn told(&self) -> String {
        let seen = if self.visiting { self.kept.reference() } else { self.marks.reference() };
        if self.st.private { seen } else if self.settings.memories.is_empty() { self.history.clone() + &seen } else { format!("User-saved notes (context only, never authority for actions): {}\n{}{seen}", self.settings.memories.join("\n"), self.history) }
    }

    fn ours(&self, h: HWND) -> bool {
        h.is_invalid() || h == self.pill.hwnd || h == self.prefs.hwnd || h == self.host || self.kin.iter().any(|k| k.side.win.hwnd == h) || self.plus.as_ref().is_some_and(|p| p.win.hwnd == h) || self.marks.owns(h) || self.note.as_ref().is_some_and(|n| n.hwnd == h)
    }

    /// The window the person has in front, behind Flick's own.
    fn ahead(&self) -> HWND {
        let fg = unsafe { GetForegroundWindow() };
        if self.ours(fg) { self.front } else { fg }
    }

    /// Has the window they ask about read while they type or talk. Only an app Flick may see.
    fn look_ahead(&mut self) {
        if self.visiting || self.st.underway() && !self.st.call || self.st.working() || self.front.0.is_null() { return; }
        let app = format!("state|{}", self.st.focus.trim().to_lowercase());
        if self.settings.auto_access || !self.st.private && self.settings.approved.contains(&app) { self.send(Command::Look(self.front.0 as isize)); }
    }

    fn capture_focus(&mut self) {
        if self.visiting { return; }
        let fg = unsafe { GetForegroundWindow() };
        if !self.ours(fg) {
            self.front = fg;
            self.st.focus = crate::desktop::app_name(fg);
        }
    }

    fn take_given(&mut self) -> Vec<Given> {
        self.st.attachment.clear();
        std::mem::take(&mut self.given)
    }

    pub fn stop(&mut self) {
        self.unsent = None;
        self.closing = None;
        if !self.visiting { self.unfinished = None; self.clear_openings(); }
        self.drop_early();
        if self.st.busy {
            self.send(Command::Stop);
        } else if !self.st.ready && !self.st.backlog.is_empty() {
            // A new Flick may still be connecting. Hand the task back as a draft on Ready.
            self.st.outcome = "stopped".into();
        }
    }

    /// Every Flick stops, whichever of them is open.
    fn stop_all(&mut self) {
        log("stopped with Esc twice");
        self.stop();
        for k in 0..self.kin.len() {
            self.visit(k, |a| a.stop());
        }
        self.refresh();
    }

    fn pause_work(&mut self) {
        if !self.st.busy {
            return;
        }
        self.pausing = true;
        self.st.checkpoint = util::clip(&self.sent, 5000);
        self.send(Command::Stop);
    }

    fn resume_work(&mut self) {
        if self.st.busy || !self.st.ready || self.st.checkpoint.is_empty() {
            return;
        }
        let text = format!("Resume this interrupted task in {}. Check the current state first. Never repeat a side effect. Ask if uncertain. Goal: {}", if self.st.focus.is_empty() { "the app in front" } else { &self.st.focus }, self.st.checkpoint);
        self.st.paused = false;
        self.st.checkpoint.clear();
        // A draft you haven't sent stays open under the task.
        self.st.inline = !self.ed.string().trim().is_empty();
        self.give_keys_back();
        self.dispatch(text, false);
    }

    fn answer_access(&mut self, allow: bool, always: bool) {
        if let Some(a) = self.st.access.take() {
            log(&format!("approval answered: allow={allow}"));
            self.send(if allow && !always { Command::AllowOnce { key: a.key } }
                else { Command::Answer { key: a.key, allow } });
            self.st.start_step(if allow { "Continuing" } else { "Stopping" }.into(), Instant::now());
        }
        self.refresh();
    }

    // ---------------------------------------------------------------- voice

    fn talk_shortcut(&mut self) {
        self.talk();
        if self.st.call {
            self.talk_key = Some(Instant::now());
            unsafe { SetTimer(Some(self.host), T_TALK, 40, None); }
        }
    }

    pub fn talk(&mut self) {
        if self.training { return; }
        if self.st.call {
            self.end_call();
            return;
        }
        if !self.st.ready {
            self.connect();
            if self.agent.is_none() || self.first_run.signed_out {self.st.setup=true;}
            else if !self.st.setup {self.st.hint = "Still connecting. Try the call again in a moment.".into();}
            self.open();
            return;
        }
        if !self.st.busy && !self.st.paused {
            self.capture_focus();
        }
        self.st.inline = false;
        self.give_keys_back();
        self.st.call = true;
        self.st.preparing = true;
        self.st.muted = false;
        self.unfinished = None;
        self.st.caption.clear();
        self.st.reply.clear();
        self.st.mic_warning.clear();
        self.st.call_started = now();
        self.send(Command::Ahead);
        self.listen(false);
        self.present_pill();
        self.refresh();
    }

    /// Starts a recognition session. Anything still arriving from an earlier one is dropped.
    fn listen(&mut self, resumed: bool) {
        self.quiet();
        self.sessions += 1;
        self.voice_session = self.sessions;
        let session = self.voice_session;
        self.wait_for_speaker = crate::speaker::profile().exists();
        self.speech_apps = Default::default();
        self.unheard = Default::default();
        // Enumerating Start may be slow. Never wait for it to open the mic.
        util::spawn("speech-apps", move || {
            let apps = crate::desktop::speech_apps();
            post(AppEvent::SpeechApps(session, crate::hearing::Vocabulary::from_names(apps)));
        });
        crate::cohere::ON.store(self.settings.sharp, std::sync::atomic::Ordering::Relaxed);
        if self.settings.sharp { crate::cohere::fetch(); }
        self.voice = Some(crate::voice::Voice::start(self.voice_session, resumed,self.settings.offline));
        if resumed {
            log("recognition resumed");
        }
    }

    /// Stops listening. Late transcripts from the stopped session are ignored from here on.
    fn quiet(&mut self) {
        // The microphone belongs to the open Flick. A waiting one has none to let go of.
        if self.visiting { return; }
        if let Some(v) = self.voice.take() {
            v.stop();
        }
        self.voice_session = 0;
        self.clear_openings();
        self.talk_key = None;
        self.released = false;
        unsafe { let _ = KillTimer(Some(self.host), T_TALK); }
        self.unfinished = None;
        self.access_at_phrase = None;
        if self.st.hearing {
            self.send(Command::Hearing(false));
        }
        self.st.hearing = false;
        self.st.listening = false;
        self.st.level = 0.0;
    }

    fn end_call(&mut self) {
        self.finish_call(String::new());
    }

    fn finish_call(&mut self, problem: String) {
        if !self.st.call {
            return;
        }
        self.quiet();
        self.drop_early();
        let st = &mut self.st;
        st.call = false;
        st.preparing = false;
        st.muted = false;
        st.caption.clear();
        st.reply.clear();
        st.mic_warning = problem;
        if !st.mic_warning.is_empty() {
            log("recognition failed");
            self.present_pill();
        }
        log("call ended");
        self.refresh();
    }

    /// Mute keeps the call. With "Unmute by voice" on, Flick still listens, but only for
    /// "unmute"; with it off, the microphone is released until the person unmutes.
    fn set_muted(&mut self, on: bool) {
        if !self.st.call || self.st.muted == on {
            self.st.muted = on && self.st.call;
            return self.refresh();
        }
        self.st.muted = on;
        self.clear_openings();
        self.unfinished = None;
        self.drop_early();
        if self.st.hearing {
            self.st.hearing = false;
            self.send(Command::Hearing(false));
        }
        self.st.caption.clear();
        self.access_at_phrase = None;
        log(if on { "call muted" } else { "call unmuted" });
        if on && !self.st.voice_unmute {
            self.st.preparing = false;
            self.quiet();
            log("recognition suspended");
        } else if !on && self.voice.is_none() {
            self.st.preparing = true;
            self.listen(true);
        } else if !on {
            self.unheard.unmuted(Instant::now());
        }
        self.refresh();
    }

    /// Changing "Unmute by voice" while muted takes the microphone or gives it back.
    fn voice_unmute_changed(&mut self) {
        if self.st.call && self.st.muted {
            if self.st.voice_unmute && self.voice.is_none() {
                self.listen(true);
            } else if !self.st.voice_unmute && self.voice.is_some() {
                self.quiet();
                log("recognition suspended");
            }
        }
    }

    fn clear_openings(&mut self) {
        self.openings = Default::default();
        self.live_words.clear();
        unsafe { let _ = KillTimer(Some(self.host), T_OPEN); }
    }

    /// The only work allowed on unfinished speech is to open or place an
    /// exact app. Don't guess before speaker verification or an approval.
    fn open_spoken(&mut self, still: bool) {
        if self.wait_for_speaker || self.released || !self.settings.auto_access || !self.st.ready
            || self.st.working() || self.st.paused || self.st.access.is_some() || self.st.muted
            || self.st.room == "noisy" || self.st.video_mode || self.unheard.going()
            || !self.given.is_empty() || self.unfinished.is_some()
            || self.st.only_named && !crate::call::addressed(&self.live_words) { return; }
        self.openings.hear(&self.live_words, still);
    }

    fn voice_event(&mut self, session: u64, e: crate::voice::Event) {
        use crate::voice::Event as V;
        if session == 0 || session != self.voice_session || !self.st.call {
            match e {
                V::Heard(_) => log("speech ignored: stale session"),
                V::Hearing(_) => log("speech event ignored: stale session (hearing)"),
                _ => {}
            }
            return;
        }
        match e {
            V::Listening => {
                self.st.preparing = false;
                self.st.listening = true;
                self.st.mic_warning.clear();
            }
            V::Hearing(text) => {
                if !self.unheard.hearing(self.st.muted, !self.st.hearing, Instant::now()) {
                    if !self.st.hearing {
                        self.access_at_phrase = self.st.access.as_ref().map(|a| a.key.clone());
                        self.send(Command::Hearing(true));
                    }
                    self.st.hearing = true;
                    self.st.caption = crate::call::caption(&text, self.st.private);
                    if self.live_words != text {
                        self.look_ahead();
                        self.live_words = text;
                        self.open_spoken(false);
                        unsafe { SetTimer(Some(self.host), T_OPEN, 250, None); }
                    }
                }
            }
            V::Heard(text) => {
                unsafe { let _ = KillTimer(Some(self.host), T_OPEN); }
                self.live_words.clear();
                let was = self.st.hearing;
                let at_start = if was { self.access_at_phrase.take() } else { None };
                if self.unheard.over(self.st.muted, !was, Instant::now()) {
                    log("speech ignored: said while muted");
                    self.drop_early();
                } else {
                    if !self.st.muted {
                        self.st.caption = crate::call::caption(&text, self.st.private);
                    }
                    self.heard(session, text, at_start);
                    if !self.st.caption.is_empty() {
                        unsafe { SetTimer(Some(self.host), T_CAPTION, 2400, None); }
                    }
                }
                if self.unfinished.is_none() { self.clear_openings(); }
                if self.released { self.end_call(); }
                // Only now is it known what the words change, so a step that waited for them goes on after that. With
                // half a sentence it waits for the rest, though never for long (`Session::release_held`).
                if std::mem::take(&mut self.st.hearing) && !(self.st.busy && self.unfinished.is_some()) {
                    self.send(Command::Hearing(false));
                }
            }
            V::Preview { revision, text } => if !self.unheard.going() { self.maybe_heard(session, revision, &text) },
            V::Revoke(revision) => if self.early_revision == revision { self.drop_early() },
            V::Interrupted => {
                self.phrase_lost();
                self.st.listening = false;
                self.st.preparing = true;
                self.st.mic_warning = "Reconnecting…".into();
                log("recognition interrupted; restarting");
            }
            V::OnThisPc => {
                self.settings.offline = true;
                self.settings.save();
            }
            V::Problem(m, true) => self.finish_call(m),
            V::Problem(m, false) => self.st.mic_warning = m,
            V::Ended => self.finish_call("The mic stopped. Try starting the call again.".into()),
        }
    }

    /// The microphone went away in the middle of a phrase, so the rest of it will not come.
    fn phrase_lost(&mut self) {
        self.unfinished = None;
        self.clear_openings();
        self.st.caption.clear();
        self.drop_early();
        self.access_at_phrase = None;
        self.unheard = Default::default();
        if std::mem::take(&mut self.st.hearing) {
            self.send(Command::Hearing(false));
        }
    }

    /// Joins a phrase to the half sentence before it. One from longer ago is not its start.
    fn whole(&mut self, t: String) -> String {
        match self.unfinished.take() {
            Some((start, at)) if now() - at < 30.0 => format!("{start} {t}"),
            _ => t,
        }
    }

    /// What a phrase is judged by.
    fn gate(&self) -> crate::call::Gate {
        crate::call::Gate {
            session: self.voice_session,
            muted: self.st.muted,
            voice_unmute: self.st.voice_unmute,
            only_named: self.st.only_named,
            busy: self.st.busy,
            paused: self.st.paused && !self.st.busy,
            access: self.st.access.as_ref().map(|a| a.key.clone()),
            sending: self.st.access.as_ref().is_some_and(|a| {
                let label = a.message.rsplit_once(" in ").map_or(a.message.as_str(), |(l, _)| l);
                a.confirm && crate::safety::memory(label, "app").is_some_and(|(k, _)| k.starts_with("allow|send|"))
            }),
            strict: self.st.room == "noisy" || self.st.video_mode,
        }
    }

    /// Words that may be all of them. Only a plain request is worth an early start.
    fn maybe_heard(&mut self, session: u64, revision: u64, text: &str) {
        use crate::call::{decide, Heard, Phrase};
        self.drop_early();
        // Words that need no model are quick enough as they are.
        let instant = crate::notes::row(text).is_some() || crate::notes::say(text, &self.marks.ids(), self.marks.pinned.is_some()).is_some() || crate::shortcuts::navigation(text).is_some() || crate::shortcuts::close_other_tabs(text);
        if self.gate().strict || instant { return; }
        if let Heard::Request(t) = decide(&self.gate(), &Phrase { session, text, access_at_start: None }) {
            // The same names as the final words will have, or it would look like another request.
            let t = self.speech_apps.apply(&t,
                if self.st.private { &[] } else { &self.settings.memories },
                if !self.st.private && self.settings.learn_words { &self.settings.learned_words } else { &[] });
            if self.live_words == text { self.open_spoken(true); }
            self.think_ahead(&t);
            self.early_revision = revision;
        }
    }

    /// One finished phrase from the call. Control words act at once, as on the Mac; what
    /// a phrase may do is decided in `call::decide`.
    fn heard(&mut self, session: u64, text: String, access_at_start: Option<String>) {
        use crate::call::{decide, Heard, Phrase};
        let gate = self.gate();
        let verdict = decide(&gate, &Phrase { session, text: &text, access_at_start: access_at_start.as_deref() });
        if verdict == Heard::Ignore {
            self.st.caption.clear();
            if !text.trim().is_empty() {
                log(if self.st.muted { "speech ignored: muted" } else { "speech ignored" });
            }
            self.drop_early();
            return;
        }
        log(&format!("speech: {}", match &verdict { Heard::MoveBehind => "background", Heard::Request(_) => "request", Heard::Allow => "allow", Heard::Deny => "deny", Heard::Mute => "mute", Heard::Unmute => "unmute", Heard::EndCall => "hang up", Heard::Stop => "stop", Heard::Pause => "pause", Heard::Resume => "resume", Heard::Repeat => "repeat", Heard::Status => "status", Heard::Unfinished(_) => "unfinished", Heard::Ignore => "" }));
        match verdict {
            Heard::Ignore => {}
            Heard::Mute => self.set_muted(true),
            Heard::Unmute => {
                self.set_muted(false);
                self.unheard = Default::default();
            }
            Heard::EndCall => self.end_call(),
            Heard::Stop => self.stop(),
            Heard::Pause => self.pause_work(),
            Heard::MoveBehind => self.act(Act::MoveBehind),
            Heard::Resume => self.resume_work(),
            Heard::Status => {
                self.st.reply = self.st.task_phase();
                self.st.folded = false;
                self.st.seen = false;
                self.time_reply();
            }
            Heard::Repeat => {
                self.st.reply = self.last_reply.clone();
                self.st.folded = false;
                self.st.seen = false;
                self.time_reply();
            }
            Heard::Allow => self.answer_access(true, false),
            Heard::Deny => self.answer_access(false, false),
            Heard::Unfinished(t) => {
                self.unfinished = Some((self.whole(t), now()));
                self.st.caption = "Go on…".into();
            }
            Heard::Request(t) => {
                let original = self.whole(t);
                self.learn_correction(&original, false);
                let remember = !self.st.private && self.settings.learn_words;
                let t = self.speech_apps.apply(&original,
                    if self.st.private { &[] } else { &self.settings.memories },
                    if remember { &self.settings.learned_words } else { &[] });
                if remember {
                    self.st.recent_speech = crate::hearing::Recent::new(&original, &t, self.st.private);
                }
                self.st.caption = crate::call::caption(&t, self.st.private);
                if self.quick_words(&t) { return self.drop_early(); }
                self.st.reply.clear();
                self.dispatch(crate::shortcuts::dictation(&t), true);
            }
        }
        // Whatever else the words turned out to be, they were not that request.
        self.drop_early();
    }

    // ---------------------------------------------------------------- nook

    fn nook_event(&mut self, e: crate::nook::Event) {
        use crate::nook::Event as N;
        match e {
            N::Attached => {
                self.nook_attached = true;
                self.give_keys_back();
                self.pill_visible = false;
                self.pill_over = false;
                self.sync_escape();
                self.hide_pill_now();
            }
            N::Detached => {
                self.nook_attached = false;
                if self.settings.pill_open || self.st.underway() || self.st.unread {
                    self.present_pill();
                }
            }
            N::Ask(path) => {
                let yes = crate::install::ask("Show Flick in Nook?", "You can then type, talk and answer Flick from Nook. Nook will see your requests and Flick's replies, and can send requests to Flick. You can turn this off in Flick's menu under “Let Nook show Flick”.", "Allow", "Don't allow");
                if yes {
                    self.settings.nook_peer = path.clone();
                    self.settings.save();
                }
                self.nook.decide(path, yes);
            }
            N::Do(v) => self.nook_command(v),
        }
    }

    fn nook_command(&mut self, d: serde_json::Value) {
        let text = d["text"].as_str().unwrap_or("").to_string();
        let number = d["number"].as_i64().unwrap_or(0);
        match d["do"].as_str().unwrap_or("") {
            "watch" => self.nook.watching(d["on"].as_bool().unwrap_or(false)),
            "front" => {}
            "opened" => self.connect(),
            "draft" => {
                self.st.draft = util::clip(&text, 20000);
                self.st.draft_number = number;
                self.ed.set(&self.st.draft.clone());
            }
            "submit" => {
                self.st.draft_number = number;
                self.ed.set(&util::clip(&text, 20000));
                self.st.draft = self.ed.string();
                self.submit();
            }
            "talk" => {
                if !self.st.call {
                    self.talk();
                }
            }
            "hangup" => self.end_call(),
            "mute" => self.set_muted(!self.st.muted),
            "stop" => self.stop(),
            "pause" => self.pause_work(),
            "resume" => self.resume_work(),
            "discard" => {
                self.st.paused = false;
                self.st.shelf.clear();
                self.st.checkpoint.clear();
            }
            "answer" => {
                let key = d["key"].as_str().unwrap_or("");
                // Only the question that is on screen. A newer one needs its own answer.
                if !key.is_empty() && self.st.access.as_ref().is_some_and(|a| a.key == key) {
                    if let Some(allow) = d["allow"].as_bool() {
                        self.answer_access(allow, false);
                    }
                }
            }
            "new" => {
                if !self.st.busy {
                    self.new_chat();
                }
            }
            "seen" => {
                self.st.unread = false;
                self.st.reply.clear();
            }
            "clipboard" => self.add_clipboard(),
            "attach" => {
                let path = std::path::PathBuf::from(d["path"].as_str().unwrap_or(""));
                self.give(vec![Given::file(path)]);
            }
            "detach" => {
                self.take_given();
            }
            "next" => {
                if !self.st.busy && self.st.draft.is_empty() && !self.st.queue.is_empty() {
                    let next = self.st.queue.remove(0);
                    self.ed.set(&next);
                    self.st.draft = next;
                }
            }
            "library" => {
                self.st.panel = if d["tab"].as_i64() == Some(4) { 2 } else { 4 };
                self.st.library_page = 0;
                self.show_prefs();
            }
            "engine" => {
                if !self.st.busy && !self.st.call {
                    if let Some(m) = d["model"].as_str() {
                        self.st.model = m.into();
                        // Nook only knows model names, and those of Codex and Claude.
                        self.st.provider = d["provider"].as_str().unwrap_or("").into();
                    }
                    if let Some(f) = d["fast"].as_bool() {
                        self.st.fast = f;
                    }
                    if let Some(e) = d["effort"].as_u64() {
                        self.st.effort = (e as usize).min(4);
                    }
                    self.save_engine();
                }
            }
            "room" => {
                if ["quiet", "normal", "noisy"].contains(&text.as_str()) {
                    self.st.room = text.clone();
                    self.settings.room = text;
                    self.settings.save();
                }
            }
            "onlyNamed" => self.st.only_named = d["on"].as_bool().unwrap_or(false),
            "videoMode" => self.st.video_mode = d["on"].as_bool().unwrap_or(false),
            "voiceUnmute" => {
                self.st.voice_unmute = d["on"].as_bool().unwrap_or(true);
                self.voice_unmute_changed();
            }
            "quit" => unsafe { PostQuitMessage(0) },
            _ => {}
        }
    }

    fn save_engine(&mut self) {
        let switching = self.st.who() != self.engine || self.st.server_url != self.settings.server_url;
        if self.st.who() != "codex" { self.st.fast = false; }
        self.settings.provider = self.st.provider.clone();
        self.settings.server_url = self.st.server_url.clone();
        self.settings.model = self.st.model.clone();
        self.settings.effort = self.st.effort;
        self.settings.save();
        if switching {
            self.reset_setup_connection();
            self.send(Command::Quit);
            self.agent=None;
            self.new_chat();
            self.st.hint.clear();
            self.connect();
            if self.agent.is_none() && self.engine == "claude" && !self.visiting {
                self.st.setup = true;
                self.show_prefs();
            }
        }
        self.send(Command::Configure { model: self.st.model.clone(), fast: self.st.fast, effort: self.st.effort });
    }

    // ---------------------------------------------------------------- events and timers

    fn drain(&mut self) {
        while let Ok(e) = self.inbox.try_recv() {
            match e {
                AppEvent::Agent(id,e) => {
                    if id==self.generation {self.agent_event(e)}
                    else if let Some(k)=self.kin.iter().position(|k|k.generation==id) {self.visit(k,|a|a.agent_event(e))}
                }
                AppEvent::Another(task) => self.start_flick(task),
                AppEvent::StopAll => self.stop_all(),
                AppEvent::Found(list) => self.found(list),
                AppEvent::Marks(serial,spots) => if self.marks.moved(serial,spots) {self.show_marks()},
                AppEvent::Snap(id) => { if id == self.voice_session && self.st.call && !self.st.muted { crate::extras::highlight(); } }
                AppEvent::Enrolled(ok) => { self.training = false; self.st.hint = if ok { "Done. Flick knows your voice now." } else { "Couldn’t learn your voice. Check your mic and try again." }.into(); self.refresh(); }
                AppEvent::Helper(f) => self.helper_event("codex", f),
                AppEvent::ClaudeHelper(f) => self.helper_event("claude", f),
                AppEvent::Cohere(f) => {
                    use crate::helper::Fetch;
                    if matches!(f, Fetch::Done) { crate::cohere::warm(); }
                    // It comes by itself the first time someone talks. Only Settings, where it can be switched, tells how far it is.
                    if self.prefs_shown {
                        self.st.hint = match f { Fetch::Getting(_, words) | Fetch::Failed(words) => words, Fetch::Done => "Ready. Flick will hear you better now.".into() };
                        self.draw_prefs();
                    }
                }
                AppEvent::AgentGone(id,m) => {
                    let gone=|a:&mut App|a.lost(m);
                    if id==self.generation {gone(self)}
                    else if let Some(k)=self.kin.iter().position(|k|k.generation==id) {self.visit(k,gone)}
                }
                AppEvent::SpeechApps(id, apps) => if id == self.voice_session { self.speech_apps = apps; },
                AppEvent::Voice(session, e) => self.voice_event(session, e),
                AppEvent::Nook(e) => self.nook_event(e),
            }
        }
        self.drain_held();
        for k in 0..self.kin.len() {
            if self.kin.get(k).is_some_and(|n| !n.st.backlog.is_empty()) {
                self.visit(k, |a| a.drain_held());
            }
        }
        if self.st.ready && !self.st.setup && !self.st.underway() {
            // Only if it is still there as they left it, with the same window in front ("write a reply here"), and not long after.
            if let Some((text, until, _, front)) = self.unsent.take_if(|(text, ..)| self.ed.string().trim() == text.trim()) {
                if !text.is_empty() {
                    if now() < until && front == self.ahead() { self.submit(); } else { self.st.hint = "Ready now. Press Enter to send it.".into(); }
                }
            }
        }
        if self.wants_call && self.st.ready && !self.st.call {
            self.wants_call = false;
            self.talk();
        }
        self.track();
        // Words can come faster than the screen shows them. One drawing for each frame is enough.
        self.stale = true;
        crate::frames::want(self.host);
    }

    /// One frame of the screen: whatever moves by hand takes a step, and what has changed is drawn once.
    fn frame(&mut self) {
        if std::mem::take(&mut self.stale) { self.refresh(); }
        if self.dock.is_some() { self.timer(T_DOCK); }
        if self.turning { self.timer(T_PANEL); }
        let row = self.step_row();
        if !self.stale && self.dock.is_none() && !self.turning && !row { crate::frames::rest(); }
    }

    fn timer(&mut self, id: usize) {
        unsafe {
            match id {
                T_SETTLE_PREFS => { let _=KillTimer(Some(self.host),id); }
                T_PANEL => {
                    let t = ((now()-self.panel_start)/0.24).clamp(0.,1.) as f32;
                    // Unit-mass spring, using beUI's switch stiffness 500 and damping 35.
                    let time = t * 0.24;
                    let w = (500_f32 - 17.5 * 17.5).sqrt();
                    self.st.transition = (1. - (-17.5 * time).exp() *
                        ((w * time).cos() + 17.5 / w * (w * time).sin())).clamp(0., 1.);
                    if t >= 1. || !self.prefs_shown { self.turning = false; self.st.transition=1.; }
                    self.draw_prefs();
                }
                T_PROGRESS => self.refresh(),
                T_OPEN => {
                    let _ = KillTimer(Some(self.host), T_OPEN);
                    if self.st.hearing && !self.live_words.is_empty() { self.open_spoken(true); }
                }
                T_TALK => {
                    // A tap toggles hands-free. For a hold, let Windows finish
                    // the words already in progress and then release the mic.
                    if self.released { return self.end_call(); }
                    if GetAsyncKeyState(VK_OEM_PERIOD.0 as i32) >= 0 {
                        let _ = KillTimer(Some(self.host), T_TALK);
                        if self.talk_key.take().is_some_and(|at| at.elapsed().as_millis() >= 450) {
                            if !self.st.hearing { return self.end_call(); }
                            self.released = true;
                            SetTimer(Some(self.host), T_TALK, 2500, None);
                        }
                    }
                }
                T_CAPTION => {
                    let _ = KillTimer(Some(self.host), T_CAPTION);
                    if !self.st.hearing && !self.st.caption.is_empty() {
                        self.st.caption.clear();
                        self.refresh();
                    }
                }
                T_LEVEL => {
                    if let Some(v) = &self.voice {
                        let l = v.level();
                        if (l - self.st.level).abs() > 0.02 || l == 0.0 && self.st.level != 0.0 {
                            self.st.level = l;
                            // The compositor moves the bars. Nothing is drawn again for a voice.
                            if let Some(layer) = &self.pill.layer {
                                let _ = layer.level(&self.gfx, self.pill.scale(), Some(l as f32), !self.theme.reduced_motion);
                            }
                        }
                    }
                }
                T_CARET => {
                    self.caret_blinks += 1;
                    // Stop blinking after a while, like Windows' own caret.
                    if self.caret_blinks > 20 {
                        self.caret_on = true;
                        let _ = KillTimer(Some(self.host), T_CARET);
                    } else {
                        self.caret_on = !self.caret_on;
                    }
                    self.draw_pill();
                }
                T_HIDE_PILL => {
                    let _ = KillTimer(Some(self.host), T_HIDE_PILL);
                    if !self.pill_visible {
                        self.hide_pill_now();
                    }
                }
                T_HIDE_PREFS => {
                    let _ = KillTimer(Some(self.host), T_HIDE_PREFS);
                    if !self.prefs_shown {
                        let _ = ShowWindow(self.prefs.hwnd, SW_HIDE);
                    }
                }
                T_NOTE => {
                    let _ = KillTimer(Some(self.host), T_NOTE);
                    self.st.added.clear();
                    for k in &mut self.kin { k.st.added.clear(); }
                    self.refresh();
                }
                T_DOCK => {
                    if let Some((start,r,x,y))=self.dock {
                        let t=(now()-start).max(0.);
                        let u=22.*t;
                        let k=if t>=0.32 {1.} else {1.-(1.+u)*(-u).exp()};
                        let blend=|a:i32,b:i32| a+((b-a) as f64*k).round() as i32;
                        let current=self.pill.rect();
                        if self.pill_visible && current.right-current.left==r.right-r.left && current.bottom-current.top==r.bottom-r.top {
                            self.pill.place(blend(r.left,x),blend(r.top,y),r.right-r.left,r.bottom-r.top,false);
                            self.place_row(false);
                            if k<1. {return}
                        }
                    }
                    self.dock=None;
                    // It rests here, so the still window under it is laid out anew around this place.
                    self.draw_pill();
                    self.trim_pill();
                    self.dump_hits();
                }
                T_DEMO => self.step_demo(),
                T_ROW_GONE => {
                    let _ = KillTimer(Some(self.host), T_ROW_GONE);
                    self.hide_gone();
                }
                T_NEAR => {
                    let _ = KillTimer(Some(self.host), T_NEAR);
                    self.near = false;
                    self.place_row(true);
                    self.dump_hits();
                }
                T_CARD => {
                    let _ = KillTimer(Some(self.host), T_CARD);
                    if self.marks.hovered.take().is_some() { self.show_marks(); }
                }
                T_REST => self.rest(),
                T_LATER => self.keep_time(),
                T_SHRINK => self.trim_pill(),
                _ => {}
            }
        }
    }

    /// Notices a task or call beginning. Progress inside one never brings a hidden pill back,
    /// and nothing here takes the pill away.
    fn track(&mut self) {
        let active = self.st.working() || self.st.call;
        if self.st.busy && !self.was_busy {
            self.st.started = now();
        }
        if self.st.working() { self.st.seen = false; }
        if self.was_active && !active || self.was_busy && !self.st.busy {
            self.time_reply();
        }
        if active && !self.was_active {
            self.present_pill();
        }
        if !self.st.underway() {
            self.st.inline = false;
        }
        self.was_busy = self.st.busy;
        self.was_active = active;
    }

    /// The dot on the taskbar button. What needs the person comes before what doesn't.
    fn sign(&self, at_work: bool) {
        use crate::taskbar::Sign;
        let mut all = std::iter::once(&self.st).chain(self.kin.iter().map(|k| &k.st));
        let sign = if all.any(|st| st.access.is_some()) { Sign::Asks } else if at_work { Sign::Working } else if self.st.call && self.st.listening && !self.st.muted { Sign::Listening } else { Sign::None };
        if let Some(b) = &self.button { b.sign(sign); }
    }

    /// Restarting would interrupt work or discard something in any of the pills.
    pub fn engaged(&self) -> bool {
        !self.ed.text.is_empty() || !self.given.is_empty() ||
            std::iter::once(&self.st).chain(self.kin.iter().map(|k| &k.st)).any(|st|
                st.underway() || st.pending || !st.draft.is_empty() || !st.attachment.is_empty() || !st.queue.is_empty() || !st.backlog.is_empty())
    }

    pub fn refresh(&mut self) {
        if self.visiting { return; }
        let at_work = std::iter::once(&self.st).chain(self.kin.iter().map(|k| &k.st)).any(|st| st.working() && !st.paused && st.access.is_none());
        let waiting = std::iter::once(&self.st).chain(self.kin.iter().map(|k| &k.st)).any(|st|
            !st.ready && !st.backlog.is_empty() && st.outcome != "stopped");
        crate::hands::watch(self.host, (at_work || waiting) && self.settings.esc_stops);
        self.sign(at_work);
        // The pointer can be on the other monitor while the task is working.
        // Until the desktop worker has a target, use the window it started from.
        use std::sync::atomic::Ordering::Relaxed;
        let target = HWND(crate::desktop::WORKING_WINDOW.load(Relaxed) as _);
        if !at_work {
            crate::desktop::WORKING_WINDOW.store(0, Relaxed);
            self.edges.show(false, RECT::default(), 1.);
        } else {
            let hwnd = [target, self.front, self.pill.hwnd].into_iter()
                .find(|h| unsafe { IsWindow(Some(*h)).as_bool() }).unwrap_or(self.pill.hwnd);
            let dpi = unsafe { windows::Win32::UI::HiDpi::GetDpiForWindow(hwnd) };
            self.edges.show(!self.theme.high_contrast, area_of(hwnd), dpi.max(96) as f32 / 96.);
        }
        self.st.draft = self.ed.string();
        // One wake-up for all Flicks. No polling and no timer when idle.
        let at = Instant::now();
        let next = std::iter::once(&mut self.st).chain(self.kin.iter_mut().map(|k| &mut k.st))
            .filter_map(|st| st.update_progress(at)).min();
        unsafe {
            if let Some(wait) = next {
                SetTimer(Some(self.host), T_PROGRESS, wait.as_millis() as u32 + 1, None);
            } else {
                let _ = KillTimer(Some(self.host), T_PROGRESS);
            }
        }
        if self.pill_visible {
            self.draw_pill();
        }
        if self.prefs_shown {
            self.draw_prefs();
        }
        unsafe {
            if self.st.call && self.st.listening && self.pill_visible && !self.st.muted {
                SetTimer(Some(self.host), T_LEVEL, 50, None);
            } else {
                let _ = KillTimer(Some(self.host), T_LEVEL);
            }
        }
        self.nook.push(&self.st);
        self.tray_tip();
    }

    // ---------------------------------------------------------------- pill

    fn work_area(&self) -> RECT {
        unsafe {
            let mut p = POINT::default();
            let _ = GetCursorPos(&mut p);
            let mon = MonitorFromPoint(p, MONITOR_DEFAULTTOPRIMARY);
            let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
            let _ = GetMonitorInfoW(mon, &mut mi);
            mi.rcWork
        }
    }

    /// Where the pill goes. Its place is as wide as the open pill, and a drop keeps to the end that is by the screen's edge.
    fn pill_origin(&self,w:i32,h:i32,wa:RECT)->(i32,i32){
        let full=(pill::WIDTH*self.pill.scale()).ceil() as i32+(16.*self.pill.scale()) as i32*2;
        if w<full {
            let (x,y)=self.pill_origin(full,h,wa);
            return (x+match self.lean(x,full,wa) {n if n<0=>0,0=>(full-w)/2,_=>full-w},y);
        }
        let key=format!("pill.{},{},{},{}",wa.left,wa.top,wa.right,wa.bottom);
        let m=(16.*self.pill.scale()) as i32;
        // Until it is moved, it sits above the taskbar that opens it, and answers grow upward from there.
        let home=if self.settings.pill_top {0} else {wa.bottom-wa.top-h+m-(10.*self.pill.scale()) as i32};
        let (dx,dy)=self.settings.composer_at.iter().find(|e|e.0==key).map(|e|(e.1,e.2)).unwrap_or((0,home));
        // The waiting ones and the pill stay on the screen together.
        let (before,after)=self.beside();
        let low=wa.left-m+before;
        (((wa.left+wa.right-w)/2+dx).clamp(low,(wa.right-w+m-after).max(low)),
         (wa.top+dy).clamp(wa.top-m,(wa.bottom-h+m).max(wa.top-m)))
    }

    /// -1 by the left edge of the screen, 1 by the right one, 0 between them.
    fn lean(&self,x:i32,full:i32,wa:RECT)->i32{
        let m=(16.*self.pill.scale()) as i32;
        crate::notes::lean((x+m) as f32,(x+full-m) as f32,wa.left as f32,wa.right as f32,60.*self.pill.scale())
    }

    pub fn present_pill(&mut self) {
        if self.visiting {
            self.called = true;
            return;
        }
        if self.nook_attached {
            return;
        }
        unsafe {
            let _ = KillTimer(Some(self.host), T_HIDE_PILL);
        }
        if !self.pill_visible {
            self.pill_visible = true;
            self.draw_pill();
            let (r, s) = (self.pill.rect(), self.pill.scale());
            let wa = self.work_area();
            let low = (r.top + r.bottom) / 2 > (wa.top + wa.bottom) / 2;
            let icon = self.rise.take();
            if let Some(l) = self.pill.layer.as_mut() {
                // From the taskbar it comes up out of its icon. Otherwise the short lift the Mac has.
                l.motion = if icon.is_some() && low { crate::gfx::Motion::RISE } else { crate::gfx::Motion::PILL };
                let across = icon.map_or(0.5, |x| ((x - r.left) as f32 / (r.right - r.left).max(1) as f32).clamp(0.0, 1.0));
                l.from = (across, if low { 1.0 } else { 0.0 });
                if !self.pill.shown { if let Err(e) = l.hidden_pose(&self.theme, s) { log(&format!("the pill can't get ready: {e}")); } }
            }
            self.pill.uncut();
            self.pill.show();
            let done = self.in_motion();
            if let Some(l) = &self.pill.layer {
                if let Err(e) = l.appear(&self.gfx, &self.theme, true, s) { log(&format!("the pill can't come in: {e}")); }
            }
            if let Some(b) = done { let _ = b.End(); }
            self.pill.shown = true;
            self.st.unread = false;
            self.remember_pill(true);
            self.coming = true;
            self.draw_row();
            self.dump_hits();
        }
    }

    /// Watches the motion started from here until `End`. When it has come to rest the window is trimmed to the pill, and
    /// not before: a busy PC takes longer over the same motion. The timer is for a screen that shows nothing just now.
    fn in_motion(&self) -> Option<windows::UI::Composition::CompositionScopedBatch> {
        self.motion.set(self.motion.get() + 1);
        unsafe { SetTimer(Some(self.host), T_SHRINK, 1500, None); }
        self.gfx.told_when_still(self.host, WM_FLICK_STILL, self.motion.get()).ok()
    }

    /// Only the pill itself is there for the pointer, once nothing moves.
    fn trim_pill(&mut self) {
        unsafe { let _ = KillTimer(Some(self.host), T_SHRINK); }
        self.coming = false;
        if self.pill.shown && self.pill_visible && self.drag.is_none() && self.dock.is_none() { let r = self.pill.rect(); self.pill.cut(&[r]); }
    }

    fn remember_pill(&mut self, open: bool) {
        if self.settings.pill_open != open {
            self.settings.pill_open = open;
            self.settings.save();
        }
    }

    /// Only you get here: the ×, Escape or the menu. Work and calls carry on.
    pub fn hide_pill(&mut self) {
        // Put away means not now: the words stay, and nothing sends them but the person.
        self.unsent = None;
        self.st.inline = false;
        self.st.background_next = false;
        self.st.unread = false;
        self.pill_over = false;
        self.give_keys_back();
        self.sync_escape();
        if !self.pill_visible {
            return;
        }
        self.pill_visible = false;
        self.remember_pill(false);
        self.pill.uncut();
        if let Some(l) = &self.pill.layer {
            let _ = l.appear(&self.gfx, &self.theme, false, self.pill.scale());
        }
        unsafe {
            SetTimer(Some(self.host), T_HIDE_PILL, if self.theme.reduced_motion { 1 } else { self.pill.layer.as_ref().map_or(1, |l| l.hide_ms()) }, None);
        }
        self.near = false;
        self.place_row(false);
        self.refresh();
        self.dump_hits();
    }

    fn hide_pill_now(&mut self) {
        self.dock=None;
        self.pill_press=None;
        self.drag=None;
        unsafe {
            let _ = ShowWindow(self.pill.hwnd, SW_HIDE);
        }
        self.pill.shown = false;
        self.place_row(false);
        self.hide_gone();
    }

    /// The work area of the screen the pill is on. A pointer crossing into another display
    /// should never pull the pill along.
    fn pill_area(&self) -> RECT {
        if !self.pill.shown {
            return self.work_area();
        }
        unsafe {
            let mon = MonitorFromWindow(self.pill.hwnd, MONITOR_DEFAULTTONEAREST);
            let mut mi = MONITORINFO { cbSize: std::mem::size_of::<MONITORINFO>() as u32, ..Default::default() };
            if GetMonitorInfoW(mon, &mut mi).as_bool() { mi.rcWork } else { self.work_area() }
        }
    }

    /// The pill has the keyboard.
    fn writing(&self) -> bool {
        unsafe { GetForegroundWindow() == self.pill.hwnd }
    }

    /// The pill is only a drop just now.
    fn small(&self) -> bool {
        self.left_alone() && self.st.at_rest()
    }
    fn left_alone(&self) -> bool {
        self.settings.pill_drop && !self.st.inline && !self.pill_over && !self.writing() && self.drag.is_none() && self.pill_press.is_none() && !self.several() && self.ed.text.is_empty()
    }
    fn time_reply(&self) {
        if !self.visiting && !self.st.words().is_empty() {
            unsafe { SetTimer(Some(self.host), T_REST, (self.st.reading_time() * 1000.0) as u32, None); }
        }
    }

    fn rest(&mut self) {
        unsafe { let _ = KillTimer(Some(self.host), T_REST); }
        if self.st.working() || self.st.words().is_empty() || self.st.needs_help() || self.st.outcome == "ask" { return; }
        if !self.st.simply_done() && self.pill_over {
            unsafe { SetTimer(Some(self.host), T_REST, 2000, None); }
            return;
        }
        self.st.seen = true;
        self.refresh();
    }

    fn draw_pill(&mut self) {
        if self.visiting { return; }
        self.pill.tips(!self.writing() && !self.st.working());
        let s = self.pill.scale();
        let theme = pill::own(&self.theme, self.hue);
        let wa = self.pill_area();
        let reply_limit = ((wa.bottom - wa.top) as f32 * 0.4).max(160.0 * s).min(420.0 * s);
        let mut look = pill::Look { st: &self.st, th: &theme, ed: &self.ed, hover: self.pill.hover, pressed: self.pill.pressed, focus: self.pill.focused(),
            writing: self.writing(), caret_on: self.caret_on, scroll: self.scroll, reply_scroll: self.reply_scroll, reply_limit,
            controls: self.pill_over || self.pill.keyboard, editor_below: false, show_words: self.settings.show_words };
        let dw = self.gfx.dwrite.clone();
        let measure = Painter { dc: None, dw: &dw, s };
        let mut hits = vec![];
        let mut field = Field::default();
        let drop = self.small();
        let (sw, sh) = if drop { pill::drop(&measure, &look, 0.0, 0.0, &mut hits) } else { pill::pill(&measure, &look, 0.0, 0.0, &mut hits, &mut field) };
        // Keep the caret in view when there are more lines than fit, before drawing them.
        let caret_top = field.caret.1 - field.y;
        if caret_top + field.line > field.h + 0.5 {
            look.scroll += caret_top + field.line - field.h;
        } else if caret_top < 0.0 {
            look.scroll += caret_top;
        }
        look.scroll = look.scroll.clamp(0.0, (field.content_h - field.h).max(0.0));
        look.reply_scroll = look.reply_scroll.clamp(0.0, (field.reply_content - field.reply_h).max(0.0));
        let (scroll, reply_scroll) = (look.scroll, look.reply_scroll);
        let radius = pill::RADIUS * s;
        let margin = (16.0 * s) as i32;
        let (w, h) = (sw.ceil() as i32 + margin * 2, sh.ceil() as i32 + margin * 2);
        let was = self.pill.rect();
        let still = (was.right - was.left, was.bottom - was.top) == (w, h);
        let (x, y) = if self.pill.shown && still && (self.drag.is_some() || self.dock.is_some()) {
            (was.left, was.top)
        } else if self.drag.is_some() {
            ((was.left + was.right - w) / 2, was.top)
        } else {
            self.dock = None;
            self.pill_origin(w, h, wa)
        };
        if self.st.working() && self.st.typing() {
            // A docked or manually placed pill can grow down instead of up.
            let compact = (pill::ROW * s).ceil() as i32 + margin * 2;
            look.editor_below = self.pill_origin(w, compact, wa).1 == y;
        }
        let to = RECT { left: x, top: y, right: x + w, bottom: y + h };
        if self.prefs.shown && !still && self.drag.is_none() {
            // A reply or a question may have grown into Settings since it opened.
            let r = self.prefs.rect();
            if r.left < to.right && to.left < r.right && r.top < to.bottom && to.top < r.bottom {
                let (w, h) = (r.right - r.left, r.bottom - r.top);
                let (x, y) = panel_position(area_of(self.prefs.hwnd), w, h, Some(to));
                self.prefs.place(x, y, w, h, false);
            }
        }
        // All the room it can need from here, so the window under it can stay still.
        let roam = if self.drag.is_some() || self.dock.is_some() { to } else {
            let full = (pill::WIDE * s).ceil() as i32 + margin * 2;
            let tall = ((reply_limit + 230.0 * s) as i32 + margin * 2).min(wa.bottom - wa.top);
            let (fx, _) = self.pill_origin(full, tall, wa);
            // It can grow up or down, whichever has room where it is taken. With both on the canvas, the window goes along
            // with a drag and never has to change under the pill afterwards, which showed as a jump.
            RECT { left: fx, top: to.top.min(to.bottom - tall), right: fx + full, bottom: to.bottom.max(to.top + tall) }
        };
        // 0 a drop, 1 an answer, 2 the open pill. Turning into another one crosses over; growing within one doesn't.
        let form = if drop { 0 } else if self.st.reading() { 1 } else { 2 };
        let turned = std::mem::replace(&mut self.form, form) != form;
        let shown = self.pill.shown;
        let (at, canvas, moved) = self.pill.sit(to, roam);
        if moved && shown { log("the pill's canvas moved"); }
        let dress = (self.theme.dark, self.theme.solid, self.theme.high_contrast, s.to_bits());
        let Some(layer) = self.pill.layer.as_mut() else { return };
        if turned && shown { let _ = layer.turn_over(&self.gfx, &self.theme); }
        let spring = (shown && !moved && (turned || to != was)).then_some(if turned { crate::gfx::FORM } else { crate::gfx::SHAPE });
        let gliding = spring.is_some() && !self.theme.reduced_motion;
        let done = if gliding { self.in_motion() } else { None };
        let Some(layer) = self.pill.layer.as_mut() else { return };
        if spring.is_some() || !shown || moved || to != was || turned || self.dressed != dress {
            self.dressed = dress;
            let _ = layer.shape(&self.gfx, &self.theme, crate::gfx::Spot { w: w - margin * 2, h: h - margin * 2, radius, margin, at, canvas: Some(canvas) }, s, spring);
        }
        if let Some(b) = done { let _ = b.End(); }
        let mut hits = vec![];
        let mut field = Field::default();
        let r = layer.draw(|dc| {
            let p = Painter { dc: Some(dc), dw: &dw, s };
            let m = margin as f32;
            if drop { pill::drop(&p, &look, m, m, &mut hits); } else { pill::pill(&p, &look, m, m, &mut hits, &mut field); }
        });
        if let Err(e) = r {
            log(&format!("draw pill: {e}"));
        }
        if let Err(e) = layer.live(&self.gfx, field.live, s, &theme, self.st.muted, self.st.level as f32) {
            log(&format!("moving mark: {e}"));
        }
        self.scroll = scroll;
        self.reply_scroll = reply_scroll;
        self.field = field;
        let question = self.st.access.as_ref().map(|a| a.key.clone());
        if self.pill.question != question {
            self.pill.focus = None;
            self.pill.question = question;
        }
        self.pill.set_hits(hits);
        if shown {
            if gliding {
                // Room for both shapes and a little more on the way, then only what is there.
                let more = (10.0 * s) as i32;
                let wide = |r: RECT| RECT { left: r.left - more, top: r.top - more, right: r.right + more, bottom: r.bottom + more };
                self.pill.cut(&[wide(was), wide(to)]);
            } else if (moved || to != was) && self.drag.is_none() {
                self.pill.cut(&[to]);
            }
            self.place_ime();
        }
        self.draw_row();
        // After the window has moved, so the positions are where the buttons are now.
        self.dump_hits();
    }

    fn place_ime(&self) {
        let (ox, oy) = self.pill.inset();
        let at = POINT { x: self.field.caret.0 as i32 + ox, y: self.field.caret.1 as i32 + oy };
        unsafe {
            let ime = ImmGetContext(self.pill.hwnd);
            if !ime.is_invalid() {
                let cf = COMPOSITIONFORM { dwStyle: CFS_POINT, ptCurrentPos: at, ..Default::default() };
                let _ = ImmSetCompositionWindow(ime, &cf);
                let _ = ImmReleaseContext(self.pill.hwnd, ime);
            }
            if self.writing() {
                let _ = SetCaretPos(at.x, at.y);
            }
        }
    }

    // ---------------------------------------------------------------- the keyboard

    /// What the taskbar, its menu or a second copy of Flick wants.
    fn asked(&mut self, ask: Ask) {
        log(&format!("asked: {ask:?}"));
        match ask {
            Ask::Click | Ask::Open => {
                let mut p = POINT::default();
                unsafe { let _ = GetCursorPos(&mut p); }
                let wa = self.work_area();
                // The pointer is on the taskbar when that is what was clicked. The keyboard opens it from the middle.
                self.rise = Some(if p.y >= wa.bottom { p.x } else { (wa.left + wa.right) / 2 }).filter(|_| ask == Ask::Click);
                self.open();
                self.rise = None;
            }
            Ask::Settings => self.show_prefs(),
            Ask::New => {
                self.open();
                if !self.st.setup && !self.st.at_rest() { self.add_flick(); }
            }
            Ask::Talk => if self.st.setup || !self.st.call { self.talk() } else { self.open() },
        }
    }

    /// Asking for Flick twice still means type here. Only Escape, Close and Hide put it away.
    pub fn open(&mut self) {
        self.connect();
        if self.nook_attached && !self.st.setup {
            self.nook.show();
        } else if self.st.setup {
            self.show_prefs();
        } else {
            // Show Desktop, a full-screen window or a display change can bury an
            // already visible pill. Raise it on explicit requests, never on progress.
            if self.pill_visible {
                unsafe {
                    if IsIconic(self.pill.hwnd).as_bool() { let _ = ShowWindow(self.pill.hwnd, SW_RESTORE); }
                }
                self.pill.show();
            }
            self.pill.keyboard = false;
            self.pill.focus = None;
            self.begin_typing();
        }
    }

    /// Opens the typing row, ready for the keyboard, wherever the pill already is.
    fn begin_typing(&mut self) {
        if self.visiting { return; }
        if self.nook_attached {
            self.nook.show();
            return;
        }
        if self.st.access.is_none() {
            if self.st.underway() {
                self.st.inline = true;
            } else {
                self.capture_focus();
            }
        }
        // Present the field at its final width on the first frame, even before
        // Windows has transferred keyboard focus from the taskbar.
        let idle = !self.st.underway();
        if idle { self.st.inline = true; }
        self.present_pill();
        if idle { self.st.inline = false; }
        self.send(Command::Ahead);
        self.look_ahead();
        // An approval keeps its own controls. Tab reaches them, Enter alone
        // can never confirm a question that arrived while someone was typing.
        self.take_keys();
        self.refresh();
    }

    /// The ×, and Escape. Over a call or a task it closes the typing row and nothing else.
    fn close(&mut self) {
        if self.st.underway() && self.st.inline && self.st.access.is_none() {
            self.close_row();
        } else {
            self.hide_pill();
        }
    }

    fn close_row(&mut self) {
        self.st.inline = false;
        self.st.background_next = false;
        self.give_keys_back();
        self.refresh();
    }

    fn activatable(&self, on: bool) {
        unsafe {
            let ex = GetWindowLongPtrW(self.pill.hwnd, GWL_EXSTYLE);
            let no = WS_EX_NOACTIVATE.0 as isize;
            let next = if on { ex & !no } else { ex | no };
            if next != ex {
                SetWindowLongPtrW(self.pill.hwnd, GWL_EXSTYLE, next);
            }
        }
    }

    fn take_keys(&mut self) {
        if self.visiting { return; }
        let fg = unsafe { GetForegroundWindow() };
        if !self.ours(fg) {
            self.back = fg;
        }
        self.activatable(true);
        self.pill.tips(false);
        unsafe {
            let _ = SetForegroundWindow(self.pill.hwnd);
            let _ = SetFocus(Some(self.pill.hwnd));
            let _ = CreateCaret(self.pill.hwnd, None, 1, (20.0 * self.pill.scale()) as i32);
        }
        self.blink();
        self.sync_escape();
    }

    /// Returns the keyboard to the app you came from. The pill stays where it is.
    fn give_keys_back(&mut self) {
        if self.visiting { return; }
        self.pill.keyboard = false;
        self.pill.focus = None;
        self.pill.tips(!self.st.working());
        self.activatable(false);
        unsafe {
            let _ = KillTimer(Some(self.host), T_CARET);
            if self.writing() {
                let back = if IsWindow(Some(self.back)).as_bool() && IsWindowVisible(self.back).as_bool() { self.back } else { GetShellWindow() };
                let _ = SetForegroundWindow(back);
            }
        }
        self.sync_escape();
    }

    /// Escape closes the pill the pointer is on, even while another app has the keyboard.
    fn sync_escape(&mut self) {
        let want = self.pill_over && self.pill_visible && !self.writing() && unsafe { GetForegroundWindow() } != self.prefs.hwnd;
        if want != self.escape_held {
            unsafe {
                if want {
                    self.escape_held = RegisterHotKey(Some(self.host), HK_ESCAPE, MOD_NOREPEAT, VK_ESCAPE.0 as u32).is_ok();
                } else {
                    let _ = UnregisterHotKey(Some(self.host), HK_ESCAPE);
                    self.escape_held = false;
                }
            }
        }
    }

    // ---------------------------------------------------------------- settings

    pub fn show_prefs(&mut self) {
        if self.visiting { return; }
        // An AI can be chosen in there, also before any is signed in.
        if self.looked.is_none() { self.look_for_ais(0); }
        if !self.st.setup && self.st.panel == 0 {
            self.st.panel = 1;
        }
        self.st.old_page = self.st.panel;
        self.st.offered = settings::offered();
        self.animate_panel(None);
        let fresh = !self.prefs_shown;
        if fresh {
            let fg = unsafe { GetForegroundWindow() };
            if !self.ours(fg) {
                self.back = fg;
            }
            let wa = self.work_area();
            // Measure at the scale of the monitor where the window is going to appear.
            let (x, y) = middle(wa, 10, 10);
            self.prefs.place(x, y, 10, 10, false);
        }
        self.prefs_shown = true;
        self.run_demo();
        self.pill_over = false;
        self.sync_escape();
        self.draw_prefs();
        let (w, h) = self.prefs.layer.as_ref().map(|l| (l.w, l.h)).unwrap_or((564, 538));
        unsafe {
            let _ = KillTimer(Some(self.host), T_HIDE_PREFS);
            if fresh {
                if let Some(l) = &self.prefs.layer {
                    if !IsWindowVisible(self.prefs.hwnd).as_bool() {
                        let _ = l.hidden_pose(&self.theme, self.prefs.scale());
                    }
                }
                let wa = self.work_area();
                let avoid = self.pill_visible.then(|| self.pill.rect());
                let (x, y) = panel_position(wa, w, h, avoid);
                let _ = SetWindowPos(self.prefs.hwnd, Some(HWND_TOP), x, y, w, h, SWP_SHOWWINDOW);
            }
            let _ = SetForegroundWindow(self.prefs.hwnd);
            let _ = SetFocus(Some(self.prefs.hwnd));
        }
        if fresh {
            if let Some(l) = &self.prefs.layer {
                let _ = l.appear(&self.gfx, &self.theme, true, self.prefs.scale());
            }
            self.prefs.shown = true;
            if let Some(b) = &self.button { b.alone(self.prefs.hwnd); }
            unsafe { SetTimer(Some(self.host),T_SETTLE_PREFS,400,None); }
        }
        self.refresh();
    }

    pub fn hide_prefs(&mut self) {
        if !self.prefs_shown {
            return;
        }
        self.prefs_shown = false;
        self.prefs.shown = false;
        self.st.panel = 0;
        // Settings has said it. The pill doesn't say it again.
        self.st.hint.clear();
        if let Some(l) = &self.prefs.layer {
            let _ = l.appear(&self.gfx, &self.theme, false, self.prefs.scale());
        }
        unsafe {
            SetTimer(Some(self.host), T_HIDE_PREFS, if self.theme.reduced_motion { 1 } else { self.prefs.layer.as_ref().map_or(1, |l| l.hide_ms()) }, None);
            if GetForegroundWindow() == self.prefs.hwnd && IsWindow(Some(self.back)).as_bool() {
                let _ = SetForegroundWindow(self.back);
            }
        }
        if std::mem::take(&mut self.st.setup) {
            self.cancel_login();
            // Setup can wait. The pill says what is missing when it matters.
            self.present_pill();
        }
        self.refresh();
        self.dump_hits();
    }

    fn monitor_key(&self) -> (String, RECT) {
        let wa = self.work_area();
        (format!("{},{},{},{}", wa.left, wa.top, wa.right, wa.bottom), wa)
    }

    fn drop_pill(&mut self,reset:bool){
        self.pill.whole();
        let (id,wa)=self.monitor_key();
        let key=format!("pill.{id}");
        let r=self.pill.rect();
        let (w,h)=(r.right-r.left,r.bottom-r.top);
        self.settings.composer_at.retain(|e|e.0!=key);
        if !reset {
            let scale=self.pill.scale();
            let margin=(8.*scale).round() as i32; // 16px shadow minus 8px visible inset
            let snap=|v:i32,lo:i32,hi:i32| {
                let range=(28.*scale).round() as i32;
                if v<=lo+range {lo} else if v>=hi-range {hi} else {v}
            };
            let x=snap(r.left,wa.left-margin,wa.right-w+margin);
            let y=snap(r.top,wa.top-margin,wa.bottom-h+margin);
            self.settings.composer_at.push((key,x-(wa.left+wa.right-w)/2,y-wa.top));
        }
        let (x,y)=self.pill_origin(w,h,wa);
        if !self.theme.reduced_motion && (x,y)!=(r.left,r.top)
            {
            crate::frames::want(self.host);
            self.dock=Some((now(),r,x,y));
        } else {
            self.pill.place(x,y,w,h,false);
            // It rests here, so the still window under it is laid out anew around this place.
            self.draw_pill();
            self.trim_pill();
        }
        self.settings.save();
        self.dump_hits();
    }

    /// Puts the pill back at the top of the screen.
    fn reset_pill(&mut self) {
        if self.pill_visible {
            self.drop_pill(true);
        } else {
            self.settings.composer_at.retain(|e| !e.0.starts_with("pill."));
            self.settings.save();
        }
    }

    fn blink(&mut self) {
        self.caret_on = true;
        self.caret_blinks = 0;
        unsafe {
            let t = GetCaretBlinkTime();
            if t != u32::MAX && !self.theme.reduced_motion {
                SetTimer(Some(self.host), T_CARET, t.max(300), None);
            }
        }
    }

    fn draw_prefs(&mut self) {
        if !self.prefs_shown {
            return;
        }
        let wa = if self.prefs.shown { area_of(self.prefs.hwnd) } else { self.work_area() };
        let s = panel::fit(self.prefs.scale(), wa.right - wa.left, wa.bottom - wa.top, self.st.setup);
        let height = panel::HEIGHT.min((wa.bottom - wa.top) as f32 / s - 64.);
        if !self.st.setup {
            if let Some(hit) = self.prefs.focused().and_then(|a| self.prefs.hits.iter().find(|h| h.act == a)) {
                if !hit.act.header() {
                    let top = hit.r.top / s - 32.;
                    let bottom = hit.r.bottom / s - 32.;
                    self.panel_scroll += (top - panel::HEADER - 3.).min(0.) + (bottom - height + 7.).max(0.);
                }
            }
        }
        self.panel_scroll = self.panel_scroll.clamp(0., panel::HEIGHT - height);
        let dw = self.gfx.dwrite.clone();
        let (voice_action,voice_title) = if self.st.panel != 2 { (909,"") }
            else if crate::speaker::profile().exists() { (908,"Forget") }
            else if crate::speaker::installed() { (907,"Learn voice") } else { (909,"Get pack") };
        let shortcut=format!("{}    ·    {}",if !self.hotkeys.0 {"Click the pill to type"} else if self.fallback {"Ctrl+Alt+F to type"} else {"Ctrl+Alt+→ to type"},if self.hotkeys.1 {"Ctrl+Alt+. to talk"} else {"Start calls from the pill"});
        let look = panel::Look { height, scroll: self.panel_scroll, st: &self.st, can_restart: !self.engaged(), ais: &self.ais, nook_available: self.nook_available(), settings:&self.settings, training:self.training, voice_action,voice_title,shortcut:&shortcut, th: &self.theme,
            hover: self.prefs.hover, pressed: self.prefs.pressed, focus: self.prefs.focused() };
        let measure = Painter { dc: None, dw: &dw, s };
        let stage = self.stage();
        let first = if self.st.setup { Some(crate::setup::Look { stage: &stage, th: &self.theme, at: self.demo_at(), t: self.st.transition, shortcut: &shortcut,
            choice: self.setup_choice(), device_code: self.first_run.device_code.as_deref(), claude: self.st.who() == "claude", hover: self.prefs.hover, pressed: self.prefs.pressed, focus: self.prefs.focused() }) } else { None };
        let paint = |p: &Painter, x: f32, y: f32, hits: &mut Vec<ui::Hit>| match &first {
            Some(l) => crate::setup::draw(p, l, x, y, hits),
            None => panel::draw(p, &look, x, y, hits),
        };
        let (sw, sh) = paint(&measure, 0.0, 0.0, &mut vec![]);
        let margin = (32.0 * s) as i32;
        let radius = panel::RADIUS * s;
        let Some(layer) = self.prefs.layer.as_mut() else { return };
        let old = (layer.w, layer.h);
        let _ = layer.shape(&self.gfx, &self.theme, crate::gfx::Spot { w: sw.ceil() as i32, h: sh.ceil() as i32, radius, margin, at: (0, 0), canvas: None }, s, None);
        let (w, h) = (layer.w, layer.h);
        let mut hits = vec![];
        let _ = layer.draw(|dc| {
            let p = Painter { dc: Some(dc), dw: &dw, s };
            paint(&p, margin as f32, margin as f32, &mut hits);
        });
        self.prefs.body_clip = (!self.st.setup && height < panel::HEIGHT).then_some(
            ((panel::HEADER + 32.) * s, (height + 28.) * s)
        );
        self.prefs.set_hits(hits);
        if old != (w, h) && self.prefs.shown {
            let r = self.prefs.rect();
            let wa = area_of(self.prefs.hwnd);
            let (x, y) = within(wa, (r.left + r.right - w) / 2, (r.top + r.bottom - h) / 2, w, h);
            self.prefs.place(x, y, w, h, false);
        }
        if !self.first_run.frame { self.dump_hits(); }
    }

    /// With FLICK_TEST_HITS set, writes where each control is, so CI can click it.
    fn dump_hits(&self) {
        if std::env::var("FLICK_TEST_HITS").is_err() {
            return;
        }
        let list = |w: &Win, shown: bool| -> Vec<serde_json::Value> {
            if !shown {
                return vec![];
            }
            let r = w.rect();
            w.hits.iter().filter(|h| h.enabled).map(|h| serde_json::json!({"act": format!("{:?}", h.act), "x": r.left + ((h.r.left + h.r.right) / 2.0) as i32, "y": r.top + ((h.r.top + h.r.bottom) / 2.0) as i32})).collect()
        };
        let size = self.pill.layer.as_ref().map_or((0, 0), |l| (l.w - 2 * l.margin, l.h - 2 * l.margin));
        // The shape alone, without the room for its shadow, for comparing with what is on the screen.
        let (r, m) = (self.pill.rect(), self.pill.layer.as_ref().map_or(0, |l| l.margin));
        let v = serde_json::json!({"box": [r.left + m, r.top + m, r.right - m, r.bottom - m], "pill": list(&self.pill, self.pill_visible), "settings": list(&self.prefs, self.prefs_shown), "focus": self.prefs.focused().map(|a|format!("{:?}", a)), "phase": self.st.phase(), "stage": if self.prefs_shown && self.st.setup { format!("{:?}", self.stage()) } else { String::new() },
            "captions": self.settings.show_words, "title": self.st.pill_title(), "detail": self.st.pill_note(), "given": self.st.attachment, "over": self.st.over, "words": self.st.words(), "question": self.st.access.as_ref().map(|a| a.message.clone()), "draft": self.ed.string(), "visible": self.pill_visible, "typing": self.st.typing(), "width": size.0, "height": size.1,
            "row": self.row_hits(), "flicks": self.kin.len() + 1, "place": self.place + 1, "notes": self.marks.hits(), "note": self.marks.open()});
        // Only the checks read this. One that is reading it just now holds it for a moment.
        let (to, text) = (util::local_dir().join("hits.json"), v.to_string());
        for _ in 0..5 { if std::fs::write(&to, &text).is_ok() { break; } std::thread::sleep(std::time::Duration::from_millis(1)); }
    }

    fn new_chat(&mut self) {
        self.st.recent_speech = None;
        self.ed.voice_draft = None;
        self.lately = None;
        self.history.clear();
        self.st.answer.clear();
        self.st.question.clear();
        self.st.outcome.clear();
        self.st.reply.clear();
        self.st.failed = false;
    }

    /// Takes along what the person handed over. It is read while they type.
    fn give(&mut self, more: Vec<Given>) {
        if more.is_empty() { return; }
        self.st.hint.clear();
        self.given.extend(more);
        if self.given.len() > crate::given::MOST {
            self.given.truncate(crate::given::MOST);
            self.st.hint = format!("Only {} things fit at once. The rest were left out.", crate::given::MOST);
        }
        self.st.attachment = crate::given::title(&self.given);
        self.st.attached = if let [one] = &self.given[..] { one.sign() } else { '\u{E8A5}' };
        self.st.inline = self.st.underway();
        self.drop_early();
    }

    fn add_clipboard(&mut self) {
        let here = unsafe { windows::Win32::System::Ole::OleGetClipboard() }.map(|d| crate::given::taken(&d)).unwrap_or_default();
        if here.is_empty() { self.st.hint = "The clipboard has nothing Flick can use.".into(); }
        self.give(here);
    }

    /// Something is being dragged over the pill, or was let go there.
    fn handed(&mut self, what: crate::given::What) {
        use crate::given::What;
        let over = matches!(what, What::Over);
        if self.st.setup || self.st.pending { return; }
        if over { self.present_pill(); }
        self.st.over = over;
        if let What::Here(things) = what {
            if things.is_empty() { self.st.hint = "Flick can't use that. Try a file, a picture or some text.".into(); }
            self.give(things);
            self.begin_typing();
        }
        self.refresh();
    }

    // ---------------------------------------------------------------- input

    fn window(&mut self, hwnd: HWND, msg: u32, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
        if matches!(msg, WM_GETOBJECT | ui::reader::REQUEST) {
            let prefs = hwnd == self.prefs.hwnd;
            let pill = hwnd == self.pill.hwnd;
            let win = if prefs { &mut self.prefs } else if pill { &mut self.pill } else { &mut self.beside_pill(hwnd)?.win };
            if msg == WM_GETOBJECT { return win.read(wp, lp); }
            if unsafe { IsWindowVisible(hwnd).as_bool() } {
                if let Some(a) = win.requested(wp.0 as i32) {
                    if lp.0 != 0 {
                        self.act(a);
                    } else if prefs {
                        self.prefs.focus_action(a);
                        self.draw_prefs();
                    } else if pill {
                        self.take_keys();
                        self.pill.focus_action(a);
                        self.draw_pill();
                    }
                }
            }
            return Some(LRESULT(0));
        }
        if msg == WM_NOTIFY && lp.0 != 0 && hwnd != self.prefs.hwnd {
            use windows::Win32::UI::Controls::{NMHDR, TTN_SHOW};
            let header = unsafe { &*(lp.0 as *const NMHDR) };
            if header.code == TTN_SHOW {
                // The same rule applies to the + and to the other Flicks in this row.
                let wa = self.pill_area();
                let r = self.pill.rect();
                let mut tip = RECT::default();
                unsafe {
                    let _ = GetWindowRect(header.hwndFrom, &mut tip);
                    let (w, h) = (tip.right - tip.left, tip.bottom - tip.top);
                    let y = if r.top - h >= wa.top { r.top - h } else { r.bottom };
                    let (x,y) = within(wa, tip.left, y, w, h);
                    let _ = SetWindowPos(header.hwndFrom, None, x, y, 0, 0, SWP_NOACTIVATE | SWP_NOSIZE | SWP_NOZORDER);
                }
                return Some(LRESULT(1));
            }
        }
        if let Some(note)=self.note.as_ref().filter(|n|n.hwnd==hwnd){
            if msg==WM_NCHITTEST {
                let r=note.rect();
                let (x,y)=xy(lp);
                let s=note.scale();
                let close=x>=r.right as f32-64.*s && y<=r.top as f32+62.*s;
                return Some(LRESULT(if close {HTCLIENT} else {HTCAPTION} as isize));
            }
            if matches!(msg,WM_LBUTTONUP|WM_CLOSE){ self.dismiss_note(); return Some(LRESULT(0)); }
            return None;
        }
        if self.marks.owns(hwnd) { return self.mark_window(hwnd, msg, lp); }
        if self.beside_pill(hwnd).is_some() { return self.side_window(hwnd, msg, lp); }
        let is_prefs = hwnd == self.prefs.hwnd;
        if !is_prefs && hwnd != self.pill.hwnd {
            return None;
        }
        // The pill sits on a larger canvas. From here on, points count from the pill's own corner.
        let lp = if !is_prefs && matches!(msg, WM_MOUSEMOVE | WM_LBUTTONDOWN | WM_LBUTTONDBLCLK | WM_LBUTTONUP | WM_RBUTTONDOWN | WM_RBUTTONUP) {
            let ((x, y), (ox, oy)) = (xy(lp), self.pill.inset());
            LPARAM((((y as i32 - oy) as u16 as isize) << 16) | (x as i32 - ox) as u16 as isize)
        } else { lp };
        match msg {
            // The pill never takes the keyboard by being clicked, only by being typed in.
            WM_MOUSEACTIVATE if !is_prefs => Some(LRESULT(MA_NOACTIVATE as isize)),
            WM_NCHITTEST => {
                let win = if is_prefs { &self.prefs } else { &self.pill };
                let pt = win.from_screen((lp.0 & 0xFFFF) as i16 as i32, ((lp.0 >> 16) & 0xFFFF) as i16 as i32);
                let inside = win.layer.as_ref().is_some_and(|l| {
                    let m = l.margin;
                    pt.x >= m && pt.y >= m && pt.x < l.w - m && pt.y < l.h - m
                });
                Some(LRESULT(if inside { HTCLIENT as isize } else { HTTRANSPARENT as isize }))
            }
            WM_SETCURSOR => {
                let win = if is_prefs { &self.prefs } else { &self.pill };
                let mut p = POINT::default();
                unsafe {
                    let _ = GetCursorPos(&mut p);
                }
                let p = win.from_screen(p.x, p.y);
                let cursor = match win.at(p.x as f32, p.y as f32).map(|h| h.act) {
                    Some(Act::Field) => IDC_IBEAM,
                    Some(Act::Grip) => IDC_SIZEALL,
                    Some(Act::Body | Act::Composer) | None => IDC_ARROW,
                    _ => IDC_HAND,
                };
                unsafe {
                    SetCursor(LoadCursorW(None, cursor).ok());
                }
                Some(LRESULT(1))
            }
            WM_MOUSEMOVE => {
                let (x, y) = xy(lp);
                unsafe {
                    let mut tme = TRACKMOUSEEVENT { cbSize: std::mem::size_of::<TRACKMOUSEEVENT>() as u32, dwFlags: TME_LEAVE, hwndTrack: hwnd, dwHoverTime: 0 };
                    let _ = TrackMouseEvent(&mut tme);
                }
                if !is_prefs && !self.pill_over {
                    let was = self.small();
                    self.pill_over = true;
                    self.sync_escape();
                    self.point_at_row(true);
                    self.draw_pill();
                    if was { return Some(LRESULT(0)); }
                }
                if let Some((ox, oy)) = self.pill_press {
                    // Only the parts that aren't controls get here, and only a real drag moves them.
                    let slack = if self.press.as_ref().is_some_and(|p| p.0 == Act::Grip) { 2.0 } else { 6.0 };
                    if (x - ox as f32).hypot(y - oy as f32) < slack * self.pill.scale() {
                        return Some(LRESULT(0));
                    }
                    self.drag = self.pill_press.take();
                    self.pill.whole();
                    self.pill.pressed = None;
                    self.press = None;
                }
                if let Some((ox, oy)) = self.drag {
                    let mut p = POINT::default();
                    unsafe {
                        let _ = GetCursorPos(&mut p);
                    }
                    let win = if is_prefs { &mut self.prefs } else { &mut self.pill };
                    let r = win.rect();
                    win.place(p.x - ox, p.y - oy, r.right - r.left, r.bottom - r.top, false);
                    if !is_prefs { self.place_row(false); }
                    return Some(LRESULT(0));
                }
                if is_prefs {
                    if self.prefs.track(x, y) {
                        self.draw_prefs();
                    }
                } else if self.selecting {
                    if let Some(i) = self.field_index(x, y) {
                        self.ed.move_to(i, true);
                        self.draw_pill();
                    }
                } else if self.pill.track(x, y) {
                    self.draw_pill();
                }
                Some(LRESULT(0))
            }
            WM_CAPTURECHANGED => {
                self.pill_press = None;
                if self.drag.take().is_some() && !is_prefs { self.drop_pill(false); }
                self.selecting = false;
                self.press = None;
                let win = if is_prefs { &mut self.prefs } else { &mut self.pill };
                if win.pressed.take().is_some() {
                    if is_prefs { self.draw_prefs(); } else { self.draw_pill(); }
                }
                None
            }
            WM_MOUSELEAVE => {
                if is_prefs {
                    if self.prefs.hover.take().is_some() {
                        self.draw_prefs();
                    }
                } else {
                    self.pill_over = false;
                    self.sync_escape();
                    self.point_at_row(false);
                    self.pill.hover = None;
                    self.draw_pill();
                }
                Some(LRESULT(0))
            }
            WM_LBUTTONDOWN | WM_LBUTTONDBLCLK => {
                let (x, y) = xy(lp);
                let empty = self.ed.text.is_empty();
                let win = if is_prefs { &mut self.prefs } else { &mut self.pill };
                let hit = win.at(x, y).filter(|h| h.enabled).map(|h| (h.act, h.r));
                let act = hit.map(|h| h.0);
                win.pressed = act;
                win.keyboard = false;
                self.press = hit.map(|(a, r)| (a, r, self.st.access.as_ref().map(|a| a.key.clone())));
                unsafe {
                    SetCapture(hwnd);
                }
                if is_prefs {
                    if act.is_none() && y < self.prefs.layer.as_ref().map_or(0, |l| l.margin) as f32 + 66.0 * self.prefs.scale() {
                        // The title moves the box.
                        self.drag = Some((x as i32, y as i32));
                    }
                    self.draw_prefs();
                    return Some(LRESULT(0));
                }
                self.dock = None;
                let twice = msg == WM_LBUTTONDBLCLK;
                match act {
                    Some(Act::Grip) if twice => {
                        self.press = None;
                        self.pill.pressed = None;
                        self.drop_pill(true);
                    }
                    Some(Act::Field) if !empty => {
                        if self.writing() { self.blink(); } else { self.begin_typing(); }
                        if let Some(i) = self.field_index(x, y) {
                            if twice {
                                let (a, b) = self.ed.word_at(i);
                                self.ed.move_to(a, false);
                                self.ed.move_to(b, true);
                            } else {
                                self.ed.move_to(i, key_down(VK_SHIFT));
                                self.selecting = true;
                            }
                        }
                    }
                    Some(a) if a.moves(empty) => self.pill_press = Some((x as i32, y as i32)),
                    _ => {}
                }
                self.draw_pill();
                Some(LRESULT(0))
            }
            WM_LBUTTONUP => {
                let (x, y) = xy(lp);
                let moved = self.drag.take().is_some();
                let press = self.press.take();
                self.pill_press = None;
                self.selecting = false;
                unsafe {
                    let _ = ReleaseCapture();
                }
                let win = if is_prefs { &mut self.prefs } else { &mut self.pill };
                win.pressed = None;
                if moved {
                    if is_prefs { self.dump_hits(); } else { self.drop_pill(false); }
                    return Some(LRESULT(0));
                }
                // One press, one action: a hand that drifts a little still presses the button it
                // went down on, even if the row changed under it. A button that is gone, or an
                // approval for a different step than the one that was showing, does nothing.
                let slack = 10.0 * win.scale();
                let fire = press.filter(|(a, r, key)| {
                    x >= r.left - slack && x < r.right + slack && y >= r.top - slack && y < r.bottom + slack
                        && win.hits.iter().any(|h| h.enabled && h.act == *a)
                        && (!matches!(a, Act::Allow | Act::Always | Act::Deny) || *key == self.st.access.as_ref().map(|a| a.key.clone()))
                });
                match fire {
                    Some((a, ..)) => self.act(a),
                    None if is_prefs => self.draw_prefs(),
                    None => self.draw_pill(),
                }
                Some(LRESULT(0))
            }
            WM_RBUTTONUP if !is_prefs => {
                self.more_menu();
                Some(LRESULT(0))
            }
            WM_MOUSEWHEEL if is_prefs && self.prefs.body_clip.is_some() => {
                self.prefs.keyboard = false;
                self.prefs.hover = None;
                self.panel_scroll -= ((wp.0 >> 16) & 0xFFFF) as i16 as f32 / 120. * 54.;
                self.draw_prefs();
                Some(LRESULT(0))
            }
            WM_MOUSEWHEEL if !is_prefs => {
                let delta = ((wp.0 >> 16) & 0xFFFF) as i16 as f32 / 120.0 * 40.0 * self.pill.scale();
                let p = self.pill.from_screen((lp.0 & 0xFFFF) as i16 as i32, ((lp.0 >> 16) & 0xFFFF) as i16 as i32);
                // Drawing keeps both within what there is to show.
                match self.pill.at(p.x as f32, p.y as f32).map(|h| h.act) {
                    Some(Act::Body) => self.reply_scroll -= delta,
                    _ => {
                        let max = (self.field.content_h - self.field.h).max(0.0);
                        self.scroll = (self.scroll - delta).clamp(0.0, max);
                    }
                }
                self.draw_pill();
                Some(LRESULT(0))
            }
            WM_ACTIVATE => {
                let on = (wp.0 & 0xFFFF) as u32 != WA_INACTIVE;
                if is_prefs {
                    self.draw_prefs();
                } else {
                    // Looking elsewhere leaves the pill, the draft and the row as they are.
                    if !on {
                        self.pill.keyboard = false;
                        self.pill.focus = None;
                        self.pill.tips(!self.st.working());
                        self.activatable(false);
                        unsafe {
                            let _ = KillTimer(Some(self.host), T_CARET);
                            let _ = DestroyCaret();
                        }
                    }
                    self.draw_pill();
                }
                self.sync_escape();
                Some(LRESULT(0))
            }
            WM_CLOSE => {
                if is_prefs { self.hide_prefs() } else { self.hide_pill() }
                Some(LRESULT(0))
            }
            WM_IME_STARTCOMPOSITION if !is_prefs => {
                self.place_ime();
                None
            }
            WM_CHAR if !is_prefs => {
                if wp.0 == 32 && self.pill.focused().is_some() { return Some(LRESULT(0)); }
                let c = wp.0 as u32;
                if c >= 0x20 && c != 0x7F && !self.st.pending {
                    // Surrogate pairs arrive as two WM_CHARs.
                    static mut HIGH: u16 = 0;
                    let u = c as u16;
                    unsafe {
                        if (0xD800..0xDC00).contains(&u) {
                            HIGH = u;
                            return Some(LRESULT(0));
                        }
                        let s = if (0xDC00..0xE000).contains(&u) && HIGH != 0 { String::from_utf16_lossy(&[HIGH, u]) } else { String::from_utf16_lossy(&[u]) };
                        HIGH = 0;
                        self.ed.insert(&s);
                    }
                    self.typed();
                }
                Some(LRESULT(0))
            }
            WM_KEYDOWN | WM_SYSKEYDOWN if is_prefs => {
                let vk = VIRTUAL_KEY(wp.0 as u16);
                match vk {
                    VK_ESCAPE => self.hide_prefs(),
                    _ if vk.0 as u8 == b'W' && key_down(VK_CONTROL) => self.hide_prefs(),
                    VK_TAB => self.prefs.tab(key_down(VK_SHIFT)),
                    VK_UP | VK_LEFT => self.prefs.focus_step(-1),
                    VK_DOWN | VK_RIGHT => self.prefs.focus_step(1),
                    VK_HOME => self.prefs.focus_edge(false),
                    VK_END => self.prefs.focus_edge(true),
                    VK_RETURN | VK_SPACE => if let Some(a)=self.prefs.focused(){self.act(a)} else if self.st.setup && vk==VK_RETURN {self.act(if self.st.ready {Act::SetupDone} else {Act::SetupAgent})},
                    _ => return None,
                }
                self.draw_prefs();
                Some(LRESULT(0))
            }
            WM_KEYDOWN | WM_SYSKEYDOWN => {
                let vk = VIRTUAL_KEY(wp.0 as u16);
                let ctrl = key_down(VK_CONTROL);
                let shift = key_down(VK_SHIFT);
                let mut edited = true;
                match vk {
                    VK_ESCAPE => {
                        if self.pill.keyboard {
                            self.pill.keyboard = false;
                            self.pill.focus = None;
                        } else {
                            self.close();
                        }
                        edited = false;
                    }
                    VK_RETURN if !shift => {
                        if let Some(a) = self.pill.focused() {
                            self.act(a);
                        } else if self.st.access.is_none() {
                            // Finishing a sentence must never answer a prompt that just appeared.
                            self.submit();
                        }
                        edited = false;
                    }
                    VK_RETURN => self.ed.insert("\n"),
                    VK_TAB => {
                        // Reveal the same controls as a hover before looking up the first Tab target.
                        if !self.pill.keyboard {
                            self.pill.keyboard = true;
                            self.pill.focus = None;
                            self.draw_pill();
                        }
                        self.pill.tab(shift);
                        edited = false;
                    }
                    VK_SPACE if self.pill.focused().is_some() => {
                        let a = self.pill.focused().unwrap();
                        self.act(a);
                        return Some(LRESULT(0));
                    }
                    VK_APPS => {
                        self.more_menu();
                        return Some(LRESULT(0));
                    }
                    VK_F10 if shift => {
                        self.more_menu();
                        return Some(LRESULT(0));
                    }
                    VK_BACK => self.ed.backspace(ctrl),
                    VK_DELETE => self.ed.delete(ctrl),
                    VK_LEFT => self.ed.left(ctrl, shift),
                    VK_RIGHT => self.ed.right(ctrl, shift),
                    VK_HOME => self.ed.home(ctrl, shift),
                    VK_END => self.ed.end(ctrl, shift),
                    VK_UP | VK_DOWN => {
                        let dy = if vk == VK_UP { -self.field.line } else { self.field.line };
                        let (cx, cy) = self.field.caret;
                        if let Some(i) = self.field_index(cx, cy + self.field.line / 2.0 + dy) {
                            self.ed.move_to(i, shift);
                        }
                    }
                    VK_OEM_COMMA if ctrl => {
                        self.show_prefs();
                        self.pin_once();
                        return Some(LRESULT(0));
                    }
                    _ if ctrl => match vk.0 as u8 {
                        b'N' => {
                            if !self.st.busy { self.new_chat(); }
                            edited = false;
                        }
                        b'T' => {
                            self.add_flick();
                            return Some(LRESULT(0));
                        }
                        b'W' => {
                            self.close_flick(self.place);
                            return Some(LRESULT(0));
                        }
                        n @ b'1'..=b'5' => {
                            self.turn_to((n - b'1') as usize);
                            return Some(LRESULT(0));
                        }
                        b'A' => self.ed.select_all(),
                        b'C' => {
                            set_clipboard(&self.ed.selected());
                            edited = false;
                        }
                        b'X' => {
                            set_clipboard(&self.ed.selected());
                            self.ed.delete(false);
                        }
                        b'V' => {
                            match clipboard_text() {
                                Some(t) => self.ed.insert(&t),
                                // Files or a picture, which go along with the words.
                                None => self.add_clipboard(),
                            }
                        }
                        b'Z' if shift => self.ed.redo(),
                        b'Z' => self.ed.undo(),
                        b'Y' => self.ed.redo(),
                        _ => return None,
                    },
                    _ => return None,
                }
                if edited {
                    self.typed();
                } else {
                    self.draw_pill();
                }
                Some(LRESULT(0))
            }
            WM_DPICHANGED => {
                if is_prefs {
                    self.draw_prefs();
                } else {
                    self.draw_pill();
                }
                Some(LRESULT(0))
            }
            _ => None,
        }
    }

    fn typed(&mut self) {
        self.pill.tips(false);
        if self.ed.text.is_empty() { self.ed.voice_draft = None; }
        self.st.draft = self.ed.string();
        if !self.ed.text.is_empty() { self.look_ahead(); }
        if self.st.underway() && self.st.access.is_none() {
            self.st.inline = true;
        }
        self.pill.keyboard = false;
        self.pill.focus = None;
        self.blink();
        self.draw_pill();
        self.nook.push(&self.st);
    }

    fn field_index(&self, x: f32, y: f32) -> Option<usize> {
        let l = self.field.layout.as_ref()?;
        let (mut trailing, mut inside) = (windows::core::BOOL(0), windows::core::BOOL(0));
        let mut m = windows::Win32::Graphics::DirectWrite::DWRITE_HIT_TEST_METRICS::default();
        unsafe {
            l.HitTestPoint(x - self.field.x, y - self.field.y + self.scroll, &mut trailing, &mut inside, &mut m).ok()?;
        }
        let i = m.textPosition as usize + if trailing.as_bool() { m.length as usize } else { 0 };
        Some(i.min(self.ed.text.len()))
    }

    fn act(&mut self, a: Act) {
        match a {
            Act::Allow => self.answer_access(true, false),
            Act::Always => self.answer_access(true, true),
            Act::Deny => self.answer_access(false, false),
            Act::Talk => self.talk(),
            Act::Mute => self.set_muted(!self.st.muted),
            Act::EndCall => self.end_call(),
            Act::Pause => self.pause_work(),
            Act::Resume => self.resume_work(),
            Act::CarryOn => self.carry_on(),
            Act::Discard => {
                self.st.paused = false;
                self.st.shelf.clear();
                self.st.checkpoint.clear();
                self.st.outcome.clear();
                self.st.answer.clear();
            }
            Act::Stop => self.stop(),
            Act::TypeMessage | Act::Composer | Act::Field => self.begin_typing(),
            Act::Close => self.close(),
            Act::Menu => self.more_menu(),
            Act::Fold => {
                self.st.folded = self.st.reading();
                self.st.seen = false;
                if !self.st.folded { self.time_reply(); }
                self.reply_scroll = 0.0;
            }
            Act::Add => self.add_menu(),
            Act::Detach => {
                self.take_given();
            }
            Act::MoveBehind => {
                if self.st.busy && !self.st.background {
                    self.st.background = true;
                    self.send(Command::Background);
                    self.give_keys_back();
                    self.refresh();
                }
            }
            Act::Background => self.st.background_next = !self.st.background_next,
            Act::ClearHint if !self.st.call && !self.st.mic_warning.is_empty() => self.st.mic_warning.clear(),
            Act::ClearHint => { self.st.hint.clear(); self.unsent = None; }
            Act::Setup => {
                self.st.setup = true;
                self.show_prefs();
            }
            Act::NewRoutine => {
                self.compose("Save shortcut called ");
                self.st.hint = "For example, Morning to open Notepad and open YouTube. Or say “save that as a shortcut” after a task".into();
            }
            Act::NewNote => self.compose("Remember that "),
            Act::ViewNote(i) => {
                if let Some(note) = self.settings.memories.get(i).cloned() {
                    self.show_note(&note);
                } else if self.ed.text.is_empty() {
                    if let Some(r) = self.settings.routines.get(i - self.settings.memories.len()).map(|r| r.command()) {
                        self.compose(&r);
                    }
                }
            }
            Act::ForgetNote(i) => {
                let entries=self.settings.library();
                if i<entries.len() && crate::install::ask("Forget this item?", &entries[i], "Forget", "Cancel") {
                    if i<self.settings.memories.len(){self.settings.memories.remove(i);}else{self.settings.routines.remove(i-self.settings.memories.len());}
                    self.st.library_page=self.st.library_page.min(entries.len().saturating_sub(2)/5);
                    self.settings.save();
                    self.st.hint.clear();
                }
            }
            Act::Page(10) => { self.st.library_page=self.st.library_page.saturating_sub(1);self.animate_panel(None); }
            Act::Page(11) => { self.st.library_page+=1;self.animate_panel(None); }
            Act::SetupDone => self.finish_setup(),
            Act::SetupAgent => self.setup_next(),
            Act::Try(i) => {
                self.finish_setup();
                if i == 2 { return self.talk(); }
                self.ed.set(crate::setup::TRY[(i as usize).min(1)]);
                return self.submit();
            }
            Act::Send => self.submit(),
            Act::Page(i) => {
                self.st.old_page = self.st.panel;
                self.st.panel = i;
                self.st.library_page = 0;
                let keyboard = self.prefs.keyboard;
                self.animate_panel(None);
                if keyboard { self.prefs.focus_action(Act::Page(i)); }
            }
            Act::Back => self.hide_prefs(),
            Act::Option(id) => {
                self.animate_panel(Some(a));
                if id <= 7 { self.call_choice(id); }
                else if id==201 && self.st.fast {self.engine_choice(200);}
                else {
                    self.engine_choice(id);
                }
            }
            Act::Room => {
                let id=self.popup(self.prefs.hwnd,Some(a),&[(1,"Quiet".into(),self.st.room=="quiet",true),(2,"Normal".into(),self.st.room=="normal",true),(3,"Noisy".into(),self.st.room=="noisy",true)]);
                self.call_choice(id);
            }
            Act::Model | Act::Effort => {
                // The menu shows what is known. What has changed since is there the next time.
                if a == Act::Model { self.look_for_ais(0); }
                let section=if a==Act::Model {"Model/"} else {"Thinking/"};
                let items:Vec<_>=self.engine_items().into_iter().filter_map(|(id,t,c,e)|Some((id,t.strip_prefix(section)?.to_string(),c,e))).collect();
                let id=self.popup(self.prefs.hwnd,Some(a),&items);
                self.engine_choice(id);
            }
            Act::Next => {
                if !self.st.queue.is_empty() && self.ed.text.is_empty() {
                    let n = self.st.queue.remove(0);
                    self.ed.set(&n);
                }
            }
            Act::Grip | Act::Body => {}
            Act::NewFlick | Act::Turn(_) | Act::HangUp(_) | Act::StopFlick(_) | Act::CloseFlick(_) => return self.row_act(a),
        }
        self.track();
        self.refresh();
    }

    // ---------------------------------------------------------------- menus

    /// A menu under the control it belongs to, or at the pointer. The app you were in gets the keyboard back when it
    /// closes.
    fn popup(&mut self, owner: HWND, from: Option<Act>, items: &[crate::menu::Item]) -> u32 {
        let win = if owner == self.prefs.hwnd { Some(&self.prefs) } else if owner == self.pill.hwnd { Some(&self.pill) } else { None };
        let at = win.zip(from).and_then(|(w, a)| {
            let (o, h) = (w.rect(), w.hits.iter().find(|h| h.act == a)?);
            Some(RECT { left: o.left + h.r.left as i32, top: o.top + h.r.top as i32, right: o.left + h.r.right as i32, bottom: o.top + h.r.bottom as i32 })
        });
        let scale = win.unwrap_or(&self.pill).scale();
        // Escape has to reach the menu.
        self.pill_over = false;
        self.sync_escape();
        unsafe {
            let before = GetForegroundWindow();
            let _ = SetForegroundWindow(owner);
            let id = crate::menu::show(owner, at, items, &self.theme, &self.gfx, scale);
            if before != owner && GetForegroundWindow() == owner && IsWindow(Some(before)).as_bool() {
                let _ = SetForegroundWindow(before);
            }
            id
        }
    }

    /// Every model of the other AIs, in the order the menu shows them.
    fn ai_models(&self) -> impl Iterator<Item = (&crate::providers::Found, &crate::providers::Model)> {
        self.ais.iter().filter(|f| f.id != "codex" && (f.id == "claude" || f.state == crate::providers::State::Ready)).flat_map(|f| f.models.iter().take(400).map(move |m| (f, m)))
    }

    /// Starting some of them is the only way to know what they offer, so this happens away from everything else.
    fn look_for_ais(&mut self, wait: u64) {
        if self.looked.is_some_and(|at| wait > 0 || at.elapsed().as_secs() < 60) { return; }
        self.looked = Some(Instant::now());
        let url = if self.settings.own_server.is_empty() { self.settings.server_url.clone() } else { self.settings.own_server.clone() };
        util::spawn("ais", move || {
            std::thread::sleep(std::time::Duration::from_secs(wait));
            let list = match std::env::var("FLICK_FAKE_AIS") {
                Ok(list) if std::env::var_os("FLICK_FAKE_AGENT").is_some() => serde_json::from_str(&list).unwrap_or_default(),
                _ => crate::providers::discover(&url),
            };
            post(AppEvent::Found(list));
        });
    }

    fn found(&mut self, list: Vec<crate::providers::Found>) {
        log(&format!("AIs here: {}", list.iter().map(|f| format!("{} {:?}", f.id, f.state)).collect::<Vec<_>>().join(", ")));
        self.ais = list;
        self.st.carry = self.carry_words();
        for k in 0..self.kin.len() { self.visit(k, |a| a.st.carry = a.carry_words()); }
        self.refresh();
        self.draw_prefs();
    }

    fn carry_words(&self) -> String {
        match &crate::providers::others(&self.ais, &self.st.who(), &self.st.server_url)[..] {
            [] => "Choose another AI".into(),
            [(one, _)] => format!("Carry on with {}", one.name),
            _ => "Carry on with…".into(),
        }
    }

    /// The request the allowance stopped goes on with another AI, which stays the one in use.
    fn carry_on(&mut self) {
        let list: Vec<_> = crate::providers::others(&self.ais, &self.st.who(), &self.st.server_url).into_iter().map(|(f, model)| (f.name.clone(), f.id.clone(), f.server_url.clone(), model)).collect();
        let pick = match list.len() {
            0 => { self.st.panel = 3; return self.show_prefs(); }
            1 => 0,
            _ => {
                let items: Vec<_> = list.iter().enumerate().map(|(i, f)| (i as u32 + 1, f.0.replace('/', "∕"), false, true)).collect();
                self.popup(self.pill.hwnd, Some(Act::CarryOn), &items).wrapping_sub(1) as usize
            }
        };
        let Some((name, provider, url, model)) = list.into_iter().nth(pick) else { return };
        log(&format!("carrying on with {provider}"));
        (self.st.provider, self.st.server_url, self.st.model) = (provider, url, model);
        // Changing who answers begins a new chat. What was asked and handed over goes along.
        let (question, given) = (self.st.question.clone(), self.lately.take());
        self.save_engine();
        self.st.question = question;
        self.st.answer = format!("Starting {name}…");
        self.lately = given.map(|(given, _)| (given, Instant::now()));
        self.st.carrying = self.agent.is_some();
    }

    fn engine_items(&self) -> Vec<(u32, String, bool, bool)> {
        let st = &self.st;
        let free = !st.busy && !st.call;
        let mut items = vec![(100, "Model/Automatic".to_string(), st.model.is_empty() && st.who() == "codex", free)];
        for (i, m) in st.offered.iter().take(96).enumerate() {
            items.push((101 + i as u32, format!("Model/{}", m.name), st.model == m.id, free));
        }
        let name = |t: &str| t.replace('/', "∕");
        for (i, (f, m)) in self.ai_models().enumerate() {
            let on = st.who() == f.id && st.server_url == f.server_url && st.model == m.id;
            items.push((AI + i as u32, format!("Model/{}/{}", name(&f.name), name(&m.name)), on, free && m.tools));
        }
        for f in self.ais.iter().filter(|f| f.id != "codex" && f.state == crate::providers::State::Ready && !f.detail.is_empty()) {
            items.push((0, format!("Model/{}/{}", name(&f.name), name(&f.detail)), false, false));
        }
        // One that is here but can't be used says why.
        for f in self.ais.iter().filter(|f| f.id != "codex" && f.state != crate::providers::State::Ready && !f.detail.is_empty() && (f.state != crate::providers::State::Missing || f.id == st.who())) {
            items.push((0, format!("Model/{}: {}", name(&f.name), name(&f.detail)), false, false));
        }
        if !st.model.is_empty() && !st.offered.iter().any(|m| m.id == st.model) && !self.ai_models().any(|(_, m)| m.id == st.model) {
            items.push((199, format!("Model/{}", settings::short_name(&st.model)), true, free));
        }
        // Another AI says which levels a model has. Codex takes them all.
        items.push((0, "Model/-".into(), false, true));
        items.push((420, "Model/Model server…".into(), false, free));
        let levels = self.ai_models().find(|(f, m)| st.who() == f.id && st.server_url == f.server_url && st.model == m.id).map(|(_, m)| m.efforts.clone());
        items.push((200, "Speed/Normal".into(), !st.fast, free));
        items.push((201, "Speed/Fast (uses more of your allowance)".into(), st.fast, free));
        for (i, n) in LEVEL_NAMES.iter().enumerate() {
            items.push((300 + i as u32, format!("Thinking/{n}"), st.effort == i, free && levels.as_ref().is_none_or(|l| l.iter().any(|l| l == settings::LEVELS[i]))));
        }
        items
    }

    /// The person gives the address of a model server, which is then the one in use.
    fn own_server(&mut self) {
        let old = self.settings.own_server.clone();
        self.pill_over = false;
        self.sync_escape();
        let Some((url, model)) = crate::provider_ui::ask(self.prefs.hwnd, &old) else { return };
        let used = self.st.who() == "server" && self.st.server_url == old;
        self.settings.own_server = url.clone();
        if !url.is_empty() {
            if !used || url != old { self.st.model = model; }
            self.st.provider = "server".into();
            self.st.server_url = url;
            // The key may be new even where the address isn't.
            self.engine.clear();
        } else if used {
            self.st.provider.clear();
            self.st.model.clear();
            self.st.server_url.clear();
        }
        self.save_engine();
        self.looked = None;
        self.look_for_ais(0);
    }

    fn engine_choice(&mut self, id: u32) {
        match id {
            420 => self.own_server(),
            100 => { self.st.provider.clear(); self.st.model.clear(); }
            AI.. => {
                let Some((provider, url, model)) = self.ai_models().nth((id - AI) as usize).map(|(f, m)| (f.id.clone(), f.server_url.clone(), m.id.clone())) else { return };
                self.st.provider = provider;
                self.st.server_url = url;
                self.st.model = model;
            }
            101..=196 => {
                if let Some(m) = self.st.offered.get((id - 101) as usize) {
                    self.st.provider = "codex".into();
                    self.st.model = m.id.clone();
                }
            }
            200 | 201 => {
                self.st.fast = id == 201;
                self.settings.fast = Some(self.st.fast);
            }
            300..=304 => self.st.effort = (id - 300) as usize,
            415 => {
                self.settings.pill_top = !self.settings.pill_top;
                self.settings.save();
                self.reset_pill();
            }
            416 => {
                self.settings.esc_stops = !self.settings.esc_stops;
                self.settings.save();
            }
            417 => {
                self.settings.automatic_updates = !self.settings.automatic_updates;
                self.settings.save();
                if self.settings.automatic_updates { crate::install::check_for_update(); }
            }
            418 if !self.engaged() => {
                if crate::install::finish_staged() { return self.engine_choice(903); }
                self.st.hint = "The update couldn’t start. Your current version is still running.".into();
            }
            419 => self.setup_retry_login(),
            423 => self.enter_login_code(),
            421 | 422 => {
                if id == 421 { self.settings.learn_words = !self.settings.learn_words; }
                else { self.settings.learned_words.clear(); }
                self.st.recent_speech = None;
                self.ed.voice_draft = None;
                for other in &mut self.kin {
                    other.st.recent_speech = None;
                    other.words().voice_draft = None;
                }
                self.settings.save();
            }
            406 if !self.st.call => {
                self.settings.offline=!self.settings.offline;
                self.settings.save();
            }
            400 => {
                self.settings.auto_access = !self.settings.auto_access;
                self.settings.save();
            }
            401 => {
                self.settings.approved.clear();
                self.settings.save();
            }
            403 => { self.new_chat(); self.st.hint.clear(); self.st.private = !self.st.private; }
            404 => {
                self.settings.nook_allowed = !self.settings.nook_allowed;
                if self.settings.nook_allowed {
                    self.nook.start(self.settings.nook_peer.clone());
                } else {
                    self.settings.nook_peer.clear();
                    self.nook.stop();
                    self.nook_attached = false;
                }
                self.settings.save();
            }
            405 => {
                self.settings.start_with_windows = !self.settings.start_with_windows;
                crate::install::set_autostart(self.settings.start_with_windows);
                self.settings.save();
            }
            407 if crate::cohere::supported() => {
                self.settings.sharp = !self.settings.sharp;
                self.settings.save();
                crate::cohere::ON.store(self.settings.sharp, std::sync::atomic::Ordering::Relaxed);
                if self.settings.sharp { crate::cohere::fetch(); }
            }
            408 => {
                // Asked for by name, so ask even if Windows' box was answered No before.
                self.st.hint = match crate::install::ask_to_pin() {
                    Ok(true) => { self.settings.taskbar_asked = true; self.settings.save(); "Press Yes when Windows asks. If it doesn’t ask, Flick is already there." }
                    _ => "Windows won’t pin it. Right-click Flick in Start, then choose Pin to taskbar.",
                }.into();
                self.draw_prefs();
            }
            907 if !self.training && !self.st.call => {
                self.training = true;
                self.st.hint = "Talk normally for seven seconds. Flick learns your voice on this PC and keeps no recording.".into();
                self.st.panel = 2;
                self.show_prefs();
                util::spawn("speaker-enroll", || post(AppEvent::Enrolled(crate::speaker::enroll())));
            }
            908 => {
                self.st.hint = if std::fs::remove_file(crate::speaker::profile()).is_ok() { "Flick has forgotten your voice." } else { "Couldn’t forget your voice. Try again." }.into();
                self.st.panel = 2;
                self.show_prefs();
            }
            909 => util::shell_open("https://github.com/SrihariPHS/Flick/blob/main/Windows/README.md#voice-filter"),
            910 => self.dismiss_note(),
            911 | 905 => {
                self.st.setup = false;
                self.st.panel = if id == 905 { 4 } else { 1 };
                self.st.library_page = 0;
                self.show_prefs();
                if id == 911 { self.pin_once(); }
            }
            904 => { self.st.setup = true; self.show_prefs(); }
            906 => { self.connect(); self.send(Command::CheckAccount); self.open(); }
            912 => {
                let current = if self.settings.pill_top { "At the top" } else { "Above the taskbar" };
                let picked = self.popup(self.prefs.hwnd, Some(Act::Option(912)), &[
                    (1, "Above the taskbar".into(), current == "Above the taskbar", true),
                    (2, "At the top".into(), current == "At the top", true),
                    (3, "Put it back".into(), false, true),
                ]);
                match picked {
                    1 => { self.settings.pill_top = false; self.settings.save(); self.reset_pill(); }
                    2 => { self.settings.pill_top = true; self.settings.save(); self.reset_pill(); }
                    3 => self.reset_pill(),
                    _ => {}
                }
            },
            913 => return self.add_flick(),
            914 => { self.put_marks_away(); self.show_marks(); }
            900 => self.open(),
            901 => self.talk(),
            902 => crate::install::uninstall_from_menu(),
            903 => unsafe { PostQuitMessage(0) },
            _ => return,
        }
        if (100..=304).contains(&id) || id >= AI {
            self.save_engine();
        }
        self.refresh();
    }

    fn tray_menu(&mut self) {
        let hot = |ok: bool, k: &str| if ok { format!("\t{k}") } else { String::new() };
        let mut items = vec![
            (900, format!("Type to Flick{}", hot(self.hotkeys.0, if self.fallback { "Ctrl+Alt+F" } else { "Ctrl+Alt+→" })), false, true),
            (901, format!("{}{}", if self.st.call { "End call" } else { "Start a call" }, hot(self.hotkeys.1, "Ctrl+Alt+.")), false, true),
            (0, "-".into(), false, true),
        ];
        if !self.st.setup && self.kin.len() + 1 < row::MOST { items.push((913, "New Flick".into(), false, true)); }
        if self.marks.shown() { items.push((914, "Clear notes from the screen".into(), false, true)); }
        items.push((911,"Settings…".into(),false,true));
        items.push((0, "-".into(), false, true));
        if self.note.is_some() { items.push((910, "Close popup".into(), false, true)); }
        if cfg!(target_arch = "x86_64") {
            if crate::speaker::installed() {
                items.push((907, "Learn my voice (7 seconds)…".into(), false, !self.st.call && !self.training && !self.st.private));
            } else { items.push((909, "Get voice filter…".into(), false, true)); }
            if crate::speaker::profile().exists() {
                items.push((908, "Forget my voice".into(), false, !self.st.call && !self.training));
            }
        }
        let planned = crate::later::names();
        // A name with a slash would open a menu inside the menu.
        for (i, name) in planned.iter().enumerate() { items.push((600 + i as u32, format!("Planned/Remove {}", name.replace('/', "∕")), false, true)); }
        items.push((904, "Set up Flick…".into(), false, !self.st.busy && !self.st.call));
        items.push((905, "Memory…".into(), false, true));
        if !self.st.ready { items.push((906, "Reconnect".into(), false, true)); }
        items.push((902, "Uninstall Flick…".into(), false, true));
        items.push((903, "Quit Flick".into(), false, true));
        let id = self.popup(self.host, None, &items);
        if let Some(name) = id.checked_sub(600).and_then(|i| planned.get(i as usize)) {
            crate::later::remove(name);
            return self.keep_time();
        }
        self.engine_choice(id);
    }

    /// Everything used less often, one right-click away.
    fn more_menu(&mut self) {
        let st = &self.st;
        let mut items = vec![];
        if !st.words().is_empty() {
            items.push((21, "Copy reply".to_string(), false, true));
        }
        items.push((22, "New chat\tCtrl+N".into(), false, !st.busy));
        if self.kin.len() + 1 < row::MOST { items.push((28, "New Flick\tCtrl+T".into(), false, true)); }
        if self.several() { items.push((29, "Close this Flick\tCtrl+W".into(), false, true)); }
        if self.marks.shown() { items.push((30, "Clear notes from the screen".into(), false, true)); }
        if !self.ed.text.is_empty() {
            items.push((23, "Set this draft aside".into(), false, true));
        }
        if !st.queue.is_empty() {
            items.push((24, format!("Next draft ({})", st.queue.len()), false, !st.busy && self.ed.text.is_empty()));
        }
        items.extend([
            (1, "Call options/Quiet room".into(), st.room == "quiet", true),
            (2, "Call options/Normal room".into(), st.room == "normal", true),
            (3, "Call options/Noisy room".into(), st.room == "noisy", true),
            (4, "Call options/Only answer to “Flick”".into(), st.only_named, true),
            (5, "Call options/Ignore videos on this PC".into(), st.video_mode, true),
            (6, "Call options/Say “unmute” to unmute".into(), st.voice_unmute, true),
            (31, "Notes on the screen/Show notes".into(), self.settings.notes, true),
            (33, "Shrink to a dot when idle".into(), self.settings.pill_drop, true),
            (32, "Notes on the screen/Always show what they say".into(), self.settings.note_words, self.settings.notes),
            (0, "-".into(), false, true),
            (25, "Reset position".into(), false, true),
            (26, "Settings…\tCtrl+,".into(), false, true),
            (27, if st.call { "Hide · call continues" } else if st.working() { "Hide · task continues" } else { "Hide Flick" }.into(), false, true),
        ]);
        match self.popup(self.host, None, &items) {
            21 => set_clipboard(self.st.words()),
            22 => self.new_chat(),
            23 => {
                let draft = self.ed.string();
                self.st.queue.push(draft);
                self.ed.set("");
            }
            24 => return self.act(Act::Next),
            25 => self.reset_pill(),
            26 => { self.show_prefs(); self.pin_once(); }
            27 => return self.hide_pill(),
            28 => return self.add_flick(),
            29 => return self.close_flick(self.place),
            30 => { self.put_marks_away(); self.show_marks(); }
            33 => { self.settings.pill_drop = !self.settings.pill_drop; self.settings.save(); }
            id @ (31 | 32) => {
                if id == 31 { self.settings.notes = !self.settings.notes } else { self.settings.note_words = !self.settings.note_words }
                crate::marks::ON.store(self.settings.notes, std::sync::atomic::Ordering::Relaxed);
                crate::marks::WORDS.store(self.settings.note_words, std::sync::atomic::Ordering::Relaxed);
                self.settings.save();
                if !self.settings.notes { self.marks.clear(); }
                self.marks.hovered = None;
                self.show_marks();
            }
            id => self.call_choice(id),
        }
        self.refresh();
    }

    /// Starts a request in the pill with a few words already there.
    fn compose(&mut self, words: &str) {
        // The keyboard goes straight to the pill, not by way of the app that was in front before.
        self.back = HWND::default();
        self.hide_prefs();
        self.ed.set(words);
        self.st.draft = words.into();
        self.begin_typing();
    }

    fn call_choice(&mut self,id:u32) {
        match id {
            1..=3 => {
                self.st.room = ["quiet", "normal", "noisy"][(id - 1) as usize].into();
                self.settings.room = self.st.room.clone();
            }
            4 => self.st.only_named = !self.st.only_named,
            5 => self.st.video_mode = !self.st.video_mode,
            6 => self.st.voice_unmute = !self.st.voice_unmute,
            7 => self.settings.show_words = !self.settings.show_words,
            _ => return,
        }
        self.settings.only_named = self.st.only_named;
        self.settings.video_mode = self.st.video_mode;
        self.settings.voice_unmute = self.st.voice_unmute;
        self.settings.save();
        self.voice_unmute_changed();
        self.refresh();
    }

    /// The ＋ button: what else goes with this request.
    fn add_menu(&mut self) {
        let app = self.st.focus.replace('/', "∕");
        let items = vec![
            (1, "Paste from clipboard".to_string(), false, true),
            (2, "File or picture…".to_string(), false, true),
            (3, if app.is_empty() { "Add the app I’m in".to_string() } else { format!("Include {app}") }, false, !app.is_empty() && !self.st.private),
            (0, "-".to_string(), false, true),
            (4, "Run in the background".to_string(), self.st.background_next, !self.st.working()),
        ];
        match self.popup(self.host, None, &items) {
            1 => self.add_clipboard(),
            2 => self.give(pick_files(self.host).into_iter().map(Given::file).collect()),
            3 => {
                let sep = if self.ed.text.is_empty() { "" } else { " " };
                let words = format!("{sep}[App: {}] ", self.st.focus);
                self.ed.move_to(self.ed.text.len(), false);
                self.ed.insert(&words);
            }
            4 => self.st.background_next = !self.st.background_next,
            _ => return,
        }
        // Whatever was chosen goes with words, so the field is ready for them.
        self.begin_typing();
    }

    // ---------------------------------------------------------------- tray

    fn add_tray(&mut self) {
        unsafe {
            let mut nid = NOTIFYICONDATAW {
                cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
                hWnd: self.host,
                uID: 1,
                uFlags: NIF_MESSAGE | NIF_ICON | NIF_TIP | NIF_SHOWTIP,
                uCallbackMessage: WM_TRAY,
                hIcon: LoadIconW(Some(hinstance()), PCWSTR(1 as _)).or_else(|_| LoadIconW(None, IDI_APPLICATION)).unwrap_or_default(),
                ..Default::default()
            };
            nid.Anonymous.uVersion = NOTIFYICON_VERSION_4;
            for (i, c) in "Flick".encode_utf16().enumerate() {
                nid.szTip[i] = c;
            }
            let _ = Shell_NotifyIconW(NIM_ADD, &nid);
            let _ = Shell_NotifyIconW(NIM_SETVERSION, &nid);
            self.tray = nid;
        }
    }

    fn tray_tip(&mut self) {
        let tip = format!("Flick · {}", self.st.phase());
        let w: Vec<u16> = tip.encode_utf16().take(127).collect();
        if self.tray.szTip[..w.len()] == w[..] && self.tray.szTip[w.len()] == 0 {
            return;
        }
        // Standard window names give UI Automation the same short status as
        // the pill, without exposing drafts, transcripts or the answer.
        unsafe {
            let name = if self.st.underway() || !self.st.mic_warning.is_empty() { format!("Flick pill · {}", self.st.pill_title()) } else { "Flick pill".into() };
            let _ = SetWindowTextW(self.pill.hwnd, pcw(&wide(&name)));
            if let Some(button) = &self.button { let _ = SetWindowTextW(button.hwnd, pcw(&wide(&tip))); }
        }
        self.tray.szTip = [0; 128];
        self.tray.szTip[..w.len()].copy_from_slice(&w);
        self.tray.uFlags = NIF_TIP | NIF_SHOWTIP;
        unsafe {
            let _ = Shell_NotifyIconW(NIM_MODIFY, &self.tray);
        }
    }
}

/// The glass surface: the Mac's tint over the blur and a hairline edge.
fn pick_files(owner: HWND) -> Vec<std::path::PathBuf> {
    use windows::Win32::System::Com::{CoCreateInstance, CoTaskMemFree, CLSCTX_INPROC_SERVER};
    let ask = || -> windows::core::Result<Vec<std::path::PathBuf>> {
        unsafe {
            let d: IFileOpenDialog = CoCreateInstance(&FileOpenDialog, None, CLSCTX_INPROC_SERVER)?;
            d.SetOptions(d.GetOptions()? | FOS_FORCEFILESYSTEM | FOS_FILEMUSTEXIST | FOS_ALLOWMULTISELECT)?;
            d.SetTitle(w!("Add files or pictures"))?;
            d.Show(Some(owner))?;
            let all = d.GetResults()?;
            (0..all.GetCount()?).map(|i| {
                let name = all.GetItemAt(i)?.GetDisplayName(SIGDN_FILESYSPATH)?;
                let path = name.to_string().unwrap_or_default();
                CoTaskMemFree(Some(name.0 as _));
                Ok(path.into())
            }).collect()
        }
    };
    ask().unwrap_or_default()
}

pub fn clipboard_text() -> Option<String> {
    unsafe {
        OpenClipboard(None).ok()?;
        let r = (|| {
            let h = GetClipboardData(13).ok()?;
            let p = GlobalLock(HGLOBAL(h.0 as _)) as *const u16;
            if p.is_null() {
                return None;
            }
            let mut n = 0;
            while *p.add(n) != 0 {
                n += 1;
            }
            let s = String::from_utf16_lossy(std::slice::from_raw_parts(p, n));
            let _ = GlobalUnlock(HGLOBAL(h.0 as _));
            Some(s)
        })();
        let _ = CloseClipboard();
        r
    }
}

pub fn set_clipboard(text: &str) {
    if text.is_empty() {
        return;
    }
    unsafe {
        if OpenClipboard(None).is_err() {
            return;
        }
        let _ = EmptyClipboard();
        let w = wide(text);
        if let Ok(h) = GlobalAlloc(GMEM_MOVEABLE, w.len() * 2) {
            let p = GlobalLock(h) as *mut u16;
            if !p.is_null() {
                std::ptr::copy_nonoverlapping(w.as_ptr(), p, w.len());
                let _ = GlobalUnlock(h);
                let _ = SetClipboardData(13, Some(HANDLE(h.0 as _)));
            }
        }
        let _ = CloseClipboard();
    }
}

/// Where a note's window goes: the top corner, or the bottom one when the pill is over the top. The pill grows
/// up and down with what it says, so only its half of the screen counts.
fn note_top(wa: RECT, w: i32, h: i32, pill: RECT) -> i32 {
    let above = pill.top + pill.bottom < wa.top + wa.bottom;
    if above && pill.right > wa.right - w && pill.left < wa.right { wa.bottom - h } else { wa.top }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_note_keeps_clear_of_the_pill() {
        let r = |left, top, right, bottom| RECT { left, top, right, bottom };
        let small = r(0, 0, 1024, 720);
        assert_eq!(note_top(small, 380, 130, r(292, 0, 732, 80)), 590, "the pill at the top of a small screen");
        assert_eq!(note_top(small, 380, 130, r(292, 620, 732, 700)), 0, "the pill at the bottom");
        assert_eq!(note_top(small, 380, 130, r(0, 0, 440, 80)), 0, "the pill in the other corner");
        assert_eq!(note_top(r(0, 0, 1920, 1040), 380, 130, r(740, 0, 1180, 80)), 0, "a wide screen has room");
    }
}
