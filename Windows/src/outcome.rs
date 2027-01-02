//! Deciding what Flick may say happened. It never claims more than it saw.

use serde_json::Value;

#[derive(Debug, Clone, PartialEq)]
pub struct Turn {
    pub result: String,
    pub reply: String,
    pub quote: String,
    pub goal: String,
}

/// Reads the model's final JSON. Anything malformed is a partial result that is never replayed.
pub fn parse(raw: &str) -> Result<Turn, String> {
    let trimmed = raw.trim().trim_start_matches("```json").trim_start_matches("```").trim_end_matches("```").trim();
    let v: Value = serde_json::from_str(trimmed).map_err(|_| "The AI’s answer got cut off. Nothing will be done twice.".to_string())?;
    let get = |k: &str| v.get(k).and_then(|x| x.as_str()).map(str::to_string);
    let result = get("result").unwrap_or_default();
    if !["done", "partial", "ask", "retry", "blocked", "ignore"].contains(&result.as_str()) {
        return Err("The AI’s answer got cut off. Nothing will be done twice.".into());
    }
    let reply = get("reply").unwrap_or_default();
    if reply.chars().count() > 60000 {
        return Err("The AI’s answer was too long.".into());
    }
    Ok(Turn { result, reply, quote: get("quote").unwrap_or_default(), goal: get("goal").unwrap_or_default() })
}

/// Lines in `after` that weren't in `before`.
pub fn new_lines<'a>(before: &str, after: &'a str) -> Vec<&'a str> {
    let old: std::collections::HashSet<&str> = before.lines().map(strip_id).collect();
    after.lines().filter(|l| !old.contains(strip_id(l))).collect()
}

/// Element ids change between reads, so lines are compared without them.
pub fn strip_id(line: &str) -> &str {
    let t = line.trim_start_matches(['+', '-', ' ']);
    if t.starts_with('e') {
        if let Some(sp) = t.find(' ') {
            if t[1..sp].chars().all(|c| c.is_ascii_digit()) {
                return &t[sp + 1..];
            }
        }
    }
    t
}

fn digits_only_change(line: &str, before: &str) -> bool {
    let shape = |s: &str| s.chars().filter(|c| !c.is_ascii_digit()).collect::<String>();
    let s = shape(strip_id(line));
    before.lines().any(|b| shape(strip_id(b)) == s)
}

static NEGATION: &[&str] = &["not ", "n't ", "failed", "error", "unable", "couldn", "cannot", "can't", "denied", "invalid"];

/// The Mac's rule: a result whose wording was already on screen counts only when it sits on
/// a line that is new since the request began. A failure message or a negation containing
/// the same words, a line where only numbers changed, and unrelated new lines never count.
pub fn quote_proves(quote: &str, before: &str, observations: &[String]) -> bool {
    let q = quote.trim();
    if q.chars().count() < 3 {
        return false;
    }
    let ql = q.to_lowercase();
    let negated_quote = NEGATION.iter().any(|n| ql.contains(n));
    for obs in observations.iter().rev() {
        for line in new_lines(before, obs) {
            // What a step says it did, and what went away, are not what is there now.
            if line.starts_with("did: ") || line.starts_with("- ") { continue; }
            let l = line.to_lowercase();
            if !l.contains(&ql) {
                continue;
            }
            if !negated_quote && NEGATION.iter().any(|n| l.contains(n)) {
                continue;
            }
            if digits_only_change(line, before) {
                continue;
            }
            return true;
        }
    }
    false
}

