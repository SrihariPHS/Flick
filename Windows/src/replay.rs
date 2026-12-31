//! File input for --cohere-check. A normal ISpStream reads a WAV as fast
//! as the disk allows. Release PCM at microphone speed so Windows' endpoint
//! delay is measured from the last spoken sample, excluding recognizer startup.
use std::io::{Cursor, Read, Seek, SeekFrom};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use windows::core::{implement, Ref, Result, GUID, HRESULT};
use windows::Win32::{
    Foundation::*,
    Media::{Audio::WAVEFORMATEX, Speech::*},
    System::Com::*,
};

const RATE: usize = 16_000;
const FORMAT: GUID = GUID::from_u128(0xc31adbae_527f_4ff5_a230_f62bb61ff70c); // SPDFID_WaveFormatEx

#[implement(IStream)]
struct Paced {
    pcm: Mutex<Cursor<Vec<u8>>>,
    start: Arc<OnceLock<Instant>>,
}

impl ISequentialStream_Impl for Paced_Impl {
    fn Read(&self, out: *mut std::ffi::c_void, len: u32, read: *mut u32) -> HRESULT {
        if out.is_null() {
            return E_POINTER;
        }
        let mut pcm = self.pcm.lock().unwrap_or_else(|e| e.into_inner());
        let bytes = unsafe { std::slice::from_raw_parts_mut(out.cast::<u8>(), len as usize) };
        let Ok(n) = pcm.read(bytes) else {
            return E_FAIL;
        };
        if !read.is_null() {
            unsafe {
                *read = n as u32;
            }
        }
        if n > 0 {
            let start = *self.start.get_or_init(Instant::now);
            let due = start + Duration::from_secs_f64(pcm.position() as f64 / (RATE * 2) as f64);
            std::thread::sleep(due.saturating_duration_since(Instant::now()));
        }
        if n == len as usize {
            S_OK
        } else {
            S_FALSE
        }
    }

    fn Write(&self, _: *const std::ffi::c_void, _: u32, _: *mut u32) -> HRESULT {
        STG_E_ACCESSDENIED
    }
}

impl IStream_Impl for Paced_Impl {
    fn Seek(&self, offset: i64, from: STREAM_SEEK, new: *mut u64) -> Result<()> {
        let at = match from {
            STREAM_SEEK_SET if offset >= 0 => SeekFrom::Start(offset as u64),
            STREAM_SEEK_CUR => SeekFrom::Current(offset),
            STREAM_SEEK_END => SeekFrom::End(offset),
            _ => return Err(E_INVALIDARG.into()),
        };
        let mut pcm = self.pcm.lock().unwrap_or_else(|e| e.into_inner());
        let pos = pcm.seek(at).map_err(|_| E_INVALIDARG)?;
        if !new.is_null() {
            unsafe {
                *new = pos;
            }
        }
        Ok(())
    }
    fn Stat(&self, stat: *mut STATSTG, _: &STATFLAG) -> Result<()> {
        if stat.is_null() {
            return Err(E_POINTER.into());
        }
        let pcm = self.pcm.lock().unwrap_or_else(|e| e.into_inner());
        unsafe {
            *stat = STATSTG {
                r#type: STGTY_STREAM.0 as u32,
                cbSize: pcm.get_ref().len() as u64,
                ..Default::default()
            };
        }
        Ok(())
    }
    fn SetSize(&self, _: u64) -> Result<()> {
        Err(STG_E_ACCESSDENIED.into())
    }
    fn CopyTo(&self, _: Ref<'_, IStream>, _: u64, _: *mut u64, _: *mut u64) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Commit(&self, _: &STGC) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Revert(&self) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn LockRegion(&self, _: u64, _: u64, _: &LOCKTYPE) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn UnlockRegion(&self, _: u64, _: u64, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Clone(&self) -> Result<IStream> {
        Err(E_NOTIMPL.into())
    }
}

#[derive(Default)]
pub struct Replay {
    start: Arc<OnceLock<Instant>>,
    pub phrases: Vec<(Duration, String)>,
}

