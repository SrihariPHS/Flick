//! Sharper dictation: Windows' recognizer still shows the words as you speak, then Cohere Transcribe 2 Nano
//! reads the same audio again on this PC and its words are the ones used. Off, missing or failed, the
//! recognizer's words are used as before. x64 only; the model is fetched once, when the switch is turned on.

/// The speech in `audio` (16 kHz), without the quiet around it: a model given long silence can invent words.
pub fn trim(audio: &[f32]) -> &[f32] {
    let level: Vec<f32> = audio.chunks(512).map(|c| (c.iter().map(|x| x * x).sum::<f32>() / c.len() as f32).sqrt()).collect();
    let loudest = level.iter().fold(0f32, |a, &b| a.max(b));
    // A second voice can extend through the pause on BOTH sides. In that
    // case look for the foreground voice. With a quiet edge, keep soft words
    // (especially a leading "do not" or a correction after a pause).
    let soft = (loudest * 0.05).max(0.004);
    let foreground = loudest * 0.22;
    let background = |edge: &[f32]| {
        let peak = edge.iter().copied().fold(0f32, f32::max);
        peak >= soft && peak < foreground
    };
    let gate = if level.len() > 24 && background(&level[..10]) && background(&level[level.len()-10..]) {
        foreground
    } else {
        soft
    };
    let (Some(first), Some(last)) = (level.iter().position(|&l| l >= gate), level.iter().rposition(|&l| l >= gate)) else { return &[] };
    // Keep 0.3 s on each side, so quiet first and last sounds survive.
    &audio[(first * 512).saturating_sub(4800)..((last + 1) * 512 + 4800).min(audio.len())]
}

/// The samples of a 16 kHz, 16-bit, mono WAV file, for `--cohere-check`.
pub fn wav(data: &[u8]) -> Option<Vec<f32>> {
    let mut at = 12;
    while at + 8 <= data.len() {
        let size = u32::from_le_bytes(data[at + 4..at + 8].try_into().ok()?) as usize;
        if &data[at..at + 4] == b"data" {
            let end = (at + 8).saturating_add(size).min(data.len());
            return Some(data[at + 8..end].chunks_exact(2).map(|b| i16::from_le_bytes([b[0], b[1]]) as f32 / 32768.).collect());
        }
        at += 8 + size + (size & 1);
    }
    None
}

#[cfg(windows)]
pub use windows_only::*;

#[cfg(windows)]
mod windows_only {
    use std::path::PathBuf;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::time::{Duration, Instant};

    use crate::app::{post, AppEvent};
    use crate::helper::Fetch;
    use crate::util::{self, log};

    const FILE: &str = "cohere-transcribe-2.0-nano-Q8_0.gguf";
    const PATH: &str = "/handy-computer/cohere-transcribe-2.0-nano-gguf/resolve/e964315c3683c5c767418452ccce0819f455ac11/cohere-transcribe-2.0-nano-Q8_0.gguf";
    const SHA: &str = "2afb16bce03e75f2c25aefc3dbc0eaba8734a98a6ddb3bba50147d6b6fcbcd89";
    const SIZE: u64 = 527_797_280;

    /// The switch in Settings.
    pub static ON: AtomicBool = AtomicBool::new(false);
    static FETCHING: AtomicBool = AtomicBool::new(false);

    pub fn file() -> PathBuf {
        util::local_dir().join("models").join(FILE)
    }
    /// Only a checked download is ever given this name.
    pub fn downloaded() -> bool {
        std::fs::metadata(file()).is_ok_and(|m| m.len() == SIZE)
    }
    pub fn fetching() -> bool {
        FETCHING.load(Ordering::SeqCst)
    }
    pub fn supported() -> bool {
        #[cfg(target_arch = "x86_64")]
        return std::arch::is_x86_feature_detected!("avx2") && std::arch::is_x86_feature_detected!("fma") && std::arch::is_x86_feature_detected!("f16c") && std::arch::is_x86_feature_detected!("bmi2");
        #[cfg(not(target_arch = "x86_64"))]
        false
    }
    pub fn wanted() -> bool {
        ON.load(Ordering::Relaxed) && supported()
    }

