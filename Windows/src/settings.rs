//! Flick's saved choices, in `%APPDATA%\Flick\settings.json`.

use serde::{Deserialize, Serialize};
use std::{fs, path::Path, sync::Mutex, time::Duration};

use crate::paths;

pub const LEVELS: [&str; 5] = ["low", "medium", "high", "xhigh", "max"];
pub const LEVEL_NAMES: [&str; 5] = ["Low", "Medium", "High", "Extra high", "Max"];

/// Display the selected provider even before discovery has finished.
pub fn model_label(provider: &str, model: &str) -> String {
    model_label_from(provider, model, "", &[])
}

/// Prefer the name discovered on this PC while keeping a useful fallback while discovery runs.
pub fn model_label_from(provider: &str, model: &str, server_url: &str, ais: &[crate::providers::Found]) -> String {
    let id = crate::providers::infer_id(provider, model);
    let found = ais.iter().find(|f| f.id == id && (server_url.is_empty() || f.server_url == server_url))
        .or_else(|| ais.iter().find(|f| f.id == id));
    let name = found.map(|f| f.name.as_str()).unwrap_or(match id {
        "claude" => "Claude",
        "opencode" => "OpenCode",
        "ollama" => "Ollama",
        "lmstudio" => "LM Studio",
        "server" => "Model server",
        "codex" => "Codex",
        other => other,
    });
    let title = if model.is_empty() { "Default model".into() }
        else if let Some(m) = found.and_then(|f| f.models.iter().find(|m| m.id == model)) { m.name.replace(['\r', '\n'], " ") }
        else if model.starts_with("gpt-") { short_name(model) }
        else { model.replace(['\r', '\n'], " ") };
    format!("{name}  ·  {title}")
}

/// Provider ids come from the discovery table. Keep an unknown id so a newer
/// provider remains selectable after an older Flick is reopened. Reject only
/// values that cannot safely be an id or that are unreasonably large.
fn valid_provider_id(id: &str) -> bool {
    !id.is_empty()
        && id.len() <= 128
        && id.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.' | '/'))
}

fn safe_server_url(url: &str) -> bool {
    if url.len() > 2048 || url.contains(['?', '#', '\\']) || url.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return false;
    }
    let Some((scheme, rest)) = url.split_once("://") else { return false };
    if !matches!(scheme.to_ascii_lowercase().as_str(), "http" | "https") {
        return false;
    }
    let authority = rest.split('/').next().unwrap_or("");
    !authority.is_empty() && !authority.contains('@')
}

fn save_server_url<S: serde::Serializer>(url: &str, serializer: S) -> Result<S::Ok, S::Error> {
    serializer.serialize_str(if safe_server_url(url) { url } else { "" })
}

#[derive(Serialize, Deserialize, Clone, Debug)]
#[serde(default)]
pub struct Settings {
    /// 0..=4, an index into LEVELS.
    pub effort: usize,
    /// Empty means the Codex CLI's own default.
    pub model: String,
    /// Provider id. Empty keeps compatibility with settings written before providers existed.
    #[serde(default)]
    pub provider: String,
    /// OpenAI-compatible model server URL. Credentials never live in this file.
    #[serde(serialize_with = "save_server_url")]
    pub server_url: String,
    /// The person's own model server, kept while another AI is in use.
    #[serde(serialize_with = "save_server_url")]
    pub own_server: String,
    pub fast: Option<bool>,
    /// Every (tool, app) the person chose "Always allow" for, as `tool|app`.
    pub approved: Vec<String>,
    /// Skip the per-app "Allow computer use" prompt. Consequential steps still ask.
    pub auto_access: bool,
    pub nook_allowed: bool,
    /// Full image path of the Nook.exe the person approved.
    pub nook_peer: String,
    pub start_with_windows: bool,
    pub automatic_updates: bool,
    /// Open the pill at the top edge instead of above the taskbar.
    pub pill_top: bool,
    /// Require a second Escape before stopping work from another app.
    pub esc_stops: bool,
    pub memories: Vec<String>,
    pub learn_words: bool,
    pub learned_words: Vec<crate::hearing::Pair>,
    pub routines: Vec<crate::shortcuts::Routine>,
    pub welcomed: bool,
    /// Windows was asked to pin Flick to the taskbar. Only ever once, whatever the answer.
    pub taskbar_asked: bool,
    /// The shortcut on the desktop has been made once.
    #[serde(default)]
    pub desktop_icon: bool,
    pub offline: bool,
    /// Cohere reads each phrase again on this PC once it ends.
    pub sharp: bool,
    pub room: String,
    pub only_named: bool,
    pub show_words: bool,
    pub video_mode: bool,
    /// Numbered notes may be drawn on the screen, and always show their words.
    pub notes: bool,
    /// The pill is a small drop until there is something to read or you go to it.
    pub pill_drop: bool,
    pub note_words: bool,
    pub voice_unmute: bool,
    /// The pill was on screen when Flick last ran. Only the person hides it.
    pub pill_open: bool,
    /// Pixel position of the pill per monitor, keyed by monitor rect.
    pub composer_at: Vec<(String, i32, i32)>,
}

