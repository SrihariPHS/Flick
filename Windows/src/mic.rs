//! Whether Windows lets Flick use the microphone, which of its three switches is in the way, and where its Settings
//! window is. Reading the switches needs no permission and doesn't open the microphone.

use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};

use windows::core::{w, Interface, BOOL, BSTR};
use windows::Devices::Enumeration::{DeviceAccessInformation, DeviceAccessStatus, DeviceClass};
use windows::Win32::Foundation::*;
use windows::Win32::Graphics::Dwm::*;
use windows::Win32::System::Com::*;
use windows::Win32::System::Registry::*;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::util::{pcw, pid_image, wide};

pub const PAGE: &str = "ms-settings:privacy-microphone";

/// The first switch that is off, in the order Windows lists them. Each one needs the one before it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Off {
    Device,
    Apps,
    Desktop,
}
pub const ALL: [Off; 3] = [Off::Device, Off::Apps, Off::Desktop];

impl Off {
    /// What Windows calls it.
    pub fn name(self) -> &'static str {
        match (self, crate::theme::build() >= 22000) {
            (Off::Device, true) => "Microphone access",
            (Off::Device, false) => "Microphone access for this device",
            (Off::Apps, true) => "Let apps access your microphone",
            (Off::Apps, false) => "Allow apps to access your microphone",
            (Off::Desktop, true) => "Let desktop apps access your microphone",
            (Off::Desktop, false) => "Allow desktop apps to access your microphone",
        }
    }
}

fn denied(root: HKEY, more: &str) -> bool {
    let k = wide(&format!("Software\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\microphone{more}"));
    let mut buf = [0u16; 16];
    let mut size = (buf.len() * 2) as u32;
    let r = unsafe { RegGetValueW(root, pcw(&k), w!("Value"), RRF_RT_REG_SZ, None, Some(buf.as_mut_ptr() as _), Some(&mut size)) };
    // A switch that was never touched has no value.
    r == ERROR_SUCCESS && String::from_utf16_lossy(&buf).trim_end_matches('\0') == "Deny"
}

/// Windows' own answer for apps like Flick. The switches themselves are only a guess at it: newer Windows 11 keeps them
/// somewhere else than the registry, and on some PCs a switch nobody ever touched is off.
fn allowed() -> Option<bool> {
    match DeviceAccessInformation::CreateFromDeviceClass(DeviceClass::AudioCapture).and_then(|d| d.CurrentStatus()).ok()? {
        DeviceAccessStatus::Allowed => Some(true),
        DeviceAccessStatus::DeniedByUser | DeviceAccessStatus::DeniedBySystem => Some(false),
        _ => None,
    }
}

/// The switch to turn on, or nothing when the microphone can be used.
pub fn off() -> Option<Off> {
    // Checks set the registry, which not every Windows they run on listens to.
    if std::env::var_os("FLICK_TEST_MICROPHONE").is_some() {
        return saved();
    }
    match allowed() {
        Some(true) => None,
        Some(false) => shown().or_else(saved).or(Some(Off::Apps)),
        None => saved(),
    }
}

/// Which switch is off on the Settings page, when it is open. Asking another program takes a moment, so it is asked on
/// the side and this is what it last said.
fn shown() -> Option<Off> {
    static LAST: AtomicU8 = AtomicU8::new(0);
    static ASKING: AtomicBool = AtomicBool::new(false);
    if !ASKING.swap(true, Ordering::AcqRel) {
        std::thread::spawn(|| {
            let found = settings().and_then(|h| unsafe {
                let _ = CoInitializeEx(None, COINIT_MULTITHREADED);
                let said = first_off(h).ok().flatten();
                CoUninitialize();
                said
            });
            LAST.store(found.map_or(0, |o| o as u8 + 1), Ordering::Release);
            ASKING.store(false, Ordering::Release);
        });
    }
    ALL.into_iter().find(|o| *o as u8 + 1 == LAST.load(Ordering::Acquire))
}

unsafe fn first_off(h: HWND) -> windows::core::Result<Option<Off>> {
    let a: IUIAutomation = CoCreateInstance(&CUIAutomation8, None, CLSCTX_INPROC_SERVER)?;
    let page = a.ElementFromHandle(h)?;
    for (one, name) in ALL.into_iter().zip(["SystemGlobal", "UserGlobal", "ClassicGlobal"]) {
        let id = BSTR::from(format!("SystemSettings_CapabilityAccess_Microphone_{name}_ToggleSwitch"));
        let is = a.CreatePropertyCondition(UIA_AutomationIdPropertyId, &id.into())?;
        // Not every Windows has all three, and the page fills in from the top.
        let Ok(e) = page.FindFirst(TreeScope_Descendants, &is) else { continue };
        let Ok(p) = e.GetCurrentPattern(UIA_TogglePatternId).and_then(|p| p.cast::<IUIAutomationTogglePattern>()) else { continue };
        if p.CurrentToggleState()? == ToggleState_Off {
            return Ok(Some(one));
        }
    }
    Ok(None)
}

