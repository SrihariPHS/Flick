//! Calls: Windows' online speech recognition (the Microsoft service behind Windows voice
//! typing), continuous, with words streaming while you speak. It needs "Online speech
//! recognition" turned on in Settings → Privacy & security → Speech.
//!
//! The microphone level comes from the capture endpoint's own meter, read only while a
//! call is on screen.
//!
//! `FLICK_TEST_TRANSCRIPT` replaces the microphone with phrases separated by `|`, so the
//! whole call path can run on a PC with no microphone, such as a CI runner.

use std::sync::atomic::Ordering;
use std::sync::mpsc::{channel, Sender};
use std::sync::Arc;
use std::time::Duration;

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
    Hearing(String),
    Heard(String),
    Problem(String, bool),
    Level(f64),
    Ended,
}

fn emit(e: Event) {
    post(AppEvent::Voice(e));
}

pub struct Voice {
    stop: Sender<()>,
    meter: Option<IAudioMeterInformation>,
    test: bool,
    level: Arc<std::sync::atomic::AtomicU32>,
}

fn meter() -> Option<IAudioMeterInformation> {
    unsafe {
        let e: IMMDeviceEnumerator = CoCreateInstance(&MMDeviceEnumerator, None, CLSCTX_ALL).ok()?;
        let d = e.GetDefaultAudioEndpoint(eCapture, eCommunications).or_else(|_| e.GetDefaultAudioEndpoint(eCapture, eConsole)).ok()?;
        d.Activate::<IAudioMeterInformation>(CLSCTX_ALL, None).ok()
    }
}

const PRIVACY: i32 = 0x80045509u32 as i32;

impl Voice {
    pub fn start() -> Voice {
        let (tx, rx) = channel::<()>();
        let level = Arc::new(std::sync::atomic::AtomicU32::new(0));
        if let Ok(script) = std::env::var("FLICK_TEST_TRANSCRIPT") {
            let lv = level.clone();
            util::spawn("voice-test", move || {
                std::thread::sleep(Duration::from_millis(600));
                emit(Event::Listening);
                for phrase in script.split('|').map(str::trim).filter(|p| !p.is_empty()) {
                    if rx.recv_timeout(Duration::from_millis(1500)).is_ok() {
                        return;
                    }
                    let words: Vec<&str> = phrase.split_whitespace().collect();
                    for i in 1..=words.len() {
                        lv.store(((0.35 + 0.5 * ((i % 3) as f32 / 2.0)) * 1000.0) as u32, Ordering::Relaxed);
                        emit(Event::Hearing(words[..i].join(" ")));
                        if rx.recv_timeout(Duration::from_millis(220)).is_ok() {
                            return;
                        }
                    }
                    lv.store(0, Ordering::Relaxed);
                    emit(Event::Heard(phrase.to_string()));
                    // Long enough for a screenshot of the work that follows.
                    if rx.recv_timeout(Duration::from_secs(9)).is_ok() {
                        return;
                    }
                }
                let _ = rx.recv();
            });
            return Voice { stop: tx, meter: None, test: true, level };
        }
        util::spawn("voice", move || listen(rx));
        Voice { stop: tx, meter: meter(), test: false, level }
    }

    pub fn stop(self) {
        let _ = self.stop.send(());
    }

    /// The microphone level from 0 to 1, shaped so speech fills the bars.
    pub fn level(&self) -> f64 {
        if self.test {
            return self.level.load(Ordering::Relaxed) as f64 / 1000.0;
        }
        let peak = self.meter.as_ref().and_then(|m| unsafe { m.GetPeakValue().ok() }).unwrap_or(0.0);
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

fn listen(stop: std::sync::mpsc::Receiver<()>) {
    unsafe {
        let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
    }
    let fail = |e: windows::core::Error| {
        let (m, page) = explain(&e);
        log(&format!("speech: {:#x}", e.code().0));
        if let Some(p) = page {
            util::shell_open(p);
        }
        emit(Event::Problem(m, true));
    };
    let recognizer = match SpeechRecognizer::new() {
        Ok(r) => r,
        Err(e) => return fail(e),
    };
    let setup = (|| -> windows::core::Result<()> {
        let topic = SpeechRecognitionTopicConstraint::Create(SpeechRecognitionScenario::Dictation, &HSTRING::from("dictation"))?;
        recognizer.Constraints()?.Append(&topic)?;
        let compiled = recognizer.CompileConstraintsAsync()?.get()?;
        if compiled.Status()? != SpeechRecognitionResultStatus::Success {
            return Err(windows::core::Error::from(windows::core::HRESULT(PRIVACY)));
        }
        let t = recognizer.Timeouts()?;
        // About the Mac's pause before a phrase is sent.
        t.SetEndSilenceTimeout(TimeSpan { Duration: 7_000_000 })?;
        t.SetInitialSilenceTimeout(TimeSpan { Duration: 3_000_000_000 })?;
        let session = recognizer.ContinuousRecognitionSession()?;
        session.SetAutoStopSilenceTimeout(TimeSpan { Duration: 36_000_000_000 })?;
        recognizer.HypothesisGenerated(&TypedEventHandler::new(|_, args: windows::core::Ref<SpeechRecognitionHypothesisGeneratedEventArgs>| {
            if let Some(a) = args.as_ref() {
                if let Ok(text) = a.Hypothesis().and_then(|h| h.Text()) {
                    emit(Event::Hearing(text.to_string()));
                }
            }
            Ok(())
        }))?;
        session.ResultGenerated(&TypedEventHandler::new(|_, args: windows::core::Ref<SpeechContinuousRecognitionResultGeneratedEventArgs>| {
            if let Some(a) = args.as_ref() {
                if let Ok(r) = a.Result() {
                    let rejected = r.Confidence().map(|c| c == SpeechRecognitionConfidence::Rejected).unwrap_or(false);
                    let text = r.Text().map(|t| t.to_string()).unwrap_or_default();
                    if !rejected && !text.trim().is_empty() {
                        emit(Event::Heard(text));
                    } else {
                        emit(Event::Heard(String::new()));
                    }
                }
            }
            Ok(())
        }))?;
        session.Completed(&TypedEventHandler::new(|_, args: windows::core::Ref<SpeechContinuousRecognitionCompletedEventArgs>| {
            let status = args.as_ref().and_then(|a| a.Status().ok());
            match status {
                Some(SpeechRecognitionResultStatus::NetworkFailure) => emit(Event::Problem("Speech recognition lost its connection. Check the network.".into(), false)),
                Some(SpeechRecognitionResultStatus::MicrophoneUnavailable) => emit(Event::Problem("The microphone isn't available.".into(), true)),
                Some(SpeechRecognitionResultStatus::UserCanceled) | None => {}
                _ => {}
            }
            emit(Event::Ended);
            Ok(())
        }))?;
        session.StartAsync()?.get()?;
        Ok(())
    })();
    if let Err(e) = setup {
        return fail(e);
    }
    emit(Event::Listening);
    let _ = stop.recv();
    if let Ok(s) = recognizer.ContinuousRecognitionSession() {
        let _ = s.CancelAsync().map(|a| a.get());
    }
    let _ = recognizer.Close();
    let _ = Event::Level(0.0);
}
