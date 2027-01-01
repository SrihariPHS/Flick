//! Clear glass. Windows blurs what is behind Flick; this lets its colours through at nearly full strength while it keeps
//! the brightness where words stay easy to read, whatever is behind. One colour matrix, run by the compositor.
#![cfg_attr(not(windows), allow(dead_code))]

/// Red, green, blue and how opaque, 0 to 1.
pub type Ink = [f32; 4];

/// What black behind the glass becomes, how much brighter white is than that, and how much of the colour comes through.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Tone {
    pub floor: (f32, f32, f32),
    pub range: f32,
    pub colour: f32,
}

pub const DARK: Tone = Tone { floor: (0.10, 0.125, 0.16), range: 0.25, colour: 0.72 };
pub const LIGHT: Tone = Tone { floor: (0.70, 0.72, 0.75), range: 0.27, colour: 0.55 };

const WEIGHT: [f32; 3] = [0.2126, 0.7152, 0.0722];

impl Tone {
    /// Direct2D's 5 by 4 matrix: a row for each of red, green, blue, alpha and one, a column for each that comes out.
    pub fn matrix(self) -> [f32; 20] {
        let mut m = [0.0; 20];
        for from in 0..3 {
            for to in 0..3 {
                m[from * 4 + to] = WEIGHT[from] * (self.range - self.colour) + if from == to { self.colour } else { 0.0 };
            }
        }
        (m[16], m[17], m[18]) = self.floor;
        // Never see-through by accident: where Windows hands over nothing, the glass is its darkest (or palest) self.
        m[19] = 1.0;
        m
    }

    /// What a colour behind the glass looks like through it.
    #[cfg(test)]
    fn through(self, c: [f32; 3]) -> Ink {
        let m = self.matrix();
        let out = |to: usize| (0..3).map(|from| c[from] * m[from * 4 + to]).sum::<f32>() + m[16 + to];
        [out(0).clamp(0.0, 1.0), out(1).clamp(0.0, 1.0), out(2).clamp(0.0, 1.0), 1.0]
    }
}

/// Words on the glass, and quiet words.
pub fn words(dark: bool) -> (Ink, Ink) {
    if dark { ([1.0, 1.0, 1.0, 1.0], [1.0, 1.0, 1.0, 0.76]) } else { ([0.06, 0.08, 0.11, 1.0], [0.17, 0.20, 0.24, 1.0]) }
}

/// The light caught by the rim, from its top to its bottom.
pub fn rim(dark: bool) -> [(f32, Ink); 3] {
    let white = |a| [1.0, 1.0, 1.0, a];
    if dark { [(0.0, white(0.50)), (0.5, white(0.13)), (1.0, white(0.28))] }
    else { [(0.0, white(0.95)), (0.5, [0.0, 0.0, 0.0, 0.07]), (1.0, [0.0, 0.0, 0.0, 0.16])] }
}
/// The shine under the top edge. It is gone before the first line of words.
pub fn shine(dark: bool) -> Ink { [1.0, 1.0, 1.0, if dark { 0.13 } else { 0.45 }] }

#[cfg(windows)]
pub use effect::tinted;

#[cfg(windows)]
mod effect {
    use super::Tone;
    use windows::core::{implement, Interface, Result, GUID, HSTRING, PCWSTR};
    use windows::Foundation::{IPropertyValue, PropertyValue};
    use windows::Graphics::Effects::{IGraphicsEffect, IGraphicsEffectSource, IGraphicsEffectSource_Impl, IGraphicsEffect_Impl};
    use windows::Win32::Foundation::{E_BOUNDS, E_INVALIDARG};
    use windows::Win32::System::WinRT::Graphics::Direct2D::{IGraphicsEffectD2D1Interop, IGraphicsEffectD2D1Interop_Impl, GRAPHICS_EFFECT_PROPERTY_MAPPING};
    use windows::UI::Composition::{CompositionBrush, CompositionEffectSourceParameter, Compositor};

