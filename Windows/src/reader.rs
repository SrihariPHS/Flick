//! What Narrator and other screen readers get from Settings and setup. Both are drawn by hand, so without this there
//! would be nothing to read: the step on screen is a line of text, each control is a button that can be pressed, and a
//! new step is read out as it comes.

use std::sync::{Mutex, MutexGuard};

use windows::core::{implement, Interface, Result, BSTR, IUnknown, IUnknownImpl};
use windows::Win32::Foundation::*;
use windows::Win32::System::Com::SAFEARRAY;
use windows::Win32::System::Ole::{SafeArrayCreateVector, SafeArrayPutElement};
use windows::Win32::System::Variant::*;
use windows::Win32::UI::Accessibility::*;
use windows::Win32::UI::WindowsAndMessaging::*;

use crate::app::{post, AppEvent};
use crate::ui::{Act, Hit};

struct Page {
    /// The window it is in, as a number so any thread can ask.
    hwnd: isize,
    title: String,
    more: String,
    buttons: Vec<Hit>,
    focus: Option<Act>,
}
static PAGE: Mutex<Page> = Mutex::new(Page { hwnd: 0, title: String::new(), more: String::new(), buttons: vec![], focus: None });
fn page() -> MutexGuard<'static, Page> {
    PAGE.lock().unwrap_or_else(|e| e.into_inner())
}

/// Keeps what is on screen for whoever asks, and says so when it is a new step.
pub fn show(hwnd: HWND, (title, more): (String, String), hits: &[Hit], focus: Option<Act>) {
    let (new, moved) = {
        let mut p = page();
        let new = p.title != title;
        let moved = p.focus != focus && focus.is_some();
        if new || p.more != more || p.focus != focus || p.buttons.len() != hits.len() || p.buttons.iter().zip(hits).any(|(a, b)| a.act != b.act || a.r != b.r || a.name != b.name) {
            *p = Page { hwnd: hwnd.0 as isize, title: title.clone(), more, buttons: hits.to_vec(), focus };
        }
        (new, moved)
    };
    if !(new || moved) || !unsafe { UiaClientsAreListening() }.as_bool() {
        return;
    }
    let root: IRawElementProviderSimple = Root { hwnd }.into();
    unsafe {
        if new {
            let _ = UiaRaiseNotificationEvent(&root, NotificationKind_ActionCompleted, NotificationProcessing_ImportantMostRecent, &BSTR::from(title), &BSTR::from("Flick"));
            let _ = UiaRaiseStructureChangedEvent(&root, StructureChangeType_ChildrenInvalidated, std::ptr::null_mut(), 0);
        }
        if let Some(act) = focus.filter(|_| moved) {
            let b: IRawElementProviderSimple = Part { hwnd, act: Some(act) }.into();
            let _ = UiaRaiseAutomationEvent(&b, UIA_AutomationFocusChangedEventId);
        }
    }
}

pub fn answer(hwnd: HWND, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
    if lp.0 as i32 != UiaRootObjectId || page().hwnd != hwnd.0 as isize {
        return None;
    }
    let root: IRawElementProviderSimple = Root { hwnd }.into();
    Some(unsafe { UiaReturnRawElementProvider(hwnd, wp, lp, &root) })
}

fn none<T>() -> Result<T> {
    // A null answer, which is not a failure.
    Err(windows::core::Error::empty())
}

#[implement(IRawElementProviderSimple, IRawElementProviderFragment, IRawElementProviderFragmentRoot)]
struct Root {
    hwnd: HWND,
}
/// The line of text, or one button.
#[implement(IRawElementProviderSimple, IRawElementProviderFragment, IInvokeProvider)]
struct Part {
    hwnd: HWND,
    act: Option<Act>,
}

/// The line of text comes first, then the buttons as they are drawn.
fn parts() -> Vec<Option<Act>> {
    std::iter::once(None).chain(page().buttons.iter().filter(|h| !h.name.is_empty()).map(|h| Some(h.act))).collect()
}
fn part(hwnd: HWND, act: Option<Option<Act>>) -> Result<IRawElementProviderFragment> {
    match act {
        Some(act) => Ok(Part { hwnd, act }.into()),
        None => none(),
    }
}

impl IRawElementProviderSimple_Impl for Root_Impl {
    fn ProviderOptions(&self) -> Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider)
    }
    fn GetPatternProvider(&self, _: UIA_PATTERN_ID) -> Result<IUnknown> {
        none()
    }
    fn GetPropertyValue(&self, id: UIA_PROPERTY_ID) -> Result<VARIANT> {
        Ok(match id {
            UIA_NamePropertyId => VARIANT::from("Flick"),
            UIA_ControlTypePropertyId => VARIANT::from(UIA_PaneControlTypeId.0),
            _ => VARIANT::default(),
        })
    }
    fn HostRawElementProvider(&self) -> Result<IRawElementProviderSimple> {
        unsafe { UiaHostProviderFromHwnd(self.hwnd) }
    }
}
impl IRawElementProviderFragment_Impl for Root_Impl {
    fn Navigate(&self, to: NavigateDirection) -> Result<IRawElementProviderFragment> {
        let all = parts();
        part(self.hwnd, match to {
            NavigateDirection_FirstChild => all.first().copied(),
            NavigateDirection_LastChild => all.last().copied(),
            _ => None,
        })
    }
    fn GetRuntimeId(&self) -> Result<*mut SAFEARRAY> {
        Ok(std::ptr::null_mut())
    }
    fn BoundingRectangle(&self) -> Result<UiaRect> {
        // Windows knows where the window is.
        Ok(UiaRect::default())
    }
    fn GetEmbeddedFragmentRoots(&self) -> Result<*mut SAFEARRAY> {
        Ok(std::ptr::null_mut())
    }
    fn SetFocus(&self) -> Result<()> {
        Ok(())
    }
    fn FragmentRoot(&self) -> Result<IRawElementProviderFragmentRoot> {
        Ok(self.to_interface())
    }
}
impl IRawElementProviderFragmentRoot_Impl for Root_Impl {
    fn ElementProviderFromPoint(&self, x: f64, y: f64) -> Result<IRawElementProviderFragment> {
        let inside = |r: &UiaRect| x >= r.left && x < r.left + r.width && y >= r.top && y < r.top + r.height;
        part(self.hwnd, parts().into_iter().rev().find(|a| inside(&place(self.hwnd, *a))))
    }
    fn GetFocus(&self) -> Result<IRawElementProviderFragment> {
        let focus = page().focus;
        part(self.hwnd, focus.map(Some))
    }
}

