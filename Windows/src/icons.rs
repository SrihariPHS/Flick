//! The Mac's filled SF Symbols, drawn as shapes. Segoe Fluent Icons are outlines, and SF Symbols
//! may only be used on Apple platforms, so these follow their silhouettes in plain geometry.
//! Every function draws centred on (cx, cy), in points scaled by the painter.

use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows_numerics::Vector2;

use crate::gfx::{rect, Painter};
use crate::theme::Rgba;

fn v(x: f32, y: f32) -> Vector2 {
    Vector2 { X: x, Y: y }
}

/// `hand.raised`: four fingers, a palm and a thumb, outlined.
pub fn hand(p: &Painter, cx: f32, cy: f32, c: Rgba) {
    let s = p.s;
    let at = |x: f32, y: f32, w: f32, h: f32| rect(cx + (x - 0.8) * s, cy + y * s, w * s, h * s);
    let finger = |x: f32, top: f32, w: f32| (at(x - w / 2.0, top, w, 1.6 - top), w / 2.0 * s, 0.0);
    let parts = [
        finger(-2.9, -6.7, 2.6),
        finger(0.0, -7.7, 2.6),
        finger(2.9, -7.0, 2.6),
        finger(5.6, -5.0, 2.4),
        (at(-4.2, -1.2, 11.2, 9.0), 4.2 * s, 0.0),
        (at(-6.6, -1.4, 2.7, 7.4), 1.35 * s, -32.0),
    ];
    p.stroke_union(&parts, c, 1.25 * s);
}

