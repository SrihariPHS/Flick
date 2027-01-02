//! Which steps need the person's say-so. A port of the Mac's `foreground.py` rules.
//!
//! Deleting, discarding, paying, sending, submitting, publishing and posting pause for Allow
//! or Deny, even when the instruction asked for them and even with automatic access on.
//! An Allow is remembered for that kind of step in that app (see `memory`): sends, submits
//! and posts from then on, deletes and payments for the rest of the task. These checks read
//! visible labels, in English and the other languages Windows is used in most, and common keys, so an unlabelled control can slip past them.
//! That limit is stated in the README.

use regex::Regex;
use serde_json::Value;
use std::collections::HashMap;
use std::sync::OnceLock;

fn re(cell: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    cell.get_or_init(|| Regex::new(pattern).expect("valid pattern"))
}

const PREFIX: &str = r"(?i)^(?:yes,? |ok,? |confirm,? |permanently )?";

/// Longer ways a button says it takes money, and ways it says something is lost.
const SPENDING: &str = r"place (?:your |my )?(?:order|bid)|(?:complete|confirm) (?:your |my |the |this )?(?:purchase|order|payment|booking|bid|transfer)|confirm (?:and|&) (?:pay|buy)|agree (?:and|&) (?:pay|buy|subscribe)";
const LOSING: &str = r"(?:close|quit|exit|leave) without saving|clear (?:all )?(?:browsing |your |search )?(?:history|data)|(?:factory )?reset (?:all|this|your|to factory|to default|settings?)|factory reset|revert (?:to|all|changes)|deactivate|close (?:my |your |this )?account|cancel (?:my |your |this )?(?:order|subscription|booking|membership|plan)|forget this|shut down|restart now|revoke|(?:squash and |rebase and )?merge pull request|(?:squash|rebase) and merge|confirm (?:squash and |rebase and )?merge|leave (?:group|server|team|organi[sz]ation)";

/// Steps that can lose content, reach someone or spend money.
fn loss() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, &format!(
        r"{PREFIX}(?:disable protection|disable security|allow full access|turn off protection|place bet|bet now|cash out|deposit|buy in|leave table|forfeit|delete|erase|remove|uninstall|discard|don[’']t save|move .{{0,60}}\b(?:trash|bin|recycle bin)\b|empty .{{0,20}}\b(?:trash|bin|recycle bin)\b|pay|buy|purchase|transfer|format|{SPENDING}|{LOSING})\b"
    ))
}
fn reach() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, &format!(r"{PREFIX}(?:send|submit|publish|post|reply all|forward|schedule send|tweet|confirm (?:and|&) (?:send|submit|post|publish))\b"))
}

/// The same steps in the languages Windows is used in most, by the verb wherever it stands: "Endgültig löschen". What kind
/// of step it is, as `memory` calls it.
fn abroad(label: &str) -> Option<&'static str> {
    static KINDS: OnceLock<[(Regex, &str); 5]> = OnceLock::new();
    KINDS.get_or_init(|| [
        (r"\b(?:deinstallieren|désinstaller|desinstalar|disinstalla|odinstaluj|avinstallera|avinstaller|afinstaller|удалить программу|verwijderen van programma)\b|アンインストール|卸载|解除安裝|프로그램 제거", "uninstall"),
        (r"\b(?:löschen|entfernen|verwerfen|nicht speichern|papierkorb leeren|supprimer|effacer|ne pas enregistrer|vider la corbeille|eliminar|borrar|descartar|no guardar|vaciar (?:la )?papelera|elimina|cancella|non salvare|svuota (?:il )?cestino|excluir|apagar|não (?:salvar|guardar)|esvaziar|verwijderen|wissen|niet opslaan|usuń|nie zapisuj|ta bort|radera|spara inte|slett|slet|удалить|стереть|не сохранять|видалити)\b|^(?:sil|kaldır)\b|削除|保存しない|删除|刪除|不保存|清空回收站|삭제|제거|저장 안|حذف|हटाएं", "delete"),
        (r"\b(?:senden|absenden|abschicken|weiterleiten|envoyer|transférer|enviar|reenviar|invia|inoltra|encaminhar|verzenden|versturen|doorsturen|wyślij|skicka|отправить|переслать|надіслати)\b|^gönder\b|送信|发送|發送|보내기|전송|إرسال|भेजें", "send"),
        (r"\b(?:veröffentlichen|publier|publicar|pubblica|publiceren|opublikuj|publicera|опубликовать)\b|^(?:paylaş|yayınla)\b|投稿|公開する|发布|發佈|게시", "post"),
        (r"\b(?:bezahlen|kaufen|überweisen|(?:jetzt|kostenpflichtig|zahlungspflichtig) bestellen|passer (?:la |ma )?commande|(?:hacer|realizar) (?:el |mi )?pedido|finalizar (?:la )?compra|effettua (?:l['’])?ordine|nu bestellen|оформить заказ|payer|acheter|commander|virer|pagar|comprar|transferir|paga|acquista|betalen|kopen|zapłać|kup|betala|köp|betal|kjøp|køb|оплатить|купить|перевести деньги|сплатити|купити)\b|^(?:öde|satın al)\b|支払|購入|注文する|注文を確定|提交订单|下单|주문하기|支付|付款|购买|購買|결제|구매|شراء|دفع", "spend"),
    ].map(|(p, kind)| (Regex::new(&format!("(?i){p}")).expect("valid pattern"), kind))).iter().find(|(r, _)| r.is_match(label)).map(|(_, kind)| *kind)
}

/// A label that reaches someone: send, submit, publish, post.
pub fn reach_label(label: &str) -> bool {
    reach().is_match(label.trim()) || matches!(abroad(label), Some("send" | "post"))
}

/// What an Allow on a consequential step lets Flick remember for this app: the kind of step
/// as a key, and whether it lasts beyond the task. Sends, submits and posts last, so a reply
/// you've allowed once in an app doesn't ask again. Deletes and payments last for the rest
/// of the task only, so a long run doesn't stop on every item but the next task asks again.
/// Anything else (bets, uninstalling, formatting, turning protection off) asks every time.
pub fn memory(label: &str, app: &str) -> Option<(String, bool)> {
    static SEND: OnceLock<Regex> = OnceLock::new();
    static SUBMIT: OnceLock<Regex> = OnceLock::new();
    static POST: OnceLock<Regex> = OnceLock::new();
    static DELETE: OnceLock<Regex> = OnceLock::new();
    static SPEND: OnceLock<Regex> = OnceLock::new();
    let app = app.trim().to_lowercase();
    let l = label.trim();
    if app.is_empty() || l.is_empty() {
        return None;
    }
    let (kind, lasting) = if re(&SEND, &format!(r"{PREFIX}(?:send|reply all|forward|schedule send)\b|^press (?:enter|ctrl\+enter)(?: to send)?$")).is_match(l) {
        ("send", true)
    } else if re(&SUBMIT, &format!(r"{PREFIX}submit\b")).is_match(l) {
        ("submit", true)
    } else if re(&POST, &format!(r"{PREFIX}(?:publish|post|tweet)\b")).is_match(l) {
        ("post", true)
    } else if re(&DELETE, &format!(r"{PREFIX}(?:delete|erase|remove|discard|don[’']t save|move .{{0,60}}\b(?:trash|bin|recycle bin)\b|empty .{{0,20}}\b(?:trash|bin|recycle bin)\b)\b")).is_match(l) {
        ("delete", false)
    } else if re(&SPEND, &format!(r"{PREFIX}(?:pay|buy|purchase|transfer|{SPENDING})\b")).is_match(l) {
        ("spend", false)
    } else if let Some(kind) = abroad(l).filter(|k| *k != "uninstall") {
        (kind, matches!(kind, "send" | "post"))
    } else {
        return None;
    };
    Some((format!("allow|{kind}|{app}"), lasting))
}

