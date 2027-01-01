//! Calls: Windows' online speech recognition (the Microsoft service behind Windows voice
//! typing), continuous, with words streaming while you speak. It needs "Online speech
//! recognition" turned on in Settings → Privacy & security → Speech.
//!
//! The microphone level comes from the capture endpoint's own meter, read only while a
//! call is on screen.
//!
//! Every event carries the recognition session it came from, so the app can drop anything
//! that arrives after hang-up, mute or a redial. If Windows ends the session on its own
//! (silence timeout, network blip), it is started again with a short backoff; only
//! problems that need the person (privacy setting, no microphone) end the call.
//!
//! `FLICK_TEST_TRANSCRIPT` replaces the microphone with phrases separated by `|`, so the
//! whole call path can run on a PC with no microphone, such as a CI runner. In it, `!drop`
//! makes the session end unexpectedly and come back. `FLICK_TEST_LATE` is a phrase delivered
//! after the call has been stopped, to prove late transcripts do nothing.
//! `FLICK_TEST_TRANSCRIPT_RESUME` is the script used when listening resumes after a mute. `…` is a pause between
//! words, and `FLICK_TEST_SETTLE` how long the finished phrase takes after the last word, in milliseconds.

use std::sync::atomic::Ordering;
use std::sync::mpsc::{channel, Receiver, RecvTimeoutError, Sender};
use std::sync::Arc;
use std::time::{Duration, Instant};

use windows::core::HSTRING;
use windows::Foundation::{TimeSpan, TypedEventHandler};
use windows::Media::SpeechRecognition::*;
use windows::Win32::Media::Audio::Endpoints::IAudioMeterInformation;
use windows::Win32::Media::Audio::*;
use windows::Win32::System::Com::*;

use crate::app::{post, AppEvent};
use crate::util::{self, log};

#[derive(Debug, Clone)]
pub enum Event {
    Listening,
    /// Online speech is off, so it is listening with what is on the PC.
    OnThisPc,
    Hearing(String),
    Heard(String),
    /// A pause after words that may be all of them, numbered so they can be taken back.
    Preview { revision: u64, text: String },
    /// Speech went on or changed, so that preview no longer holds.
    Revoke(u64),
    /// The recognition session stopped by itself and is being started again.
    Interrupted,
    Problem(String, bool),
    Ended,
}

pub(crate) fn emit(session: u64, e: Event) {
    post(AppEvent::Voice(session, e));
}

/// How long the words stay the same before they may be all of them. Shorter than the silence that ends a phrase.
const PAUSE: Duration = Duration::from_millis(250);

/// The words of one phrase so far, and whether they were already sent ahead.
#[derive(Default)]
struct Guess {
    text: String,
    sent: Option<u64>,
    revision: u64,
    tries: u8,
}
impl Guess {
    fn take_back(&mut self) -> Option<Event> {
        self.sent.take().map(Event::Revoke)
    }
    /// Returns what to tell, and whether the words are new.
    fn hearing(&mut self, text: &str) -> (Option<Event>, bool) {
        if crate::call::same_request(&self.text, text) {
            return (None, false);
        }
        self.text = text.into();
        (self.take_back(), true)
    }
    fn offer(&mut self) -> Option<Event> {
        // Someone who stops often in one sentence would start the model again and again.
        if self.text.is_empty() || self.sent.is_some() || self.tries >= 2 {
            return None;
        }
        self.tries += 1;
        self.revision += 1;
        self.sent = Some(self.revision);
        Some(Event::Preview { revision: self.revision, text: self.text.clone() })
    }
    /// The phrase is over. With `more`, a second reading of it follows, so the model can start on this one.
    fn over(&mut self, text: &str, more: bool) -> Vec<Event> {
        let mut out: Vec<Event> = self.hearing(text).0.into_iter().collect();
        self.tries = 0;
        if more {
            out.extend(self.offer());
        }
        *self = Guess { revision: self.revision, ..Default::default() };
        out
    }
}

