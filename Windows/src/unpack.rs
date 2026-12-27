//! Checks a download against its known SHA-256 and unpacks it.

use std::io::{Read, Write};
use std::path::Path;

use sha2::{Digest, Sha256};

/// The file has to be exactly the one that was tested. The result appears under its name only once it is whole.
pub fn unpack(packed: &Path, sum: &str, to: &Path) -> Result<(), String> {
    check(packed, sum)?;
    let mut buf = vec![0u8; 1 << 20];
    let file = std::fs::File::open(packed).map_err(|e| format!("open: {e}"))?;
    let mut from = ruzstd::decoding::StreamingDecoder::new(std::io::BufReader::with_capacity(1 << 20, file)).map_err(|e| format!("unpack: {e}"))?;
    let part = to.with_extension("part");
    let done = (|| {
        let mut out = std::fs::File::create(&part)?;
        loop {
            let n = from.read(&mut buf)?;
            if n == 0 { break; }
            out.write_all(&buf[..n])?;
        }
        out.sync_all()?;
        drop(out);
        std::fs::rename(&part, to)
    })();
    if done.is_err() { let _ = std::fs::remove_file(&part); }
    done.map_err(|e: std::io::Error| format!("write: {e}"))
}

pub fn check(packed: &Path, sum: &str) -> Result<(), String> {
    let mut file = std::fs::File::open(packed).map_err(|e| format!("open: {e}"))?;
    let (mut hash, mut buf) = (Sha256::new(), vec![0u8; 1 << 20]);
    loop {
        let n = file.read(&mut buf).map_err(|e| format!("read: {e}"))?;
        if n == 0 { break; }
        hash.update(&buf[..n]);
    }
    let got: String = hash.finalize().iter().map(|b| format!("{b:02x}")).collect();
    if got == sum { Ok(()) } else { Err(format!("checksum: {got}")) }
}

/// "About 2 minutes left", from what has come so far.
pub fn left(done: u64, all: u64, seconds: f64) -> String {
    if done == 0 || seconds < 3.0 { return "You only do this once.".into(); }
    let s = (all.saturating_sub(done)) as f64 * seconds / done as f64;
    match s {
        s if s < 20.0 => "Nearly there.".into(),
        s if s < 75.0 => "Less than a minute left.".into(),
        s => format!("About {} minutes left. You can leave this open.", (s / 60.0).round().max(2.0) as u64),
    }
}

#[test]
fn only_the_right_file_is_unpacked() {
    let dir = std::env::temp_dir().join(format!("flick-unpack-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (from, to) = (dir.join("a.zst"), dir.join("a.exe"));
    let body = b"hello from the helper ".repeat(4000);
    let packed = ruzstd::encoding::compress_to_vec(&body[..], ruzstd::encoding::CompressionLevel::Fastest);
    std::fs::write(&from, &packed).unwrap();
    let sum: String = Sha256::digest(&packed).iter().map(|b| format!("{b:02x}")).collect();
    assert!(unpack(&from, &"0".repeat(64), &to).unwrap_err().starts_with("checksum"));
    assert!(!to.exists());
    unpack(&from, &sum, &to).unwrap();
    assert!(std::fs::read(&to).unwrap() == body && !dir.join("a.part").exists());
    let _ = std::fs::remove_dir_all(dir);
    assert_eq!(left(1, 100, 0.5), "You only do this once.");
    assert_eq!(left(10, 100, 30.0), "About 5 minutes left. You can leave this open.");
    assert_eq!(left(90, 100, 30.0), "Nearly there.");
}
