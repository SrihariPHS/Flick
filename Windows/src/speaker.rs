//! Optional x64 speaker filter. Only a normalized profile is saved.
//! The model ABI matches SpeakerRuntime.h and the version pinned in VoicePack.ps1.
use crate::{
    app::{post, AppEvent},
    util,
};
use std::{
    collections::VecDeque,
    mem::size_of,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};
use windows::Win32::{
    Foundation::*,
    Media::Audio::*,
    System::{LibraryLoader::*, Threading::*},
};
type Ptr = *const std::ffi::c_void;
#[repr(C)]
struct Config {
    model: *const i8,
    threads: i32,
    debug: i32,
    provider: *const i8,
}
fn dir() -> std::path::PathBuf {
    util::local_dir().join("Voice")
}
pub fn profile() -> std::path::PathBuf {
    dir().join("speaker.dat")
}
pub fn installed() -> bool {
    dir().join("speaker.onnx").is_file() && dir().join("sherpa-onnx-c-api.dll").is_file()
}
struct Library(HMODULE);
impl Drop for Library {
    fn drop(&mut self) {
        unsafe {
            let _ = FreeLibrary(self.0);
        }
    }
}
fn embed(audio: &[f32]) -> Option<Vec<f32>> {
    if audio.len() < 16000 {
        return None;
    }
    unsafe {
        let path = util::wide(dir().join("sherpa-onnx-c-api.dll").to_str()?);
        let lib = Library(
            LoadLibraryExW(
                util::pcw(&path),
                None,
                LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32,
            )
            .ok()?,
        );
        macro_rules! bind {
            ($name:literal,$ty:ty) => {
                std::mem::transmute::<unsafe extern "system" fn() -> isize, $ty>(GetProcAddress(
                    lib.0,
                    windows::core::PCSTR(concat!("SherpaOnnx", $name, "\0").as_ptr()),
                )?)
            };
        }
        let open = bind!(
            "CreateSpeakerEmbeddingExtractor",
            unsafe extern "C" fn(*const Config) -> Ptr
        );
        let close = bind!(
            "DestroySpeakerEmbeddingExtractor",
            unsafe extern "C" fn(Ptr)
        );
        let dim = bind!(
            "SpeakerEmbeddingExtractorDim",
            unsafe extern "C" fn(Ptr) -> i32
        );
        let stream = bind!(
            "SpeakerEmbeddingExtractorCreateStream",
            unsafe extern "C" fn(Ptr) -> Ptr
        );
        let feed = bind!(
            "OnlineStreamAcceptWaveform",
            unsafe extern "C" fn(Ptr, i32, *const f32, i32)
        );
        let finish = bind!("OnlineStreamInputFinished", unsafe extern "C" fn(Ptr));
        let ready = bind!(
            "SpeakerEmbeddingExtractorIsReady",
            unsafe extern "C" fn(Ptr, Ptr) -> i32
        );
        let compute = bind!(
            "SpeakerEmbeddingExtractorComputeEmbedding",
            unsafe extern "C" fn(Ptr, Ptr) -> *const f32
        );
        let release = bind!(
            "SpeakerEmbeddingExtractorDestroyEmbedding",
            unsafe extern "C" fn(*const f32)
        );
        let destroy = bind!("DestroyOnlineStream", unsafe extern "C" fn(Ptr));
        let model = std::ffi::CString::new(dir().join("speaker.onnx").to_str()?).ok()?;
        let m = open(&Config {
            model: model.as_ptr(),
            threads: 1,
            debug: 0,
            provider: c"cpu".as_ptr(),
        });
        if m.is_null() {
            return None;
        }
        let mut result = None;
        if dim(m) == 512 {
            let s = stream(m);
            if !s.is_null() {
                feed(s, 16000, audio.as_ptr(), audio.len() as i32);
                finish(s);
                if ready(m, s) != 0 {
                    let v = compute(m, s);
                    if !v.is_null() {
                        let mut values = std::slice::from_raw_parts(v, 512).to_vec();
                        release(v);
                        let norm = values.iter().map(|x| x * x).sum::<f32>().sqrt();
                        if norm.is_finite() && norm > 1e-5 {
                            for x in &mut values {
                                *x /= norm
                            }
                            result = Some(values);
                        }
                    }
                }
                destroy(s);
            }
        }
        close(m);
        result
    }
}

type Buffer = Arc<Mutex<VecDeque<f32>>>;
#[derive(Clone)]
pub struct Check {
    audio: Buffer,
    reference: Option<Vec<f32>>,
}
impl Check {
    /// Takes what was recorded since the last phrase: whether it is the person's voice, and the audio.
    pub fn phrase(&self) -> (bool, Vec<f32>) {
        let samples: Vec<_> = self.audio.lock().unwrap().drain(..).collect();
        (self.accept(&samples), samples)
    }

    /// For a result which does not contain a phrase, forget audio captured while
    /// Windows was deciding that. Otherwise that audio would be prepended to the
    /// next accepted result.
    pub fn discard(&self) {
        self.audio.lock().unwrap().clear();
    }

    fn accept(&self, samples: &[f32]) -> bool {
        let Some(reference) = &self.reference else {
            return true;
        };
        if reference.len() != 512 {
            return false;
        }
        // The last six seconds, as before.
        embed(&samples[samples.len().saturating_sub(96000)..])
            .is_some_and(|v| v.iter().zip(reference).map(|(a, b)| a * b).sum::<f32>() >= 0.19)
    }
}