/// Sends the words ahead when they pause, so the model is already at work when the phrase turns out to be over.
/// Nothing is done or shown on them (`agent::Command::Early`).
pub(crate) struct Ahead {
    session: u64,
    guess: Arc<std::sync::Mutex<Guess>>,
    changed: Option<Sender<()>>,
}
impl Ahead {
    pub fn new(session: u64) -> Arc<Ahead> {
        let guess = Arc::new(std::sync::Mutex::new(Guess::default()));
        // Whose voice it is only shows once the phrase is over, and nobody else's words may go to the model.
        let changed = (!crate::speaker::profile().exists()).then(|| {
            let (tx, rx) = channel();
            let mine = guess.clone();
            util::spawn("voice-ahead", move || {
                let mut waiting = false;
                loop {
                    match rx.recv_timeout(if waiting { PAUSE } else { Duration::from_secs(3600) }) {
                        Ok(()) => waiting = true,
                        Err(RecvTimeoutError::Disconnected) => return,
                        Err(RecvTimeoutError::Timeout) => {
                            waiting = false;
                            // Sent under the lock, so it can never come after the final words.
                            let mut g = mine.lock().unwrap_or_else(|e| e.into_inner());
                            if let Some(e) = g.offer() { emit(session, e); }
                        }
                    }
                }
            });
            tx
        });
        Arc::new(Ahead { session, guess, changed })
    }
    pub fn hearing(&self, text: &str) {
        let Some(changed) = &self.changed else { return };
        let (told, new) = self.guess.lock().unwrap_or_else(|e| e.into_inner()).hearing(text);
        if let Some(e) = told { emit(self.session, e); }
        if new { let _ = changed.send(()); }
    }
    /// Listening broke off, so the words so far go no further.
    pub fn lost(&self) {
        self.over("");
    }
    pub fn over(&self, text: &str) {
        if self.changed.is_none() { return; }
        let mut g = self.guess.lock().unwrap_or_else(|e| e.into_inner());
        for e in g.over(text, crate::cohere::wanted()) { emit(self.session, e); }
    }
}

enum Msg {
    Stop,
    Ended(Option<SpeechRecognitionResultStatus>),
}

pub struct Voice {
    offline:Option<Arc<crate::offline::Stop>>,
    stop: Sender<Msg>,
    meter: Option<IAudioMeterInformation>,
    test: bool,
    level: Arc<std::sync::atomic::AtomicU32>,
    /// The last peak of the microphone, and how often in a row it was that.
    held: std::cell::Cell<(f32, u32)>,
}

fn meter() -> Option<IAudioMeterInformation> {
    unsafe {
        let e: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
        let d = e.GetDefaultAudioEndpoint(eCapture, eCommunications).or_else(|_| e.GetDefaultAudioEndpoint(eCapture, eConsole)).ok()?;
        d.Activate::<IAudioMeterInformation>(CLSCTX_ALL, None).ok()
    }
}

const PRIVACY: i32 = 0x80045509u32 as i32;
const NO_LANGUAGE: i32 = 0x800455A0u32 as i32;

/// Waits for `d`, or returns true if the voice was stopped first.
fn stopped(rx: &Receiver<Msg>, d: Duration) -> bool {
    match rx.recv_timeout(d) {
        Ok(Msg::Stop) | Err(RecvTimeoutError::Disconnected) => true,
        _ => false,
    }
}

fn rehearse(session: u64, script: String, rx: Receiver<Msg>, lv: Arc<std::sync::atomic::AtomicU32>) {
    let late = std::env::var("FLICK_TEST_LATE").ok().filter(|l| !l.trim().is_empty());
    let finish = |late: Option<String>| {
        // A transcript that the service delivers only after the call was stopped.
        if let Some(l) = late {
            std::thread::sleep(Duration::from_millis(400));
            crate::util::log("test: late phrase sent");
            emit(session, Event::Hearing(l.clone()));
            emit(session, Event::Heard(l));
        }
    };
    let gap = Duration::from_millis(std::env::var("FLICK_TEST_GAP").ok().and_then(|g| g.parse().ok()).unwrap_or(9000));
    if stopped(&rx, Duration::from_millis(600)) {
        return finish(late);
    }
    emit(session, Event::Listening);
    let ahead = Ahead::new(session);
    // The silence and the second reading between the last word and the finished phrase.
    let settle = std::env::var("FLICK_TEST_SETTLE").ok().and_then(|g| g.parse().ok()).unwrap_or(0);
    for phrase in script.split('|').map(str::trim).filter(|p| !p.is_empty()) {
        if stopped(&rx, Duration::from_millis(1500)) {
            return finish(late);
        }
        if phrase == "!mic" {
            emit(session, Event::Problem("No microphone found. Connect a mic, then try the call again.".into(), true));
            emit(session, Event::Ended);
            return finish(late);
        }
        if phrase == "!drop" {
            emit(session, Event::Hearing("half a".into()));
            ahead.hearing("half a");
            if stopped(&rx, Duration::from_millis(50)) { return finish(late); }
            ahead.lost();
            emit(session, Event::Interrupted);
            if stopped(&rx, Duration::from_millis(700)) {
                return finish(late);
            }
            emit(session, Event::Listening);
            continue;
        }
        let words: Vec<&str> = phrase.split_whitespace().collect();
        for i in 1..=words.len() {
            if words[i - 1] == "…" {
                if stopped(&rx, Duration::from_millis(500)) { return finish(late); }
                continue;
            }
            let said: Vec<&str> = words[..i].iter().copied().filter(|w| *w != "…").collect();
            lv.store(((0.35 + 0.5 * ((i % 3) as f32 / 2.0)) * 1000.0) as u32, Ordering::Relaxed);
            emit(session, Event::Hearing(said.join(" ")));
            ahead.hearing(&said.join(" "));
            if stopped(&rx, Duration::from_millis(220)) {
                return finish(late);
            }
        }
        lv.store(0, Ordering::Relaxed);
        if settle > 0 && stopped(&rx, Duration::from_millis(settle)) { return finish(late); }
        let phrase = phrase.replace("… ", "");
        ahead.over(&phrase);
        emit(session, Event::Heard(phrase));
        // Long enough for a screenshot of the work that follows.
        if stopped(&rx, gap) {
            return finish(late);
        }
    }
    while !stopped(&rx, Duration::from_secs(3600)) {}
    finish(late)
}

