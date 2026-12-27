//! What only Windows can do with a picture: read the words in it, turn it into a JPEG for a PDF, and paint over saved
//! details before a model sees it. Nothing leaves the PC.

use windows::core::HSTRING;
use windows::Graphics::Imaging::{BitmapPixelFormat, SoftwareBitmap};
use windows::Media::Ocr::OcrEngine;
use windows::Storage::Streams::DataWriter;
use windows::Win32::Foundation::{GENERIC_READ, GENERIC_WRITE};
use windows::Win32::Graphics::Imaging::*;
use windows::Win32::System::Com::*;

use crate::kit::Kept;
use crate::util;

type Res<T> = Result<T, String>;
fn no<E: std::fmt::Display>(what: &'static str) -> impl Fn(E) -> String { move |e| format!("{what}: {e}") }

struct Pic { px: Vec<u8>, w: i32, h: i32 }
struct Word { text: String, at: [f32; 4] }

unsafe fn wic() -> Res<IWICImagingFactory> { CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER).map_err(no("pictures")) }

/// Upright, no larger than `most` on its longer side, as four bytes to a pixel.
unsafe fn upright(f: &IWICImagingFactory, d: &IWICBitmapDecoder, most: u32) -> Res<Pic> {
    let frame = d.GetFrame(0).map_err(no("frame"))?;
    let turn = frame.GetMetadataQueryReader().ok().and_then(|q| {
        let mut v = windows::Win32::System::Com::StructuredStorage::PROPVARIANT::default();
        q.GetMetadataByName(&HSTRING::from("System.Photo.Orientation"), &mut v).ok()?;
        u16::try_from(&v).ok()
    }).unwrap_or(1);
    let how = match turn { 2 => WICBitmapTransformFlipHorizontal, 3 => WICBitmapTransformRotate180, 4 => WICBitmapTransformFlipVertical, 6 => WICBitmapTransformRotate90, 8 => WICBitmapTransformRotate270, _ => WICBitmapTransformRotate0 };
    let (mut w, mut h) = (0, 0);
    frame.GetSize(&mut w, &mut h).map_err(no("size"))?;
    if w == 0 || h == 0 { return Err("empty".into()); }
    let k = (most as f64 / w.max(h) as f64).min(1.0);
    let (nw, nh) = (((w as f64 * k) as u32).max(1), ((h as f64 * k) as u32).max(1));
    let small = f.CreateBitmapScaler().map_err(no("scale"))?;
    small.Initialize(&frame, nw, nh, WICBitmapInterpolationModeFant).map_err(no("scale"))?;
    let even = f.CreateFormatConverter().map_err(no("format"))?;
    even.Initialize(&small, &GUID_WICPixelFormat32bppBGRA, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeCustom).map_err(no("format"))?;
    let flat = f.CreateBitmapFromSource(&even, WICBitmapCacheOnLoad).map_err(no("copy"))?;
    let up = f.CreateBitmapFlipRotator().map_err(no("turn"))?;
    up.Initialize(&flat, how).map_err(no("turn"))?;
    up.GetSize(&mut w, &mut h).map_err(no("size"))?;
    let mut px = vec![0u8; (w * h * 4) as usize];
    up.CopyPixels(std::ptr::null(), w * 4, &mut px).map_err(no("pixels"))?;
    Ok(Pic { px, w: w as i32, h: h as i32 })
}
fn open(path: &str, most: u32) -> Res<Pic> {
    unsafe {
        let f = wic()?;
        let d = f.CreateDecoderFromFilename(&HSTRING::from(path), None, GENERIC_READ, WICDecodeMetadataCacheOnDemand).map_err(no("open"))?;
        upright(&f, &d, most)
    }
}
fn read(bytes: &[u8]) -> Res<Pic> {
    unsafe {
        let f = wic()?;
        let s = f.CreateStream().map_err(no("stream"))?;
        s.InitializeFromMemory(bytes).map_err(no("stream"))?;
        let d = f.CreateDecoderFromStream(&s, std::ptr::null(), WICDecodeMetadataCacheOnDemand).map_err(no("open"))?;
        upright(&f, &d, 10_000)
    }
}

/// Every word Windows can read in it, a line at a time.
fn words(p: &Pic) -> Res<Vec<Vec<Word>>> {
    let engine = OcrEngine::TryCreateFromUserProfileLanguages().map_err(no("reader"))?;
    let most = OcrEngine::MaxImageDimension().unwrap_or(2600) as i32;
    if p.w > most || p.h > most { return Err("too large".into()); }
    let w = DataWriter::new().map_err(no("copy"))?;
    w.WriteBytes(&p.px).map_err(no("copy"))?;
    let bitmap = SoftwareBitmap::CreateCopyFromBuffer(&w.DetachBuffer().map_err(no("copy"))?, BitmapPixelFormat::Bgra8, p.w, p.h).map_err(no("copy"))?;
    let found = engine.RecognizeAsync(&bitmap).and_then(|r| r.get()).map_err(no("reading"))?;
    let mut out = vec![];
    for line in found.Lines().map_err(no("lines"))? {
        let mut row = vec![];
        for w in line.Words().map_err(no("words"))? {
            let (t, r) = (w.Text().map_err(no("word"))?.to_string(), w.BoundingRect().map_err(no("word"))?);
            row.push(Word { text: t, at: [r.X, r.Y, r.Width, r.Height] });
        }
        if !row.is_empty() { out.push(row); }
    }
    Ok(out)
}

