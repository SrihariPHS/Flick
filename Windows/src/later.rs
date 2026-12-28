//! The clock for reminders and jobs planned by `later.py`.
//!
//! The Python side works out what the words mean. This side owns the durable list and only
//! releases a due item when the pill is free. A repeating item is advanced before it is released.

use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};

const LATE: i64 = 30 * 60;
pub const FIRED: &str = "It is time for something they asked for earlier";

#[derive(Clone, Debug, Serialize, Deserialize, PartialEq)]
pub struct Item {
    pub id: u64,
    pub say: String,
    #[serde(default)] pub job: String,
    #[serde(default)] pub words: String,
    /// Unix seconds. The Python side supplies local time, which is already resolved there.
    pub at: i64,
    #[serde(default)] pub days: Option<Vec<u8>>,
    #[serde(default)] pub seconds: Option<i64>,
    #[serde(default)] pub monthly: bool,
    /// The original day is kept when a 31st falls in a short month.
    #[serde(default)] pub month_day: Option<u8>,
    #[serde(default)] pub in_flight: bool,
}

impl Item {
    pub fn repeats(&self) -> bool { self.days.is_some() || self.seconds.is_some() || self.monthly }
    /// The next occurrence strictly after `now`. Missed occurrences are deliberately skipped.
    pub fn next_after(&self, now: i64) -> Option<i64> {
        if let Some(step) = self.seconds.filter(|n| *n > 0) {
            let jumps = (now.saturating_sub(self.at) / step).saturating_add(1);
            return self.at.checked_add(jumps.saturating_mul(step));
        }
        let (_, _, _, hour, minute) = civil(self.at);
        if let Some(days) = &self.days {
            if days.is_empty() { return None; }
            let (mut y, mut m, mut d, _, _) = civil(now);
            for _ in 0..370 {
                let candidate = stamp(y, m, d, hour, minute);
                if candidate > now && days.contains(&weekday(y, m, d)) { return Some(candidate); }
                (y, m, d) = add_days(y, m, d, 1);
            }
            return None;
        }
        if self.monthly {
            let wanted = self.month_day.map(u32::from).unwrap_or_else(|| civil(self.at).2);
            let (mut y, mut m, _, _, _) = civil(now);
            for _ in 0..24 {
                let d = wanted.min(days_in_month(y, m));
                let candidate = stamp(y, m, d, hour, minute);
                if candidate > now { return Some(candidate); }
                (y, m) = next_month(y, m);
            }
        }
        None
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Due { pub item: Item, pub late: bool }

#[derive(Debug)]
pub struct Scheduler {
    pub items: Vec<Item>,
    due: Vec<Due>,
    path: Option<PathBuf>,
    next_id: u64,
}

impl Scheduler {
    pub fn empty() -> Self { Self { items: vec![], due: vec![], path: None, next_id: 1 } }
    pub fn load(path: impl AsRef<Path>) -> Self {
        let path = path.as_ref().to_path_buf();
        let items = std::fs::read(&path).ok().and_then(|b| serde_json::from_slice::<Vec<Item>>(&b).ok()).unwrap_or_default();
        let next_id = items.iter().map(|i| i.id).max().unwrap_or(0).saturating_add(1);
        let now = crate::text::now() as i64;
        let due = items.iter().filter(|i| i.in_flight).cloned().map(|item| Due { late: now.saturating_sub(item.at) > LATE, item }).collect();
        Self { items, due, path: Some(path), next_id }
    }
    fn save(&self) {
        let Some(path) = &self.path else { return; };
        let tmp = path.with_extension("json.tmp");
        if let Ok(body) = serde_json::to_vec_pretty(&self.items) {
            if std::fs::write(&tmp, body).is_ok() { let _ = std::fs::rename(tmp, path); }
        }
    }
    pub fn add(&mut self, mut item: Item) -> Result<(), &'static str> {
        if self.items.len() >= 60 { return Err("That is as much as Flick can plan. Take something off the list first."); }
        item.id = self.next_id;
        self.next_id = self.next_id.saturating_add(1);
        if item.monthly && item.month_day.is_none() { item.month_day = Some(civil(item.at).2 as u8); }
        item.seconds = item.seconds.map(|n| n.max(300));
        self.items.push(item);
        self.items.sort_by_key(|i| i.at);
        self.save();
        Ok(())
    }
    pub fn remove_matching(&mut self, which: &str) -> Result<String, String> {
        let words: Vec<String> = which.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| w.len() > 2).map(str::to_owned).collect();
        let hits: Vec<usize> = self.items.iter().enumerate().filter(|(_, i)| !words.is_empty() && words.iter().all(|w| format!("{} {} {}", i.say, i.job, i.words).to_lowercase().contains(w))).map(|(n, _)| n).collect();
        if hits.len() != 1 {
            return Err(if hits.is_empty() { if self.items.is_empty() { "Nothing is planned.".into() } else { "Nothing planned fits that.".into() } } else { format!("More than one fits: {}. Ask which.", hits.iter().map(|n| self.items[*n].say.as_str()).collect::<Vec<_>>().join("; ")) });
        }
        let item = self.items.remove(hits[0]);
        self.due.retain(|d| d.item.id != item.id);
        self.save();
        Ok(format!("Took “{}” off the list.", item.say))
    }
    /// Marks due items and advances repeating ones before anything is started.
    pub fn tick(&mut self, now: i64) {
        let mut changed = false;
        let mut i = 0;
        while i < self.items.len() {
            if self.items[i].at > now { i += 1; continue; }
            let old = self.items[i].clone();
            let late = now.saturating_sub(old.at) > LATE;
            if old.in_flight { i += 1; continue; }
            if old.repeats() {
                if let Some(next) = old.next_after(now) { self.items[i].at = next; }
                else { self.items.remove(i); }
                self.items.get_mut(i).map(|item| item.in_flight = true);
                changed = true;
            } else {
                self.items[i].in_flight = true;
                changed = true;
            }
            if !self.due.iter().any(|d| d.item.id == old.id) { self.due.push(Due { item: old, late }); }
        }
        if changed { self.items.sort_by_key(|x| x.at); self.save(); }
    }
    pub fn take_ready(&mut self, free: bool) -> Option<Due> {
        if !free { return None; }
        let due = self.due.pop()?;
        if let Some(pos) = self.items.iter().position(|item| item.id == due.item.id) {
            if due.item.repeats() { self.items[pos].in_flight = false; }
            else { self.items.remove(pos); }
            self.save();
        }
        Some(due)
    }
    pub fn list(&self) -> String { self.items.iter().map(|i| format!("{}: {}{}", i.say, when(i), if i.job.is_empty() { " (a reminder)" } else { " (a job)" })).collect::<Vec<_>>().join("\n") }
}