impl Default for Settings {
    fn default() -> Self {
        Settings {
            effort: 0,
            model: String::new(),
            provider: String::new(),
            server_url: String::new(),
            own_server: String::new(),
            fast: None,
            approved: vec![],
            auto_access: true,
            nook_allowed: true,
            nook_peer: String::new(),
            start_with_windows: true,
            automatic_updates: true,
            pill_top: false,
            esc_stops: false,
            memories: vec![],
            learn_words: true,
            learned_words: vec![],
            routines: vec![],
            welcomed: false,
            taskbar_asked: false,
            desktop_icon: false,
            offline: false,
            sharp: true,
            room: "normal".into(),
            only_named: false,
            show_words: false,
            video_mode: false,
            notes: true,
            pill_drop: true,
            note_words: true,
            voice_unmute: true,
            pill_open: true,
            composer_at: vec![],
        }
    }
}

// A reader of settings.json can prevent Windows replacing it. Keep the complete new
// file beside it, even across a restart. One worker retries the rename, never the
// original write, so a later change always wins.
static RETRYING: Mutex<bool> = Mutex::new(false);

fn retry(path: &Path, active: &mut bool) {
    if *active { return; }
    *active = true;
    let path = path.to_owned();
    std::thread::spawn(move || {
        let mut delay = 20;
        loop {
            std::thread::sleep(Duration::from_millis(delay));
            let mut active = RETRYING.lock().unwrap_or_else(|e| e.into_inner());
            match fs::rename(path.with_extension("json.pending"), &path) {
                Err(e) if e.kind() == std::io::ErrorKind::PermissionDenied || e.raw_os_error() == Some(32) => delay = (delay * 2).min(500),
                _ => { *active = false; return; }
            }
        }
    });
}

