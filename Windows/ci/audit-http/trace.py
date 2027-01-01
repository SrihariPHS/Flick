from pathlib import Path
src=Path('../../src/server_win.rs').read_text()
def edit(a,b):
    global src
    assert a in src,a
    src=src.replace(a,b,1)
edit('    _: *mut c_void,\n    size: u32,','    info: *mut c_void,\n    size: u32,')
edit('    if context == 0 {','''    if status==WINHTTP_CALLBACK_STATUS_REQUEST_ERROR && !info.is_null(){
        println!("ROW request error={}",(*(info as *const WINHTTP_ASYNC_RESULT)).dwError);
    }
    if context == 0 {''')
edit('let sending = expected', '''let when=Instant::now();
        println!("ROW waiting for {expected}");
        let sending = expected''')
edit('let patience = if sending {','let patience = if sending && std::env::var_os("EXTEND_SEND").is_none() {')
edit('Ok((status, size)) if status == expected => return Ok(size as usize),','''Ok((status, size)) if status == expected => { println!("ROW completed {expected} after {:?}",when.elapsed()); return Ok(size as usize); },''')
edit('        let disabled =','''        for opt in [WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT,WINHTTP_OPTION_RECEIVE_TIMEOUT,WINHTTP_OPTION_SEND_TIMEOUT] {
            let mut ms=0u32;
            let mut len=4;
            let ok=WinHttpQueryOption(request.0, opt, Some(std::ptr::from_mut(&mut ms).cast()),&mut len).is_ok();
            println!("ROW option {opt} known={ok} ms={ms}");
        }
        if std::env::var_os("EXTEND_HEADERS").is_some() {
            let ok=WinHttpSetOption(Some(request.0), WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, Some(&900000u32.to_ne_bytes())).is_ok();
            println!("ROW extended receive response={ok}");
        }
        let disabled =''')
Path('src/http.rs').write_text(src)
