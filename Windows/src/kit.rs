//! Flick's own abilities: files with Undo, papers and forms, saved details, guiding and what it was taught.
//!
//! They are the same Python the Mac app runs, so both do the same thing. It runs beside the app as one process that Flick
//! starts and ends, on a copy of Python and PDFium that Flick fetched and checked (`helper.rs`). Each side writes one JSON
//! object a line, as `winkit.py` explains.
//!
//! What it knows of the person's saved details stays here and there. `mask` takes them out of everything on its way to a
//! model, and `fill` puts them in at the last moment.

use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::path::Path;
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::mpsc::{channel, Receiver, Sender};
use std::sync::{Arc, Mutex, OnceLock, RwLock};

use regex::Regex;
use serde_json::{json, Value};

macro_rules! parts { ($($name:literal),+ $(,)?) => { &[$(($name, include_str!(concat!("../../", $name)))),+] } }
/// Every file it needs, carried inside Flick.exe so the two can never be of different versions.
pub const PARTS: &[(&str, &str)] = parts!["winkit.py", "winhands.py", "kit.py", "files.py", "papers.py", "person.py", "taught.py", "coach.py", "watch.py", "journal.py", "hands.py", "desk.py", "web.py", "later.py", "make.py"];
/// What the model is told it can use. `python3 winkit.py menu` writes it, and a test keeps it true.
pub const MENU: &str = include_str!("../res/menu.txt");
/// Started this way, Python looks nowhere but in these folders for what it runs.
pub const START: &str = "import sys;sys.path[:0]=sys.argv[1:3];del sys.argv[1:];import winkit;winkit.main()";

/// Writes the files where Python can read them, and only the ones that differ.
#[cfg_attr(not(windows), allow(dead_code))]
pub fn unpack(to: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(to)?;
    for (name, text) in PARTS {
        let path = to.join(name);
        if std::fs::read(&path).map_or(true, |was| was != text.as_bytes()) { std::fs::write(path, text)?; }
    }
    Ok(())
}

// ------------------------------------------------------------------------------- saved details

#[derive(Default)]
pub struct Kept {
    values: HashMap<String, String>,
    shapes: Vec<(String, Regex)>,
    /// The details are there and can't be read, so no picture can be shown to be free of them.
    locked: bool,
    /// What a model is told: which details exist and what it was taught, never what the details are.
    pub line: String,
    pub taught: String,
}