fn global() -> &'static Mutex<Scheduler> {
    static S: OnceLock<Mutex<Scheduler>> = OnceLock::new();
    S.get_or_init(|| Mutex::new(Scheduler::load(crate::paths::data_dir().join("later.json"))))
}
pub fn start() { let _ = global(); }
pub fn tick(now: i64) { if let Ok(mut s) = global().lock() { s.tick(now); } }
pub fn take_ready(free: bool) -> Option<Due> { global().lock().ok()?.take_ready(free) }
pub fn items() -> Vec<Item> { global().lock().map(|s| s.items.clone()).unwrap_or_default() }
pub fn remove_id(id: u64) -> bool {
    let Ok(mut s) = global().lock() else { return false; };
    let before = s.items.len();
    s.items.retain(|i| i.id != id);
    s.due.retain(|d| d.item.id != id);
    if s.items.len() != before { s.save(); true } else { false }
}

/// The small host protocol used by later.py. It never exposes the on-disk path to the model.
pub fn host(q: &Value) -> Value {
    let mut s = match global().lock() { Ok(s) => s, Err(_) => return json!({"ok":false,"said":"The later list is busy."}) };
    match q["op"].as_str().unwrap_or("") {
        "add" => {
            let Some(at) = q["at"].as_f64() else { return json!({"ok":false,"said":"It needs a name and a time."}); };
            let say = q["say"].as_str().unwrap_or("").trim();
            if say.is_empty() { return json!({"ok":false,"said":"It needs a name and a time."}); }
            let item = Item { id: 0, say: say.chars().take(120).collect(), job: q["job"].as_str().unwrap_or("").chars().take(1500).collect(), words: q["words"].as_str().unwrap_or("").chars().take(600).collect(), at: at as i64, days: q["days"].as_array().map(|a| a.iter().filter_map(Value::as_u64).map(|n| n as u8).collect()), seconds: q["seconds"].as_i64().or_else(|| q["seconds"].as_f64().map(|n| n as i64)), monthly: q["monthly"].as_bool().unwrap_or(false), month_day: None, in_flight: false };
            match s.add(item) { Ok(()) => json!({"ok":true}), Err(e) => json!({"ok":false,"said":e}) }
        }
        "list" => json!({"ok":true,"said":s.list()}),
        "remove" => match s.remove_matching(q["which"].as_str().unwrap_or("")) { Ok(t) => json!({"ok":true,"said":t}), Err(t) => json!({"ok":false,"said":t}) },
        _ => json!({"ok":false}),
    }
}