impl Settings {
    pub fn library(&self)->Vec<String>{
        self.memories.iter().cloned().chain(self.routines.iter().map(|r|format!("Run {}   ·   {}",r.name,r.about()))).collect()
    }
    fn path() -> std::path::PathBuf {
        paths::data_dir().join("settings.json")
    }
    pub fn load() -> Settings {
        let path = Self::path();
        let mut active = RETRYING.lock().unwrap_or_else(|e| e.into_inner());
        let read = |p: &Path| fs::read(p).ok().and_then(|b| serde_json::from_slice(b.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&b)).ok());
        if let Some(new) = read(&path.with_extension("json.pending")) {
            retry(&path, &mut active);
            return Self::sane(new);
        }
        read(&path).map(Self::sane).unwrap_or_default()
    }
    fn sane(mut s: Settings) -> Settings {
        s.routines.retain(|r|crate::shortcuts::Routine::parse(&r.command()).as_ref()==Some(r));
        s.routines.truncate(20);
        s.learned_words.retain(crate::hearing::Pair::valid);
        s.learned_words.drain(..s.learned_words.len().saturating_sub(200));
        s.effort = s.effort.min(4);
        if !["quiet", "normal", "noisy"].contains(&s.room.as_str()) {
            s.room = "normal".into();
        }
        // Unknown provider ids are expected as the discovery table grows. Keep a
        // valid one so an older Flick does not silently switch the user's choice.
        if !s.provider.is_empty() && !valid_provider_id(&s.provider) {
            s.provider.clear();
        }
        // URLs are configuration, not a place for credentials or unbounded input. The
        // provider adapter validates the scheme and clears its protected key when this
        // value changes.
        if !s.server_url.is_empty() && !safe_server_url(&s.server_url) {
            s.server_url.clear();
        }
        if !s.own_server.is_empty() && !safe_server_url(&s.own_server) {
            s.own_server.clear();
        }
        s
    }
    pub fn save(&self) {
        let path = Self::path();
        let tmp = path.with_extension("json.tmp");
        let pending = path.with_extension("json.pending");
        let Ok(body) = serde_json::to_vec_pretty(self) else { return };
        let mut active = RETRYING.lock().unwrap_or_else(|e| e.into_inner());
        if fs::write(&tmp, body).is_err() { return; }
        if !*active && !pending.exists() && fs::rename(&tmp, &path).is_ok() { return; }
        if fs::rename(&tmp, &pending).is_ok() { retry(&path, &mut active); }
    }
    /// Fast, unless someone chose otherwise, where the model Flick uses by itself is offered.
    pub fn quick(&self, offered: &[&str]) -> bool {
        let own = crate::prompts::MODELS[0];
        crate::providers::infer_id(&self.provider, &self.model) == "codex" && self.fast.unwrap_or_else(|| (self.model.is_empty() || self.model == own) && offered.contains(&own))
    }
    pub fn remembers(&self, scope: &str) -> bool {
        self.approved.iter().any(|s| s == scope)
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Model {
    pub id: String,
    pub name: String,
}

/// "gpt-6.1-terra" → "6.1 Terra", as on the Mac.
pub fn short_name(id: &str) -> String {
    id.replace("gpt-", "")
        .split('-')
        .map(|p| {
            if p.chars().next().is_some_and(|c| c.is_ascii_digit()) {
                p.to_string()
            } else {
                let mut c = p.chars();
                c.next().map(|f| f.to_uppercase().collect::<String>() + c.as_str()).unwrap_or_default()
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// The models this Codex sign-in offers, as the CLI last saved them.
pub fn offered() -> Vec<Model> {
    let home = std::env::var("CODEX_HOME").map(std::path::PathBuf::from).unwrap_or_else(|_| {
        std::path::PathBuf::from(std::env::var("USERPROFILE").unwrap_or_default()).join(".codex")
    });
    let Ok(bytes) = std::fs::read(home.join("models_cache.json")) else { return vec![] };
    let Ok(root) = serde_json::from_slice::<serde_json::Value>(&bytes) else { return vec![] };
    root["models"]
        .as_array()
        .map(|rows| {
            rows.iter()
                .filter(|r| r["visibility"] == "list")
                .filter_map(|r| r["slug"].as_str())
                .map(|id| Model { id: id.into(), name: short_name(id) })
                .collect()
        })
        .unwrap_or_default()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn a_new_pc_is_fast_and_does_not_ask_about_apps() {
        let s: Settings = serde_json::from_str("{}").unwrap();
        assert!(s.auto_access && !s.quick(&[]) && s.quick(&["gpt-6.3-astra", "gpt-6.1-terra"]));
        let s: Settings = serde_json::from_str(r#"{"fast":false,"auto_access":false}"#).unwrap();
        assert!(!s.auto_access && !s.quick(&["gpt-6.1-terra"]), "a choice stays");
        let s: Settings = serde_json::from_str(r#"{"model":"gpt-6.3-astra"}"#).unwrap();
        assert!(!s.quick(&["gpt-6.3-astra", "gpt-6.1-terra"]));
    }
    #[test]
    fn short_names_match_the_mac() {
        assert_eq!(short_name("gpt-6.1-terra"), "6.1 Terra");
        assert_eq!(short_name("gpt-6-luna"), "6 Luna");
    }
    #[test]
    fn bad_values_are_repaired() {
        let s: Settings = serde_json::from_str(r#"{"effort":9,"room":"loud"}"#).unwrap();
        let s = Settings::sane(s);
        assert_eq!(s.effort, 4);
        assert_eq!(s.room, "normal");
        assert!(s.nook_allowed);
    }

    #[test]
    fn provider_fields_are_backward_compatible_and_safe() {
        let old: Settings = serde_json::from_str(r#"{"model":"claude-sonnet"}"#).unwrap();
        assert_eq!(model_label(&old.provider, &old.model), "Claude  ·  claude-sonnet");
        assert!(!Settings { provider: "server".into(), fast: Some(true), ..old }.quick(&[]));
        for url in ["https://host/v1?key=secret", "https://host/#secret", "https://secret@host"] {
            let s = Settings { server_url: url.into(), ..Default::default() };
            assert!(!serde_json::to_string(&s).unwrap().contains("secret"));
            assert!(Settings::sane(s).server_url.is_empty());
        }
        let bad: Settings = serde_json::from_str(r#"{"provider":"made-up","server_url":"https://ok.example"}"#).unwrap();
        let bad = Settings::sane(bad);
        assert_eq!(bad.provider, "made-up");
        let unsafe_provider: Settings = serde_json::from_str(r#"{"provider":"agent name"}"#).unwrap();
        assert!(Settings::sane(unsafe_provider).provider.is_empty());
        assert_eq!(bad.server_url, "https://ok.example");
        let unsafe_url: Settings = serde_json::from_str(r#"{"server_url":"https://ok.example\nsecret"}"#).unwrap();
        assert!(Settings::sane(unsafe_url).server_url.is_empty());
        let credential_url: Settings = serde_json::from_str(r#"{"server_url":"https://user:secret@ok.example/v1"}"#).unwrap();
        assert!(Settings::sane(credential_url).server_url.is_empty());
    }

    #[test]
    fn new_general_choices_default_off_and_migrate() {
        let old: Settings = serde_json::from_str(r#"{"welcomed":true}"#).unwrap();
        assert!(!old.pill_top && !old.esc_stops && old.automatic_updates && !old.show_words);
        let chosen: Settings = serde_json::from_str(r#"{"pill_top":true,"esc_stops":true}"#).unwrap();
        assert!(chosen.pill_top && chosen.esc_stops);
    }
}
