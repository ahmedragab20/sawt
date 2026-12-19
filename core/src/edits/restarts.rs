//! Resolve short English false starts once the entire hold is available.
//! Keep the completed take, including its punctuation and any new qualifier.

use super::{capitalized, lowercased};

/// Only compare ordinary spoken words. Stripping every non-letter would make
/// "-i" look like "I", and would erase distinctions in identifiers and flags.
pub(super) fn spoken(word: &str) -> Option<&str> {
    let bare = word.trim_end_matches(['.', ',', '!', '?', '…', '—', '–']);
    let mut chars = bare.chars();
    (chars.next()?.is_ascii_alphabetic() && chars.all(|c| c.is_ascii_lowercase())).then_some(bare)
}

// "That that", "had had", "can can" and emphatic content words can be intentional.
const STAMMERS: &[&str] = &[
    "i", "the", "a", "an", "to", "of", "in", "on", "at", "for", "with", "and", "but", "or", "we", "they", "it", "he",
    "she", "you", "should", "could", "would", "must", "if", "because",
];

/// Only collapse a phrase if the first take breaks off before a complement.
/// Compare up to eight words, never through punctuation inside either take.
fn restart(words: &[String], keys: &[String]) -> usize {
    let Some(first) = keys.first().filter(|s| !s.is_empty()) else {
        return 0;
    };
    // "Ah" is also an interjection. Require a stutter on both sides.
    if keys.len() >= 3
        && STAMMERS.contains(&first.as_str())
        && keys[1] == "ah"
        && keys[2] == *first
        && !words[0].ends_with(['?', '!'])
        && !words[1].ends_with(['?', '!'])
    {
        return 2;
    }
    for width in (1..=8.min(words.len() / 2)).rev() {
        if *first != keys[width] {
            continue;
        }
        let end = width - 1;
        let last = &words[end];
        let tail = keys[end].as_str();
        // A question that cuts off at an article can still be the first take
        // of "Can you check the? Check the settings page?"
        let cut_question = width > 1 && matches!(tail, "the" | "an" | "a");
        if last.ends_with('!')
            || (last.ends_with('?') && !cut_question)
            || words[..end].iter().any(|w| !w.ends_with(char::is_alphabetic))
        {
            continue;
        }
        if last.ends_with(['.', '?']) && (words.len() == 2 * width || words[2 * width - 1].ends_with(['.', '?', '!'])) {
            continue;
        }
        if width == 1 {
            if STAMMERS.contains(&tail) && last != "A." {
                return 1;
            }
            continue;
        }
        if !STAMMERS.contains(&tail)
            && !matches!(
                tail,
                "my" | "your" | "our" | "this" | "there" | "is" | "are" | "need" | "want" | "can" | "let"
            )
        {
            continue;
        }
        let same = (0..width).all(|i| {
            let a = keys[i].as_str();
            let b = keys[i + width].as_str();
            !a.is_empty()
                && (a == b || (i == end && matches!((a, b), ("a", "an") | ("an", "a"))))
                && (i == end || words[i + width].ends_with(char::is_alphabetic))
        });
        if same {
            return width;
        }
    }
    0
}

/// A repeated syllable inside a single token, as in "p-p-please".
/// One hyphen can just be spelling, and flags are never syllables.
fn completed_word(word: &str) -> Option<String> {
    let (prefix, rest) = word.split_once('-')?;
    if !(1..=3).contains(&prefix.len()) || !prefix.bytes().all(|c| c.is_ascii_alphabetic()) {
        return None;
    }
    let (again, completion) = rest.split_once('-')?;
    let bare = spoken(completion)?;
    if !prefix.eq_ignore_ascii_case(again)
        || !bare.get(..prefix.len())?.eq_ignore_ascii_case(prefix)
        || (bare.len() == prefix.len() && !bare.eq_ignore_ascii_case("i"))
    {
        return None;
    }
    Some(if prefix.starts_with(char::is_uppercase) {
        capitalized(completion)
    } else {
        completion.to_owned()
    })
}

/// A partial word needs an explicit cut and a matching completion.
fn fragment(words: &[String]) -> bool {
    let [first, next, ..] = words else { return false };
    let Some(piece) = first.strip_suffix(['-', '—', '–']) else {
        return false;
    };
    (1..=4).contains(&piece.len())
        && piece.bytes().all(|b| b.is_ascii_alphabetic())
        && next.len() > piece.len()
        && next
            .get(..piece.len())
            .is_some_and(|start| start.eq_ignore_ascii_case(piece))
        && (spoken(next).is_some() || (next == first && words.get(2).is_some_and(|w| w.starts_with(piece))))
}

/// "Matches the ... or fits with the context." Both verbs share the object.
/// Keep "the old or the new" and literal "the OR operator" intact.
fn abandoned_article(keys: &[String], at: usize) -> bool {
    at > 0
        && keys[at - 1].ends_with('s')
        && matches!(&keys[at..], [article, or, verb, prep, ..]
            if article == "the" && or == "or" && verb.ends_with('s')
            && matches!(prep.as_str(), "with" | "in" | "into" | "the"))
}

/// Rejoin a split after an unfinished article or infinitive. A new subject,
/// correction cue or explicit line break starts its own thought.
fn continues(keys: &[String], at: usize) -> bool {
    if at == 0 || at + 1 >= keys.len() || keys[at + 1].is_empty() {
        return false;
    }
    let next = keys[at + 1].as_str();
    if matches!(
        next,
        "i" | "he" | "she" | "we" | "they" | "you" | "it" | "no" | "actually" | "scratch" | "sorry" | "new"
    ) {
        return false;
    }
    match keys[at].as_str() {
        "the" | "an" => true,
        "to" => matches!(
            keys[at - 1].as_str(),
            "want" | "need" | "going" | "able" | "like" | "trying"
        ),
        _ => false,
    }
}

pub(super) fn resolve(mut words: Vec<String>) -> Vec<String> {
    for word in &mut words {
        if let Some(full) = completed_word(word) {
            *word = full;
        }
    }
    let keys: Vec<_> = words
        .iter()
        .map(|w| spoken(w).unwrap_or_default().to_ascii_lowercase())
        .collect();
    let mut kept = Vec::with_capacity(words.len());
    let mut at = 0;
    while at < words.len() {
        // A word being named can legitimately end a sentence by itself.
        if at > 0
            && words[at].ends_with('.')
            && matches!(
                keys[at - 1].as_str(),
                "word" | "letter" | "says" | "called" | "type" | "print"
            )
        {
            kept.push(std::mem::take(&mut words[at]));
            at += 1;
            continue;
        }
        let width = restart(&words[at..], &keys[at..]);
        if width > 0 {
            // The second take might have acquired a capital just from the pause.
            let next = at + width;
            words[next] = if words[at].starts_with(char::is_uppercase) {
                capitalized(&words[next])
            } else {
                lowercased(&words[next])
            };
            at = next;
            continue;
        }
        if fragment(&words[at..]) || abandoned_article(&keys, at) {
            at += 1;
            continue;
        }
        if words[at].ends_with(['.', '…', '—']) && continues(&keys, at) {
            words[at] = words[at].trim_end_matches(['.', '…', '—']).to_owned();
            words[at + 1] = lowercased(&words[at + 1]);
        }
        kept.push(std::mem::take(&mut words[at]));
        at += 1;
    }
    kept
}
