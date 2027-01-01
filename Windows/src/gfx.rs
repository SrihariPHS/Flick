//! Drawing: Direct3D 11 for the device, Direct2D and DirectWrite for content, and the
//! Windows compositor (the visual layer over DirectComposition) for real backdrop blur,
//! anti-aliased capsule clips, shadows and springs that run off the UI thread.

use windows::core::{Interface, HSTRING};
use windows::core::BOOL;
use windows_numerics::{Vector2, Vector3};
use windows::Foundation::{Size, TimeSpan};
use windows::Graphics::DirectX::{DirectXAlphaMode, DirectXPixelFormat};
use windows::System::DispatcherQueueController;
use windows::UI::Color;
use windows::UI::Composition::Desktop::DesktopWindowTarget;
use windows::UI::Composition::*;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Direct2D::Common::*;
use windows::Win32::Graphics::Direct2D::*;
use windows::Win32::Graphics::Direct3D::*;
use windows::Win32::Graphics::Direct3D11::*;
use windows::Win32::Graphics::DirectWrite::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::Graphics::Dxgi::*;
use windows::Win32::System::WinRT::Composition::*;
use windows::Win32::System::WinRT::*;

use crate::boxed::boxed;
use crate::theme::{Rgba, Theme};

// Keep the compositor timings beside the Mac view's current motion values. Windows uses
// the same visual states, so a longer or larger transition is immediately noticeable.
/// A row or an answer comes or goes inside the open pill.
pub const SHAPE: Spring = Spring(280.0, 0.06);
/// A drop, an answer and the open pill turn into each other.
pub const FORM: Spring = Spring(280.0, 0.06);
const EMERGE_MS: f32 = 300.0;
const EMERGE_BOUNCE: f32 = 0.15;

/// SwiftUI's `.spring(duration:bounce:)`.
#[derive(Clone, Copy)]
pub struct Spring(pub f32, pub f32);
impl Spring {
    /// How much of the way is behind it after `t` seconds, for what has to be moved by hand beside the compositor.
    pub fn at(self, t: f64) -> f64 {
        let (w, z) = (std::f64::consts::TAU / (self.0 as f64 / 1000.0), 1.0 - self.1 as f64);
        let d = w * (1.0 - z * z).max(1e-6).sqrt();
        1.0 - (-z * w * t).exp() * ((d * t).cos() + z * w / d * (d * t).sin())
    }
    /// Seconds until nobody could tell it from standing still.
    pub fn rests(self) -> f64 { self.0 as f64 / 1000.0 * 1.3 }
}

/// What Windows calls the period of a spring is the time for one radian of it, not for the whole turn that Apple's
/// `duration` is. Filmed: 340 ms put in as the period took half a second to be halfway. With 2π between them the two agree.
fn period(ms: f32) -> TimeSpan { TimeSpan { Duration: (ms * 10_000.0 / std::f32::consts::TAU) as i64 } }

#[test]
fn a_spring_is_as_quick_as_on_the_mac() {
    assert_eq!(period(314.16).Duration / 10_000, 50);
    assert!(FORM.at(0.0).abs() < 1e-6 && FORM.at(0.1) > 0.6 && FORM.at(0.2) > 0.93 && (FORM.at(FORM.rests()) - 1.0).abs() < 0.005);
}

pub struct Gfx {
    pub d2d: ID2D1Factory1,
    pub dwrite: IDWriteFactory,
    pub compositor: Compositor,
    pub graphics: CompositionGraphicsDevice,
    _device: ID3D11Device,
    _queue: DispatcherQueueController,
}

fn device(kind: D3D_DRIVER_TYPE) -> windows::core::Result<ID3D11Device> {
    let mut d = None;
    unsafe {
        D3D11CreateDevice(None, kind, HMODULE::default(), D3D11_CREATE_DEVICE_BGRA_SUPPORT, None, D3D11_SDK_VERSION, Some(&mut d), None, None)?;
    }
    d.ok_or_else(|| windows::core::Error::from(E_FAIL))
}

