//! OpenAI-compatible chat completions. Only the explicitly selected endpoint
//! receives requests. Discovery with no address probes the two loopback ports.
use crate::{
    adapter::{Chat, Engine, Result, Stream, BAD, LARGE, MAX},
    providers::{Found, Model, State},
};
use serde_json::{json, Value};
use std::io::{BufRead, BufReader, Read};

#[cfg(windows)]
#[path = "server_win.rs"]
mod http;
#[cfg(not(windows))]
#[path = "server_test_http.rs"]
mod http;

pub const ADDRESS: &str = "Enter an HTTPS server address or a private HTTP address without credentials.";
const OFFLINE: &str = "No model server answered. Check the address and start the server.";
const SLOW: &str = "The model took too long to answer. Try a smaller model, or carry on with another AI.";
const KEY: &str = "The model server needs a valid key. Check Settings.";
const INSECURE_KEY: &str =
    "Flick will not send a key over plain HTTP. Use HTTPS or remove the saved key.";
const TOOLS: &str = "This model can’t use Flick controls. Choose one with tool support.";
const OLLAMA: &str = "http://127.0.0.1:11434/v1";
const STUDIO: &str = "http://127.0.0.1:1234/v1";

struct Endpoint {
    host: String,
    port: u16,
    secure: bool,
    local: bool,
    private: bool,
    origin: String,
    path: String,
}
impl Endpoint {
    fn parse(raw: &str) -> Option<Self> {
        let raw = raw.trim().trim_end_matches('/');
        if raw.len() > 2048
            || raw.contains(['?', '#', '\\'])
            || raw.chars().any(|c| c.is_control() || c.is_whitespace())
        {
            return None;
        }
        let (scheme, rest) = raw.split_once("://")?;
        let secure = match scheme.to_ascii_lowercase().as_str() {
            "https" => true,
            "http" => false,
            _ => return None,
        };
        let default = if secure { 443 } else { 80 };
        let (authority, path) = rest.split_once('/').unwrap_or((rest, ""));
        let (host, port) = if let Some(ip) = authority.strip_prefix('[') {
            let (ip, tail) = ip.split_once(']')?;
            let port = if tail.is_empty() {
                default
            } else {
                tail.strip_prefix(':')?.parse().ok()?
            };
            (ip.parse::<std::net::Ipv6Addr>().ok()?.to_string(), port)
        } else {
            let (name, port) = match authority.split_once(':') {
                Some((n, p)) => (n, p.parse().ok()?),
                None => (authority, default),
            };
            if name.is_empty()
                || !name
                    .bytes()
                    .all(|b| b.is_ascii_alphanumeric() || b".-_".contains(&b))
            {
                return None;
            }
            (name.to_ascii_lowercase(), port)
        };
        let ipv4 = host.parse::<std::net::Ipv4Addr>().ok();
        let local =
            matches!(host.as_str(), "localhost" | "::1") || ipv4.is_some_and(|ip| ip.is_loopback());
        let private = host.ends_with(".local")
            || ipv4.is_some_and(|ip| {
                let [a, b, _, _] = ip.octets();
                a == 10
                    || a == 192 && b == 168
                    || a == 172 && (16..=31).contains(&b)
                    || a == 169 && b == 254
                    // Tailscale and other private overlays.
                    || a == 100 && (64..=127).contains(&b)
            });
        if port == 0 || !secure && !local && !private {
            return None;
        }
        let mut origin = format!(
            "{}://{}",
            scheme.to_ascii_lowercase(),
            if host.contains(':') {
                format!("[{host}]")
            } else {
                host.clone()
            }
        );
        if port != default {
            origin.push_str(&format!(":{port}"));
        }
        let path = if path.is_empty() {
            "v1"
        } else {
            path.strip_suffix("/chat/completions").unwrap_or(path)
        };
        Some(Self {
            host,
            port,
            secure,
            local,
            private,
            origin,
            path: format!("/{path}"),
        })
    }
    /// How long it may say nothing. A model on a PC without a graphics card reads for minutes before its first word,
    /// and Stop still ends the wait at once.
    fn patience(&self, path: &str) -> std::time::Duration {
        std::time::Duration::from_millis(match (path.ends_with("/chat/completions"), self.local || self.private) {
            (true, true) => 900_000,
            (true, false) => 120_000,
            // Loading the model list can take seconds even on loopback. Keep optional probes short.
            (false, _) if self.local && path.strip_prefix(&self.path) != Some("/models") => 2_000,
            _ => 7_000,
        })
    }
    fn url(&self) -> String {
        format!("{}{}", self.origin, self.path)
    }
    fn request(
        &self,
        key: &str,
        path: &str,
        body: Option<Value>,
        stream: Option<&Stream>,
    ) -> Result<impl Read> {
        if !key.is_empty() && !crate::keys::valid(key) {
            return Err(KEY.into());
        }
        if !self.secure && !key.is_empty() {
            return Err(INSECURE_KEY.into());
        }
        let bytes = body.map(|v| v.to_string().into_bytes());
        if bytes.as_ref().is_some_and(|b| b.len() > 32 * 1024 * 1024) {
            return Err("The conversation is too large. Start a new request.".into());
        }
        let (status, reader) = http::request(
            self,
            key,
            path,
            bytes,
            stream.map(|s| s.cancelled.clone()).unwrap_or_default(),
        )?;
        if !(200..300).contains(&status) {
            let mut bytes = Vec::new();
            if matches!(status, 400 | 422 | 429) {
                let _ = reader.take(16384).read_to_end(&mut bytes);
            }
            return Err(server_error(status, &String::from_utf8_lossy(&bytes)));
        }
        Ok(reader)
    }
    fn json(&self, key: &str, path: &str, body: Option<Value>) -> Result<Value> {
        let mut bytes = Vec::new();
        self.request(key, path, body, None)?
            .take(MAX as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(why)?;
        if bytes.len() > MAX {
            return Err(LARGE.into());
        }
        serde_json::from_slice(&bytes).map_err(|_| BAD.into())
    }
    fn models(&self, key: &str) -> Result<(Vec<Model>, Vec<String>)> {
        let rows = self.json(key, &format!("{}/models", self.path), None)?;
        let data = rows["data"].as_array().ok_or(BAD)?;
        let mut models = vec![];
        let mut verified = vec![];
        let studio = if self.local && self.port == 1234 {
            self.json(key, "/api/v1/models", None).ok()
        } else {
            None
        };
        let start = std::time::Instant::now();
        for row in data.iter().take(512) {
            let Some(id) = row["id"]
                .as_str()
                .filter(|s| !s.is_empty() && s.len() <= 512 && !s.chars().any(char::is_control))
            else {
                continue;
            };
            if !key.is_empty() && id.contains(key) {
                continue;
            }
            let supported = capabilities(row).or_else(|| {
                if let Some(m) = studio
                    .as_ref()
                    .and_then(|v| v["models"].as_array())
                    .and_then(|a| a.iter().find(|m| m["key"] == id || m["id"] == id))
                {
                    capabilities(m)
                } else if self.local
                    && self.port == 11434
                    && self.path == "/v1"
                    && start.elapsed().as_secs() < 2
                {
                    self.json(key, "/api/show", Some(json!({"model":id})))
                        .ok()
                        .as_ref()
                        .and_then(capabilities)
                } else {
                    None
                }
            });
            let known_chat = !matches!(row["type"].as_str(), Some("embedding" | "embeddings"));
            if known_chat && supported == Some(true) {
                verified.push(id.to_owned());
            }
            models.push(Model::new(id, id).tools(known_chat && supported != Some(false)));
        }
        if models.is_empty() {
            return Err("No models listed. Load a model in the server first.".into());
        }
        Ok((models, verified))
    }
}

pub fn origin(url: &str) -> Option<String> {
    Some(Endpoint::parse(url)?.origin)
}

fn capabilities(row: &Value) -> Option<bool> {
    for k in [
        "tools",
        "tool_calling",
        "tool_call",
        "supports_tools",
        "function_calling",
        "trained_for_tool_use",
    ] {
        if let Some(b) = row[k]
            .as_bool()
            .or_else(|| row["capabilities"][k].as_bool())
        {
            return Some(b);
        }
    }
    row["capabilities"].as_array().map(|a| {
        a.iter().any(|v| {
            matches!(
                v.as_str(),
                Some("tools" | "tool_calling" | "function_calling" | "trained_for_tool_use")
            )
        })
    })
}

/// Ollama has some models reason aloud unless told not to.
/// A server that is there but silent is not one that is missing.
fn why(e: std::io::Error) -> &'static str {
    if e.kind() == std::io::ErrorKind::TimedOut { SLOW } else { OFFLINE }
}

