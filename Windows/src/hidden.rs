//! What stays on the PC whatever the request: keys and card numbers that happen to be on screen, and password managers.

use regex::{Captures, Regex};
use std::sync::OnceLock;

/// Text on its way to a model, with keys and card numbers covered. The first few characters stay, so they can be told apart.
pub fn covered(text: &str) -> String {
    static KEYS: OnceLock<Regex> = OnceLock::new();
    static CARDS: OnceLock<Regex> = OnceLock::new();
    let keys = KEYS.get_or_init(|| Regex::new(r"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)|\b(?:sk-[A-Za-z0-9_-]{20,}|[sr]k_(?:live|test)_[A-Za-z0-9]{16,}|gh[opsu]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|glpat-[A-Za-z0-9_-]{18,}|AKIA[0-9A-Z]{16}|AIza[A-Za-z0-9_-]{30,}|xox[abeoprs]-[A-Za-z0-9-]{10,}|hf_[A-Za-z0-9]{30,}|eyJ[A-Za-z0-9_-]{8,}\.eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,})").unwrap());
    let cards = CARDS.get_or_init(|| Regex::new(r"\b(?:[2-6]\d{3}([ -]?)\d{4}[ -]?\d{4}[ -]?\d{4}|3[47]\d{2}[ -]?\d{6}[ -]?\d{5})\b").unwrap());
    let text = keys.replace_all(text, |c: &Captures| format!("{}•••• (hidden key)", c[0].chars().take(4).collect::<String>()));
    cards.replace_all(&text, |c: &Captures| if adds_up(&c[0]) { format!("{}•••• (hidden card number)", &c[0][..4]) } else { c[0].to_string() }).into_owned()
}

/// The check every card number passes and nine in ten other numbers don't.
fn adds_up(number: &str) -> bool {
    number.chars().rev().filter_map(|c| c.to_digit(10)).enumerate().map(|(i, d)| if i % 2 == 0 { d } else if d > 4 { d * 2 - 9 } else { d * 2 }).sum::<u32>() % 10 == 0
}

/// A password manager. It can be opened and closed, but is never read or pictured.
pub fn keeps_passwords(exe: &str) -> bool {
    let name = exe.rsplit(['\\', '/']).next().unwrap_or("").to_lowercase();
    let name: String = name.trim_end_matches(".exe").chars().filter(|c| c.is_ascii_alphanumeric()).collect();
    ["1password", "bitwarden", "keepass", "dashlane", "lastpass", "nordpass", "protonpass", "keeperpassword", "enpass", "roboform"].iter().any(|n| name.starts_with(n))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_and_cards_are_covered_and_nothing_else_is() {
        // Put together here, so that no scanner takes them for real ones.
        let long = "aB3dE6gH9jK2mN5pQ8sT1vW4yZ7bC0eF3hJ6";
        for key in [format!("sk-{long}"), format!("ghp_{long}"), format!("AKIA{}", "Q".repeat(16)), format!("xoxb-{long}"), format!("eyJ{long}.eyJ{long}.{long}")] {
            let said = covered(&format!("e4 Edit \"Key\" = \"{key}\" (focused)"));
            assert!(!said.contains(&key[6..]) && said.starts_with("e4 Edit \"Key\" = \"") && said.ends_with("\" (focused)"), "{said}");
        }
        for card in ["4111 1111 1111 1111", "4111111111111111", "5500-0000-0000-0004", "3782 822463 10005"] {
            assert_eq!(covered(&format!("Card {card} ok")), format!("Card {}•••• (hidden card number) ok", &card[..4]));
        }
        for plain in ["Call +61 2 9999 9999 on 2026-12-31", "Order 4111 1111 1111 1112", "e12 Text \"skip-to-content\"", "task-manager-is-a-long-name-for-an-app", "https://example.com/a?id=1234567890123456", "ISBN 978-3-16-148410-0", ""] {
            assert_eq!(covered(plain), plain);
        }
        let file = "a\n-----BEGIN RSA PRIVATE KEY-----\nMIIE\nabc\n-----END RSA PRIVATE KEY-----\nb";
        assert_eq!(covered(file), "a\n----•••• (hidden key)\nb");
    }

    #[test]
    fn password_managers_are_known_by_their_program() {
        for exe in [r"C:\Users\a\AppData\Local\1Password\app\8\1Password.exe", "Bitwarden.exe", "KeePassXC.exe", "C:/x/Proton Pass.exe", "keeperpasswordmanager.exe"] { assert!(keeps_passwords(exe), "{exe}"); }
        for exe in ["notepad.exe", "msedge.exe", "", r"C:\1Password\notes.exe", "Passport.exe"] { assert!(!keeps_passwords(exe), "{exe}"); }
    }
}
