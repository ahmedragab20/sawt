//! Fits a transcript to what is on screen where it will land. The text there
//! names things a speech model can't know, such as `useState`, `PLAN.md`, or
//! `sawt`, and the model writes what they sound like instead: "use state",
//! "plan dot md", "salt". [`terms`] picks those names out of the screen text,
//! and [`fit`] puts them back in place of words that sound like them.
//!
//! Both work for every model, after it has run. Models that take a vocabulary
//! (Whisper, Qwen3-ASR, Parakeet) also get the terms before they run.
//!
//! Generic matches require a term on screen. A few ambiguous spellings
//! also have their own checks for how the name is used in the sentence.

use std::collections::{HashMap, HashSet};
use std::ops::Range;
use std::sync::LazyLock;

pub mod review;

/// Terms on screen that a speech model is likely to get wrong: identifiers,
/// file names and path parts, and words with capitals or digits inside.
/// Distinct, most useful first, at most [`MAX_TERMS`].
pub fn terms(screen: &str) -> Vec<String> {
    let mut tally = Tally::default();
    for line in screen.lines() {
        let mut tokens = line_tokens(line);
        // A standalone label or window title isn't a sentence opener.
        if let [token] = tokens.as_mut_slice()
            && token.text == line.trim()
        {
            token.opens = false;
        }
        let shouted = shouted(&tokens);
        for token in &tokens {
            add_terms(token, shouted, &mut tally);
        }
    }
    tally.ranked()
}

/// The most terms [`terms`] returns.
pub const MAX_TERMS: usize = 300;

/// Fit names and strongly cued spellings to the screen. Keep the rest of the
/// transcript, spacing and punctuation included, exactly as it was.
pub fn fit(text: &str, terms: &[String], screen: &str) -> String {
    fit_in_app(text, terms, screen, None)
}

pub(crate) fn fit_in_app(text: &str, terms: &[String], screen: &str, app: Option<&str>) -> String {
    if text.is_empty() || (terms.is_empty() && screen.is_empty() && !text.to_ascii_lowercase().contains("code")) {
        return text.to_owned();
    }
    let words = transcript_words(text);
    let forms: Vec<Spoken> = terms.iter().map(|term| Spoken::new(term)).collect();
    let shown = Shown::new(screen);
    let mut swaps: Vec<(Range<usize>, String)> = Vec::new();
    let mut at = 0;
    'words: while at < words.len() {
        if names_assistant(text, &words, at, &shown, app) {
            let span = words[at].core.start..words[at + 1].core.end;
            if &text[span.clone()] != "Claude Code" {
                swaps.push((span, "Claude Code".to_owned()));
            }
            at += 2;
            continue;
        }
        if let Some((count, name)) = spelled_file(text, &words[at..], terms) {
            swaps.push((words[at].core.start..words[at + count - 1].core.end, name));
            at += count;
            continue;
        }
        // Longer runs first, so "use state" becomes `useState` as a whole.
        for len in (1..=MAX_EXACT_RUN.min(words.len() - at)).rev() {
            let run = &words[at..at + len];
            if !joinable(run) {
                continue;
            }
            let heard: Vec<&str> = run.iter().map(|word| &text[word.core.clone()]).collect();
            if let Some(term) = best_term(&heard, terms, &forms, &shown) {
                let span = run[0].core.start..run[len - 1].core.end;
                if reads_as_prose(text, &words, at, len, term) {
                    continue;
                }
                let term = in_case_of(term, heard[0]);
                if text[span.clone()] != term {
                    swaps.push((span, term));
                }
                at += len;
                continue 'words;
            }
        }
        // A lowercase word like "cache" isn't a name or a vocabulary hint.
        // Require independent evidence in the spoken phrase and on screen.
        if let Some((count, spelling)) = supported_spelling(text, &words, at, &shown) {
            let span = words[at].core.start..words[at + count - 1].core.end;
            swaps.push((span, in_case_of(spelling, &text[words[at].core.clone()])));
            at += count;
            continue;
        }
        at += 1;
    }
    if swaps.is_empty() {
        return text.to_owned();
    }
    let mut fitted = String::with_capacity(text.len());
    let mut from = 0;
    for (span, term) in swaps {
        fitted.push_str(&text[from..span.start]);
        fitted.push_str(&term);
        from = span.end;
    }
    fitted.push_str(&text[from..]);
    fitted
}

/// True if `heard` (one or more words) sounds like `meant`, closely enough that
/// a speech model would write one for the other: "salt" and "sawt", "use state"
/// and "useState", "hanks" and "Hex". Case and punctuation don't matter.
pub fn sounds_alike(heard: &str, meant: &str) -> bool {
    Spoken::new(heard).like(&Spoken::new(meant)).is_some()
}

/// Longer phrases and phrases containing function words require exactly
/// the letters of one identifier, e.g. "get user by id" for getUserById.
const MAX_RUN: usize = 3;
const MAX_EXACT_RUN: usize = 6;

/// Longer tokens are hashes, keys, or encoded data, not names anyone says.
const MAX_TERM_LEN: usize = 64;

/// Very common English words, and the folder, log, and web words every screen
/// is full of. One of these is never a term, and a transcript word that is one
/// is never swapped: the model gets them right, and swapping one would break
/// ordinary prose. Compared in lowercase, also without a plural "s".
static COMMON: LazyLock<HashSet<&'static str>> = LazyLock::new(|| {
    [ENGLISH, CALENDAR, FOLDERS, STATUS, LONG_WORDS]
        .concat()
        .into_iter()
        .collect()
});

const ENGLISH: &[&str] = &[
    "the", "be", "to", "of", "and", "a", "in", "that", "have", "i", "it", "for", "not", "on", "with", "he", "as",
    "you", "do", "at", "this", "but", "his", "by", "from", "they", "we", "say", "her", "she", "or", "an", "will", "my",
    "one", "all", "would", "there", "their", "what", "so", "up", "out", "if", "about", "who", "get", "which", "go",
    "me", "when", "make", "can", "like", "time", "no", "just", "him", "know", "take", "people", "into", "year", "your",
    "good", "some", "could", "them", "see", "other", "than", "then", "now", "look", "only", "come", "its", "over",
    "think", "also", "back", "after", "use", "two", "how", "our", "work", "first", "well", "way", "even", "new",
    "want", "because", "any", "these", "give", "day", "most", "us", "is", "are", "was", "were", "been", "has", "had",
    "did", "does", "said", "made", "got", "went", "more", "many", "much", "very", "still", "here", "where", "why",
    "yes", "okay", "off", "down", "own", "too", "each", "same", "few", "such", "both", "those", "through", "while",
    "again", "before", "under", "never", "always", "every", "nothing", "thing", "part", "place", "case", "point",
    "fact", "world", "life", "hand", "house", "left", "right", "last", "long", "great", "little", "big", "old", "high",
    "small", "large", "next", "early", "young", "able", "group", "number", "problem", "let", "put", "keep", "start",
    "run", "try", "call", "ask", "need", "feel", "become", "leave", "show", "turn", "help", "move", "live", "believe",
    "bring", "happen", "write", "sit", "stand", "lose", "pay", "meet", "include", "continue", "set", "learn", "change",
    "lead", "watch", "follow", "stop", "create", "speak", "read", "allow", "add", "spend", "grow", "open", "close",
    "walk", "win", "offer", "remember", "love", "consider", "appear", "buy", "wait", "serve", "send", "expect",
    "build", "stay", "fall", "cut", "reach", "remain", "find", "tell", "seem", "begin", "hear", "play", "talk", "mean",
    "mind", "name", "end", "line", "plan", "word", "text", "file", "fix", "check", "sure", "note", "known", "real",
    "today", "tomorrow", "please", "thanks", "thank", "hello", "hi", "hey", "dot", "should", "may", "might", "must",
    "shall", "being", "having", "doing", "going", "done", "ready", "really", "maybe", "already", "yet", "ago", "away",
    "around", "without", "within", "between", "against", "during", "until", "since", "though", "although", "however",
    "instead", "else", "per", "via", "top", "bottom", "full", "empty", "true", "false", "null", "none", "all", "both",
    "either", "neither",
];