/// The same picture with every saved detail in it painted over, or nothing when that can't be made sure of.
pub fn veil(url: &str, kept: &Kept) -> Option<String> {
    let (_, data) = url.split_once(";base64,")?;
    let mut p = read(&util::unbase64(data)?).map_err(|e| util::log(&format!("veil: {e}"))).ok()?;
    let lines = words(&p).map_err(|e| util::log(&format!("veil: {e}"))).ok()?;
    let mut hide: Vec<[f32; 4]> = vec![];
    // An address can go on in the line below, so each line is also read together with the next one.
    for i in 0..lines.len() {
        let run: Vec<&Word> = lines[i].iter().chain(lines.get(i + 1).into_iter().flatten()).collect();
        let (mut text, mut from) = (String::new(), vec![]);
        for w in &run {
            if !text.is_empty() { text.push(' '); }
            from.push(text.len());
            text.push_str(&w.text);
        }
        for (a, b) in kept.places(&text) {
            for (w, start) in run.iter().zip(&from) { if *start < b && start + w.text.len() > a { hide.push(w.at); } }
        }
    }
    if hide.is_empty() { return Some(url.into()); }
    for [x, y, w, h] in hide {
        let (l, t) = ((x as i32 - 4).max(0), (y as i32 - 4).max(0));
        let (r, b) = (((x + w) as i32 + 4).min(p.w), ((y + h) as i32 + 4).min(p.h));
        for row in t..b { for v in &mut p.px[((row * p.w + l) * 4) as usize..((row * p.w + r) * 4) as usize] { *v = 90; } }
    }
    Some(format!("data:image/png;base64,{}", util::base64(&crate::desktop::png(&p.px, p.w, p.h).ok()?)))
}

fn jpeg(from: &str, to: &str) -> Res<(i32, i32)> {
    unsafe {
        let mut p = open(from, 3400)?;
        // Paper is white where a picture is see-through.
        for c in p.px.chunks_exact_mut(4) { let a = c[3] as u32; for v in &mut c[..3] { *v = ((*v as u32 * a + 255 * (255 - a)) / 255) as u8; } }
        let f = wic()?;
        let bmp = f.CreateBitmapFromMemory(p.w as u32, p.h as u32, &GUID_WICPixelFormat32bppBGRA, (p.w * 4) as u32, &p.px).map_err(no("copy"))?;
        let even = f.CreateFormatConverter().map_err(no("format"))?;
        even.Initialize(&bmp, &GUID_WICPixelFormat24bppBGR, WICBitmapDitherTypeNone, None, 0.0, WICBitmapPaletteTypeCustom).map_err(no("format"))?;
        let s = f.CreateStream().map_err(no("save"))?;
        s.InitializeFromFilename(&HSTRING::from(to), GENERIC_WRITE.0).map_err(no("save"))?;
        let enc = f.CreateEncoder(&GUID_ContainerFormatJpeg, std::ptr::null()).map_err(no("save"))?;
        enc.Initialize(&s, WICBitmapEncoderNoCache).map_err(no("save"))?;
        let mut frame = None;
        enc.CreateNewFrame(&mut frame, std::ptr::null_mut()).map_err(no("save"))?;
        let frame = frame.ok_or("save")?;
        frame.Initialize(None).map_err(no("save"))?;
        frame.SetSize(p.w as u32, p.h as u32).map_err(no("save"))?;
        frame.SetPixelFormat(&mut GUID_WICPixelFormat24bppBGR.clone()).map_err(no("save"))?;
        frame.WriteSource(&even, std::ptr::null()).map_err(no("save"))?;
        frame.Commit().map_err(no("save"))?;
        enc.Commit().map_err(no("save"))?;
        Ok((p.w, p.h))
    }
}

/// `Flick.exe --picture words FILE` and `--picture jpeg FILE TO`, for Flick's own tools. One JSON object on the way out.
pub fn serve(args: &[String]) -> i32 {
    unsafe { let _ = CoInitializeEx(None, COINIT_MULTITHREADED); }
    let out = match args {
        [what, path] if what == "words" => open(path, 3600).and_then(|p| words(&p)).map(|l| serde_json::json!({"lines": l.iter().map(|row| {
            let (x, y) = row.iter().fold((f32::MAX, f32::MAX), |m, w| (m.0.min(w.at[0]), m.1.min(w.at[1])));
            let (r, b) = row.iter().fold((0f32, 0f32), |m, w| (m.0.max(w.at[0] + w.at[2]), m.1.max(w.at[1] + w.at[3])));
            serde_json::json!({"text": row.iter().map(|w| w.text.as_str()).collect::<Vec<_>>().join(" "), "box": [x, y, r - x, b - y]})
        }).collect::<Vec<_>>()})),
        [what, path, to] if what == "jpeg" => jpeg(path, to).map(|(w, h)| serde_json::json!({"width": w, "height": h})),
        _ => Err("unknown".into()),
    };
    match out {
        Ok(v) => { println!("{v}"); 0 }
        Err(e) => {
            util::log(&format!("picture: {e}"));
            println!("{}", serde_json::json!({"error": if e.starts_with("reader") { "Windows can’t read words in pictures in your language. Add your language under Windows Settings, Time & language." } else { "That picture can’t be opened. It may be damaged, or a kind Windows can’t show." }}));
            1
        }
    }
}
