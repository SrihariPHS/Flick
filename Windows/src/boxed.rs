//! A vector handed to the compositor as an `IReference`, which its springs ask for. The `windows` crate at
//! this version boxes numbers and strings but not vectors, and has no public way to wrap one.

use windows::core::{implement, Array, Error, IInspectable, Result, RuntimeType, GUID, HSTRING};
use windows::Foundation::*;
use windows::Win32::Foundation::E_NOTIMPL;

#[implement(IReference<T>, IPropertyValue)]
struct Boxed<T>(T)
where
    T: RuntimeType + Copy + 'static;

pub fn boxed<T: RuntimeType + Copy + 'static>(v: T) -> IReference<T> {
    Boxed(v).into()
}

impl<T: RuntimeType + Copy + 'static> IReference_Impl<T> for Boxed_Impl<T> {
    fn Value(&self) -> Result<T> { Ok(self.0) }
}

/// Only `Value` is ever asked for; the rest say so.
fn no<R>() -> Result<R> { Err(Error::from_hresult(E_NOTIMPL)) }

impl<T: RuntimeType + Copy + 'static> IPropertyValue_Impl for Boxed_Impl<T> {
    fn Type(&self) -> Result<PropertyType> { Ok(PropertyType::OtherType) }
    fn IsNumericScalar(&self) -> Result<bool> { Ok(false) }
    fn GetUInt8(&self) -> Result<u8> { no() }
    fn GetInt16(&self) -> Result<i16> { no() }
    fn GetUInt16(&self) -> Result<u16> { no() }
    fn GetInt32(&self) -> Result<i32> { no() }
    fn GetUInt32(&self) -> Result<u32> { no() }
    fn GetInt64(&self) -> Result<i64> { no() }
    fn GetUInt64(&self) -> Result<u64> { no() }
    fn GetSingle(&self) -> Result<f32> { no() }
    fn GetDouble(&self) -> Result<f64> { no() }
    fn GetChar16(&self) -> Result<u16> { no() }
    fn GetBoolean(&self) -> Result<bool> { no() }
    fn GetString(&self) -> Result<HSTRING> { no() }
    fn GetGuid(&self) -> Result<GUID> { no() }
    fn GetDateTime(&self) -> Result<DateTime> { no() }
    fn GetTimeSpan(&self) -> Result<TimeSpan> { no() }
    fn GetPoint(&self) -> Result<Point> { no() }
    fn GetSize(&self) -> Result<Size> { no() }
    fn GetRect(&self) -> Result<Rect> { no() }
    fn GetUInt8Array(&self, _: &mut Array<u8>) -> Result<()> { no() }
    fn GetInt16Array(&self, _: &mut Array<i16>) -> Result<()> { no() }
    fn GetUInt16Array(&self, _: &mut Array<u16>) -> Result<()> { no() }
    fn GetInt32Array(&self, _: &mut Array<i32>) -> Result<()> { no() }
    fn GetUInt32Array(&self, _: &mut Array<u32>) -> Result<()> { no() }
    fn GetInt64Array(&self, _: &mut Array<i64>) -> Result<()> { no() }
    fn GetUInt64Array(&self, _: &mut Array<u64>) -> Result<()> { no() }
    fn GetSingleArray(&self, _: &mut Array<f32>) -> Result<()> { no() }
    fn GetDoubleArray(&self, _: &mut Array<f64>) -> Result<()> { no() }
    fn GetChar16Array(&self, _: &mut Array<u16>) -> Result<()> { no() }
    fn GetBooleanArray(&self, _: &mut Array<bool>) -> Result<()> { no() }
    fn GetStringArray(&self, _: &mut Array<HSTRING>) -> Result<()> { no() }
    fn GetInspectableArray(&self, _: &mut Array<IInspectable>) -> Result<()> { no() }
    fn GetGuidArray(&self, _: &mut Array<GUID>) -> Result<()> { no() }
    fn GetDateTimeArray(&self, _: &mut Array<DateTime>) -> Result<()> { no() }
    fn GetTimeSpanArray(&self, _: &mut Array<TimeSpan>) -> Result<()> { no() }
    fn GetPointArray(&self, _: &mut Array<Point>) -> Result<()> { no() }
    fn GetSizeArray(&self, _: &mut Array<Size>) -> Result<()> { no() }
    fn GetRectArray(&self, _: &mut Array<Rect>) -> Result<()> { no() }
}