/// Days and months, which already have their capitals.
const CALENDAR: &[&str] = &[
    "monday", "tuesday", "thursday", "friday", "saturday", "sunday", "january", "february", "march", "april", "june",
    "july", "august", "october", "november", "december",
];

/// Folders and the web.
const FOLDERS: &[&str] = &[
    "src", "lib", "bin", "usr", "var", "tmp", "etc", "opt", "home", "user", "project", "document", "download",
    "desktop", "library", "core", "app", "main", "master", "test", "spec", "doc", "dist", "include", "public",
    "private", "static", "asset", "index", "config", "setup", "http", "https", "www", "com", "org", "net", "dev",
    "local", "git", "pm", "am",
];

/// Log and status words, often in capitals.
const STATUS: &[&str] = &[
    "error", "warn", "warning", "info", "debug", "trace", "fatal", "fail", "failed", "failure", "pass", "passed",
    "success", "ok", "todo",
];

/// The words of the lists above too long for rustfmt to pack with the rest.
const LONG_WORDS: &[&str] = &[
    "something",
    "important",
    "different",
    "following",
    "understand",
    "yesterday",
    "therefore",
    "wednesday",
    "september",
    "application",
];

/// Little words that rule out a fuzzy match: "in salt" is not one name, and
/// "a pie" is not `API`.
const FUNCTION_WORDS: &[&str] = &[
    "a", "an", "the", "and", "or", "but", "nor", "so", "to", "of", "in", "on", "at", "by", "for", "from", "with", "as",
    "is", "are", "was", "were", "be", "been", "am", "it", "its", "i", "you", "he", "she", "we", "they", "them", "his",
    "her", "our", "your", "their", "my", "this", "that", "these", "those", "there", "then", "than", "if", "not", "no",
    "do", "does", "did", "has", "have", "had", "will", "would", "can", "could", "should", "what", "which", "who",
    "when", "where", "why", "how", "all", "any", "each", "some", "into", "onto", "up", "out", "off", "over", "under",
    "about",
];

fn common(word: &str) -> bool {
    let word = word.to_ascii_lowercase();
    COMMON.contains(word.as_str()) || word.strip_suffix('s').is_some_and(|single| COMMON.contains(single))
}

/// Replacing these can change the intent, a condition, a quantity or a time.
fn protected_word(word: &str) -> bool {
    const PROTECTED: &[&str] = &[
        "no",
        "not",
        "never",
        "none",
        "without",
        "unless",
        "only",
        "except",
        "before",
        "after",
        "always",
        "can",
        "cannot",
        "must",
        "should",
        "would",
        "could",
        "will",
        "may",
        "might",
        "if",
        "or",
        "and",
        "but",
        "then",
        "zero",
        "one",
        "two",
        "three",
        "four",
        "five",
        "six",
        "seven",
        "eight",
        "nine",
        "ten",
        "eleven",
        "twelve",
        "thirteen",
        "fourteen",
        "fifteen",
        "sixteen",
        "seventeen",
        "eighteen",
        "nineteen",
        "twenty",
        "thirty",
        "forty",
        "fifty",
        "sixty",
        "seventy",
        "eighty",
        "ninety",
        "hundred",
        "thousand",
        "million",
        "billion",
        "today",
        "tomorrow",
        "yesterday",
        "wednesday",
        "september",
    ];
    let lower = word.to_ascii_lowercase();
    PROTECTED.contains(&lower.as_str()) || CALENDAR.contains(&lower.as_str())
}

fn function_word(word: &str) -> bool {
    FUNCTION_WORDS.iter().any(|little| little.eq_ignore_ascii_case(word))
}

/// A word, path, or dotted name as it stands on screen.
struct Token<'a> {
    text: &'a str,
    /// Next to a slash: a folder or file name.
    in_path: bool,
    /// First in its line or sentence, where any word takes a capital.
    opens: bool,
}

fn is_token_char(c: char) -> bool {
    c.is_alphanumeric() || matches!(c, '.' | '_' | '-' | '\'')
}

fn line_tokens(line: &str) -> Vec<Token<'_>> {
    let mut tokens = Vec::new();
    let mut opens = true;
    let mut at = 0;
    while let Some(found) = line[at..].find(is_token_char) {
        let start = at + found;
        if line[at..start].contains(['!', '?', ':', ';']) {
            opens = true;
        }
        let end = line[start..]
            .find(|c| !is_token_char(c))
            .map_or(line.len(), |len| start + len);
        let raw = &line[start..end];
        let text = trimmed(raw);
        if text.chars().any(char::is_alphabetic) {
            let in_path = line[..start].ends_with(['/', '\\']) || line[end..].starts_with(['/', '\\']);
            tokens.push(Token { text, in_path, opens });
            opens = false;
        }
        if raw.ends_with('.') {
            opens = true;
        }
        at = end;
    }
    tokens
}

/// Without the sentence marks around a token, and a possessive "'s".
fn trimmed(raw: &str) -> &str {
    let text = raw.trim_matches(['.', '-', '\'']);
    let text = text.strip_suffix("'s").unwrap_or(text);
    text.trim_end_matches(['.', '-', '\''])
}

/// A line mostly in capitals, "WARNING: DO NOT EDIT", is shouting, not a row
/// of acronyms.
fn shouted(tokens: &[Token]) -> bool {
    let capitals = tokens.iter().filter(|token| all_capitals(token.text)).count();
    capitals >= 3 && capitals * 2 >= tokens.len()
}

fn all_capitals(text: &str) -> bool {
    text.chars().filter(char::is_ascii_alphabetic).count() >= 2 && !text.chars().any(|c| c.is_lowercase())
}

/// "Parakeet": a capital, then lowercase letters only.
fn capitalized(text: &str) -> bool {
    let mut chars = text.chars();
    chars.next().is_some_and(|c| c.is_ascii_uppercase()) && text.len() >= 2 && chars.all(|c| c.is_ascii_lowercase())
}

fn add_terms<'a>(token: &Token<'a>, shouted: bool, tally: &mut Tally<'a>) {
    let text = token.text;
    // Contractions are plain English, and other scripts wait for their own rules.
    if text.len() > MAX_TERM_LEN || !text.is_ascii() || text.contains('\'') {
        return;
    }
    if text.contains('.') {
        let parts: Vec<&str> = text.split('.').collect();
        if dotted(&parts) {
            tally.add(text);
            for part in parts {
                if is_term(part, true, false, shouted) {
                    tally.add(part);
                }
            }
        }
        return;
    }
    if is_term(text, token.in_path, token.opens, shouted) {
        tally.add(text);
    }
}

/// A file or dotted name such as `PLAN.md` or `github.com`, and not "e.g",
/// "v1.2", or "end.The" with its space left out.
fn dotted(parts: &[&str]) -> bool {
    let letters = parts
        .iter()
        .flat_map(|part| part.chars())
        .filter(char::is_ascii_alphabetic)
        .count();
    parts.len() >= 2
        && parts.iter().all(|part| !part.is_empty())
        && parts[0].len() >= 2
        && letters >= 3
        && !parts.last().is_some_and(|last| capitalized(last))
}