impl Replay {
    pub unsafe fn stream(&self, audio: &[f32]) -> Result<ISpStream> {
        let bytes: Vec<u8> = audio
            .iter()
            .flat_map(|s| ((s * 32768.) as i16).to_le_bytes())
            .collect();
        let input: IStream = Paced {
            pcm: Mutex::new(Cursor::new(bytes)),
            start: self.start.clone(),
        }
        .into();
        let stream: ISpStream = CoCreateInstance(&SpStream, None, CLSCTX_INPROC_SERVER)?;
        let format = WAVEFORMATEX {
            wFormatTag: 1,
            nChannels: 1,
            nSamplesPerSec: RATE as u32,
            nAvgBytesPerSec: (RATE * 2) as u32,
            nBlockAlign: 2,
            wBitsPerSample: 16,
            cbSize: 0,
        };
        stream.SetBaseStream(&input, &FORMAT, &format)?;
        Ok(stream)
    }

    pub fn result(&mut self, text: String) -> Result<()> {
        let at = self.start.get().ok_or(E_FAIL)?.elapsed();
        self.phrases.push((at, text));
        Ok(())
    }
}

// The old gate and padding are frozen here for comparison on identical inputs.
fn before(audio: &[f32]) -> &[f32] {
    let level: Vec<f32> = audio
        .chunks(512)
        .map(|c| (c.iter().map(|x| x * x).sum::<f32>() / c.len() as f32).sqrt())
        .collect();
    let gate = (level.iter().copied().fold(0f32, f32::max) * 0.1).max(0.004);
    let (Some(first), Some(last)) = (
        level.iter().position(|&l| l >= gate),
        level.iter().rposition(|&l| l >= gate),
    ) else {
        return &[];
    };
    &audio[(first * 512).saturating_sub(4800)..((last + 1) * 512 + 4800).min(audio.len())]
}

/// Feed SAPI once per pair. Alternate which warm second read goes first.
/// Account for any earlier phrases still being decoded when the next arrives.
pub fn compare(mut audio: Vec<f32>) -> Result<()> {
    use crate::{cohere, hearing};
    let end = std::env::var("FLICK_TEST_END_MS")
        .ok()
        .and_then(|m| m.parse::<usize>().ok())
        .and_then(|m| m.checked_mul(RATE / 1000))
        .filter(|&n| n > 0 && n <= audio.len())
        .or_else(|| audio.iter().rposition(|s| s.abs() > 0.003).map(|i| i + 1))
        .ok_or(E_INVALIDARG)?;
    // Give the recognizer room to decide on a pause before end-of-stream.
    audio.resize(audio.len().max(end + RATE * 3 / 2), 0.);
    let spoken = Duration::from_secs_f64(end as f64 / RATE as f64);
    let apps = hearing::Vocabulary::from_names(crate::desktop::speech_apps());
    let passes = if std::env::var("FLICK_TEST_HEAR").as_deref() == Ok("1") {
        1
    } else {
        5
    };
    for pass in 0..passes {
        let replay = crate::offline::replay(&audio)?;
        let mut ready = [Duration::ZERO; 3];
        let mut words = [vec![], vec![], vec![]];
        let mut from = 0;
        for (arrival, first) in replay.phrases {
            let to = ((arrival.as_secs_f64() * RATE as f64) as usize).min(audio.len());
            let phrase = &audio[from..to];
            from = to;
            ready[0] = arrival;
            words[0].push(first.clone());
            for index in if pass % 2 == 0 { [1, 2] } else { [2, 1] } {
                let start = Instant::now();
                let answer = if index == 1 {
                    cohere::decode(before(phrase)).unwrap_or_else(|| first.clone())
                } else {
                    let second = cohere::read(phrase);
                    let chosen = second
                        .as_deref()
                        .map_or(first.as_str(), |s| hearing::choose(&first, s));
                    apps.apply(chosen, &[], &[])
                };
                ready[index] = ready[index].max(arrival) + start.elapsed();
                words[index].push(answer);
            }
        }
        for (i, label) in ["sapi", "before", "after"].iter().enumerate() {
            let ms = ready[i]
                .checked_sub(spoken)
                .map_or(-1, |d| d.as_millis() as i64);
            println!("{label} {ms} ms: {}", words[i].join(" "));
        }
    }
    Ok(())
}