/// The model says that this call completes the request. Taken at its word only for calls whose reply shows whether they worked.
pub fn proves_itself(native: &str, args: &Value) -> bool {
    match native {
        "mark" => true,
        "files" => !crate::filing::LOOKS.contains(&args["do"].as_str().unwrap_or("")),
        // An app or a file. A page can still say that it isn't there.
        "open" => !args["path"].as_str().unwrap_or("").contains("://"),
        "quit_app" => true,
        // Something else may change just then, so a shortcut or a bare place proves nothing. A named control does.
        "act" => args["steps"].as_array().and_then(|s| s.iter().rev().find(|s| s.get("focus").is_none() && s.get("wait").is_none()))
            .is_some_and(|s| s.get("key").is_none() && !["click", "double_click", "right_click"].iter().any(|k| s[*k].is_array()) && s.get("drag").is_none()),
        _ => false,
    }
}
/// A failure, "no visible change" or a new dialog is for the model to judge.
pub fn plainly_worked(native: &str, reply: &str) -> bool {
    static R: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let bad = R.get_or_init(|| regex::Regex::new(r"(?i)dialog|alert|warning|error|can.?t\b|cannot|could ?n.?t|failed|unable|denied|\bnot\b|no longer|new window opened").unwrap());
    if native != "act" { return true; }
    let mut lines = reply.lines();
    let did = lines.next().unwrap_or("");
    let news: Vec<&str> = lines.filter(|l| l.starts_with(['+', '-', '~']) || l.starts_with("# change")).collect();
    did.starts_with("did: ") && !did.contains(" failed") && !did.contains("Stopped") && !reply.contains("steps ran, because") && !news.is_empty()
        && !news.iter().any(|l| !l.starts_with('-') && bad.is_match(l))
}

#[test]
fn a_last_step_is_believed_only_when_its_reply_shows_it() {
    use serde_json::json;
    let click = json!({"steps": [{"set": "Name", "value": "x"}, {"click": "Save"}, {"wait": 200}]});
    assert!(proves_itself("act", &click) && proves_itself("files", &json!({"do": "move"})) && proves_itself("open", &json!({"app": "Notepad"})));
    for (n, a) in [("act", json!({"steps": [{"key": "ctrl+s"}]})), ("act", json!({"steps": [{"click": [1, 2]}]})), ("act", json!({})), ("files", json!({"do": "read"})), ("state", json!({})), ("open", json!({"app": "Edge", "path": "https://x.com"}))] {
        assert!(!proves_itself(n, &a), "{n} {a}");
    }
    assert!(plainly_worked("act", "did: pressed Button \"Save\"\n- e4 Text \"Unsaved\"\n+ e5 Text \"Saved\""));
    for bad in ["did: pressed Button \"Save\"\nNo visible change", "did: step 1 failed: Button \"Save\" is disabled.\n+ e1 x", "did: pressed Button \"Save\"\n# change: a new window opened: \"Save as\"", "did: pressed Button \"Go\"\n+ e5 Text \"Could not connect\"",
        "did: typed 13 characters\n# change: the window can no longer be read"] {
        assert!(!plainly_worked("act", bad), "{bad}");
    }
}

/// Whether typed text is there more often than before. Only letters and digits count: an app may set "47*19=" as "47 × 19=".
pub fn appeared(all: &str, before: &[String], after: &[String]) -> bool {
    let plain = |s: &str| s.chars().filter(|c| c.is_alphanumeric()).flat_map(char::to_lowercase).collect::<String>();
    let all = plain(all);
    let times = |v: &[String]| v.iter().map(|s| plain(s).matches(&all).count()).sum::<usize>();
    all.is_empty() || times(after) > times(before)
}

#[test]
fn text_has_landed_only_when_it_is_there() {
    let v = |s: &[&str]| s.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    assert!(appeared("Milk\nEggs\nBread", &v(&[""]), &v(&["Milk  Eggs  Bread"])) && appeared("47*19=", &v(&["Display is 0"]), &v(&["Expression is 47 × 19="])));
    assert!(appeared("ab", &v(&["ab"]), &v(&["abab"])) && appeared("…", &[], &[]));
    for after in ["d", "", "Milk Eggs"] { assert!(!appeared("Milk\nEggs\nBread", &v(&["Milk Eggs"]), &v(&[after])), "{after}"); }
    assert!(!appeared("ABCDEFGHIJ", &v(&[""]), &v(&["ABCDEF", "6 of 6"])));
    assert!(!plainly_worked("act", "did: typed 15 characters\n# change: the typed text cannot be seen in the window.\n+ e1 Document = \"d\""));
}