fn is_term(text: &str, in_path: bool, opens: bool, shouted: bool) -> bool {
    let letters = text.chars().filter(char::is_ascii_alphabetic).count();
    // "3pm", "2nd", and "10ms" start with their digits; names don't.
    let starts_well = text.chars().next().is_some_and(|c| c.is_ascii_alphabetic() || c == '_');
    if letters == 0 || text.len() < 2 || !starts_well || hash_like(text) {
        return false;
    }
    let has_lower = text.chars().any(|c| c.is_ascii_lowercase());
    let inner_capital = has_lower && text.chars().skip(1).any(|c| c.is_ascii_uppercase());
    let digit = text.chars().any(|c| c.is_ascii_digit());
    // "kebab-case" is a name; "well-known" and "follow-up" are English.
    let joined =
        text.contains('_') || (text.contains('-') && !text.split('-').all(|part| part.len() < 3 || common(part)));
    let acronym = !has_lower && letters >= 2 && !shouted && !common(text);
    if inner_capital || digit || joined || acronym {
        return true;
    }
    if !text.chars().all(|c| c.is_ascii_alphabetic()) || letters < 3 || common(text) {
        return false;
    }
    // A capital that opens a sentence says nothing, so a name has to show up
    // somewhere else too: "Ragab" mid-sentence, or "sawt" in a path.
    in_path || (capitalized(text) && !opens)
}

/// A commit hash or id, such as `c9c3b87`, which nobody dictates.
fn hash_like(text: &str) -> bool {
    text.len() >= 7
        && text.chars().any(|c| c.is_ascii_digit())
        && text.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

#[derive(Default)]
struct Tally<'a> {
    index: HashMap<&'a str, usize>,
    /// Each term, how often it was seen, and where it was first seen.
    counts: Vec<(&'a str, usize, usize)>,
}

impl<'a> Tally<'a> {
    fn add(&mut self, term: &'a str) {
        match self.index.get(term) {
            Some(&at) => self.counts[at].1 += 1,
            None => {
                let at = self.counts.len();
                self.index.insert(term, at);
                self.counts.push((term, 1, at));
            }
        }
    }

    fn ranked(mut self) -> Vec<String> {
        // "Sawt" and "sawt" are one name, written with a capital in prose and
        // without one in a path. The more common spelling stands for both.
        for at in 0..self.counts.len() {
            let (term, count, first) = self.counts[at];
            if count == 0 || !capitalized(term) {
                continue;
            }
            let Some(&other) = self.index.get(term.to_ascii_lowercase().as_str()) else {
                continue;
            };
            let (_, other_count, other_first) = self.counts[other];
            let (keep, drop) = if (count, std::cmp::Reverse(first)) > (other_count, std::cmp::Reverse(other_first)) {
                (at, other)
            } else {
                (other, at)
            };
            self.counts[keep].1 = count + other_count;
            self.counts[keep].2 = first.min(other_first);
            self.counts[drop].1 = 0;
        }
        self.counts.retain(|&(_, count, _)| count > 0);
        self.counts
            .sort_by_key(|&(_, count, first)| (std::cmp::Reverse(count), first));
        self.counts
            .into_iter()
            .take(MAX_TERMS)
            .map(|(term, _, _)| term.to_owned())
            .collect()
    }
}

/// A word of the transcript: its letters and digits, without the marks around
/// them.
struct Word {
    core: Range<usize>,
    /// Marks before the letters: "(salt".
    lead: bool,
    /// Marks after the letters: "salt,".
    trail: bool,
    /// A line break before it.
    after_break: bool,
    /// Latin letters only; other scripts are left alone.
    latin: bool,
}

fn transcript_words(text: &str) -> Vec<Word> {
    let mut words = Vec::new();
    let mut at = 0;
    while let Some(found) = text[at..].find(|c: char| !c.is_whitespace()) {
        let start = at + found;
        let end = text[start..]
            .find(char::is_whitespace)
            .map_or(text.len(), |len| start + len);
        let chunk = &text[start..end];
        let after_break = text[at..start].contains('\n');
        let word = match (chunk.find(char::is_alphanumeric), chunk.rfind(char::is_alphanumeric)) {
            (Some(first), Some(last)) => {
                let last_end = last + chunk[last..].chars().next().map_or(0, char::len_utf8);
                let core = &chunk[first..last_end];
                Word {
                    core: start + first..start + last_end,
                    lead: first > 0,
                    trail: last_end < chunk.len(),
                    after_break,
                    // A flag, handle, path, or inline code is already a literal.
                    latin: core.is_ascii()
                        && core.chars().any(|c| c.is_ascii_alphabetic())
                        && !chunk[..first].contains(['-', '@', '/', '`', '#', '$', '_'])
                        && !chunk[last_end..].contains(['/', '`', '_']),
                }
            }
            // A dash or other mark standing alone ends a run like a comma would.
            _ => Word {
                core: start..start,
                lead: true,
                trail: true,
                after_break,
                latin: false,
            },
        };
        words.push(word);
        at = end;
    }
    words
}

/// Words said as one name: no mark or line break between them.
fn joinable(run: &[Word]) -> bool {
    run.iter().all(|word| word.latin)
        && run
            .windows(2)
            .all(|pair| !pair[0].trail && !pair[1].lead && !pair[1].after_break)
}

/// Neighbours in the same phrase. Never borrow evidence across punctuation,
/// a newline or a literal like a command flag.
fn neighbour<'a>(text: &'a str, words: &[Word], at: usize, offset: isize) -> &'a str {
    let Some(other) = at.checked_add_signed(offset) else {
        return "";
    };
    if other >= words.len() || !joinable(&words[at.min(other)..=at.max(other)]) {
        return "";
    }
    &text[words[other].core.clone()]
}

fn reads_as_prose(text: &str, words: &[Word], at: usize, len: usize, term: &str) -> bool {
    let heard = &text[words[at].core.clone()];
    if len > 1 {
        // "Add a loading indicator" describes a feature. "Create a loading
        // indicator component" can refer to the type LoadingIndicator.
        let generic = matches!(neighbour(text, words, at, -1).to_ascii_lowercase().as_str(), "a" | "an")
            && !term.contains('.')
            && words[at..at + len]
                .iter()
                .all(|word| text[word.core.clone()].bytes().all(|c| c.is_ascii_lowercase()));
        // "User state" is ordinary prose too. Dropping the r to form a
        // React hook needs evidence in the dictation itself.
        let hook = heard.eq_ignore_ascii_case("user")
            && term
                .strip_prefix("use")
                .is_some_and(|tail| tail.starts_with(char::is_uppercase));
        return (generic || hook) && !mentions_code(text, words, at, len);
    }
    if heard.eq_ignore_ascii_case(term) {
        return false;
    }
    if all_capitals(term) && capitalized(heard) {
        // Prefer a person's name to a similar sounding acronym unless
        // the speaker actually mentions a technical use of it.
        let before = neighbour(text, words, at, -1).to_ascii_lowercase();
        let after = neighbour(text, words, at, 1).to_ascii_lowercase();
        return !matches!(
            before.as_str(),
            "parse" | "serialize" | "encode" | "decode" | "valid" | "invalid"
        ) && !matches!(
            after.as_str(),
            "payload" | "schema" | "parser" | "object" | "format" | "array" | "response" | "string" | "file" | "data"
        );
    }
    if heard.eq_ignore_ascii_case("salt") {
        return (-4..=4).any(|offset| {
            matches!(
                neighbour(text, words, at, offset).to_ascii_lowercase().as_str(),
                "taste" | "pepper" | "soup" | "dinner" | "recipe" | "pinch" | "teaspoon" | "sugar" | "cooking"
            )
        });
    }
    false
}

