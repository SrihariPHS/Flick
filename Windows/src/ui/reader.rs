//! The same controls the mouse and keyboard use, for Windows UI Automation.
//! UIA calls can arrive on another thread. Read a snapshot and post actions back
//! to the window, where the control (including the approval key) must still exist.
#![allow(non_upper_case_globals)] // Windows UI Automation constants

use super::{Act, Win};
use std::sync::{Arc, RwLock};
use windows::core::{implement, Error, Result, IUnknown, BSTR, HRESULT};
use windows::Win32::{
    Foundation::*,
    System::{Com::SAFEARRAY, Ole::{SafeArrayCreateVector, SafeArrayDestroy, SafeArrayPutElement}, Variant::{VARIANT, VT_I4}},
    UI::{Accessibility::*, WindowsAndMessaging::{GetForegroundWindow, PostMessageW, WM_APP}},
};

pub const REQUEST: u32 = WM_APP + 9;

struct Control {
    id: i32,
    act: Act,
    name: String,
    rect: UiaRect,
    enabled: bool,
}

#[derive(Default)]
pub struct View {
    controls: Vec<Control>,
    last_id: i32,
    focus: Option<i32>,
    question: Option<String>,
}

type Tree = Arc<RwLock<View>>;

impl Win {
    pub fn read(&self, wp: WPARAM, lp: LPARAM) -> Option<LRESULT> {
        if lp.0 as i32 != UiaRootObjectId { return None; }
        self.describe(true);
        let root: IRawElementProviderSimple = self.element(None).into();
        Some(unsafe { UiaReturnRawElementProvider(self.hwnd, wp, lp, &root) })
    }

    fn element(&self, id: Option<i32>) -> Element {
        Element { tree: self.reader.clone(), hwnd: self.hwnd.0 as isize, id }
    }

    pub fn requested(&self, id: i32) -> Option<Act> {
        let view = self.reader.read().ok()?;
        if self.question != view.question { return None; }
        let c = view.controls.iter().find(|c| c.id == id && c.enabled)?;
        self.hits.iter().find(|h| h.enabled && h.act == c.act && h.tip == c.name).map(|h| h.act)
    }

    pub fn describe(&self, asked: bool) {
        let listening = unsafe { UiaClientsAreListening().as_bool() };
        if !asked && !listening && Arc::strong_count(&self.reader) == 1 { return; }
        let r = self.rect();
        let field = self.hits.iter().any(|h| h.act == Act::Field);
        let focused = (unsafe { GetForegroundWindow() } == self.hwnd)
            .then(|| self.focused().or(field.then_some(Act::Field))).flatten();
        let Ok(mut view) = self.reader.write() else { return };
        let changed = self.question != view.question;
        let mut controls = vec![];
        for h in &self.hits {
            if h.act == Act::Grip || (h.act == Act::Composer && field) || h.tip.is_empty() { continue; }
            let id = match view.controls.iter().find(|c| !changed && c.act == h.act && c.name == h.tip) {
                Some(c) => c.id,
                None => { view.last_id += 1; view.last_id }
            };
            let rect = UiaRect { left: (r.left as f32 + h.r.left) as _, top: (r.top as f32 + h.r.top) as _,
                width: (h.r.right - h.r.left) as _, height: (h.r.bottom - h.r.top) as _ };
            controls.push(Control { id, act: h.act, name: h.tip.clone(), rect, enabled: h.enabled });
        }
        let focus = controls.iter().find(|c| Some(c.act) == focused).map(|c| c.id);
        let notify_focus = focus != view.focus && focus.is_some();
        let structure = !view.controls.iter().map(|c| c.id).eq(controls.iter().map(|c| c.id));
        view.focus = focus;
        view.controls = controls;
        view.question.clone_from(&self.question);
        drop(view);
        if !listening || asked { return; }
        unsafe {
            if structure {
                let root: IRawElementProviderSimple = self.element(None).into();
                let _ = UiaRaiseStructureChangedEvent(&root, StructureChangeType_ChildrenInvalidated, std::ptr::null_mut(), 0);
                if changed && self.question.is_some() {
                    if let Some(h) = self.hits.iter().find(|h| h.act == Act::Body) {
                        let _ = UiaRaiseNotificationEvent(&root, NotificationKind_Other, NotificationProcessing_ImportantMostRecent, &BSTR::from(h.tip.as_str()), &BSTR::from("Flick approval"));
                    }
                }
            }
            if notify_focus {
                let child: IRawElementProviderSimple = self.element(focus).into();
                let _ = UiaRaiseAutomationEvent(&child, UIA_AutomationFocusChangedEventId);
            }
        }
    }
}

#[implement(IRawElementProviderSimple, IRawElementProviderFragment, IRawElementProviderFragmentRoot, IInvokeProvider)]
struct Element {
    tree: Tree,
    hwnd: isize,
    id: Option<i32>,
}

// A missing relative or pattern is a successful COM query with a null result.
// The generated trait requires a non-null Rust interface for Ok.
fn absent() -> Error { Error::from_hresult(S_OK) }
fn gone() -> Error { Error::from_hresult(HRESULT(UIA_E_ELEMENTNOTAVAILABLE as i32)) }