const FIELD: &str = "= \"";
/// Python's patterns look at the letter before and after without taking it. Here that letter is part of the match and the
/// value itself is group 1, which finds exactly the same places.
fn shape(pattern: &str) -> Option<Regex> {
    let mut core = pattern;
    let (mut before, mut after) = (String::new(), String::new());
    for k in ["d", "w"] {
        if let Some(rest) = core.strip_prefix(&format!(r"(?<!\{k})")) { core = rest; before = format!(r"(?:^|[^\{k}])"); }
        if let Some(rest) = core.strip_suffix(&format!(r"(?!\{k})")) { core = rest; after = format!(r"(?:$|[^\{k}])"); }
    }
    // The whole of a field, for what is too common to hide elsewhere.
    if let Some(rest) = core.strip_prefix(r#"(?<== ")"#).and_then(|c| c.strip_suffix(r#"(?=")"#)) { (core, before, after) = (rest, FIELD.into(), "\"".into()); }
    Regex::new(&format!("(?i){before}({core}){after}")).ok()
}

impl Kept {
    fn of(v: &Value) -> Kept {
        let mut locked = v["locked"] == true;
        let shapes = v["shapes"].as_array().into_iter().flatten().filter_map(|s| {
            let found = shape(s[1].as_str()?);
            if found.is_none() { locked = true; }
            Some((s[0].as_str()?.to_string(), found?))
        }).collect();
        Kept { values: v["values"].as_object().into_iter().flatten().filter_map(|(k, v)| Some((k.clone(), v.as_str()?.to_string()))).collect(),
            shapes, locked, line: v["line"].as_str().unwrap_or("").into(), taught: v["taught"].as_str().unwrap_or("").into() }
    }
    pub fn any(&self) -> bool { self.locked || !self.shapes.is_empty() }
    /// Whether a picture could show one. What is hidden only as the whole of a field is not looked for there.
    fn pictured(&self) -> bool { self.locked || self.shapes.iter().any(|(_, r)| !r.as_str().contains(FIELD)) }
    pub fn has(&self, name: &str) -> bool { self.values.contains_key(name) }
    /// Puts the values into the words of these steps, wherever they are.
    pub fn fill_steps(&self, v: &mut Value) -> Result<(), String> {
        match v {
            Value::String(s) if s.contains("{me.") || s.contains("{Me.") => *s = self.fill(s)?,
            Value::Array(a) => for x in a { self.fill_steps(x)?; },
            Value::Object(o) => for x in o.values_mut() { self.fill_steps(x)?; },
            _ => {}
        }
        Ok(())
    }
    pub fn is_locked(&self) -> bool { self.locked }
    /// Whether these words hold one of the saved values.
    pub fn holds(&self, text: &str) -> bool { self.shapes.iter().any(|(_, r)| r.is_match(text)) }
    pub fn mask(&self, text: &str) -> String {
        let mut text = text.to_string();
        for (name, r) in &self.shapes {
            let (mut out, mut at) = (String::new(), 0);
            while let Some(m) = r.captures_at(&text, at).and_then(|c| c.get(1)) {
                if m.is_empty() { break; }
                out.push_str(&text[at..m.start()]);
                out.push_str(&format!("{{me.{name}}}"));
                at = m.end();
            }
            if at > 0 { out.push_str(&text[at..]); text = out; }
        }
        text
    }
    /// Where the saved values are in these words.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub fn places(&self, text: &str) -> Vec<(usize, usize)> {
        let mut out = vec![];
        for (_, r) in &self.shapes {
            let mut at = 0;
            while let Some(m) = r.captures_at(text, at).and_then(|c| c.get(1)).filter(|m| !m.is_empty()) { out.push((m.start(), m.end())); at = m.end(); }
        }
        out
    }
    /// Puts saved values where the model wrote their names, or says which one there isn't.
    pub fn fill(&self, text: &str) -> Result<String, String> {
        let mut missing = None;
        let out = place().replace_all(text, |c: &regex::Captures| {
            let name = key(&c[1]);
            self.values.get(&name).cloned().unwrap_or_else(|| { missing = Some(name); String::new() })
        }).into_owned();
        match missing { Some(n) => Err(format!("“{n}” is not saved. Ask for it with me.ask, or leave that field empty.")), None => Ok(out) }
    }
}

fn place() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"(?i)\{me\.([\w -]{1,40})\}").unwrap())
}
fn key(name: &str) -> String {
    let word = name.to_lowercase().replace(['_', '-'], " ").split_whitespace().collect::<Vec<_>>().join(" ");
    let word = word.strip_prefix("my ").unwrap_or(&word).to_string();
    match word.as_str() {
        "name" | "fullname" => "full name", "first" => "first name", "surname" | "last" | "family" => "last name", "mobile" | "cell" | "telephone" | "phone number" | "mobile number" => "phone",
        "mail" | "email address" => "email", "home address" | "street address" => "address", "dob" | "birthday" | "birth date" => "date of birth", "zip" | "post code" | "zip code" => "postcode",
        w => w,
    }.into()
}
/// The names of the details some steps would fill in.
pub fn named(v: &Value) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    walk(v, &mut |s| for c in place().captures_iter(s) { let n = key(&c[1]); if !out.contains(&n) { out.push(n); } });
    out
}
fn walk(v: &Value, see: &mut dyn FnMut(&str)) {
    match v {
        Value::String(s) => see(s),
        Value::Array(a) => a.iter().for_each(|x| walk(x, see)),
        Value::Object(o) => o.values().for_each(|x| walk(x, see)),
        _ => {}
    }
}
/// For people: a placeholder a model repeated, in words.
pub fn spoken(text: &str) -> String { place().replace_all(text, |c: &regex::Captures| format!("your {}", key(&c[1]))).into_owned() }

