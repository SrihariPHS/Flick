//! What the person hands Flick with a request: files, folders, pictures and words, dropped on the pill, pasted or picked.
//!
//! Reading starts the moment it arrives, while they are still typing, and the request waits for it only if it has to.
//! Whatever can't be read still goes along by its path, so "zip this" or "send this" works with any file.

use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use serde_json::{json, Value};

/// How many things go with one request.
pub const MOST: usize = 5;
/// How long the next request in the same talk can still be about them.
pub const LATELY: Duration = Duration::from_secs(180);
/// Characters of each that the model gets to read.
const LONG: usize = 20_000;
const PICTURES: [&str; 11] = ["png", "jpg", "jpeg", "jfif", "gif", "bmp", "webp", "heic", "heif", "tif", "tiff"];

#[derive(Debug)]
enum Got {
    Words(String),
    /// A copy made for the model: small enough to send quickly, and without what a camera writes into its files.
    Picture(PathBuf),
    /// Only where it is.
    Place(&'static str),
}

#[derive(Debug)]
struct Inner {
    name: String,
    path: Option<PathBuf>,
    got: OnceLock<Got>,
}

impl Drop for Inner {
    fn drop(&mut self) {
        if let Some(Got::Picture(copy)) = self.got.get() { let _ = std::fs::remove_file(copy); }
    }
}

#[derive(Clone, Debug)]
pub struct Given(Arc<Inner>);

impl Given {
    pub fn words(name: &str, text: &str) -> Given {
        Given(Arc::new(Inner { name: name.into(), path: None, got: Got::Words(crate::text::clip(text.trim(), LONG)).into() }))
    }
    pub fn file(path: PathBuf) -> Given {
        let name = path.file_name().map_or_else(|| path.display().to_string(), |n| n.to_string_lossy().into_owned());
        let given = Given(Arc::new(Inner { name, path: Some(path.clone()), got: OnceLock::new() }));
        let filling = given.0.clone();
        std::thread::spawn(move || {
            // A broken file must not leave the request waiting for ever.
            let got = std::panic::catch_unwind(|| read(&path)).unwrap_or(Got::Place("It could not be read."));
            let _ = filling.got.set(got);
        });
        given
    }
    // A clipboard picture has no file name. Own the pixels before returning,
    // then resize and encode on the same kind of worker used for files.
    #[cfg(windows)]
    fn picture(make: impl FnOnce() -> windows::core::Result<PathBuf> + Send + 'static) -> Given {
        let given = Given(Arc::new(Inner { name: "Picture".into(), path: None, got: OnceLock::new() }));
        let filling = given.0.clone();
        std::thread::spawn(move || {
            let got = std::panic::catch_unwind(std::panic::AssertUnwindSafe(make)).ok()
                .and_then(Result::ok).map(Got::Picture).unwrap_or(Got::Place("The picture could not be read."));
            let _ = filling.got.set(got);
        });
        given
    }
    pub fn name(&self) -> &str { &self.0.name }
    /// Judged by its name, so the pill can show it before it has been read.
    pub fn sign(&self) -> char {
        match &self.0.path {
            Some(p) if p.is_dir() => '\u{E8B7}',
            Some(p) if is_picture(p) => '\u{E91B}',
            None if !matches!(self.0.got.get(), Some(Got::Words(_))) => '\u{E91B}',
            _ => '\u{E8A5}',
        }
    }
    fn got(&self) -> &Got { self.0.got.wait() }
}

/// What the pill calls them.
pub fn title(given: &[Given]) -> String {
    match given {
        [] => String::new(),
        [one] => one.name().into(),
        many => format!("{} things", many.len()),
    }
}

/// The words the model reads about them.
pub fn told(given: &[Given]) -> String {
    let mut picture = 0;
    given.iter().map(|g| {
        let head = match &g.0.path { Some(p) => format!("{} ({})", g.0.name, p.display()), None => g.0.name.clone() };
        match g.got() {
            Got::Words(w) => format!("{head}:\n{w}"),
            Got::Picture(_) => { picture += 1; format!("{head}: picture {picture} of those sent with this message") }
            Got::Place(why) => format!("{head}: {why}"),
        }
    }).collect::<Vec<_>>().join("\n\n")
}

/// For a request that is kept to go on with later: where they are, not what is in them.
pub fn places(given: &[Given]) -> String {
    given.iter().filter_map(|g| match &g.0.path {
        Some(p) => Some(format!("Attached file: {}", p.display())),
        None => match g.0.got.get() { Some(Got::Words(w)) => Some(format!("Attached {}:\n{w}", g.0.name)), _ => None },
    }).collect::<Vec<_>>().join("\n")
}

/// One message to the model, with its pictures.
pub fn message(text: String, given: &[Given]) -> Value {
    let mut parts = vec![json!({"type": "text", "text": text, "text_elements": []})];
    parts.extend(given.iter().filter_map(|g| match g.got() { Got::Picture(p) => Some(json!({"type": "localImage", "path": p})), _ => None }));
    json!(parts)
}

/// The same message as Claude takes it: plain words, or words and pictures.
pub fn for_claude(input: &Value) -> Value {
    let text = input[0]["text"].clone();
    let pictures: Vec<Value> = input.as_array().into_iter().flatten().filter(|p| p["type"] == "localImage").filter_map(|p| {
        let path = Path::new(p["path"].as_str()?);
        let kind = if ending(path) == "jpg" { "image/jpeg" } else { "image/png" };
        Some(json!({"type": "image", "source": {"type": "base64", "media_type": kind, "data": crate::text::base64(&std::fs::read(path).ok()?)}}))
    }).collect();
    if pictures.is_empty() { return text; }
    let mut blocks = vec![json!({"type": "text", "text": text})];
    blocks.extend(pictures);
    json!(blocks)
}

fn ending(p: &Path) -> String { p.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default() }
/// A picture as a model can take it: small enough, the right way up, and what kind it is.
#[cfg(windows)]
pub fn small(p: &Path) -> Option<(&'static str, Vec<u8>)> {
    let copy = shot::copy(p).ok()?;
    let data = std::fs::read(&copy).ok();
    let _ = std::fs::remove_file(&copy);
    Some((if ending(&copy) == "jpg" { "image/jpeg" } else { "image/png" }, data?))
}
#[cfg(not(windows))]
pub fn small(p: &Path) -> Option<(&'static str, Vec<u8>)> { Some(("image/png", std::fs::read(p).ok()?)) }
pub fn is_picture(p: &Path) -> bool { PICTURES.contains(&ending(p).as_str()) }

fn read(path: &Path) -> Got {
    if path.is_dir() { return Got::Place("a folder. The files tool can look inside."); }
    let Ok(about) = path.metadata() else { return Got::Place("It could not be opened.") };
    #[cfg(windows)]
    if is_picture(path) {
        match shot::copy(path) {
            Ok(copy) => return Got::Picture(copy),
            Err(e) => crate::util::log(&format!("a picture could not be read: {e}")),
        }
    }
    match crate::filing::document(path) {
        Some(Ok(words)) if !words.trim().is_empty() => return Got::Words(crate::text::clip(words.trim(), LONG)),
        Some(_) => return Got::Place("Its words could not be read. It may hold only pictures of pages."),
        None => {}
    }
    if about.len() <= 2_000_000 {
        if let Some(words) = std::fs::read(path).ok().and_then(|b| decode(&b)) {
            return if words.trim().is_empty() { Got::Place("an empty file.") } else { Got::Words(crate::text::clip(words.trim(), LONG)) };
        }
    }
    Got::Place("a file whose contents were not read. Use its path.")
}

/// Text in the encodings Windows apps save, or None for anything else.
fn decode(b: &[u8]) -> Option<String> {
    if let Some(rest) = b.strip_prefix(&[0xFF, 0xFE]) {
        return Some(String::from_utf16_lossy(&rest.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).collect::<Vec<_>>()));
    }
    if b.contains(&0) { return None; }
    Some(String::from_utf8_lossy(b.strip_prefix(b"\xef\xbb\xbf").unwrap_or(b)).into_owned())
}

/// Copies kept for the model from a run that ended early.
#[cfg(windows)]
pub fn tidy() { let _ = std::fs::remove_dir_all(folder()); }
#[cfg(windows)]
fn folder() -> PathBuf { crate::util::local_dir().join("given") }

#[cfg(windows)]
pub use shot::{taken, Target, What};

#[cfg(windows)]
mod shot {
    use super::*;
    use std::cell::Cell;
    use std::sync::atomic::{AtomicU32, Ordering};
    use windows::core::{implement, w, Interface, Ref, Result, HSTRING, PCWSTR};
    use windows::Win32::Foundation::*;
    use windows::Win32::Graphics::Gdi::{HBITMAP, HPALETTE};
    use windows::Win32::Graphics::Imaging::*;
    use windows::Win32::System::Com::*;
    use windows::Win32::System::DataExchange::RegisterClipboardFormatW;
    use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
    use windows::Win32::System::Ole::*;
    use windows::Win32::System::SystemServices::MODIFIERKEYS_FLAGS;
    use windows::Win32::UI::Shell::*;
    use windows::Win32::UI::WindowsAndMessaging::PostMessageW;

