//! The official Claude account commands, also exercised with a stand-in on non-Windows hosts.
//! Only the link and the result leave this module. Never log a line, a code or account details.
use std::io::{self, BufRead, BufReader, Read, Write};
use std::process::{Child, Command, Stdio};

pub fn signed_in(mut program: Command) -> Option<bool> {
    program.args(["auth", "status", "--json"]);
    // The antivirus can look through the whole program the first time it runs. Given up on, Flick would take it for broken.
    crate::providers::probe_for(program, 60)?["loggedIn"].as_bool()
}

pub enum Notice {
    Page(String, bool),
    Finished,
}

pub struct Login(Child);

impl Login {
    pub fn start(mut program: Command, tell: impl Fn(Notice) + Send + 'static) -> io::Result<Self> {
        // Some releases write the address to stderr, others to stdout. Keep the
        // order so the browser announcement and the address stay together.
        let (reader, writer) = io::pipe()?;
        let child = program.args(["auth", "login"])
            .stdin(Stdio::piped()).stdout(writer.try_clone()?).stderr(writer).spawn()?;
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let mut reader = BufReader::new(reader);
            let mut line = Vec::new();
            while line.len() < 65536 {
                let start = line.len();
                if !matches!(reader.by_ref().take(65536 - start as u64).read_until(b'\n', &mut line), Ok(n) if n > 0) { break; }
                let text = String::from_utf8_lossy(&line[start..]);
                let low = text.to_ascii_lowercase().replace("’", "'");
                let opened = ["opening your browser", "opening browser", "browser didn't open",
                    "browser doesn't open", "browser did not open", "browser does not open"]
                    .iter().any(|phrase| low.contains(phrase));
                let url = link(&text);
                if (opened || url.is_some()) && tx.send((url, opened)).is_err() { break; }
            }
            let _ = io::copy(&mut reader, &mut io::sink());
        });
        std::thread::spawn(move || {
            let mut opened = false;
            while let Ok((url, announcement)) = rx.recv() {
                opened |= announcement;
                if let Some(url) = url {
                    // Claude can announce the browser after it prints the link.
                    if !opened {
                        opened = matches!(rx.recv_timeout(std::time::Duration::from_millis(600)), Ok((_, true)));
                    }
                    tell(Notice::Page(url, opened));
                    break;
                }
            }
            // EOF closes the channel even if the command produced no address.
            while rx.recv().is_ok() {}
            tell(Notice::Finished);
        });
        Ok(Self(child))
    }

    pub fn submit(&mut self, code: &str) -> io::Result<()> {
        let code = code.trim();
        if code.is_empty() || code.len() > 4096 || code.contains(['\r', '\n']) {
            return Err(io::ErrorKind::InvalidInput.into());
        }
        let pipe = self.0.stdin.as_mut().ok_or(io::ErrorKind::BrokenPipe)?;
        writeln!(pipe, "{code}")?;
        pipe.flush()
    }

    pub fn success(&mut self) -> bool {
        self.0.wait().is_ok_and(|s| s.success())
    }
}

impl Drop for Login {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn link(line: &str) -> Option<String> {
    static LINK: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let pattern = LINK.get_or_init(|| regex::Regex::new(r"https://(?:claude\.ai|(?:platform\.)?claude\.com|console\.anthropic\.com)/[^\s\x1b]+").unwrap());
    pattern.find(line).map(|m| m.as_str().to_owned())
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::sync::mpsc::channel;
    use std::time::Duration;

    fn fake(script: &str) -> Command {
        let mut program = Command::new("/bin/sh");
        program.args(["-c", script, "fake-claude"]);
        program
    }

    #[test]
    fn signin_uses_claudes_status_and_its_exit_code() {
        assert_eq!(signed_in(fake(r#"test "$*" = 'auth status --json' && echo '{"loggedIn":true}'"#)), Some(true));
        assert_eq!(signed_in(fake(r#"echo '{"loggedIn":false}'; exit 1"#)), Some(false));
        assert_eq!(signed_in(fake(r#"echo '{"loggedIn":true}'; exit 1"#)), None);
        assert_eq!(signed_in(fake("echo 'unknown command'; exit 2")), None);
    }

    #[test]
    fn signin_private_code_goes_only_to_the_current_login() {
        let (tx, rx) = channel();
        let mut login = Login::start(fake(r#"
            test "$*" = 'auth login' || exit 1
            echo 'Opening your browser'
            printf 'https://claude.ai/oauth/' >&2
            echo 'authorize?state=example' >&2
            printf 'Paste code here > '
            read code
            test "$code" = 'example'
        "#), move |e| tx.send(e).unwrap()).unwrap();
        let next = || rx.recv_timeout(Duration::from_secs(3)).unwrap();
        assert!(matches!(next(), Notice::Page(url, true) if url == "https://claude.ai/oauth/authorize?state=example"));
        assert!(login.submit("example\nextra").is_err());
        login.submit("example").unwrap();
        assert!(matches!(next(), Notice::Finished));
        assert!(login.success());
        assert!(link("https://claude.ai.other.example/path").is_none());
    }

    #[test]
    fn signin_link_before_browser_announcement_opens_only_once() {
        let (tx, rx) = channel();
        let _login = Login::start(fake("echo https://claude.com/cai/oauth/authorize; sleep 0.08; echo Opening your browser; read code"), move |e| {let _ = tx.send(e);}).unwrap();
        assert!(matches!(rx.recv_timeout(Duration::from_secs(3)), Ok(Notice::Page(_, true))));
    }

    #[test]
    fn signin_a_browser_fallback_is_not_a_second_launch() {
        let (tx, rx) = channel();
        let _login = Login::start(fake("echo 'If your browser did not open, go to: https://claude.ai/oauth/authorize'; read code"), move |e| {let _ = tx.send(e);}).unwrap();
        assert!(matches!(rx.recv_timeout(Duration::from_secs(3)), Ok(Notice::Page(_, true))));
    }

    #[test]
    fn signin_exit_cancel_and_retry() {
        for cancel in [true, false] {
            let (tx, rx) = channel();
            let mut login = Login::start(fake("echo https://claude.ai/oauth/authorize; read code; exit 1"), move |e| {let _ = tx.send(e);}).unwrap();
            assert!(matches!(rx.recv_timeout(Duration::from_secs(3)), Ok(Notice::Page(_, false))));
            if cancel { drop(login); } else { login.submit("wrong").unwrap(); assert!(!login.success()); }
            assert!(matches!(rx.recv_timeout(Duration::from_secs(3)), Ok(Notice::Finished)));
        }
    }
}