    /// Downloads the model in the background, once at a time.
    pub fn fetch() {
        // A rehearsed call (tests) has no audio to read, so it downloads nothing.
        if std::env::var_os("FLICK_TEST_TRANSCRIPT").is_some() || downloaded() || !supported() || FETCHING.swap(true, Ordering::SeqCst) {
            return;
        }
        util::spawn("cohere-get", || {
            let mut told = Instant::now() - Duration::from_secs(1);
            let r = get(|done| {
                if told.elapsed() > Duration::from_millis(500) {
                    told = Instant::now();
                    post(AppEvent::Cohere(Fetch::Getting(done as f32 / SIZE as f32, format!("Getting sharper dictation, {}%.", done * 100 / SIZE))));
                }
            });
            FETCHING.store(false, Ordering::SeqCst);
            post(AppEvent::Cohere(match r {
                Ok(()) => Fetch::Done,
                Err(e) => {
                    log(&format!("cohere download: {e}"));
                    Fetch::Failed("Couldn’t download sharper dictation. Check your connection and free space, then turn it on again.".into())
                }
            }));
        });
    }

    pub fn get(mut progress: impl FnMut(u64)) -> Result<(), String> {
        let dir = util::local_dir().join("models");
        std::fs::create_dir_all(&dir).map_err(|e| format!("folder: {e}"))?;
        let part = dir.join(format!("{FILE}.part"));
        let mut why = String::new();
        for attempt in 0..5 {
            if attempt > 0 {
                std::thread::sleep(Duration::from_millis(500 << attempt));
            }
            let have = std::fs::metadata(&part).map_or(0, |m| m.len());
            if have != SIZE {
                if let Err(e) = crate::helper::download("huggingface.co", PATH, SIZE, &part, have, &mut progress) {
                    why = e;
                    continue;
                }
            }
            if checksum(&part)? == SHA {
                return std::fs::rename(&part, file()).map_err(|e| format!("rename: {e}"));
            }
            let _ = std::fs::remove_file(&part);
            why = "checksum".into();
        }
        Err(why)
    }

    fn checksum(path: &std::path::Path) -> Result<String, String> {
        use sha2::{Digest, Sha256};
        use std::io::Read;
        let mut file = std::fs::File::open(path).map_err(|e| format!("open: {e}"))?;
        let (mut hash, mut buf) = (Sha256::new(), vec![0u8; 1 << 20]);
        loop {
            let n = file.read(&mut buf).map_err(|e| format!("read: {e}"))?;
            if n == 0 {
                return Ok(hash.finalize().iter().map(|b| format!("{b:02x}")).collect());
            }
            hash.update(&buf[..n]);
        }
    }

    #[cfg(target_arch = "x86_64")]
    mod engine {
        use std::ffi::{CStr, CString};
        use std::sync::Mutex;
        use transcribe_cpp_sys as t;

        struct Session(*mut t::transcribe_session);
        // Used only while the lock is held.
        unsafe impl Send for Session {}
        static SESSION: Mutex<Option<Session>> = Mutex::new(None);

        unsafe fn open() -> Option<Session> {
            let path = CString::new(super::file().to_str()?).ok()?;
            let mut load: t::transcribe_model_load_params = std::mem::zeroed();
            t::transcribe_model_load_params_init(&mut load);
            load.backend = t::transcribe_backend_request::TRANSCRIBE_BACKEND_CPU;
            let mut params: t::transcribe_session_params = std::mem::zeroed();
            t::transcribe_session_params_init(&mut params);
            params.n_threads = std::thread::available_parallelism().map_or(4, |n| (n.get() / 2).clamp(2, 8)) as i32;
            let mut session = std::ptr::null_mut();
            (t::transcribe_open(path.as_ptr(), &load, &params, &mut session).0 == 0 && !session.is_null()).then_some(Session(session))
        }