/// Whether a box that held `was` and holds `now` took only the start of `all`, as one with room for a few letters does.
pub fn cut_short(all: &str, was: &str, now: &str) -> bool {
    if now == all { return false; }
    let new = now.strip_prefix(was).unwrap_or(now);
    // Values are read up to a length, so a very long one says nothing.
    !new.trim().is_empty() && now.chars().count() < 1900 && new.len() < all.len() && all.starts_with(new)
}

/// Which box took only the start of what was typed, and what it holds. `boxes` are those that changed: what was in them, what
/// is now, and whether the keyboard is in it. One changing beside it, a count of the letters for one, doesn't hide that. A
/// code can go into a row of boxes, one sign in each.
pub fn part_taken(all: &str, boxes: &[(&str, &str, bool)]) -> Option<String> {
    let now = match boxes {
        [(was, now, _)] => Some((*was, *now)),
        _ if boxes.iter().map(|b| b.1).collect::<String>().contains(all) => None,
        _ => boxes.iter().find(|b| b.2 && b.1.chars().count() > 1).map(|b| (b.0, b.1)),
    };
    now.filter(|(was, now)| cut_short(all, was, now)).map(|(_, now)| now.to_string())
}
#[test]
fn a_count_beside_a_full_box_hides_nothing() {
    let all = "ABCDEFGHIJ";
    assert_eq!(part_taken(all, &[("", "ABCD", true), ("", "4", false)]).as_deref(), Some("ABCD"));
    assert_eq!(part_taken(all, &[("", "ABCD", false)]).as_deref(), Some("ABCD"));
    assert!(part_taken(all, &[("", all, true), ("", "10", false)]).is_none() && part_taken(all, &[]).is_none());
    assert!(part_taken("123", &[("", "1", false), ("", "2", false), ("", "3", true)]).is_none(), "a code in a row of boxes");
}

#[test]
fn a_box_that_took_only_the_start_is_told_from_one_that_took_it_all() {
    assert!(cut_short("ABCDEFGHIJK", "", "ABCD") && cut_short("ABCDEFGHIJK", "x ", "x ABCD"));
    assert!(!cut_short("abab", "ab", "abab"), "put in place of what was there");
    for (was, now) in [("", ""), ("", "ABCDEFGHIJK"), ("x", "xABCDEFGHIJK"), ("x", "x"), ("", "12.01.2027"), ("", "•••• (password, never read)")] {
        assert!(!cut_short("ABCDEFGHIJK", was, now), "{was} {now}");
    }
    let long = "a".repeat(2000);
    assert!(!cut_short(&format!("{long}b"), "", &long));
}

/// A failed step that did nothing at all, so what is on screen is still known. The Mac's `foreground.UNRESOLVED`.
pub fn never_began(text: &str) -> bool {
    static R: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let why = text.split_once(" failed: ").map_or(text, |(_, why)| why);
    R.get_or_init(|| regex::Regex::new(r"(?i)switched to background|is disabled|nothing labelled|is not on screen|no menu item|has no option|takes (?:true or false|a number)|goes from .+ to|unknown (?:key|step|id)|no installed app|doesn't exist|would run, not open|be scrolled into view|a question came up first|needs? the window in front|no steps given|malformed stroke|drew nothing|nothing was (?:typed|pressed)|changed or is ambiguous").unwrap())
        .is_match(why.lines().next().unwrap_or(""))
}

#[test]
fn a_step_that_never_began_is_told_from_one_that_may_have() {
    for t in ["did: step 1 failed: Button \"Export\" is disabled. The steps after it did not run.\nNo visible change", "did: pressed Button \"A\"; step 2 failed: no menu item “Export”. The steps after it did not run.", "No installed app is called “Foo”.", "did: step 1 failed: the checkbox \"e4\" changed or is ambiguous. Read the window again before continuing. The steps after it did not run."] {
        assert!(never_began(t), "{t}");
    }
    for t in ["did: step 1 failed: pressed \"Wi-Fi\", but it did not change. The steps after it did not run.", "The person switched to another window after 4 characters, so typing stopped there",
        "did: pressed Button \"Pay is disabled\"; step 2 failed: Edit \"Name\" now says \"Sa\". The steps after it did not run."] {
        assert!(!never_began(t), "{t}");
    }
}

