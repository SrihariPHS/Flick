//! Several Flicks share one screen, pointer and keyboard, so one of them has it at a time: from its first step in
//! front until its task ends or waits for the person.

use std::sync::{Condvar, Mutex, MutexGuard};
use std::time::Duration;

struct Turn {
    owner: u64,
    last: u64,
    /// How often it has gone from one Flick to another.
    changes: u64,
}
static SCREEN: (Mutex<Turn>, Condvar) = (Mutex::new(Turn { owner: 0, last: 0, changes: 0 }), Condvar::new());

fn screen() -> MutexGuard<'static, Turn> {
    SCREEN.0.lock().unwrap_or_else(|e| e.into_inner())
}

/// Lets another Flick use the screen.
pub fn leave(desk: u64) {
    let mut t = screen();
    if t.owner == desk {
        t.owner = 0;
        SCREEN.1.notify_all();
    }
}

/// What to pass to `take` for a task that starts now. While another Flick is at work, what is in front is its doing.
pub fn now(desk: u64) -> u64 {
    let t = screen();
    if t.owner != 0 && t.owner != desk { u64::MAX } else { t.changes }
}

/// Waits for the screen. `seen` is what `now` said when this Flick last knew what was in front, and `front` is
/// whether the step depends on that.
pub fn take(desk: u64, seen: &mut u64, front: bool, over: impl Fn() -> bool, waiting: impl Fn()) -> Result<(), String> {
    let mut t = screen();
    let mut told = false;
    while t.owner != 0 && t.owner != desk {
        if over() {
            return Err("Stopped by the user. Do nothing more.".into());
        }
        if !std::mem::replace(&mut told, true) {
            waiting();
        }
        t = SCREEN.1.wait_timeout(t, Duration::from_millis(200)).unwrap_or_else(|e| e.into_inner()).0;
    }
    if over() {
        return Err("Stopped by the user. Do nothing more.".into());
    }
    if t.last != desk && front && (told || t.changes != *seen) {
        return Err("Another Flick used the screen since, so “front” may be the wrong window. Name the app.".into());
    }
    if t.last != desk {
        t.changes += 1;
    }
    t.owner = desk;
    t.last = desk;
    *seen = t.changes;
    Ok(())
}

#[test]
fn one_flick_has_the_screen_at_a_time() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let still = || false;
    let (mut a, mut b) = (now(1), now(2));
    assert!(take(1, &mut a, true, still, || ()).is_ok(), "the first to start knows what is in front");
    assert!(take(1, &mut a, true, still, || ()).is_ok(), "and keeps it");
    // The second waits, and hears about it once.
    let done = std::sync::Arc::new(AtomicBool::new(false));
    let d = done.clone();
    let second = std::thread::spawn(move || {
        let told = std::cell::Cell::new(0);
        let r = take(2, &mut b, false, || false, || told.set(told.get() + 1));
        d.store(true, Ordering::SeqCst);
        (r, told.get(), b)
    });
    std::thread::sleep(Duration::from_millis(450));
    assert!(!done.load(Ordering::SeqCst));
    leave(2);
    assert_eq!(screen().owner, 1, "only the one that has it can give it up");
    leave(1);
    let (r, told, mut b) = second.join().unwrap();
    assert!(r.is_ok() && told == 1);
    // A stopped task gives up waiting.
    assert!(take(1, &mut a, false, || true, || ()).unwrap_err().contains("Stopped"));
    assert_eq!(now(1), u64::MAX, "a task that starts now can't know what is in front");
    leave(2);
    assert!(take(1, &mut a, true, still, || ()).unwrap_err().contains("Name the app"));
    assert!(take(1, &mut a, false, still, || ()).is_ok());
    leave(1);
    // A new task looks at the screen as it is.
    b = now(2);
    assert!(take(2, &mut b, true, still, || ()).is_ok());
    leave(2);
}
/// The one object a model answers with, and its own text. Now and then a model says something first ("I'll close the tip:"),
/// and that is no reason to fail. Of several only the first counts: what follows a control was made up without its result.
pub fn answer(text: &str) -> Option<(serde_json::Value, String)> {
    let meant = |v: &serde_json::Value| v["tool"].is_string() || v["result"].is_string();
    let mut at = text.find('{')?;
    loop {
        let mut all = serde_json::Deserializer::from_str(&text[at..]).into_iter::<serde_json::Value>();
        let end = if let Some(Ok(v)) = all.next() {
            if meant(&v) || at == 0 { return Some((v, text[at..at + all.byte_offset()].into())); }
            all.byte_offset()
        } else {
            let (even, end) = closed(&text[at..])?;
            if let Some(v) = serde_json::from_str(&even).ok().filter(meant) { return Some((v, even)); }
            end
        };
        // What is inside an object belongs to it. An example in there is nothing to do.
        at += end;
        at += text[at..].find('{')?;
    }
}

/// The same text without a closing bracket that closes nothing, which a model writes now and then after a long text. What
/// was cut off stays wrong: half of a request is never made up. Also how much of the text that is.
fn closed(text: &str) -> Option<(String, usize)> {
    let (mut open, mut out, mut quoted, mut skip) = (vec![], String::new(), false, false);
    for (at, c) in text.char_indices() {
        if quoted {
            if skip { skip = false } else if c == '\\' { skip = true } else if c == '"' { quoted = false }
        } else {
            match c {
                '"' => quoted = true,
                '{' => open.push('}'),
                '[' => open.push(']'),
                '}' | ']' if open.last() == Some(&c) => { open.pop(); }
                '}' | ']' => continue,
                _ => {}
            }
        }
        out.push(c);
        if open.is_empty() { return Some((out, at + c.len_utf8())); }
    }
    None
}

#[test]
fn a_few_words_before_the_answer_do_no_harm() {
    let said = ": dismiss the popup first.\n\n{\"tool\":\"flick_pc_act\",\"arguments\":{\"steps\":[{\"click\":\"e189\"}]}}";
    assert_eq!(answer(said).unwrap().0["arguments"]["steps"][0]["click"], "e189");
    assert_eq!(answer("{\"tool\":\"a\",\"arguments\":{}}\n{\"result\":\"done\"}").unwrap(), (serde_json::json!({"tool":"a","arguments":{}}), "{\"tool\":\"a\",\"arguments\":{}}".to_string()));
    // One bracket too many at the end of a long text.
    let stray = r#"{"tool":"flick_pc_act","arguments":{"steps":[{"key":"ctrl+n"},{"type":"He said \"}]\" and left."}]}]}"#;
    assert_eq!(answer(stray).unwrap().0["arguments"]["steps"][1]["type"], "He said \"}]\" and left.");
    assert!(answer(r#"{"tool":"flick_pc_act","arguments":{"steps":[{"type":"cut o"#).is_none() && answer(r#"{"tool":"flick_pc_act","arguments":{"steps":[{"type":"a"}"#).is_none());
    // An example inside something else is no request, and what comes after it is the answer.
    let shown = "Example only: {\"example\":{\"tool\":\"flick_pc_act\",\"arguments\":{}}}\n{\"result\":\"blocked\"}";
    assert_eq!(answer(shown).unwrap().0["result"], "blocked");
    assert!(answer("See {\"example\":{\"tool\":\"flick_pc_act\",\"arguments\":{}}}").is_none());
    assert_eq!(answer("In {braces} first. {\"result\":\"done\"}").unwrap().0["result"], "done");
    assert!(answer("I can't {really} do that").is_none() && answer("").is_none());
}