        /// Loads the model if it isn't loaded, then reads `audio`. Empty audio only loads.
        pub fn run(audio: &[f32]) -> Option<String> {
            let mut slot = SESSION.lock().unwrap_or_else(|e| e.into_inner());
            unsafe {
                if slot.is_none() {
                    *slot = open();
                }
                let session = slot.as_ref()?.0;
                if audio.is_empty() {
                    return None;
                }
                let mut params: t::transcribe_run_params = std::mem::zeroed();
                t::transcribe_run_params_init(&mut params);
                params.language = c"en".as_ptr();
                if t::transcribe_run(session, audio.as_ptr(), audio.len() as i32, &params).0 != 0 {
                    return None;
                }
                let text = t::transcribe_full_text(session);
                if text.is_null() {
                    return None;
                }
                let text = CStr::from_ptr(text).to_string_lossy().trim().to_string();
                (!text.is_empty()).then_some(text)
            }
        }
    }

    /// Cohere's reading of this audio, or None to keep what was already heard.
    pub fn read(audio: &[f32]) -> Option<String> {
        #[cfg(target_arch = "x86_64")]
        {
            let speech = super::trim(audio);
            // Under a quarter of a second is a click, not a phrase.
            if supported() && downloaded() && speech.len() >= 4000 {
                return engine::run(speech);
            }
        }
        let _ = audio;
        None
    }

    /// Loads the model ahead of the first phrase.
    pub fn warm() {
        if wanted() && downloaded() {
            util::spawn("cohere-warm", || {
                #[cfg(target_arch = "x86_64")]
                engine::run(&[]);
            });
        }
    }

    /// `--cohere-check file.wav`: fetch the model if need be, read the file, say how long it took.
    pub fn check(path: &str) -> i32 {
        let Some(audio) = std::fs::read(path).ok().and_then(|d| super::wav(&d)) else { return 2 };
        let replay = std::env::var_os("FLICK_TEST_HEAR").is_some();
        if replay {
            for _ in 0..5 {
                let start = Instant::now();
                match crate::offline::replay(path) {
                    Ok(text) => println!("sapi {} ms: {text}", start.elapsed().as_millis()),
                    Err(e) => {
                        println!("sapi unavailable: {:#x}", e.code().0);
                        break;
                    }
                }
            }
        }
        if !supported() {
            println!("This processor has no AVX2.");
            return 3;
        }
        if !downloaded() {
            let start = Instant::now();
            if let Err(e) = get(|_| {}) {
                println!("download failed: {e}");
                return 4;
            }
            println!("downloaded in {:.0} s", start.elapsed().as_secs_f64());
        }
        let passes = if replay { 6 } else { 2 };
        for n in 0..passes {
            let pass = if n == 0 { "first" } else { "second" };
            let start = Instant::now();
            let Some(text) = read(&audio) else { return 5 };
            println!("{pass} {} ms: {text}", start.elapsed().as_millis());
        }
        0
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn quiet_around_speech_is_cut_off() {
        let mut audio = vec![0.001f32; 48000];
        audio[20000..28000].fill(0.2);
        let kept = trim(&audio);
        assert!(kept.len() >= 8000 && kept.len() <= 8000 + 2 * 4800 + 1024, "{}", kept.len());
        assert!(trim(&vec![0.001; 48000]).is_empty());
        assert!(trim(&[]).is_empty());
    }

    #[test]
    fn reads_the_data_of_a_wav_file() {
        let mut file = b"RIFF\0\0\0\0WAVEfmt \x10\0\0\0".to_vec();
        file.extend([0; 16]);
        file.extend(b"data\x04\0\0\0\0\x40\0\xc0");
        assert_eq!(wav(&file), Some(vec![0.5, -0.5]));
        assert_eq!(wav(b"not a wav"), None);
    }
}

#[test]
fn keeps_a_quiet_start_or_correction_but_drops_a_continuous_quieter_voice() {
    let mut phrase = vec![0.0; 100 * 512];
    phrase[12*512..25*512].fill(0.012);
    phrase[33*512..45*512].fill(0.2);
    phrase[56*512..70*512].fill(0.012);
    assert_eq!(trim(&phrase).iter().filter(|&&s| s == 0.012).count(), 27*512);
    let mut mixed = vec![0.03; 100*512];
    mixed[33*512..45*512].fill(0.2);
    assert_eq!(trim(&mixed).len(), 12*512 + 9600);
    // A speaker right up against either edge is not background noise.
    mixed[..512].fill(0.2);
    assert_eq!(trim(&mixed).len(), mixed.len());
}
