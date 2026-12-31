//! Reminders and jobs for a set time. The model works out what the words mean; this keeps the list and the clock.
//!
//! Times are kept as the clock on the wall shows them, in minutes, so nine o'clock stays nine o'clock when summer time
//! begins. Nothing is started here: the app asks what is due once nobody is busy with Flick.

use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::path::PathBuf;
use std::sync::{Mutex, OnceLock};

/// This many minutes late, a job is offered instead of done: the moment may have passed.
const LATE: i64 = 10;
const MOST: usize = 40;

#[derive(Clone, Copy, Debug, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum Every { #[default] Once, Hourly, Daily, Weekdays, Weekly, Monthly }

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct Plan {
    pub say: String,
    /// What to do then. Empty for a reminder.
    #[serde(default)]
    pub task: String,
    pub at: i64,
    #[serde(default)]
    pub every: Every,
    /// The day of the month it was meant for. A 31st comes on the last day of a shorter one.
    #[serde(default)]
    day: u32,
}

impl Plan {
    /// The next time after `now`. Those missed meanwhile are left out.
    fn after(&self, now: i64) -> Option<i64> {
        let step = match self.every {
            Every::Once => return None,
            Every::Hourly => 60,
            Every::Weekly => 7 * DAY,
            Every::Daily | Every::Weekdays => DAY,
            Every::Monthly => {
                let (y, m, _) = date(self.at.max(now).div_euclid(DAY));
                return (0..2).map(|n| { let (y, m) = if m + n > 12 { (y + 1, m + n - 12) } else { (y, m + n) }; days(y, m, self.day.clamp(1, length(y, m))) * DAY + self.at.rem_euclid(DAY) }).find(|t| *t > now && *t > self.at);
            }
        };
        let mut next = self.at + ((now - self.at).max(0) / step + 1) * step;
        while self.every == Every::Weekdays && weekday(next) > 4 { next += DAY; }
        Some(next)
    }
}

#[derive(Default)]
struct List { plans: Vec<Plan>, path: Option<PathBuf> }

impl List {
    fn load(path: Option<PathBuf>) -> List {
        let plans = path.as_ref().and_then(|p| std::fs::read(p).ok()).and_then(|b| serde_json::from_slice(&b).ok()).unwrap_or_default();
        List { plans, path }
    }
    fn save(&mut self) {
        self.plans.sort_by_key(|p| p.at);
        let Some(path) = &self.path else { return };
        // Written beside it first, so a PC that goes off in the middle never leaves half a list.
        let new = path.with_extension("new");
        if serde_json::to_vec_pretty(&self.plans).is_ok_and(|b| std::fs::write(&new, b).is_ok()) { let _ = std::fs::rename(new, path); }
    }
    fn run(&mut self, args: &Value, now: i64) -> Result<String, String> {
        match args["do"].as_str().unwrap_or("") {
            "add" => {
                let say = args["say"].as_str().unwrap_or("").trim();
                if say.is_empty() { return Err("It needs a short name in say.".into()); }
                let at = args["at"].as_str().and_then(parse).ok_or("at has to be like 2026-12-31 17:00, in the PC's own time.")?;
                if at <= now { return Err(format!("That time has passed. It is {} now.", clock(now))); }
                if self.plans.len() >= MOST { return Err("The list is full. Take something off it first.".into()); }
                let every = match args["repeat"].as_str().unwrap_or("") { "" | "no" | "none" => Every::Once, r => serde_json::from_value(r.into()).map_err(|_| "repeat is no, hourly, daily, weekdays, weekly or monthly.")? };
                let task = crate::text::clip(args["task"].as_str().unwrap_or("").trim(), 2000);
                let plan = Plan { say: crate::text::clip(say, 100), task, at, every, day: date(at.div_euclid(DAY)).2 };
                let said = format!("Planned “{}” for {}. Flick has to be running then.", plan.say, when(&plan, now));
                self.plans.push(plan);
                self.save();
                Ok(said)
            }
            "list" if self.plans.is_empty() => Ok("Nothing is planned.".into()),
            "list" => Ok(self.plans.iter().map(|p| format!("{}: {}{}", p.say, when(p, now), if p.task.is_empty() { " (a reminder)" } else { " (a job)" })).collect::<Vec<_>>().join("\n")),
            "remove" => {
                let asked: Vec<String> = crate::text::normalized(args["say"].as_str().unwrap_or("")).split(' ').filter(|w| w.len() > 2).map(str::to_string).collect();
                let fits: Vec<usize> = (0..self.plans.len()).filter(|i| { let p = crate::text::normalized(&format!("{} {}", self.plans[*i].say, self.plans[*i].task)); !asked.is_empty() && asked.iter().all(|w| p.contains(w.as_str())) }).collect();
                match fits[..] {
                    [one] => { let p = self.plans.remove(one); self.save(); Ok(format!("Took “{}” off the list.", p.say)) }
                    [] => Err("Nothing planned fits that. Use list to see what there is.".into()),
                    _ => Err(format!("More than one fits: {}. Ask which.", fits.iter().map(|i| self.plans[*i].say.as_str()).collect::<Vec<_>>().join("; "))),
                }
            }
            _ => Err("do is add, list or remove.".into()),
        }
    }
    /// Takes the first thing that is due, and puts a repeating one down for its next time. True: it is late.
    fn take(&mut self, now: i64, jobs: bool) -> Option<(Plan, bool)> {
        let i = self.plans.iter().position(|p| p.at <= now && (jobs || p.task.is_empty()))?;
        let plan = self.plans[i].clone();
        match plan.after(now) { Some(at) => self.plans[i].at = at, None => { self.plans.remove(i); } }
        self.save();
        let late = now - plan.at > LATE;
        Some((plan, late))
    }
}