/// Catch a loop during a turn, before the final check ever gets a chance to run.
/// Inspired by BUA Dive's route_watch.rs (MIT, see LICENSE-BUADive.txt). A route must
/// revisit the same results, too. "Next" through different records is useful work.
#[derive(Default)]
pub struct Progress {
    read: Option<u64>,
    route: Vec<u64>,
}

impl Progress {
    pub fn note(&mut self, tool: &str, view: &str, pressed: &[(String, String)]) -> Option<&'static str> {
        use std::hash::{DefaultHasher, Hash, Hasher};
        if !matches!(tool, "state" | "act") || !view.starts_with("# window ")
            || tool == "act" && (pressed.is_empty() || pressed.iter().any(|(_, name)| name.trim().is_empty())) {
            *self = Self::default();
            return None;
        }
        // Only bounded fingerprints survive this call. Ignore changing control ids, focus and clocks.
        let mut key = DefaultHasher::new();
        view.lines().next().hash(&mut key);
        crate::watching::stable(&crate::watching::lines(view)).hash(&mut key);
        if tool == "state" {
            let now = key.finish();
            return (self.read.replace(now) == Some(now)).then_some(
                "This view is unchanged. For a pending result use watch. For off-screen text use state with page:true. Otherwise use a different source of evidence.");
        }
        self.read = None;
        pressed.hash(&mut key);
        if self.route.len() == 12 { self.route.remove(0); }
        self.route.push(key.finish());
        let n = self.route.len();
        let looping = (1..=n / 2).any(|width| {
            let (before, lap) = self.route.split_at(n - width);
            if width == 1 { before.ends_with(&[lap[0], lap[0]]) }
            else { before.ends_with(lap) }
        });
        if !looping { return None; }
        self.route.clear();
        Some("The same controls led back to the same results. Check the first unmet step and take a different route within the request. Look for missing fields, off-screen text or an error. Preserve completed work. Never repeat a submission, denied or uncertain action.")
    }
}

#[test]
fn progress_distinguishes_more_work_from_the_same_work() {
    let mut p = Progress::default();
    let next = [("Button".into(), "Next".into())];
    let page = |i| format!("# window \"Records\"\ne{i} Text \"Record {i}\"");
    for i in 0..50 { assert!(p.note("act", &page(i), &next).is_none()); }
    let last = "# window \"Records\"\ne77 Text \"Record 49\"\ne78 Text \"12:00\"\n# focus: e5";
    assert!(p.note("act", last, &next).is_none());
    assert!(p.note("act", last, &next).is_some());
    assert!(p.note("state", last, &[]).is_none());
    assert!(p.note("state", &page(49), &[]).unwrap().contains("watch"));
    assert!(p.note("watch", "", &[]).is_none());
    assert!(p.note("state", last, &[]).is_none());
    for _ in 0..5 { assert!(p.note("act", last, &[]).is_none()); }
}

/// Same stall rule as the Mac Recovery loop. Keep bounded fingerprints, never screen text.
#[derive(Default)]
pub struct Recovery {
    recent: std::collections::VecDeque<(u64, String)>,
    stalls: usize,
    pub inspecting: bool,
    pub blocked: bool,
}
impl Recovery {
    pub fn advance(&mut self, view: &str, remaining: &str, acted: bool) -> bool {
        use std::hash::{Hash, Hasher};
        if self.blocked || self.inspecting || view.trim().is_empty() || remaining.trim().is_empty() { return false; }
        let mut hash = std::collections::hash_map::DefaultHasher::new();
        for line in view.lines() { strip_id(line).hash(&mut hash); }
        let key = (hash.finish(), remaining.split_whitespace().collect::<Vec<_>>().join(" ").to_lowercase());
        self.stalls = if self.recent.iter().any(|x| x.0 == key.0) { self.stalls+1 } else { 0 };
        if self.recent.contains(&key) || self.stalls >= 2 {
            self.inspecting = acted;
            return acted;
        }
        if self.recent.len()==32 { self.recent.pop_front(); }
        self.recent.push_back(key);
        true
    }
}