fn store() -> &'static RwLock<Arc<Kept>> {
    static K: OnceLock<RwLock<Arc<Kept>>> = OnceLock::new();
    K.get_or_init(Default::default)
}
pub fn kept() -> Arc<Kept> { store().read().map(|k| k.clone()).unwrap_or_default() }
/// Whether what is saved has been read since Flick started.
pub fn known() -> bool { KNOWN.load(Ordering::Acquire) }
static KNOWN: AtomicBool = AtomicBool::new(false);
/// Something is saved, so it has to be known before anything goes to a model.
pub fn expected() -> bool { std::fs::metadata(crate::paths::kept_dir().join("details")).is_ok_and(|m| m.len() > 0) || std::fs::metadata(crate::paths::kept_dir().join("taught.json")).is_ok_and(|m| m.len() > 0) }
fn keep(v: &Value) { KNOWN.store(true, Ordering::Release); if let Ok(mut k) = store().write() { *k = Arc::new(Kept::of(v)); } }

pub const LEFT_OUT: &str = "[A picture was left out here, because Flick could not make sure that none of their saved details are in it. Work from the text.]";
/// A picture with saved details painted over: the same one when it has none, or nothing when that can't be told.
fn veil(url: &str, kept: &Kept) -> Option<String> {
    if kept.is_locked() { return None; }
    #[cfg(windows)]
    { crate::picture::veil(url, kept) }
    #[cfg(not(windows))]
    { let _ = url; None }
}
/// Everything on its way to a model goes through here: words masked, pictures veiled.
pub fn clean(v: &mut Value, kept: &Kept) {
    if !kept.any() { return; }
    match v {
        Value::String(s) => { if kept.holds(s) { *s = kept.mask(s); } }
        Value::Array(a) => a.iter_mut().for_each(|x| clean(x, kept)),
        Value::Object(o) => {
            if let Some(url) = o.get("imageUrl").or_else(|| o.get("url")).and_then(Value::as_str).filter(|u| u.starts_with("data:")) {
                if !kept.pictured() { return; }
                let to = if o.get("type").is_some_and(|t| t == "inputImage") { "imageUrl" } else { "url" };
                match veil(url, kept) {
                    Some(new) => { o.insert(to.into(), json!(new)); }
                    None => *v = if to == "url" { json!({"type": "text", "text": LEFT_OUT, "text_elements": []}) } else { json!({"type": "inputText", "text": LEFT_OUT}) },
                }
                return;
            }
            o.values_mut().for_each(|x| clean(x, kept));
        }
        _ => {}
    }
}

/// Whether they may be giving a detail to keep, as in “save my phone number, it's 0412…”. `person.told` decides, and no
/// model hears it if so.
pub fn keeps(words: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"(?is)^\W*(?:\w+\W+){0,6}(?:save|remember|store|keep|note|update|change)\b.{0,12}\bmy\b.*[\d@]").unwrap()).is_match(words)
}
/// Whether this tool changes something. The menu marks those with a star.
pub fn changes(name: &str) -> bool { MENU.lines().any(|l| l.strip_prefix(name).is_some_and(|r| r.starts_with('*'))) }