fn place(hwnd: HWND, act: Option<Act>) -> UiaRect {
    let mut w = RECT::default();
    unsafe {
        let _ = GetWindowRect(hwnd, &mut w);
    }
    let p = page();
    match act {
        Some(a) => p.buttons.iter().find(|h| h.act == a).map_or(UiaRect::default(), |h| UiaRect {
            left: w.left as f64 + h.r.left as f64,
            top: w.top as f64 + h.r.top as f64,
            width: (h.r.right - h.r.left) as f64,
            height: (h.r.bottom - h.r.top) as f64,
        }),
        None => UiaRect { left: w.left as f64, top: w.top as f64, width: (w.right - w.left) as f64, height: (w.bottom - w.top) as f64 },
    }
}

impl IRawElementProviderSimple_Impl for Part_Impl {
    fn ProviderOptions(&self) -> Result<ProviderOptions> {
        Ok(ProviderOptions_ServerSideProvider)
    }
    fn GetPatternProvider(&self, id: UIA_PATTERN_ID) -> Result<IUnknown> {
        if id == UIA_InvokePatternId && self.act.is_some() {
            let me: IInvokeProvider = self.to_interface();
            return me.cast();
        }
        none()
    }
    fn GetPropertyValue(&self, id: UIA_PROPERTY_ID) -> Result<VARIANT> {
        let p = page();
        let hit = self.act.and_then(|a| p.buttons.iter().find(|h| h.act == a));
        Ok(match id {
            UIA_NamePropertyId => match hit {
                Some(h) => VARIANT::from(h.name.as_str()),
                None if p.more.is_empty() => VARIANT::from(p.title.as_str()),
                None => VARIANT::from(format!("{}. {}", p.title, p.more).as_str()),
            },
            UIA_ControlTypePropertyId => VARIANT::from(if self.act.is_some() { UIA_ButtonControlTypeId.0 } else { UIA_TextControlTypeId.0 }),
            UIA_IsEnabledPropertyId => VARIANT::from(hit.is_none_or(|h| h.enabled)),
            UIA_IsKeyboardFocusablePropertyId => VARIANT::from(self.act.is_some()),
            UIA_HasKeyboardFocusPropertyId => VARIANT::from(self.act.is_some() && p.focus == self.act),
            UIA_IsContentElementPropertyId | UIA_IsControlElementPropertyId => VARIANT::from(true),
            _ => VARIANT::default(),
        })
    }
    fn HostRawElementProvider(&self) -> Result<IRawElementProviderSimple> {
        none()
    }
}
impl IRawElementProviderFragment_Impl for Part_Impl {
    fn Navigate(&self, to: NavigateDirection) -> Result<IRawElementProviderFragment> {
        if to == NavigateDirection_Parent {
            return Ok(Root { hwnd: self.hwnd }.into());
        }
        let all = parts();
        let Some(i) = all.iter().position(|a| *a == self.act) else { return none() };
        part(self.hwnd, match to {
            NavigateDirection_NextSibling => all.get(i + 1).copied(),
            NavigateDirection_PreviousSibling => i.checked_sub(1).and_then(|i| all.get(i).copied()),
            _ => None,
        })
    }
    fn GetRuntimeId(&self) -> Result<*mut SAFEARRAY> {
        use std::hash::{Hash, Hasher};
        let mut h = std::hash::DefaultHasher::new();
        self.act.hash(&mut h);
        let id = [UiaAppendRuntimeId as i32, h.finish() as i32 & 0x7FFF_FFFF];
        unsafe {
            let a = SafeArrayCreateVector(VT_I4, 0, id.len() as u32);
            if a.is_null() {
                return Err(E_OUTOFMEMORY.into());
            }
            for (i, v) in id.iter().enumerate() {
                SafeArrayPutElement(a, &(i as i32), v as *const i32 as _)?;
            }
            Ok(a)
        }
    }
    fn BoundingRectangle(&self) -> Result<UiaRect> {
        Ok(place(self.hwnd, self.act))
    }
    fn GetEmbeddedFragmentRoots(&self) -> Result<*mut SAFEARRAY> {
        Ok(std::ptr::null_mut())
    }
    fn SetFocus(&self) -> Result<()> {
        Ok(())
    }
    fn FragmentRoot(&self) -> Result<IRawElementProviderFragmentRoot> {
        Ok(Root { hwnd: self.hwnd }.into())
    }
}
impl IInvokeProvider_Impl for Part_Impl {
    fn Invoke(&self) -> Result<()> {
        // Answered at once, and pressed by the window's own thread.
        if let Some(a) = self.act {
            post(AppEvent::Press(a));
        }
        Ok(())
    }
}