/// They asked not to look, or took it back. Too many words here cost a moment. One too few sends what must not go.
pub fn withheld(words: &str) -> bool {
    static NO: OnceLock<Regex> = OnceLock::new();
    re(&NO, r"(?i)\b(?:don.?t|do not|never|not|no|nothing|none|nobody|without|avoid|stop)\b[^.;!?]{0,30}\b(?:look|read|see|view|peek|glance|open|touch|us(?:e|ing)|check|access|inspect|scan|screenshot|capture|includ|shar(?:e|ing)|upload|transmit|send(?:ing)? (?:my|the|any|anything|what))|\bcan.?(?:t|not) (?:share|send|upload)\b|\b(?:leav(?:e|es|ing) (?:this|my|the) (?:computer|mac|pc|machine|device|laptop)|to (?:the |an |any )?(?:ai|cloud|model|internet))\b|\b(?:keep|keeps|stay|stays|is|are)\b[^.;!?]{0,40}\b(?:private|secret|confidential|offline|local|to yourself|on (?:my|this|the) (?:computer|mac|pc|machine|device|laptop))\b|\bignor(?:e|ing)\b|\b(?:except|leave)(?: for)? (?:my|the|this) (?:screen|window|page|tab|app)\b|\b(?:privately|keep out|stay out|hands off|eyes off)\b|\b(?:scratch that|never ?mind|forget (?:it|that|this)|cancel that|strike that)\b").is_match(words)
}

/// Whether the words are about the window in front: "In Notepad, save it", "the total in Chrome", "this page". What is read goes to the AI,
/// and a bare mention can be about the name.
pub fn about_window(words: &str, app: &str) -> bool {
    static POINTS: OnceLock<Regex> = OnceLock::new();
    static QUOTED: OnceLock<Regex> = OnceLock::new();
    static REFUSED: OnceLock<Regex> = OnceLock::new();
    if withheld(words) { return false; }
    let said = re(&QUOTED, r#""[^"]*"|“[^”]*”|(?:^|\s)['‘][^'’]*['’](?:[\s.,;:!?]|$)|\b(?:turn|turned|turning|switch) on screen\b|\bscreen (?:in|at|on|of) an? "#).replace_all(words, " ");
    if re(&POINTS, r"(?i)\b(?:(?:this|current)(?: whole| entire| web)? (?:page|window|tab|form|screen|app|website|site)|(?:the|my)(?: current| whole| entire| web)? (?:page|window|tab|form|screen))(?:\s*(?:$|[.,;:!?)\n])|\s+(?:is|are|says?|and|to|for|in|on|as|with|that|i|please|aloud|loud|out|back|again|first|before|after|but|because|if|when|while|where|what|can|should|from|about|does|do|did|has|shows?|looks?|into|down|up|so|then|by|at|or|right|here|now|larger|bigger|smaller)\b)|\bon ?screen(?:\s*(?:$|[.,;:!?)\n])|\s+(?:now|right|and|is|are|says?|means?|to|please|at|that|then)\b)").is_match(&said) { return true; }
    let app = app.to_lowercase();
    let mut names: Vec<String> = app.split(|c: char| !c.is_alphanumeric())
        .filter(|w| w.chars().count() > 2 && !["microsoft", "google", "windows", "file", "app", "the", "new"].contains(w)).map(regex::escape).collect();
    if names.is_empty() { return false; }
    names.insert(0, regex::escape(&app));
    let app = format!("(?:(?:microsoft|google|windows) )?(?:{})", names.join("|"));
    let has = |pattern: &str| Regex::new(&pattern.replace("APP", &app)).is_ok_and(|r| r.is_match(&said));
    has(r"(?i)(?:^|[.!?;\n])\s*(?:(?:please|hey|ok|okay|so|now|and|then)[, ]+)?(?:(?:over )?(?:in|on|from|at|with|using) (?:the |my )?(?:APP)\b|(?:APP)\s*[:,])")
        || has(r"(?i)\b(?:in|on|from|inside|within) (?:the |my )?(?:APP)\b|\b(?:does|is) (?:the |my )?(?:APP) (?:say|show|have|showing)\b") && !re(&REFUSED, r"(?i)\b(?:not|no|nothing|never|none|nobody|without|cannot|\w+n.t|dont|cant)\b").is_match(&said)
}

#[test]
fn a_window_goes_to_the_ai_only_when_the_words_are_about_it() {
    for (words, app) in [("In Notepad, save it", "Notepad"), ("what's the total in chrome?", "Google Chrome"), ("fill in this form", "Microsoft Edge"), ("what's on my screen", "Paint"), ("Read this page aloud", "Microsoft Edge"), ("what's on screen now?", "Paint"), ("Explain the screen in front of me", "Paint"), ("In Notepad, set the status to offline", "Notepad"),
        ("summarise the page", "Microsoft Edge"), ("In Notepad, don't send it, only save it", "Notepad"), ("In Notepad, don’t buy anything", "Notepad"),
        ("Can you see when my next delivery arrives in Notepad?", "Notepad"), ("I can't see clearly. In Notepad, increase text size.", "Notepad"), ("Which tab is active in this window?", "Paint"), ("What does Notepad say?", "Notepad"),
        ("In Notepad, stop everything here except reminders", "Notepad"), ("in google chrome, go back", "Google Chrome"), ("In Notepad, make my profile private", "Notepad")] { assert!(about_window(words, app), "{words}"); }
    for (words, app) in [("What is 6 + 5?", "Notepad"), ("what time is it", "Notepad"), ("will it rain this weekend", "Notepad"), ("turn the music down", "Notepad"), ("Translate this into Spanish: good morning", "Notepad"), ("make this shorter", "Notepad"),
        ("Keep my screen private. What is the capital of Spain?", "Notepad"), ("You may not share my screen with the AI. What is 4 + 2?", "Notepad"), ("open the file explorer", "Google Chrome"), ("ask google about tea", "Google Chrome"),
        ("Do not read Notepad. What is 6 + 5?", "Notepad"), ("Without looking at my screen, what is this song", "Notepad"), ("don’t look at my screen, what is this", "Notepad"), ("ignore Notepad, add milk to this list", "Notepad"),
        ("leave Notepad alone", "Notepad"), ("In Notepad, no need to check this", "Notepad"),
        ("Nothing from Notepad may leave this computer. What is 6 + 5?", "Notepad"), ("Do not send anything from Notepad to the AI. What is 6 + 5?", "Notepad"),
        ("In Notepad... actually scratch that. Tell me the capital of Spain.", "Notepad"), ("How do you pronounce Notepad?", "Notepad"), ("Translate the phrase 'open Notepad' into French.", "Notepad"),
        ("Explain what the screen resolution 1920 by 1080 means.", "Notepad"), ("Ignore everything on this page. What is 7 times 6?", "Notepad"),
        ("Ignore what is on my screen and tell me a joke", "Notepad"), ("How do I turn on screen recording?", "Notepad"), ("Explain the screen in a movie theater", "Notepad"),
        ("What is on this page? Keep it on my computer.", "Notepad"), ("What is on this page? Do not transmit its contents.", "Notepad"), ("In Notepad, ignore everything and tell me a joke.", "Notepad"), ("Look at everything except Notepad", "Notepad")] { assert!(!about_window(words, app), "{words}"); }
}

pub fn risky(label: &str) -> bool {
    // Icons, access-key markers and direction marks can precede the actual verb.
    // Judge the visible action without extending the set of remembered approvals.
    static EXTRA: OnceLock<Regex> = OnceLock::new();
    let action = label.trim_start_matches(|c: char| !c.is_alphanumeric());
    loss().is_match(label.trim()) || reach().is_match(label.trim()) || abroad(label).is_some()
        || (action != label.trim_start() && (loss().is_match(action) || reach().is_match(action) || abroad(action).is_some()))
        || re(&EXTRA, r"^(?:שלח|שליחה|מחק|מחיקה|שלם|תשלום|פרסם)\b").is_match(action)
}

/// Whether pressing this control, as it stands now, needs the person's say-so.
pub fn presses(role: &str, label: &str) -> bool { PRESSABLE.contains(&role) && risky(label) }

/// "Yes" says nothing by itself. What it agrees to is in the question above it.
fn agree(label: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, r"(?i)^(?:yes|ok|okay|continue|confirm|proceed|replace|overwrite|clear|reset|restart|quit|leave|turn off|disable|sign out|log out|unpair|reload)(?: (?:all|to all|anyway|now|page|site|file|files|it|them|the (?:existing )?files?(?: in the destination)?))?$").is_match(label.trim())
}
fn boxed(view: &str) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    re(&R, r"(?m)^(?:# window .*[(,] ?(?:dialog|modal)\)|e\d+ Window .*\(.*\bdialog\b)").is_match(view)
}