fn with<R>(f: impl FnOnce(&mut List) -> R) -> R {
    static LIST: OnceLock<Mutex<List>> = OnceLock::new();
    #[cfg(windows)]
    let path = || Some(crate::util::data_dir().join("later.json"));
    #[cfg(not(windows))]
    let path = || None;
    f(&mut LIST.get_or_init(|| Mutex::new(List::load(path()))).lock().unwrap_or_else(|e| e.into_inner()))
}
pub fn run(args: &Value) -> Result<String, String> { with(|l| l.run(args, now())) }
pub fn take(jobs: bool) -> Option<(Plan, bool)> { with(|l| l.take(now(), jobs)) }
/// Minutes until the next one. None: nothing is planned, so no clock has to run.
pub fn wait() -> Option<i64> { with(|l| l.plans.iter().map(|p| p.at).min()).map(|at| (at - now()).max(0)) }
/// For the menu: what each is and when.
pub fn names() -> Vec<String> { with(|l| l.plans.iter().map(|p| format!("{} · {}", p.say, when(p, now()))).collect()) }
pub fn remove(name: &str) { with(|l| { let now = now(); if let Some(i) = l.plans.iter().position(|p| format!("{} · {}", p.say, when(p, now)) == name) { l.plans.remove(i); l.save(); } }) }

/// Only the person plans something. What a page or a mail says about times is no reason to.
pub fn asked(request: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"(?i)\b(?:remind\w*|reminders?|schedul\w*|planned|every|each|daily|hourly|weekly|monthly|later|tonight|tomorrow|(?:mon|tues|wednes|thurs|fri|satur|sun)days?|midday|noon|midnight|o['’]?clock|timers?|alarms?|wake me|in (?:an?|one|two|three|four|five|six|ten|\d+|half) (?:\w+ )?(?:min\w*|hours?|hrs?|days?|weeks?)|at (?:\d|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve|half|quarter)|\d ?[ap]\.?m)\b").unwrap()).is_match(request)
}
/// The time, for a request that is about one.
pub fn told(request: &str) -> String {
    if asked(request) { format!("It is {} on this PC.\n", clock(now())) } else { String::new() }
}

const DAY: i64 = 24 * 60;
const NAMES: [&str; 7] = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"];

#[cfg(windows)]
fn now() -> i64 {
    let t = unsafe { windows::Win32::System::SystemInformation::GetLocalTime() };
    days(t.wYear as i64, t.wMonth as u32, t.wDay as u32) * DAY + t.wHour as i64 * 60 + t.wMinute as i64
}
#[cfg(not(windows))]
fn now() -> i64 { crate::text::now() as i64 / 60 }

