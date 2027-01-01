//! Provider discovery data shared by the Windows settings and provider adapters.
//!
//! Discovery is deliberately represented as data. The UI can run it on a worker
//! thread and render an honest state while an adapter keeps the actual session
//! alive. Provider-specific code lives in `opencode.rs` and `server.rs`.

use serde::{Deserialize, Serialize};

/// What Flick can currently prove about a provider installation.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum State {
    Ready,
    SignedOut,
    Missing,
    Offline,
}

/// One model offered by a provider.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Model {
    /// The exact identifier to send to the provider.
    pub id: String,
    /// A short name suitable for a settings row.
    pub name: String,
    /// Effort values the provider reports for this model.
    pub efforts: Vec<String>,
    /// Whether the model can accept Flick's tool definitions.
    pub tools: bool,
}

impl Model {
    pub fn new(id: impl Into<String>, name: impl Into<String>) -> Self {
        Self { id: id.into(), name: name.into(), efforts: vec![], tools: true }
    }

    pub fn with_efforts(mut self, efforts: impl IntoIterator<Item = impl Into<String>>) -> Self {
        self.efforts = efforts.into_iter().map(Into::into).collect();
        self
    }

    pub fn tools(mut self, tools: bool) -> Self {
        self.tools = tools;
        self
    }
}

/// A provider installation or endpoint discovered by Flick.
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct Found {
    /// Stable settings identifier, such as `opencode` or `server`.
    pub id: String,
    pub name: String,
    pub state: State,
    /// A human-readable explanation for Missing, SignedOut or Offline.
    pub detail: String,
    /// The one to start with comes first.
    pub models: Vec<Model>,
    #[serde(default)]
    pub server_url: String,
}

impl Found {
    pub fn new(id: impl Into<String>, name: impl Into<String>, state: State) -> Self {
        Self { id: id.into(), name: name.into(), state, detail: String::new(), models: vec![], server_url: String::new() }
    }

    pub fn detail(mut self, detail: impl Into<String>) -> Self {
        self.detail = detail.into();
        self
    }

    pub fn models(mut self, models: impl IntoIterator<Item = Model>) -> Self {
        self.models = models.into_iter().collect();
        self
    }
}

/// What people call it, for a sentence that starts with it.
pub fn title(id: &str) -> &'static str {
    match id {
        "codex" => "Codex",
        "claude" => "Claude",
        "opencode" => "OpenCode",
        "server" => "The model server",
        _ => "The AI",
    }
}

/// Settings written by older Flick builds only had a model. Keep the inference
/// in one place so every caller agrees on the migration behaviour.
pub fn infer_id<'a>(provider: &'a str, model: &str) -> &'a str {
    if !provider.is_empty() {
        return provider;
    }
    if model.starts_with("claude-") { "claude" } else { "codex" }
}

/// How Flick starts the adapter that speaks for a provider. What isn't here yet can't be chosen.
#[cfg(windows)]
pub fn adapter(provider: &str) -> Result<Vec<String>, String> {
    match provider {
        "claude" if crate::claude::find().is_some() => Ok(vec!["--claude-adapter".into()]),
        "claude" => Err("Choose Claude in setup to get it ready.".into()),
        "server" | "ollama" | "lmstudio" => Ok(vec!["--server-adapter".into()]),
        other => crate::opencode::adapter(other),
    }
}

/// Limit both time and output for local CLI account probes.
pub fn probe(command: std::process::Command) -> Option<serde_json::Value> { probe_for(command, 8) }

pub fn probe_for(mut command: std::process::Command, seconds: u64) -> Option<serde_json::Value> {
    use std::{io::Read, process::Stdio, time::{Duration, Instant}};
    let mut child = command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::null()).spawn().ok()?;
    let pipe = child.stdout.take()?;
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut bytes = vec![];
        let _ = pipe.take(65537).read_to_end(&mut bytes);
        let _ = tx.send(bytes);
    });
    let deadline = Instant::now() + Duration::from_secs(seconds);
    let bytes = rx.recv_timeout(Duration::from_secs(seconds)).ok();
    let ok = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status.success(),
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(10)),
            _ => { let _ = child.kill(); let _ = child.wait(); break false; }
        }
    };
    let bytes = bytes?;
    if bytes.len() > 65536 { return None; }
    let v: serde_json::Value = serde_json::from_slice(&bytes).ok()?;
    // Claude exits 1 when signed out. An unsuccessful status is never proof of a login.
    (ok || v["loggedIn"] == false).then_some(v)
}