/// The details they asked for in so many words, for the app in front when they said it and no other. “My details” is all
/// that forms usually want, and not a passport. The Mac's twin is `allowed` in person.py.
pub fn allowed(words: &str, kept: &Kept) -> Vec<String> {
    static ASKED: OnceLock<[Regex; 2]> = OnceLock::new();
    let [yes, no] = ASKED.get_or_init(|| [
        Regex::new(r"(?is)\b(?:fill|put|enter|type|add|use|complete|write)\b.{0,60}?\bmy\b(.*)").unwrap(),
        Regex::new(r"(?i)\b(?:don['’]?t|do not|without|never|not)\b").unwrap()]);
    let Some(m) = yes.captures(words).filter(|_| !no.is_match(words)) else { return vec![] };
    // The longer name first, and each word counts once: “my email address” is no street, and “my first name” no surname.
    static KINDS: OnceLock<Vec<(Regex, &[&str])>> = OnceLock::new();
    let kinds = KINDS.get_or_init(|| [
        (r"e-?mails?(?: address(?:es)?)?", &["email"][..]), (r"(?:first|given) name", &["first name"]), (r"(?:last|family) name|surname", &["last name"]), (r"(?:full )?names?", &["full name", "first name", "last name"]),
        (r"date of birth|birthday|dob|birth ?date", &["date of birth", "day of birth", "month of birth", "year of birth"]), (r"post ?code|zip(?: code)?", &["postcode"]),
        (r"(?:phone|telephone|mobile|cell)(?: (?:phone|number))*", &["phone"]), (r"(?:(?:home|street|postal|mailing) )?address", &["address", "street", "suburb", "state", "postcode"]),
    ].into_iter().map(|(r, n)| (Regex::new(&format!(r"(?i)\b(?:{r})\b")).unwrap(), n)).collect());
    static NUMBER: OnceLock<Regex> = OnceLock::new();
    let mut left = m[1].to_lowercase();
    let all = ["details", "info", "information"].iter().any(|w| left.split(|c: char| !c.is_alphanumeric()).any(|x| x == *w));
    let mut out: Vec<String> = if all { kinds.iter().flat_map(|(_, n)| n.iter().map(|n| n.to_string())).collect() } else { vec![] };
    let usual = |n: &str| kinds.iter().any(|(_, k)| k.contains(&n));
    let mut own: Vec<&String> = kept.values.keys().filter(|n| !usual(n)).collect();
    own.sort_by_key(|n| std::cmp::Reverse(n.len()));
    for n in own {
        let Ok(way) = Regex::new(&format!(r"(?i)\b{}\b", regex::escape(n))) else { continue };
        if way.is_match(&left) { left = way.replace_all(&left, "|").into_owned(); out.push(n.clone()); }
    }
    for (way, names) in kinds {
        if way.is_match(&left) { left = way.replace_all(&left, "|").into_owned(); out.extend(names.iter().map(|n| n.to_string())); }
    }
    // “My number” is the phone's. “My passport number” is not.
    if NUMBER.get_or_init(|| Regex::new(r"(?:^|\band|,)\s*number\b").unwrap()).is_match(&left) { out.push("phone".into()); }
    out
}
/// “Remember that my phone number is …”: a detail with a place of its own, and never a note. `person.told` decides the rest.
#[cfg_attr(not(windows), allow(dead_code))]
pub fn detail(words: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    keeps(words) && R.get_or_init(|| Regex::new(r"(?i)\bmy (?:saved |home |street |postal )?(?:phone|mobile|cell|telephone|e-?mail|address|date of birth|birthday|dob|medicare|licen[cs]e|passport|postcode|zip)\b").unwrap()).is_match(words)
}
#[cfg_attr(not(windows), allow(dead_code))]
pub fn secret(words: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"(?i)\b(?:pass ?(?:word|code|phrase)|pin|cvv?|security code|recovery (?:code|key)|api.?key|private key)s?\b(?:\W+(?:is|are|for|the|my|bank|card|phone|number))*\W+\S*\d|\bpass ?(?:word|code|phrase)\b.{0,30}?(?:\bis\b|[:=])|\b(?:\d[ -]?){13,19}\b").unwrap()).is_match(words)
}

// ------------------------------------------------------------------------------- the process

#[cfg(all(windows, not(test)))]
pub fn shared(tell: &dyn Fn(String)) -> Result<Arc<Kit>, String> { crate::helper::kit(tell) }
// A test never reaches what the person at this PC has saved.
#[cfg(any(test, not(windows)))]
pub fn shared(_: &dyn Fn(String)) -> Result<Arc<Kit>, String> { Err("Not on this computer.".into()) }

/// Answers what a tool asks of the app. It may take as long as the person does.
pub type Asks = Arc<dyn Fn(Value) -> Value + Send + Sync>;
struct Waiter { tell: Box<dyn Fn(String) + Send>, asks: Asks, done: Sender<Value> }