/// "Ask Cloud Code to…" addresses an assistant. "Deploy our cloud code"
/// describes software, even when it is said in a chat with that assistant.
/// Decide separately for each mention, without making "cloud" an alias.
fn names_assistant(text: &str, words: &[Word], at: usize, shown: &Shown, app: Option<&str>) -> bool {
    let first = &text[words[at].core.clone()];
    if !["cloud", "claud", "claude", "clawed", "clod"]
        .iter()
        .any(|name| first.eq_ignore_ascii_case(name))
        || !neighbour(text, words, at, 1).eq_ignore_ascii_case("code")
    {
        return false;
    }
    let near = |offset| neighbour(text, words, at, offset).to_ascii_lowercase();
    let before = near(-1);
    if before == "google" {
        return false;
    }
    if first.eq_ignore_ascii_case("claude")
        || matches!(
            before.as_str(),
            "ask" | "asking" | "tell" | "telling" | "prompt" | "prompting"
        )
    {
        return true;
    }
    if shown.contains("cloud code")
        || matches!(
            before.as_str(),
            "our" | "your" | "my" | "their" | "the" | "this" | "that" | "deploy" | "write"
        )
        || (-3..=5).any(|i| {
            matches!(
                near(i).as_str(),
                "aws" | "azure" | "gcp" | "serverless" | "infrastructure" | "terraform" | "kubernetes" | "deployed"
            )
        })
    {
        return false;
    }
    if (-3..=5).any(|i| matches!(near(i).as_str(), "codex" | "anthropic" | "copilot" | "sonnet" | "opus")) {
        return true;
    }
    if matches!(before.as_str(), "use" | "using")
        && near(2) == "to"
        && matches!(near(3).as_str(), "refactor" | "debug" | "review" | "fix" | "rewrite")
    {
        return true;
    }
    let assistant = app == Some("com.anthropic.claudefordesktop")
        || shown.contains("claude code")
        || shown.contains("claude") && (shown.contains("anthropic") || shown.exact.contains("claude"));
    assistant
        && (before.is_empty()
            || matches!(
                before.as_str(),
                "open" | "launch" | "try" | "run" | "use" | "using" | "with" | "to" | "in" | "from" | "via" | "install"
            ))
}

/// Only high-confidence confusions with a local grammatical or technical cue.
/// Use the spelling on screen as a veto, never as the sole reason for a change.
fn supported_spelling(text: &str, words: &[Word], at: usize, shown: &Shown) -> Option<(usize, &'static str)> {
    let word = &words[at];
    let heard = &text[word.core.clone()];
    let lower = heard.to_ascii_lowercase();
    if !word.latin || all_capitals(heard) || shown.contains(&lower) {
        return None;
    }
    let near = |offset| neighbour(text, words, at, offset).to_ascii_lowercase();
    let modifier = || match near(-1).as_str() {
        "the" | "this" | "that" | "my" | "our" | "your" => near(-2),
        other => other.to_owned(),
    };
    let (count, spelling) = match lower.as_str() {
        "cash"
            if matches!(
                modifier().as_str(),
                "redis" | "browser" | "invalidate" | "flush" | "purge"
            ) || matches!(
                near(1).as_str(),
                "invalidation" | "expiry" | "expiration" | "miss" | "hits" | "ttl"
            ) || matches!(near(1).as_str(), "is" | "isn't" | "isn’t" | "not")
                && matches!(near(2).as_str(), "expiring" | "invalidated" | "stale") =>
        {
            (1, "cache")
        }
        "meat"
            if matches!(near(-1).as_str(), "we" | "let's" | "should" | "could" | "can" | "to")
                && matches!(
                    near(1).as_str(),
                    "at" | "in" | "on" | "outside" | "after" | "tomorrow" | "today" | "later"
                ) =>
        {
            (1, "meet")
        }
        "brunch" if matches!(modifier().as_str(), "rebase" | "merge" | "git" | "checkout") => (1, "branch"),
        "pole" if near(1) == "request" && shown.contains("pull request") => (1, "pull"),
        "middleway" if matches!(near(-1).as_str(), "authentication" | "auth" | "express") => (1, "middleware"),
        "middle"
            if near(1) == "way"
                && matches!(near(-1).as_str(), "authentication" | "auth" | "express")
                && !shown.contains("middle way") =>
        {
            (2, "middleware")
        }
        "web" if near(1) == "hook" && !shown.contains("web hook") => (2, "webhook"),
        "wet"
            if near(1) == "hook"
                && !shown.contains("wet hook")
                && (-4..=7).any(|i| {
                    matches!(
                        near(i).as_str(),
                        "endpoint" | "event" | "payload" | "payment" | "retry" | "signature"
                    )
                }) =>
        {
            (2, "webhook")
        }
        _ => return None,
    };
    shown.contains(spelling).then_some((count, spelling))
}

fn mentions_code(text: &str, words: &[Word], at: usize, len: usize) -> bool {
    words[at.saturating_sub(3)..(at + len + 3).min(words.len())]
        .iter()
        .any(|word| {
            let word = text[word.core.clone()].to_ascii_lowercase();
            word.contains('.')
                || matches!(
                    word.as_str(),
                    "react"
                        | "hook"
                        | "hooks"
                        | "component"
                        | "class"
                        | "method"
                        | "type"
                        | "struct"
                        | "import"
                        | "function"
                        | "call"
                        | "console"
                        | "refactor"
                        | "useeffect"
                )
        })
}

/// "App dot tee ess ex" has too many words for ordinary matching. Consume
/// the whole spelling before looking it up so App.ts can't eat part of App.tsx.
fn spelled_file(text: &str, words: &[Word], terms: &[String]) -> Option<(usize, String)> {
    if words.len() < 4 || !text[words[1].core.clone()].eq_ignore_ascii_case("dot") {
        return None;
    }
    let mut extension = String::new();
    for word in &words[2..] {
        let letter = match text[word.core.clone()].to_ascii_lowercase().as_str() {
            "ay" => 'a',
            "bee" => 'b',
            "see" => 'c',
            "dee" => 'd',
            "ee" => 'e',
            "eff" => 'f',
            "gee" => 'g',
            "aitch" => 'h',
            "eye" => 'i',
            "jay" => 'j',
            "kay" => 'k',
            "el" => 'l',
            "em" => 'm',
            "en" => 'n',
            "oh" => 'o',
            "pee" => 'p',
            "cue" => 'q',
            "ar" => 'r',
            "ess" => 's',
            "tee" => 't',
            "you" => 'u',
            "vee" => 'v',
            "ex" => 'x',
            "why" => 'y',
            "zee" | "zed" => 'z',
            letter if letter.len() == 1 && letter.as_bytes()[0].is_ascii_alphabetic() => letter.as_bytes()[0] as char,
            _ => break,
        };
        extension.push(letter);
        if word.trail || extension.len() > 5 {
            break;
        }
    }
    let count = 2 + extension.len();
    if !(2..=5).contains(&extension.len()) || !joinable(&words[..count]) {
        return None;
    }
    let file = format!("{}.{extension}", &text[words[0].core.clone()]);
    let mut matches = terms.iter().filter(|term| term.eq_ignore_ascii_case(&file));
    let name = matches.next()?;
    matches.next().is_none().then(|| (count, name.clone()))
}

/// Words on screen, for telling a word the user meant from a mishearing.
struct Shown<'a> {
    exact: HashSet<&'a str>,
    lower: HashSet<String>,
    /// Store each line once instead of allocating all possible word groups.
    lines: String,
}

impl<'a> Shown<'a> {
    fn new(screen: &'a str) -> Self {
        let mut exact = HashSet::new();
        let mut lower = HashSet::new();
        let mut lines = String::with_capacity(screen.len());
        for line in screen.lines() {
            lines.push(' ');
            for token in line_tokens(line) {
                exact.insert(token.text);
                let word = token.text.to_lowercase();
                lines.push_str(&word);
                lines.push(' ');
                lower.insert(word);
            }
            lines.push('\n');
        }
        Self { exact, lower, lines }
    }

    fn contains(&self, phrase: &str) -> bool {
        match phrase.split_once(' ') {
            None => self.lower.contains(phrase),
            Some((first, _)) => self.lower.contains(first) && self.lines.contains(&format!(" {phrase} ")),
        }
    }
}