/// Looks for every AI this PC can use. It can take seconds, so never on the UI thread.
#[cfg(windows)]
pub fn discover(server_url: &str) -> Vec<Found> {
    let mut found = vec![
        Found::new("codex", "Codex", if crate::codex::find().is_some() { State::Ready } else { State::Missing })
            .models(crate::settings::offered().into_iter().map(|m| Model::new(m.id, m.name).with_efforts(crate::settings::LEVELS))),
    ];
    found.extend(crate::opencode::discover_all());
    found.extend(crate::server::discover(server_url));
    let mut c = claude();
    if let Some(exe) = crate::claude::find() {
        c.state = match exe.signed_in() {
            Some(true) => State::Ready,
            Some(false) => State::SignedOut,
            None => State::Offline,
        };
    }
    found.push(c);
    found
}

/// Quick enough to know from the start.
#[cfg(windows)]
pub fn claude() -> Found {
    Found::new("claude", "Claude", if crate::claude::find().is_some() { State::Offline } else { State::Missing }).models([
        Model::new("claude-sonnet", "Sonnet").with_efforts(["low", "medium", "high"]),
        Model::new("claude-haiku", "Haiku, quickest").with_efforts(["low", "medium", "high"]),
        Model::new("claude-opus", "Opus").with_efforts(["low", "medium", "high"]),
    ])
}

/// The AIs that could take over from the one in use, each with the model to start with.
pub fn others<'a>(all: &'a [Found], provider: &str, server_url: &str) -> Vec<(&'a Found, String)> {
    all.iter()
        .filter(|f| f.state == State::Ready && (f.id != provider || f.server_url != server_url))
        // Codex picks for itself. Any other needs a model that can use Flick's tools.
        .filter_map(|f| if f.id == "codex" { Some((f, String::new())) } else { f.models.iter().find(|m| m.tools).map(|m| (f, m.id.clone())) })
        .collect()
}

/// The saved key for a server, read at the moment it is needed.
#[cfg(windows)]
pub fn server_key(url: &str) -> Option<String> {
    crate::keys::read(url)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(unix)]
    #[test]
    fn signin_status_distinguishes_signed_out_from_an_incompatible_cli() {
        let mut fake = std::process::Command::new("/bin/sh");
        fake.args(["-c", r#"echo '{"loggedIn":false}'; exit 1"#]);
        assert_eq!(probe(fake).and_then(|v| v["loggedIn"].as_bool()), Some(false));
    }

    #[test]
    fn model_and_provider_are_serializable_without_secrets() {
        let found = Found::new("server", "Local model server", State::Ready)
            .models([Model::new("qwen3:8b", "Qwen 3 8B").with_efforts(["low", "medium"]).tools(true)]);
        let json = serde_json::to_string(&found).unwrap();
        assert!(json.contains("qwen3:8b"));
        assert!(!json.to_lowercase().contains("key"));
        assert_eq!(serde_json::from_str::<Found>(&json).unwrap(), found);
    }

    #[test]
    fn only_what_can_do_the_work_takes_over() {
        let mut server = Found::new("server", "Ollama", State::Ready).models([Model::new("tiny", "Tiny").tools(false), Model::new("qwen3:8b", "Qwen 3")]);
        server.server_url = "http://127.0.0.1:11434/v1".into();
        let all = [
            Found::new("codex", "Codex", State::Ready),
            Found::new("claude", "Claude", State::SignedOut).models([Model::new("claude-sonnet", "Sonnet")]),
            Found::new("opencode", "OpenCode", State::Ready).models([Model::new("small", "Small").tools(false)]),
            server,
        ];
        let names = |who: &str, url: &str| others(&all, who, url).into_iter().map(|(f, m)| format!("{} {m}", f.name)).collect::<Vec<_>>();
        assert_eq!(names("codex", ""), ["Ollama qwen3:8b"]);
        assert_eq!(names("server", "http://127.0.0.1:11434/v1"), ["Codex "]);
        assert_eq!(names("server", "http://127.0.0.1:1234/v1"), ["Codex ", "Ollama qwen3:8b"]);
    }

    #[test]
    fn old_model_values_infer_the_provider() {
        assert_eq!(infer_id("", "claude-sonnet"), "claude");
        assert_eq!(infer_id("", "gpt-6.1-terra"), "codex");
        assert_eq!(infer_id("server", "qwen3:8b"), "server");
        // A provider this Flick doesn't know is said to be missing. It never turns into Codex without a word.
        assert_eq!(infer_id("someagent", "anything"), "someagent");
    }
}