#[test]
fn recovery_follows_progress_then_reads_once() {
    let mut r=Recovery::default();
    for i in 0..101 {
        assert!(r.advance(&format!("e1 Row {i}"), "check next", true));
        assert!(!r.inspecting);
    }
    assert!(r.advance("e99 Row 100","check next",true));
    assert!(r.inspecting);
    assert!(!r.advance("another","more",true));
    let cases: Vec<Vec<(String,String,bool)>> = serde_json::from_str(include_str!("../ci/recovery.json")).unwrap();
    for case in cases {
        let mut cycle=Recovery::default();
        for (view,method,expected) in case {
            assert_eq!(cycle.advance(&view,&method,false),expected);
        }
    }
}

/// The outcome Flick reports, from what the model said and what Flick saw.
/// `mutated` means an act or open step really ran.
pub fn settle(turn: &Turn, mutated: bool, used_tools: bool, before: &str, observations: &[String]) -> &'static str {
    match turn.result.as_str() {
        "partial" => "partial",
        "ask" => "ask",
        "retry" => "retry",
        "blocked" => "blocked",
        _ => {
            let proved = quote_proves(&turn.quote, before, observations);
            if mutated {
                if proved { "verified" } else { "reported" }
            } else if used_tools {
                if proved || observations.iter().any(|o| !turn.quote.is_empty() && o.contains(turn.quote.trim())) { "observed" } else { "answer" }
            } else {
                "answer"
            }
        }
    }
}

/// The agent's own words, then what a check left open, as in the Mac's `agent.settle`.
pub fn noted(reply: &str, verdict: &str, gap: &str) -> String {
    let (reply, gap) = (reply.trim(), gap.trim());
    if gap.is_empty() || reply == gap {
        return reply.to_string();
    }
    let label = if verdict == "incomplete" { "Not finished: " } else { "Couldn’t check: " };
    if reply.is_empty() { gap.to_string() } else { format!("{reply}\n\n{label}{gap}") }
}

/// A reply that says it did something on the PC when no tool ran.
pub fn claims_action(reply: &str) -> bool {
    let r = reply.to_lowercase();
    ["i opened", "i've opened", "opened ", "i clicked", "clicked ", "i typed", "typed ", "i closed", "closed ", "i sent", "done.", "i've ", "i have "]
        .iter()
        .any(|w| r.starts_with(w) || r.contains(&format!(" {w}")))
}

/// Whether an app that has just started is at rest, by the milliseconds it has worked in a time in which nothing was asked of it.
pub fn at_rest(worked: u64, meanwhile: std::time::Duration) -> bool {
    worked < 10 && meanwhile >= std::time::Duration::from_millis(200)
}

/// Whether an app will go on refusing to be read: it runs with more rights, or doesn't know the question.
pub fn for_good(code: i32) -> bool {
    matches!(code as u32, 0x80070005 | 0x80070057 | 0x80004001 | 0x80040204)
}

#[cfg(test)]
mod tests {
    #[test]
    fn an_app_is_at_rest_after_a_quiet_moment() {
        use std::time::Duration;
        let ms = Duration::from_millis;
        assert!(super::at_rest(0, ms(200)) && super::at_rest(9, ms(3000)));
        assert!(!super::at_rest(0, ms(199)), "too short to tell");
        assert!(!super::at_rest(16, ms(3000)), "it was still loading");
    }

    #[test]
    fn a_window_that_may_not_be_read_is_not_asked_again() {
        for never in [0x80070005u32, 0x80004001] { assert!(super::for_good(never as i32)); }
        for not_yet in [0x80040201u32, 0x80131505, 0x80004005, 0x80010108] { assert!(!super::for_good(not_yet as i32)); }
    }

    use super::*;