/// The term that `heard` should be, if any. `None` also when `heard` is fine as
/// it is; `Some` of `heard` itself when it already is a term.
fn best_term<'t>(heard: &[&str], terms: &'t [String], forms: &[Spoken], shown: &Shown) -> Option<&'t str> {
    if terms.is_empty() || heard.iter().any(|word| protected_word(word)) {
        return None;
    }
    let guarded = match heard {
        [word] => common(word),
        _ => heard.iter().any(|word| function_word(word)),
    };
    let said = heard.join(" ");
    let on_screen = shown.contains(&said.to_ascii_lowercase());
    if guarded || heard.len() > MAX_RUN {
        if heard.len() < 3 || on_screen {
            return None;
        }
        // "Send that to me" is usually a request. "Read me dot md" is
        // explicitly spelling a filename.
        let pronoun = heard.iter().any(|word| {
            matches!(
                word.to_ascii_lowercase().as_str(),
                "i" | "you" | "me" | "we" | "they" | "he" | "she" | "us" | "them"
            )
        });
        if pronoun && !heard.iter().any(|word| word.eq_ignore_ascii_case("dot")) {
            return None;
        }
        let letters = heard.concat().to_ascii_lowercase();
        let mut candidates = terms.iter().zip(forms).filter(|(term, form)| {
            (term.contains(['.', '_', '-']) || term.chars().skip(1).any(|c| c.is_ascii_uppercase()))
                && form.variants.iter().any(|variant| variant.letters == letters)
        });
        let (term, _) = candidates.next()?;
        return candidates.next().is_none().then_some(term.as_str());
    }
    // A recognizer may split a name even if its displayed spelling has
    // no internal capitals. Require all its letters, a name-like reading
    // and no competing visible spelling of the phrase.
    let joined = (heard.len() > 1
        && !on_screen
        && heard[0].starts_with(char::is_uppercase)
        && heard.iter().all(|part| part.bytes().all(|c| c.is_ascii_alphabetic())))
    .then(|| heard.concat());
    let form = Spoken::new(&said);
    let mut best: Option<((u8, usize), usize)> = None;
    let mut tied = false;
    for (at, (term, term_form)) in terms.iter().zip(forms).enumerate() {
        let score = if *term == said {
            return Some(term);
        } else if term.eq_ignore_ascii_case(&said) {
            // Only the case differs, which matters for `GitHub` and `JSON` but
            // not for "Parakeet", whose capital may be the sentence's.
            let internal_capital = |s: &str| s.chars().skip(1).any(|c| c.is_ascii_uppercase());
            if shown.exact.contains(said.as_str())
                || !(internal_capital(term) || capitalized(term) && internal_capital(&said))
            {
                continue;
            }
            (1, 0)
        } else if joined.as_ref().is_some_and(|s| term.eq_ignore_ascii_case(s)) && capitalized(term) {
            (2, 0)
        } else {
            if on_screen || heard.len() > term_form.most_words {
                continue;
            }
            match form.like(term_form) {
                Some(distance) => (2, distance),
                None => continue,
            }
        };
        if best.is_none_or(|(best_score, _)| score < best_score) {
            best = Some((score, at));
            tied = false;
        } else if best.is_some_and(|(best_score, _)| score == best_score) {
            tied = true;
        }
    }
    if tied {
        return None;
    }
    best.map(|(_, at)| terms[at].as_str())
}

/// A lowercase term in place of a capitalized word keeps the capital: "Salt
/// is" becomes "Sawt is".
fn in_case_of(term: &str, heard: &str) -> String {
    let opens_capital = heard.chars().next().is_some_and(|c| c.is_ascii_uppercase());
    if opens_capital && term.chars().all(|c| c.is_ascii_lowercase()) {
        let mut chars = term.chars();
        return chars
            .next()
            .map(|c| c.to_ascii_uppercase())
            .into_iter()
            .chain(chars)
            .collect();
    }
    term.to_owned()
}

/// How a word, a run of words, or a term is said.
struct Spoken {
    /// With "dot" said, and without: "plan dot md" and "plan md".
    variants: Vec<Variant>,
    /// Words as written, split at spaces only.
    tokens: usize,
    /// A single word in capitals, such as `JSON`, said as a word or spelled out.
    acronym: bool,
    latin: bool,
    /// Lowercase letters and digits, for comparing other scripts.
    plain: String,
    /// The most words it is said in.
    most_words: usize,
}

struct Variant {
    letters: String,
    /// The sound key of each word, joined, and of all the letters at once.
    keys: [String; 2],
}

impl Spoken {
    fn new(text: &str) -> Self {
        let (with_dots, without) = spoken_words(text);
        let mut variants = vec![Variant::new(&with_dots)];
        if without.len() != with_dots.len() {
            variants.push(Variant::new(&without));
        }
        let tokens = text.split_whitespace().count();
        Self {
            variants,
            tokens,
            acronym: tokens == 1 && all_capitals(text) && text.chars().all(|c| c.is_ascii_alphanumeric()),
            latin: text.is_ascii(),
            plain: text
                .chars()
                .filter(|c| c.is_alphanumeric())
                .flat_map(char::to_lowercase)
                .collect(),
            most_words: with_dots.len(),
        }
    }

    /// How far apart the two are in letters if they sound alike, 0 for the
    /// same letters.
    fn like(&self, other: &Spoken) -> Option<usize> {
        if !self.latin || !other.latin {
            return (!self.plain.is_empty() && self.plain == other.plain).then_some(0);
        }
        // Splitting a name into words, or saying an acronym as a word, takes
        // more liberties with the vowels: "get hub", "jason".
        let loose = self.tokens != other.tokens || self.acronym || other.acronym;
        self.variants
            .iter()
            .flat_map(|ours| other.variants.iter().filter_map(move |theirs| ours.like(theirs, loose)))
            .min()
    }
}

impl Variant {
    fn new(words: &[String]) -> Self {
        let mut each = String::new();
        for word in words {
            for code in sound_key(word).chars() {
                push_code(&mut each, code);
            }
        }
        let letters = words.concat();
        let whole = sound_key(&letters);
        Self {
            letters,
            keys: [each, whole],
        }
    }

    fn like(&self, other: &Variant, loose: bool) -> Option<usize> {
        if self.letters.is_empty() || other.letters.is_empty() {
            return None;
        }
        if self.letters == other.letters {
            return Some(0);
        }
        if self
            .letters
            .bytes()
            .filter(u8::is_ascii_digit)
            .ne(other.letters.bytes().filter(u8::is_ascii_digit))
        {
            return None;
        }
        // Three letters leave too little to tell a mishearing from another
        // word: "cat" and "cut", "the" and "then". That also rules out "hanks"
        // for "hex"; nothing safe here gets that one.
        let shortest = self.letters.len().min(other.letters.len());
        if shortest < 4 {
            return None;
        }
        // Two plain words of up to six letters that differ only in vowels are
        // two words, "cast" and "cost", "letter" and "litter".
        let limit = match (loose, shortest) {
            (true, ..=6) => 1,
            (true, ..=10) => 2,
            (true, _) => 3,
            (false, ..=6) => 0,
            (false, _) => 1,
        };
        if self.letters.len().abs_diff(other.letters.len()) > limit.max(1) {
            return None;
        }
        let distance = levenshtein(self.letters.as_bytes(), other.letters.as_bytes());
        let same_sounds = !self.keys[0].is_empty() && (self.keys[0] == other.keys[0] || self.keys[1] == other.keys[1]);
        if same_sounds && distance <= limit {
            return Some(distance);
        }
        // A name said as several words loses or gains a letter at a seam the
        // sounds can't see: "user state" for `useState`. One letter in eight
        // is still the same name.
        if loose && shortest >= 8 && distance == 1 {
            return Some(1);
        }
        (distance == 1 && dark_l(&self.letters, &other.letters)).then_some(1)
    }
}

