//! Light and dark, accent, reduced motion, transparency and contrast, as Windows reports them.
//! Colours follow the Mac's glass surface: a faint cool tint over a real backdrop blur.

use windows::core::BOOL;
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Gdi::{GetSysColor, SYS_COLOR_INDEX, COLOR_WINDOW, COLOR_WINDOWTEXT, COLOR_HIGHLIGHT, COLOR_HIGHLIGHTTEXT};
use windows::Win32::System::Registry::*;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::util::{pcw, wide};

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Rgba(pub f32, pub f32, pub f32, pub f32);

impl Rgba {
    pub const fn hex(v: u32, a: f32) -> Rgba {
        Rgba(((v >> 16) & 255) as f32 / 255.0, ((v >> 8) & 255) as f32 / 255.0, (v & 255) as f32 / 255.0, a)
    }
    pub fn alpha(self, a: f32) -> Rgba {
        Rgba(self.0, self.1, self.2, self.3 * a)
    }
    pub fn mix(self, o: Rgba, t: f32) -> Rgba {
        Rgba(self.0 + (o.0 - self.0) * t, self.1 + (o.1 - self.1) * t, self.2 + (o.2 - self.2) * t, self.3 + (o.3 - self.3) * t)
    }
}

#[derive(Clone, Copy, Debug)]
pub struct Theme {
    pub dark: bool,
    pub reduced_motion: bool,
    /// Transparency effects off, or high contrast: draw solid surfaces.
    pub solid: bool,
    pub high_contrast: bool,
    pub accent: Rgba,
    /// The accent as text or fill on the glass, light or dark as the theme needs.
    pub signal: Rgba,
    pub on_accent: Rgba,
    /// The Mac's `.blue` capsule on the pill ("Always allow"), as it renders on the glass.
    pub blue: Rgba,
    pub text: Rgba,
    pub secondary: Rgba,
    pub tint: Rgba,
    pub solid_fill: Rgba,
    pub stroke: Rgba,
    pub hover: Rgba,
    pub field: Rgba,
    pub warning: Rgba,
    pub danger: Rgba,
    pub on_danger: Rgba,
}

fn dword(key: &str, value: &str) -> Option<u32> {
    let k = wide(key);
    let v = wide(value);
    let mut data = 0u32;
    let mut size = 4u32;
    let r = unsafe { RegGetValueW(HKEY_CURRENT_USER, pcw(&k), pcw(&v), RRF_RT_REG_DWORD, None, Some(&mut data as *mut u32 as _), Some(&mut size)) };
    (r == ERROR_SUCCESS).then_some(data)
}

