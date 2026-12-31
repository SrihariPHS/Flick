//! The composer's text: editing, selection and undo, kept in UTF-16 so positions line up
//! with DirectWrite's hit testing. Drawing and IME live in the composer.

#[derive(Default, Clone)]
pub struct Editor {
    pub text: Vec<u16>,
    pub caret: usize,
    pub anchor: usize,
    undo: Vec<(Vec<u16>, usize)>,
    redo: Vec<(Vec<u16>, usize)>,
    /// Typing runs merge into one undo step.
    typing: bool,
    pub limit: usize,
    // Belongs to the current unsent draft. Replacing the draft clears its source.
    pub voice_draft: Option<crate::hearing::Recent>,
}

fn is_word(c: u16) -> bool {
    char::from_u32(c as u32).is_some_and(|c| c.is_alphanumeric() || c == '_' || c == '\'')
}
fn is_low_surrogate(c: u16) -> bool {
    (0xDC00..0xE000).contains(&c)
}

impl Editor {
    pub fn new(limit: usize) -> Self {
        Editor { limit, ..Default::default() }
    }
    pub fn string(&self) -> String {
        String::from_utf16_lossy(&self.text)
    }
    pub fn set(&mut self, s: &str) {
        self.voice_draft = None;
        if self.string() == s {
            return;
        }
        self.text = s.encode_utf16().take(self.limit.max(1)).collect();
        self.caret = self.text.len();
        self.anchor = self.caret;
        self.undo.clear();
        self.redo.clear();
        self.typing = false;
    }
    pub fn selection(&self) -> (usize, usize) {
        (self.caret.min(self.anchor), self.caret.max(self.anchor))
    }
    pub fn has_selection(&self) -> bool {
        self.caret != self.anchor
    }
    pub fn selected(&self) -> String {
        let (a, b) = self.selection();
        String::from_utf16_lossy(&self.text[a..b])
    }
    fn checkpoint(&mut self, typing: bool) {
        if !(typing && self.typing) {
            self.undo.push((self.text.clone(), self.caret));
            if self.undo.len() > 200 {
                self.undo.remove(0);
            }
        }
        self.typing = typing;
        self.redo.clear();
    }
    pub fn insert(&mut self, s: &str) {
        let typing = s.chars().count() == 1 && s != " " && s != "\n";
        self.checkpoint(typing);
        let (a, b) = self.selection();
        let room = self.limit.saturating_sub(self.text.len() - (b - a));
        let mut add: Vec<u16> = s.replace("\r\n", "\n").replace('\r', "\n").encode_utf16().collect();
        add.truncate(room);
        if add.last().is_some_and(|&c| (0xD800..0xDC00).contains(&c)) {
            add.pop();
        }
        self.text.splice(a..b, add.iter().copied());
        self.caret = a + add.len();
        self.anchor = self.caret;
    }
    fn prev(&self, i: usize) -> usize {
        if i == 0 {
            return 0;
        }
        if i >= 2 && is_low_surrogate(self.text[i - 1]) {
            i - 2
        } else {
            i - 1
        }
    }
    fn next(&self, i: usize) -> usize {
        if i >= self.text.len() {
            return self.text.len();
        }
        if i + 1 < self.text.len() && is_low_surrogate(self.text[i + 1]) {
            i + 2
        } else {
            i + 1
        }
    }
    pub fn word_left(&self, mut i: usize) -> usize {
        while i > 0 && !is_word(self.text[i - 1]) {
            i -= 1;
        }
        while i > 0 && is_word(self.text[i - 1]) {
            i -= 1;
        }
        i
    }
    pub fn word_right(&self, mut i: usize) -> usize {
        let n = self.text.len();
        while i < n && is_word(self.text[i]) {
            i += 1;
        }
        while i < n && !is_word(self.text[i]) {
            i += 1;
        }
        i
    }
    pub fn word_at(&self, i: usize) -> (usize, usize) {
        let (mut a, mut b) = (i.min(self.text.len()), i.min(self.text.len()));
        while a > 0 && is_word(self.text[a - 1]) {
            a -= 1;
        }
        while b < self.text.len() && is_word(self.text[b]) {
            b += 1;
        }
        (a, b)
    }
    pub fn move_to(&mut self, i: usize, extend: bool) {
        self.caret = i.min(self.text.len());
        if !extend {
            self.anchor = self.caret;
        }
        self.typing = false;
    }
    pub fn left(&mut self, word: bool, extend: bool) {
        if self.has_selection() && !extend {
            let (a, _) = self.selection();
            return self.move_to(a, false);
        }
        let to = if word { self.word_left(self.caret) } else { self.prev(self.caret) };
        self.move_to(to, extend);
    }
    pub fn right(&mut self, word: bool, extend: bool) {
        if self.has_selection() && !extend {
            let (_, b) = self.selection();
            return self.move_to(b, false);
        }
        let to = if word { self.word_right(self.caret) } else { self.next(self.caret) };
        self.move_to(to, extend);
    }
    pub fn home(&mut self, all: bool, extend: bool) {
        let to = if all { 0 } else { self.text[..self.caret].iter().rposition(|&c| c == 10).map_or(0, |p| p + 1) };
        self.move_to(to, extend);
    }
    pub fn end(&mut self, all: bool, extend: bool) {
        let to = if all { self.text.len() } else { self.text[self.caret..].iter().position(|&c| c == 10).map_or(self.text.len(), |p| self.caret + p) };
        self.move_to(to, extend);
    }
    pub fn backspace(&mut self, word: bool) {
        if !self.has_selection() {
            self.anchor = if word { self.word_left(self.caret) } else { self.prev(self.caret) };
        }
        if self.has_selection() {
            self.checkpoint(false);
            let (a, b) = self.selection();
            self.text.drain(a..b);
            self.caret = a;
            self.anchor = a;
        }
    }
    pub fn delete(&mut self, word: bool) {
        if !self.has_selection() {
            self.anchor = if word { self.word_right(self.caret) } else { self.next(self.caret) };
        }
        if self.has_selection() {
            self.checkpoint(false);
            let (a, b) = self.selection();
            self.text.drain(a..b);
            self.caret = a;
            self.anchor = a;
        }
    }
    pub fn select_all(&mut self) {
        self.anchor = 0;
        self.caret = self.text.len();
    }
    pub fn undo(&mut self) {
        if let Some((t, c)) = self.undo.pop() {
            self.redo.push((std::mem::replace(&mut self.text, t), self.caret));
            self.caret = c.min(self.text.len());
            self.anchor = self.caret;
            self.typing = false;
        }
    }
    pub fn redo(&mut self) {
        if let Some((t, c)) = self.redo.pop() {
            self.undo.push((std::mem::replace(&mut self.text, t), self.caret));
            self.caret = c.min(self.text.len());
            self.anchor = self.caret;
            self.typing = false;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn replacing_a_voice_draft_discards_its_source() {
        let mut e = Editor::new(100);
        e.set("Open Crum");
        e.voice_draft = crate::hearing::Recent::new("Open Crum", "Open Crum", false);
        e.insert("b");
        assert!(e.voice_draft.is_some());
        e.set("");
        assert!(e.voice_draft.is_none());
    }

    #[test]
    fn types_deletes_and_undoes() {
        let mut e = Editor::new(100);
        for c in "Open Notepad".chars() {
            e.insert(&c.to_string());
        }
        assert_eq!(e.string(), "Open Notepad");
        e.backspace(true);
        assert_eq!(e.string(), "Open ");
        e.undo();
        assert_eq!(e.string(), "Open Notepad");
        e.undo();
        assert_eq!(e.string(), "Open ");
        e.redo();
        assert_eq!(e.string(), "Open Notepad");
    }
    #[test]
    fn words_and_selection() {
        let mut e = Editor::new(100);
        e.set("hello brave world");
        e.left(true, false);
        assert_eq!(e.caret, 12);
        e.left(true, true);
        assert_eq!(e.selected(), "brave ");
        e.insert("big ");
        assert_eq!(e.string(), "hello big world");
        e.select_all();
        e.delete(false);
        assert_eq!(e.string(), "");
    }
    #[test]
    fn emoji_move_as_one() {
        let mut e = Editor::new(100);
        e.set("a😀b");
        e.left(false, false);
        e.left(false, false);
        assert_eq!(e.caret, 1);
        e.right(false, true);
        assert_eq!(e.selected(), "😀");
    }
    #[test]
    fn respects_the_limit_and_lines() {
        let mut e = Editor::new(5);
        e.insert("abcdefgh");
        assert_eq!(e.string(), "abcde");
        let mut e = Editor::new(100);
        e.set("one\ntwo");
        e.home(false, false);
        assert_eq!(e.caret, 4);
        e.end(false, true);
        assert_eq!(e.selected(), "two");
    }
}
