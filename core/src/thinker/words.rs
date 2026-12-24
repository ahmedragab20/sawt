//! Takes a dictation apart into words and the marks around them.

/// Marks that can stand before a word, and after it.
const BEFORE: &str = "\"'“‘«([{¿¡";
const AFTER: &str = ".,?!;:…\"'”’»)]}،؛؟";
const CLOSING: &str = "\"'”’»)]}";

/// A word as it was heard: what stands before it, the word, what stands after.
#[derive(Clone, Copy, Debug)]
pub struct Word<'a> {
    /// What comes between it and the word before.
    pub gap: &'a str,
    pub whole: &'a str,
    pub before: &'a str,
    pub core: &'a str,
    pub after: &'a str,
}

impl<'a> Word<'a> {
    pub fn new(whole: &'a str) -> Self {
        let rest = whole.trim_start_matches(|mark| BEFORE.contains(mark));
        let core = rest.trim_end_matches(|mark| AFTER.contains(mark));
        if core.is_empty() {
            return Self {
                gap: " ",
                whole,
                before: "",
                core: whole,
                after: "",
            };
        }
        Self {
            gap: " ",
            whole,
            before: &whole[..whole.len() - rest.len()],
            core,
            after: &rest[core.len()..],
        }
    }

    pub fn ends_sentence(&self) -> bool {
        ends_sentence(self.whole)
    }

    /// The mark after the word, if it is one the network knows.
    pub fn mark(&self) -> Option<Mark> {
        let marks = self.after.trim_matches(|mark| CLOSING.contains(mark));
        if marks.contains(['?', '؟']) {
            return Some(Mark::Question);
        }
        match marks.chars().last() {
            None => Some(Mark::None),
            Some(',' | '،') => Some(Mark::Comma),
            Some('.' | '…') => Some(Mark::Stop),
            Some(':') => Some(Mark::Colon),
            Some('!') => Some(Mark::Exclamation),
            // Greek asks with a semicolon.
            Some(';') if is_greek(self.whole) => Some(Mark::Question),
            Some(_) => None,
        }
    }

    pub fn starts_with_capital(&self) -> bool {
        self.whole.chars().next().is_some_and(char::is_uppercase)
    }

    pub fn starts_small(&self) -> bool {
        self.core.chars().next().is_some_and(char::is_lowercase)
    }

    /// One letter that is left of a longer word, which takes no capital at a
    /// start: "'s Avonds", "'t Is".
    pub fn is_clipped(&self) -> bool {
        self.before.ends_with(['\'', '’']) && self.core.chars().count() == 1
    }
}

/// The words of a text. Lines that were already there stay.
pub fn words(text: &str) -> Vec<Word<'_>> {
    let mut words = Vec::new();
    let mut end = 0;
    for whole in text.split_whitespace() {
        let start = end + text[end..].find(whole).expect("it is part of the text");
        let gap = &text[end..start];
        end = start + whole.len();
        let mut gap = if gap.contains('\n') { gap } else { " " };
        for whole in apart(whole) {
            words.push(Word {
                gap,
                ..Word::new(whole)
            });
            gap = " ";
        }
    }
    words
}

/// Sentences that were written without the space between them come apart:
/// "Ready?Then go." Code and addresses hold more than letters, and stay whole.
fn apart(whole: &str) -> Vec<&str> {
    let mut parts = Vec::new();
    let mut from = 0;
    let mut before = ' ';
    for (at, letter) in whole.char_indices() {
        if matches!(before, '?' | '!') && letter.is_uppercase() || before == '؟' && letter.is_alphabetic() {
            parts.push(&whole[from..at]);
            from = at;
        }
        before = letter;
    }
    parts.push(&whole[from..]);
    let is_word = |part: &&str| {
        let mut letters = Word::new(part).core.chars();
        letters.all(|letter| letter.is_alphabetic() || matches!(letter, '\'' | '’'))
    };
    if parts.iter().all(is_word) { parts } else { vec![whole] }
}

/// Quotes and brackets among the marks after a word.
pub fn closing(after: &str) -> String {
    after.chars().filter(|mark| CLOSING.contains(*mark)).collect()
}

/// True if a sentence ends with this word.
pub fn ends_sentence(word: &str) -> bool {
    word.trim_end_matches(|mark| CLOSING.contains(mark))
        .ends_with(['.', '?', '!', '؟', '…'])
}

/// A word as it is compared with others: small, without marks.
pub fn key(word: &str) -> String {
    let key: String = word
        .to_lowercase()
        .replace('’', "'")
        .chars()
        .filter(|letter| letter.is_alphanumeric() || matches!(letter, '_' | '\''))
        .collect();
    key.trim_matches('\'').to_owned()
}

/// True for text in a script that puts no spaces between words, such as
/// Chinese, Japanese or Thai. There are no words to look at then.
pub fn has_no_spaces(text: &str) -> bool {
    let joined = |letter: &char| {
        matches!(letter,
            '\u{e00}'..='\u{eff}'            // Thai and Lao
            | '\u{f00}'..='\u{109f}'         // Tibetan and Burmese
            | '\u{1780}'..='\u{17ff}'        // Khmer
            | '\u{3040}'..='\u{30ff}'        // Japanese
            | '\u{3400}'..='\u{9fff}'        // Chinese characters
            | '\u{20000}'..='\u{323af}')
    };
    4 * text.chars().filter(joined).count() > text.chars().count()
}

fn is_greek(text: &str) -> bool {
    text.chars().any(|letter| ('\u{370}'..='\u{3ff}').contains(&letter))
}