/// The switches as the registry has them.
fn saved() -> Option<Off> {
    if denied(HKEY_LOCAL_MACHINE, "") {
        Some(Off::Device)
    } else if denied(HKEY_CURRENT_USER, "") {
        Some(Off::Apps)
    } else if denied(HKEY_CURRENT_USER, "\\NonPackaged") {
        Some(Off::Desktop)
    } else {
        None
    }
}

/// The Settings window, found by its program because its title is in the person's language.
pub fn settings() -> Option<HWND> {
    unsafe extern "system" fn look(h: HWND, found: LPARAM) -> BOOL {
        let mut class = [0u16; 32];
        let n = GetClassNameW(h, &mut class) as usize;
        if !IsWindowVisible(h).as_bool() || IsIconic(h).as_bool() || String::from_utf16_lossy(&class[..n]) != "ApplicationFrameWindow" {
            return true.into();
        }
        let mut hidden = 0u32;
        let _ = DwmGetWindowAttribute(h, DWMWA_CLOAKED, &mut hidden as *mut u32 as _, 4);
        if hidden != 0 {
            return true.into();
        }
        let Ok(inside) = FindWindowExW(Some(h), None, w!("Windows.UI.Core.CoreWindow"), None) else { return true.into() };
        let mut pid = 0;
        GetWindowThreadProcessId(inside, Some(&mut pid));
        if pid_image(pid).is_some_and(|p| p.to_lowercase().ends_with("\\systemsettings.exe")) {
            *(found.0 as *mut HWND) = h;
            return false.into();
        }
        true.into()
    }
    let mut found = HWND::default();
    unsafe {
        let _ = EnumWindows(Some(look), LPARAM(&mut found as *mut HWND as isize));
    }
    (!found.is_invalid()).then_some(found)
}

/// Whether `h` is in front of `other`. Windows keeps an app it is just opening in front of everything for a moment.
pub fn in_front(h: HWND, other: HWND) -> bool {
    let mut next = unsafe { GetTopWindow(None) }.ok();
    while let Some(w) = next {
        if w == h || w == other {
            return w == h;
        }
        next = unsafe { GetWindow(w, GW_HWNDNEXT) }.ok();
    }
    false
}

/// What can be seen of a window. Its own rectangle includes an invisible border.
pub fn seen(h: HWND) -> Option<RECT> {
    let mut r = RECT::default();
    unsafe { DwmGetWindowAttribute(h, DWMWA_EXTENDED_FRAME_BOUNDS, &mut r as *mut RECT as _, std::mem::size_of::<RECT>() as u32) }.ok().map(|_| r)
}

/// Where a bar of this size goes: under Settings, else beside it, else over the corner that only lists other pages.
pub fn beside(pane: RECT, area: RECT, w: i32, h: i32, gap: i32) -> (i32, i32) {
    let x = pane.left.clamp(area.left, (area.right - w).max(area.left));
    let middle = ((pane.top + pane.bottom - h) / 2).clamp(area.top, (area.bottom - h).max(area.top));
    if pane.bottom + gap + h <= area.bottom {
        (x, pane.bottom + gap)
    } else if pane.right + gap + w <= area.right {
        (pane.right + gap, middle)
    } else if pane.left - gap - w >= area.left {
        (pane.left - gap - w, middle)
    } else {
        (x + gap, pane.bottom.min(area.bottom) - h - gap)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    const fn r(left: i32, top: i32, right: i32, bottom: i32) -> RECT {
        RECT { left, top, right, bottom }
    }

    #[test]
    fn the_bar_never_covers_the_switches() {
        let area = r(0, 0, 1920, 1040);
        assert_eq!(beside(r(300, 100, 1500, 800), area, 452, 96, 12), (300, 812));
        assert_eq!(beside(r(0, 0, 1400, 1040), area, 452, 96, 12), (1412, 472));
        assert_eq!(beside(r(500, 0, 1920, 1040), area, 452, 96, 12), (36, 472));
        // Filling the screen: over the list on the left, with the switches on the right in view.
        let (x, y) = beside(area, area, 452, 96, 12);
        assert_eq!((x, y), (12, 932));
        // A small screen, and Settings partly off it.
        let small = r(0, 0, 1024, 720);
        for pane in [r(-200, 40, 900, 760), r(600, 300, 1700, 1000), r(0, 0, 1024, 720)] {
            let (x, y) = beside(pane, small, 452, 96, 12);
            assert!(x >= 0 && x + 452 <= 1024 && y >= 0 && y + 96 <= 720, "{x} {y}");
        }
    }
}
