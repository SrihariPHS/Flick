//! Numbered notes over the screen, and several Flicks in a row: everything about them that needs no Windows.
//! A port of the Mac's `Markup.swift`, `Follow.swift` and the commands in `Flicks.swift`.

use std::sync::OnceLock;

use regex::Regex;

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Area {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}

impl Area {
    pub fn new(x: f32, y: f32, w: f32, h: f32) -> Area {
        Area { x, y, w, h }
    }
    pub fn right(&self) -> f32 {
        self.x + self.w
    }
    pub fn bottom(&self) -> f32 {
        self.y + self.h
    }
    pub fn grow(&self, n: f32) -> Area {
        Area::new(self.x - n, self.y - n, self.w + n * 2.0, self.h + n * 2.0)
    }
    pub fn shared(&self, o: &Area) -> f32 {
        let (w, h) = (self.right().min(o.right()) - self.x.max(o.x), self.bottom().min(o.bottom()) - self.y.max(o.y));
        if w > 0.0 && h > 0.0 { w * h } else { 0.0 }
    }
    pub fn has(&self, x: f32, y: f32) -> bool {
        x >= self.x && y >= self.y && x < self.right() && y < self.bottom()
    }
    pub fn middle(&self) -> (f32, f32) {
        (self.x + self.w / 2.0, self.y + self.h / 2.0)
    }
    /// How far two boxes are the same one: 1 is identical.
    pub fn alike(&self, o: &Area) -> f32 {
        let n = self.shared(o);
        n / (self.w * self.h + o.w * o.h - n).max(1.0)
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Spot {
    At(Area),
    Moving,
    Away,
    /// Its whole window is out of sight, under another app or minimised.
    Behind,
}
impl Spot {
    pub fn out(&self) -> bool {
        matches!(self, Spot::Away | Spot::Behind)
    }
}

/// Which end of the pill's place a drop keeps: -1 left, 1 right, 0 the middle. By a screen edge it stays in that corner.
pub fn lean(left: f32, right: f32, from: f32, to: f32, near: f32) -> i32 {
    if left - from < near { -1 } else if to - right < near { 1 } else { 0 }
}

/// One step of a note towards where its thing is now. Some apps say that only a few times a second, and it glides over the gaps.
pub fn glide(from: &Area, to: &Area) -> Area {
    let step = |a: f32, b: f32| if (b - a).abs() < 1.5 { b } else { a + (b - a) * 0.55 };
    Area { x: step(from.x, to.x), y: step(from.y, to.y), ..*to }
}

/// How long a note stays through a page that doesn't answer, and under something that is only passing, in seconds.
pub const PATIENCE: f32 = 1.2;
pub const PASSING: f32 = 0.2;

/// The labels that can stay where they are beside their things: on the screen, still the right size and off each other.
pub fn keep(labels: &[Area], sizes: &[(f32, f32)], area: &Area) -> Vec<Option<Area>> {
    let mut fixed: Vec<Area> = vec![];
    labels.iter().zip(sizes).map(|(l, z)| {
        let on = l.x >= area.x - 8.0 && l.y >= area.y - 8.0 && l.right() <= area.right() + 8.0 && l.bottom() <= area.bottom() + 8.0;
        let ok = l.w > 0.0 && (l.w - z.0).abs() < 0.5 && (l.h - z.1).abs() < 0.5 && on && !fixed.iter().any(|f| f.shared(l) > 0.0);
        ok.then(|| { fixed.push(*l); *l })
    }).collect()
}

#[derive(Clone, Debug, PartialEq)]
pub struct Note {
    pub id: u32,
    pub text: String,
    /// In screen pixels.
    pub area: Area,
    pub label: Area,
    pub spot: Spot,
    /// The window it is in, as a number.
    pub window: isize,
}

pub const MOST: usize = 12;
pub const BADGE: f32 = 26.0;

/// "Exposure: how bright the picture is" has a name and an explanation. Anything else is one or the other.
pub fn parts(text: &str) -> (String, String) {
    for (mark, most) in [(": ", 44), (". ", 52), (" – ", 44)] {
        if let Some((name, more)) = text.split_once(mark) {
            let more = more.trim();
            if name.chars().count() <= most && !more.is_empty() {
                let mut c = more.chars();
                let first = c.next().map(|f| f.to_uppercase().to_string()).unwrap_or_default();
                return (name.into(), first + c.as_str());
            }
        }
    }
    if text.chars().count() <= 52 { (text.into(), String::new()) } else { (String::new(), text.into()) }
}

/// The best of some places for something `w`×`h`, slid back onto the screen first.
fn best(spots: &[(f32, f32)], w: f32, h: f32, area: &Area, cost: impl Fn(&Area) -> f32) -> Area {
    spots.iter().enumerate().map(|(i, &(x, y))| {
        let r = Area::new(x.max(area.x).min((area.right() - w).max(area.x)), y.max(area.y).min((area.bottom() - h).max(area.y)), w, h);
        (cost(&r) + i as f32 * 4.0 + (r.x - x).hypot(r.y - y) * 2.0, r)
    }).min_by(|a, b| a.0.total_cmp(&b.0)).map(|b| b.1).unwrap_or_default()
}

/// Each number sits on a corner of its box, clear of the other boxes and numbers. A small thing isn't covered at all.
pub fn place(boxes: &[Area], area: &Area, s: f32, keep: &[Option<Area>]) -> Vec<Area> {
    let mut out: Vec<Area> = vec![];
    let fixed: Vec<Area> = keep.iter().flatten().copied().collect();
    let d = BADGE * s;
    for (i, b) in boxes.iter().enumerate() {
        if let Some(Some(k)) = keep.get(i) { out.push(*k); continue; }
        let over = if b.w > 64.0 * s && b.h > 40.0 * s { 9.0 } else { 3.0 } * s;
        let spots = [(b.x + over - d, b.y + over - d), (b.right() - over, b.y + over - d), (b.x + over - d, b.bottom() - over), (b.right() - over, b.bottom() - over),
            (b.x - d - 4.0 * s, b.y + (b.h - d) / 2.0), (b.right() + 4.0 * s, b.y + (b.h - d) / 2.0), (b.x, b.y - d - 4.0 * s), (b.x, b.bottom() + 4.0 * s), (b.x + 7.0 * s, b.y + 7.0 * s)];
        let next = best(&spots, d, d, area, |r| {
            out.iter().chain(&fixed).map(|o| r.grow(3.0 * s).shared(o) * 8.0).sum::<f32>() + boxes.iter().enumerate().map(|(n, o)| r.shared(o) * if n == i { 0.15 } else { 2.0 }).sum::<f32>()
        });
        out.push(next);
    }
    out
}

/// What a note says on the screen all the time: its name, or the start of its explanation.
pub fn title(text: &str) -> String {
    let (name, more) = parts(text);
    if name.is_empty() { more } else { name }
}

/// Where labels with words go, each `sizes[i]` wide and high: above or below the thing, further out while others are in the way.
pub fn place_words(boxes: &[Area], sizes: &[(f32, f32)], area: &Area, s: f32, keep: &[Option<Area>]) -> Vec<Area> {
    let mut out: Vec<Area> = vec![];
    let fixed: Vec<Area> = keep.iter().flatten().copied().collect();
    for (i, b) in boxes.iter().enumerate() {
        if let Some(Some(k)) = keep.get(i) { out.push(*k); continue; }
        let (w, h) = sizes[i];
        let big = b.w > w + 24.0 * s && b.h > h * 3.0;
        let mut spots = vec![];
        for k in 0..7 {
            let out = 6.0 * s + k as f32 * (h + 5.0 * s);
            for y in [b.y - out - h, b.bottom() + out] {
                spots.extend([(b.x, y), (b.right() - w, y), (b.x + (b.w - w) / 2.0, y)]);
            }
            if k == 0 {
                spots.extend([(b.right() + 6.0 * s, b.y + (b.h - h) / 2.0), (b.x - 6.0 * s - w, b.y + (b.h - h) / 2.0)]);
            }
        }
        if big { spots.insert(2, (b.x + 7.0 * s, b.y + 7.0 * s)); }
        let next = best(&spots, w, h, area, |r| {
            out.iter().chain(&fixed).map(|o| r.grow(3.0 * s).shared(o) * 9.0).sum::<f32>()
                + boxes.iter().enumerate().map(|(n, o)| r.shared(o) * if n == i { if big { 0.0 } else { 4.0 } } else if o.w * o.h > 60_000.0 * s * s { 0.2 } else { 3.0 }).sum::<f32>()
        });
        out.push(next);
    }
    out
}

/// The line from the words to the thing, when they had to go further away.
pub fn lead(label: &Area, b: &Area, s: f32) -> Option<((f32, f32), (f32, f32))> {
    let above = label.bottom() < b.y;
    let gap = if above { b.y - label.bottom() } else { label.y - b.bottom() };
    if gap <= 12.0 * s { return None; }
    let x = b.middle().0.max(label.x + 13.0 * s).min(label.right() - 13.0 * s);
    let to = x.max(b.x + 3.0 * s).min(b.right() - 3.0 * s);
    Some(if above { ((x, label.bottom()), (to, b.y)) } else { ((x, label.y), (to, b.bottom())) })
}

/// Where the open note goes: beside its number, clear of the pill and of the thing it explains, then of the other numbers.
pub fn card(notes: &[Note], id: u32, w: f32, h: f32, area: &Area, s: f32, pill: &Area) -> Area {
    let Some(n) = notes.iter().find(|n| n.id == id) else { return Area::default() };
    let (l, b, gap) = (n.label, n.area, 8.0 * s);
    let spots = [(l.x, l.bottom() + gap), (l.x, l.y - gap - h), (l.right() + gap, l.y), (l.x - gap - w, l.y), (l.right() - w, l.bottom() + gap), (l.right() - w, l.y - gap - h),
        (b.right() + gap, l.y), (b.x - gap - w, l.y), (b.x, b.bottom() + gap), (b.x, b.y - gap - h), (l.right() + gap, l.bottom() + gap)];
    best(&spots, w, h, area, |r| {
        r.shared(&b) * 20.0 + r.shared(pill) * 40.0 + if r.shared(&l) > 0.0 { 1e7 } else { 0.0 } + notes.iter().filter(|o| o.id != id && !o.spot.out()).map(|o| r.shared(&o.label) * 14.0 + r.shared(&o.area)).sum::<f32>()
    })
}

// ------------------------------------------------------------------------------- words

fn number(word: &str) -> Option<u32> {
    let words = ["one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"];
    word.parse().ok().or_else(|| words.iter().position(|w| *w == word).map(|i| i as u32 + 1))
}
const COUNT: &str = r"(\d{1,2}|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)";
const NOUN: &str = "(?:note|overlay|number|highlight|marker|badge|step)";

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Say {
    Next,
    Back,
    /// Open this one. With true, the assistant is asked as well.
    Open(u32, bool),
    Clear,
}

fn plain(text: &str) -> String {
    let t = text.to_lowercase().replace(['’', '\''], " ");
    t.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty()).collect::<Vec<_>>().join(" ")
}

/// What the words mean for the notes on screen. On its own, "next" or "3" could be meant for a quiz or a game, so
/// it takes an open note to make it about the notes.
pub fn say(text: &str, ids: &[u32], open: bool) -> Option<Say> {
    static R: OnceLock<[Regex; 7]> = OnceLock::new();
    let r = R.get_or_init(|| {
        let x = |s: String| Regex::new(&s).unwrap();
        [
            x(format!("^(?:(?:show|go to) )?(?:the )?next( {NOUN})?$")),
            x(format!("^(?:(?:show|go to) )?(?:the )?(?:previous|last)( {NOUN})?$")),
            x(format!("^(?:show|open|pin|read|see|what s|what is) (?:me )?(?:{NOUN} )?{COUNT}$|^{NOUN} {COUNT}$")),
            x(format!("^{COUNT}$")),
            x(format!(r"\b(?:{NOUN}|explain|about|on|with|does|why is) {COUNT}\b")),
            x(r"^(?:please )?(?:hide|dismiss|clear|remove|get rid of) (?:the |these |those |all (?:the )?)?(?:highlights?|overlays?|(?:numbered )?notes on (?:my |the )?screen|numbered notes|markers?|markings?|annotations?|numbers)$".into()),
            x(format!("^go back a {NOUN}$")),
        ]
    });
    let cmd = plain(text);
    if ids.is_empty() {
        return None;
    }
    let named = |c: &regex::Captures| c.iter().skip(1).flatten().find_map(|m| number(m.as_str())).filter(|n| ids.contains(n));
    if r[5].is_match(&cmd) {
        return Some(Say::Clear);
    }
    if r[0].captures(&cmd).is_some_and(|c| open || c.get(1).is_some()) {
        return Some(Say::Next);
    }
    if r[6].is_match(&cmd) || r[1].captures(&cmd).is_some_and(|c| open || c.get(1).is_some()) {
        return Some(Say::Back);
    }
    if let Some(n) = r[2].captures(&cmd).as_ref().and_then(named).or_else(|| r[3].captures(&cmd).filter(|_| open).as_ref().and_then(named)) {
        return Some(Say::Open(n, false));
    }
    r[4].captures(&cmd).as_ref().and_then(named).map(|n| Say::Open(n, true))
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Row {
    Add,
    Close,
    Next,
    Turn(usize),
}

/// "New Flick", "switch to the first Flick", "close this Flick".
pub fn row(text: &str) -> Option<Row> {
    static R: OnceLock<[Regex; 4]> = OnceLock::new();
    let r = R.get_or_init(|| {
        let x = |s: &str| Regex::new(&s.replace("NAME", "(?:flick|flik|flic)").replace("END", "(?: please| now)?$")).unwrap();
        [
            x("^(?:please )?(?:(?:can|could) you )?(?:(?:open|start|add|make|create|get|bring up|give me|i want|i need) )?(?:a |an |up a )?(?:new|another|one more) NAMEEND"),
            x("^(?:please )?(?:close|remove|dismiss|get rid of) (?:this|the current) NAMEEND"),
            x("^(?:please )?(?:(?:switch|go|change|move|swap|turn)(?: back| over)? to )?(?:the )?(?:other|next|previous|last) NAMEEND"),
            x("^(?:please )?(?:switch|go|change|move|swap|turn|talk)(?: back| over)? to (?:the )?(?:(first|second|third|fourth|fifth) NAME|NAME(?: number)? (one|two|three|four|five|[1-5]))END"),
        ]
    });
    let cmd = plain(text);
    if r[0].is_match(&cmd) {
        return Some(Row::Add);
    }
    if r[1].is_match(&cmd) {
        return Some(Row::Close);
    }
    if r[2].is_match(&cmd) {
        return Some(Row::Next);
    }
    let c = r[3].captures(&cmd)?;
    let word = c.get(1).or(c.get(2))?.as_str();
    let n = ["first", "second", "third", "fourth", "fifth"].iter().position(|w| *w == word).map(|i| i + 1).or_else(|| number(word).map(|n| n as usize))?;
    Some(Row::Turn(n))
}

/// The place in the row of the `k`th waiting Flick, when the open one is at `place`.
pub fn order(k: usize, place: usize) -> usize {
    if k < place { k } else { k + 1 }
}
/// Opening the `k`th waiting one: its place, and where among the waiting ones the open one goes. No one changes places.
pub fn turned(k: usize, place: usize) -> (usize, usize) {
    let next = order(k, place);
    (next, if place < next { place } else { place - 1 })
}

#[test]
fn turning_keeps_everyone_in_place() {
    for all in 2..=5usize {
        for place in 0..all {
            for k in 0..all - 1 {
                let mut waiting: Vec<usize> = (0..all).filter(|i| *i != place).collect();
                let (next, back) = turned(k, place);
                assert_eq!(waiting.remove(k), next);
                waiting.insert(back, place);
                assert_eq!(waiting, (0..all).filter(|i| *i != next).collect::<Vec<_>>());
            }
        }
    }
}

// ------------------------------------------------------------------------------- pictures

/// How far a map, chart or canvas has moved inside its window since a picture was taken. In points.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Shift {
    pub scale: f32,
    pub x: f32,
    pub y: f32,
}
impl Default for Shift {
    fn default() -> Self {
        Shift { scale: 1.0, x: 0.0, y: 0.0 }
    }
}

/// A window in shades of grey.
#[derive(Clone, Default)]
pub struct Grey {
    pub w: usize,
    pub h: usize,
    pub v: Vec<f32>,
}

impl Grey {
    /// From blue, green, red, alpha pixels.
    pub fn of(px: &[u8], w: usize, h: usize) -> Grey {
        Grey { w, h, v: px.chunks_exact(4).take(w * h).map(|p| p[0] as f32 * 0.11 + p[1] as f32 * 0.59 + p[2] as f32 * 0.3).collect() }
    }
    /// The same picture `w`×`h` pixels large, each pixel the mean of what it covers.
    pub fn sized(&self, w: usize, h: usize) -> Grey {
        if w == self.w && h == self.h {
            return self.clone();
        }
        // One direction at a time.
        let line = |from: &dyn Fn(usize) -> f32, n: usize, to: usize, out: &mut dyn FnMut(usize, f32)| {
            let k = n as f32 / to as f32;
            for i in 0..to {
                let (a, b) = (i as f32 * k, (i + 1) as f32 * k);
                if k <= 1.0 {
                    let p = ((a + b) / 2.0 - 0.5).clamp(0.0, (n - 1) as f32);
                    let (j, t) = (p as usize, p.fract());
                    out(i, from(j) * (1.0 - t) + from((j + 1).min(n - 1)) * t);
                    continue;
                }
                let (mut sum, mut p) = (0.0, a);
                while p < b - 1e-4 {
                    let end = (p.floor() + 1.0).min(b);
                    sum += from((p as usize).min(n - 1)) * (end - p);
                    p = end;
                }
                out(i, sum / k);
            }
        };
        let mut mid = vec![0.0; w * self.h];
        for y in 0..self.h {
            let row = &self.v[y * self.w..(y + 1) * self.w];
            line(&|i| row[i], self.w, w, &mut |i, v| mid[y * w + i] = v);
        }
        let mut v = vec![0.0; w * h];
        for x in 0..w {
            line(&|i| mid[i * w + x], self.h, h, &mut |i, n| v[i * w + x] = n);
        }
        Grey { w, h, v }
    }
    fn patch(&self, x: usize, y: usize, n: usize) -> Option<Vec<f32>> {
        (x + n <= self.w && y + n <= self.h).then(|| (0..n).flat_map(|r| self.v[(y + r) * self.w + x..(y + r) * self.w + x + n].iter().copied()).collect())
    }
    /// The mean difference between two pictures of one size.
    pub fn differs(&self, o: &Grey) -> f32 {
        if (self.w, self.h) != (o.w, o.h) || self.v.is_empty() {
            return f32::MAX;
        }
        self.v.iter().zip(&o.v).map(|(a, b)| (a - b).abs()).sum::<f32>() / self.v.len() as f32
    }
}

/// Zero mean, unit length. None when it is too plain to recognise.
fn normal(p: &[f32]) -> Option<Vec<f32>> {
    let n = p.len() as f32;
    let mean = p.iter().sum::<f32>() / n;
    let sd = (p.iter().map(|v| (v - mean) * (v - mean)).sum::<f32>() / n).sqrt();
    (sd > 3.0).then(|| p.iter().map(|v| (v - mean) / (sd * n.sqrt())).collect())
}

/// How well `t`, `n` pixels square, fits at (x, y) in `g`. 1 is identical.
fn fits(t: &[f32], n: usize, g: &Grey, x: usize, y: usize) -> f32 {
    let (mut dot, mut sum, mut squares) = (0.0f32, 0.0f32, 0.0f32);
    for r in 0..n {
        let row = &g.v[(y + r) * g.w + x..(y + r) * g.w + x + n];
        for (a, b) in row.iter().zip(&t[r * n..(r + 1) * n]) {
            dot += a * b;
            sum += a;
            squares += a * a;
        }
    }
    let area = (n * n) as f32;
    let spread = squares - sum * sum / area;
    if spread > area * 4.0 { dot / spread.sqrt() } else { 0.0 }
}

#[derive(Clone, Copy)]
struct Hit {
    p: (f32, f32),
    x: f32,
    y: f32,
    score: f32,
}

/// Where the parts of `old` around `spots` are in `new`: how much larger, and how far over. `size` is the window in
/// points. Several small parts are looked for on their own. One can be fooled by a look-alike, so they have to agree.
pub fn follow(old: &Grey, new: &Grey, size: (f32, f32), spots: &[(f32, f32)], before: Shift) -> Option<Shift> {
    const COARSE: f32 = 1.0 / 8.0;
    const FINE: f32 = 1.0 / 2.5;
    let at = |g: &Grey, k: f32| -> Option<Grey> {
        let (w, h) = ((size.0 * k).round() as usize, (size.1 * k).round() as usize);
        (w > 8 && h > 8 && w * h < 9_000_000).then(|| g.sized(w, h))
    };
    let (small, large) = (at(new, COARSE)?, at(new, FINE)?);
    // The spots themselves can be plain or have changed, so parts near them have a say too.
    let mut points: Vec<(f32, f32)> = spots.iter().take(3).copied().collect();
    for p in spots.iter().take(2) {
        points.extend([(-110.0, -70.0), (120.0, 60.0), (-60.0, 120.0), (80.0, -120.0)].map(|(x, y)| (p.0 + x, p.1 + y)));
    }
    points.retain(|p| p.0 > 20.0 && p.1 > 20.0 && p.0 < size.0 - 20.0 && p.1 < size.1 - 20.0);
    points.truncate(6);
    let part = |g: &Grey, p: (f32, f32), k: f32, n: usize| -> Option<(i32, i32, Vec<f32>)> {
        let x = ((p.0 * k) as i32 - n as i32 / 2).max(0).min((g.w as i32 - n as i32).max(0));
        let y = ((p.1 * k) as i32 - n as i32 / 2).max(0).min((g.h as i32 - n as i32).max(0));
        Some((x, y, normal(&g.patch(x as usize, y as usize, n)?)?))
    };
    // The one shift that suits all the parts best at this size, and how well.
    let rough = |s: f32| -> (Vec<Hit>, f32) {
        const N: usize = 20;
        let Some(g) = at(old, COARSE * s) else { return (vec![], 0.0) };
        if small.w < N || small.h < N {
            return (vec![], 0.0);
        }
        let parts: Vec<_> = points.iter().filter_map(|p| part(&g, *p, COARSE * s, N).map(|(x, y, t)| (*p, x, y, t))).collect();
        let (wide, high) = (small.w * 2 + 1, small.h * 2 + 1);
        let (mut total, mut count) = (vec![0.0f32; wide * high], vec![0u8; wide * high]);
        for (_, x, y, t) in &parts {
            for cy in 0..=small.h - N {
                for cx in 0..=small.w - N {
                    let (dx, dy) = (cx as i32 - x + small.w as i32, cy as i32 - y + small.h as i32);
                    if dx >= 0 && dy >= 0 && (dx as usize) < wide && (dy as usize) < high {
                        let i = dy as usize * wide + dx as usize;
                        total[i] += fits(t, N, &small, cx, cy);
                        count[i] += 1;
                    }
                }
            }
        }
        let (mut best, mut score) = (0, 0.0f32);
        for i in 0..total.len() {
            if count[i] > 1 || (parts.len() == 1 && count[i] == 1) {
                let v = total[i] / (count[i] as f32 + 0.4);
                if v > score {
                    (best, score) = (i, v);
                }
            }
        }
        if score <= 0.4 {
            return (vec![], 0.0);
        }
        let (dx, dy) = ((best % wide) as i32 - small.w as i32, (best / wide) as i32 - small.h as i32);
        let inside = |x: i32, y: i32| x + dx >= 0 && y + dy >= 0 && x + dx + N as i32 <= small.w as i32 && y + dy + N as i32 <= small.h as i32;
        (parts.iter().filter(|p| inside(p.1, p.2)).map(|p| Hit { p: p.0, x: dx as f32 / COARSE, y: dy as f32 / COARSE, score }).collect(), score)
    };
    let sharp = |group: &[Hit], s: f32, shift: &dyn Fn(&Hit) -> (f32, f32)| -> Vec<Hit> {
        const N: usize = 48;
        let Some(g) = at(old, FINE * s) else { return vec![] };
        group.iter().filter_map(|h| {
            let (x, y, t) = part(&g, h.p, FINE * s, N)?;
            let by = shift(h);
            let (gx, gy) = (x + (by.0 * FINE).round() as i32, y + (by.1 * FINE).round() as i32);
            let mut best = (0, 0, 0.5f32);
            for cy in (gy - 9).max(0)..=(gy + 9).min(large.h as i32 - N as i32) {
                for cx in (gx - 9).max(0)..=(gx + 9).min(large.w as i32 - N as i32) {
                    let v = fits(&t, N, &large, cx as usize, cy as usize);
                    if v > best.2 {
                        best = (cx, cy, v);
                    }
                }
            }
            (best.2 > 0.5).then_some(Hit { p: h.p, x: (best.0 - x) as f32 / FINE, y: (best.1 - y) as f32 / FINE, score: best.2 })
        }).collect()
    };
    // The one scale and shift that suits them all best.
    let fit = |g: &[Hit], s: f32| -> Shift {
        let n = g.len() as f32;
        let to: Vec<(f32, f32)> = g.iter().map(|h| (s * h.p.0 + h.x, s * h.p.1 + h.y)).collect();
        let a = (g.iter().map(|h| h.p.0).sum::<f32>() / n, g.iter().map(|h| h.p.1).sum::<f32>() / n);
        let b = (to.iter().map(|q| q.0).sum::<f32>() / n, to.iter().map(|q| q.1).sum::<f32>() / n);
        let (mut up, mut down) = (0.0, 0.0);
        for (h, q) in g.iter().zip(&to) {
            let (dx, dy) = (h.p.0 - a.0, h.p.1 - a.1);
            up += dx * (q.0 - b.0) + dy * (q.1 - b.1);
            down += dx * dx + dy * dy;
        }
        // Parts close together say little about size.
        let mut k = if down > 12_000.0 { up / down } else { s };
        if (k - before.scale).abs() < 0.012 {
            k = before.scale;
        }
        Shift { scale: k, x: b.0 - k * a.0, y: b.1 - k * a.1 }
    };
    // How well everything around those parts agrees, seen from further away.
    let whole = |p: &[(f32, f32)], m: &Shift| -> f32 {
        let k = COARSE;
        let Some(g) = at(old, k * m.scale) else { return 0.0 };
        let (dx, dy, r) = ((m.x * k).round() as i32, (m.y * k).round() as i32, 16);
        let of = |f: &dyn Fn(&(f32, f32)) -> f32| -> (i32, i32) {
            let v: Vec<i32> = p.iter().map(|q| (f(q) * k * m.scale) as i32).collect();
            (v.iter().copied().min().unwrap_or(0) - r, v.iter().copied().max().unwrap_or(0) + r)
        };
        let ((xl, xh), (yl, yh)) = (of(&|q| q.0), of(&|q| q.1));
        let (x0, x1) = (xl.max(0).max(-dx), xh.min(g.w as i32).min(small.w as i32 - dx));
        let (y0, y1) = (yl.max(0).max(-dy), yh.min(g.h as i32).min(small.h as i32 - dy));
        if x1 - x0 < 20 || y1 - y0 < 20 {
            return 0.0;
        }
        let cut = |g: &Grey, dx: i32, dy: i32| -> Vec<f32> { (y0..y1).flat_map(|y| { let at = ((y + dy) as usize) * g.w; g.v[at + (x0 + dx) as usize..at + (x1 + dx) as usize].iter().copied() }).collect() };
        match (normal(&cut(&g, 0, 0)), normal(&cut(&small, dx, dy))) {
            (Some(a), Some(b)) => a.iter().zip(&b).map(|(a, b)| a * b).sum(),
            _ => 0.0,
        }
    };
    let settle = |group: &[Hit], s: f32| -> Option<Shift> {
        let mut used = s;
        let mut hits = sharp(group, s, &|h| (h.x, h.y));
        for _ in 0..2 {
            if hits.is_empty() {
                return None;
            }
            let m = fit(&hits, used);
            if (m.scale - used).abs() <= 0.01 {
                break;
            }
            used = m.scale;
            hits = sharp(group, used, &|_| (m.x, m.y));
        }
        if hits.is_empty() {
            return None;
        }
        let m = fit(&hits, used);
        let close: Vec<Hit> = hits.into_iter().filter(|h| (used * h.p.0 + h.x - m.scale * h.p.0 - m.x).abs() < 7.0 && (used * h.p.1 + h.y - m.scale * h.p.1 - m.y).abs() < 7.0).collect();
        let mean = close.iter().map(|h| h.score).sum::<f32>() / close.len().max(1) as f32;
        if close.is_empty() || mean <= if close.len() == 1 { 0.95 } else { 0.7 } {
            return None;
        }
        let around: Vec<(f32, f32)> = close.iter().map(|h| h.p).collect();
        (whole(&around, &m) > match close.len() { 1 => 0.86, 2 => 0.8, _ => 0.66 }).then_some(m)
    };
    // Most of the time it was only dragged or scrolled.
    if let Some(m) = settle(&rough(before.scale).0, before.scale) {
        return Some(m);
    }
    let mut tries: Vec<(f32, Vec<Hit>, f32)> = (-8..=12).map(|i| 2f32.powf(i as f32 / 6.0)).map(|s| { let r = rough(s); (s, r.0, r.1) }).filter(|t| !t.1.is_empty()).collect();
    tries.sort_by(|a, b| b.2.total_cmp(&a.2));
    tries.iter().take(4).find_map(|t| settle(&t.1, t.0))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn made() -> Vec<Area> {
        vec![Area::new(40.0, 60.0, 180.0, 34.0), Area::new(240.0, 60.0, 90.0, 34.0), Area::new(760.0, 60.0, 120.0, 34.0), Area::new(40.0, 130.0, 200.0, 300.0), Area::new(300.0, 180.0, 540.0, 60.0), Area::new(300.0, 250.0, 540.0, 60.0), Area::new(700.0, 500.0, 180.0, 44.0)]
    }
    fn inside(a: &Area, b: &Area) -> bool {
        b.x >= a.x && b.y >= a.y && b.right() <= a.right() && b.bottom() <= a.bottom()
    }

    #[test]
    fn numbers_stay_on_screen_and_apart() {
        let area = Area::new(0.0, 0.0, 900.0, 560.0);
        for s in [1.0f32, 1.5] {
            let at = place(&made(), &area, s, &[]);
            assert!(at.iter().all(|r| inside(&area, r)));
            for i in 0..at.len() {
                for j in 0..i {
                    assert_eq!(at[i].shared(&at[j]), 0.0, "{i} and {j}");
                }
            }
        }
        assert!(inside(&area, &place(&[area], &area, 1.0, &[])[0]), "even a note about the whole screen fits");
    }

    #[test]
    fn words_never_cover_each_other_even_in_a_tight_row() {
        let area = Area::new(0.0, 0.0, 900.0, 560.0);
        let row: Vec<Area> = (0..10).map(|i| Area::new(250.0 + i as f32 * 62.0, 200.0, 44.0, 44.0)).collect();
        let wide = [80.0, 100.0, 125.0, 130.0, 140.0, 130.0, 100.0, 120.0, 130.0, 160.0];
        for (boxes, sizes) in [(row, wide.iter().map(|w| (*w, 26.0)).collect::<Vec<_>>()), (made(), vec![(160.0, 26.0); made().len()])] {
            let at = place_words(&boxes, &sizes, &area, 1.0, &[]);
            for i in 0..at.len() {
                assert!(inside(&area, &at[i]), "{i}");
                for j in 0..i { assert_eq!(at[i].shared(&at[j]), 0.0, "{i} and {j}"); }
                if let Some((from, to)) = lead(&at[i], &boxes[i], 1.0) {
                    assert!(from.0 >= at[i].x && from.0 <= at[i].right() && to.0 >= boxes[i].x && to.0 <= boxes[i].right(), "{i}");
                }
            }
        }
    }

    #[test]
    fn a_label_says_the_name_or_the_explanation() {
        assert_eq!(title("Exposure: how bright it is."), "Exposure");
        assert_eq!(title("Send"), "Send");
        assert!(title(&"a long note without any stop in it ".repeat(3)).starts_with("a long note"));
    }

    #[test]
    fn an_open_note_leaves_its_number_in_reach() {
        let area = Area::new(0.0, 0.0, 900.0, 560.0);
        let at = place(&made(), &area, 1.0, &[]);
        let notes: Vec<Note> = made().iter().zip(&at).enumerate().map(|(i, (a, l))| Note { id: i as u32 + 1, text: "x".into(), area: *a, label: *l, spot: Spot::At(*a), window: 0 }).collect();
        for n in &notes {
            let c = card(&notes, n.id, 280.0, 120.0, &area, 1.0, &Area::default());
            assert!(inside(&area, &c) && c.shared(&n.label) == 0.0, "{}", n.id);
        }
    }

    #[test]
    fn a_note_has_a_name_and_an_explanation() {
        assert_eq!(parts("Exposure: how bright it is."), ("Exposure".into(), "How bright it is.".into()));
        assert_eq!(parts("Send"), ("Send".into(), String::new()));
        assert_eq!(parts("Your folders. The number is what is new").0, "Your folders");
        assert!(parts(&"a long note without any stop in it ".repeat(3)).0.is_empty());
    }

    #[test]
    fn words_about_notes() {
        let ids = [1, 2, 3];
        assert_eq!(say("Next", &ids, false), None, "a bare “next” is left for the app");
        assert_eq!(say("next note", &ids, false), Some(Say::Next));
        assert_eq!(say("next", &ids, true), Some(Say::Next));
        assert_eq!(say("previous", &ids, true), Some(Say::Back));
        assert_eq!(say("Show note 3.", &ids, false), Some(Say::Open(3, false)));
        assert_eq!(say("What’s number two?", &ids, false), Some(Say::Open(2, false)));
        assert_eq!(say("3", &ids, false), None);
        assert_eq!(say("explain number three in more detail", &ids, false), Some(Say::Open(3, true)));
        assert_eq!(say("explain 9", &ids, false), None);
        assert_eq!(say("clear the overlays", &ids, false), Some(Say::Clear));
        assert_eq!(say("show note 3", &[], false), None);
        assert_eq!(say("open Notepad", &ids, false), None);
    }

    #[test]
    fn words_about_the_row() {
        for t in ["New Flick", "open another flick please", "can you give me one more Flick"] {
            assert_eq!(row(t), Some(Row::Add), "{t}");
        }
        assert_eq!(row("switch to the second Flick"), Some(Row::Turn(2)));
        assert_eq!(row("go back to Flick one"), Some(Row::Turn(1)));
        assert_eq!(row("next Flick"), Some(Row::Next));
        assert_eq!(row("close this Flick"), Some(Row::Close));
        for t in ["open a new tab", "flick through the photos", "new file", "close this window"] {
            assert_eq!(row(t), None, "{t}");
        }
    }

    /// Blocks of grey, moved by (dx, dy) and `z` times as large, as a window half its size in pixels.
    fn scene(dx: f32, dy: f32, z: f32, seed: u64) -> Grey {
        let (w, h) = (450usize, 300usize);
        let mut v = vec![230.0f32; w * h];
        let mut s = seed;
        let mut r = |n: f32| { s = s.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407); ((s >> 40) as f32) % n };
        for _ in 0..700 {
            let (c, x, y, bw, bh) = (r(220.0), r(4200.0) - 1500.0, r(3600.0) - 1400.0, 12.0 + r(90.0), 12.0 + r(70.0));
            let at = |p: f32, d: f32, max: usize| (((p * z + d) / 2.0).round().max(0.0) as usize).min(max);
            for py in at(y, dy, h)..at(y + bh, dy, h) {
                for px in at(x, dx, w)..at(x + bw, dx, w) {
                    v[py * w + px] = c;
                }
            }
        }
        Grey { w, h, v }
    }