    /// Direct2D's colour matrix, described the way the compositor asks for it.
    #[implement(IGraphicsEffect, IGraphicsEffectSource, IGraphicsEffectD2D1Interop)]
    struct Matrix {
        behind: IGraphicsEffectSource,
        matrix: [f32; 20],
    }
    impl IGraphicsEffectSource_Impl for Matrix_Impl {}
    impl IGraphicsEffect_Impl for Matrix_Impl {
        fn Name(&self) -> Result<HSTRING> { Ok(HSTRING::from("Glass")) }
        fn SetName(&self, _: &HSTRING) -> Result<()> { Ok(()) }
    }
    impl IGraphicsEffectD2D1Interop_Impl for Matrix_Impl {
        fn GetEffectId(&self) -> Result<GUID> { Ok(GUID::from_u128(0x921f03d6_641c_47df_852d_b4bb6153ae11)) }
        fn GetNamedPropertyMapping(&self, _: &PCWSTR, _: *mut u32, _: *mut GRAPHICS_EFFECT_PROPERTY_MAPPING) -> Result<()> { Err(E_INVALIDARG.into()) }
        fn GetPropertyCount(&self) -> Result<u32> { Ok(3) }
        fn GetProperty(&self, index: u32) -> Result<IPropertyValue> {
            match index {
                0 => PropertyValue::CreateSingleArray(&self.matrix)?,
                // Premultiplied colour, and no value below black or above white.
                1 => PropertyValue::CreateUInt32(1)?,
                2 => PropertyValue::CreateBoolean(true)?,
                _ => return Err(E_BOUNDS.into()),
            }.cast()
        }
        fn GetSource(&self, index: u32) -> Result<IGraphicsEffectSource> {
            if index == 0 { Ok(self.behind.clone()) } else { Err(E_BOUNDS.into()) }
        }
        fn GetSourceCount(&self) -> Result<u32> { Ok(1) }
    }

    pub fn tinted(c: &Compositor, behind: &CompositionBrush, tone: Tone) -> Result<CompositionBrush> {
        let name = HSTRING::from("behind");
        let source: IGraphicsEffectSource = CompositionEffectSourceParameter::Create(&name)?.cast()?;
        let effect: IGraphicsEffect = Matrix { behind: source, matrix: tone.matrix() }.into();
        let brush = c.CreateEffectFactory(&effect)?.CreateBrush()?;
        brush.SetSourceParameter(&name, behind)?;
        brush.cast()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn light(c: Ink) -> f32 {
        let l = |v: f32| if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) };
        WEIGHT[0] * l(c[0]) + WEIGHT[1] * l(c[1]) + WEIGHT[2] * l(c[2])
    }
    fn contrast(ink: Ink, glass: Ink) -> f32 {
        let over = |i: usize| ink[i] * ink[3] + glass[i] * (1.0 - ink[3]);
        let (a, b) = (light([over(0), over(1), over(2), 1.0]), light(glass));
        (a.max(b) + 0.05) / (a.min(b) + 0.05)
    }
    #[test]
    fn words_can_be_read_through_the_glass_over_every_colour() {
        for (dark, tone) in [(true, DARK), (false, LIGHT)] {
            let (text, quiet) = words(dark);
            for i in 0..11 * 11 * 11 {
                let c = [(i % 11) as f32 / 10.0, (i / 11 % 11) as f32 / 10.0, (i / 121) as f32 / 10.0];
                let glass = tone.through(c);
                assert!(contrast(text, glass) >= 4.5, "text over {c:?}, dark {dark}: {}", contrast(text, glass));
                assert!(contrast(quiet, glass) >= 3.0, "quiet text over {c:?}, dark {dark}: {}", contrast(quiet, glass));
            }
        }
    }
    #[test]
    fn colour_comes_through_the_glass() {
        for tone in [DARK, LIGHT] {
            let (blue, grey) = (tone.through([0.1, 0.1, 0.9]), tone.through([0.2, 0.2, 0.2]));
            assert!(blue[2] - blue[0] > 0.2 && (grey[2] - grey[0]).abs() < 0.08, "{blue:?} {grey:?}");
        }
    }
}