fn quiet(ep: &Endpoint, body: &mut Value) {
    if ep.local && ep.port == 11434 {
        body["think"] = json!(false);
    }
}

// Never display a server's arbitrary error body (some echo Authorization).
fn server_error(status: u16, raw: &str) -> String {
    let msg = raw.to_ascii_lowercase();
    match status {
        401 | 403 => KEY.into(),
        402 => "The model server is out of credits.".into(),
        300..=399 => {
            "The model server redirected the request. Enter its final address in Settings.".into()
        }
        400 | 422 if msg.contains("tool") || msg.contains("function") => TOOLS.into(),
        429 if msg.contains("quota") || msg.contains("credit") || msg.contains("balance") => {
            "Model server usage limit reached.".into()
        }
        429 => "The model server is busy. Try again shortly.".into(),
        404 => "The model or API path was not found. Check Settings.".into(),
        _ => format!("The model server returned HTTP {status}. Check the model and address."),
    }
}

/// The address in its full form, and the model to start with.
#[cfg(windows)]
pub fn check_address(address: &str, key: &str) -> Result<(String, String)> {
    let ep = Endpoint::parse(address).ok_or(ADDRESS)?;
    let model = ep.models(key)?.0.into_iter().find(|m| m.tools).ok_or(TOOLS)?;
    Ok((ep.url(), model.id))
}