/// `mic.fill`, or `mic.slash.fill` with a slash cut out of `behind`.
pub fn mic(p: &Painter, cx: f32, cy: f32, c: Rgba, slash: Option<Rgba>) {
    let s = p.s;
    p.fill_round(rect(cx - 2.7 * s, cy - 7.0 * s, 5.4 * s, 9.2 * s), 2.7 * s, c);
    p.path(None, Some((c, 1.3 * s)), |g| unsafe {
        g.BeginFigure(v(cx - 4.4 * s, cy - 1.0 * s), D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddArc(&D2D1_ARC_SEGMENT { point: v(cx + 4.4 * s, cy - 1.0 * s), size: D2D_SIZE_F { width: 4.4 * s, height: 4.4 * s }, rotationAngle: 0.0, sweepDirection: D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE, arcSize: D2D1_ARC_SIZE_SMALL });
        g.EndFigure(D2D1_FIGURE_END_OPEN);
        g.BeginFigure(v(cx, cy + 3.4 * s), D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddLine(v(cx, cy + 6.2 * s));
        g.EndFigure(D2D1_FIGURE_END_OPEN);
        g.BeginFigure(v(cx - 2.6 * s, cy + 6.4 * s), D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddLine(v(cx + 2.6 * s, cy + 6.4 * s));
        g.EndFigure(D2D1_FIGURE_END_OPEN);
    });
    if let Some(bg) = slash {
        p.line(cx - 5.4 * s, cy - 6.6 * s, cx + 5.4 * s, cy + 6.6 * s, bg, 3.4 * s);
        p.path(None, Some((c, 1.4 * s)), |g| unsafe {
            g.BeginFigure(v(cx - 5.4 * s, cy - 6.6 * s), D2D1_FIGURE_BEGIN_HOLLOW);
            g.AddLine(v(cx + 5.4 * s, cy + 6.6 * s));
            g.EndFigure(D2D1_FIGURE_END_OPEN);
        });
    }
}

/// `pause.fill`.
pub fn pause(p: &Painter, cx: f32, cy: f32, c: Rgba) {
    let s = p.s;
    for dx in [-2.7, 2.7] {
        p.fill_round(rect(cx + (dx - 1.6) * s, cy - 5.6 * s, 3.2 * s, 11.2 * s), 1.0 * s, c);
    }
}

/// `play.fill`.
pub fn play(p: &Painter, cx: f32, cy: f32, c: Rgba) {
    let s = p.s;
    p.path(Some(c), Some((c, 1.4 * s)), |g| unsafe {
        g.BeginFigure(v(cx - 3.4 * s, cy - 5.2 * s), D2D1_FIGURE_BEGIN_FILLED);
        g.AddLine(v(cx + 5.0 * s, cy));
        g.AddLine(v(cx - 3.4 * s, cy + 5.2 * s));
        g.EndFigure(D2D1_FIGURE_END_CLOSED);
    });
}

/// `stop.fill`, `side` points across.
pub fn stop(p: &Painter, cx: f32, cy: f32, side: f32, c: Rgba) {
    let s = p.s;
    p.fill_round(rect(cx - side / 2.0 * s, cy - side / 2.0 * s, side * s, side * s), side * 0.22 * s, c);
}

/// `phone.down.fill`: a handset lying on its back.
pub fn phone_down(p: &Painter, cx: f32, cy: f32, c: Rgba) {
    let s = p.s;
    p.path(None, Some((c, 3.2 * s)), |g| unsafe {
        g.BeginFigure(v(cx - 5.6 * s, cy + 0.9 * s), D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddBezier(&D2D1_BEZIER_SEGMENT { point1: v(cx - 3.0 * s, cy - 2.6 * s), point2: v(cx + 3.0 * s, cy - 2.6 * s), point3: v(cx + 5.6 * s, cy + 0.9 * s) });
        g.EndFigure(D2D1_FIGURE_END_OPEN);
    });
    p.fill_round_turned(rect(cx - 8.6 * s, cy + 0.4 * s, 5.0 * s, 3.0 * s), 1.3 * s, -24.0, c);
    p.fill_round_turned(rect(cx + 3.6 * s, cy + 0.4 * s, 5.0 * s, 3.0 * s), 1.3 * s, 24.0, c);
}

/// `arrow.up`, semibold.
pub fn arrow_up(p: &Painter, cx: f32, cy: f32, c: Rgba) {
    let s = p.s;
    p.path(None, Some((c, 2.0 * s)), |g| unsafe {
        g.BeginFigure(v(cx, cy + 5.8 * s), D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddLine(v(cx, cy - 5.8 * s));
        g.EndFigure(D2D1_FIGURE_END_OPEN);
        g.BeginFigure(v(cx - 5.0 * s, cy - 0.8 * s), D2D1_FIGURE_BEGIN_HOLLOW);
        g.AddLine(v(cx, cy - 5.8 * s));
        g.AddLine(v(cx + 5.0 * s, cy - 0.8 * s));
        g.EndFigure(D2D1_FIGURE_END_OPEN);
    });
}

/// The Mac's circled marks: `ellipsis.circle`, `pause.circle` and `pause.circle.fill`. Returns false for any other
/// mark, which the Fluent font draws.
pub fn mark(p: &Painter, name: &str, cx: f32, cy: f32, c: Rgba) -> bool {
    let s = p.s;
    let ring = |p: &Painter| {
        p.path(None, Some((c, 1.3 * s)), |g| unsafe {
            g.BeginFigure(v(cx - 7.4 * s, cy), D2D1_FIGURE_BEGIN_HOLLOW);
            for to in [7.4, -7.4] {
                g.AddArc(&D2D1_ARC_SEGMENT { point: v(cx + to * s, cy), size: D2D_SIZE_F { width: 7.4 * s, height: 7.4 * s }, rotationAngle: 0.0, sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE, arcSize: D2D1_ARC_SIZE_SMALL });
            }
            g.EndFigure(D2D1_FIGURE_END_CLOSED);
        });
    };
    match name {
        "ellipsis.circle" => {
            ring(p);
            for dx in [-3.4, 0.0, 3.4] {
                p.fill_circle(cx + dx * s, cy, 1.05 * s, c);
            }
            true
        }
        "pause.circle" => {
            ring(p);
            for dx in [-1.7, 1.7] {
                p.fill_round(rect(cx + (dx - 0.75) * s, cy - 3.4 * s, 1.5 * s, 6.8 * s), 0.6 * s, c);
            }
            true
        }
        "pause.circle.fill" => {
            // A disc with the bars cut out: the bars wind the other way, so they stay empty.
            let r = 7.8 * s;
            p.path(Some(c), None, |g| unsafe {
                g.BeginFigure(v(cx - r, cy), D2D1_FIGURE_BEGIN_FILLED);
                for to in [r, -r] {
                    g.AddArc(&D2D1_ARC_SEGMENT { point: v(cx + to, cy), size: D2D_SIZE_F { width: r, height: r }, rotationAngle: 0.0, sweepDirection: D2D1_SWEEP_DIRECTION_CLOCKWISE, arcSize: D2D1_ARC_SIZE_SMALL });
                }
                g.EndFigure(D2D1_FIGURE_END_CLOSED);
                for dx in [-1.8f32, 1.8] {
                    let (l, t, rr, b) = (cx + (dx - 0.8) * s, cy - 3.5 * s, cx + (dx + 0.8) * s, cy + 3.5 * s);
                    g.BeginFigure(v(l, t), D2D1_FIGURE_BEGIN_FILLED);
                    g.AddLine(v(l, b));
                    g.AddLine(v(rr, b));
                    g.AddLine(v(rr, t));
                    g.EndFigure(D2D1_FIGURE_END_CLOSED);
                }
            });
            true
        }
        _ => false,
    }
}