pub struct Kit {
    to: Arc<Mutex<Box<dyn Write + Send>>>,
    waiting: Arc<Mutex<HashMap<u64, Waiter>>>,
    next: AtomicU64,
    alive: Arc<AtomicBool>,
    child: Option<Child>,
}
const GONE: &str = "Part of Flick stopped before it finished. Check what was done before trying again.";

impl Kit {
    pub fn start(mut command: Command) -> std::io::Result<Kit> {
        let mut child = command.stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn()?;
        let (Some(to), Some(from)) = (child.stdin.take(), child.stdout.take()) else { return Err(std::io::Error::other("no pipes")) };
        let mut kit = Kit { to: Arc::new(Mutex::new(Box::new(to))), waiting: Arc::default(), next: AtomicU64::new(1), alive: Arc::new(AtomicBool::new(true)), child: Some(child) };
        let (waiting, alive, back) = (kit.waiting.clone(), kit.alive.clone(), kit.to.clone());
        let (ready, is_ready) = channel();
        std::thread::spawn(move || {
            for line in std::io::BufReader::new(from).lines() {
                let Ok(line) = line else { break };
                let Ok(mut v) = serde_json::from_str::<Value>(&line) else { continue };
                if v.get("kept").is_some() { keep(&v["kept"]); continue; }
                if v.get("ready").is_some() { let _ = ready.send(()); continue; }
                if v.get("ask").is_some() {
                    let (q, back) = (v["ask"].take(), back.clone());
                    let asks = waiting.lock().ok().and_then(|w| w.get(&q["of"].as_u64().unwrap_or(0)).map(|w| w.asks.clone()));
                    std::thread::spawn(move || {
                        let id = q["id"].clone();
                        let mut a = asks.map_or(json!({"ok": false, "said": "Open Flick for that."}), |f| f(q));
                        a["answer"] = id;
                        write(&back, &a);
                    });
                    continue;
                }
                let id = v["id"].as_u64().unwrap_or(0);
                let Ok(mut w) = waiting.lock() else { break };
                if let Some(t) = v["tell"].as_str() { if let Some(w) = w.get(&id) { (w.tell)(t.into()); } continue; }
                if let Some(w) = w.remove(&id) { let _ = w.done.send(v["reply"].take()); }
            }
            alive.store(false, Ordering::Release);
            if let Ok(mut w) = waiting.lock() { for (_, w) in w.drain() { let _ = w.done.send(json!({"ok": false, "text": GONE})); } }
        });
        if is_ready.recv_timeout(std::time::Duration::from_secs(20)).is_err() { kit.end(); return Err(std::io::Error::other("it did not start")); }
        Ok(kit)
    }
    #[cfg(windows)]
    pub fn child(&self) -> Option<&Child> { self.child.as_ref() }
    pub fn alive(&self) -> bool { self.alive.load(Ordering::Acquire) }
    /// Starts one thing. Exactly one answer follows on the receiver.
    pub fn call(&self, mut q: Value, tell: impl Fn(String) + Send + 'static, asks: Asks) -> (u64, Receiver<Value>) {
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let (done, answer) = channel();
        q["id"] = json!(id);
        if let Ok(mut w) = self.waiting.lock() { w.insert(id, Waiter { tell: Box::new(tell), asks, done }); }
        if !self.alive() || !write(&self.to, &q) {
            if let Some(w) = self.waiting.lock().ok().and_then(|mut w| w.remove(&id)) { let _ = w.done.send(json!({"ok": false, "text": GONE})); }
        }
        (id, answer)
    }
    pub fn stop(&self, id: u64) { write(&self.to, &json!({"do": "stop", "of": id})); }
    /// The person clicked or typed while they are being guided. Which keys is not known and never sent.
    #[cfg_attr(not(windows), allow(dead_code))]
    pub fn touch(&self, inside: bool, typed: bool, enter: bool) { write(&self.to, &json!({"do": "touch", "inside": inside, "typed": typed, "enter": enter})); }
    fn end(&mut self) { if let Some(mut c) = self.child.take() { let _ = c.kill(); let _ = c.wait(); } }
}
impl Drop for Kit { fn drop(&mut self) { self.end(); } }
fn write(to: &Mutex<Box<dyn Write + Send>>, v: &Value) -> bool { to.lock().is_ok_and(|mut to| writeln!(to, "{v}").and_then(|_| to.flush()).is_ok()) }