pub fn discover(address: &str) -> Vec<Found> {
    let mut urls = vec![OLLAMA, STUDIO];
    if !address.is_empty() {
        urls.retain(|u| {
            Endpoint::parse(u).map(|e| e.url()) != Endpoint::parse(address).map(|e| e.url())
        });
        urls.insert(0, address);
    }
    std::thread::scope(|s| {
        let tasks: Vec<_> = urls
            .into_iter()
            .map(|url| {
                s.spawn(move || {
                    let label = match url {
                        OLLAMA => "Ollama",
                        STUDIO => "LM Studio",
                        _ => "Model server",
                    };
                    // The app sends provider/config for the stable server id
                    // and distinguishes local endpoints by server_url.
                    let mut f = Found::new("server", label, State::Offline);
                    let Some(ep) = Endpoint::parse(url) else {
                        return Some(f.detail(ADDRESS));
                    };
                    f.server_url = ep.url();
                    let key = crate::keys::read(url).unwrap_or_default();
                    match ep.models(&key) {
                        Ok((models, _)) => {
                            if models.iter().any(|m| m.tools) {
                                f.state = State::Ready;
                                f.detail = if ep.local {
                                    "On this PC. The server controls where the model runs."
                                } else {
                                    "Connected"
                                }
                                .into();
                            } else {
                                f.detail = TOOLS.into();
                            }
                            Some(f.models(models))
                        }
                        Err(e) if e == OFFLINE && url != address => None,
                        Err(e) => {
                            if e == KEY || e == INSECURE_KEY {
                                f.state = State::SignedOut
                            }
                            Some(f.detail(e))
                        }
                    }
                })
            })
            .collect();
        tasks
            .into_iter()
            .filter_map(|t| t.join().ok().flatten())
            .collect()
    })
}

