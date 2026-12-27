//! The step you are on, shown where it is: an outline on the thing itself and a small card beside it with the words.
//! A port of the Mac's `Coach.swift`. The outline takes no clicks, so what is under it works as always.

use std::sync::mpsc::{channel, Sender};

use serde_json::Value;
use windows::Win32::Foundation::HWND;
use windows::Win32::Graphics::DirectWrite::*;

use crate::gfx::{rect, Align, Gfx, Painter};
use crate::marks::{follow, monitor, Ask, Pane};
use crate::notes::{self, Area, Spot};
use crate::theme::{text_font, Rgba, Theme};
use crate::util;
use crate::watch::Eye;

const WIDE: f32 = 300.0;
const FOOT: f32 = 38.0;
const ROOM: f32 = 12.0;
const WHITE: Rgba = Rgba(1.0, 1.0, 1.0, 1.0);
const DARK: Rgba = Rgba(0.1, 0.1, 0.105, 0.98);
const INK: Rgba = Rgba(0.07, 0.07, 0.07, 1.0);
/// The follower answers for the notes and for the guide. Its numbers tell them apart.
pub const FIRST: u64 = 1 << 40;

pub enum Press { DoIt, Stop }

#[derive(Default)]
pub struct Guide {
    pub on: bool,
    step: u64,
    act: String,
    why: String,
    hint: String,
    app: String,
    menu: bool,
    at: Area,
    here: bool,
    tint: Option<Rgba>,
    outline: Option<Pane>,
    card: Option<Pane>,
    /// The two keys on the card, inside its window.
    keys: [Area; 2],
    follower: Option<Sender<Ask>>,
    serial: u64,
    eye: Option<Eye>,
    pub pill: Area,
}

impl Guide {
    /// `q` is one step as the guide wrote it, or only a hint about the one on show.
    pub fn show(&mut self, q: &Value, tint: Rgba) {
        if let Some(hint) = q["hint"].as_str() {
            self.hint = hint.into();
            return;
        }
        let n: Vec<f32> = q["box"].as_array().into_iter().flatten().filter_map(|v| v.as_f64()).map(|v| v as f32).collect();
        let [x, y, w, h] = n[..] else { return };
        if w < 2.0 || h < 2.0 { return; }
        let (act, why) = notes::told(q["text"].as_str().unwrap_or(""));
        (self.act, self.why) = (act, why);
        self.hint.clear();
        self.step = q["step"].as_u64().unwrap_or(1);
        self.app = q["app"].as_str().filter(|a| *a != "front").unwrap_or("").into();
        self.menu = q["kind"] == "menu";
        self.at = Area::new(x, y, w, h);
        (self.here, self.on, self.tint) = (true, true, Some(tint));
        self.serial = self.serial.max(FIRST) + 1;
        if self.follower.is_none() {
            let (tx, rx) = channel();
            util::spawn("guide", move || follow(rx));
            self.follower = Some(tx);
        }
        if let Some(f) = &self.follower {
            let _ = f.send(Ask::Stop);
            let _ = f.send(Ask::Serial(self.serial));
            // An open menu is a window of its own that goes as soon as it is used, so there is nothing to follow.
            if !self.menu { let _ = f.send(Ask::Hold(1, self.at, 0)); }
        }
        if self.eye.is_none() { self.eye = Some(Eye::on_step()); }
    }
    pub fn clear(&mut self) {
        if let Some(f) = &self.follower { let _ = f.send(Ask::Stop); }
        let (follower, serial) = (self.follower.take(), self.serial);
        *self = Guide { follower, serial, pill: self.pill, ..Default::default() };
    }
    pub fn moved(&mut self, serial: u64, spots: &[(u32, Option<Spot>)]) -> bool {
        if !self.on || serial != self.serial { return false; }
        match spots.last() {
            Some((_, Some(Spot::At(a)))) => { self.at = *a; self.here = true; }
            Some((_, Some(Spot::Moving))) | None => return false,
            Some(_) => self.here = false,
        }
        true
    }
    /// Whether a click there was on the thing itself.
    pub fn inside(&self, x: i32, y: i32) -> bool { self.here && self.at.grow(3.0).has(x as f32, y as f32) }
    pub fn owns(&self, h: HWND) -> bool { self.card.iter().chain(&self.outline).any(|p| p.hwnd == h) }
    pub fn at(&self, h: HWND, x: f32, y: f32) -> Option<Press> {
        self.card.as_ref().filter(|c| c.hwnd == h)?;
        if self.keys[0].has(x, y) { Some(Press::DoIt) } else if self.keys[1].has(x, y) { Some(Press::Stop) } else { None }
    }
    /// For the test: where the outline and the two keys are.
    pub fn hits(&self) -> Vec<Value> {
        if !self.on { return vec![]; }
        let mid = |a: &Area| (a.x + a.w / 2.0, a.y + a.h / 2.0);
        let (x, y) = mid(&self.at);
        vec![serde_json::json!({"act": "Step", "text": self.act, "step": self.step, "here": self.here, "x": x as i32, "y": y as i32})]
    }