impl Gfx {
    pub fn new() -> windows::core::Result<Gfx> {
        unsafe {
            let queue = CreateDispatcherQueueController(DispatcherQueueOptions {
                dwSize: std::mem::size_of::<DispatcherQueueOptions>() as u32,
                threadType: DQTYPE_THREAD_CURRENT,
                apartmentType: DQTAT_COM_STA,
            })?;
            let d3d = device(D3D_DRIVER_TYPE_HARDWARE).or_else(|_| device(D3D_DRIVER_TYPE_WARP))?;
            let d2d: ID2D1Factory1 = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, Some(&D2D1_FACTORY_OPTIONS::default()))?;
            let dxgi: IDXGIDevice = d3d.cast()?;
            let d2d_device = d2d.CreateDevice(&dxgi)?;
            let dwrite: IDWriteFactory = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED)?;
            let compositor = Compositor::new()?;
            let interop: ICompositorInterop = compositor.cast()?;
            let graphics = interop.CreateGraphicsDevice(&d2d_device)?;
            Ok(Gfx { d2d, dwrite, compositor, graphics, _device: d3d, _queue: queue })
        }
    }

    pub fn color(c: Rgba) -> Color {
        let b = |v: f32| (v.clamp(0.0, 1.0) * 255.0).round() as u8;
        Color { A: b(c.3), R: b(c.0), G: b(c.1), B: b(c.2) }
    }

    fn surface(&self, w: i32, h: i32) -> windows::core::Result<CompositionDrawingSurface> {
        self.graphics.CreateDrawingSurface(Size { Width: w.max(1) as f32, Height: h.max(1) as f32 }, DirectXPixelFormat::B8G8R8A8UIntNormalized, DirectXAlphaMode::Premultiplied)
    }

    fn ease(&self) -> windows::core::Result<CubicBezierEasingFunction> {
        self.compositor.CreateCubicBezierEasingFunction(Vector2 { X: 0.0, Y: 0.0 }, Vector2 { X: 0.58, Y: 1.0 })
    }
    /// SwiftUI's `.easeIn`, for a box leaving.
    fn ease_in(&self) -> windows::core::Result<CubicBezierEasingFunction> {
        self.compositor.CreateCubicBezierEasingFunction(Vector2 { X: 0.42, Y: 0.0 }, Vector2 { X: 1.0, Y: 1.0 })
    }
    fn vec3_in(&self, ms: f32, value: Vector3) -> windows::core::Result<Vector3KeyFrameAnimation> {
        let a = self.compositor.CreateVector3KeyFrameAnimation()?;
        a.InsertKeyFrameWithEasingFunction(1.0, value, &self.ease_in()?)?;
        a.SetDuration(TimeSpan { Duration: (ms * 10_000.0) as i64 })?;
        Ok(a)
    }
    /// SwiftUI's `.spring(duration:bounce:)`. Without `from` it starts wherever the value is now, so it can be
    /// interrupted and sent somewhere else on the way.
    pub fn vec3(&self, ms: f32, bounce: f32, from: Option<Vector3>, to: Vector3) -> windows::core::Result<SpringVector3NaturalMotionAnimation> {
        let a = self.compositor.CreateSpringVector3Animation()?;
        a.SetPeriod(period(ms))?;
        a.SetDampingRatio(1.0 - bounce)?;
        if let Some(v) = from { a.SetInitialValue(&boxed(v))?; }
        a.SetFinalValue(&boxed(to))?;
        Ok(a)
    }
    pub fn vec2(&self, ms: f32, bounce: f32, from: Option<Vector2>, to: Vector2) -> windows::core::Result<SpringVector2NaturalMotionAnimation> {
        let a = self.compositor.CreateSpringVector2Animation()?;
        a.SetPeriod(period(ms))?;
        a.SetDampingRatio(1.0 - bounce)?;
        if let Some(v) = from { a.SetInitialValue(&boxed(v))?; }
        a.SetFinalValue(&boxed(to))?;
        Ok(a)
    }
    fn at_once2(&self, to: Vector2) -> windows::core::Result<Vector2KeyFrameAnimation> {
        let a = self.compositor.CreateVector2KeyFrameAnimation()?;
        for t in [0.0, 1.0] { a.InsertKeyFrame(t, to)?; }
        a.SetDuration(TimeSpan { Duration: 10_000 })?;
        Ok(a)
    }
    fn at_once3(&self, to: Vector3) -> windows::core::Result<Vector3KeyFrameAnimation> {
        let a = self.compositor.CreateVector3KeyFrameAnimation()?;
        for t in [0.0, 1.0] { a.InsertKeyFrame(t, to)?; }
        a.SetDuration(TimeSpan { Duration: 10_000 })?;
        Ok(a)
    }
    /// Everything started before the answer's `End` counts as one motion. Its window gets `message` when all of it is over.
    pub fn told_when_still(&self, window: HWND, message: u32, number: usize) -> windows::core::Result<CompositionScopedBatch> {
        let batch = self.compositor.CreateScopedBatch(CompositionBatchTypes::Animation)?;
        let window = window.0 as isize;
        batch.Completed(&windows::Foundation::TypedEventHandler::new(move |_, _| {
            unsafe { let _ = windows::Win32::UI::WindowsAndMessaging::PostMessageW(Some(HWND(window as _)), message, WPARAM(number), LPARAM(0)); }
            Ok(())
        }))?;
        Ok(batch)
    }
    /// SwiftUI's `.easeOut` on an opacity.
    pub fn fade(&self, from: Option<f32>, to: f32, delay: f32, ms: f32) -> windows::core::Result<ScalarKeyFrameAnimation> {
        let a = self.compositor.CreateScalarKeyFrameAnimation()?;
        if let Some(v) = from { a.InsertKeyFrame(0.0, v)?; }
        a.InsertKeyFrameWithEasingFunction(1.0, to, &self.ease()?)?;
        a.SetDuration(TimeSpan { Duration: (ms * 10_000.0) as i64 })?;
        if delay > 0.0 {
            a.SetDelayTime(TimeSpan { Duration: (delay * 10_000.0) as i64 })?;
            a.SetDelayBehavior(AnimationDelayBehavior::SetInitialValueBeforeDelay)?;
        }
        Ok(a)
    }
}

/// How a glass window comes and goes, from the Mac's view modifiers.
#[derive(Clone, Copy, Debug)]
pub struct Motion {
    /// Scale and upward offset, in points, while hidden.
    pub scale: f32,
    pub offset: f32,
    /// The spring that brings it in: duration in ms and bounce.
    pub show_ms: f32,
    pub bounce: f32,
    /// How it leaves: the same spring, or an ease-in of this many ms.
    pub hide_ease_in: Option<f32>,
    /// Shadow: opacity, radius and drop, in points.
    pub shadow: (f32, f32, f32),
    /// Room left around the shape for the shadow, in points.
    pub room: f32,
    /// How opaque it is where Windows can't blur what is behind. A box full of words stays whole.
    pub plain: f32,
}

impl Motion {
    /// The Mac pill uses a 0.9 starting scale, a 10 point lift and a 300 ms spring.
    pub const PILL: Motion = Motion { scale: 0.90, offset: 10.0, show_ms: 300.0, bounce: 0.10, hide_ease_in: Some(95.0), shadow: (0.10, 7.0, 3.0), room: 16.0, plain: 0.88 };
    /// Out of its icon on the taskbar and up to its place.
    pub const RISE: Motion = Motion { scale: 0.62, offset: 44.0, show_ms: 340.0, bounce: 0.16, hide_ease_in: Some(130.0), ..Motion::PILL };
    /// A short lift, keeping text legible throughout.
    pub const BOX: Motion = Motion { scale: 0.972, offset: 9.0, show_ms: 245.0, bounce: 0.045, hide_ease_in: Some(105.0), shadow: (0.11, 10.0, 4.0), room: 32.0, plain: 1.0 };
}

/// One glass window: a blurred backdrop clipped to a rounded shape, a soft shadow, and content drawn with Direct2D on
/// top. The shape lives on a canvas that can be larger than it is. While it changes, glass, outline, shadow and
/// content all follow the same spring inside a window that stays still, so nothing can land a frame apart.
pub struct Layer {
    _target: DesktopWindowTarget,
    pub root: ContainerVisual,
    /// Its shape has been moved by a spring before.
    sprung: bool,
    shadow: SpriteVisual,
    drop: DropShadow,
    pub motion: Motion,
    mask: CompositionDrawingSurface,
    mask_brush: CompositionNineGridBrush,
    backdrop: SpriteVisual,
    geometry: CompositionRoundedRectangleGeometry,
    outline: ShapeVisual,
    edge: CompositionRoundedRectangleGeometry,
    line: CompositionSpriteShape,
    body: ContainerVisual,
    page: ContainerVisual,
    content: SpriteVisual,
    surface: CompositionDrawingSurface,
    /// What was there before, on its way out.
    before: SpriteVisual,
    before_surface: CompositionDrawingSurface,
    /// The shape with room for its shadow, and where that is on the canvas.
    pub w: i32,
    pub h: i32,
    at: (i32, i32),
    canvas: (i32, i32),
    /// Shadow room around the shape, in pixels.
    pub margin: i32,
    pub radius: f32,
    shape: (f32, f32),
    /// Where it comes from and goes to when it is shown or hidden: a point on the shape, 0 to 1 each way.
    pub from: (f32, f32),
    look: Option<(bool, bool, [u8; 4], [u8; 4], u32, u32)>,
    beats: Vec<SpriteVisual>,
    beating: Option<(i32, i32, [u8; 3], bool)>,
    bars: Vec<SpriteVisual>,
    barring: Option<(i32, i32, [u8; 4], bool)>,
}

