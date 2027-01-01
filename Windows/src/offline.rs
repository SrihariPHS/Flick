//! Optional Windows desktop dictation. Never fall back to a network recognizer.
use crate::voice::{emit, Event};
use std::sync::Arc;
use windows::core::{IUnknown, Interface, Result, PCWSTR, PWSTR};
use windows::Win32::{
    Foundation::*,
    Media::Speech::*,
    System::{Com::*, Threading::*},
};

pub struct Stop(usize);
impl Stop {
    pub fn new() -> Result<Arc<Self>> {
        Ok(Arc::new(Self(
            unsafe { CreateEventW(None, true, false, None)? }.0 as usize,
        )))
    }
    pub fn signal(&self) {
        unsafe {
            let _ = SetEvent(HANDLE(self.0 as _));
        }
    }
}
impl Drop for Stop {
    fn drop(&mut self) {
        unsafe {
            let _ = CloseHandle(HANDLE(self.0 as _));
        }
    }
}
pub fn listen(session: u64, stop: Arc<Stop>) {
    unsafe {
        let init = CoInitializeEx(None, COINIT_MULTITHREADED);
        let result = init.ok().and_then(|_| {
            if std::env::var_os("FLICK_FAKE_AGENT").is_some() {
                if let Some(path) = std::env::var_os("FLICK_TEST_WAV") {
                    let mut pcm = std::fs::read(path).ok().and_then(|d| crate::cohere::wav(&d)).ok_or(E_INVALIDARG)?;
                    pcm.resize(pcm.len() + 24_000, 0.);
                    return run(session, &stop, Some((&pcm, &mut crate::replay::Replay::default())));
                }
            }
            run(session, &stop, None)
        });
        if init.is_ok() {
            CoUninitialize()
        }
        if let Err(e) = result {
            crate::util::log(&format!("local speech: {:#x}", e.code().0));
            emit(session,Event::Problem("Local dictation unavailable. Check microphone access and install a Windows speech language, or choose online speech in Voice settings.".into(),true));
        }
    }
}

/// The same recognizer, event loop and dictation grammar as a call.
pub fn replay(audio: &[f32]) -> Result<crate::replay::Replay> {
    let mut replay = crate::replay::Replay::default();
    let stop = Stop::new()?;
    unsafe {
        CoInitializeEx(None, COINIT_MULTITHREADED).ok()?;
        let result = run(0, &stop, Some((audio, &mut replay)));
        CoUninitialize();
        result?;
    }
    Ok(replay)
}