pub struct Capture {
    stop: HANDLE,
    worker: Option<std::thread::JoinHandle<()>>,
}
impl Drop for Capture {
    fn drop(&mut self) {
        unsafe {
            let _ = SetEvent(self.stop);
            if let Some(t) = self.worker.take() {
                let _ = t.join();
            }
            let _ = CloseHandle(self.stop);
        }
    }
}
pub fn start(session: u64) -> Option<(Capture, Check)> {
    let audio = Buffer::default();
    let reference = if profile().exists() {
        let data = std::fs::read(profile()).ok()?;
        Some(
            data.chunks_exact(4)
                .map(|v| f32::from_le_bytes(v.try_into().unwrap()))
                .collect(),
        )
    } else {
        None
    };
    let check = Check {
        audio: audio.clone(),
        reference,
    };
    let stop = unsafe { CreateEventW(None, true, false, None).ok()? };
    let raw = stop.0 as usize;
    let (tx, rx) = std::sync::mpsc::channel();
    let worker = std::thread::spawn(move || capture(HANDLE(raw as _), session, audio, tx));
    let guard = Capture {
        stop,
        worker: Some(worker),
    };
    rx.recv_timeout(Duration::from_secs(4)).ok()?;
    Some((guard, check))
}
fn capture(stop: HANDLE, session: u64, audio: Buffer, started: std::sync::mpsc::Sender<()>) {
    unsafe {
        let Ok(event) = CreateEventW(None, false, false, None) else {
            return;
        };
        let mut device = HWAVEIN::default();
        let format = WAVEFORMATEX {
            wFormatTag: 1,
            nChannels: 1,
            nSamplesPerSec: 16000,
            nAvgBytesPerSec: 32000,
            nBlockAlign: 2,
            wBitsPerSample: 16,
            cbSize: 0,
        };
        if waveInOpen(
            Some(&mut device),
            WAVE_MAPPER,
            &format,
            Some(event.0 as usize),
            None,
            CALLBACK_EVENT,
        ) != 0
        {
            let _ = CloseHandle(event);
            return;
        }
        let mut blocks = [[0i16; 512]; 8];
        let mut headers = [WAVEHDR::default(); 8];
        let size = size_of::<WAVEHDR>() as u32;
        let mut count = 0;
        'record: {
            for (h, b) in headers.iter_mut().zip(&mut blocks) {
                h.lpData = windows::core::PSTR(b.as_mut_ptr().cast());
                h.dwBufferLength = 1024;
                if waveInPrepareHeader(device, h, size) != 0 {
                    break 'record;
                }
                count += 1;
                if waveInAddBuffer(device, h, size) != 0 {
                    break 'record;
                }
            }
            if waveInStart(device) != 0 {
                break 'record;
            }
            let _ = started.send(());
            let mut i = 0;
            let mut pair = crate::snap::Pair::default();
            while WaitForMultipleObjects(&[stop, event], false, INFINITE).0 == 1 {
                while std::ptr::read_unaligned(std::ptr::addr_of!(headers[i].dwFlags)) & WHDR_DONE
                    != 0
                {
                    let frame = blocks[i].map(|v| v as f32 / 32768.);
                    if session != 0 && pair.consume(&frame) {
                        post(AppEvent::Snap(session));
                    }
                    let mut buffer = audio.lock().unwrap();
                    buffer.extend(frame);
                    // Sharper dictation reads the whole phrase again.
                    while buffer.len() > if crate::cohere::wanted() { 480_000 } else { 96000 } {
                        buffer.pop_front();
                    }
                    drop(buffer);
                    if waveInAddBuffer(device, &mut headers[i], size) != 0 {
                        break 'record;
                    }
                    i = (i + 1) % 8;
                }
            }
        }
        waveInReset(device);
        for h in &mut headers[..count] {
            waveInUnprepareHeader(device, h, size);
        }
        waveInClose(device);
        let _ = CloseHandle(event);
    }
}
pub fn enroll() -> bool {
    let Some((guard, check)) = start(0) else {
        return false;
    };
    let until = Instant::now() + Duration::from_secs(7);
    std::thread::sleep(until.saturating_duration_since(Instant::now()));
    drop(guard);
    let samples: Vec<_> = check.audio.lock().unwrap().drain(..).collect();
    if samples
        .chunks(512)
        .filter(|c| c.iter().map(|x| x * x).sum::<f32>() > 0.05)
        .count()
        < 65
    {
        return false;
    }
    let Some(v) = embed(&samples) else {
        return false;
    };
    let bytes: Vec<_> = v.iter().flat_map(|x| x.to_le_bytes()).collect();
    std::fs::write(profile(), bytes).is_ok()
}

pub fn probe() -> bool {
    let sample: Vec<_> = (0..48000).map(|i| 0.2 * (i as f32 * 0.12).sin()).collect();
    embed(&sample).is_some_and(|v| {
        v.len() == 512 && (v.iter().map(|x| x * x).sum::<f32>() - 1.).abs() < 0.001
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn check_with(audio: &[f32]) -> Check {
        Check {
            audio: Arc::new(Mutex::new(audio.iter().copied().collect())),
            reference: None,
        }
    }

    #[test]
    fn discard_drops_false_phrase_audio_before_the_next_phrase() {
        let check = check_with(&[1.0, 2.0]);
        check.discard();
        check.audio.lock().unwrap().extend([3.0, 4.0]);
        assert_eq!(check.phrase().1, vec![3.0, 4.0]);
    }

    #[test]
    fn phrase_is_drained_once_without_duplicate_samples() {
        let check = check_with(&[1.0, 2.0]);
        assert_eq!(check.phrase().1, vec![1.0, 2.0]);
        assert!(check.phrase().1.is_empty());
    }
}