/// Where a shape goes on its canvas.
#[derive(Clone, Copy)]
pub struct Spot {
    pub w: i32,
    pub h: i32,
    pub radius: f32,
    pub margin: i32,
    pub at: (i32, i32),
    pub canvas: Option<(i32, i32)>,
}

impl Layer {
    pub fn new(gfx: &Gfx, hwnd: HWND) -> windows::core::Result<Layer> {
        unsafe {
            // Lets a desktop window use the host backdrop brush (Windows 11).
            let on = BOOL(1);
            let _ = DwmSetWindowAttribute(hwnd, DWMWINDOWATTRIBUTE(17), &on as *const BOOL as _, 4);
            let none = DWMNCRP_DISABLED;
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_NCRENDERING_POLICY, &none as *const _ as _, 4);
            let corner = DWMWCP_DONOTROUND;
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner as *const _ as _, 4);
            let c = &gfx.compositor;
            let interop: ICompositorDesktopInterop = c.cast()?;
            let target = interop.CreateDesktopWindowTarget(hwnd, true)?;
            let root = c.CreateContainerVisual()?;
            target.SetRoot(&root)?;
            let shadow = c.CreateSpriteVisual()?;
            let mask = gfx.surface(1, 1)?;
            // One picture of the corners, stretched in the middle, fits the shadow at every size on the way.
            let mask_brush = c.CreateNineGridBrush()?;
            mask_brush.SetSource(&c.CreateSurfaceBrushWithSurface(&mask)?)?;
            let drop = c.CreateDropShadow()?;
            drop.SetMask(&mask_brush)?;
            drop.SetColor(Color { A: 255, R: 0, G: 0, B: 0 })?;
            shadow.SetShadow(&drop)?;
            let backdrop = c.CreateSpriteVisual()?;
            let geometry = c.CreateRoundedRectangleGeometry()?;
            backdrop.SetClip(&c.CreateGeometricClipWithGeometry(&geometry)?)?;
            let edge = c.CreateRoundedRectangleGeometry()?;
            let line = c.CreateSpriteShapeWithGeometry(&edge)?;
            let outline = c.CreateShapeVisual()?;
            outline.Shapes()?.Append(&line)?;
            let body = c.CreateContainerVisual()?;
            body.SetClip(&c.CreateGeometricClipWithGeometry(&geometry)?)?;
            let sheet = || -> windows::core::Result<(SpriteVisual, CompositionDrawingSurface)> {
                let v = c.CreateSpriteVisual()?;
                let s = gfx.surface(1, 1)?;
                let b = c.CreateSurfaceBrushWithSurface(&s)?;
                // Never stretched, not even for the one frame in which its size and its window's differ.
                b.SetStretch(CompositionStretch::None)?;
                b.SetHorizontalAlignmentRatio(0.0)?;
                b.SetVerticalAlignmentRatio(0.0)?;
                v.SetBrush(&b)?;
                Ok((v, s))
            };
            let (content, surface) = sheet()?;
            let (before, before_surface) = sheet()?;
            before.SetOpacity(0.0)?;
            let page = c.CreateContainerVisual()?;
            body.Children()?.InsertAtTop(&page)?;
            page.Children()?.InsertAtTop(&before)?;
            page.Children()?.InsertAtTop(&content)?;
            let children = root.Children()?;
            children.InsertAtTop(&shadow)?;
            children.InsertAtTop(&backdrop)?;
            children.InsertAtTop(&outline)?;
            children.InsertAtTop(&body)?;
            Ok(Layer { _target: target, root, shadow, drop, motion: Motion::PILL, mask, mask_brush, backdrop, geometry, outline, edge, line, body, page, content, surface, before, before_surface,
                w: 0, h: 0, at: (0, 0), canvas: (0, 0), margin: 0, radius: 0.0, shape: (0.0, 0.0), from: (0.5, 0.0), look: None, beats: vec![], beating: None, bars: vec![], barring: None, sprung: false })
        }
    }

    /// Takes a new shape and place. With `spring`, everything goes there together from wherever it is now.
    pub fn shape(&mut self, gfx: &Gfx, theme: &Theme, to: Spot, s: f32, spring: Option<Spring>) -> windows::core::Result<()> {
        let Spot { w: sw, h: sh, radius, margin, at, .. } = to;
        let (w, h) = (sw + margin * 2, sh + margin * 2);
        let canvas = to.canvas.unwrap_or((w, h));
        let v = |x: f32, y: f32| Vector2 { X: x, Y: y };
        if canvas != self.canvas {
            let all = v(canvas.0 as f32, canvas.1 as f32);
            for c in [&self.root, &self.body, &self.page] { c.SetSize(all)?; }
            self.outline.SetSize(all)?;
            self.backdrop.SetSize(all)?;
            self.canvas = canvas;
        }
        if (w, h) != (self.w, self.h) {
            let interop: ICompositionDrawingSurfaceInterop = self.surface.cast()?;
            unsafe { interop.Resize(SIZE { cx: w, cy: h })?; }
            self.content.SetSize(v(w as f32, h as f32))?;
        }
        let page = Vector3 { X: at.0 as f32, Y: at.1 as f32, Z: 0.0 };
        if (radius - self.radius).abs() > 0.1 {
            self.draw_mask(radius)?;
        }
        // SwiftUI's shadow radius is a blur radius; the compositor's is about twice as wide a spread.
        let k = (margin as f32 / self.motion.room).max(1.0);
        let (o, blur, y) = self.motion.shadow;
        self.drop.SetOpacity(o)?;
        self.drop.SetBlurRadius(blur * 2.0 * k)?;
        self.drop.SetOffset(Vector3 { X: 0.0, Y: y * k, Z: 0.0 })?;
        let thick = if theme.high_contrast { 1.4 } else if theme.clear { 1.0 } else { 0.65 } * s;
        // The shine ends above the first line, however tall the glass is.
        self.dress(gfx, theme, thick, (11.0 * s / sh.max(1) as f32).min(0.36))?;
        let corner = v(radius, radius);
        self.geometry.SetCornerRadius(corner)?;
        self.edge.SetCornerRadius(v(radius - thick / 2.0, radius - thick / 2.0))?;
        let (place, size) = (v((at.0 + margin) as f32, (at.1 + margin) as f32), v(sw as f32, sh as f32));
        let (inner, inside) = (v(place.X + thick / 2.0, place.Y + thick / 2.0), v(size.X - thick, size.Y - thick));
        let deep = |p: Vector2| Vector3 { X: p.X, Y: p.Y, Z: 0.0 };
        let spring = spring.filter(|_| !theme.reduced_motion && self.shape.1 > 0.0);
        let (off, siz) = (HSTRING::from("Offset"), HSTRING::from("Size"));
        match spring {
            // One spring for all of it, from wherever each part is and at the speed it has, so a change of mind on the way
            // is one movement and the words and the microphone never leave the shape they are in.
            Some(Spring(ms, bounce)) => {
                self.sprung = true;
                for (g, p, z) in [(&self.geometry, place, size), (&self.edge, inner, inside)] {
                    g.StartAnimation(&off, &gfx.vec2(ms, bounce, None, p)?)?;
                    g.StartAnimation(&siz, &gfx.vec2(ms, bounce, None, z)?)?;
                }
                self.page.StartAnimation(&off, &gfx.vec3(ms, bounce, None, page)?)?;
                self.shadow.StartAnimation(&off, &gfx.vec3(ms, bounce, None, deep(place))?)?;
                self.shadow.StartAnimation(&siz, &gfx.vec2(ms, bounce, None, size)?)?;
            }
            // What a spring has moved doesn't take a new value set by hand: the pill's shape stayed where it was while its
            // window moved. A motion of one instant is taken.
            None if self.sprung => {
                for (g, p, z) in [(&self.geometry, place, size), (&self.edge, inner, inside)] {
                    g.StartAnimation(&off, &gfx.at_once2(p)?)?;
                    g.StartAnimation(&siz, &gfx.at_once2(z)?)?;
                }
                self.page.StartAnimation(&off, &gfx.at_once3(page)?)?;
                self.shadow.StartAnimation(&off, &gfx.at_once3(deep(place))?)?;
                self.shadow.StartAnimation(&siz, &gfx.at_once2(size)?)?;
            }
            None => {
                for (g, p, z) in [(&self.geometry, place, size), (&self.edge, inner, inside)] {
                    g.StopAnimation(&off)?;
                    g.StopAnimation(&siz)?;
                    g.SetOffset(p)?;
                    g.SetSize(z)?;
                }
                self.page.SetOffset(page)?;
                self.shadow.StopAnimation(&off)?;
                self.shadow.StopAnimation(&siz)?;
                self.shadow.SetOffset(deep(place))?;
                self.shadow.SetSize(size)?;
            }
        }
        (self.w, self.h, self.at, self.margin, self.radius, self.shape) = (w, h, at, margin, radius, (sw as f32, sh as f32));
        Ok(())
    }

    /// Glass or a plain fill, the shine on it and the light along its rim.
    fn dress(&mut self, gfx: &Gfx, theme: &Theme, thick: f32, shine: f32) -> windows::core::Result<()> {
        let bytes = |c: Rgba| { let c = Gfx::color(c); [c.A, c.R, c.G, c.B] };
        let plain = theme.solid_fill.alpha(if theme.clear { self.motion.plain } else { 1.0 });
        let look = (theme.solid, theme.clear, bytes(plain), bytes(theme.stroke), thick.to_bits(), shine.to_bits());
        if self.look == Some(look) {
            return Ok(());
        }
        let c = &gfx.compositor;
        let flat = |to: Rgba| -> windows::core::Result<CompositionBrush> { c.CreateColorBrushWithColor(Gfx::color(to))?.cast() };
        let fall = |stops: &[(f32, crate::glass::Ink)]| -> windows::core::Result<CompositionBrush> {
            let b = c.CreateLinearGradientBrush()?;
            b.SetStartPoint(Vector2 { X: 0.0, Y: 0.0 })?;
            b.SetEndPoint(Vector2 { X: 0.0, Y: 1.0 })?;
            for (at, i) in stops {
                b.ColorStops()?.Append(&c.CreateColorGradientStopWithOffsetAndColor(*at, Gfx::color(Rgba(i[0], i[1], i[2], i[3])))?)?;
            }
            b.cast()
        };
        // Redrawn for every new height, so the blur behind it is only put in when the glass itself changes.
        if self.look.is_none_or(|l| (l.0, l.1, l.2) != (look.0, look.1, look.2)) {
            let tone = if theme.dark { crate::glass::DARK } else { crate::glass::LIGHT };
            let glass = || crate::glass::tinted(c, &c.CreateHostBackdropBrush()?.cast()?, tone);
            self.backdrop.SetBrush(&if theme.solid { flat(plain)? } else { glass().or_else(|_| flat(plain))? })?;
        }
        if theme.clear {
            let top = crate::glass::shine(theme.dark);
            self.line.SetFillBrush(&fall(&[(0.0, top), (shine, [top[0], top[1], top[2], 0.0])])?)?;
            self.line.SetStrokeBrush(&fall(&crate::glass::rim(theme.dark))?)?;
        } else {
            self.line.SetFillBrush(None)?;
            self.line.SetStrokeBrush(&flat(theme.stroke)?)?;
        }
        self.line.SetStrokeThickness(thick)?;
        self.look = Some(look);
        Ok(())
    }

    fn draw_mask(&self, radius: f32) -> windows::core::Result<()> {
        let side = (radius.ceil() * 2.0) as i32 + 2;
        let interop: ICompositionDrawingSurfaceInterop = self.mask.cast()?;
        unsafe {
            interop.Resize(SIZE { cx: side, cy: side })?;
            let mut off = POINT::default();
            let dc: ID2D1DeviceContext = interop.BeginDraw(None, &mut off)?;
            dc.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
            let brush = dc.CreateSolidColorBrush(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 1.0 }, None)?;
            let (x, y) = (off.x as f32, off.y as f32);
            let rr = D2D1_ROUNDED_RECT { rect: D2D_RECT_F { left: x, top: y, right: x + side as f32, bottom: y + side as f32 }, radiusX: radius, radiusY: radius };
            dc.FillRoundedRectangle(&rr, &brush);
            interop.EndDraw()?;
        }
        self.mask_brush.SetInsets(radius.ceil())
    }

    /// Keeps what is drawn now, so it can fade away under what comes next. Call before `shape`.
    pub fn turn_over(&mut self, gfx: &Gfx, theme: &Theme) -> windows::core::Result<()> {
        if theme.reduced_motion || self.shape.1 <= 0.0 {
            return Ok(());
        }
        std::mem::swap(&mut self.content, &mut self.before);
        std::mem::swap(&mut self.surface, &mut self.before_surface);
        // The new one may have been some other size when it was last in front.
        let interop: ICompositionDrawingSurfaceInterop = self.surface.cast()?;
        unsafe { interop.Resize(SIZE { cx: self.w.max(1), cy: self.h.max(1) })?; }
        self.content.SetSize(Vector2 { X: self.w as f32, Y: self.h as f32 })?;
        let o = HSTRING::from("Opacity");
        self.before.StartAnimation(&o, &gfx.fade(None, 0.0, 0.0, 70.0)?)?;
        self.content.StartAnimation(&o, &gfx.fade(Some(0.0), 1.0, 30.0, 110.0)?)
    }

    /// Draws the content. `f` gets a context whose origin is the top-left pixel of the shape and its shadow room.
    pub fn draw(&self, f: impl FnOnce(&ID2D1DeviceContext)) -> windows::core::Result<()> {
        let interop: ICompositionDrawingSurfaceInterop = self.surface.cast()?;
        unsafe {
            let mut off = POINT::default();
            let dc: ID2D1DeviceContext = interop.BeginDraw(None, &mut off)?;
            dc.SetTransform(&windows_numerics::Matrix3x2::translation(off.x as f32, off.y as f32));
            dc.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
            dc.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            dc.SetAntialiasMode(D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
            f(&dc);
            dc.SetTransform(&windows_numerics::Matrix3x2::identity());
            interop.EndDraw()?;
        }
        Ok(())
    }

    /// A small rounded piece in one colour that the compositor moves by itself.
    fn piece(&self, gfx: &Gfx, w: f32, h: f32, color: Color) -> windows::core::Result<SpriteVisual> {
        let c = &gfx.compositor;
        let v = c.CreateSpriteVisual()?;
        let size = Vector2 { X: w, Y: h };
        v.SetSize(size)?;
        v.SetBrush(&c.CreateColorBrushWithColor(color)?)?;
        let round = c.CreateRoundedRectangleGeometry()?;
        round.SetSize(size)?;
        round.SetCornerRadius(Vector2 { X: w.min(h) / 2.0, Y: w.min(h) / 2.0 })?;
        v.SetClip(&c.CreateGeometricClipWithGeometry(&round)?)?;
        self.page.Children()?.InsertAtTop(&v)?;
        Ok(v)
    }

    /// Three soft beats while Flick works, centred on `at`. The compositor runs them, so they
    /// cost the app nothing, and they carry on undisturbed while the task moves along.
    pub fn beat(&mut self, gfx: &Gfx, at: Option<(f32, f32)>, s: f32, c: Rgba, still: bool) -> windows::core::Result<()> {
        let color = Gfx::color(c);
        let want = at.map(|(x, y)| (x.round() as i32, y.round() as i32, [color.R, color.G, color.B], still));
        if want == self.beating {
            return Ok(());
        }
        // Moved only: the beat goes on.
        if let (Some((x, y)), Some(old), Some(new)) = (at, self.beating, want) {
            if (old.2, old.3) == (new.2, new.3) && self.beats.len() == 3 {
                for (i, dot) in self.beats.iter().enumerate() {
                    dot.SetOffset(Vector3 { X: x - 2.5 * s + (i as f32 - 1.0) * 5.5 * s, Y: y - 2.5 * s, Z: 0.0 })?;
                }
                self.beating = want;
                return Ok(());
            }
        }
        for dot in self.beats.drain(..) {
            self.page.Children()?.Remove(&dot)?;
        }
        self.beating = want;
        let Some((x, y)) = at else { return Ok(()) };
        let comp = &gfx.compositor;
        for i in 0..3 {
            let d = 3.5 * s;
            let dot = self.piece(gfx, d, d, color)?;
            dot.SetOffset(Vector3 { X: x - d / 2.0 + (i as f32 - 1.0) * 5.5 * s, Y: y - d / 2.0, Z: 0.0 })?;
            dot.SetOpacity(if still { 0.85 } else { 0.3 })?;
            if !still {
                let ease = comp.CreateCubicBezierEasingFunction(Vector2 { X: 0.42, Y: 0.0 }, Vector2 { X: 0.58, Y: 1.0 })?;
                let a = comp.CreateScalarKeyFrameAnimation()?;
                for (t, v) in [(0.0, 0.3), (0.28, 1.0), (0.62, 0.3), (1.0, 0.3)] {
                    a.InsertKeyFrameWithEasingFunction(t, v, &ease)?;
                }
                a.SetDuration(TimeSpan { Duration: 13_500_000 })?;
                a.SetDelayTime(TimeSpan { Duration: i as i64 * 1_700_000 })?;
                a.SetIterationBehavior(AnimationIterationBehavior::Forever)?;
                dot.StartAnimation(&HSTRING::from("Opacity"), &a)?;
            }
            self.beats.push(dot);
        }
        Ok(())
    }

    /// The five bars of a call, centred on `at`. `level` moves them without drawing anything again.
    pub fn bars(&mut self, gfx: &Gfx, at: Option<(f32, f32)>, s: f32, c: Rgba, muted: bool, level: f32, wide: bool) -> windows::core::Result<()> {
        let color = Gfx::color(c);
        let want = at.map(|(x, y)| (x.round() as i32, y.round() as i32, [color.A, color.R, color.G, color.B], muted));
        let count = if wide { 9 } else { 5 };
        if want != self.barring || want.is_some() && self.bars.len() != count {
            for bar in self.bars.drain(..) {
                self.page.Children()?.Remove(&bar)?;
            }
            self.barring = want;
            if let Some((x, y)) = at {
                for i in 0..count {
                    let bar = self.piece(gfx, 2.5 * s, 22.0 * s, color)?;
                    bar.SetOffset(Vector3 { X: x + ((i as f32 - (count / 2) as f32) * 5.0 - 1.25) * s, Y: y - 11.0 * s, Z: 0.0 })?;
                    self.bars.push(bar);
                }
                return self.level(gfx, s, if muted { None } else { Some(level) }, false);
            }
        }
        Ok(())
    }

    /// The mark that moves by itself, if there is one.
    pub fn live(&mut self, gfx: &Gfx, mark: Option<crate::pill::Live>, s: f32, th: &Theme, muted: bool, level: f32) -> windows::core::Result<()> {
        use crate::pill::Live::*;
        self.beat(gfx, if let Some(Dots(x, y)) = mark { Some((x, y)) } else { None }, s, th.signal, th.reduced_motion)?;
        let (at, ink) = if let Some(Bars(x, y, ink) | Wave(x, y, ink)) = mark { (Some((x, y)), ink) } else { (None, th.signal) };
        self.bars(gfx, at, s, ink, muted, level, matches!(mark, Some(Wave(..))))
    }

    /// How loud it is, from 0 to 1. None is muted.
    pub fn level(&self, gfx: &Gfx, s: f32, level: Option<f32>, glide: bool) -> windows::core::Result<()> {
        let heights = [5.0, 11.0, 8.0, 14.0, 18.0, 13.0, 8.0, 11.0, 5.0];
        for (bar, k) in self.bars.iter().zip(&heights[(9 - self.bars.len()) / 2..]) {
            let h = level.map_or(2.5, |l| 2.5 + l.clamp(0.0, 1.0) * k) * s;
            // The clip decides how much of the bar is seen, so its ends stay round.
            let clip: CompositionGeometricClip = bar.Clip()?.cast()?;
            let round: CompositionRoundedRectangleGeometry = clip.Geometry()?.cast()?;
            let (size, place) = (Vector2 { X: 2.5 * s, Y: h }, Vector2 { X: 0.0, Y: (22.0 * s - h) / 2.0 });
            for (name, to) in [("Size", size), ("Offset", place)] {
                let name = HSTRING::from(name);
                if glide {
                    round.StartAnimation(&name, &gfx.vec2(130.0, 0.0, None, to)?)?;
                } else {
                    round.StopAnimation(&name)?;
                    if to == size { round.SetSize(to)?; } else { round.SetOffset(to)?; }
                }
            }
        }
        Ok(())
    }

    fn centre(&self, x: f32, y: f32) -> Vector3 {
        Vector3 { X: (self.at.0 + self.margin) as f32 + self.shape.0 * x, Y: (self.at.1 + self.margin) as f32 + self.shape.1 * y, Z: 0.0 }
    }

    /// Finish an interrupted entrance at its resting pose.
    pub fn settle(&self) -> windows::core::Result<()> {
        for property in ["Opacity", "Scale", "Offset"] {
            self.root.StopAnimation(&HSTRING::from(property))?;
        }
        self.root.SetOpacity(1.)?;
        self.root.SetScale(ONE)?;
        self.root.SetOffset(ZERO)
    }

    /// Settle the new surface without replaying the full window entrance.
    pub fn transition(&self, gfx: &Gfx) -> windows::core::Result<()> {
        self.root.StartAnimation(&HSTRING::from("Scale"), &gfx.vec3(245., 0.09, Some(Vector3 { X: 0.982, Y: 0.982, Z: 1. }), ONE)?)?;
        self.root.SetOpacity(1.)
    }

    /// Comes out of the side it was called from, past its place and back. `wait` lets what it belongs to come first.
    pub fn emerge(&self, gfx: &Gfx, theme: &Theme, from: f32, wait: f32) -> windows::core::Result<()> {
        if theme.reduced_motion {
            return self.settle();
        }
        let r = &self.root;
        r.SetCenterPoint(self.centre(if from > 0.0 { 1.0 } else { 0.0 }, 0.5))?;
        let late = |a: SpringVector3NaturalMotionAnimation| -> windows::core::Result<SpringVector3NaturalMotionAnimation> {
            a.SetDelayBehavior(AnimationDelayBehavior::SetInitialValueBeforeDelay)?;
            a.SetDelayTime(TimeSpan { Duration: (wait * 10_000.0) as i64 })?;
            Ok(a)
        };
        r.StartAnimation(&HSTRING::from("Opacity"), &gfx.fade(Some(0.0), 1.0, wait, 100.0)?)?;
        r.StartAnimation(&HSTRING::from("Scale"), &late(gfx.vec3(EMERGE_MS, EMERGE_BOUNCE, Some(Vector3 { X: 0.60, Y: 0.60, Z: 1.0 }), ONE)?)?)?;
        r.StartAnimation(&HSTRING::from("Offset"), &late(gfx.vec3(EMERGE_MS, EMERGE_BOUNCE, Some(Vector3 { X: from, Y: 0.0, Z: 0.0 }), ZERO)?)?)
    }

    /// The pose it has while hidden: smaller, and a little toward where it comes from.
    fn away(&self, scale: f32) -> (Vector3, Vector3) {
        let m = self.motion;
        let toward = if self.from.1 > 0.5 { 1.0 } else { -1.0 };
        (Vector3 { X: m.scale, Y: m.scale, Z: 1.0 }, Vector3 { X: 0.0, Y: toward * m.offset * scale, Z: 0.0 })
    }

    pub fn appear(&self, gfx: &Gfx, theme: &Theme, shown: bool, scale: f32) -> windows::core::Result<()> {
        let r = &self.root;
        let m = self.motion;
        if theme.reduced_motion {
            // SwiftUI drops the animation: it appears and goes at once.
            return self.settle();
        }
        r.SetCenterPoint(self.centre(self.from.0, self.from.1))?;
        let (small, lift) = self.away(scale);
        let (name_s, name_o, name_f) = (HSTRING::from("Scale"), HSTRING::from("Offset"), HSTRING::from("Opacity"));
        match (shown, m.hide_ease_in) {
            (false, Some(ms)) => {
                r.StartAnimation(&name_s, &gfx.vec3_in(ms, small)?)?;
                r.StartAnimation(&name_o, &gfx.vec3_in(ms, lift)?)?;
                r.StartAnimation(&name_f, &gfx.fade(None, 0.0, 0.0, ms)?)
            }
            _ => {
                let (pose, place, o) = if shown { (ONE, ZERO, 1.0) } else { (small, lift, 0.0) };
                r.StartAnimation(&name_s, &gfx.vec3(m.show_ms, m.bounce, None, pose)?)?;
                r.StartAnimation(&name_o, &gfx.vec3(m.show_ms, m.bounce, None, place)?)?;
                r.StartAnimation(&name_f, &gfx.fade(None, o, 0.0, 110.0)?)
            }
        }
    }

    /// How long `appear(false)` takes, so the window can be hidden once it has finished.
    pub fn hide_ms(&self) -> u32 {
        self.motion.hide_ease_in.unwrap_or(self.motion.show_ms) as u32 + 20
    }

    /// Puts the hidden pose in place before a window is shown, so it can grow in.
    pub fn hidden_pose(&self, theme: &Theme, scale: f32) -> windows::core::Result<()> {
        self.settle()?;
        if theme.reduced_motion {
            return Ok(());
        }
        let (small, lift) = self.away(scale);
        self.root.SetCenterPoint(self.centre(self.from.0, self.from.1))?;
        self.root.SetOpacity(0.0)?;
        self.root.SetScale(small)?;
        self.root.SetOffset(lift)
    }
}

