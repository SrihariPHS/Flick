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
    pub fn scalar(&self, ms: f32, bounce: f32, value: f32) -> windows::core::Result<ScalarKeyFrameAnimation> {
        let a = self.compositor.CreateScalarKeyFrameAnimation()?;
        a.InsertKeyFrameWithEasingFunction(1.0, value, &self.ease(bounce)?)?;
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

/// One glass window: a blurred backdrop clipped to a rounded shape, a soft shadow, and
/// content drawn with Direct2D on top.
pub struct Layer {
    _target: DesktopWindowTarget,
    pub root: ContainerVisual,
    shadow: SpriteVisual,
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
            drop.SetBlurRadius(16.0)?;
            drop.SetOffset(Vector3 { X: 0.0, Y: 4.0, Z: 0.0 })?;
            drop.SetColor(Color { A: 255, R: 0, G: 0, B: 0 })?;
            drop.SetOpacity(0.16)?;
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
            Ok(Layer { _target: target, root, shadow, mask, backdrop, geometry, content, surface, w: 0, h: 0, margin: 0, radius: 0.0, shape_h: 0.0, solid: None })
        }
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
            let rr = D2D1_ROUNDED_RECT { rect: D2D_RECT_F { left: off.x as f32, top: off.y as f32, right: (off.x + sw) as f32, bottom: (off.y + sh) as f32 }, radiusX: radius, radiusY: radius };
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

    /// The Mac's appear: from 86% at the top edge, 13 points up, transparent, to rest.
    pub fn appear(&self, gfx: &Gfx, theme: &Theme, shown: bool, scale: f32) -> windows::core::Result<()> {
        let r = &self.root;
        r.SetCenterPoint(Vector3 { X: self.w as f32 / 2.0, Y: self.margin as f32, Z: 0.0 })?;
        let (o, s, y) = if shown { (1.0, 1.0, 0.0) } else { (0.0, 0.86, -13.0 * scale) };
        if theme.reduced_motion {
            r.SetOpacity(o)?;
            r.SetScale(Vector3 { X: 1.0, Y: 1.0, Z: 1.0 })?;
            r.SetOffset(Vector3 { X: 0.0, Y: 0.0, Z: 0.0 })?;
            return Ok(());
        }
        let ms = if shown { 340.0 } else { 220.0 };
        r.StartAnimation(&HSTRING::from("Opacity"), &gfx.scalar(ms * 0.7, 0.0, o)?)?;
        r.StartAnimation(&HSTRING::from("Scale"), &gfx.vec3(ms, if shown { 0.12 } else { 0.0 }, Vector3 { X: s, Y: s, Z: 1.0 })?)?;
        r.StartAnimation(&HSTRING::from("Offset"), &gfx.vec3(ms, if shown { 0.12 } else { 0.0 }, Vector3 { X: 0.0, Y: y, Z: 0.0 })?)?;
        Ok(())
    }

    /// Puts the hidden pose in place before a window is shown, so it can grow in.
    pub fn hidden_pose(&self, theme: &Theme, scale: f32) -> windows::core::Result<()> {
        if theme.reduced_motion {
            return self.root.SetOpacity(1.0);
        }
        self.root.SetCenterPoint(Vector3 { X: self.w as f32 / 2.0, Y: self.margin as f32, Z: 0.0 })?;
        self.root.SetOpacity(0.0)?;
        self.root.SetScale(Vector3 { X: 0.86, Y: 0.86, Z: 1.0 })?;
        self.root.SetOffset(Vector3 { X: 0.0, Y: -13.0 * scale, Z: 0.0 })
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
    pub fn glyph(&self, g: char, size: f32, r: D2D_RECT_F, c: Rgba) {
        self.text(&g.to_string(), crate::theme::icon_font(), size, DWRITE_FONT_WEIGHT_NORMAL, r, c, Align::Center);
    }
    pub fn measure(&self, text: &str, family: &str, size: f32, weight: DWRITE_FONT_WEIGHT) -> f32 {
        self.layout(text, family, size, weight, 10_000.0, 1, false).map(|l| Self::text_size(&l).0).unwrap_or(0.0)
    }
}