/// What a tool came to, in the shape every other tool of Flick's answers in. What starts with `_` is for the session.
pub fn result(id: u64, r: Value) -> Value {
    if let Some(ask) = r.get("ask").filter(|a| a.is_object()) { return json!({"success": true, "_ask": ask, "_of": id, "contentItems": []}); }
    json!({"success": r["ok"] == true, "_kit": {"done": r["done"], "undoable": r["undoable"], "changed": r["changed"], "aside": r["aside"], "over": r["over"], "undo": r["undo"], "detail": r["detail"], "options": r["options"]},
        "contentItems": [{"type": "inputText", "text": r["text"].as_str().unwrap_or("done")}]})
}

/// Things found for them to pick from: what the pill lists, and what a later turn is told so that "the second one" means
/// something. None when the tool found nothing to pick from.
pub fn choices(question: &str, options: &Value) -> Option<(String, String)> {
    let items = options["items"].as_array().filter(|i| !i.is_empty())?;
    let (mut shown, mut told) = (question.to_string(), String::from("Options shown:"));
    for (i, item) in items.iter().enumerate() {
        let of = |key: &str| item[key].as_str().unwrap_or("");
        let price = match of("price") { "" => "Price on their page", p => p };
        shown += &format!("\n{}. {} · {price}", i + 1, of("name"));
        told += &format!("\n{}. {}: {price}. {}", i + 1, of("name"), of("url"));
    }
    Some((shown, told))
}

#[cfg(test)]
pub mod tests {
    #[test]
    fn what_was_found_is_listed_and_remembered_with_its_address() {
        let found = serde_json::json!({"items": [{"name": "Sunrise flight", "price": "$299 each", "url": "https://a.example/book"}, {"name": "Valley flight", "price": "", "url": "https://b.example"}]});
        let (shown, told) = super::choices("Which one?", &found).unwrap();
        assert_eq!(shown, "Which one?\n1. Sunrise flight · $299 each\n2. Valley flight · Price on their page");
        assert!(told.ends_with("2. Valley flight: Price on their page. https://b.example"));
        assert!(super::choices("Which one?", &serde_json::json!(null)).is_none());
    }
    use super::*;