    pub fn draw(&mut self, gfx: &Gfx, theme: &Theme) {
        if !self.on { return; }
        let tint = self.tint.unwrap_or(WHITE);
        let dw = gfx.dwrite.clone();
        let (screen, s) = monitor(&self.at);
        let room = ROOM * s;
        let ring = self.at.grow(4.0 * s);
        let fresh = self.outline.is_none();
        if fresh { self.outline = Pane::new(gfx, true); }
        if let Some(p) = &mut self.outline {
            let a = ring.grow(room);
            let key = format!("{:?} {s}", ((a.w * 2.0) as i32, (a.h * 2.0) as i32));
            if p.drawn != key {
                let r = rect(room, room, ring.w, ring.h);
                let radius = (10.0 * s).min(ring.h / 2.0).min(ring.w / 2.0);
                let _ = p.sheet.draw(a.w.ceil() as i32, a.h.ceil() as i32, |dc| {
                    let d = Painter { dc: Some(dc), dw: &dw, s };
                    d.stroke_round(r, radius, Rgba(0.0, 0.0, 0.0, 0.55), 5.4 * s);
                    d.stroke_round(r, radius, tint, 3.0 * s);
                });
                p.drawn = key;
                let _ = p.sheet.pop(gfx, theme, 0.8, a.w / 2.0, a.h / 2.0);
            }
            if self.here { p.put(&a) } else { p.hide() }
        }

        let measure = Painter { dc: None, dw: &dw, s };
        let inner = (WIDE - 28.0 - 34.0) * s;
        let why = if self.here { self.why.clone() } else { format!("Can’t see it? Scroll, or go back to {}.", if self.app.is_empty() { "the app" } else { &self.app }) };
        let lay = |t: &str, size: f32, w: DWRITE_FONT_WEIGHT| (!t.is_empty()).then(|| measure.layout(t, text_font(), size, w, inner, 0, false)).flatten();
        let parts = [(lay(&self.act, 15.0, DWRITE_FONT_WEIGHT_SEMI_BOLD), WHITE, 4.0), (lay(&why, 13.5, DWRITE_FONT_WEIGHT_NORMAL), WHITE.alpha(0.86), 7.0), (lay(&self.hint, 13.0, DWRITE_FONT_WEIGHT_MEDIUM), tint, 0.0)];
        let tall: f32 = parts.iter().filter_map(|p| p.0.as_ref().map(|t| Painter::text_size(t).1 + p.2 * s)).sum();
        let (w, h) = (WIDE * s, 14.0 * s + tall.max(24.0 * s) + 6.0 * s + FOOT * s);
        let at = if self.here { notes::beside(&ring, w, h, &screen.grow(-10.0 * s), &self.pill, self.menu, s) } else { Area::new(screen.x + (screen.w - w) / 2.0, screen.y + screen.h * 0.12, w, h) };
        let fresh = self.card.is_none();
        if fresh { self.card = Pane::new(gfx, false); }
        let Some(p) = &mut self.card else { return };
        let y = room + h - FOOT * s;
        let (left, right) = ("Do it for me", "Stop");
        let kw = |t: &str| measure.measure(t, text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD) + 20.0 * s;
        self.keys = [Area::new(room + 6.0 * s, y, kw(left), 32.0 * s), Area::new(room + w - 6.0 * s - kw(right), y, kw(right), 32.0 * s)];
        let key = format!("{} {} {why} {} {s}", self.step, self.act, self.hint);
        if p.drawn != key {
            let (step, keys) = (self.step, self.keys);
            let _ = p.sheet.draw((w + room * 2.0).ceil() as i32, (h + room * 2.0).ceil() as i32, |dc| {
                let d = Painter { dc: Some(dc), dw: &dw, s };
                for (grow, a) in [(8.0, 0.03), (5.0, 0.05), (2.5, 0.08)] {
                    let g = grow * s;
                    d.fill_round(rect(room - g, room - g + 3.0 * s, w + g * 2.0, h + g * 2.0), 16.0 * s + g, Rgba(0.0, 0.0, 0.0, a));
                }
                d.fill_round(rect(room, room, w, h), 16.0 * s, DARK);
                d.stroke_round(rect(room, room, w, h), 16.0 * s, WHITE.alpha(0.18), 0.75 * s);
                let (cx, cy) = (room + 26.0 * s, room + 24.0 * s);
                d.fill_circle(cx, cy, 12.0 * s, tint);
                d.text(&step.to_string(), text_font(), 13.0, DWRITE_FONT_WEIGHT_BOLD, rect(cx - 12.0 * s, cy - 12.0 * s, 24.0 * s, 24.0 * s), INK, Align::Center);
                let mut y = room + 14.0 * s;
                for (t, ink, gap) in &parts {
                    if let Some(t) = t { d.draw_layout(t, room + 48.0 * s, y, *ink); y += Painter::text_size(t).1 + gap * s; }
                }
                for (k, text, ink) in [(keys[0], left, tint), (keys[1], right, WHITE.alpha(0.72))] {
                    d.text(text, text_font(), 13.0, DWRITE_FONT_WEIGHT_SEMI_BOLD, rect(k.x, k.y, k.w, k.h), ink, Align::Center);
                }
            });
            if !fresh { let _ = p.sheet.pop(gfx, theme, 0.96, w / 2.0 + room, h / 2.0 + room); }
            p.drawn = key;
        }
        p.put(&at.grow(room));
        if fresh { let _ = p.sheet.pop(gfx, theme, 0.7, w / 2.0 + room, if at.y > self.at.y { room } else { h + room }); }
    }
}
