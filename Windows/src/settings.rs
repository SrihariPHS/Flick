//! Flick's saved choices, in `%APPDATA%\Flick\settings.json`.

use serde::{Deserialize, Serialize};

use crate::paths;

pub const LEVELS: [&str; 5] = ["low", "medium", "high", "xhigh", "max"];
pub const LEVEL_NAMES: [&str; 5] = ["Low", "Medium", "High", "Extra high", "Max"];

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
    #[serde(default)]
    pub server_url: String,
    pub fast: Option<bool>,
    /// Every (tool, app) the person chose "Always allow" for, as `tool|app`.
    pub approved: Vec<String>,
    /// Skip the per-app "Allow computer use" prompt. Consequential steps still ask.
    pub auto_access: bool,
    pub nook_allowed: bool,
    /// Full image path of the Nook.exe the person approved.
    pub nook_peer: String,
    pub start_with_windows: bool,
    /// Open the pill at the top edge instead of above the taskbar.
    pub pill_top: bool,
    /// Require a second Escape before stopping work from another app.
    pub esc_stops: bool,
    /// Pause a running task when the person uses the mouse.
    pub mouse_pauses: bool,
    pub memories: Vec<String>,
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
            fast: None,
            approved: vec![],
            auto_access: true,
            nook_allowed: true,
            nook_peer: String::new(),
            start_with_windows: true,
            pill_top: false,
            esc_stops: false,
            mouse_pauses: false,
            memories: vec![],
            routines: vec![],
            welcomed: false,
            taskbar_asked: false,
            desktop_icon: false,
            offline: false,
            sharp: true,
            room: "normal".into(),
            only_named: false,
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

impl Settings {
    pub fn library(&self)->Vec<String>{
        self.memories.iter().cloned().chain(self.routines.iter().map(|r|format!("Run {}   ·   {}",r.name,r.apps.join(" → ")))).collect()
    }
    fn path() -> std::path::PathBuf {
        paths::data_dir().join("settings.json")
    }
    pub fn load() -> Settings {
        std::fs::read(Self::path()).ok().and_then(|b| serde_json::from_slice(b.strip_prefix(b"\xef\xbb\xbf").unwrap_or(&b)).ok()).map(Self::sane).unwrap_or_default()
    }
    fn sane(mut s: Settings) -> Settings {
        s.routines.retain(|r|crate::shortcuts::Routine::parse(&r.command()).as_ref()==Some(r));
        s.routines.truncate(20);
        s.effort = s.effort.min(4);
        if !["quiet", "normal", "noisy"].contains(&s.room.as_str()) {
            s.room = "normal".into();
        }
        s
    }
    pub fn save(&self) {
        let path = Self::path();
        let tmp = path.with_extension("json.tmp");
        if let Ok(body) = serde_json::to_vec_pretty(self) {
            if std::fs::write(&tmp, body).is_ok() {
                let _ = std::fs::rename(&tmp, &path);
            }
        }
    }
    /// Fast, unless someone chose otherwise, where the model Flick uses by itself is offered.
    pub fn quick(&self, offered: &[&str]) -> bool {
        let own = crate::prompts::MODELS[0];
        self.fast.unwrap_or_else(|| (self.model.is_empty() || self.model == own) && offered.contains(&own))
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
}