fn when(i: &Item) -> String { let (_, _, d, h, m) = civil(i.at); format!("day {d} at {h:02}:{m:02}") }
fn leap(y: i32) -> bool { y % 4 == 0 && (y % 100 != 0 || y % 400 == 0) }
fn days_in_month(y: i32, m: u32) -> u32 { [31, if leap(y) {29} else {28},31,30,31,30,31,31,30,31,30,31][(m - 1) as usize] }
fn next_month(y: i32, m: u32) -> (i32, u32) { if m == 12 {(y + 1, 1)} else {(y, m + 1)} }
fn add_days(mut y: i32, mut m: u32, mut d: u32, n: i32) -> (i32,u32,u32) { for _ in 0..n { d += 1; if d > days_in_month(y,m) { d=1; (y,m)=next_month(y,m); } } (y,m,d) }
fn weekday(y: i32,m:u32,d:u32)->u8 { (days_from_civil(y,m,d)+3).rem_euclid(7) as u8 }
fn stamp_utc(y:i32,m:u32,d:u32,h:u32,min:u32)->i64 { days_from_civil(y,m,d)*86400 + h as i64*3600 + min as i64*60 }
fn civil_utc(ts:i64)->(i32,u32,u32,u32,u32) { let days=ts.div_euclid(86400); let sec=ts.rem_euclid(86400); let (y,m,d)=civil_from_days(days); (y,m,d,(sec/3600) as u32,((sec%3600)/60) as u32) }
#[cfg(not(windows))]
fn stamp(y:i32,m:u32,d:u32,h:u32,min:u32)->i64 { stamp_utc(y,m,d,h,min) }
#[cfg(not(windows))]
fn civil(ts:i64)->(i32,u32,u32,u32,u32) { civil_utc(ts) }
#[cfg(windows)]
fn civil(ts:i64)->(i32,u32,u32,u32,u32) {
    use windows::Win32::Foundation::{FILETIME, SYSTEMTIME};
    use windows::Win32::System::Time::{FileTimeToSystemTime, SystemTimeToTzSpecificLocalTime};
    let ticks = (ts.saturating_add(11_644_473_600)).saturating_mul(10_000_000).max(0) as u64;
    let utc = FILETIME { dwLowDateTime: ticks as u32, dwHighDateTime: (ticks >> 32) as u32 };
    let mut universal = SYSTEMTIME::default(); let mut local = SYSTEMTIME::default();
    unsafe { let _ = FileTimeToSystemTime(&utc, &mut universal); let _ = SystemTimeToTzSpecificLocalTime(None, &universal, &mut local); }
    (local.wYear as i32, local.wMonth as u32, local.wDay as u32, local.wHour as u32, local.wMinute as u32)
}
#[cfg(windows)]
fn stamp(y:i32,m:u32,d:u32,h:u32,min:u32)->i64 {
    use windows::Win32::Foundation::{FILETIME, SYSTEMTIME};
    use windows::Win32::System::Time::{SystemTimeToFileTime, TzSpecificLocalTimeToSystemTime};
    let local = SYSTEMTIME { wYear:y as u16,wMonth:m as u16,wDay:d as u16,wHour:h as u16,wMinute:min as u16,..Default::default() };
    let mut universal = SYSTEMTIME::default(); let mut file = FILETIME::default();
    unsafe { let _ = TzSpecificLocalTimeToSystemTime(None, &local, &mut universal); let _ = SystemTimeToFileTime(&universal, &mut file); }
    let ticks = ((file.dwHighDateTime as u64) << 32) | file.dwLowDateTime as u64;
    ticks as i64 / 10_000_000 - 11_644_473_600
}
// Howard Hinnant's civil-date conversion, kept here to avoid another date dependency.
fn days_from_civil(y:i32,m:u32,d:u32)->i64 { let y=y as i64-(m<=2) as i64; let era=(if y>=0{y}else{y-399})/400; let yoe=y-era*400; let mp=m as i64+if m>2{-3}else{9}; let doy=(153*mp+2)/5+d as i64-1; let doe=yoe*365+yoe/4-yoe/100+doy; era*146097+doe-719468 }
fn civil_from_days(z:i64)->(i32,u32,u32) { let z=z+719468; let era=(if z>=0{z}else{z-146096})/146097; let doe=z-era*146097; let yoe=(doe-doe/1460+doe/36524-doe/146096)/365; let y=yoe+era*400; let doy=doe-(365*yoe+yoe/4-yoe/100); let mp=(5*doy+2)/153; let d=doy-(153*mp+2)/5+1; let m=mp+if mp<10{3}else{-9}; ( (y+(m<=2) as i64) as i32,m as u32,d as u32) }

