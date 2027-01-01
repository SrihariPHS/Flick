//! WinHTTP owns TLS, proxy selection and cancellation. Closing an async
//! request aborts even a pending DNS lookup, send, or first response byte.
use super::{why, Endpoint, Result, OFFLINE, SLOW};
use crate::util::{pcw, wide};
use std::{
    ffi::c_void,
    io::{self, Read},
    ptr::null_mut,
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc::{channel, Receiver, RecvTimeoutError, Sender},
        Arc,
    },
    time::{Duration, Instant},
};
use windows::{
    core::{w, PCWSTR},
    Win32::Networking::WinHttp::*,
};

struct Handle(*mut c_void);
impl Handle {
    fn new(raw: *mut c_void) -> Result<Self> {
        if raw.is_null() {
            Err(OFFLINE.into())
        } else {
            Ok(Self(raw))
        }
    }
}
impl Drop for Handle {
    fn drop(&mut self) {
        unsafe {
            let _ = WinHttpCloseHandle(self.0);
        }
    }
}

// WinHTTP can call back after CloseHandle returns. The final closing
// notification owns the buffers, including the optional POST body.
struct Context {
    tx: Sender<(u32, u32)>,
    _body: Vec<u8>,
    _read: Box<[u8]>,
}
unsafe extern "system" fn notify(
    _: *mut c_void,
    context: usize,
    status: u32,
    _: *mut c_void,
    size: u32,
) {
    if context == 0 {
        return;
    }
    let context = context as *mut Context;
    if status == WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING {
        drop(Box::from_raw(context));
    } else {
        let _ = (*context).tx.send((status, size));
    }
}

struct Response {
    request: Handle,
    _connection: Handle,
    _session: Handle,
    rx: Receiver<(u32, u32)>,
    buf: *mut u8,
    cancel: Arc<AtomicBool>,
    patience: Duration,
}

impl Response {
    fn wait(&self, expected: u32) -> io::Result<usize> {
        // One that never took the request is missing, however long an answer may take.
        let sending = expected == WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE;
        let patience = if sending { self.patience.min(Duration::from_secs(15)) } else { self.patience };
        // Counted from the last thing heard: a long answer may take as long as it keeps coming.
        let end = Instant::now() + patience;
        while !self.cancel.load(Ordering::Acquire) {
            if Instant::now() >= end {
                if sending || patience < Duration::from_secs(60) { break; }
                return Err(io::Error::new(io::ErrorKind::TimedOut, SLOW));
            }
            match self.rx.recv_timeout(Duration::from_millis(20)) {
                Ok((status, size)) if status == expected => return Ok(size as usize),
                Err(RecvTimeoutError::Timeout) => continue,
                _ => break,
            }
        }
        Err(io::Error::other(OFFLINE))
    }
}
const BUFSIZE: usize = 16384;
impl Read for Response {
    fn read(&mut self, out: &mut [u8]) -> io::Result<usize> {
        let len = out.len().min(BUFSIZE);
        if len == 0 {
            return Ok(0);
        }
        unsafe {
            WinHttpReadData(self.request.0, self.buf.cast(), len as u32, null_mut())
                .map_err(|_| io::Error::other(OFFLINE))?;
            let n = self.wait(WINHTTP_CALLBACK_STATUS_READ_COMPLETE)?;
            if n > len {
                return Err(io::Error::other(OFFLINE));
            }
            // No outstanding write between READ_COMPLETE and the next read.
            std::ptr::copy_nonoverlapping(self.buf, out.as_mut_ptr(), n);
            Ok(n)
        }
    }
}

pub(super) fn request(
    ep: &Endpoint,
    key: &str,
    path: &str,
    body: Option<Vec<u8>>,
    cancel: Arc<AtomicBool>,
) -> Result<(u16, impl Read)> {
    let patience = ep.patience(path);
    let access = if ep.local {
        WINHTTP_ACCESS_TYPE_NO_PROXY
    } else {
        WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY
    };
    let method = if body.is_some() {
        w!("POST")
    } else {
        w!("GET")
    };
    let flags = if ep.secure {
        WINHTTP_FLAG_SECURE
    } else {
        WINHTTP_OPEN_REQUEST_FLAGS(0)
    };
    let mut headers = String::from(
        "Content-Type: application/json\r\nAccept: application/json, text/event-stream\r\n",
    );
    if !key.is_empty() {
        headers.push_str(&format!("Authorization: Bearer {key}\r\n"));
    }
    let headers: Vec<_> = headers.encode_utf16().collect();
    unsafe {
        let session = Handle::new(WinHttpOpen(
            w!("Flick"),
            access,
            PCWSTR::null(),
            PCWSTR::null(),
            WINHTTP_FLAG_ASYNC,
        ))?;
        WinHttpSetTimeouts(session.0, 4000, 5000, 10000, patience.as_millis() as i32 + 1000).map_err(|_| OFFLINE)?;
        let connection = Handle::new(WinHttpConnect(session.0, pcw(&wide(&ep.host)), ep.port, 0))?;
        let request = Handle::new(WinHttpOpenRequest(
            connection.0,
            method,
            pcw(&wide(path)),
            PCWSTR::null(),
            PCWSTR::null(),
            std::ptr::null(),
            flags,
        ))?;
        let disabled =
            WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
        WinHttpSetOption(
            Some(request.0),
            WINHTTP_OPTION_DISABLE_FEATURE,
            Some(&disabled.to_ne_bytes()),
        )
        .map_err(|_| OFFLINE)?;
        let (tx, rx) = channel();
        let mut context = Box::new(Context {
            tx,
            _body: body.unwrap_or_default(),
            _read: vec![0; BUFSIZE].into_boxed_slice(),
        });
        let len = context._body.len() as u32;
        let data = (len != 0).then(|| context._body.as_ptr().cast());
        let buf = context._read.as_mut_ptr();
        let ptr = std::ptr::from_mut(context.as_mut()) as usize;
        WinHttpSetOption(
            Some(request.0),
            WINHTTP_OPTION_CONTEXT_VALUE,
            Some(&ptr.to_ne_bytes()),
        )
        .map_err(|_| OFFLINE)?;
        let events = WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE
            | WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE
            | WINHTTP_CALLBACK_STATUS_READ_COMPLETE
            | WINHTTP_CALLBACK_STATUS_REQUEST_ERROR
            | WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING;
        if WinHttpSetStatusCallback(request.0, Some(notify), events, 0)
            .is_some_and(|f| f as usize == usize::MAX)
        {
            return Err(OFFLINE.into());
        }
        let ctx = Box::into_raw(context) as usize;
        let response = Response {
            request,
            _connection: connection,
            _session: session,
            rx,
            buf,
            cancel,
            patience,
        };
        let raw = response.request.0;
        WinHttpSendRequest(raw, Some(&headers), data, len, len, ctx).map_err(|_| OFFLINE)?;
        response
            .wait(WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE)
            .map_err(why)?;
        WinHttpReceiveResponse(raw, null_mut()).map_err(|_| OFFLINE)?;
        response
            .wait(WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE)
            .map_err(why)?;
        let mut status = 0u32;
        let mut size = 4;
        WinHttpQueryHeaders(
            raw,
            WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            PCWSTR::null(),
            Some(std::ptr::from_mut(&mut status).cast()),
            &mut size,
            null_mut(),
        )
        .map_err(|_| OFFLINE)?;
        Ok((status as u16, response))
    }
}