const ONE: Vector3 = Vector3 { X: 1.0, Y: 1.0, Z: 1.0 };
const ZERO: Vector3 = Vector3 { X: 0.0, Y: 0.0, Z: 0.0 };

/// A see-through window with nothing but what is drawn on it. The numbered notes are made of these.
pub struct Sheet {
    _target: DesktopWindowTarget,
    root: ContainerVisual,
    surface: CompositionDrawingSurface,
    pub w: i32,
    pub h: i32,
}

impl Sheet {
    pub fn new(gfx: &Gfx, hwnd: HWND) -> windows::core::Result<Sheet> {
        let c = &gfx.compositor;
        let interop: ICompositorDesktopInterop = c.cast()?;
        let target = unsafe { interop.CreateDesktopWindowTarget(hwnd, true)? };
        let root = c.CreateContainerVisual()?;
        target.SetRoot(&root)?;
        let content = c.CreateSpriteVisual()?;
        let surface = gfx.surface(1, 1)?;
        content.SetBrush(&c.CreateSurfaceBrushWithSurface(&surface)?)?;
        content.SetRelativeSizeAdjustment(Vector2 { X: 1.0, Y: 1.0 })?;
        root.Children()?.InsertAtTop(&content)?;
        Ok(Sheet { _target: target, root, surface, w: 0, h: 0 })
    }
    pub fn draw(&mut self, w: i32, h: i32, f: impl FnOnce(&ID2D1DeviceContext)) -> windows::core::Result<()> {
        let interop: ICompositionDrawingSurfaceInterop = self.surface.cast()?;
        unsafe {
            if (w, h) != (self.w, self.h) {
                interop.Resize(SIZE { cx: w, cy: h })?;
                self.root.SetSize(Vector2 { X: w as f32, Y: h as f32 })?;
                (self.w, self.h) = (w, h);
            }
            let mut off = POINT::default();
            let dc: ID2D1DeviceContext = interop.BeginDraw(None, &mut off)?;
            dc.SetTransform(&windows_numerics::Matrix3x2::translation(off.x as f32, off.y as f32));
            dc.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
            dc.SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
            f(&dc);
            dc.SetTransform(&windows_numerics::Matrix3x2::identity());
            interop.EndDraw()?;
        }
        Ok(())
    }
    /// Grows in from `from` times its size, past its resting size and back, around a point in the window.
    pub fn pop(&self, gfx: &Gfx, theme: &Theme, from: f32, x: f32, y: f32) -> windows::core::Result<()> {
        self.root.SetOpacity(1.0)?;
        if theme.reduced_motion {
            return Ok(());
        }
        self.root.SetCenterPoint(Vector3 { X: x, Y: y, Z: 0.0 })?;
        let a = gfx.vec3(300.0, 0.14, Some(Vector3 { X: from, Y: from, Z: 1.0 }), ONE)?;
        self.root.StartAnimation(&HSTRING::from("Scale"), &a)
    }
    pub fn set_opacity(&self, to: f32) -> windows::core::Result<()> { self.root.SetOpacity(to) }
    #[allow(dead_code)]
    pub fn fade(&self, gfx: &Gfx, theme: &Theme, to: f32) -> windows::core::Result<()> {
        if theme.reduced_motion {
            return self.root.SetOpacity(to);
        }
        let a = gfx.compositor.CreateScalarKeyFrameAnimation()?;
        a.InsertKeyFrameWithEasingFunction(1.0, to, &gfx.ease()?)?;
        a.SetDuration(TimeSpan { Duration: 1_600_000 })?;
        self.root.StartAnimation(&HSTRING::from("Opacity"), &a)
    }
}

