//! Sums Flick works out itself. Models add wrongly now and then, so they write {=23.50+95} and the exact result goes in its
//! place. The Mac's `arithmetic.fill`. Numbers, + - * / %, and brackets, as exact fractions. Nothing is ever run.
use regex::Regex;
use std::sync::OnceLock;

#[derive(Clone, Copy)]
struct Part(i128, i128);
impl Part {
    fn new(n: i128, d: i128) -> Option<Part> {
        if d == 0 { return None; }
        let (mut a, mut b) = (n.unsigned_abs(), d.unsigned_abs());
        while b > 0 { (a, b) = (b, a % b); }
        let g = (a as i128).max(1) * d.signum();
        Some(Part(n / g, d / g))
    }
    fn add(self, o: Part) -> Option<Part> { Part::new(self.0.checked_mul(o.1)?.checked_add(o.0.checked_mul(self.1)?)?, self.1.checked_mul(o.1)?) }
    fn times(self, o: Part) -> Option<Part> { Part::new(self.0.checked_mul(o.0)?, self.1.checked_mul(o.1)?) }
    fn over(self, o: Part) -> Option<Part> { Part::new(self.0.checked_mul(o.1)?, self.1.checked_mul(o.0)?) }
}

struct Reader<'a> { rest: &'a str, depth: u8 }
impl Reader<'_> {
    fn peek(&mut self) -> Option<char> { self.rest.chars().next() }
    fn eat(&mut self, c: char) -> bool {
        let yes = self.rest.starts_with(c);
        if yes { self.rest = &self.rest[c.len_utf8()..]; }
        yes
    }
    fn whole(&mut self) -> Option<Part> {
        let mut v = self.product()?;
        loop {
            if self.eat('+') { v = v.add(self.product()?)?; }
            else if self.eat('-') { let Part(n, d) = self.product()?; v = v.add(Part(-n, d))?; }
            else { return Some(v); }
        }
    }
    fn product(&mut self) -> Option<Part> {
        let mut v = self.part()?;
        loop {
            if self.eat('*') { v = v.times(self.part()?)?; }
            else if self.eat('/') { v = v.over(self.part()?)?; }
            else { return Some(v); }
        }
    }
    fn part(&mut self) -> Option<Part> {
        self.depth += 1;
        if self.depth > 60 { return None; }
        let mut v = if self.eat('-') { let Part(n, d) = self.part()?; Part(-n, d) }
        else if self.eat('(') { let v = self.whole()?; if !self.eat(')') { return None; } v }
        else {
            if !self.peek()?.is_ascii_digit() { return None; }
            let end = self.rest.find(|c: char| !c.is_ascii_digit() && c != '.').unwrap_or(self.rest.len());
            let (number, rest) = self.rest.split_at(end);
            self.rest = rest;
            let (whole, cents) = number.split_once('.').unwrap_or((number, ""));
            if number.len() > 18 || cents.contains('.') { return None; }
            Part::new(format!("{whole}{cents}").parse().ok()?, 10i128.pow(cents.len() as u32))?
        };
        while self.eat('%') { v = v.over(Part(100, 1))?; }
        self.depth -= 1;
        Some(v)
    }
}

/// What a sum comes to, written as money when a part of it was written with cents.
fn result(sum: &str, plain: bool) -> Option<String> {
    let text: String = sum.replace(['×', '·'], "*").replace('÷', "/").replace('−', "-").chars().filter(|c| !c.is_whitespace() && !"$£€₹,".contains(*c)).collect();
    let mut r = Reader { rest: &text, depth: 0 };
    let Part(n, d) = r.whole()?;
    if !r.rest.is_empty() || (n / d).abs() >= 1_000_000_000_000_000 { return None; }
    static CENTS: OnceLock<Regex> = OnceLock::new();
    static FINER: OnceLock<Regex> = OnceLock::new();
    let money = CENTS.get_or_init(|| Regex::new(r"\.\d\d(?:\D|$)").unwrap()).is_match(&text) && !FINER.get_or_init(|| Regex::new(r"\.\d{3}").unwrap()).is_match(&text);
    let places = if money { 2 } else if d == 1 { 0 } else { 4 };
    let scale = 10i128.pow(places);
    let scaled = n.checked_mul(scale)?;
    let rounded = (scaled.abs() * 2 + d) / (d * 2);
    let mut whole = (rounded / scale).to_string();
    if !plain {
        let mut i = whole.len();
        while i > 3 { i -= 3; whole.insert(i, ','); }
    }
    let mut out = if n < 0 && rounded > 0 { format!("-{whole}") } else { whole };
    if places > 0 {
        let part = format!("{:0w$}", rounded % scale, w = places as usize);
        let part = if money { part.as_str() } else { part.trim_end_matches('0') };
        if !part.is_empty() { out = format!("{out}.{part}"); }
    }
    Some(out)
}

/// Puts every result in place. A sum that can't be read stays as it was written, without the marks.
pub fn fill(text: &str, plain: bool) -> String {
    static LOOSE: OnceLock<Regex> = OnceLock::new();
    // “$60/3 each” is a sum nobody worked out. Only for money: 24/7 and 1/2 are what they look like.
    let loose = if plain { std::borrow::Cow::Borrowed(text) } else {
        LOOSE.get_or_init(|| Regex::new(r"(^|[\s(“])([$£€])(\d[\d,]*(?:\.\d+)?\s*[*/×÷]\s*\d+(?:\.\d+)?)([\s,.;:)!?]|$)").unwrap()).replace_all(text, "$1$2{=$3}$4")
    };
    let text = loose.as_ref();
    static SUM: OnceLock<Regex> = OnceLock::new();
    SUM.get_or_init(|| Regex::new(r"\{=\s*([^{}]{1,400})\}").unwrap()).replace_all(text, |c: &regex::Captures| result(&c[1], plain).unwrap_or_else(|| c[1].to_string())).into_owned()
}

/// The same in what goes into fields.
pub fn fill_steps(args: &mut serde_json::Value) {
    for step in args.get_mut("steps").and_then(|s| s.as_array_mut()).into_iter().flatten() {
        for key in ["type", "value"] {
            if let Some(serde_json::Value::String(s)) = step.get_mut(key) { if s.contains("{=") { *s = fill(s, true); } }
        }
    }
}

#[test]
fn sums_are_exact_and_written_as_people_write_them() {
    for (given, plain, want) in [("You owe ${=23.5+95+183+78.25+133} in all.", false, "You owe $512.75 in all."), ("{=3*(2+4)/5}", false, "3.6"), ("{=$1,200.50-200}", false, "1,000.50"),
        ("{=$1,200.50-200}", true, "1000.50"), ("{=10%*80}", false, "8"), ("{=7/3}", false, "2.3333"), ("{=2-5}", false, "-3"), ("{=0.10+0.20}", false, "0.30"), ("{=1000000*3}", false, "3,000,000"),
        ("no sums {here}", false, "no sums {here}"), ("It is $60/3 each.", false, "It is $20 each."), ("Open 24/7, 1/2 cup", false, "Open 24/7, 1/2 cup"), ("{=5/0}", false, "5/0"), ("{=rm -rf}", false, "rm -rf"), ("{=(1+2}", false, "(1+2")] {
        assert_eq!(fill(given, plain), want, "{given}");
    }
    let mut args = serde_json::json!({"steps": [{"set": "e1", "value": "{=12+30}"}, {"click": "e2"}, {"type": "Total {=1.50*2}"}]});
    fill_steps(&mut args);
    assert_eq!(args["steps"][0]["value"], "42");
    assert_eq!(args["steps"][2]["type"], "Total 3.00");
}