pub fn reduced_motion() -> bool {
    let forced = std::env::var("FLICK_REDUCED_MOTION").ok().is_some_and(|v| {
        v.is_empty() || matches!(v.to_ascii_lowercase().as_str(), "1" | "true" | "yes" | "on")
    });
    // Exercise both paths even on a runner configured for best performance.
    if std::env::var_os("FLICK_FAKE_AGENT").is_some() && std::env::var_os("FLICK_TEST_HITS").is_some() {
        return forced;
    }
    let mut on = BOOL(1);
    unsafe {
        let _ = SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, Some(&mut on as *mut BOOL as _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
    }
    forced || !on.as_bool()
}

/// Whether Windows will actually blur behind the glass. Like WinUI's Acrylic, Flick uses a
/// solid surface instead when it won't: in a remote session, with energy saver on, and on
/// Windows Server, where the host backdrop draws black. `FLICK_GLASS=1` forces the glass.
fn blur_available() -> bool {
    if std::env::var("FLICK_GLASS").as_deref() == Ok("1") {
        return true;
    }
    unsafe {
        if GetSystemMetrics(SM_REMOTESESSION) != 0 {
            return false;
        }
        let mut power = windows::Win32::System::Power::SYSTEM_POWER_STATUS::default();
        if windows::Win32::System::Power::GetSystemPowerStatus(&mut power).is_ok() && power.SystemStatusFlag == 1 {
            return false;
        }
    }
    // Windows 10 has no backdrop for an ordinary app's window, and draws black.
    if build() < 22000 {
        return false;
    }
    let (k, v) = (wide("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"), wide("InstallationType"));
    let mut buf = [0u16; 32];
    let mut size = (buf.len() * 2) as u32;
    let r = unsafe { RegGetValueW(HKEY_LOCAL_MACHINE, pcw(&k), pcw(&v), RRF_RT_REG_SZ, None, Some(buf.as_mut_ptr() as _), Some(&mut size)) };
    !(r == ERROR_SUCCESS && String::from_utf16_lossy(&buf).trim_end_matches('\0').starts_with("Server"))
}

/// Remote desktops and cloud runners can expose only Microsoft's software adapter.
/// Acrylic over that adapter is an opaque black rectangle, so use the solid surface
/// before the first frame instead of waiting for the compositor to fail visibly.
fn no_graphics_card() -> bool {
    use windows::Win32::Graphics::Dxgi::*;
    static SOFTWARE: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    *SOFTWARE.get_or_init(|| unsafe {
        CreateDXGIFactory1::<IDXGIFactory1>()
            .and_then(|factory| factory.EnumAdapters1(0))
            .and_then(|adapter| adapter.GetDesc1())
            .map(|desc| desc.Flags & DXGI_ADAPTER_FLAG_SOFTWARE.0 as u32 != 0 || (desc.VendorId, desc.DeviceId) == (0x1414, 0x8c))
            .unwrap_or(true)
    })
}

pub fn build() -> u32 {
    let (k, v) = (wide("SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion"), wide("CurrentBuildNumber"));
    let mut buf = [0u16; 16];
    let mut size = (buf.len() * 2) as u32;
    let r = unsafe { RegGetValueW(HKEY_LOCAL_MACHINE, pcw(&k), pcw(&v), RRF_RT_REG_SZ, None, Some(buf.as_mut_ptr() as _), Some(&mut size)) };
    if r == ERROR_SUCCESS { String::from_utf16_lossy(&buf).trim_end_matches('\0').parse().unwrap_or(22000) } else { 22000 }
}

fn high_contrast() -> bool {
    let mut hc = HIGHCONTRASTW { cbSize: std::mem::size_of::<HIGHCONTRASTW>() as u32, ..Default::default() };
    unsafe {
        let _ = SystemParametersInfoW(SPI_GETHIGHCONTRAST, hc.cbSize, Some(&mut hc as *mut _ as _), SYSTEM_PARAMETERS_INFO_UPDATE_FLAGS(0));
    }
    hc.dwFlags.contains(HCF_HIGHCONTRASTON)
}

impl Theme {
    pub fn current() -> Theme {
        const PERSONALIZE: &str = "Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
        let dark = match std::env::var("FLICK_THEME").as_deref() {
            Ok("dark") => true,
            Ok("light") => false,
            _ => dword(PERSONALIZE, "AppsUseLightTheme") == Some(0),
        };
        let transparency = dword(PERSONALIZE, "EnableTransparency").unwrap_or(1) != 0;
        let hc = high_contrast() || (std::env::var_os("FLICK_TEST_HITS").is_some()
            && std::env::var("FLICK_THEME").as_deref() == Ok("contrast"));
        let solid = hc || !transparency || !blur_available()
            || (std::env::var("FLICK_GLASS").as_deref() != Ok("1") && no_graphics_card());
        // The Mac's colours as they render on its glass, not Windows' accent: the user asked
        // for the same look. Mint is the signal, system blue sends, red ends a call, orange mutes.
        let accent = Rgba::hex(0x007AFF, 1.0);
        let signal = if dark { Rgba::hex(0x61FFFF, 1.0) } else { Rgba::hex(0x006B63, 1.0) };
        let mut t = if dark {
            Theme {
                dark, reduced_motion: reduced_motion(), solid, high_contrast: hc, accent, signal,
                on_accent: Rgba::hex(0xFFFFFF, 1.0), blue: Rgba::hex(0x29B8FF, 1.0), text: Rgba::hex(0xFFFFFF, 1.0), secondary: Rgba::hex(0xFFFFFF, 0.6),
                // The Mac's dark tint, rgb(0.18, 0.24, 0.29), over its glass. Windows' blur has no
                // frosting of its own, so this carries what Liquid Glass adds, measured from the Mac.
                tint: Rgba(0.13, 0.17, 0.21, 0.77), solid_fill: Rgba::hex(0x252A30, 1.0), stroke: Rgba::hex(0xFFFFFF, 0.14),
                hover: Rgba::hex(0xFFFFFF, 0.10), field: Rgba::hex(0xFFFFFF, 0.06), warning: Rgba::hex(0xFFCE60, 1.0),
                danger: Rgba::hex(0xFF7875, 1.0), on_danger: Rgba::hex(0xFFFFFF, 1.0),
            }
        } else {
            Theme {
                dark, reduced_motion: reduced_motion(), solid, high_contrast: hc, accent, signal,
                on_accent: Rgba::hex(0xFFFFFF, 1.0), blue: Rgba::hex(0x0072E8, 1.0), text: Rgba::hex(0x10151D, 1.0), secondary: Rgba::hex(0x434B56, 1.0),
                // The Mac's light tint, rgb(0.94, 0.98, 1), with Liquid Glass's frosting.
                tint: Rgba(0.97, 0.985, 1.0, 0.93), solid_fill: Rgba::hex(0xF5F9FC, 1.0), stroke: Rgba::hex(0x000000, 0.10),
                hover: Rgba::hex(0x000000, 0.07), field: Rgba::hex(0x000000, 0.045), warning: Rgba::hex(0xDE7212, 1.0),
                danger: Rgba::hex(0xE31F20, 1.0), on_danger: Rgba::hex(0xFFFFFF, 1.0),
            }
        };
        if hc {
            let sys = |i: SYS_COLOR_INDEX| {
                let c = unsafe { GetSysColor(i) };
                Rgba((c & 255) as f32 / 255.0, ((c >> 8) & 255) as f32 / 255.0, ((c >> 16) & 255) as f32 / 255.0, 1.0)
            };
            t.solid_fill = sys(COLOR_WINDOW);
            t.text = sys(COLOR_WINDOWTEXT);
            t.secondary = sys(COLOR_WINDOWTEXT);
            t.stroke = sys(COLOR_WINDOWTEXT);
            t.signal = sys(COLOR_HIGHLIGHT);
            t.accent = t.signal;
            t.blue = t.signal;
            t.on_accent = sys(COLOR_HIGHLIGHTTEXT);
            t.hover = sys(COLOR_HIGHLIGHT).alpha(0.35);
            t.field = sys(COLOR_WINDOW);
        }
        t
    }
}

pub fn font_exists(name: &str) -> bool {
    use windows::Win32::Graphics::Gdi::*;
    unsafe extern "system" fn found(_: *const LOGFONTW, _: *const TEXTMETRICW, _: u32, l: LPARAM) -> i32 {
        *(l.0 as *mut bool) = true;
        0
    }
    let mut lf = LOGFONTW::default();
    for (i, c) in name.encode_utf16().take(31).enumerate() {
        lf.lfFaceName[i] = c;
    }
    let mut hit = false;
    unsafe {
        let dc = GetDC(None);
        EnumFontFamiliesExW(dc, &lf, Some(found), LPARAM(&mut hit as *mut bool as isize), 0);
        ReleaseDC(None, dc);
    }
    hit
}

/// Segoe UI Variable on Windows 11, Segoe UI before it.
pub fn text_font() -> &'static str {
    static F: std::sync::OnceLock<&'static str> = std::sync::OnceLock::new();
    F.get_or_init(|| if font_exists("Segoe UI Variable Text") { "Segoe UI Variable Text" } else { "Segoe UI" })
}
pub fn display_font() -> &'static str {
    static F: std::sync::OnceLock<&'static str> = std::sync::OnceLock::new();
    F.get_or_init(|| if font_exists("Segoe UI Variable Display") { "Segoe UI Variable Display" } else { "Segoe UI" })
}
/// Segoe Fluent Icons on Windows 11, Segoe MDL2 Assets on Windows 10.
pub fn icon_font() -> &'static str {
    static F: std::sync::OnceLock<&'static str> = std::sync::OnceLock::new();
    F.get_or_init(|| if font_exists("Segoe Fluent Icons") { "Segoe Fluent Icons" } else { "Segoe MDL2 Assets" })
}
