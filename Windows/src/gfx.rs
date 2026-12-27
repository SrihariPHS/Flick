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

use crate::theme::{Rgba, Theme};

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

    /// A soft spring as a curve: a quick start, a slight overshoot, a damped landing.
    /// With no starting key frame it begins wherever the value is now, so it can be
    /// interrupted and retargeted mid-flight.
    fn ease(&self, bounce: f32) -> windows::core::Result<CubicBezierEasingFunction> {
        self.compositor.CreateCubicBezierEasingFunction(Vector2 { X: 0.2, Y: 1.0 + bounce }, Vector2 { X: 0.32, Y: 1.0 })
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
    pub fn vec3(&self, ms: f32, bounce: f32, value: Vector3) -> windows::core::Result<Vector3KeyFrameAnimation> {
        let a = self.compositor.CreateVector3KeyFrameAnimation()?;
        a.InsertKeyFrameWithEasingFunction(1.0, value, &self.ease(bounce)?)?;
        a.SetDuration(TimeSpan { Duration: (ms * 10_000.0) as i64 })?;
        Ok(a)
    }
    pub fn vec2(&self, ms: f32, bounce: f32, value: Vector2) -> windows::core::Result<Vector2KeyFrameAnimation> {
        let a = self.compositor.CreateVector2KeyFrameAnimation()?;
        a.InsertKeyFrameWithEasingFunction(1.0, value, &self.ease(bounce)?)?;
        a.SetDuration(TimeSpan { Duration: (ms * 10_000.0) as i64 })?;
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
}

impl Motion {
    /// `.scaleEffect(0.86, anchor: .top)`, `.offset(y: -13)`, `.spring(duration: 0.34, bounce: 0.12)`,
    /// `.shadow(color: .black.opacity(0.10), radius: 7, y: 3)`.
    pub const PILL: Motion = Motion { scale: 0.94, offset: 7.0, show_ms: 240.0, bounce: 0.08, hide_ease_in: Some(95.0), shadow: (0.10, 7.0, 3.0), room: 16.0 };
    /// A short lift, keeping text legible throughout.
    pub const BOX: Motion = Motion { scale: 0.972, offset: 9.0, show_ms: 245.0, bounce: 0.045, hide_ease_in: Some(105.0), shadow: (0.11, 10.0, 4.0), room: 32.0 };
}

/// One glass window: a blurred backdrop clipped to a rounded shape, a soft shadow, and
/// content drawn with Direct2D on top.
pub struct Layer {
    _target: DesktopWindowTarget,
    pub root: ContainerVisual,
    shadow: SpriteVisual,
    drop: DropShadow,
    pub motion: Motion,
    mask: CompositionDrawingSurface,
    backdrop: SpriteVisual,
    geometry: CompositionRoundedRectangleGeometry,
    content: SpriteVisual,
    surface: CompositionDrawingSurface,
    pub w: i32,
    pub h: i32,
    /// Shadow room around the shape, in pixels.
    pub margin: i32,
    pub radius: f32,
    pub shape_h: f32,
    solid: Option<bool>,
    beats: Vec<SpriteVisual>,
    beating: Option<(i32, i32, [u8; 3], bool)>,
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
            let mask_brush = c.CreateSurfaceBrushWithSurface(&mask)?;
            shadow.SetBrush(&mask_brush)?;
            let drop = c.CreateDropShadow()?;
            drop.SetMask(&mask_brush)?;
            drop.SetColor(Color { A: 255, R: 0, G: 0, B: 0 })?;
            shadow.SetShadow(&drop)?;
            let backdrop = c.CreateSpriteVisual()?;
            let geometry = c.CreateRoundedRectangleGeometry()?;
            let clip = c.CreateGeometricClipWithGeometry(&geometry)?;
            backdrop.SetClip(&clip)?;
            let content = c.CreateSpriteVisual()?;
            let surface = gfx.surface(1, 1)?;
            content.SetBrush(&c.CreateSurfaceBrushWithSurface(&surface)?)?;
            let children = root.Children()?;
            children.InsertAtTop(&shadow)?;
            children.InsertAtTop(&backdrop)?;
            children.InsertAtTop(&content)?;
            Ok(Layer { _target: target, root, shadow, drop, motion: Motion::PILL, mask, backdrop, geometry, content, surface, w: 0, h: 0, margin: 0, radius: 0.0, shape_h: 0.0, solid: None, beats: vec![], beating: None })
        }
    }

    /// For an ordinary window, whose frame, shadow and corners Windows draws.
    pub fn framed(&self, hwnd: HWND) {
        unsafe {
            let on = DWMNCRP_ENABLED;
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_NCRENDERING_POLICY, &on as *const _ as _, 4);
            let corner = DWMWCP_DEFAULT;
            let _ = DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner as *const _ as _, 4);
        }
        let _ = self.shadow.SetIsVisible(false);
        let _ = self.backdrop.SetIsVisible(false);
    }

    /// Sizes everything for a shape `sw`×`sh` with corner `radius`, inside `margin`.
    pub fn shape(&mut self, gfx: &Gfx, theme: &Theme, sw: i32, sh: i32, radius: f32, margin: i32, animate: bool) -> windows::core::Result<()> {
        let (w, h) = (sw + margin * 2, sh + margin * 2);
        let resized = w != self.w || h != self.h;
        let moved_shape = (sh as f32 - self.shape_h).abs() > 0.5 || (radius - self.radius).abs() > 0.1;
        let interop: ICompositionDrawingSurfaceInterop = self.surface.cast()?;
        unsafe {
            if resized {
                interop.Resize(SIZE { cx: w, cy: h })?;
                let m: ICompositionDrawingSurfaceInterop = self.mask.cast()?;
                m.Resize(SIZE { cx: sw, cy: sh })?;
            }
        }
        let full = Vector2 { X: w as f32, Y: h as f32 };
        self.content.SetSize(full)?;
        self.root.SetSize(full)?;
        let body = Vector2 { X: sw as f32, Y: sh as f32 };
        let at = Vector3 { X: margin as f32, Y: margin as f32, Z: 0.0 };
        self.backdrop.SetOffset(at)?;
        self.shadow.SetOffset(at)?;
        self.shadow.SetSize(body)?;
        self.backdrop.SetSize(Vector2 { X: sw as f32, Y: h as f32 })?;
        self.geometry.SetCornerRadius(Vector2 { X: radius, Y: radius })?;
        // SwiftUI's shadow radius is a blur radius; the compositor's is about twice as wide a spread.
        let k = (margin as f32 / self.motion.room).max(1.0);
        let (o, blur, y) = self.motion.shadow;
        self.drop.SetOpacity(o)?;
        self.drop.SetBlurRadius(blur * 2.0 * k)?;
        self.drop.SetOffset(Vector3 { X: 0.0, Y: y * k, Z: 0.0 })?;
        if animate && !theme.reduced_motion && self.shape_h > 0.0 && moved_shape {
            let a = gfx.vec2(380.0, 0.04, body)?;
            self.geometry.StartAnimation(&HSTRING::from("Size"), &a)?;
        } else {
            self.geometry.SetSize(body)?;
        }
        if self.solid != Some(theme.solid) || resized {
            let c = &gfx.compositor;
            if theme.solid {
                self.backdrop.SetBrush(&c.CreateColorBrushWithColor(Gfx::color(theme.solid_fill))?)?;
            } else {
                self.backdrop.SetBrush(&c.CreateHostBackdropBrush()?)?;
            }
            self.solid = Some(theme.solid);
        }
        if resized || moved_shape {
            self.draw_mask(gfx, sw, sh, radius)?;
        }
        self.w = w;
        self.h = h;
        self.margin = margin;
        self.radius = radius;
        self.shape_h = sh as f32;
        Ok(())
    }

    fn draw_mask(&self, _gfx: &Gfx, sw: i32, sh: i32, radius: f32) -> windows::core::Result<()> {
        let interop: ICompositionDrawingSurfaceInterop = self.mask.cast()?;
        unsafe {
            let mut off = POINT::default();
            let dc: ID2D1DeviceContext = interop.BeginDraw(None, &mut off)?;
            dc.Clear(Some(&D2D1_COLOR_F { r: 0.0, g: 0.0, b: 0.0, a: 0.0 }));
            let brush = dc.CreateSolidColorBrush(&D2D1_COLOR_F { r: 0.5, g: 0.5, b: 0.5, a: 1.0 }, None)?;
            // A little smaller than the shape, or its grey shows as a dark rim where the edge is smoothed.
            let rr = D2D1_ROUNDED_RECT { rect: D2D_RECT_F { left: off.x as f32 + 1.0, top: off.y as f32 + 1.0, right: (off.x + sw) as f32 - 1.0, bottom: (off.y + sh) as f32 - 1.0 }, radiusX: radius - 1.0, radiusY: radius - 1.0 };
            dc.FillRoundedRectangle(&rr, &brush);
            interop.EndDraw()?;
        }
        Ok(())
    }

    /// Draws the content. `f` gets a context whose origin is the window's top-left pixel.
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

    /// Three soft beats while Flick works, centred on `at`. The compositor runs them, so they
    /// cost the app nothing, and they carry on undisturbed while the task moves along.
    pub fn beat(&mut self, gfx: &Gfx, at: Option<(f32, f32)>, s: f32, c: Rgba, still: bool) -> windows::core::Result<()> {
        let color = Gfx::color(c);
        let want = at.map(|(x, y)| (x.round() as i32, y.round() as i32, [color.R, color.G, color.B], still));
        if want == self.beating {
            return Ok(());
        }
        for dot in self.beats.drain(..) {
            self.root.Children()?.Remove(&dot)?;
        }
        self.beating = want;
        let Some((x, y)) = at else { return Ok(()) };
        let comp = &gfx.compositor;
        for i in 0..3 {
            let d = 5.0 * s;
            let dot = comp.CreateSpriteVisual()?;
            dot.SetSize(Vector2 { X: d, Y: d })?;
            dot.SetBrush(&comp.CreateColorBrushWithColor(color)?)?;
            let round = comp.CreateRoundedRectangleGeometry()?;
            round.SetSize(Vector2 { X: d, Y: d })?;
            round.SetCornerRadius(Vector2 { X: d / 2.0, Y: d / 2.0 })?;
            dot.SetClip(&comp.CreateGeometricClipWithGeometry(&round)?)?;
            dot.SetOffset(Vector3 { X: x - d / 2.0 + (i as f32 - 1.0) * 7.0 * s, Y: y - d / 2.0, Z: 0.0 })?;
            dot.SetOpacity(if still { 0.85 } else { 0.3 })?;
            self.root.Children()?.InsertAtTop(&dot)?;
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

    /// Finish an interrupted entrance at its resting pose.
    pub fn settle(&self) -> windows::core::Result<()> {
        for property in ["Opacity","Scale","Offset"] {
            self.root.StopAnimation(&HSTRING::from(property))?;
        }
        self.root.SetOpacity(1.)?;
        self.root.SetScale(Vector3{X:1.,Y:1.,Z:1.})?;
        self.root.SetOffset(Vector3{X:0.,Y:0.,Z:0.})
    }

    /// Settle the new surface without replaying the full window entrance.
    pub fn transition(&self, gfx:&Gfx) -> windows::core::Result<()> {
        let scale=gfx.vec3(245.,0.09,Vector3{X:1.,Y:1.,Z:1.})?;
        scale.InsertKeyFrame(0.,Vector3{X:0.982,Y:0.982,Z:1.})?;
        self.root.StartAnimation(&HSTRING::from("Scale"),&scale)?;
        self.root.SetOpacity(1.)?;
        Ok(())
    }

    /// Comes out of the side it was called from, past its place and back.
    pub fn emerge(&self, gfx: &Gfx, theme: &Theme, from: f32) -> windows::core::Result<()> {
        if theme.reduced_motion {
            return self.settle();
        }
        let r = &self.root;
        r.SetCenterPoint(Vector3 { X: if from > 0.0 { self.w as f32 } else { 0.0 }, Y: self.h as f32 / 2.0, Z: 0.0 })?;
        let (one, still) = (Vector3 { X: 1.0, Y: 1.0, Z: 1.0 }, Vector3 { X: 0.0, Y: 0.0, Z: 0.0 });
        let grow = gfx.vec3(480.0, 0.27, one)?;
        grow.InsertKeyFrame(0.0, Vector3 { X: 0.62, Y: 0.82, Z: 1.0 })?;
        let slide = gfx.vec3(480.0, 0.27, still)?;
        slide.InsertKeyFrame(0.0, Vector3 { X: from, Y: 0.0, Z: 0.0 })?;
        r.StartAnimation(&HSTRING::from("Scale"), &grow)?;
        r.StartAnimation(&HSTRING::from("Offset"), &slide)
    }

    pub fn appear(&self, gfx: &Gfx, theme: &Theme, shown: bool, scale: f32) -> windows::core::Result<()> {
        let r = &self.root;
        let m = self.motion;
        r.SetCenterPoint(Vector3 { X: self.w as f32 / 2.0, Y: self.margin as f32, Z: 0.0 })?;
        // Only the backdrop is translucent. Never interpolate the ink or control opacity.
        r.SetOpacity(1.)?;
        let (s,y)=if shown {(1.,0.)}else{(m.scale,-m.offset*scale)};
        if theme.reduced_motion {
            // SwiftUI drops the animation: it appears and goes at once.

            r.SetScale(Vector3 { X: 1.0, Y: 1.0, Z: 1.0 })?;
            r.SetOffset(Vector3 { X: 0.0, Y: 0.0, Z: 0.0 })?;
            return Ok(());
        }
        let pose = Vector3 { X: s, Y: s, Z: 1.0 };
        let lift = Vector3 { X: 0.0, Y: y, Z: 0.0 };
        match (shown, m.hide_ease_in) {
            (false, Some(ms)) => {
                r.StartAnimation(&HSTRING::from("Scale"), &gfx.vec3_in(ms, pose)?)?;
                r.StartAnimation(&HSTRING::from("Offset"), &gfx.vec3_in(ms, lift)?)?;
            }
            _ => {
                r.StartAnimation(&HSTRING::from("Scale"), &gfx.vec3(m.show_ms, m.bounce, pose)?)?;
                r.StartAnimation(&HSTRING::from("Offset"), &gfx.vec3(m.show_ms, m.bounce, lift)?)?;
            }
        }
        Ok(())
    }

    /// How long `appear(false)` takes, so the window can be hidden once it has finished.
    pub fn hide_ms(&self) -> u32 {
        self.motion.hide_ease_in.unwrap_or(self.motion.show_ms) as u32 + 20
    }

    /// Puts the hidden pose in place before a window is shown, so it can grow in.
    pub fn hidden_pose(&self, theme: &Theme, scale: f32) -> windows::core::Result<()> {
        if theme.reduced_motion {
            return self.root.SetOpacity(1.0);
        }
        let m = self.motion;
        self.root.SetCenterPoint(Vector3 { X: self.w as f32 / 2.0, Y: self.margin as f32, Z: 0.0 })?;
        self.root.SetOpacity(1.0)?;
        self.root.SetScale(Vector3 { X: m.scale, Y: m.scale, Z: 1.0 })?;
        self.root.SetOffset(Vector3 { X: 0.0, Y: -m.offset * scale, Z: 0.0 })
    }
}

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
        let a = gfx.vec3(420.0, 0.34, Vector3 { X: 1.0, Y: 1.0, Z: 1.0 })?;
        a.InsertKeyFrame(0.0, Vector3 { X: from, Y: from, Z: 1.0 })?;
        self.root.StartAnimation(&HSTRING::from("Scale"), &a)
    }
    pub fn fade(&self, gfx: &Gfx, theme: &Theme, to: f32) -> windows::core::Result<()> {
        if theme.reduced_motion {
            return self.root.SetOpacity(to);
        }
        let a = gfx.compositor.CreateScalarKeyFrameAnimation()?;
        a.InsertKeyFrameWithEasingFunction(1.0, to, &gfx.ease(0.0)?)?;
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
    /// The same, in several colours along a line.
    pub fn fill_round_stops(&self, r: D2D_RECT_F, radius: f32, a: windows_numerics::Vector2, b: windows_numerics::Vector2, stops: &[D2D1_GRADIENT_STOP]) {
        let Some(dc) = self.dc else { return };
        let target: &ID2D1RenderTarget = dc;
        unsafe {
            let brush = target.CreateGradientStopCollection(stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP)
                .and_then(|s| target.CreateLinearGradientBrush(&D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES { startPoint: a, endPoint: b }, None, &s));
            if let Ok(b) = brush { dc.FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: radius, radiusY: radius }, &b); }
        }
    }
    /// From one colour at the top to another at the bottom.
    pub fn fill_down(&self, r: D2D_RECT_F, from: Rgba, to: Rgba) {
        if let Some(b) = self.fade((0.0, r.top), (0.0, r.bottom), from, to) {
            unsafe { self.dc.unwrap().FillRectangle(&r, &b) }
        }
    }
    /// A rounded rectangle, going from one colour at the top left to another at the bottom right.
    pub fn fill_round_fade(&self, r: D2D_RECT_F, radius: f32, from: Rgba, to: Rgba) {
        match self.fade((r.left, r.top), (r.right, r.bottom), from, to) {
            Some(b) => unsafe { self.dc.unwrap().FillRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: radius, radiusY: radius }, &b) },
            None => self.fill_round(r, radius, from),
        }
    }
    /// An outline that goes from one colour at the top to another at the bottom, as light falls on an edge.
    pub fn stroke_round_fade(&self, r: D2D_RECT_F, radius: f32, top: Rgba, bottom: Rgba, width: f32) {
        if let Some(b) = self.fade((r.left, r.top), (r.left, r.bottom), top, bottom) {
            unsafe { self.dc.unwrap().DrawRoundedRectangle(&D2D1_ROUNDED_RECT { rect: r, radiusX: radius, radiusY: radius }, &b, width, None) }
        }
    }
    fn fade(&self, a: (f32, f32), b: (f32, f32), from: Rgba, to: Rgba) -> Option<ID2D1LinearGradientBrush> {
        let target: &ID2D1RenderTarget = self.dc?;
        let stops = [D2D1_GRADIENT_STOP { position: 0.0, color: d2c(from) }, D2D1_GRADIENT_STOP { position: 1.0, color: d2c(to) }];
        let at = D2D1_LINEAR_GRADIENT_BRUSH_PROPERTIES { startPoint: windows_numerics::Vector2 { X: a.0, Y: a.1 }, endPoint: windows_numerics::Vector2 { X: b.0, Y: b.1 } };
        unsafe {
            let stops = target.CreateGradientStopCollection(&stops, D2D1_GAMMA_2_2, D2D1_EXTEND_MODE_CLAMP).ok()?;
            target.CreateLinearGradientBrush(&at, None, &stops).ok()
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
    /// Text with tabular figures, like SwiftUI's `.monospacedDigit()`, so a ticking clock
    /// doesn't shuffle. Returns its width.
    pub fn text_tabular(&self, text: &str, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT, x: f32, cy: f32, c: Rgba) -> f32 {
        let Some(l) = self.layout(text, family, size, weight, 10_000.0, 1, false) else { return 0.0 };
        unsafe {
            if let Ok(t) = self.dw.CreateTypography() {
                let _ = t.AddFontFeature(DWRITE_FONT_FEATURE { nameTag: DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES, parameter: 1 });
                let _ = l.SetTypography(&t, DWRITE_TEXT_RANGE { startPosition: 0, length: text.encode_utf16().count() as u32 });
            }
        }
        let (w, h) = Self::text_size(&l);
        if self.dc.is_some() {
            self.draw_layout(&l, x, cy - h / 2.0, c);
        }
        w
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