    #[test]
    fn parses_strict_json() {
        let t = parse(r#"{"result":"done","reply":"Typed it.","quote":"Hello","goal":"type hello"}"#).unwrap();
        assert_eq!(t.result, "done");
        assert!(parse("Sure! I did it.").is_err());
        assert!(parse(r#"{"result":"great","reply":""}"#).is_err());
    }

    #[test]
    fn the_agents_own_words_survive_the_check() {
        assert_eq!(noted("Wrote the plan.", "incomplete", "No dates."), "Wrote the plan.\n\nNot finished: No dates.");
        assert_eq!(noted("Wrote the plan.", "uncertain", "The train times."), "Wrote the plan.\n\nCouldn’t check: The train times.");
        assert_eq!(noted("Wrote the plan.", "uncertain", " "), "Wrote the plan.");
    }

    #[test]
    fn only_new_lines_prove_a_result() {
        let before = "e1 Edit \"Text editor\" = \"\"\ne2 Text \"Status: Not complete\"";
        let after = vec!["e7 Edit \"Text editor\" = \"Hello from Flick\"\ne8 Text \"Status: Not complete\"".to_string()];
        assert!(quote_proves("Hello from Flick", before, &after));
        // Already on screen before the request: proves nothing.
        assert!(!quote_proves("Not complete", before, &after));
    }

    #[test]
    fn negations_and_number_changes_never_count() {
        let before = "e1 Text \"Items: 3\"";
        let after = vec!["e1 Text \"Items: 4\"\ne2 Text \"Message not sent\"".to_string()];
        assert!(!quote_proves("Items", before, &after));
        assert!(!quote_proves("Message", before, &after));
        assert!(!quote_proves("sent", before, &after));
    }

    #[test]
    fn unverified_changes_are_reported_not_done() {
        let t = Turn { result: "done".into(), reply: "Sent.".into(), quote: "".into(), goal: "".into() };
        assert_eq!(settle(&t, true, true, "", &[]), "reported");
        assert_eq!(settle(&t, false, false, "", &[]), "answer");
        let t2 = Turn { quote: "Saved".into(), ..t.clone() };
        assert_eq!(settle(&t2, true, true, "", &["e1 Text \"Saved\"".into()]), "verified");
        let t3 = Turn { result: "blocked".into(), ..t };
        assert_eq!(settle(&t3, true, true, "", &[]), "blocked");
    }

    #[test]
    fn spots_unbacked_claims() {
        assert!(claims_action("I opened Notepad and typed it."));
        assert!(!claims_action("Paris is the capital of France."));
    }
}

#[test]
fn a_button_handed_to_another_row_is_told_from_one_that_stayed() {
    let button = (300, 100, 120);
    let row = |who: &'static str, top| vec![(1, (0, top, top + 400), "Messages"), (2, (10, 101, 117), who), (7, button, "Delete"), (3, (10, 131, 147), "Draft to Sam")];
    let read = |v: Vec<(u32, (i32, i32, i32), &'static str)>| beside(v.into_iter(), 7, button);
    assert_eq!(read(row("Draft to Priya", 0)), ["Draft to Priya"]);
    assert_ne!(read(row("Draft to Priya", 0)), read(row("Tax return", 0)));
    assert_eq!(read(row("Draft to Priya", 0)), read(row("Draft to Priya", 40)));
}

/// What is written on the same line as a control, left to right, from (left, top, bottom) of each. A list can hand one
/// row's button to another while a person is still being asked about it, and "Delete" says the same in every row.
pub fn beside<'a>(all: impl Iterator<Item = (u32, (i32, i32, i32), &'a str)>, id: u32, at: (i32, i32, i32)) -> Vec<String> {
    let (_, top, bottom) = at;
    let mut near: Vec<(i32, &str)> = all.filter(|(other, (_, t, b), said)| {
        let middle = (t + b) / 2;
        // A list or a pane around the row is much taller than anything written in it.
        *other != id && !said.is_empty() && middle >= top && middle < bottom && b - t <= 2 * (bottom - top)
    }).map(|(_, r, said)| (r.0, said)).collect();
    near.sort_unstable();
    // A share done, how long ago, a call's timer: these move by themselves, so they tell no row from another.
    static TICKS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let ticks = TICKS.get_or_init(|| regex::Regex::new(r"(?i)\b\d+ ?%|\b(?:just now|\d+ ?(?:s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?|d|days?) ago)\b|^0:[0-5]\d$").unwrap());
    near.into_iter().map(|(_, said)| ticks.replace_all(said, "~").into_owned()).collect()
}

/// The first box that no longer holds what it held: "Send" was allowed for that recipient and those words.
/// `whole`: nothing was left out of `now`, so a box that is missing has gone.
pub fn rewritten<'a>(asked: &[(&'a str, &str)], now: &[(&str, &str)], whole: bool) -> Option<&'a str> {
    let held = |all: &[(&str, &str)], name: &str| all.iter().filter(|b| b.0 == name).map(|b| b.1.split_whitespace().collect::<Vec<_>>().join(" ")).collect::<Vec<_>>();
    asked.iter().map(|b| b.0).find(|name| {
        let (was, is) = (held(asked, name), held(now, name));
        was.iter().zip(&is).any(|(a, b)| a != b) || whole && is.len() < was.len()
    })
}