unsafe fn run(session: u64, stop: &Stop, mut file: Option<(&[f32], &mut crate::replay::Replay)>) -> Result<()> {
    let recognizer: ISpRecognizer =
        CoCreateInstance(&SpInprocRecognizer, None, CLSCTX_INPROC_SERVER)?;
    if let Some((audio, replay)) = &file {
        let stream = replay.stream(audio)?;
        recognizer.SetInput(&stream, true)?;
    } else {
        let mic: ISpAudio = CoCreateInstance(&SpMMAudioIn, None, CLSCTX_INPROC_SERVER)?;
        recognizer.SetInput(&mic, true)?;
    }
    let context = recognizer.CreateRecoContext()?;
    context.SetNotifyWin32Event()?;
    let events = context.GetNotifyEventHandle();
    // SPFEI_FLAGCHECK and the only event types consumed here.
    let mask =
        (1u64 << 30) | (1u64 << 33) | (1u64 << 38) | (1u64 << 39) | (1u64 << 43) | (1u64 << 34);
    context.SetInterest(mask, mask)?;
    let grammar = context.CreateGrammar(1)?;
    grammar.LoadDictation(PCWSTR::null(), SPLO_STATIC)?;
    let capture = if file.is_none() { crate::speaker::start(session) } else { None };
    if file.is_none() && capture.is_none() && crate::speaker::profile().exists() {
        return Err(E_FAIL.into());
    }
    grammar.SetDictationState(SPRS_ACTIVE)?;
    recognizer.SetRecoState(SPRST_ACTIVE)?;
    if session != 0 {
        emit(session, Event::Listening);
    }
    let ahead = (session != 0).then(|| crate::voice::Ahead::new(session));
    let timeout = if file.is_some() { 15_000 } else { INFINITE };
    'listen: loop {
        match WaitForMultipleObjects(&[HANDLE(stop.0 as _), events], false, timeout).0 {
            0 => break,
            1 => {}
            _ => return Err(E_FAIL.into()),
        }
        loop {
            let mut ev = SPEVENT::default();
            let mut n = 0;
            context.GetEvents(1, &mut ev, &mut n)?;
            if n == 0 {
                break;
            }
            let kind = SPEVENTENUM(ev._bitfield & 0xffff);
            // SAPI transfers one reference for object-valued event parameters.
            let object = if ev._bitfield >> 16 == SPET_LPARAM_IS_OBJECT.0 && ev.lParam.0 != 0 {
                Some(IUnknown::from_raw(ev.lParam.0 as _))
            } else {
                None
            };
            if kind == SPEI_END_SR_STREAM {
                if file.is_some() {
                    break 'listen;
                }
                return Err(E_FAIL.into());
            }
            if session == 0 && kind != SPEI_RECOGNITION {
                continue;
            }
            if kind == SPEI_FALSE_RECOGNITION {
                if let Some((_, check)) = &capture {
                    // SAPI can emit false recognitions for silence. The samples
                    // belonging to that attempt must not become part of the next
                    // accepted phrase.
                    check.discard();
                }
                if let Some(a) = &ahead { a.over(""); }
                emit(session, Event::Heard(String::new()));
                continue;
            }
            if kind != SPEI_RECOGNITION && kind != SPEI_HYPOTHESIS {
                continue;
            }
            let Some(object) = object else { continue };
            let result: ISpRecoResult = object.cast()?;
            let mut raw = PWSTR::null();
            result.GetText(0, u32::MAX, true, &mut raw, None)?;
            let text = raw.to_string().unwrap_or_default();
            CoTaskMemFree(Some(raw.0.cast()));
            if session == 0 {
                if let Some((_, replay)) = &mut file { replay.result(text)?; }
            } else if kind == SPEI_HYPOTHESIS {
                emit(session, Event::Hearing(text.clone()));
                if let Some(a) = &ahead { a.hearing(&text); }
            } else {
                if let Some(a) = &ahead { a.over(&text); }
                let words = crate::voice::final_words(capture.as_ref().map(|(_, check)| check), false, text);
                emit(session, Event::Heard(words));
            }
        }
    }
    if session != 0 {
        if let Some((_, replay)) = file {
            if let Some(at) = replay.start.get() {
                crate::util::log(&format!("test: audio started {:.3}", crate::util::now() - at.elapsed().as_secs_f64()));
            }
        }
    }
    recognizer.SetRecoState(SPRST_INACTIVE)?;
    Ok(())
}

/// Check the installed speech language without ever opening a microphone.
pub fn probe() -> bool {
    unsafe {
        if CoInitializeEx(None, COINIT_MULTITHREADED).is_err() {
            return false;
        }
        let result = (|| -> Result<()> {
            let recognizer: ISpRecognizer =
                CoCreateInstance(&SpInprocRecognizer, None, CLSCTX_INPROC_SERVER)?;
            let context = recognizer.CreateRecoContext()?;
            let grammar = context.CreateGrammar(1)?;
            grammar.LoadDictation(PCWSTR::null(), SPLO_STATIC)
        })();
        CoUninitialize();
        result.is_ok()
    }
}
#[test]
fn stop_wakes_local_recognizer() {
    let stop = Stop::new().unwrap();
    stop.signal();
    assert_eq!(
        unsafe { WaitForSingleObject(HANDLE(stop.0 as _), 100) },
        WAIT_OBJECT_0
    );
}