fn is_arabic(text: &str) -> bool {
    text.chars().any(|letter| ('\u{600}'..='\u{6ff}').contains(&letter))
}

/// Alphabets with two letters i, one with a dot and one without, have a capital
/// for each. Only Turkish and its neighbours write ı, İ and ğ. They share ş with
/// Romanian and Kurdish, which give themselves away by other letters. A name
/// further on, such as Yıldız, says nothing about the language around it.
pub fn has_dotless_i(words: &[Word]) -> bool {
    let plain = words
        .iter()
        .enumerate()
        .filter(|(at, word)| *at == 0 || word.starts_small());
    let plain: Vec<&str> = plain.map(|(_, word)| word.whole).collect();
    let has = |letters: &str| {
        plain
            .iter()
            .any(|word| word.contains(|letter| letters.contains(letter)))
    };
    has("ıİğĞ") || has("şŞ") && !has("ăâîţțêûĂÂÎŢȚÊÛ")
}

/// `text` with a capital, or a small letter, at its start.
pub fn capital(text: &str, dotless_i: bool) -> String {
    let mut letters = text.chars();
    match letters.next() {
        Some('i') if dotless_i => format!("İ{}", letters.as_str()),
        Some(first) => first.to_uppercase().chain(letters).collect(),
        None => String::new(),
    }
}

pub fn small(text: &str, dotless_i: bool) -> String {
    let mut letters = text.chars();
    match letters.next() {
        Some('I') if dotless_i => format!("ı{}", letters.as_str()),
        Some('İ') => format!("i{}", letters.as_str()),
        Some(first) => first.to_lowercase().chain(letters).collect(),
        None => String::new(),
    }
}

/// What can follow a word, in the order of the network's answers.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mark {
    None,
    Comma,
    Stop,
    Question,
    Colon,
    Exclamation,
}

impl Mark {
    pub fn ends_sentence(self) -> bool {
        matches!(self, Self::Stop | Self::Question | Self::Exclamation)
    }

    pub const ALL: [Self; 6] = [
        Self::None,
        Self::Comma,
        Self::Stop,
        Self::Question,
        Self::Colon,
        Self::Exclamation,
    ];

    /// The mark in the script of the word it follows.
    pub fn after(self, word: &str) -> &'static str {
        match self {
            Self::None => "",
            Self::Comma if is_arabic(word) => "،",
            Self::Comma => ",",
            Self::Stop => ".",
            Self::Question if is_arabic(word) => "؟",
            Self::Question if is_greek(word) => ";",
            Self::Question => "?",
            Self::Colon => ":",
            Self::Exclamation => "!",
        }
    }
}

/// The ending a name takes over from the words it replaces: "cloud code's".
pub fn possessive<'a>(word: &'a str, name: &str) -> &'a str {
    let owned = |text: &str| text.ends_with("'s") || text.ends_with("’s");
    if owned(word) && !owned(name) {
        &word[word.rfind(['\'', '’']).expect("it ends in one")..]
    } else {
        ""
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_come_apart() {
        let word = Word::new("(“Monday?”)");
        assert_eq!((word.before, word.core, word.after), ("(“", "Monday", "?”)"));
        assert_eq!(word.mark(), Some(Mark::Question));
        assert!(word.ends_sentence());
        assert_eq!(closing(word.after), "”)");

        let word = Word::new("—");
        assert_eq!((word.core, word.mark()), ("—", Some(Mark::None)));
        assert_eq!(Word::new("deploy;").mark(), None);
        assert_eq!(Word::new("Ναι;").mark(), Some(Mark::Question));
        assert!(!Word::new("v1.2").ends_sentence());
    }

    #[test]
    fn lines_that_were_there_stay() {
        let gaps: Vec<&str> = words(" one  two\n\nthree ").iter().map(|word| word.gap).collect();
        assert_eq!(gaps, [" ", " ", "\n\n"]);
    }

    #[test]
    fn sentences_without_a_space_between_them_come_apart() {
        let apart = |text| words(text).iter().map(|word| word.whole).collect::<Vec<_>>().join(" ");
        for (heard, meant) in [
            (
                "New architecture?If so, continue!Then stop.",
                "New architecture? If so, continue! Then stop.",
            ),
            ("What time is it?It's five.", "What time is it? It's five."),
            ("Готово?Да, готово.", "Готово? Да, готово."),
            ("جاهز؟نعم.", "جاهز؟ نعم."),
        ] {
            assert_eq!(apart(heard), meant);
        }
        for text in [
            "Ready? If so",
            "https://example.org/search?Query=Hi",
            "foo?.bar",
            "a?Yes:No",
            "foo!Bar()",
            "v1.2.3",
        ] {
            assert_eq!(apart(text), text);
        }
    }

    #[test]
    fn some_scripts_put_no_spaces_between_words() {
        assert!(has_no_spaces("今日は天気がいいですね。"));
        assert!(has_no_spaces("สวัสดีครับ"));
        assert!(!has_no_spaces("안녕하세요 여러분"));
        assert!(!has_no_spaces("say 你好 to everyone at the office"));
    }

    #[test]
    fn marks_follow_the_script() {
        assert_eq!(Mark::Comma.after("نعم"), "،");
        assert_eq!(Mark::Question.after("نعم"), "؟");
        assert_eq!(Mark::Question.after("yes"), "?");
    }

    #[test]
    fn names_take_over_who_owns_what() {
        assert_eq!(possessive("code’s", "Claude Code"), "’s");
        assert_eq!(possessive("codes", "Claude Code"), "");
        assert_eq!(possessive("Jenkins's", "Jenkins's"), "");
    }
}