/// Whether other items are selected now. Items the earlier read never reached tell nothing.
pub fn reselected(asked: &[(&str, bool)], now: &[(&str, bool)]) -> bool {
    let chosen = |all: &[(&str, bool)], name: &str| all.iter().any(|i| i.0 == name && i.1);
    asked.iter().any(|i| i.1 && !chosen(now, i.0)) || now.iter().any(|i| i.1 && !chosen(asked, i.0) && asked.iter().any(|a| a.0 == i.0))
}

#[test]
fn another_selection_is_told_from_a_longer_read() {
    let asked = [("Draft to Priya", true), ("Tax return", false)];
    assert!(!reselected(&asked, &asked));
    assert!(!reselected(&asked, &[("Draft to Priya", true), ("Tax return", false), ("Further down", true)]));
    assert!(reselected(&asked, &[("Draft to Priya", false), ("Tax return", true)]));
    assert!(reselected(&asked, &[("Draft to Priya", true), ("Tax return", true)]));
    assert!(reselected(&asked, &[("Tax return", false)]));
}

#[test]
fn a_send_is_for_what_the_boxes_held() {
    let asked = [("To", "Alice"), ("Message", "On my\r\nway"), ("", "x")];
    assert_eq!(rewritten(&asked, &[("To", "Alice"), ("Message", "On my\nway "), ("", "x")], true), None);
    assert_eq!(rewritten(&asked, &[("To", "Bob"), ("Message", "On my way"), ("", "x")], true), Some("To"));
    assert_eq!(rewritten(&asked, &[("To", "Alice"), ("Message", "No"), ("", "x")], false), Some("Message"));
    // Past the end of a short read it isn't known to have gone.
    assert_eq!(rewritten(&asked, &[("To", "Alice")], false), None);
    assert_eq!(rewritten(&asked, &[("To", "Alice")], true), Some("Message"));
    assert_eq!(rewritten(&asked[..1], &[("To", "Alice"), ("Cc", "Bob")], true), None);
}

#[test]
fn what_ticks_beside_a_control_does_not_make_it_another_row() {
    let row = |cells: &[&str]| beside(cells.iter().enumerate().map(|(i, s)| (i as u32 + 2, (10 * i as i32, 10, 34), *s)), 1, (0, 10, 34));
    for (was, now) in [(["Upload", "43 %"], ["Upload", "44 %"]), (["Call", "0:41"], ["Call", "0:42"]), (["Priya", "2 min ago"], ["Priya", "3 min ago"]), (["Sync", "just now"], ["Sync", "1 sec ago"])] {
        assert_eq!(row(&was), row(&now), "{was:?}");
    }
    // Numbers can be all that tells rows apart.
    for (was, now) in [(["Invoice 1042", "Open"], ["Invoice 1043", "Open"]), (["Alice", "$43"], ["Alice", "$44"]), (["Standup", "10:00"], ["Standup", "11:00"]), (["Alice", "43 %"], ["Bob", "43 %"])] {
        assert_ne!(row(&was), row(&now), "{was:?}");
    }
}

#[test]
fn edge_context_click_is_not_evidence_of_completion() {
    use serde_json::json;
    for k in ["right_click", "double_click"] {
        let args = json!({"steps":[{(k):[20,45]},{"wait":100}],"last":true});
        assert!(!proves_itself("act", &args), "{args}");
    }
    assert!(proves_itself("act",&json!({"steps":[{"click":"Save"}]})));
}