// ---------------------------------------------------------------------------------------
// Direct2D drawing helpers.

pub fn d2c(c: Rgba) -> D2D1_COLOR_F {
    D2D1_COLOR_F { r: c.0, g: c.1, b: c.2, a: c.3 }
}

pub fn rect(x: f32, y: f32, w: f32, h: f32) -> D2D_RECT_F {
    D2D_RECT_F { left: x, top: y, right: x + w, bottom: y + h }
}

pub struct Painter<'a> {
    /// None while measuring: nothing is drawn.
    pub dc: Option<&'a ID2D1DeviceContext>,
    pub dw: &'a IDWriteFactory,
    pub s: f32,
}

#[derive(Clone, Copy)]
pub enum Align {
    Left,
    Center,
    Right,
}

impl Painter<'_> {
    pub fn brush(&self, c: Rgba) -> Option<ID2D1SolidColorBrush> {
        unsafe { self.dc?.CreateSolidColorBrush(&d2c(c), None).ok() }
    }
    pub fn fill_round(&self, r: D2D_RECT_F, radius: f32, c: Rgba) {
        if let Some(b) = self.brush(c) {
            unsafe { self.dc.unwrap().FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: radius, radiusY: radius }, &b) }
        }
    }
    pub fn stroke_round(&self, r: D2D_RECT_F, radius: f32, c: Rgba, width: f32) {
        if let Some(b) = self.brush(c) {
            unsafe { self.dc.unwrap().DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: radius, radiusY: radius }, &b, width, None) }
        }
    }
    pub fn fill_circle(&self, cx: f32, cy: f32, r: f32, c: Rgba) {
        if let Some(b) = self.brush(c) {
            unsafe { self.dc.unwrap().FillEllipse(&D2D1_ELLIPSE { point: windows_numerics::Vector2 { X: cx, Y: cy }, radiusX: r, radiusY: r }, &b) }
        }
    }
    pub fn line(&self, x0: f32, y0: f32, x1: f32, y1: f32, c: Rgba, w: f32) {
        if let Some(b) = self.brush(c) {
            unsafe { self.dc.unwrap().DrawLine(windows_numerics::Vector2 { X: x0, Y: y0 }, windows_numerics::Vector2 { X: x1, Y: y1 }, &b, w, None) }
        }
    }
    pub fn format(&self, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT, italic: bool) -> Option<IDWriteTextFormat> {
        unsafe {
            self.dw
                .CreateTextFormat(&HSTRING::from(family), None, weight, if italic { DWRITE_FONT_STYLE_ITALIC } else { DWRITE_FONT_STYLE_NORMAL }, DWRITE_FONT_STRETCH_NORMAL, size * self.s, &HSTRING::from("en-us"))
                .ok()
        }
    }
    /// A laid-out paragraph. `max_lines` of 1 ends in an ellipsis when it doesn't fit.
    pub fn layout(&self, text: &str, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT, w: f32, max_lines: u32, italic: bool) -> Option<IDWriteTextLayout> {
        let f = self.format(family, size, weight, italic)?;
        let wide: Vec<u16> = text.encode_utf16().collect();
        unsafe {
            if max_lines == 1 {
                let _ = f.SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
                let sign = DWRITE_TRIMMING { granularity: DWRITE_TRIMMING_GRANULARITY_CHARACTER, delimiter: 0, delimiterCount: 0 };
                if let Ok(ell) = self.dw.CreateEllipsisTrimmingSign(&f) {
                    let _ = f.SetTrimming(&sign, &ell);
                }
            }
            let l = self.dw.CreateTextLayout(&wide, &f, w.max(1.0), 10_000.0).ok()?;
            Some(l)
        }
    }
    pub fn text_size(l: &IDWriteTextLayout) -> (f32, f32) {
        unsafe {
            let mut m = DWRITE_TEXT_METRICS::default();
            let _ = l.GetMetrics(&mut m);
            (m.widthIncludingTrailingWhitespace, m.height)
        }
    }
    pub fn draw_layout(&self, l: &IDWriteTextLayout, x: f32, y: f32, c: Rgba) {
        if let Some(b) = self.brush(c) {
            unsafe { self.dc.unwrap().DrawTextLayout(windows_numerics::Vector2 { X: x, Y: y }, l, &b, D2D1_DRAW_TEXT_OPTIONS_CLIP | D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT) }
        }
    }
    /// One line of text in a box, vertically centred. Returns its drawn width.
    pub fn text(&self, text: &str, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT, r: D2D_RECT_F, c: Rgba, align: Align) -> f32 {
        let Some(l) = self.layout(text, family, size, weight, r.right - r.left, 1, false) else { return 0.0 };
        unsafe {
            let _ = l.SetMaxHeight((r.bottom - r.top).max(1.0));
            let _ = l.SetTextAlignment(match align {
                Align::Left => DWRITE_TEXT_ALIGNMENT_LEADING,
                Align::Center => DWRITE_TEXT_ALIGNMENT_CENTER,
                Align::Right => DWRITE_TEXT_ALIGNMENT_TRAILING,
            });
            let _ = l.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        }
        let (w, _) = Self::text_size(&l);
        self.draw_layout(&l, r.left, r.top, c);
        w.min(r.right - r.left)
    }
    /// One line that, when too wide, loses its start rather than its end: `.truncationMode(.head)`.
    pub fn text_head(&self, text: &str, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT, italic: bool, r: D2D_RECT_F, c: Rgba) {
        let w = r.right - r.left;
        let fits = |t: &str| self.layout(t, family, size, weight, 10_000.0, 1, italic).map(|l| Self::text_size(&l).0).unwrap_or(0.0) <= w;
        let mut shown = text.to_string();
        if !fits(&shown) {
            let chars: Vec<char> = text.chars().collect();
            let (mut lo, mut hi) = (0usize, chars.len());
            // The fewest dropped characters that fit, found by halving.
            while lo < hi {
                let mid = (lo + hi) / 2;
                let t: String = std::iter::once('…').chain(chars[mid..].iter().copied()).collect();
                if fits(&t) { hi = mid } else { lo = mid + 1 }
            }
            shown = std::iter::once('…').chain(chars[lo..].iter().copied()).collect();
        }
        let Some(l) = self.layout(&shown, family, size, weight, w, 1, italic) else { return };
        unsafe {
            let _ = l.SetMaxHeight((r.bottom - r.top).max(1.0));
            let _ = l.SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
        }
        self.draw_layout(&l, r.left, r.top, c);
    }
    pub fn glyph(&self, g: char, size: f32, r: D2D_RECT_F, c: Rgba) {
        self.text(&g.to_string(), crate::theme::icon_font(), size, DWRITE_FONT_WEIGHT_NORMAL, r, c, Align::Center);
    }
    /// A rounded rectangle turned by `angle` degrees about its centre.
    pub fn fill_round_turned(&self, r: D2D_RECT_F, radius: f32, angle: f32, c: Rgba) {
        let Some(dc) = self.dc else { return };
        unsafe {
            let mut old = windows_numerics::Matrix3x2::identity();
            dc.GetTransform(&mut old);
            let centre = windows_numerics::Vector2 { X: (r.left + r.right) / 2.0, Y: (r.top + r.bottom) / 2.0 };
            dc.SetTransform(&(windows_numerics::Matrix3x2::rotation_around(angle, centre) * old));
            self.fill_round(r, radius, c);
            dc.SetTransform(&old);
        }
    }
    /// A path built by `f`, filled and/or stroked with round joins and caps.
    pub fn path(&self, fill: Option<Rgba>, stroke: Option<(Rgba, f32)>, f: impl FnOnce(&ID2D1GeometrySink)) {
        let Some(dc) = self.dc else { return };
        unsafe {
            let Ok(factory) = dc.GetFactory() else { return };
            let Ok(geo) = factory.CreatePathGeometry() else { return };
            let Ok(sink) = geo.Open() else { return };
            sink.SetFillMode(D2D1_FILL_MODE_WINDING);
            f(&sink);
            if sink.Close().is_err() {
                return;
            }
            if let Some(c) = fill {
                if let Some(b) = self.brush(c) {
                    dc.FillGeometry(&geo, &b, None);
                }
            }
            if let Some((c, w)) = stroke {
                let props = D2D1_STROKE_STYLE_PROPERTIES { startCap: D2D1_CAP_STYLE_ROUND, endCap: D2D1_CAP_STYLE_ROUND, dashCap: D2D1_CAP_STYLE_ROUND, lineJoin: D2D1_LINE_JOIN_ROUND, ..Default::default() };
                let style = factory.CreateStrokeStyle(&props, None).ok();
                if let Some(b) = self.brush(c) {
                    dc.DrawGeometry(&geo, &b, w, style.as_ref());
                }
            }
        }
    }
    /// The outline of several rounded rectangles merged into one shape, each turned by an angle
    /// in degrees about its centre: how the hand is drawn.
    pub fn stroke_union(&self, parts: &[(D2D_RECT_F, f32, f32)], c: Rgba, width: f32) {
        let Some(dc) = self.dc else { return };
        unsafe {
            let Ok(factory) = dc.GetFactory() else { return };
            let mut shape: Option<ID2D1Geometry> = None;
            for &(r, radius, angle) in parts {
                let Ok(rr) = factory.CreateRoundedRectangleGeometry(&D2D1_ROUNDED_RECT { rect: r, radiusX: radius, radiusY: radius }) else { continue };
                let centre = windows_numerics::Vector2 { X: (r.left + r.right) / 2.0, Y: (r.top + r.bottom) / 2.0 };
                let turn = windows_numerics::Matrix3x2::rotation_around(angle, centre);
                let Ok(part) = factory.CreateTransformedGeometry(&rr, &turn) else { continue };
                let part: ID2D1Geometry = part.into();
                shape = Some(match shape.take() {
                    None => part,
                    Some(acc) => {
                        let merged = (|| -> windows::core::Result<ID2D1Geometry> {
                            let out = factory.CreatePathGeometry()?;
                            let sink = out.Open()?;
                            acc.CombineWithGeometry(&part, D2D1_COMBINE_MODE_UNION, None, 0.05, &sink)?;
                            sink.Close()?;
                            Ok(out.into())
                        })();
                        merged.unwrap_or(acc)
                    }
                });
            }
            let Some(shape) = shape else { return };
            let props = D2D1_STROKE_STYLE_PROPERTIES { lineJoin: D2D1_LINE_JOIN_ROUND, ..Default::default() };
            let style = factory.CreateStrokeStyle(&props, None).ok();
            if let Some(b) = self.brush(c) {
                dc.DrawGeometry(&shape, &b, width, style.as_ref());
            }
        }
    }
    pub fn measure(&self, text: &str, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT) -> f32 {
        self.layout(text, family, size, weight, 10_000.0, 1, false).map(|l| Self::text_size(&l).0).unwrap_or(0.0)
    }
}