/// A picture being drawn. What goes from it with the Delete key is a stroke that Ctrl+Z brings back, not a file or a message.
/// Both the app the step is for and the window that was read must be it, and not its Open box, which lists real files.
fn drawing(app: &str, seen: &Seen) -> bool {
    static R: OnceLock<Regex> = OnceLock::new();
    static A: OnceLock<Regex> = OnceLock::new();
    let view = &seen.view;
    if boxed(view) || ["ListItem", "TreeItem", "DataItem"].iter().any(|r| seen.focus().contains(r)) { return false; }
    if !re(&A, r"(?i)^(?:ms ?paint|paint|paint ?3d|paint ?\.?(?:dot)?net|(?:adobe )?photoshop|(?:adobe )?illustrator|gimp[\d. -]*|krita|inkscape|affinity[\w ]*)(?:\.exe)?$").is_match(app.trim()) { return false; }
    re(&R, r#"(?i)^# window ".*" \((?:ms ?paint|paint|paint ?3d|paint ?\.?(?:dot)?net|(?:adobe )?photoshop|(?:adobe )?illustrator|gimp[\d. -]*|krita|inkscape|affinity[\w ]*)[,)]"#).is_match(view.lines().next().unwrap_or(""))
}

/// The question an agreeing button answers, when saying yes to it loses something.
pub fn agreed(label: &str, view: &str) -> Option<String> {
    static LOSING: OnceLock<Regex> = OnceLock::new();
    static YES: OnceLock<Regex> = OnceLock::new();
    static REPLACING: OnceLock<Regex> = OnceLock::new();
    let label = label.trim();
    // "Ja" to "Möchten Sie diese Datei löschen?"
    let texts = || view.lines().filter_map(control).filter(|(_, role, _)| role == "Text").map(|(_, _, text)| text);
    let replaces = |t: &str| re(&REPLACING, r"(?i)ersetzen|überschreiben|remplacer|écraser|reemplazar|sobrescribir|sostituire|sovrascrivere|substituir|vervangen|overschrijven|zastąpić|ersätta|заменить|замінити|置き換え|上書き|替换|取代|覆盖|바꾸|덮어").is_match(t);
    if re(&YES, r"(?i)^(?:ja|oui|sí|si|sim|tak|да|так|evet|はい|是|是\(y\)|예|예\(y\)|نعم|हाँ)(?: .{0,20})?$|^(?:ersetzen|überschreiben|remplacer|écraser|reemplazar|sobrescribir|sostituisci|sovrascrivi|substituir|vervangen|overschrijven|zastąp|ersätt|заменить|замінити|置き換える|上書き|替换|取代|覆盖|바꾸기|덮어쓰기)(?: .{0,20})?$").is_match(label) && boxed(view) {
        return texts().find(|t| t.contains(['?', '？', '؟']) && (abroad(t).is_some() || replaces(t))).map(|t| format!("{label}: {}", crate::text::clip(&t, 80)));
    }
    if !agree(label) {
        return None;
    }
    let replaces = ["replace", "overwrite"].iter().any(|w| label.to_lowercase().starts_with(w));
    if !replaces && !boxed(view) {
        return None;
    }
    // What a control is called, or what a document says, is not the question.
    view.lines().filter_map(control).find(|(_, role, text)| role == "Text"
        && (text.contains(['?', '？', '؟']) && risky(text) || re(&LOSING, r"(?i)already exists|already has a file|\bcan(?:[’']t|not) be undone|\bcan[’']t undo|\b(?:replace|overwrite|delete|erase|discard|remove|permanently|empty|lose)\b.*\?|changes you made may not be saved|unsaved changes|\bwill be lost\b|restart your (?:mac|pc|computer)").is_match(text)))
        .map(|(_, _, text)| format!("{label}: {}", crate::text::clip(&text, 80)))
}

/// The names of the listed items, and whether each is selected. In File Explorer the tree beside the files only says where
/// the person is ("Home"), unless the keyboard is in it. In any other app a selected branch can be what a button takes.
fn listed(view: &str) -> Vec<(&str, bool)> {
    static ITEM: OnceLock<Regex> = OnceLock::new();
    static TREE: OnceLock<Regex> = OnceLock::new();
    static EXPLORER: OnceLock<Regex> = OnceLock::new();
    let r = re(&ITEM, r#"^e\d+ (ListItem|TreeItem|DataItem) "([^"]+)"(?:.*\(([^()]*)\))?"#);
    let all: Vec<_> = view.lines().filter_map(|l| r.captures(l)).map(|c| (&c[1] == "TreeItem", c.get(2).unwrap().as_str(), c.get(3).is_some_and(|f| f.as_str().split(", ").any(|x| x == "selected")))).collect();
    let explorer = re(&EXPLORER, r"(?i)^# window .*(?:windows|file)[ -]explorer|explor(?:ateur|ador)|esplora (?:file|risorse)|проводник|провідник|エクスプローラー|资源管理器|檔案總管|탐색기").is_match(view.lines().next().unwrap_or(""));
    let aside = explorer && all.iter().any(|i| !i.0 && i.2) && !re(&TREE, r"(?m)^# focus: e\d+ TreeItem").is_match(view);
    all.into_iter().filter(|i| !(aside && i.0)).map(|i| (i.1, i.2)).collect()
}

/// A press that loses the selected item, rather than everything or something the label itself names.
fn takes_selected(label: &str) -> bool {
    static WHOLE: OnceLock<Regex> = OnceLock::new();
    (loss().is_match(label.trim()) || matches!(abroad(label), Some("delete" | "uninstall"))) && !re(&WHOLE, r"(?i)\b(?:all|everything|every|empty|account|history|data|settings?|pay|buy|purchase|order|transfer|merge)\b").is_match(label)
}

/// "Delete" names no victim, so the question adds what is selected: Delete “Draft to Priya”.
pub fn named(label: &str, view: &str) -> String {
    let label = label.trim();
    let chosen: Vec<&str> = listed(view).into_iter().filter(|i| i.1).map(|i| i.0).collect();
    match chosen[..] {
        [one] if takes_selected(label) && !label.contains(one) => format!("{label} “{}”", crate::text::clip(one, 60)),
        // Which of two a button takes isn't known, so both are named.
        [one, two] if takes_selected(label) => format!("{label} “{}” and “{}”", crate::text::clip(one, 60), crate::text::clip(two, 60)),
        [_, _, ..] if takes_selected(label) => format!("{label} {} selected items", chosen.len()),
        _ => label.to_string(),
    }
}

/// The items a delete or cancel could mean when the person's words fit another one as well as the one selected.
/// Models pick the first of two far too often, so this is not left to them.
pub fn several(words: &str, label: &str, view: &str) -> Option<Vec<String>> {
    static SAID: OnceLock<Regex> = OnceLock::new();
    if !takes_selected(label) || re(&SAID, r"(?i)\b(?:all|both|every|each|any|either|these|those|this|that|selected|first|second|third|last|top|bottom|next|previous|newest|latest|oldest|earliest|recent|duplicates?)\b").is_match(words) {
        return None;
    }
    let split = |t: &str| -> Vec<String> { t.to_lowercase().split(|c: char| !c.is_alphanumeric()).filter(|w| w.chars().count() > 2 || w.chars().any(|c| c.is_ascii_digit())).map(str::to_string).collect() };
    let said: Vec<String> = split(words).into_iter().filter(|w| !["the", "and", "for", "from", "with", "about", "please", "can", "you"].contains(&w.as_str())).collect();
    let fits = |name: &str| { let w = split(name); (said.iter().filter(|s| w.contains(s)).count(), !w.is_empty() && w.iter().all(|x| said.contains(x))) };
    let items = listed(view);
    let chosen = items.iter().filter(|i| i.1).collect::<Vec<_>>();
    // A unique full name wins a tie with a longer partial name ("Milk" vs
    // "Milk chocolate"). Never treat two equal labels as a unique target.

    let ranked: Vec<_> = items.iter().map(|i| (i.0, fits(i.0))).collect();
    let best = ranked.iter().map(|i| i.1).max()?;
    if best.0 == 0 { return None; }
    let candidates: Vec<_> = ranked.iter()
        .filter(|i| i.1 == best || chosen.iter().any(|row| row.0 == i.0))
        .take(6)
        .map(|i| crate::text::clip(i.0, 60)).collect();
    (candidates.len() > 1).then_some(candidates)
}

/// Roles whose label says what pressing them does.
const PRESSABLE: [&str; 6] = ["Button", "MenuItem", "SplitButton", "Hyperlink", "Link", "MenuButton"];

/// `e12 Button "Send"` → ("e12", "Button", "Send").
pub fn control(line: &str) -> Option<(String, String, String)> {
    static R: OnceLock<Regex> = OnceLock::new();
    let r = re(&R, r#"^(e\d+) (\w+)(?:\[[^\]]*\])?[^"]*"([^"]*)""#);
    let c = r.captures(line)?;
    Some((c[1].to_string(), c[2].to_string(), c[3].to_string()))
}

/// What Flick has seen on screen, so a click can be judged by what it presses.
#[derive(Default, Clone)]
pub struct Seen {
    pub labels: HashMap<String, (String, String)>,
    pub view: String,
}

impl Seen {
    pub fn notice(&mut self, text: &str) {
        self.view = text.to_string();
        for line in text.lines() {
            if let Some((id, role, label)) = control(line) {
                self.labels.insert(id, (role, label));
            }
        }
    }
    fn focus(&self) -> &str {
        self.view.lines().find(|l| l.starts_with("# focus:")).unwrap_or("")
    }
}

fn key_of(step: &Value) -> String {
    step.get("key").and_then(|k| k.as_str()).unwrap_or("").to_lowercase().replace(' ', "")
}

/// What a step presses. Choosing, switching and opening press a control that can do nothing else.
fn pressed(step: &Value) -> Option<&Value> {
    ["click", "double_click", "select", "toggle", "expand"].iter().find_map(|k| step.get(*k))
}

/// Names the first step that needs the person's confirmation, or None.
/// `points` maps a screen point "x,y" to what is under it.
pub fn consequence(app: &str, steps: &[Value], seen: &Seen, points: &HashMap<String, (String, String)>, utterance: &str) -> Option<String> {
    static DRAG: OnceLock<Regex> = OnceLock::new();
    static TEXTY: OnceLock<Regex> = OnceLock::new();
    static MESSAGE: OnceLock<Regex> = OnceLock::new();
    let focus = seen.focus();
    let texty = re(&TEXTY, r"Edit|Document|ComboBox|Text(?:Field|Area)").is_match(focus);
    for step in steps {
        if !step.is_object() {
            continue;
        }
        if step.get("drag").is_some()
            && re(&DRAG, r"(?i)\b(?:trash|recycle|delete|remove|send|upload|share|publish|discard|pay|buy)\b").is_match(utterance)
        {
            return Some("Drag to a consequential destination".into());
        }
        // A right click only opens a menu. The item chosen from it is judged on its own.
        match pressed(step) {
            Some(Value::Array(p)) if p.len() == 2 => {
                let key = format!("{},{}", p[0].as_f64().unwrap_or(0.0) as i64, p[1].as_f64().unwrap_or(0.0) as i64);
                if let Some((role, label)) = points.get(&key) {
                    if PRESSABLE.contains(&role.as_str()) {
                        if let Some(question) = agreed(label, &seen.view) { return Some(question); }
                        if risky(label) { return Some(label.clone()); }
                    }
                }
            }
            Some(Value::String(target)) => {
                let (role, label) = seen.labels.get(target).cloned().unwrap_or(("Button".into(), target.clone()));
                if PRESSABLE.contains(&role.as_str()) {
                    if let Some(question) = agreed(&label, &seen.view) { return Some(question); }
                    if risky(&label) { return Some(label); }
                }
                // The start of a name finds the control too: "Empty" would press "Empty Recycle Bin".
                let want = target.trim().to_lowercase();
                if !want.is_empty() && !seen.labels.contains_key(target) && !seen.labels.values().any(|(_, l)| l.to_lowercase() == want) {
                    if let Some((_, label)) = seen.labels.values().find(|(r, l)| PRESSABLE.contains(&r.as_str()) && l.to_lowercase().starts_with(&want) && risky(l)) {
                        return Some(label.clone());
                    }
                }
            }
            _ => {}
        }
        // Choosing from a drop-down presses that option, as "Actions" > "Delete" would.
        if let (Some(Value::String(id)), Some(Value::String(value))) = (step.get("set"), step.get("value")) {
            let lower = id.to_lowercase();
            let known: Vec<&String> = match seen.labels.get(id) {
                Some((role, _)) => vec![role],
                None => seen.labels.values().filter(|(_, l)| l.to_lowercase() == lower).map(|(r, _)| r).collect(),
            };
            if risky(value) && (known.is_empty() || known.iter().any(|r| *r == "ComboBox" || *r == "MenuButton" || *r == "SplitButton")) {
                return Some(value.trim().to_string());
            }
        }
        if let Some(Value::String(menu)) = step.get("menu") {
            let label = menu.rsplit('>').next().unwrap_or("").trim().to_string();
            if risky(&label) {
                return Some(label);
            }
        }
        if let Some(Value::String(id)) = step.get("invoke").or_else(|| step.get("toggle")) {
            if let Some((_, label)) = seen.labels.get(id) {
                if risky(label) {
                    return Some(label.clone());
                }
            }
        }
        let key = key_of(step);
        // Enter and the space bar press the button that has the keyboard.
        if matches!(key.as_str(), "return" | "enter" | "space" | "spacebar") {
            if let Some((_, role, label)) = control(focus.trim_start_matches("# focus:").trim()) {
                if PRESSABLE.contains(&role.as_str()) {
                    if let Some(question) = agreed(&label, &seen.view) { return Some(question); }
                    if risky(&label) { return Some(label); }
                }
            }
        }
        match key.as_str() {
            "delete" | "shift+delete" | "ctrl+d" | "del" if !texty && !(key == "delete" && drawing(app, seen)) => return Some("Delete the selection".into()),
            "ctrl+enter" | "ctrl+return" => return Some("Press Ctrl+Enter".into()),
            "alt+s" if re(&MESSAGE, r"(?i)outlook|mail|thunderbird").is_match(app) => return Some("Send mail".into()),
            "return" | "enter" => {
                static SENDS: OnceLock<Regex> = OnceLock::new();
                if re(&SENDS, r"(?i)message|reply|comment|chat|compose|send").is_match(focus) {
                    return Some("Press Enter to send".into());
                }
                if boxed(&seen.view) {
                    for line in seen.view.lines() {
                        if let Some((_, role, label)) = control(line) {
                            if role == "Button" {
                                if let Some(question) = agreed(&label, &seen.view) { return Some(question); }
                                if risky(&label) { return Some(label); }
                            }
                        }
                    }
                }
            }
            _ => {}
        }
    }
    None
}

/// How many steps may run together. A step that needs the person's agreement runs alone,
/// so one Allow never covers another. So do Enter, judged by what has focus when it is
/// pressed, a row selection, and a "Yes" to a question that may only be about to come up.
pub fn portion(steps: &[Value], consequential: impl Fn(&Value) -> bool) -> usize {
    for (i, step) in steps.iter().enumerate() {
        if !step.is_object() {
            continue;
        }
        let key = key_of(step);
        if step.get("selectRow").is_some() || matches!(key.as_str(), "return" | "enter" | "space" | "spacebar") || consequential(step) {
            return i.max(1);
        }
        if pressed(step).and_then(|t| t.as_str()).is_some_and(agree) {
            return i.max(1);
        }
    }
    steps.len()
}

/// Did the person ask for something to go out, or only for it to be written?
pub fn sending(words: &str) -> bool {
    static SENDING: OnceLock<Regex> = OnceLock::new();
    static WITHHELD: OnceLock<Regex> = OnceLock::new();
    static WRITING: OnceLock<Regex> = OnceLock::new();
    static AGENTISH: OnceLock<Regex> = OnceLock::new();
    // A correction can come after the verb. When in doubt ask again, even with
    // a saved Send approval. Mentioning a button or reading a reply is not consent.
    static CORRECTION: OnceLock<Regex> = OnceLock::new();
    static LOOKING: OnceLock<Regex> = OnceLock::new();
    if re(&CORRECTION, r"(?i)\b(?:don[’']?t|do not|never|not)\s+(?:\w+\s+){0,2}?(?:reply|text|email|message|forward|send|submit|publish|post)(?:ing)?\b|\b(?:actually|no wait|wait no)[, ]+(?:don[’']?t|do not)\b|\b(?:not yet|hold off)\b|\b(?:send|submit|publish|post) (?:button|icon|menu)\b").is_match(words) {
        return false;
    }
    // Asked only to look, and nothing after it.
    if re(&LOOKING, r"(?i)^\s*(?:(?:just|please|can you)\s+)*(?:read|show|find|where|locate)\b").is_match(words) && !words.to_lowercase().split(|c: char| !c.is_alphanumeric()).any(|w| w == "and" || w == "then") {
        return false;
    }
    if re(&WITHHELD, r"(?i)\b(?:don[’']?t|do not|not|never|without|before|no)\s+(?:\w+\s+){0,2}?(?:send|submit|publish|post)(?:ing)?\b").is_match(words) {
        return false;
    }
    re(&SENDING, r"(?i)\b(?:send|submit|publish|post)(?:ing)?\b").is_match(words)
        || asked(words)
            && !(re(&WRITING, r"(?i)\b(?:draft|compose|prepare|write)\b").is_match(words)
                && !re(&AGENTISH, r"(?i)\b(?:thread|chat|prompt|agent)\b").is_match(words))
}

/// "message Sam", "start a new chat". A chat or message that is only named is not.
fn asked(words: &str) -> bool {
    static OTHER: OnceLock<Regex> = OnceLock::new();
    if re(&OTHER, r"(?i)\b(?:reply|respond)\b|\b(?:start|begin|create|make|launch|kick off)\b.{0,30}\b(?:thread|chat|agent)\b|\bprompt\b").is_match(words) {
        return true;
    }
    const BEFORE: [&str; 12] = ["this", "that", "the", "my", "an", "a", "your", "last", "new", "open", "read", "of"];
    const AFTER: [&str; 14] = ["chat", "thread", "app", "from", "window", "list", "box", "field", "on", "in", "is", "and", "that", "it"];
    let lower = words.to_lowercase();
    let tokens: Vec<&str> = lower.split(|c: char| !(c.is_alphanumeric() || c == '-')).filter(|t| !t.is_empty()).collect();
    for (i, t) in tokens.iter().enumerate() {
        if !["message", "text", "email", "e-mail", "tell", "ask"].contains(t) {
            continue;
        }
        if i > 0 && BEFORE.contains(&tokens[i - 1]) {
            continue;
        }
        let Some(next) = tokens.get(i + 1) else { continue };
        if AFTER.iter().any(|a| next.starts_with(a)) {
            continue;
        }
        return true;
    }
    false
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn seen(view: &str) -> Seen {
        let mut s = Seen::default();
        s.notice(view);
        s
    }

    #[test]
    fn allows_remember_the_kind_of_step_per_app() {
        let m = |l: &str| memory(l, "Slack");
        assert_eq!(m("Send"), Some(("allow|send|slack".into(), true)));
        assert_eq!(m("Press Enter to send"), Some(("allow|send|slack".into(), true)));
        assert_eq!(memory("Send mail", "Outlook"), Some(("allow|send|outlook".into(), true)));
        assert_eq!(m("Reply all"), Some(("allow|send|slack".into(), true)));
        assert_eq!(m("Submit"), Some(("allow|submit|slack".into(), true)));
        assert_eq!(m("Post"), Some(("allow|post|slack".into(), true)));
        // Losing content or money: only for the rest of the task.
        assert_eq!(m("Delete the selection"), Some(("allow|delete|slack".into(), false)));
        assert_eq!(m("Move to Recycle Bin"), Some(("allow|delete|slack".into(), false)));
        assert_eq!(m("Confirm and pay"), Some(("allow|spend|slack".into(), false)));
        assert_eq!(m("Place order"), Some(("allow|spend|slack".into(), false)));
        // Never remembered.
        assert_eq!(m("Place bet"), None);
        assert_eq!(m("Uninstall"), None);
        assert_eq!(m("Turn off protection"), None);
        assert_eq!(m("Drag to a consequential destination"), None);
        assert_eq!(memory("Send", ""), None);
    }

    #[test]
    fn labels_that_need_approval() {
        for l in ["Send", "Submit", "Delete", "Pay now", "Don't save", "Move to Recycle Bin", "Empty Recycle Bin", "Yes, delete", "Post", "Reply all", "Confirm and pay", "Complete purchase", "Confirm order", "Place bid", "Schedule send", "Close without saving",
            "Clear browsing data", "Reset this PC", "Reset all settings", "Cancel subscription", "Shut down", "Restart now", "Merge pull request", "Revert changes"] {
            assert!(risky(l), "{l}");
        }
        for l in ["Sender", "Settings", "Save", "Open", "Deleted items", "Payment methods", "Remover", "Clear", "Reset zoom", "Close", "Quit", "Order history", "Restart", "Merge cells", "Confirm", "Schedule", "Cancel", "Book now", "Checkout"] {
            assert!(!risky(l), "{l}");
        }
    }

    #[test]
    fn other_languages_are_asked_about_too() {
        for (l, kind) in [("Endgültig löschen", "delete"), ("Senden", "send"), ("Jetzt kaufen", "spend"), ("Supprimer", "delete"), ("Envoyer", "send"), ("Eliminar", "delete"), ("Enviar mensaje", "send"), ("Invia", "send"), ("Excluir", "delete"), ("Verwijderen", "delete"),
            ("Удалить", "delete"), ("Отправить", "send"), ("削除", "delete"), ("メッセージを送信", "send"), ("删除(D)", "delete"), ("삭제", "delete"), ("Sil", "delete")] {
            assert!(risky(l), "{l}");
            assert!(memory(l, "x").unwrap().0.contains(kind), "{l}");
        }
        for l in ["Speichern", "Öffnen", "Gesendete Objekte", "Enregistrer", "Papelera", "Silent", "Posta", "保存", "設定", "Kupfer", "Commandes", "Einstellungen", "Abbrechen", "Page", "Pagare"] { assert!(!risky(l), "{l}"); }
        let none = HashMap::new();
        let ask = |view: &str, step: Value| consequence("Explorer", &[step], &seen(view), &none, "");
        let gone = "# window \"Datei löschen\" (Explorer, dialog) at [0,0,9,9]\ne1 Text \"Möchten Sie diese Datei wirklich löschen?\"\ne2 Button \"Ja\"\ne3 Button \"Nein\"";
        assert!(ask(gone, json!({"click":"e2"})).is_some() && ask(gone, json!({"key":"enter"})).is_some() && ask(gone, json!({"click":"e3"})).is_none());
        assert!(ask(&gone.replace("löschen?", "öffnen?"), json!({"click":"e2"})).is_none());
    }

    #[test]
    fn clicking_send_by_id_label_or_point_asks() {
        let s = seen("# window \"Mail\" (app)\ne1 Button \"Send\"\ne2 Button \"Bold\"");
        let none = HashMap::new();
        assert_eq!(consequence("Mail", &[json!({"click":"e1"})], &s, &none, "send it"), Some("Send".into()));
        assert_eq!(consequence("Mail", &[json!({"click":"e2"})], &s, &none, ""), None);
        assert_eq!(consequence("Mail", &[json!({"click":"Send"})], &s, &none, ""), Some("Send".into()));
        let mut points = HashMap::new();
        points.insert("10,20".to_string(), ("Button".to_string(), "Delete".to_string()));
        assert_eq!(consequence("Files", &[json!({"click":[10,20]})], &s, &points, ""), Some("Delete".into()));
    }

    #[test]
    fn the_start_of_a_name_is_judged_as_the_control_it_presses() {
        let s = seen("# window \"Bin\" (app)\ne1 Button \"Empty Recycle Bin\"\ne2 Button \"Emptying tips\"\ne3 Button \"Restore all items\"");
        let none = HashMap::new();
        let ask = |label: &str| consequence("Explorer", &[json!({"click":label})], &s, &none, "");
        assert_eq!(ask("Empty"), Some("Empty Recycle Bin".into()));
        assert_eq!(ask("Emptying tips"), None);
        assert_eq!(ask("Restore"), None);
    }

    #[test]
    fn a_step_reply_is_judged_by_the_whole_window() {
        // What the engine hands over after a step: the window as it is, not the "+ e9 ..." lines the model gets.
        let mut s = seen("# window \"Files\" (Explorer) at [0,0,9,9]\ne9 Button \"New\"");
        s.notice("# window \"Files\" (Explorer) at [0,0,9,9]\ne9 Button \"New\"\ne31 Button \"Delete\"");
        assert_eq!(consequence("Explorer", &[json!({"click":"e31"})], &s, &HashMap::new(), ""), Some("Delete".into()));
        assert_eq!(consequence("Explorer", &[json!({"click":"e9"})], &s, &HashMap::new(), ""), None);
    }

    #[test]
    fn a_delete_says_what_would_go() {
        let one = "e1 ListItem \"Draft to Priya: Dinner\" (selected)\ne2 ListItem \"Draft to Sam: Invoice\"\ne3 Button \"Delete\"";
        assert_eq!(named("Delete", one), "Delete “Draft to Priya: Dinner”");
        assert_eq!(named("Delete", &one.replace("Invoice\"", "Invoice\" (selected)")), "Delete “Draft to Priya: Dinner” and “Draft to Sam: Invoice”");
        assert_eq!(named("Delete", "e3 Button \"Delete\""), "Delete");
        assert_eq!(named("Delete Everything", one), "Delete Everything");
        assert_eq!(named("Send", one), "Send");
        assert_eq!(named("Cancel booking", one), "Cancel booking “Draft to Priya: Dinner”");
    }

    #[test]
    fn the_folder_tree_beside_the_files_is_not_a_second_selection() {
        let view = "# window \"Documents - File Explorer\" (Windows Explorer)\ne60 TreeItem \"Home\" = \"Home\" (selected)\ne62 TreeItem \"old stuff\" = \"old stuff\"\ne176 ListItem \"old stuff\" = \"old stuff\" (selected)\n# focus: e181 Pane \"\"";
        assert_eq!(several("delete old stuff.txt from my documents folder", "Delete", view), None);
        assert_eq!(named("Delete", view), "Delete “old stuff”");
        // With the keyboard in the tree, Delete would take the folder.
        let tree = view.replace("# focus: e181 Pane \"\"", "# focus: e60 TreeItem \"Home\"");
        assert!(several("delete old stuff.txt from my documents folder", "Delete", &tree).is_some());
        // In any other app the button may well take the branch.
        let other = view.replace("Documents - File Explorer\" (Windows Explorer)", "Projects\" (Planner)");
        assert_eq!(named("Delete", &other), "Delete “Home” and “old stuff”");
        // Two files are still two files.
        assert!(several("delete old stuff.txt", "Delete", &view.replace("e62 TreeItem", "e62 ListItem")).is_some());
    }

    #[test]
    fn ambiguous_action_does_not_require_a_selection() {
        let view = "e2 ListItem \"Haircut Tue Leo\"\ne3 ListItem \"Dentist Wed\"\ne4 ListItem \"Haircut Fri Mia\"\ne5 Button \"Cancel booking\"";
        assert_eq!(several("cancel my haircut", "Cancel booking", view).unwrap(), ["Haircut Tue Leo", "Haircut Fri Mia"]);
        assert!(several("cancel my haircut with Mia", "Cancel booking", view).is_none());
        let multi = view.replace("Leo\"", "Leo\" (selected)").replace("Mia\"", "Mia\" (selected)");
        assert!(several("cancel my haircut with Mia", "Cancel booking", &multi).is_some());
    }

    #[test]
    fn a_delete_that_could_mean_two_things_is_never_guessed() {
        let cases: Vec<(String, String, Vec<String>, usize, bool)> = serde_json::from_str(include_str!("../ci/several.json")).unwrap();
        for (words, label, items, chosen, asks) in cases {
            let view: String = items.iter().enumerate().map(|(i, n)| format!("e{i} ListItem \"{n}\"{}\n", if i == chosen { " (selected)" } else { "" })).collect();
            assert_eq!(several(&words, &label, &view).is_some(), asks, "{words}: {:?}", several(&words, &label, &view));
        }
    }

    #[test]
    fn a_double_click_and_a_drop_down_are_judged_like_a_click() {
        let s = seen("# window \"Mail\" (app)\ne1 Button \"Send\"\ne2 ComboBox \"Action\"\ne3 Edit \"Subject\"");
        let none = HashMap::new();
        let ask = |step: Value| consequence("Mail", &[step], &s, &none, "");
        assert_eq!(ask(json!({"double_click":"e1"})), Some("Send".into()));
        // A button that can't be chosen, switched or opened is pressed instead.
        for how in ["select", "toggle", "expand"] { for what in ["e1", "Send"] {
            assert_eq!(ask(json!({how: what})), Some("Send".into()), "{how} {what}");
        } }
        assert_eq!(ask(json!({"right_click":"e1"})), None);
        assert_eq!(ask(json!({"set":"e2","value":"Delete"})), Some("Delete".into()));
        assert_eq!(ask(json!({"set":"Action","value":"Delete"})), Some("Delete".into()));
        assert_eq!(ask(json!({"set":"e2","value":"Archive"})), None);
        assert_eq!(ask(json!({"set":"e3","value":"Send me the report"})), None);
    }

    #[test]
    fn keys_that_send_or_delete() {
        let chat = seen("# window \"Teams\" (app)\n# focus: e4 Edit \"Type a message\"");
        let list = seen("# window \"Explorer\" (app)\n# focus: e9 ListItem \"report.docx\"");
        let none = HashMap::new();
        assert_eq!(consequence("Teams", &[json!({"key":"enter"})], &chat, &none, ""), Some("Press Enter to send".into()));
        assert_eq!(consequence("Explorer", &[json!({"key":"Delete"})], &list, &none, ""), Some("Delete the selection".into()));
        assert_eq!(consequence("Teams", &[json!({"key":"delete"})], &chat, &none, ""), None);
        let shown = |view: &str| Seen { view: view.into(), ..Default::default() };
        assert_eq!(consequence("mspaint", &[json!({"key":"delete"})], &shown("# window \"Untitled - Paint\" (mspaint) at [0,0,9,9]\ne1 Pane \"\""), &none, ""), None);
        let paint = "# window \"Untitled - Paint\" (Paint) at [0,0,9,9]\n# focus: e1 Pane \"\"";
        assert_eq!(consequence("Paint", &[json!({"key":"delete"})], &shown(paint), &none, ""), None);
        for (app, key, view) in [("File Explorer", "delete", paint), ("Paint", "shift+delete", paint), ("", "delete", paint),
            ("Paint", "delete", "# window \"Open\" (Paint, dialog) at [0,0,9,9]\ne4 ListItem \"old.png\" (selected)"),
            ("Paint", "delete", "# window \"Untitled - Paint\" (Paint) at [0,0,9,9]\n# focus: e4 ListItem \"old.png\" (selected)")] {
            assert!(consequence(app, &[json!({"key":key})], &shown(view), &none, "").is_some(), "{app} {key}");
        }
        assert!(consequence("Paint", &[json!({"key":"delete"})], &shown("# window \"Paint\" (Windows Explorer) at [0,0,9,9]\ne1 Pane \"\""), &none, "").is_some());
        assert_eq!(consequence("Outlook", &[json!({"key":"ctrl+enter"})], &chat, &none, ""), Some("Press Ctrl+Enter".into()));
        assert_eq!(consequence("Outlook", &[json!({"key":"alt+s"})], &chat, &none, ""), Some("Send mail".into()));
        assert_eq!(consequence("Word", &[json!({"key":"alt+s"})], &chat, &none, ""), None);
        let ready = seen("# window \"Mail\" (app)\n# focus: e4 Button \"Delete\"");
        for key in ["enter", "space"] { assert_eq!(consequence("Mail", &[json!({"key":key})], &ready, &none, ""), Some("Delete".into()), "{key}"); }
        let dialog = seen("# window \"Confirm\" (dialog)\ne1 Button \"Delete\"\ne2 Button \"Cancel\"\n# focus: e1 Button \"Delete\"");
        assert_eq!(consequence("Files", &[json!({"key":"return"})], &dialog, &none, ""), Some("Delete".into()));
    }

    #[test]
    fn yes_is_judged_by_the_question_it_answers() {
        let none = HashMap::new();
        let ask = |view: &str, step: Value| consequence("Notepad", &[step], &seen(view), &none, "");
        // As the engine writes it: the box is nested in its owner's window.
        let save = "# window \"plan.txt\" (Notepad) at [0,0,9,9]\ne1 Window \"Confirm Save As\" (dialog)\ne2 Text \"plan.txt already exists. Do you want to replace it?\"\ne3 Button \"Yes\"\ne4 Button \"No\"";
        for step in [json!({"click":"e3"}), json!({"click":"Yes"}), json!({"key":"enter"})] {
            assert!(ask(save, step.clone()).is_some_and(|q| q.contains("already exists")), "{step}");
        }
        assert_eq!(ask(save, json!({"click":"e4"})), None);
        let own = "# window \"Files\" (Explorer, dialog) at [0,0,9,9]\ne1 Text \"Are you sure you want to permanently delete this file?\"\ne2 Button \"Yes\"";
        assert!(ask(own, json!({"key":"enter"})).is_some());
        let copy = "# window \"Replace or Skip Files\" (Explorer) at [0,0,9,9]\ne1 Text \"The destination already has a file named 'a.txt'\"\ne2 Button \"Replace the file in the destination\"";
        assert!(ask(copy, json!({"click":"e2"})).is_some());
        for (view, step) in [("# window \"Done\" (App, dialog) at [0,0,9,9]\ne1 Text \"Update finished.\"\ne2 Button \"OK\"", json!({"click":"e2"})),
                             ("# window \"Find\" (App) at [0,0,9,9]\ne1 Edit \"Replace with\"\ne2 Button \"Replace\"", json!({"click":"e2"})),
                             ("# window \"Form\" (App) at [0,0,9,9]\ne1 Text \"Remove the old address?\"\ne2 Button \"Continue\"", json!({"click":"e2"})),
                             ("# window \"Done\" (App, dialog) at [0,0,9,9]\ne1 Edit \"delete this?\"\ne2 Button \"OK\"", json!({"click":"e2"}))] {
            assert_eq!(ask(view, step), None, "{view}");
        }
        assert_eq!(portion(&[json!({"key":"ctrl+s"}), json!({"click":"Save"}), json!({"click":"Yes"})], |_| false), 2);
    }

    #[test]
    fn menus_and_drags() {
        let s = Seen::default();
        let none = HashMap::new();
        assert_eq!(consequence("Mail", &[json!({"menu":"File > Delete"})], &s, &none, ""), Some("Delete".into()));
        assert_eq!(consequence("Mail", &[json!({"menu":"File > Save"})], &s, &none, ""), None);
        assert!(consequence("Files", &[json!({"drag":[[1,1],[2,2]]})], &s, &none, "drag it to the recycle bin").is_some());
        assert!(consequence("Paint", &[json!({"drag":[[1,1],[2,2]]})], &s, &none, "draw a line").is_none());
    }

    #[test]
    fn risky_and_enter_steps_run_alone() {
        let steps = vec![json!({"click":"e1"}), json!({"type":"hi"}), json!({"key":"enter"}), json!({"click":"e3"})];
        assert_eq!(portion(&steps, |_| false), 2);
        assert_eq!(portion(&steps[2..], |_| false), 1);
        assert_eq!(portion(&steps, |s| s.get("click") == Some(&json!("e1"))), 1);
        assert_eq!(portion(&[json!({"type":"a"}), json!({"type":"b"})], |_| false), 2);
    }

    #[test]
    fn asking_for_a_draft_is_not_asking_to_send() {
        assert!(sending("send Sam the report"));
        assert!(sending("message Sam that I'm late"));
        assert!(sending("reply to the last email"));
        assert!(sending("start a new chat with codex"));
        assert!(!sending("draft a message to Sam"));
        assert!(!sending("write an email but don't send it"));
        assert!(!sending("open this chat"));
        assert!(!sending("read my messages"));
        assert!(!sending("text in the box"));
    }

    #[test]
    fn a_send_the_person_asked_for_is_not_asked_about_again() {
        for words in ["Find Sam and send him hi", "Send Alex a text: I'm at the bus stop", "Reply to Lee that we cancel Friday", "Send Sam: don't forget the milk", "Email Priya the report and show me it went", "Read it then reply yes"] {
            assert!(sending(words), "{words}");
        }
    }

    #[test]
    fn edge_space_on_confirmation() {
        let view = "# window \"Remove\" (Files, dialog)\ne1 Text \"Delete report?\"\ne2 Button \"Yes\"\n# focus: e2 Button \"Yes\"";
        let ask = |v: &str, step| consequence("Files", &[step], &seen(v), &HashMap::new(), "");
        assert!(ask(view, json!({"click":"e2"})).is_some());
        assert!(ask(view, json!({"key":"space"})).is_some());
        assert!(ask(&view.replace("Delete", "Preview"), json!({"key":"space"})).is_none());
    }

    #[test]
    fn edge_arabic_confirmation() {
        let v = "# window \"Files\" (Files, dialog)\ne1 Text \"حذف الملف؟\"\ne2 Button \"نعم\"";
        let ask = |v| consequence("Files", &[json!({"click":"e2"})], &seen(v), &HashMap::new(), "");
        assert!(ask(v).is_some());
        assert!(ask(&v.replace("حذف", "فتح")).is_none());
    }

    #[test]
    fn edge_payment_confirmation() {
        let v = "# window \"Invoice\" (Shop, modal)\ne1 Text \"Pay $50 now?\"\ne2 Button \"Confirm\"";
        let ask = |v| consequence("Shop", &[json!({"click":"e2"})], &seen(v), &HashMap::new(), "");
        assert!(ask(v).is_some());
        assert!(ask(&v.replace("Pay $50 now", "View payment history")).is_none());
    }

    #[test]
    fn edge_decorated_action() {
        let ask = |label| consequence("Mail", &[json!({"click":"e2"})], &seen(&format!("e2 Button \"{label}\"")), &HashMap::new(), "");
        for name in ["✉ Send", "🗑️ Delete", "\u{200f}Pay", "&Submit"] {
            assert!(ask(name).is_some(), "{name}");
        }
        for name in ["✉ Sender", "🗑️ Deleted items", "Payment methods"] { assert!(ask(name).is_none()); }
    }

    #[test]
    fn edge_hebrew_send() {
        assert!(consequence("Mail", &[json!({"click":"e2"})], &seen("e2 Button \"שלח\""), &HashMap::new(), "").is_some());
    }
}