impl Voice {
    /// `resumed` is true when listening comes back after a mute in the same call.
    pub fn start(session: u64, resumed: bool, offline:bool) -> Voice {
        let (tx, rx) = channel::<Msg>();
        let level = Arc::new(std::sync::atomic::AtomicU32::new(0));
        crate::cohere::warm();
        if let Ok(first) = std::env::var("FLICK_TEST_TRANSCRIPT") {
            let script = if resumed { std::env::var("FLICK_TEST_TRANSCRIPT_RESUME").unwrap_or_default() } else { first };
            let lv = level.clone();
            util::spawn("voice-test", move || rehearse(session, script, rx, lv));
            return Voice { offline:None, stop: tx, meter: None, test: true, level, held: Default::default() };
        }
        if offline {
            let stop=crate::offline::Stop::new().ok();
            if let Some(flag)=stop.clone(){
                util::spawn("local-dictation",move||crate::offline::listen(session,flag));
            }else{emit(session,Event::Problem("Couldn’t start local dictation.".into(),true));}
            return Voice{offline:stop,stop:tx,meter:meter(),test:false,level,held:Default::default()};
        }
        let ended = tx.clone();
        util::spawn("voice", move || listen(session, rx, ended));
        Voice { offline:None, stop: tx, meter: meter(), test: false, level, held: Default::default() }
    }

    pub fn stop(self) {
        if let Some(flag)=&self.offline{flag.signal();}
        let _ = self.stop.send(Msg::Stop);
    }

    /// The microphone level from 0 to 1, shaped so speech fills the bars.
    pub fn level(&self) -> f64 {
        if self.test {
            return self.level.load(Ordering::Relaxed) as f64 / 1000.0;
        }
        let mut peak = self.meter.as_ref().and_then(|m| unsafe { m.GetPeakValue().ok() }).unwrap_or(0.0);
        // No real sound is equally loud to the last digit for long. That is a device that has stopped telling.
        let (last, times) = self.held.get();
        self.held.set((peak, if peak == last { times.saturating_add(1) } else { 0 }));
        if times > 4 && peak == last { peak = 0.0; }
        ((peak as f64) * 3.0).min(1.0).powf(0.7)
    }
}

fn explain(e: &windows::core::Error) -> (String, Option<&'static str>) {
    match e.code().0 {
        PRIVACY => ("Turn on Online speech recognition in Settings → Privacy & security → Speech, then start the call again.".into(), Some("ms-settings:privacy-speech")),
        x if x == 0x80070005u32 as i32 => ("Flick can't use the microphone. Allow microphone access for desktop apps in Settings → Privacy & security → Microphone.".into(), Some("ms-settings:privacy-microphone")),
        x if x == 0x800455A0u32 as i32 => ("No speech language is installed. Add English speech in Settings → Time & language → Speech.".into(), Some("ms-settings:speech")),
        _ => (format!("Speech recognition didn't start: {}", e.message()), None),
    }
}