/// An L after the first letter said as a W or U, the one consonant change let
/// through: "salt" for "sawt". Other single changes make other words, "test"
/// and "best", "cart" and "card".
fn dark_l(ours: &str, theirs: &str) -> bool {
    if ours.len() != theirs.len() {
        return false;
    }
    let Some(at) = ours.bytes().zip(theirs.bytes()).position(|(a, b)| a != b) else {
        return false;
    };
    let pair = (ours.as_bytes()[at], theirs.as_bytes()[at]);
    at > 0 && matches!(pair, (b'l', b'w' | b'u') | (b'w' | b'u', b'l'))
}

/// The words `text` is said in, lowercase: `useState` is "use state", and
/// `PLAN.md` is "plan dot md", or "plan md" in the second list.
fn spoken_words(text: &str) -> (Vec<String>, Vec<String>) {
    let mut with_dots = Vec::new();
    let mut without = Vec::new();
    for token in text.split_whitespace() {
        let mut said_any = false;
        for (at, piece) in token.split('.').enumerate() {
            let words: Vec<String> = piece
                .split(|c: char| !c.is_ascii_alphanumeric())
                .filter(|part| !part.is_empty())
                .flat_map(camel_words)
                .collect();
            if words.is_empty() {
                continue;
            }
            if at > 0 && said_any {
                with_dots.push("dot".to_owned());
            }
            said_any = true;
            with_dots.extend(words.iter().cloned());
            without.extend(words);
        }
    }
    (with_dots, without)
}

/// `useState` as "use" and "state", `JSONParser` as "json" and "parser", and
/// `gpt4` as "gpt" and "4". `part` is ASCII letters and digits.
fn camel_words(part: &str) -> Vec<String> {
    let bytes = part.as_bytes();
    let mut words = Vec::new();
    let mut start = 0;
    for at in 1..bytes.len() {
        let (before, here) = (bytes[at - 1], bytes[at]);
        let next_lower = bytes.get(at + 1).is_some_and(u8::is_ascii_lowercase);
        let split = (here.is_ascii_uppercase() && (before.is_ascii_lowercase() || before.is_ascii_digit()))
            || (here.is_ascii_uppercase() && before.is_ascii_uppercase() && next_lower)
            || here.is_ascii_digit() != before.is_ascii_digit();
        if split {
            words.push(part[start..at].to_ascii_lowercase());
            start = at;
        }
    }
    words.push(part[start..].to_ascii_lowercase());
    words
}

/// A short code for how a lowercase word sounds, in the spirit of Metaphone:
/// consonant sounds in order, with letters that spell the same sound sharing a
/// code and vowels dropped after the first letter. "jason" and "json" share
/// one, and so do "get hub" and "git hub".
fn sound_key(word: &str) -> String {
    let bytes = word.as_bytes();
    let vowel = |at: usize| matches!(bytes.get(at), Some(b'a' | b'e' | b'i' | b'o' | b'u' | b'y'));
    let mut key = String::new();
    let mut at = 0;
    while at < bytes.len() {
        let mut step = 1;
        let code = match (bytes[at], bytes.get(at + 1).copied()) {
            (b'a' | b'e' | b'i' | b'o' | b'u', _) => (at == 0).then_some('A'),
            (b'y', _) if vowel(at + 1) => Some('Y'),
            (b'y', _) => (at == 0).then_some('A'),
            (b'w', Some(b'h')) => {
                step = 2;
                vowel(at + 2).then_some('W')
            }
            (b'w', Some(b'r')) | (b'k' | b'g' | b'p', Some(b'n')) if at == 0 => None,
            // Said only before a vowel: "sawt" has no W sound, "hub" has an H.
            (b'w', _) => vowel(at + 1).then_some('W'),
            (b'h', _) => vowel(at + 1).then_some('H'),
            (b'p', Some(b'h')) => {
                step = 2;
                Some('F')
            }
            (b's' | b'c', Some(b'h')) => {
                step = 2;
                Some('X')
            }
            (b't', Some(b'h')) => {
                step = 2;
                Some('θ')
            }
            (b'g', Some(b'h')) => {
                step = 2;
                (at == 0).then_some('G')
            }
            (b'c', Some(b'e' | b'i' | b'y')) | (b'z', _) => Some('S'),
            (b'c' | b'k' | b'q', _) => Some('K'),
            (b'x', _) => {
                if at > 0 {
                    push_code(&mut key, 'K');
                }
                Some('S')
            }
            (other, _) => Some(char::from(other.to_ascii_uppercase())),
        };
        if let Some(code) = code {
            push_code(&mut key, code);
        }
        at += step;
    }
    key
}

/// A doubled sound is said once: "ll", "ck", "state".
fn push_code(key: &mut String, code: char) {
    if !key.ends_with(code) {
        key.push(code);
    }
}

fn levenshtein(ours: &[u8], theirs: &[u8]) -> usize {
    let mut row: Vec<usize> = (0..=theirs.len()).collect();
    for (at, &a) in ours.iter().enumerate() {
        let mut diagonal = row[0];
        row[0] = at + 1;
        for (to, &b) in theirs.iter().enumerate() {
            let above = row[to + 1];
            row[to + 1] = (diagonal + usize::from(a != b)).min(above + 1).min(row[to] + 1);
            diagonal = above;
        }
    }
    row[theirs.len()]
}

#[cfg(test)]
mod tests {
    use std::time::{Duration, Instant};

    use super::{MAX_TERMS, Shown, fit, fit_in_app, sounds_alike, terms};

    /// A terminal running Claude Code in the sawt project.
    const SCREEN: &str = "ahmed@mac ~/Projects/sawt (main) $ claude
> Read PLAN.md and fix the useState hook in src/App.tsx
⏺ Reading PLAN.md…
  The GitHub action posts JSON to the webhook.
  Run cargo test in ~/Projects/sawt/core before pushing to GitHub.";

    fn owned(terms: &[&str]) -> Vec<String> {
        terms.iter().map(|term| (*term).to_owned()).collect()
    }

    fn fitted(text: &str, screen: &str) -> String {
        fit(text, &terms(screen), screen)
    }

    #[test]
    fn a_terminal_does_not_decide_what_the_speaker_meant() {
        let screen = "Using Neovim in Rex";
        for phrase in [
            "Start a new event, please.",
            "Start a new event at noon.",
            "Start a new VM, please.",
            "Start a new Vim plugin.",
            "Start near him, please.",
            "Start Vim, please.",
            "Type `neo vim`.",
            "Start Neo, Vim and Emacs.",
            "Start Neo\nVim.",
        ] {
            assert_eq!(
                fit_in_app(phrase, &terms(screen), screen, Some("com.superlogical.rex")),
                phrase
            );
        }
        for literal in [
            "Start Neo Vim, please.",
            "Open Neavim.",
            "Start neovim, please.",
            "Check my vim keybindings.",
        ] {
            assert_eq!(fitted(literal, ""), literal);
        }
    }

    #[test]
    fn isolated_names_supply_hints_without_promoting_sentence_openers() {
        assert_eq!(
            terms("Neovim\nDatadog\nThe\nDebugging the tests.\nFinished."),
            owned(&["Neovim", "Datadog"])
        );
        assert_eq!(fitted("Start Neo Vim, please.", "Neovim"), "Start Neovim, please.");
        assert_eq!(fitted("Start NeoVim, please.", "Neovim"), "Start Neovim, please.");
        assert_eq!(fitted("Open Post man.", "Launch Postman"), "Open Postman.");
        assert_eq!(fitted("Try Data dog.", "Connect Datadog"), "Try Datadog.");
        assert_eq!(fitted("Try Data dog.", "Connect Datadog and Data dog"), "Try Data dog.");
        assert_eq!(
            fitted("The post man arrived.", "Launch Postman"),
            "The post man arrived."
        );
    }