    /// The longest side the models look at; more would only take longer to send.
    const SIDE: u32 = 1568;

    fn factory() -> Result<IWICImagingFactory> {
        unsafe {
            let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
            CoCreateInstance(&CLSID_WICImagingFactory, None, CLSCTX_INPROC_SERVER)
        }
    }

    pub fn copy(path: &Path) -> Result<PathBuf> {
        unsafe {
            let f = factory()?;
            let d = f.CreateDecoderFromFilename(&HSTRING::from(path), None, GENERIC_READ, WICDecodeMetadataCacheOnDemand)?;
            let frame = d.GetFrame(0)?;
            // Phones save pictures lying down and note which way is up.
            let up = frame.GetMetadataQueryReader().ok().map_or(1, |m| {
                let mut v = Default::default();
                let _ = m.GetMetadataByName(w!("/app1/ifd/{ushort=274}"), &mut v);
                u16::try_from(&v).unwrap_or(1)
            });
            let turn = match up { 3 => WICBitmapTransformRotate180, 6 => WICBitmapTransformRotate90, 8 => WICBitmapTransformRotate270, _ => WICBitmapTransformRotate0 };
            let photo = ["jpg", "jpeg", "jfif", "heic", "heif"].contains(&ending(path).as_str());
            save(&f, &frame.cast()?, turn, photo)
        }
    }

