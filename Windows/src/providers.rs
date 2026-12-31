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
    pub models: Vec<Model>,
}

impl Found {
    pub fn new(id: impl Into<String>, name: impl Into<String>, state: State) -> Self {
        Self { id: id.into(), name: name.into(), state, detail: String::new(), models: vec![] }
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

/// Settings written by older Flick builds only had a model. Keep the inference
/// in one place so every caller agrees on the migration behaviour.
pub fn infer_id(provider: &str, model: &str) -> &'static str {
    if !provider.is_empty() {
        return if provider == "claude" { "claude" } else if provider == "opencode" { "opencode" } else if provider == "server" { "server" } else { "codex" };
    }
    if model.starts_with("claude-") { "claude" } else { "codex" }
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn old_model_values_infer_the_provider() {
        assert_eq!(infer_id("", "claude-sonnet"), "claude");
        assert_eq!(infer_id("", "gpt-6.1-terra"), "codex");
        assert_eq!(infer_id("server", "qwen3:8b"), "server");
        assert_eq!(infer_id("unknown", "anything"), "codex");
    }
}