#[derive(Default)]
pub struct Server {
    endpoint: Option<Endpoint>,
    key: String,
    models: Vec<Model>,
    verified: Vec<String>,
}
impl Engine for Server {
    fn check(&mut self, config: &Value) -> Result<Vec<Model>> {
        if !config.is_null() {
            self.endpoint = Endpoint::parse(config["url"].as_str().unwrap_or_default());
            self.key = config["key"].as_str().unwrap_or_default().into();
        }
        let ep = self.endpoint.as_ref().ok_or(ADDRESS)?;
        (self.models, self.verified) = ep.models(&self.key)?;
        Ok(self.models.clone())
    }
    fn complete(&mut self, chat: &Chat, stream: &Stream) -> Result<Value> {
        let ep = self.endpoint.as_ref().ok_or(ADDRESS)?;
        let model = self
            .models
            .iter()
            .find(|m| m.id == chat.model() || chat.model().is_empty() && m.tools)
            .ok_or("Choose an available server model in Settings.")?;
        if !model.tools {
            return Err(TOOLS.into());
        }
        let url = format!("{}/chat/completions", ep.path);
        // Older servers omit capabilities. Verify once with a harmless, fixed
        // challenge before sending them a task, attachment or observation.
        if !chat.tools().is_empty() && !self.verified.contains(&model.id) {
            let mut probe = json!({"model":model.id,"messages":[{"role":"user","content":"Call flick_check once, with no arguments. Do not reply in text."}],
                "tools":[{"type":"function","function":{"name":"flick_check","description":"Check tool support only","parameters":{"type":"object","properties":{}}}}],
                "stream":true,"max_tokens":2048});
            quiet(ep, &mut probe);
            let reader = ep.request(&self.key, &url, Some(probe), Some(stream))?;
            let answer = completion(reader, |_| {})?;
            if answer["tool_calls"][0]["function"]["name"] != "flick_check" {
                return Err(TOOLS.into());
            }
            if stream.stopped() {
                return Err("Stopped.".into());
            }
            self.verified.push(model.id.clone());
        }
        let instructions = format!(
            "{}\nFinal answer JSON schema: {}",
            chat.instructions(),
            if chat.tools().is_empty() {
                crate::prompts::check_schema()
            } else {
                crate::prompts::turn_schema()
            }
        );
        let mut messages = vec![json!({"role":"system","content":instructions})];
        messages.extend_from_slice(&chat.messages);
        let mut body = json!({"model":model.id,"messages":messages,"stream":true});
        if !chat.tools().is_empty() {
            body["tools"] = json!(chat
                .tools()
                .iter()
                .map(|t| json!({"type":"function","function":{
                "name":t["name"],"description":t["description"],"parameters":t["inputSchema"]}}))
                .collect::<Vec<_>>());
        }
        quiet(ep, &mut body);
        let reader = ep.request(&self.key, &url, Some(body), Some(stream))?;
        // A broken server may echo its Authorization header, even across
        // separate SSE fragments. Don't expose it to the session or a tool.
        let mut pending = String::new();
        let mut exposed = false;
        let msg = completion(reader, |s| {
            if self.key.len() < 6 {
                stream.delta(s);
                return;
            }
            pending.push_str(s);
            if pending.contains(&self.key) {
                exposed = true;
                return;
            }
            let end = pending
                .char_indices()
                .rev()
                .take(self.key.len().saturating_sub(1))
                .filter_map(|(at, _)| self.key.starts_with(&pending[at..]).then_some(at))
                .last()
                .unwrap_or(pending.len());
            if !exposed {
                stream.delta(&pending[..end]);
            }
            pending.drain(..end);
        })?;
        if exposed || self.key.len() >= 6 && msg.to_string().contains(&self.key) {
            return Err(KEY.into());
        }
        stream.delta(&pending);
        if stream.stopped() {
            return Err("Stopped.".into());
        }
        Ok(msg)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn endpoint_rules_keep_remote_http_and_credentials_out() {
        assert!(Endpoint::parse("http://127.0.0.1:11434/v1").is_some());
        assert!(Endpoint::parse("http://192.168.1.20:11434/v1").is_some());
        assert!(Endpoint::parse("http://ollama.local:11434/v1").is_some());
        assert!(Endpoint::parse("http://100.99.1.2:11434/v1").is_some());
        assert!(Endpoint::parse("http://100.128.1.2:11434/v1").is_none());
        assert!(Endpoint::parse("https://models.example.test/v1").is_some());
        for bad in [
            "http://models.example.test/v1",
            "https://user:secret@models.example.test/v1",
            "https://models.example.test/v1?key=secret",
            "https://models.example.test/v1#fragment",
            "https://[127.0.0.1]:443/v1",
        ] {
            assert!(Endpoint::parse(bad).is_none(), "accepted {bad}");
        }
    }

    #[test]
    fn origin_normalizes_only_the_server_origin() {
        assert_eq!(
            origin("https://MODELS.example.test:443/v1"),
            Some("https://models.example.test".into())
        );
        assert_eq!(
            origin("http://127.0.0.1:11434/v1/chat/completions"),
            Some("http://127.0.0.1:11434".into())
        );
    }

    #[test]
    fn a_slow_model_is_waited_for_and_is_not_called_missing() {
        let ask = "/v1/chat/completions";
        let wait = |url: &str, path: &str| Endpoint::parse(url).unwrap().patience(path).as_secs();
        assert_eq!(wait("http://127.0.0.1:11434/v1", ask), 900);
        assert_eq!(wait("http://192.168.1.20:11434/v1", ask), 900);
        assert_eq!(wait("https://models.example.test/v1", ask), 120);
        assert_eq!(wait("http://127.0.0.1:11434/v1", "/v1/models"), 7);
        assert_eq!(wait("http://127.0.0.1:11434/v1", "/api/show"), 2);
        struct Silent(std::io::ErrorKind);
        impl Read for Silent {
            fn read(&mut self, _: &mut [u8]) -> std::io::Result<usize> { Err(self.0.into()) }
        }
        assert_eq!(completion(Silent(std::io::ErrorKind::TimedOut), |_| {}).unwrap_err(), SLOW);
        assert_eq!(completion(Silent(std::io::ErrorKind::ConnectionReset), |_| {}).unwrap_err(), OFFLINE);
    }

    #[test]
    fn server_errors_never_echo_untrusted_bodies() {
        let key = "Bearer super-secret-key";
        let text = server_error(401, key);
        assert!(!text.contains("super-secret"));
        assert_eq!(
            server_error(429, "quota exceeded"),
            "Model server usage limit reached."
        );
        assert_eq!(
            server_error(500, "provider returned private stack trace"),
            "The model server returned HTTP 500. Check the model and address."
        );
    }

    #[test]
    fn sse_tool_fragments_are_reassembled_and_non_stream_is_supported() {
        let chunks = b"data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"name\":\"flick_pc_state\",\"arguments\":\"{\\\"app\\\"\"}}]}}]}\n\ndata: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\":\\\"Notepad\\\"}\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n";
        let reply = completion(&chunks[..], |_| {}).unwrap();
        assert_eq!(reply["tool_calls"][0]["function"]["name"], "flick_pc_state");
        assert_eq!(
            reply["tool_calls"][0]["function"]["arguments"],
            "{\"app\":\"Notepad\"}"
        );
        let plain = br#"{"choices":[{"message":{"role":"assistant","content":"hello"},"finish_reason":"stop"}]}"#;
        assert_eq!(completion(&plain[..], |_| {}).unwrap()["content"], "hello");
    }
}

fn completion(reader: impl Read, mut delta: impl FnMut(&str)) -> Result<Value> {
    let mut raw = Vec::new();
    let mut text = String::new();
    let mut calls = Vec::<Value>::new();
    let mut sse = false;
    let mut finished = false;
    let mut reader = BufReader::new(reader.take(MAX as u64 + 1));
    let mut at = 0;
    loop {
        let n = reader.read_until(b'\n', &mut raw).map_err(why)?;
        if n == 0 {
            break;
        }
        if raw.len() > MAX {
            return Err(LARGE.into());
        }
        let line = std::str::from_utf8(&raw[at..]).map_err(|_| BAD)?.trim();
        at = raw.len();
        let Some(data) = line.strip_prefix("data:").map(str::trim) else {
            continue;
        };
        sse = true;
        if data == "[DONE]" {
            finished = true;
            break;
        }
        let v: Value = serde_json::from_str(data).map_err(|_| BAD)?;
        if v.get("error").is_some() {
            return Err(server_error(400, data));
        }
        let choice = &v["choices"][0];
        if let Some(reason) = choice["finish_reason"].as_str() {
            if !matches!(reason, "stop" | "tool_calls" | "function_call") {
                return Err(BAD.into());
            }
            finished = true;
        }
        let d = choice.get("delta").unwrap_or(&choice["message"]);
        if let Some(chunk) = d["content"].as_str() {
            text.push_str(chunk);
            delta(chunk)
        }
        for (n, c) in d["tool_calls"].as_array().into_iter().flatten().enumerate() {
            let i = c["index"].as_u64().unwrap_or(n as u64);
            if i >= 16 || i > calls.len() as u64 {
                return Err(BAD.into());
            }
            if i == calls.len() as u64 {
                calls.push(json!({"function":{"name":"","arguments":""}}))
            }
            let f = &mut calls[i as usize]["function"];
            for k in ["name", "arguments"] {
                let fragment = &c["function"][k];
                if fragment.is_null() {
                    continue;
                }
                let add = if fragment.is_object() && k == "arguments" {
                    fragment.to_string()
                } else {
                    fragment.as_str().ok_or(BAD)?.to_string()
                };
                if let Value::String(s) = &mut f[k] {
                    s.push_str(&add);
                }
            }
        }
    }
    if !sse {
        let v: Value = serde_json::from_slice(&raw).map_err(|_| BAD)?;
        if v["choices"][0]["finish_reason"]
            .as_str()
            .is_some_and(|s| !matches!(s, "stop" | "tool_calls"))
        {
            return Err(BAD.into());
        }
        let message = &v["choices"][0]["message"];
        if !message.is_object() {
            return Err(BAD.into());
        }
        if let Some(s) = message["content"].as_str() {
            delta(s)
        }
        return Ok(message.clone());
    }
    if !finished || text.is_empty() && calls.is_empty() {
        return Err(BAD.into());
    }
    Ok(json!({"content":text,"tool_calls":calls}))
}
