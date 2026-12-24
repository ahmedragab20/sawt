//! Picks out the names on screen where a dictation will land. The text there
//! names things a speech model can't know, such as `useState`, `PLAN.md`, or
//! `sawt`, and the model writes what they sound like instead: "use state",
//! "plan dot md", "salt". Models that take a vocabulary (Whisper, Qwen3-ASR,
//! Parakeet) get these names before they run. The thinker reads the whole screen.

use std::collections::HashMap;

/// Terms on screen that a speech model is likely to get wrong: identifiers,
/// file names and path parts, and words with capitals or digits inside.
/// `is_known` tells the words that are written a lot, in whatever language;
/// none of them is a term. Distinct, most useful first, at most [`MAX_TERMS`].
pub fn terms(screen: &str, is_known: impl Fn(&str) -> bool) -> Vec<String> {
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
            add_terms(token, shouted, &is_known, &mut tally);
        }
    }
    tally.ranked()
}

/// The most terms [`terms`] returns.
pub const MAX_TERMS: usize = 300;

/// Longer tokens are hashes, keys, or encoded data, not names anyone says.
const MAX_TERM_LEN: usize = 64;

/// A word, path, or dotted name as it stands on screen.
struct Token<'a> {
    text: &'a str,
    /// Next to a slash: a folder or file name.
    in_path: bool,
    /// First in its line or sentence, where any word takes a capital.
    opens: bool,
}

fn is_token_char(c: char) -> bool {
    c.is_alphanumeric() || matches!(c, '.' | '_' | '-')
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
        let text = raw.trim_matches(['.', '-']);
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

/// A line mostly in capitals, "WARNING: DO NOT EDIT", is shouting, not a row
/// of acronyms.
fn shouted(tokens: &[Token]) -> bool {
    let capitals = tokens.iter().filter(|token| all_capitals(token.text)).count();
    capitals >= 3 && capitals * 2 >= tokens.len()
}

fn all_capitals(text: &str) -> bool {
    text.chars().filter(|c| c.is_uppercase()).count() >= 2 && !text.chars().any(char::is_lowercase)
}

/// "Parakeet": a capital, then lowercase letters only.
fn capitalized(text: &str) -> bool {
    let mut chars = text.chars();
    chars.next().is_some_and(char::is_uppercase)
        && chars.next().is_some()
        && text.chars().skip(1).all(char::is_lowercase)
}

fn add_terms<'a>(token: &Token<'a>, shouted: bool, is_known: &impl Fn(&str) -> bool, tally: &mut Tally<'a>) {
    let text = token.text;
    if text.len() > MAX_TERM_LEN {
        return;
    }
    if text.contains('.') {
        let parts: Vec<&str> = text.split('.').collect();
        if dotted(&parts) {
            tally.add(text);
            for part in parts {
                if is_term(part, true, false, shouted, is_known) {
                    tally.add(part);
                }
            }
        }
        return;
    }
    if is_term(text, token.in_path, token.opens, shouted, is_known) {
        tally.add(text);
    }
}

/// A file or dotted name such as `PLAN.md` or `github.com`, and not "e.g",
/// "v1.2", or "end.The" with its space left out.
fn dotted(parts: &[&str]) -> bool {
    let letters = parts
        .iter()
        .flat_map(|part| part.chars())
        .filter(|c| c.is_alphabetic())
        .count();
    parts.len() >= 2
        && parts.iter().all(|part| !part.is_empty())
        && parts[0].chars().count() >= 2
        && letters >= 3
        && !parts.last().is_some_and(|last| capitalized(last))
}

fn is_term(text: &str, in_path: bool, opens: bool, shouted: bool, is_known: &impl Fn(&str) -> bool) -> bool {
    let letters = text.chars().filter(|c| c.is_alphabetic()).count();
    // "3pm", "2nd", and "10ms" start with their digits; names don't.
    let starts_well = text.starts_with(|c: char| c.is_alphabetic() || c == '_');
    if letters == 0 || text.chars().count() < 2 || !starts_well || hash_like(text) {
        return false;
    }
    let has_lower = text.chars().any(char::is_lowercase);
    let inner_capital = has_lower && text.chars().skip(1).any(char::is_uppercase);
    let digit = text.chars().any(char::is_numeric);
    // "Nürnberg-Süd" is a name; "well-known" and "follow-up" are not.
    let joined =
        text.contains('_') || (text.contains('-') && !text.split('-').all(|part| part.len() < 3 || is_known(part)));
    if inner_capital || digit || joined {
        return true;
    }
    // A capital that opens a sentence says nothing, so a name has to show up
    // somewhere else too: "Ragab" mid-sentence, or "sawt" in a path.
    let acronym = all_capitals(text) && !shouted;
    let name = letters >= 3 && text.chars().all(char::is_alphabetic) && (in_path || (capitalized(text) && !opens));
    (acronym || name) && !is_known(text)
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
            let Some(&other) = self.index.get(term.to_lowercase().as_str()) else {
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

#[cfg(test)]
mod tests {
    use super::MAX_TERMS;

    /// Words the network's word list has, among those in these tests.
    const KNOWN: &str = "the core api is in src and docs i asked about whisper models today run with on well known files \
        projects home users finished release time warning do not edit this generated file error bad json config app \
        called works built week frau rechnung ordner kunden downloads plan";

    fn terms(screen: &str) -> Vec<String> {
        super::terms(screen, |word| {
            KNOWN.split_whitespace().any(|known| known == word.to_lowercase())
        })
    }

    #[test]
    fn a_name_alone_on_its_line_counts_but_a_sentence_opener_does_not() {
        assert_eq!(
            terms("Neovim\nDatadog\nThe\nDebugging the tests.\nFinished."),
            ["Neovim", "Datadog"]
        );
    }

    #[test]
    fn terms_come_most_seen_first() {
        let screen = "call useState here\nuseState GitHub and PLAN.md\nthen useState and GitHub";
        // `PLAN` alone is an everyday word, so only `PLAN.md` counts.
        assert_eq!(terms(screen), ["useState", "GitHub", "PLAN.md"]);
    }

    #[test]
    fn terms_are_names_not_everyday_words() {
        let screen = "The core API is in src and docs.\n\
                      I asked Ragab's team about Parakeet and the Whisper models today.\n\
                      Run gpt4 with v2 on snake_case and well-known files in ~/Projects/sawt/core.\n\
                      Finished release in 3pm, the 2nd time, at c9c3b87.";
        assert_eq!(terms(screen), ["Ragab", "Parakeet", "gpt4", "v2", "snake_case", "sawt"]);
    }

    #[test]
    fn names_are_found_in_every_language() {
        assert_eq!(
            terms("Die Rechnung für Frau Zoë Łukasza liegt im Ordner der Kunden.\nЗвонил Ильдар насчёт счёта."),
            ["Zoë", "Łukasza", "Ильдар"]
        );
    }

    #[test]
    fn terms_skip_shouting_and_log_words() {
        assert!(terms("WARNING: DO NOT EDIT THIS GENERATED FILE").is_empty());
        assert_eq!(terms("ERROR: bad JSON in the GGUF file"), ["GGUF"]);
    }

    #[test]
    fn a_name_with_a_sentence_capital_counts_once() {
        let screen = "cd ~/Projects/sawt\nls ~/Projects/sawt/core\nI built Sawt this week.";
        assert_eq!(terms(screen), ["sawt"]);
        assert_eq!(terms("Sawt is up.\nThe app called Sawt works."), ["Sawt"]);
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
}