#[cfg(test)]
mod tests {
    use super::*;
    fn at(y:i32,m:u32,d:u32,h:u32)->i64 { stamp(y,m,d,h,0) }
    #[test] fn weekend_skips_to_monday() { let i=Item{id:1,say:"x".into(),job:String::new(),words:String::new(),at:at(2027,1,8,9),days:Some(vec![0,1,2,3,4]),seconds:None,monthly:false,month_day:None,in_flight:false}; assert_eq!(civil(i.next_after(at(2027,1,8,10)).unwrap()),(2027,1,11,9,0)); }
    #[test] fn thirty_first_is_last_day_in_short_month() { let i=Item{id:1,say:"x".into(),job:String::new(),words:String::new(),at:at(2027,1,31,9),days:None,seconds:None,monthly:true,month_day:Some(31),in_flight:false}; assert_eq!(civil(i.next_after(at(2027,1,31,10)).unwrap()),(2027,2,28,9,0)); }
    #[test] fn missed_two_hour_beat_is_not_replayed() { let i=Item{id:1,say:"x".into(),job:String::new(),words:String::new(),at:at(2027,1,1,9),days:None,seconds:Some(7200),monthly:false,month_day:None,in_flight:false}; assert_eq!(i.next_after(at(2027,1,1,15)),Some(at(2027,1,1,17))); }
    #[test] fn due_waits_until_free_and_once_is_removed() { let mut s=Scheduler::empty();s.add(Item{id:0,say:"x".into(),job:String::new(),words:String::new(),at:10,days:None,seconds:None,monthly:false,month_day:None,in_flight:false}).unwrap();s.tick(10);assert!(s.take_ready(false).is_none());assert!(s.take_ready(true).is_some());assert!(s.take_ready(true).is_none()); }
    #[test] fn late_job_is_marked_for_a_question() { let mut s=Scheduler::empty();s.add(Item{id:0,say:"x".into(),job:"open mail".into(),words:String::new(),at:0,days:None,seconds:None,monthly:false,month_day:None,in_flight:false}).unwrap();s.tick(1801);assert!(s.take_ready(true).unwrap().late); }
    #[test] fn restart_reads_the_same_list() { let p=std::env::temp_dir().join(format!("flick-later-{}.json",std::process::id()));let mut s=Scheduler::load(&p);s.add(Item{id:0,say:"survive".into(),job:String::new(),words:String::new(),at:100,days:None,seconds:None,monthly:false,month_day:None,in_flight:false}).unwrap();assert_eq!(Scheduler::load(&p).items[0].say,"survive");let _=std::fs::remove_file(p); }
}