    /// A saved phone number, address and birthday, as `person.py` would send them.
    pub fn sample() -> Kept {
        Kept::of(&json!({"values": {"phone": "0412 345 678", "email": "rosa@lind.example", "address": "12 Elm Street, Newtown NSW 2042"}, "line": "", "taught": "", "locked": false, "shapes": [
            ["address", r"(?<!\w)12[\s,]+Elm[\s,]+(?:Street|st\.?)[\s,]+Newtown[\s,]+NSW[\s,]+2042(?!\w)"], ["address", r"(?<!\w)12[\s,]+Elm[\s,]+(?:Street|st\.?)(?!\w)"], ["email", r"(?<!\w)rosa@lind\.example(?!\w)"],
            ["phone", r"(?<!\d)(?:\+?\d{1,3}[\s()./-]*)?\(?0?[\s()./-]*4[\s()./-]*1[\s()./-]*2[\s()./-]*3[\s()./-]*4[\s()./-]*5[\s()./-]*6[\s()./-]*7[\s()./-]*8(?!\d)"]]}))
    }
    #[test]
    fn saved_details_never_reach_a_model() {
        let k = sample();
        for (from, to) in [("call 0412345678 now", "call {me.phone} now"), ("0412 345 678, 0412-345-678", "{me.phone}, {me.phone}"), ("+61 412 345 678", "{me.phone}"), ("90412345678901", "90412345678901"),
            ("12 elm st. and rosa@lind.example", "{me.address} and {me.email}"), ("112 Elm Street", "112 Elm Street"), ("12 Elm Street, Newtown NSW 2042", "{me.address}"), ("12 Elm Straight", "12 Elm Straight")] {
            assert_eq!(k.mask(from), to);
            assert_eq!(k.places(from).is_empty(), !to.contains("{me."));
        }
        let mut v = json!({"id": 4, "result": {"contentItems": [{"type": "inputText", "text": "e3 Edit \"Phone\" = \"0412 345 678\""}, {"type": "inputImage", "imageUrl": "data:image/png;base64,AAAA"}]}});
        clean(&mut v, &k);
        assert!(!v.to_string().contains("345") && v.to_string().contains("{me.phone}"));
        // Nobody looked at the picture, so it isn't sent.
        assert!(!v.to_string().contains("base64") && v.to_string().contains("left out"));
        let mut plain = json!({"imageUrl": "data:image/png;base64,AAAA", "type": "inputImage"});
        clean(&mut plain, &Kept::default());
        assert!(plain.to_string().contains("base64"));
    }
    #[test]
    fn details_go_in_at_the_last_moment() {
        let k = sample();
        assert_eq!(k.fill("Ring {me.phone} or {me.Email_address}").unwrap(), "Ring 0412 345 678 or rosa@lind.example");
        assert!(k.fill("{me.passport}").unwrap_err().contains("passport"));
        assert_eq!(named(&json!({"steps": [{"set": "e1", "value": "{me.mobile}"}, {"type": "{me.phone}"}, {"type": "{me.dob}"}]})), ["phone", "date of birth"]);
        assert_eq!(spoken("I used {me.phone}."), "I used your phone.");
        let k = Kept::of(&json!({"values": {"passport": "A1234567"}}));
        let has = |w: &str, n: &str| allowed(w, &k).iter().any(|a| a == n);
        assert!(has("Fill this in with my details", "address") && !has("Fill this in with my details", "passport") && has("put my passport number in", "passport") && !has("put my passport number in", "phone"));
        let mail = Kept::of(&json!({"values": {"email": "rosa@lind.example", "address": "1 Fern St"}}));
        assert_eq!(allowed("Enter my email address", &mail), ["email"]);
        assert_eq!(allowed("type my first name", &mail), ["first name"]);
        assert!(allowed("put in my email and address", &mail).iter().any(|n| n == "street") && allowed("put in my email and address", &mail).iter().any(|n| n == "email"));
        assert!(has("put my phone number in there", "phone") && has("put my number in", "phone") && !has("put my phone number in there", "email") && allowed("fill it in without my phone number", &k).is_empty() && allowed("what is my name", &k).is_empty());
        assert!(detail("remember that my phone number is 0412 345 678") && !detail("remember that my train is at 5:30"));
        assert!(secret("my wifi password is tulip") && secret("the pin is 4412") && !secret("my desk is on Pin Oak Drive") && !secret("I like short answers"));
        let named = Kept::of(&json!({"values": {}, "shapes": [["full name", "(?<== \")Rosa[\\s,]+Lind(?=\")"]]}));
        assert_eq!(named.mask("e1 Edit \"Name\" = \"Rosa Lind\"\nRosa Lind wrote"), "e1 Edit \"Name\" = \"{me.full name}\"\nRosa Lind wrote");
    }
    #[test]
    fn a_shape_that_cannot_be_read_blocks_pictures() {
        assert!(Kept::of(&json!({"shapes": [["x", "("]], "values": {}})).is_locked());
    }