/// What a finished phrase says. Nothing when it wasn't the person, or wasn't made out.
pub(crate) fn final_words(check: Option<&crate::speaker::Check>, rejected: bool, heard: String) -> String {
    let (theirs, audio) = check.map_or((true, Vec::new()), |c| c.phrase());
    if rejected || !theirs {
        return String::new();
    }
    if crate::cohere::wanted() {
        if let Some(better) = crate::cohere::read(&audio) {
            return crate::hearing::choose(&heard, &better).to_owned();
        }
    }
    heard
}

fn prepare(check: Option<crate::speaker::Check>, session: u64, recognizer: &SpeechRecognizer, ended: Sender<Msg>, ahead: Arc<Ahead>) -> windows::core::Result<SpeechContinuousRecognitionSession> {
    let topic = SpeechRecognitionTopicConstraint::Create(SpeechRecognitionScenario::Dictation, &HSTRING::from("dictation"))?;
    recognizer.Constraints()?.Append(&topic)?;
    let compiled = recognizer.CompileConstraintsAsync()?.get()?;
    if compiled.Status()? != SpeechRecognitionResultStatus::Success {
        return Err(windows::core::Error::from(windows::core::HRESULT(PRIVACY)));
    }
    let t = recognizer.Timeouts()?;
    // Match the Mac's pause before a phrase is sent. Windows' TimeSpan uses 100 ns ticks.
    // Keeping this below a second makes short commands feel responsive while the
    // continuous hypothesis still provides words as the person speaks.
    t.SetEndSilenceTimeout(TimeSpan { Duration: 4_000_000 })?;
    t.SetInitialSilenceTimeout(TimeSpan { Duration: 3_000_000_000 })?;
    let rs = recognizer.ContinuousRecognitionSession()?;
    rs.SetAutoStopSilenceTimeout(TimeSpan { Duration: 36_000_000_000 })?;
    let guess = ahead.clone();
    recognizer.HypothesisGenerated(&TypedEventHandler::new(move |_, args: windows::core::Ref<SpeechRecognitionHypothesisGeneratedEventArgs>| {
        if let Some(a) = args.as_ref() {
            if let Ok(text) = a.Hypothesis().and_then(|h| h.Text()) {
                emit(session, Event::Hearing(text.to_string()));
                guess.hearing(&text.to_string());
            }
        }
        Ok(())
    }))?;
    rs.ResultGenerated(&TypedEventHandler::new(move |_, args: windows::core::Ref<SpeechContinuousRecognitionResultGeneratedEventArgs>| {
        if let Some(a) = args.as_ref() {
            if let Ok(r) = a.Result() {
                let rejected = r.Confidence().map(|c| c == SpeechRecognitionConfidence::Rejected).unwrap_or(false);
                let text = r.Text().map(|t| t.to_string()).unwrap_or_default();
                ahead.over(if rejected { "" } else { &text });
                emit(session, Event::Heard(final_words(check.as_ref(), rejected, text)));
            }
        }
        Ok(())
    }))?;
    rs.Completed(&TypedEventHandler::new(move |_, args: windows::core::Ref<SpeechContinuousRecognitionCompletedEventArgs>| {
        let _ = ended.send(Msg::Ended(args.as_ref().and_then(|a| a.Status().ok())));
        Ok(())
    }))?;
    Ok(rs)
}