    #[test]
    fn assistant_names_follow_the_request_and_the_local_context() {
        assert_eq!(
            fit_in_app("Open Cloud Code.", &[], "", Some("com.anthropic.claudefordesktop")),
            "Open Claude Code."
        );
        for (said, screen, expected) in [
            (
                "Tell Cloud Code to run the tests.",
                "",
                "Tell Claude Code to run the tests.",
            ),
            ("Ask cloud code for help.", "Terminal", "Ask Claude Code for help."),
            (
                "Please open Cloud Code.",
                "Claude Code — ~/Projects/sawt",
                "Please open Claude Code.",
            ),
            ("Switch to claud code.", "Anthropic • Claude", "Switch to Claude Code."),
            ("Use Claude code to fix it.", "", "Use Claude Code to fix it."),
            ("Try cloud code.", "claude --resume", "Try Claude Code."),
            ("Open cloud code.", "$ claude", "Open Claude Code."),
            ("Use cloud code to debug this.", "", "Use Claude Code to debug this."),
            (
                "Ask Cloud Code to help.",
                "Deploy our cloud code",
                "Ask Claude Code to help.",
            ),
            (
                "Compare Cloud Code and Codex.",
                "Coding agents",
                "Compare Claude Code and Codex.",
            ),
            (
                "Ask Cloud Code to inspect our cloud code.",
                "Claude Code",
                "Ask Claude Code to inspect our cloud code.",
            ),
        ] {
            assert_eq!(fitted(said, screen), expected, "{said} / {screen}");
        }
    }

    #[test]
    fn visible_phrases_require_whole_words_on_one_line() {
        let shown = Shown::new("pull requests\nPretty pull\nrequest\nClaude Code — Terminal\nget user by id");
        assert!(shown.contains("claude code"));
        assert!(shown.contains("get user by id"));
        assert!(!shown.contains("pull request"));
        assert!(!shown.contains("claude cod"));
        assert!(!shown.contains("ty pull"));
    }

    #[test]
    fn assistant_context_preserves_infrastructure_and_literal_text() {
        let screen = "Claude Code — coding assistant";
        for said in [
            "Deploy the cloud code to AWS.",
            "Our cloud code runs on Amazon Web Services.",
            "Update the cloud code for Azure.",
            "Google Cloud Code",
            "Cloud code for infrastructure.",
            "Keep this in the cloud.",
            "Cloud, code and data.",
            "Type `cloud code` here.",
            "Cloud\ncode",
            "cloud code.js",
            "Copy /cloud code",
            "Spell C L O U D code.",
            "How is the cloud code deployed?",
            "My cloud code is broken.",
        ] {
            assert_eq!(fitted(said, screen), said, "{said}");
        }
        for screen in [
            "",
            "Terminal",
            "Google Cloud Code",
            "Claude Code versus Google Cloud Code",
        ] {
            assert_eq!(fitted("Open Cloud Code.", screen), "Open Cloud Code.");
        }
    }

    #[test]
    fn names_on_screen_replace_what_they_sound_like() {
        assert_eq!(
            fitted(
                "Open plan dot md in salt, then use state and push the jason to get hub.",
                SCREEN
            ),
            "Open PLAN.md in sawt, then useState and push the JSON to GitHub."
        );
        assert_eq!(
            fitted("Salt is ready, plan md too", SCREEN),
            "Sawt is ready, PLAN.md too"
        );
        assert_eq!(
            fitted("deploy kubernetis", "deploy to Kubernetes now"),
            "deploy Kubernetes"
        );
        assert_eq!(
            fitted("rename it to snake case", "let snake_case = 1;"),
            "rename it to snake_case"
        );
        assert_eq!(
            fitted("Console.log user state.", "const x = useState();"),
            "Console.log useState."
        );
    }

    #[test]
    fn a_difference_in_case_alone_is_fixed_for_names_with_inner_capitals() {
        assert_eq!(fitted("push the json to github", SCREEN), "push the JSON to GitHub");
        // A plain capital may be the sentence's own, so "parakeet" stays.
        assert_eq!(fitted("a parakeet sat", "We use Parakeet here."), "a parakeet sat");
    }

    #[test]
    fn marks_spacing_and_lines_around_a_swap_stay() {
        let screen = "cd ~/Projects/sawt && open PLAN.md";
        assert_eq!(fitted("(salt) and salt.", screen), "(sawt) and sawt.");
        assert_eq!(fitted("\"plan dot md\",\n  salt?", screen), "\"PLAN.md\",\n  sawt?");
        assert_eq!(fitted("salt  —  salt\t\n", screen), "sawt  —  sawt\t\n");
    }

    #[test]
    fn runs_do_not_cross_marks_or_lines() {
        assert_eq!(fitted("use, state", SCREEN), "use, state");
        assert_eq!(fitted("get\nhub", SCREEN), "get\nhub");
        assert_eq!(fitted("plan dot. md", SCREEN), "plan dot. md");
    }

    #[test]
    fn a_word_that_is_on_screen_is_left_alone() {
        let screen = "~/Projects/sawt\nAdd salt to taste.";
        assert!(terms(screen).contains(&"sawt".to_owned()));
        assert_eq!(fitted("more salt please", screen), "more salt please");
        assert_eq!(fitted("I plan to read PLAN.md", SCREEN), "I plan to read PLAN.md");
    }

    #[test]
    fn equally_good_spellings_do_not_depend_on_screen_order() {
        for screen in ["useState use_state", "use_state useState"] {
            assert_eq!(fitted("Check use state.", screen), "Check use state.");
        }
    }

    #[test]
    fn a_nearby_name_cannot_change_a_version_or_a_flag() {
        assert_eq!(fitted("Do not deploy.", "doNotDeploy()"), "Do not deploy.");
        let screen = "Refactor useStateV2 and update JSON.";
        assert_eq!(
            fitted("Keep use state v1 and --jason.", screen),
            "Keep use state v1 and --jason."
        );
    }

    #[test]
    fn spelled_out_file_extensions_work_only_for_names_on_screen() {
        assert_eq!(
            fitted(
                "Open app dot tee ess ex and plan dot em dee.",
                "src/App.tsx and PLAN.md"
            ),
            "Open App.tsx and PLAN.md."
        );
        assert_eq!(
            fitted("Open app dot tee ess ex.", "src/App.ts"),
            "Open app dot tee ess ex."
        );
    }

    #[test]
    fn exact_long_identifiers_can_include_connecting_words() {
        let screen = "export function getUserById()\nREADME.md\nuser_id";
        assert_eq!(
            fitted("Check get user by ID in read me dot md.", screen),
            "Check getUserById in README.md."
        );
        assert_eq!(fitted("Please get user by name.", screen), "Please get user by name.");
        assert_eq!(fitted("Read me a story.", screen), "Read me a story.");
    }

    #[test]
    fn addressing_a_person_does_not_turn_their_name_into_an_acronym() {
        assert_eq!(
            fitted("Ask Jason to send the report.", SCREEN),
            "Ask Jason to send the report."
        );
        assert_eq!(
            fitted("Message Jason about the jason.", SCREEN),
            "Message Jason about the JSON."
        );
    }

    #[test]
    fn screen_names_do_not_override_everyday_sentences() {
        for text in [
            "Jason will call you after lunch.",
            "I spoke to Jason about the release.",
            "Can you send that to me today?",
            "Add some salt to the soup.",
            "Do we have enough salt for dinner?",
        ] {
            assert_eq!(fitted(text, "JSON sendThatToMe() ~/Projects/sawt"), text);
        }
        assert_eq!(
            fitted("Check the Jason payload in the response.", SCREEN),
            "Check the JSON payload in the response."
        );
        assert_eq!(fitted("Fix salt dictation.", SCREEN), "Fix sawt dictation.");
    }

