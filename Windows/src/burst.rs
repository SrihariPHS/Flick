//! The pointer from Flick's icon and the forty rays that burst from it, as the website shows them.

use crate::gfx::{rect, Painter};
use crate::theme::Rgba;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::ID2D1GeometrySink;
use windows_numerics::{Matrix3x2, Vector2};

const COUNT: usize = 40;
const GOLD: f32 = 2.39996;
/// How far the longest ray reaches, in the rays' own units.
const REACH: f32 = 1.42;
const PALETTE: [u32; 7] = [0x1420AD, 0x2456FF, 0x2F9DFF, 0x8FDCFF, 0xD9E6FF, 0xFFC0E0, 0xFF78B4];

fn colour(x: f32) -> Rgba {
    let x = x.clamp(0.0, 1.0) * 6.0;
    let i = (x as usize).min(5);
    Rgba::hex(PALETTE[i], 1.0).mix(Rgba::hex(PALETTE[i + 1], 1.0), x - i as f32)
}

/// Past its place and back, as a spring goes.
fn spring(t: f32) -> f32 {
    if t <= 0.0 { 0.0 } else if t >= 1.0 { 1.0 } else { 1.0 - (-6.5 * t).exp() * (8.2 * t).cos() }
}

pub struct Burst {
    pub x: f32,
    pub y: f32,
    /// From the pointer's tip to the end of the longest ray, in pixels.
    pub r: f32,
    /// How far it has come out, from 0 to 1; how hard it was just pressed; and how far it has turned.
    pub grown: f32,
    pub beat: f32,
    pub turn: f32,
    pub alpha: f32,
}

impl Burst {
    pub fn draw(&self, p: &Painter, ink: Rgba) {
        let Some(dc) = p.dc else { return };
        if self.r < 2.0 || self.alpha < 0.01 { return; }
        // Small, only a few are drawn, and thicker: forty would run together.
        let small = self.r < 44.0 * p.s;
        let n = if small { 14 } else { COUNT };
        let unit = self.r / REACH;
        let mut rays: Vec<(f32, usize)> = (0..n).map(|i| {
            let f = ((i as f32 + 0.5) / n as f32).sqrt();
            (if small { -0.1 } else { 1.15 - 1.27 * f }, i)
        }).collect();
        // The ones that lean towards you are in front.
        rays.sort_by(|a, b| a.0.total_cmp(&b.0));
        for (lean, i) in rays {
            let late = ((i * 7) % n) as f32 / n as f32;
            let out = spring(self.grown * 1.45 - 0.45 * late);
            if out <= 0.01 { continue; }
            let ang = if small { i as f32 / n as f32 * std::f32::consts::TAU } else { i as f32 * GOLD } + self.turn;
            let long = 0.95 * (0.8 + 0.4 * ((i * 7) % 11) as f32 / 11.0) * out;
            let thick = if small { 0.17 } else { 0.092 * 1.98 * (1.1 - 0.25 * ((i as f32 + 0.5) / n as f32).sqrt()) * 0.5 * 1.6 };
            let far = 0.34 * (0.4 + 0.6 * out) * (1.0 + self.beat * 0.9) + long / 2.0;
            let (c, z) = (lean.cos(), lean.sin() * far * 0.8 - 0.5);
            let near = 4.0 / (4.0 - z) * unit * 1.1;
            let l = ((long * c).max(thick)) * near;
            let w = thick * near;
            let (dx, dy) = (ang.cos(), ang.sin());
            let (cx, cy) = (self.x + dx * c * far * near, self.y + dy * c * far * near);
            // The colour runs along each ray and a little across it, so it reads as round.
            let hue = 0.10 + 0.80 * (0.5 - 0.48 * (-ang - 0.7).cos());
            let across = -0.085 * dx + 0.05 * dy;
            let (ga, gc) = (0.30 / l, across * 2.0 / w);
            let size = ga * ga + gc * gc;
            let reach = 0.15 + across.abs();
            let (ex, ey) = (ga / size * reach, gc / size * reach);
            let stops: Vec<D2D1_GRADIENT_STOP> = (0..5).map(|k| {
                let t = k as f32 / 4.0;
                D2D1_GRADIENT_STOP { position: t, color: crate::gfx::d2c(colour(hue + (2.0 * t - 1.0) * reach).alpha(self.alpha)) }
            }).collect();
            unsafe {
                let mut old = Matrix3x2::identity();
                dc.GetTransform(&mut old);
                dc.SetTransform(&(Matrix3x2::rotation(ang.to_degrees()) * Matrix3x2::translation(cx, cy) * old));
                p.fill_round_stops(rect(-l / 2.0, -w / 2.0, l, w), w / 2.0, Vector2 { X: -ex, Y: -ey }, Vector2 { X: ex, Y: ey }, &stops);
                dc.SetTransform(&old);
            }
        }
        self.pointer(p, ink);
    }

    fn pointer(&self, p: &Painter, ink: Rgba) {
        let Some(dc) = p.dc else { return };
        let come = spring(self.grown * 1.6);
        if come <= 0.02 { return; }
        // 348 tall in the icon; here a little over half the burst.
        let k = self.r * if self.r < 44.0 * p.s { 1.05 } else { 0.86 } / 348.0 * come * (1.0 - 0.14 * self.beat);
        let v = |x: f32, y: f32| Vector2 { X: x, Y: y };
        unsafe {
            let mut old = Matrix3x2::identity();
            dc.GetTransform(&mut old);
            dc.SetTransform(&(Matrix3x2::translation(-478.0, -470.0) * Matrix3x2::scale(k, k) * Matrix3x2::translation(self.x, self.y) * old));
            let curve = |s: &ID2D1GeometrySink, a: (f32, f32), b: (f32, f32), c: (f32, f32)| s.AddBezier(&D2D1_BEZIER_SEGMENT { point1: v(a.0, a.1), point2: v(b.0, b.1), point3: v(c.0, c.1) });
            let shape = |s: &ID2D1GeometrySink| {
                s.BeginFigure(v(475.0, 487.0), D2D1_FIGURE_BEGIN_FILLED);
                curve(s, (474.0, 459.0), (501.0, 449.0), (521.0, 468.0));
                s.AddLine(v(681.0, 620.0));
                curve(s, (701.0, 639.0), (692.0, 660.0), (667.0, 663.0));
                s.AddLine(v(623.0, 668.0));
                curve(s, (615.0, 669.0), (611.0, 672.0), (614.0, 679.0));
                s.AddLine(v(647.0, 755.0));
                curve(s, (666.0, 801.0), (598.0, 830.0), (578.0, 784.0));
                s.AddLine(v(546.0, 707.0));
                curve(s, (543.0, 700.0), (540.0, 699.0), (534.0, 705.0));
                s.AddLine(v(500.0, 735.0));
                curve(s, (480.0, 753.0), (456.0, 740.0), (458.0, 713.0));
                s.EndFigure(D2D1_FIGURE_END_CLOSED);
            };
            p.path(None, Some((ink.alpha(self.alpha), if self.r < 44.0 * p.s { 34.0 } else { 17.0 })), shape);
            p.path(Some(Rgba::hex(0xFFFFFF, self.alpha)), None, shape);
            dc.SetTransform(&old);
        }
    }
}