    /// Smaller if need be, the right way up, and kept as a PNG, or as a JPEG when it was a photo.
    unsafe fn save(f: &IWICImagingFactory, from: &IWICBitmapSource, turn: WICBitmapTransformOptions, photo: bool) -> Result<PathBuf> {
        static N: AtomicU32 = AtomicU32::new(0);
        let (mut w, mut h) = (0, 0);
        from.GetSize(&mut w, &mut h)?;
        let less = (SIDE as f32 / w.max(h).max(1) as f32).min(1.);
        let small = f.CreateBitmapScaler()?;
        small.Initialize(from, ((w as f32 * less) as u32).max(1), ((h as f32 * less) as u32).max(1), WICBitmapInterpolationModeFant)?;
        let kind = if photo { GUID_WICPixelFormat24bppBGR } else { GUID_WICPixelFormat32bppBGRA };
        let flat = WICConvertBitmapSource(&kind, &small)?;
        // Turning reads the picture out of order, so it is worked out once first.
        let still = f.CreateBitmapFromSource(&flat, WICBitmapCacheOnLoad)?;
        let turned = f.CreateBitmapFlipRotator()?;
        turned.Initialize(&still, turn)?;
        turned.GetSize(&mut w, &mut h)?;
        let _ = std::fs::create_dir_all(folder());
        let to = folder().join(format!("{}-{}.{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed), if photo { "jpg" } else { "png" }));
        let out = f.CreateStream()?;
        out.InitializeFromFilename(&HSTRING::from(to.as_path()), GENERIC_WRITE.0)?;
        let e = f.CreateEncoder(if photo { &GUID_ContainerFormatJpeg } else { &GUID_ContainerFormatPng }, std::ptr::null())?;
        e.Initialize(&out, WICBitmapEncoderNoCache)?;
        let mut page = None;
        e.CreateNewFrame(&mut page, std::ptr::null_mut())?;
        let page = page.ok_or_else(|| windows::core::Error::from(E_FAIL))?;
        page.Initialize(None)?;
        page.SetSize(w, h)?;
        let mut as_is = kind;
        page.SetPixelFormat(&mut as_is)?;
        page.WriteSource(&turned, std::ptr::null())?;
        page.Commit()?;
        e.Commit()?;
        Ok(to)
    }

    fn format(kind: u16, how: TYMED, n: i32) -> FORMATETC {
        FORMATETC { cfFormat: kind, ptd: std::ptr::null_mut(), dwAspect: DVASPECT_CONTENT.0, lindex: n, tymed: how.0 as u32 }
    }
    fn named(name: PCWSTR) -> u16 { unsafe { RegisterClipboardFormatW(name) as u16 } }
    fn has(d: &IDataObject, kind: u16, how: TYMED) -> bool { unsafe { d.QueryGetData(&format(kind, how, -1)).is_ok() } }

    /// Lends what one format holds, and gives it back afterwards.
    fn lend<R>(d: &IDataObject, f: FORMATETC, take: impl FnOnce(&STGMEDIUM) -> Option<R>) -> Option<R> {
        unsafe {
            let mut m = d.GetData(&f).ok()?;
            let r = take(&m);
            ReleaseStgMedium(&mut m);
            r
        }
    }
    fn bytes(m: &STGMEDIUM) -> Option<Vec<u8>> {
        const MOST: usize = 50_000_000;
        unsafe {
            if m.tymed == TYMED_ISTREAM.0 as u32 {
                let s = m.u.pstm.as_ref()?;
                let mut all = vec![];
                let mut part = vec![0u8; 1 << 16];
                loop {
                    let mut n = 0;
                    let _ = s.Read(part.as_mut_ptr() as _, part.len() as u32, Some(&mut n));
                    if n == 0 || all.len() > MOST { return (all.len() <= MOST && !all.is_empty()).then_some(all); }
                    all.extend_from_slice(&part[..n as usize]);
                }
            }
            if m.tymed != TYMED_HGLOBAL.0 as u32 { return None; }
            let size = GlobalSize(m.u.hGlobal);
            let p = GlobalLock(m.u.hGlobal) as *const u8;
            if p.is_null() || size == 0 || size > MOST { return None; }
            let all = std::slice::from_raw_parts(p, size).to_vec();
            let _ = GlobalUnlock(m.u.hGlobal);
            Some(all)
        }
    }
    fn wide(b: &[u8]) -> String {
        String::from_utf16_lossy(&b.chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).take_while(|c| *c != 0).collect::<Vec<_>>())
    }

    /// Files carried by an app that keeps them elsewhere, such as a picture from a web page or something attached to a mail.
    fn carried(d: &IDataObject) -> Vec<Given> {
        let list = lend(d, format(named(CFSTR_FILEDESCRIPTORW), TYMED_HGLOBAL, -1), bytes).unwrap_or_default();
        let (one, at) = (std::mem::size_of::<FILEDESCRIPTORW>(), std::mem::offset_of!(FILEDESCRIPTORW, cFileName));
        let count = list.get(..4).map_or(0, |b| u32::from_le_bytes([b[0], b[1], b[2], b[3]])) as usize;
        (0..count.min(MOST)).filter_map(|i| {
            let name = wide(list.get(4 + i * one + at..4 + (i + 1) * one)?);
            // Only its last part, so that it can't ask to be written somewhere else.
            let name = Path::new(&name).file_name()?.to_string_lossy().replace(':', "_");
            if name.is_empty() || name.to_lowercase().ends_with(".url") { return None; }
            let data = lend(d, format(named(CFSTR_FILECONTENTS), TYMED(TYMED_HGLOBAL.0 | TYMED_ISTREAM.0), i as i32), bytes)?;
            static N: AtomicU32 = AtomicU32::new(0);
            let dir = folder().join(format!("in-{}-{}", std::process::id(), N.fetch_add(1, Ordering::Relaxed)));
            std::fs::create_dir_all(&dir).ok()?;
            let to = dir.join(name);
            std::fs::write(&to, data).ok()?;
            Some(Given::file(to))
        }).collect()
    }

    /// Everything of use in what was dropped or copied, the plainest form first.
    pub fn taken(d: &IDataObject) -> Vec<Given> {
        unsafe {
            let files = lend(d, format(CF_HDROP.0, TYMED_HGLOBAL, -1), |m| {
                let h = HDROP(m.u.hGlobal.0);
                Some((0..DragQueryFileW(h, u32::MAX, None)).map(|i| {
                    let mut name = vec![0u16; DragQueryFileW(h, i, None) as usize + 1];
                    let n = DragQueryFileW(h, i, Some(&mut name)) as usize;
                    Given::file(String::from_utf16_lossy(&name[..n]).into())
                }).collect::<Vec<_>>())
            }).unwrap_or_default();
            if !files.is_empty() { return files; }
        }
        let files = carried(d);
        if !files.is_empty() { return files; }
        if let Some(t) = lend(d, format(CF_UNICODETEXT.0, TYMED_HGLOBAL, -1), bytes).map(|b| wide(&b)).filter(|t| !t.trim().is_empty()) {
            return vec![Given::words("Text", &t)];
        }
        if let Some(data) = lend(d, format(named(w!("PNG")), TYMED_HGLOBAL, -1), bytes) {
            return vec![Given::picture(move || unsafe {
                let f = factory()?;
                let s = f.CreateStream()?;
                s.InitializeFromMemory(&data)?;
                let frame = f.CreateDecoderFromStream(&s, std::ptr::null(), WICDecodeMetadataCacheOnDemand)?.GetFrame(0)?;
                save(&f, &frame.cast()?, WICBitmapTransformRotate0, false)
            })];
        }
        use windows::Win32::UI::WindowsAndMessaging::{CopyImage, IMAGE_BITMAP, LR_CREATEDIBSECTION};
        let bitmap = lend(d, format(CF_BITMAP.0, TYMED_GDI, -1), |m| unsafe {
            CopyImage(HANDLE(m.u.hBitmap.0), IMAGE_BITMAP, 0, 0, LR_CREATEDIBSECTION).ok().map(|b| b.0 as isize)
        });
        let Some(bitmap) = bitmap else { return vec![] };
        vec![Given::picture(move || unsafe {
            let bitmap = HBITMAP(bitmap as _);
            let made = factory().and_then(|f| f.CreateBitmapFromHBITMAP(bitmap, HPALETTE::default(), WICBitmapIgnoreAlpha).map(|b| (f, b)));
            let _ = windows::Win32::Graphics::Gdi::DeleteObject(bitmap.into());
            let (f, made) = made?;
            save(&f, &made.cast()?, WICBitmapTransformRotate0, false)
        })]
    }

    pub enum What { Over, Gone, Here(Vec<Given>) }

    /// Lets the pill be dropped on. It only passes on what happens, as a message to Flick's own window.
    #[implement(IDropTarget)]
    pub struct Target { host: HWND, pill: HWND, message: u32, fits: Cell<bool>, look: Option<IDropTargetHelper> }

    impl Target {
        pub fn add(host: HWND, pill: HWND, message: u32) -> Result<()> {
            unsafe {
                OleInitialize(None)?;
                let look = CoCreateInstance(&CLSID_DragDropHelper, None, CLSCTX_INPROC_SERVER).ok();
                let t: IDropTarget = Target { host, pill, message, fits: Cell::new(false), look }.into();
                RegisterDragDrop(pill, &t)
            }
        }
        fn say(&self, what: What) {
            let p = Box::into_raw(Box::new(what));
            unsafe { if PostMessageW(Some(self.host), self.message, WPARAM(0), LPARAM(p as isize)).is_err() { drop(Box::from_raw(p)); } }
        }
        fn answer(&self, effect: *mut DROPEFFECT) -> DROPEFFECT {
            let e = if self.fits.get() { DROPEFFECT_COPY } else { DROPEFFECT_NONE };
            unsafe { if !effect.is_null() { *effect = e; } }
            e
        }
    }

    impl IDropTarget_Impl for Target_Impl {
        fn DragEnter(&self, data: Ref<'_, IDataObject>, _: MODIFIERKEYS_FLAGS, pt: &POINTL, effect: *mut DROPEFFECT) -> Result<()> {
            let d = data.ok()?;
            self.fits.set(has(d, CF_HDROP.0, TYMED_HGLOBAL) || has(d, named(CFSTR_FILEDESCRIPTORW), TYMED_HGLOBAL) || has(d, CF_UNICODETEXT.0, TYMED_HGLOBAL)
                || has(d, named(w!("PNG")), TYMED_HGLOBAL) || has(d, CF_BITMAP.0, TYMED_GDI));
            let e = self.answer(effect);
            if let Some(l) = &self.look { unsafe { let _ = l.DragEnter(self.pill, d, &POINT { x: pt.x, y: pt.y }, e); } }
            if self.fits.get() { self.say(What::Over); }
            Ok(())
        }
        fn DragOver(&self, _: MODIFIERKEYS_FLAGS, pt: &POINTL, effect: *mut DROPEFFECT) -> Result<()> {
            let e = self.answer(effect);
            if let Some(l) = &self.look { unsafe { let _ = l.DragOver(&POINT { x: pt.x, y: pt.y }, e); } }
            Ok(())
        }
        fn DragLeave(&self) -> Result<()> {
            if let Some(l) = &self.look { unsafe { let _ = l.DragLeave(); } }
            self.say(What::Gone);
            Ok(())
        }
        fn Drop(&self, data: Ref<'_, IDataObject>, _: MODIFIERKEYS_FLAGS, pt: &POINTL, effect: *mut DROPEFFECT) -> Result<()> {
            let d = data.ok()?;
            let e = self.answer(effect);
            if let Some(l) = &self.look { unsafe { let _ = l.Drop(d, &POINT { x: pt.x, y: pt.y }, e); } }
            self.say(What::Here(if self.fits.get() { taken(d) } else { vec![] }));
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn place(name: &str, data: &[u8]) -> (PathBuf, Given) {
        let dir = std::env::temp_dir().join(format!("flick-given-{}-{name}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let p = dir.join(name);
        std::fs::write(&p, data).unwrap();
        (p.clone(), Given::file(p))
    }

    #[test]
    fn words_go_with_where_they_came_from() {
        for (name, data) in [("a.txt", b"Milk and eggs".to_vec()), ("b.md", b"\xef\xbb\xbfMilk and eggs".to_vec()),
            ("c.csv", [0xFF, 0xFE].into_iter().chain("Milk and eggs".encode_utf16().flat_map(u16::to_le_bytes)).collect())] {
            let (p, g) = place(name, &data);
            let said = told(&[g]);
            assert!(said.contains(&p.display().to_string()) && said.ends_with(":\nMilk and eggs"), "{said}");
        }
    }

    #[test]
    fn what_cannot_be_read_still_goes_by_its_path() {
        for (name, data) in [("film.mp4", &b"\0\0\0\x18ftyp"[..]), ("broken.pdf", b"%PDF-1.4 nothing"), ("empty.txt", b""), ("long.docx", b"not a zip")] {
            let (p, g) = place(name, data);
            let said = told(&[g]);
            assert!(said.contains(&p.display().to_string()), "{said}");
        }
        assert!(told(&[Given::file(std::env::temp_dir())]).contains("a folder"));
        assert!(told(&[Given::file("/nowhere/at/all.txt".into())]).contains("could not be opened"));
    }

    #[test]
    fn the_message_carries_words_and_pictures_apart() {
        let copy = std::env::temp_dir().join(format!("flick-given-{}.png", std::process::id()));
        std::fs::write(&copy, b"png").unwrap();
        let g = Given(Arc::new(Inner { name: "Picture".into(), path: None, got: Got::Picture(copy.clone()).into() }));
        let all = [Given::words("Text", "  hello  "), g];
        assert_eq!(told(&all), "Text:\nhello\n\nPicture: picture 1 of those sent with this message");
        assert_eq!(title(&all), "2 things");
        let m = message("What is this?".into(), &all);
        assert_eq!((m[0]["text"].as_str(), m[1]["type"].as_str(), m.as_array().unwrap().len()), (Some("What is this?"), Some("localImage"), 2));
        let c = for_claude(&m);
        assert_eq!((c[0]["text"].as_str(), c[1]["source"]["data"].as_str()), (Some("What is this?"), Some("cG5n")));
        assert_eq!(for_claude(&message("Hi".into(), &[])), json!("Hi"));
        // The copy goes when nothing needs it any more.
        drop(all);
        assert!(!copy.exists());
    }

    #[test]
    fn very_long_words_are_cut() {
        let (_, g) = place("long.txt", "word ".repeat(100_000).as_bytes());
        assert!(told(&[g]).chars().count() < LONG + 500);
    }
}
