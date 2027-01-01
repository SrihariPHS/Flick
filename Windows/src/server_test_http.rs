//! Loopback transport for running the portable adapter tests off Windows.
//! Production uses WinHTTP, including for loopback.
use super::{why, Endpoint, Result, OFFLINE, SLOW};
use std::{
    io::{self, BufRead, BufReader, Read, Write},
    net::TcpStream,
    sync::{
        atomic::{AtomicBool, Ordering},
        Arc,
    },
    time::{Duration, Instant},
};

struct Connection(TcpStream, Arc<AtomicBool>, Duration);
impl Read for Connection {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        let end = Instant::now() + self.2;
        while !self.1.load(Ordering::Acquire) {
            if Instant::now() >= end {
                if self.2 < Duration::from_secs(60) { break; }
                return Err(io::Error::new(io::ErrorKind::TimedOut, SLOW));
            }
            match self.0.read(buf) {
                Err(e)
                    if matches!(
                        e.kind(),
                        io::ErrorKind::TimedOut | io::ErrorKind::WouldBlock
                    ) =>
                {
                    continue
                }
                r => return r,
            }
        }
        Err(io::Error::other(OFFLINE))
    }
}

pub(super) fn request(
    ep: &Endpoint,
    key: &str,
    path: &str,
    body: Option<Vec<u8>>,
    cancel: Arc<AtomicBool>,
) -> Result<(u16, impl Read)> {
    if !ep.local || ep.secure {
        return Err(OFFLINE.into());
    }
    let mut tcp = TcpStream::connect((ep.host.as_str(), ep.port)).map_err(|_| OFFLINE)?;
    tcp.set_read_timeout(Some(Duration::from_millis(30)))
        .map_err(|_| OFFLINE)?;
    tcp.set_write_timeout(Some(Duration::from_secs(3)))
        .map_err(|_| OFFLINE)?;
    let method = if body.is_some() { "POST" } else { "GET" };
    let body = body.unwrap_or_default();
    let auth = if key.is_empty() {
        String::new()
    } else {
        format!("Authorization: Bearer {key}\r\n")
    };
    write!(tcp,"{method} {path} HTTP/1.0\r\nHost: {}:{}\r\n{auth}Content-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",ep.host,ep.port,body.len())
        .and_then(|_|tcp.write_all(&body)).map_err(|_|OFFLINE)?;
    let mut reader = BufReader::new(Connection(
        tcp,
        cancel,
        ep.patience(path),
    ));
    let mut head = String::new();
    while !head.ends_with("\r\n\r\n") {
        if (&mut reader)
            .take(16385)
            .read_line(&mut head)
            .map_err(why)?
            == 0
            || head.len() > 16384
        {
            return Err(OFFLINE.into());
        }
    }
    let status = head
        .split_whitespace()
        .nth(1)
        .and_then(|s| s.parse().ok())
        .ok_or(OFFLINE)?;
    Ok((status, reader))
}