    #[test]
    fn quick_corrections_require_both_local_wording_and_visible_evidence() {
        let screen = "Clear the Redis cache. Rebase your branch. Open a pull request. Let's meet. Retry the webhook. Auth middleware.";
        for (speech, expected) in [
            ("The cash isn't expiring.", "The cache isn't expiring."),
            ("Don't invalidate the cash.", "Don't invalidate the cache."),
            ("Rebase this brunch.", "Rebase this branch."),
            ("Check the pole request.", "Check the pull request."),
            ("Update the auth middleway.", "Update the auth middleware."),
            (
                "Refactor the authentication middle way.",
                "Refactor the authentication middleware.",
            ),
            (
                "Fix the wet hook and keep the payment retry logic unchanged.",
                "Fix the webhook and keep the payment retry logic unchanged.",
            ),
            ("Could we meat tomorrow?", "Could we meet tomorrow?"),
            ("Please fix the web hook.", "Please fix the webhook."),
        ] {
            assert_eq!(fitted(speech, screen), expected);
            assert_eq!(fitted(speech, "Change the draft."), speech);
        }
        for speech in [
            "Can we meet for brunch?",
            "We should buy meat tomorrow.",
            "I paid in cash for the server.",
            "Please clear the --cash flag.",
            "I want the web, hook and cable.",
            "Hang the wet hook by the door.",
            "We found a middle way.",
            "Test the wet hook.",
            "This is the authentication middle, way over there.",
            "He bought a new fishing pole.",
        ] {
            assert_eq!(fitted(speech, screen), speech);
        }
        assert_eq!(fitted("Clear the cash.", "cash or cache"), "Clear the cash.");
    }

    #[test]
    fn a_user_and_a_hook_are_different_in_the_same_discussion() {
        let screen = "Fix the React useState hook.";
        assert_eq!(fitted("Fix the user state hook.", screen), "Fix the useState hook.");
        let prose = "Check the user state in the database.";
        assert_eq!(fitted(prose, screen), prose);
    }

    #[test]
    fn generic_nouns_stay_separate_without_a_code_cue() {
        let screen = "LoadingIndicator.tsx, ErrorMessage.tsx, ShippingAddress.swift";
        for sentence in [
            "Add a loading indicator while the image loads.",
            "I got an error message.",
            "Can you send a shipping address?",
        ] {
            assert_eq!(fitted(sentence, screen), sentence);
        }
        assert_eq!(
            fitted("Create a loading indicator component.", screen),
            "Create a LoadingIndicator component."
        );
        assert_eq!(
            fitted("Refactor the error message.", screen),
            "Refactor the ErrorMessage."
        );
    }

    #[test]
    fn common_words_are_never_replaced() {
        let terms = owned(&["THEN", "Cat", "AND", "Endd", "Whyle", "Best_test", "Thee", "Fil"]);
        let text = "Then the cat and the end, while we test the file.";
        assert_eq!(fit(text, &terms, ""), text);
    }

    #[test]
    fn text_without_sound_alikes_comes_back_byte_for_byte() {
        let text = "  We shipped it on Tuesday,\n\tthen  went home…  ";
        assert_eq!(fitted(text, SCREEN), text);
        assert_eq!(fit(text, &[], SCREEN), text);
        assert_eq!(fit("salt", &[], SCREEN), "salt");
        assert_eq!(fitted("", SCREEN), "");
    }

    #[test]
    fn other_scripts_are_left_as_they_are() {
        let text = "أرسل الملف إلى salt من فضلك.";
        assert_eq!(fitted(text, SCREEN), "أرسل الملف إلى sawt من فضلك.");
        let arabic = "مرحبا بالعالم، كيف حالك؟";
        assert_eq!(fitted(arabic, SCREEN), arabic);
        assert_eq!(
            terms("مرحبا بالعالم useState café Ragab"),
            owned(&["useState", "Ragab"])
        );
    }

    #[test]
    fn terms_come_most_seen_first() {
        let screen = "call useState here\nuseState GitHub and PLAN.md\nthen useState and GitHub";
        // `PLAN` alone is the English "plan", so only `PLAN.md` counts.
        assert_eq!(terms(screen), owned(&["useState", "GitHub", "PLAN.md"]));
    }

    #[test]
    fn terms_are_names_not_english() {
        let screen = "The core API is in src and docs.\n\
                      I asked Ragab about Parakeet and the Whisper models today.\n\
                      Run gpt4 with v2 on snake_case, kebab-case, and well-known files in ~/Projects/sawt/core.\n\
                      Finished release in 3pm, the 2nd time, at c9c3b87.";
        assert_eq!(
            terms(screen),
            owned(&[
                "API",
                "Ragab",
                "Parakeet",
                "Whisper",
                "gpt4",
                "v2",
                "snake_case",
                "kebab-case",
                "sawt"
            ])
        );
    }

    #[test]
    fn terms_skip_shouting_and_log_words() {
        assert!(terms("WARNING: DO NOT EDIT THIS GENERATED FILE").is_empty());
        assert_eq!(terms("ERROR: bad JSON in config"), owned(&["JSON"]));
    }

    #[test]
    fn a_name_with_a_sentence_capital_counts_once() {
        let screen = "cd ~/Projects/sawt\nls ~/Projects/sawt/core\nI built Sawt this week.";
        assert_eq!(terms(screen), owned(&["sawt"]));
        assert_eq!(terms("Sawt is up.\nThe app called Sawt works."), owned(&["Sawt"]));
    }

    #[test]
    fn terms_stop_at_the_cap() {
        let mut screen: String = (0..400).map(|at| format!("termNo{at} ")).collect();
        screen.push_str("hotWord hotWord");
        let found = terms(&screen);
        assert_eq!(found.len(), MAX_TERMS);
        assert_eq!(found[0], "hotWord");
        assert_eq!(found[1], "termNo0");
        assert_eq!(found[MAX_TERMS - 1], format!("termNo{}", MAX_TERMS - 2));
    }

    #[test]
    fn sound_alikes() {
        for (heard, meant) in [
            ("salt", "sawt"),
            ("Salt.", "sawt"),
            ("kubernetes", "Kubernetes"),
            ("jason", "JSON"),
            ("get hub", "GitHub"),
            ("use state", "useState"),
            ("user state", "useState"),
            ("use effect", "useEffect"),
            ("plan dot md", "PLAN.md"),
            ("plan md", "PLAN.md"),
            ("snake case", "snake_case"),
            ("ok", "OK"),
        ] {
            assert!(sounds_alike(heard, meant), "{heard} ~ {meant}");
            assert!(sounds_alike(meant, heard), "{meant} ~ {heard}");
        }
    }

    #[test]
    fn different_words_do_not_sound_alike() {
        // "hanks" for "Hex" is a real mishearing, but "hex" is too short to
        // tell apart from other words safely.
        for (heard, meant) in [
            ("the", "then"),
            ("cat", "cut"),
            ("test", "best"),
            ("file", "while"),
            ("and", "end"),
            ("cast", "cost"),
            ("letter", "litter"),
            ("cart", "card"),
            ("an", "a"),
            ("hanks", "Hex"),
            ("user data", "useState"),
            ("parser", "parse"),
        ] {
            assert!(!sounds_alike(heard, meant), "{heard} !~ {meant}");
            assert!(!sounds_alike(meant, heard), "{meant} !~ {heard}");
        }
    }

    #[test]
    fn a_full_screen_is_fast() {
        let mut screen = String::new();
        let mut line = 0;
        while screen.len() < 20_000 {
            screen.push_str(&format!(
                "{line:>4} | let item{line} = fetchJson(\"~/Projects/sawt/src/file_{line}.rs\"); // GitHub PR #{line}\n"
            ));
            line += 1;
        }
        let text = "Open plan dot md in salt, then use state and push the jason to get hub. ".repeat(4);
        let started = Instant::now();
        let found = terms(&screen);
        let _ = fit(&text, &found, &screen);
        assert!(
            started.elapsed() < Duration::from_millis(200),
            "took {:?}",
            started.elapsed()
        );
        assert!(found.len() <= MAX_TERMS);
    }
}