fn parse(s: &str) -> Option<i64> {
    static R: OnceLock<Regex> = OnceLock::new();
    let c = R.get_or_init(|| Regex::new(r"^\s*(\d{4})-(\d\d?)-(\d\d?)[T ](\d\d?):(\d\d)(?::\d\d)?\s*$").unwrap()).captures(s)?;
    let n = |i: usize| c[i].parse::<u32>().ok();
    let (y, m, d, h, min) = (n(1)? as i64, n(2)?, n(3)?, n(4)?, n(5)?);
    ((1..=12).contains(&m) && (1..=length(y, m)).contains(&d) && h < 24 && min < 60).then(|| days(y, m, d) * DAY + (h * 60 + min) as i64)
}
fn hour(at: i64) -> String { format!("{:02}:{:02}", at.rem_euclid(DAY) / 60, at.rem_euclid(DAY) % 60) }
fn clock(at: i64) -> String {
    let (y, m, d) = date(at.div_euclid(DAY));
    format!("{} {y}-{m:02}-{d:02} {}", NAMES[weekday(at)], hour(at))
}
fn when(p: &Plan, now: i64) -> String {
    let (day, today) = (p.at.div_euclid(DAY), now.div_euclid(DAY));
    let (_, m, d) = date(day);
    match p.every {
        Every::Hourly => format!("every hour, next at {}", hour(p.at)),
        Every::Daily => format!("every day at {}", hour(p.at)),
        Every::Weekdays => format!("every weekday at {}", hour(p.at)),
        Every::Weekly => format!("every {} at {}", NAMES[weekday(p.at)], hour(p.at)),
        Every::Monthly => format!("every month on the {}, at {}", p.day, hour(p.at)),
        Every::Once if day == today => format!("today at {}", hour(p.at)),
        Every::Once if day == today + 1 => format!("tomorrow at {}", hour(p.at)),
        Every::Once => format!("{} {d} {} at {}", NAMES[weekday(p.at)], ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"][m as usize - 1], hour(p.at)),
    }
}
fn weekday(at: i64) -> usize { (at.div_euclid(DAY) + 3).rem_euclid(7) as usize }
fn length(y: i64, m: u32) -> u32 { match m { 2 if y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) => 29, 2 => 28, 4 | 6 | 9 | 11 => 30, _ => 31 } }
/// Days since 1970 and back, by Howard Hinnant's method.
fn days(y: i64, m: u32, d: u32) -> i64 {
    let y = if m <= 2 { y - 1 } else { y };
    let (era, m) = (y.div_euclid(400), m as i64);
    let of_year = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d as i64 - 1;
    let of_era = y.rem_euclid(400);
    era * 146_097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719_468
}
fn date(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let (era, of_era) = (z.div_euclid(146_097), z.rem_euclid(146_097));
    let y = (of_era - of_era / 1460 + of_era / 36_524 - of_era / 146_096) / 365;
    let of_year = of_era - (365 * y + y / 4 - y / 100);
    let mp = (5 * of_year + 2) / 153;
    let m = if mp < 10 { mp + 3 } else { mp - 9 };
    (y + era * 400 + (m <= 2) as i64, m as u32, (of_year - (153 * mp + 2) / 5 + 1) as u32)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn t(s: &str) -> i64 { parse(s).unwrap() }
    fn plan(at: &str, every: Every) -> Plan { Plan { say: "x".into(), task: "y".into(), at: t(at), every, day: date(t(at).div_euclid(DAY)).2 } }

    #[test]
    fn the_calendar_is_right() {
        assert_eq!(clock(t("2026-12-31 17:05")), "Thursday 2026-12-31 17:05");
        assert_eq!(clock(t("2028-02-29 00:00")), "Tuesday 2028-02-29 00:00");
        for d in (-1000..60_000).step_by(37) { let (y, m, dd) = date(d); assert_eq!(days(y, m, dd), d); }
        for bad in ["", "tomorrow", "2026-13-01 10:00", "2026-02-30 10:00", "2026-12-31 24:00", "2026-12-31", "17:00"] { assert!(parse(bad).is_none(), "{bad}"); }
    }

    #[test]
    fn each_kind_comes_again_when_it_should() {
        let after = |at: &str, every, now: &str| plan(at, every).after(t(now)).map(clock);
        assert_eq!(after("2026-12-31 09:00", Every::Once, "2026-12-31 09:00"), None);
        assert_eq!(after("2026-12-31 09:00", Every::Daily, "2026-12-31 09:00").unwrap(), "Friday 2027-01-01 09:00");
        assert_eq!(after("2027-01-01 09:00", Every::Weekdays, "2027-01-01 09:01").unwrap(), "Monday 2027-01-04 09:00");
        assert_eq!(after("2026-12-31 09:00", Every::Weekly, "2027-01-20 12:00").unwrap(), "Thursday 2027-01-21 09:00", "missed weeks are left out");
        assert_eq!(after("2026-12-31 09:30", Every::Hourly, "2026-12-31 13:10").unwrap(), "Thursday 2026-12-31 13:30");
        let mut p = plan("2027-01-31 09:00", Every::Monthly);
        for want in ["Sunday 2027-02-28 09:00", "Wednesday 2027-03-31 09:00", "Friday 2027-04-30 09:00"] { p.at = p.after(p.at).unwrap(); assert_eq!(clock(p.at), want); }
        assert_eq!(after("2026-12-05 09:00", Every::Monthly, "2026-12-05 09:00").unwrap(), "Tuesday 2027-01-05 09:00");
    }

    #[test]
    fn a_list_is_kept_across_a_restart_and_each_thing_comes_once() {
        let path = std::env::temp_dir().join(format!("flick-later-{}.json", std::process::id()));
        let now = t("2026-12-31 16:00");
        let mut l = List::load(Some(path.clone()));
        assert_eq!(l.run(&json!({"do": "add", "say": "Call Sam", "at": "2026-12-31 17:00"}), now).unwrap(), "Planned “Call Sam” for today at 17:00. Flick has to be running then.");
        assert!(l.run(&json!({"do": "add", "say": "Open reports", "task": "Open my reports", "at": "2027-01-01 09:00", "repeat": "weekdays"}), now).unwrap().contains("every weekday at 09:00"));
        assert!(l.run(&json!({"do": "add", "say": "Too late", "at": "2026-12-31 15:00"}), now).unwrap_err().contains("Thursday 2026-12-31 16:00"));
        for bad in [json!({"do": "add", "say": "x", "at": "5pm"}), json!({"do": "add", "at": "2027-01-01 09:00"}), json!({"do": "add", "say": "x", "at": "2027-01-01 09:00", "repeat": "yearly"}), json!({"do": "wipe"})] { assert!(l.run(&bad, now).is_err(), "{bad}"); }
        let mut l = List::load(Some(path.clone()));
        assert_eq!(l.plans.len(), 2);
        assert!(l.take(now, true).is_none());
        let (p, late) = l.take(t("2026-12-31 17:00"), true).unwrap();
        assert_eq!((p.say.as_str(), late), ("Call Sam", false));
        assert!(l.take(t("2026-12-31 17:01"), true).is_none(), "only once");
        assert!(l.take(t("2027-01-01 09:05"), false).is_none(), "a job waits while Flick is busy");
        assert!(l.take(t("2027-01-01 09:30"), true).unwrap().1, "half an hour late is offered, not done");
        assert_eq!(clock(l.plans[0].at), "Monday 2027-01-04 09:00");
        assert!(l.run(&json!({"do": "remove", "say": "the dentist"}), now).is_err());
        assert!(l.run(&json!({"do": "remove", "say": "reports"}), now).unwrap().contains("Open reports"));
        assert_eq!(List::load(Some(path.clone())).plans.len(), 0);
        let _ = std::fs::remove_file(path);
    }

    #[test]
    fn only_words_about_time_open_the_list() {
        for yes in ["remind me to call mum", "every weekday at 9 open my reports", "in 20 minutes close Chrome", "tomorrow morning open Outlook", "what have you got planned", "at 5pm tell me to leave", "set a timer for ten minutes", "do that on Fridays"] { assert!(asked(yes), "{yes}"); }
        for no in ["open Notepad", "summarise this page", "reply to Sam and say thanks", "what is on my screen"] { assert!(!asked(no), "{no}"); }
    }
}