fn listen(session: u64, rx: Receiver<Msg>, ended: Sender<Msg>) {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
    }
    // Online speech is off until someone turns it on in Windows, so a new PC would refuse the first call. The speech
    // that is on the PC already works without that. It never goes the other way.
    let mut rx = Some(rx);
    let mut fail = |e: windows::core::Error| {
        if matches!(e.code().0, PRIVACY | NO_LANGUAGE) && crate::offline::probe() {
            if let (Ok(flag), Some(rx)) = (crate::offline::Stop::new(), rx.take()) {
                log("online speech is off; using speech on this PC");
                emit(session, Event::OnThisPc);
                let quit = flag.clone();
                util::spawn("voice-stop", move || {
                    while !matches!(rx.recv(), Ok(Msg::Stop) | Err(_)) {}
                    quit.signal();
                });
                return crate::offline::listen(session, flag);
            }
        }
        let (m, page) = explain(&e);
        log(&format!("speech: {:#x}", e.code().0));
        if let Some(p) = page {
            util::shell_open(p);
        }
        emit(session, Event::Problem(m, true));
    };
    let recognizer = match SpeechRecognizer::new() {
        Ok(r) => r,
        Err(e) => return fail(e),
    };
    let capture = crate::speaker::start(session);
    if capture.is_none() && crate::speaker::profile().exists() {
        emit(session, Event::Problem("Voice filtering is unavailable. Check your microphone or forget your voice profile.".into(), true));
        return;
    }
    let ahead = Ahead::new(session);
    let rs = match prepare(capture.as_ref().map(|(_, c)| c.clone()), session, &recognizer, ended, ahead.clone()).and_then(|rs| rs.StartAsync()?.get().map(|_| rs)) {
        Ok(rs) => rs,
        Err(e) => {
            let _ = recognizer.Close();
            // The local fallback below starts its own capture worker. Join the
            // online worker before entering it so the two recognizers never
            // listen to the microphone at the same time.
            drop(capture);
            return fail(e);
        }
    };
    let Some(rx) = rx.take() else { return };
    emit(session, Event::Listening);
    let mut retries = 0u32;
    let mut since = Instant::now();
    loop {
        match rx.recv() {
            Ok(Msg::Stop) | Err(_) => break,
            Ok(Msg::Ended(status)) => {
                log(&format!("speech session ended: {status:?}"));
                ahead.lost();
                // A dropped session may have captured an unfinished phrase.
                // Discard it before retrying so the next result starts clean.
                if let Some((_, check)) = &capture {
                    check.discard();
                }
                if status == Some(SpeechRecognitionResultStatus::MicrophoneUnavailable) {
                    emit(session, Event::Problem("The microphone isn't available. Check it's plugged in, then start the call again.".into(), true));
                    emit(session, Event::Ended);
                    break;
                }
                emit(session, Event::Interrupted);
                // A session that ran for a while earns a fresh set of retries.
                if since.elapsed() > Duration::from_secs(30) {
                    retries = 0;
                }
                let mut back = false;
                while retries < 5 {
                    let wait = Duration::from_millis(250u64 << retries.min(4));
                    retries += 1;
                    if stopped(&rx, wait) {
                        let _ = recognizer.Close();
                        return;
                    }
                    match rs.StartAsync().and_then(|a| a.get()) {
                        Ok(()) => {
                            back = true;
                            break;
                        }
                        Err(e) => log(&format!("speech restart: {:#x}", e.code().0)),
                    }
                }
                if !back {
                    let m = if status == Some(SpeechRecognitionResultStatus::NetworkFailure) { "Speech recognition lost its connection. Check the network, then start the call again." } else { "Speech recognition stopped and didn't come back. Start the call again." };
                    emit(session, Event::Problem(m.into(), true));
                    emit(session, Event::Ended);
                    break;
                }
                log("speech session restarted");
                since = Instant::now();
                emit(session, Event::Listening);
            }
        }
    }
    let _ = rs.CancelAsync().map(|a| a.get());
    let _ = recognizer.Close();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn told(e: Option<Event>) -> String {
        match e { Some(Event::Preview { revision, text }) => format!("{revision}:{text}"), Some(Event::Revoke(n)) => format!("-{n}"), None => String::new(), _ => "?".into() }
    }

    #[test]
    fn words_go_ahead_at_a_pause_and_come_back_when_they_change() {
        let mut g = Guess::default();
        assert_eq!(told(g.offer()), "", "nothing was said yet");
        assert!(g.hearing("open notepad").1);
        assert_eq!(told(g.offer()), "1:open notepad");
        // Windows often tidies the same words. That is no change.
        let (e, new) = g.hearing("Open Notepad.");
        assert!(!new && e.is_none() && g.offer().is_none());
        assert_eq!(told(g.hearing("open notepad and type hello").0), "-1");
        assert_eq!(told(g.offer()), "2:open notepad and type hello");
        // The third pause in one sentence starts nothing more.
        assert_eq!(told(g.hearing("open notepad and type hello there").0), "-2");
        assert_eq!(told(g.offer()), "");
        // A finished phrase that says the same as what was sent leaves it standing, and the next one starts fresh.
        assert_eq!(g.over("Open Notepad and type hello there", true).into_iter().map(|e| told(Some(e))).collect::<Vec<_>>(), ["3:Open Notepad and type hello there"]);
        assert!(g.offer().is_none());
        g.hearing("what time is it");
        assert_eq!(told(g.offer()), "4:what time is it");
        assert!(g.over("What time is it?", true).is_empty());
        g.hearing("no");
        g.offer();
        assert_eq!(g.over("", true).into_iter().map(|e| told(Some(e))).collect::<Vec<_>>(), ["-5"], "a rejected phrase takes its words back");
    }
}
