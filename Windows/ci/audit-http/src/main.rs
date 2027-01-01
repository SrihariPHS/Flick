use std::{io::Read, time::{Duration, Instant}};
use windows::core::PCWSTR;
mod util {
    use super::*;
    pub fn wide(s: &str) -> Vec<u16> { s.encode_utf16().chain(std::iter::once(0)).collect() }
    pub fn pcw(s: &[u16]) -> PCWSTR { PCWSTR(s.as_ptr()) }
}
type Result<T> = std::result::Result<T,String>;
const SLOW: &str = "slow";
const OFFLINE: &str = "offline";
fn why(e: std::io::Error) -> &'static str { if e.kind()==std::io::ErrorKind::TimedOut {SLOW} else {OFFLINE} }
struct Endpoint {host:String, port:u16, secure:bool, local:bool}
impl Endpoint {
    fn patience(&self,_:&str) -> Duration { Duration::from_secs(900) }
}
mod http;
fn main(){
    let ep=Endpoint{host:"127.0.0.1".into(),port:8099,secure:false,local:true};
    let start=Instant::now();
    let n:usize=std::env::args().nth(1).unwrap().parse().unwrap();
    let reply=http::request(&ep,"","/v1/chat/completions",Some(vec![32;n]),Default::default());
    match reply {
        Ok((status,mut stream))=>{
            let mut bytes=Vec::new();
            let result=stream.read_to_end(&mut bytes);
            println!("ROW transport status={status} bytes={result:?} time={:?}",start.elapsed());
        }
        Err(e)=>println!("ROW transport error={e} time={:?}",start.elapsed())
    }
}