    fn python() -> Option<Command> {
        let name = if cfg!(windows) { "python" } else { "python3" };
        Command::new(name).args(["-c", "import sys;sys.exit(sys.version_info<(3,9))"]).status().ok().filter(|s| s.success())?;
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent()?.to_path_buf();
        let home = std::env::temp_dir().join(format!("flick-kit-{}-{:?}", std::process::id(), std::thread::current().id()).replace(['(', ')'], ""));
        let _ = std::fs::remove_dir_all(&home);
        for d in ["home/Downloads", "home/Documents", "data", "bin"] { std::fs::create_dir_all(home.join(d)).ok()?; }
        let mut c = Command::new(name);
        c.args(["-X", "utf8", "-c", START]).arg(&root).arg(root.join("none")).env("FLICK_DATA", home.join("data")).env("FLICK_HOME_FOLDER", home.join("home")).env("FLICK_TRASH", home.join("bin"));
        Some(c)
    }
    fn folder(c: &Command) -> std::path::PathBuf { c.get_envs().find(|(k, _)| *k == "FLICK_HOME_FOLDER").and_then(|(_, v)| v).unwrap().into() }
    fn nobody() -> Asks { Arc::new(|_| json!({"ok": false})) }
    fn ran(r: Receiver<Value>) -> Value { r.recv_timeout(std::time::Duration::from_secs(20)).expect("an answer") }

    #[test]
    fn files_are_sorted_put_back_and_only_thrown_away_after_a_yes() {
        let Some(c) = python() else { return };
        let home = folder(&c);
        for f in ["a.pdf", "b.jpg", "c.mp3"] { std::fs::write(home.join("Downloads").join(f), f).unwrap(); }
        let kit = Kit::start(c).unwrap();
        let (told, tells) = channel();
        let (_, r) = kit.call(json!({"do": "use", "name": "files.sort", "args": {"folder": "Downloads"}}), move |l| { let _ = told.send(l); }, nobody());
        let r = ran(r);
        assert!(r["ok"] == true && r["undoable"] != "" && home.join("Downloads/Documents/a.pdf").exists(), "{r}");
        assert!(tells.recv().unwrap().contains("Downloads"));
        let (_, r) = kit.call(json!({"do": "desk", "args": ["undo"]}), |_| {}, nobody());
        assert!(ran(r)["ok"] == true && home.join("Downloads/a.pdf").exists());
        let (of, r) = kit.call(json!({"do": "use", "name": "files.trash", "args": {"paths": [home.join("Downloads/a.pdf")]}}), |_| {}, nobody());
        let r = ran(r);
        assert!(r["ask"]["question"].as_str().unwrap().contains("a.pdf") && home.join("Downloads/a.pdf").exists(), "{r}");
        assert_eq!(result(of, r)["_of"], json!(of));
        let (_, r) = kit.call(json!({"do": "go", "of": of}), |_| {}, nobody());
        assert!(ran(r)["ok"] == true && !home.join("Downloads/a.pdf").exists());
        // The same yes doesn't count twice.
        let (_, r) = kit.call(json!({"do": "go", "of": of}), |_| {}, nobody());
        assert!(ran(r)["ok"] == false);
    }
    #[test]
    fn when_it_stops_nobody_is_left_waiting() {
        let Some(c) = python() else { return };
        let mut kit = Kit::start(c).unwrap();
        let (_, r) = kit.call(json!({"do": "guide", "app": "x", "steps": [{"on": "Save", "text": "Click Save"}]}), |_| {}, Arc::new(|_| { std::thread::sleep(std::time::Duration::from_secs(3)); json!({}) }));
        kit.end();
        assert!(ran(r)["text"].as_str().unwrap().contains("stopped"));
        let (_, r) = kit.call(json!({"do": "use"}), |_| {}, nobody());
        assert!(ran(r)["ok"] == false);
    }
    #[test]
    fn the_menu_is_the_one_the_tools_have() {
        let Some(_) = python() else { return };
        let root = Path::new(env!("CARGO_MANIFEST_DIR")).parent().unwrap().to_path_buf();
        let out = Command::new(if cfg!(windows) { "python" } else { "python3" }).args(["-X", "utf8", "winkit.py", "menu"]).current_dir(root).output().unwrap();
        assert_eq!(String::from_utf8_lossy(&out.stdout).replace("\r\n", "\n"), MENU.replace("\r\n", "\n"), "run: python3 winkit.py menu > Windows/res/menu.txt");
    }
}