impl Element_Impl {
    fn at(&self, id: Option<i32>) -> Element { Element { tree: self.tree.clone(), hwnd: self.hwnd, id } }
    fn control<T>(&self, f: impl FnOnce(&Control, bool) -> T) -> Result<T> {
        let v = self.tree.read().map_err(|_| gone())?;
        let c = v.controls.iter().find(|c| Some(c.id) == self.id).ok_or_else(gone)?;
        Ok(f(c, v.focus == self.id))
    }
    fn request(&self, invoke: bool) -> Result<()> {
        let id = self.control(|c, _| c.enabled.then_some(c.id))?.ok_or_else(gone)?;
        unsafe { PostMessageW(Some(HWND(self.hwnd as _)), REQUEST, WPARAM(id as usize), LPARAM(invoke as isize)) }
    }
}

impl IRawElementProviderSimple_Impl for Element_Impl {
    fn ProviderOptions(&self) -> Result<ProviderOptions> { Ok(ProviderOptions_ServerSideProvider) }
    fn HostRawElementProvider(&self) -> Result<IRawElementProviderSimple> {
        if self.id.is_some() { return Err(absent()); }
        unsafe { UiaHostProviderFromHwnd(HWND(self.hwnd as _)) }
    }
    fn GetPatternProvider(&self, pattern: UIA_PATTERN_ID) -> Result<IUnknown> {
        if pattern == UIA_InvokePatternId && self.id.is_some() && self.control(|c, _| c.act != Act::Body)? {
            let invoke: IInvokeProvider = self.at(self.id).into();
            Ok(invoke.into())
        } else { Err(absent()) }
    }
    fn GetPropertyValue(&self, property: UIA_PROPERTY_ID) -> Result<VARIANT> {
        if self.id.is_none() { return Ok(VARIANT::default()); }
        self.control(|c, focused| match property {
            UIA_NamePropertyId => c.name.as_str().into(),
            UIA_ControlTypePropertyId => match c.act {
                Act::Body => UIA_TextControlTypeId, Act::Field => UIA_EditControlTypeId, _ => UIA_ButtonControlTypeId
            }.0.into(),
            UIA_IsEnabledPropertyId => c.enabled.into(),
            UIA_IsKeyboardFocusablePropertyId => (c.enabled && c.act != Act::Body).into(),
            UIA_HasKeyboardFocusPropertyId => focused.into(),
            UIA_IsControlElementPropertyId | UIA_IsContentElementPropertyId => true.into(),
            _ => VARIANT::default(),
        })
    }
}

impl IRawElementProviderFragment_Impl for Element_Impl {
    fn Navigate(&self, direction: NavigateDirection) -> Result<IRawElementProviderFragment> {
        let view = self.tree.read().map_err(|_| gone())?;
        let controls = &view.controls;
        let relative = if let Some(id) = self.id {
            let i = controls.iter().position(|c| c.id == id).ok_or_else(gone)?;
            match direction {
                NavigateDirection_Parent => return Ok(self.at(None).into()),
                NavigateDirection_PreviousSibling => i.checked_sub(1).and_then(|j| controls.get(j)),
                NavigateDirection_NextSibling => controls.get(i + 1),
                _ => None,
            }
        } else {
            match direction {
                NavigateDirection_FirstChild => controls.first(),
                NavigateDirection_LastChild => controls.last(),
                _ => None,
            }
        };
        Ok(self.at(Some(relative.ok_or_else(absent)?.id)).into())
    }
    fn GetRuntimeId(&self) -> Result<*mut SAFEARRAY> {
        let Some(id) = self.id else { return Ok(std::ptr::null_mut()) };
        unsafe {
            let a = SafeArrayCreateVector(VT_I4, 0, 2);
            if a.is_null() { return Err(Error::from_hresult(E_OUTOFMEMORY)); }
            for (i, n) in [UiaAppendRuntimeId as i32, id].iter().enumerate() {
                if let Err(e) = SafeArrayPutElement(a, &(i as i32), n as *const _ as _) {
                    let _ = SafeArrayDestroy(a);
                    return Err(e);
                }
            }
            Ok(a)
        }
    }
    fn BoundingRectangle(&self) -> Result<UiaRect> {
        if self.id.is_none() { return Ok(UiaRect::default()); }
        self.control(|c,_| c.rect)
    }
    fn GetEmbeddedFragmentRoots(&self) -> Result<*mut SAFEARRAY> { Ok(std::ptr::null_mut()) }
    fn SetFocus(&self) -> Result<()> { if self.id.is_none() { Ok(()) } else { self.request(false) } }
    fn FragmentRoot(&self) -> Result<IRawElementProviderFragmentRoot> { Ok(self.at(None).into()) }
}

impl IRawElementProviderFragmentRoot_Impl for Element_Impl {
    fn ElementProviderFromPoint(&self, x: f64, y: f64) -> Result<IRawElementProviderFragment> {
        let view = self.tree.read().map_err(|_| gone())?;
        let hit = view.controls.iter().rev().find(|c| {
            let r = c.rect;
            x >= r.left && x < r.left + r.width && y >= r.top && y < r.top + r.height
        });
        Ok(self.at(hit.map(|c| c.id)).into())
    }
    fn GetFocus(&self) -> Result<IRawElementProviderFragment> {
        let focus = self.tree.read().map_err(|_| gone())?.focus;
        Ok(self.at(Some(focus.ok_or_else(absent)?)).into())
    }
}

impl IInvokeProvider_Impl for Element_Impl {
    fn Invoke(&self) -> Result<()> { self.request(true) }
}