    #[test]
    fn a_map_is_followed_when_dragged_and_zoomed() {
        let (old, size, spots) = (scene(0.0, 0.0, 1.0, 11), (900.0, 600.0), [(450.0f32, 300.0f32), (300.0, 220.0)]);
        for (dx, dy, z) in [(0.0f32, 0.0f32, 1.0f32), (130.0, -90.0, 1.0), (-160.0, 100.0, 1.0), (-200.0, -140.0, 1.41), (120.0, 80.0, 0.71)] {
            let got = follow(&old, &scene(dx, dy, z, 11), size, &spots, Shift::default()).unwrap_or_else(|| panic!("lost at {dx},{dy} {z}"));
            for p in spots {
                assert!((got.scale * p.0 + got.x - z * p.0 - dx).abs() < 9.0 && (got.scale * p.1 + got.y - z * p.1 - dy).abs() < 9.0, "{dx},{dy} {z}: {got:?}");
            }
        }
        assert_eq!(follow(&old, &scene(0.0, 0.0, 1.0, 99), size, &spots, Shift::default()), None, "a different page is not mistaken for it");
    }
}

#[test]
fn a_label_stays_beside_its_thing_until_it_cannot() {
    let screen = Area::new(0.0, 0.0, 1000.0, 700.0);
    let size = (100.0, 26.0);
    let at = |x: f32, y: f32| Area::new(x, y, 100.0, 26.0);
    // On the screen and clear of each other, they stay. Off it, on another one, or with other words, they find a new place.
    assert_eq!(keep(&[at(50.0, 50.0), at(50.0, 90.0)], &[size; 2], &screen), vec![Some(at(50.0, 50.0)), Some(at(50.0, 90.0))]);
    assert_eq!(keep(&[at(50.0, 50.0), at(60.0, 60.0), at(50.0, -40.0)], &[size; 3], &screen), vec![Some(at(50.0, 50.0)), None, None]);
    assert_eq!(keep(&[at(50.0, 50.0)], &[(140.0, 26.0)], &screen), vec![None]);
    let boxes = [Area::new(50.0, 90.0, 200.0, 30.0), Area::new(50.0, 140.0, 200.0, 30.0)];
    let kept = Some(at(300.0, 10.0));
    let placed = place_words(&boxes, &[size; 2], &screen, 1.0, &[kept, None]);
    assert_eq!(Some(placed[0]), kept);
    assert_eq!(placed[1].shared(&placed[0]), 0.0);
}

#[test]
fn a_note_glides_to_its_thing_and_arrives() {
    let (mut a, to) = (Area::new(0.0, 0.0, 50.0, 20.0), Area::new(0.0, -120.0, 50.0, 20.0));
    let mut before = a.y;
    let mut steps = 0;
    while a != to {
        a = glide(&a, &to);
        assert!(a.y < before && a.y >= to.y, "never past it and never back");
        before = a.y;
        steps += 1;
    }
    assert!(steps < 9, "{steps}");
}

#[test]
fn a_drop_keeps_to_the_corner_it_is_in() {
    let lean = |left: f32| lean(left, left + 408.0, 0.0, 1920.0, 60.0);
    assert_eq!([lean(8.0), lean(300.0), lean(756.0), lean(1500.0)], [-1, 0, 0, 1]);
}
