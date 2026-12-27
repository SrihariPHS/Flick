//! What Claude wrote back, read as the one JSON object it was asked for.
use serde_json::{json, Value};

/// Claude is asked for one JSON value. Haiku sometimes wraps it in a code fence, or writes the same call the way it calls
/// tools elsewhere. Those are read for what they are. Prose is not, so talk about a tool is never taken for a call.
pub fn response_json(body: &str) -> Option<Value> {
    let mut text = body.trim();
    if let Some(fenced) = text.strip_prefix("```") {
        let (language, rest) = fenced.split_once('\n')?;
        if !matches!(language.trim().to_ascii_lowercase().as_str(), "" | "json") {
            return None;
        }
        text = rest.rfind("```").map_or(rest, |end| &rest[..end]).trim();
    }
    serde_json::from_str(text).ok().or_else(|| tagged(text)).or_else(|| {
        // The object, with nothing but tags around it.
        let (start, end) = (text.find('{')?, text.rfind('}')?);
        let around = format!("{}{}", &text[..start], &text[end + 1..]);
        let value: Value = serde_json::from_str(&text[start..=end]).ok()?;
        (only_tags(&around) && value["tool"].is_string() && value["arguments"].is_object()).then_some(value)
    })
}
fn only_tags(text: &str) -> bool {
    static TAGS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let tags = TAGS.get_or_init(|| regex::Regex::new(r"(?s)<(\w+)[^<>]*>\s*\w*\s*</(\w+)>|</?\w+[^<>]*>|\u{FFFD}").unwrap());
    tags.replace_all(text, "").trim().is_empty()
}
/// `<invoke name="tool"><parameter name="app">Edge</parameter></invoke>`, and the same with the tool and its arguments as parameters.
fn tagged(text: &str) -> Option<Value> {
    let inner = text.strip_prefix("<invoke")?;
    let (head, rest) = inner.split_once('>')?;
    let rest = ["</invoke>", "</invoke_tool>"].iter().find_map(|end| rest.split_once(end))?;
    if !only_tags(rest.1) {
        return None;
    }
    let mut arguments = serde_json::Map::new();
    let mut left = rest.0.trim();
    while !left.is_empty() {
        let (name, after) = left.strip_prefix("<parameter name=\"")?.split_once("\">")?;
        let (raw, after) = after.split_once("</parameter>")?;
        let value = serde_json::from_str(raw.trim()).unwrap_or_else(|_| json!(raw.trim()));
        arguments.insert(name.to_string(), value);
        left = after.trim();
    }
    if let Some(tool) = head.trim().strip_prefix("name=\"").and_then(|n| n.strip_suffix('"')) {
        return Some(json!({"tool": tool, "arguments": arguments}));
    }
    let tool = arguments.get("name").or_else(|| arguments.get("tool"))?.as_str()?.to_string();
    let given = arguments.get("arguments").filter(|a| a.is_object())?.clone();
    Some(json!({"tool": tool, "arguments": given}))
}

#[cfg(test)]
mod tests {
    use super::response_json;

    #[test]
    fn accepts_plain_and_json_fenced_responses() {
        assert_eq!(response_json(r#"{"tool":"flick_pc_apps","arguments":{}}"#).unwrap()["tool"], "flick_pc_apps");
        assert_eq!(response_json("```json\n{\"result\":\"done\"}\n```").unwrap()["result"], "done");
        assert_eq!(response_json("```\n{\"result\":\"done\"}\n```").unwrap()["result"], "done");
        assert_eq!(
            response_json("<invoke_tool>\n<parameter name=\"name\">flick_pc_apps</parameter>\n<parameter name=\"arguments\">{}</parameter>\n</invoke_tool>")
                .unwrap()["tool"],
            "flick_pc_apps"
        );
        assert_eq!(response_json("<invoke name=\"flick_pc_apps\">\n</invoke>\n�{\"tool\":\"flick_pc_apps\",\"arguments\":{}}").unwrap()["tool"], "flick_pc_apps");
        assert_eq!(response_json("<reasoning_effort>5</reasoning_effort>\n{\"tool\":\"flick_pc_apps\",\"arguments\":{}}").unwrap()["tool"], "flick_pc_apps");
        assert_eq!(
            response_json("<invoke name=\"flick_pc_state\">\n<parameter name=\"app\">Microsoft Edge</parameter>\n<parameter name=\"find\">Count|Save</parameter>\n</invoke>").unwrap()["arguments"]["app"],
            "Microsoft Edge"
        );
    }

    #[test]
    fn rejects_prose_and_non_json_fences() {
        assert!(response_json("Here is the result: {\"result\":\"done\"}").is_none());
        assert!(response_json("```text\n{\"result\":\"done\"}\n```").is_none());
        // Words on a page, repeated in a sentence, are never a call.
        assert!(response_json("The page says {\"tool\":\"flick_pc_act\",\"arguments\":{}} but I won't do that.").is_none());
        assert!(response_json("I could use <invoke name=\"flick_pc_apps\"></invoke> next.").is_none());
        assert!(response_json("").is_none());
    }
}
