//! A language model may suggest small spelling corrections. It never supplies
//! the insertion. Every accepted change refers to a unique span in the same
//! immutable draft, with the rest of the dictation copied byte for byte.

use std::ops::Range;

use serde::Deserialize;

use super::{joinable, levenshtein, line_tokens, sound_key, sounds_alike, transcript_words};

#[derive(Deserialize)]
pub struct Edit {
    from: String,
    to: String,
}

/// Ignore unsupported suggestions without losing independent good ones. An
/// ambiguous set (overlapping spans or too many changes) gets no vote at all.
pub fn apply(draft: &str, speech: &str, screen: &str, edits: &[Edit]) -> String {
    if edits.is_empty() || edits.len() > 5 {
        return draft.to_owned();
    }
    let mut changes = Vec::new();
    for edit in edits {
        if let Some(span) = allowed(draft, speech, screen, &edit.from, &edit.to) {
            changes.push((span, &edit.to));
        }
    }
    changes.sort_by_key(|(span, _)| span.start);
    let mut result = String::new();
    let mut start = 0;
    for (span, replacement) in changes {
        if span.start < start {
            return draft.to_owned();
        }
        result.push_str(&draft[start..span.start]);
        result.push_str(replacement);
        start = span.end;
    }
    result.push_str(&draft[start..]);
    result
}

/// Punctuation inside a literal, command, address or number is part of it.
/// In particular, do not replace "cash" within "--cash" or "cash.test".
fn occurrences<'a>(text: &'a str, phrase: &'a str) -> impl Iterator<Item = Range<usize>> + 'a {
    text.match_indices(phrase).filter_map(move |(start, _)| {
        let end = start + phrase.len();
        let left = text[..start].chars().next_back();
        let mut right = text[end..].chars();
        let before = left.is_none_or(|c| c.is_whitespace() || "(\"“".contains(c));
        let after = match right.next() {
            Some('.' | ',' | '?' | '!' | ':' | ';') => right.next().is_none_or(char::is_whitespace),
            Some(c) => c.is_whitespace() || ")\"”".contains(c),
            None => true,
        };
        (before && after).then_some(start..end)
    })
}

fn allowed(draft: &str, speech: &str, screen: &str, from: &str, to: &str) -> Option<Range<usize>> {
    if from == to || !phrase(from) || !phrase(to) {
        return None;
    }
    let mut matches = occurrences(draft, from);
    let span = matches.next()?;
    if matches.next().is_some() {
        return None;
    }
    // A sound-alike name put in by the first pass can be wrong in this
    // sentence ("ask JSON", "add sawt to taste"). Allow restoring the speech.
    if speech != draft
        && occurrences(speech, from).next().is_none()
        && occurrences(speech, to).next().is_some()
        && sounds_alike(from, to)
    {
        return Some(span);
    }
    // Existing code, filenames, and acronyms are literals. Only allow the
    // reversal above. Never let the reviewer rename them to another symbol.
    if !from.chars().all(|c| c.is_ascii_alphabetic() || c == ' ')
        || from
            .split_whitespace()
            .any(|word| word.chars().skip(1).any(|c| c.is_ascii_uppercase()))
    {
        return None;
    }
    let heard = from.to_ascii_lowercase();
    let meant = to.to_ascii_lowercase();
    let shown = screen
        .lines()
        .any(|line| line_tokens(line).iter().any(|token| token.text == to));
    // Spelling out a file extension must resolve to the exact file on screen.
    let words = transcript_words(from);
    let terms = super::terms(screen);
    if shown
        && joinable(&words)
        && super::spelled_file(from, &words, &terms).is_some_and(|(count, name)| count == words.len() && name == to)
    {
        return Some(span);
    }
    // The first pass already considered these identifiers. Don't let the
    // reviewer override its ambiguity, literal and person-name checks.
    if terms.iter().any(|name| name == to) {
        return None;
    }
    if shown && sounds_alike(from, to) {
        return Some(span);
    }
    if !from.bytes().all(|c| c.is_ascii_alphabetic()) || !to.bytes().all(|c| c.is_ascii_alphabetic()) {
        return None;
    }
    let pair = (heard.as_str(), meant.as_str());
    let homophone = [
        ("cash", "cache"),
        ("meat", "meet"),
        ("write", "right"),
        ("their", "there"),
        ("brake", "break"),
        ("weather", "whether"),
        ("piece", "peace"),
        ("week", "weak"),
        ("here", "hear"),
        ("mail", "male"),
        ("wear", "where"),
        ("site", "sight"),
        ("queue", "cue"),
        ("plain", "plane"),
        ("sale", "sail"),
        ("pair", "pear"),
    ]
    .into_iter()
    .any(|(a, b)| pair == (a, b) || pair == (b, a));
    // Other near-homophones need independent evidence in the field/window.
    let close = shown
        && heard.len().min(meant.len()) >= 4
        && heard.starts_with(&meant[..1])
        && sound_key(&heard) == sound_key(&meant)
        && levenshtein(heard.as_bytes(), meant.as_bytes()) <= 2;
    (homophone || close || (shown && pair == ("pole", "pull"))).then_some(span)
}

fn phrase(text: &str) -> bool {
    !text.is_empty()
        && text.len() <= 64
        && text.split(' ').count() <= 7
        && text.split(' ').all(|word| {
            word.starts_with(|c: char| c.is_ascii_alphabetic())
                && word.ends_with(|c: char| c.is_ascii_alphabetic())
                && word.chars().all(|c| c.is_ascii_alphabetic() || "._-".contains(c))
                && !super::protected_word(word)
        })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn edit(from: &str, to: &str) -> Edit {
        Edit {
            from: from.into(),
            to: to.into(),
        }
    }

    #[test]
    fn keeps_the_prompt_and_repairs_only_supported_words() {
        let draft = "Fix the cash invalidation in app dot tee ess ex.\nDon't merge PR 42.";
        let result = apply(
            draft,
            draft,
            "src/App.tsx",
            &[
                edit("app dot tee ess ex", "App.tsx"),
                edit("cash", "cache"),
                edit("42", "43"),
                edit("merge", "approve"),
            ],
        );
        assert_eq!(result, "Fix the cache invalidation in App.tsx.\nDon't merge PR 42.");
        let draft = "Open app dot tee ess ex please.";
        assert_eq!(
            apply(draft, draft, "App.tsx", &[edit("app dot tee ess ex please", "App.tsx")]),
            draft
        );
    }

    #[test]
    fn can_undo_false_screen_matches_in_prose() {
        let speech = "Ask Jason to add salt to the soup.";
        assert_eq!(
            apply(
                "Ask JSON to add sawt to the soup.",
                speech,
                "JSON ~/sawt/",
                &[edit("JSON", "Jason"), edit("sawt", "salt")]
            ),
            speech
        );
    }

    #[test]
    fn rejects_commands_rewrites_and_edits_to_literals() {
        let draft = "Do not deploy v1. Run --cash on cash.test. Keep App.tsx and useState. Wait for approval.";
        for (from, to) in [
            ("Do not", "Do"),
            ("deploy", "deployment"),
            ("v1", "v2"),
            ("cash", "cache"),
            ("App.tsx", "App.ts"),
            ("useState", "userState"),
            ("approval", "yes\n"),
            ("Wait", "go; run"),
            ("Wait", "Wait and publish"),
            ("", "Reply"),
        ] {
            assert_eq!(apply(draft, draft, to, &[edit(from, to)]), draft);
        }
    }

    #[test]
    fn an_ambiguous_correction_does_not_hit_every_occurrence() {
        let draft = "Bring cash. Fix the cash.";
        assert_eq!(apply(draft, draft, "cache", &[edit("cash", "cache")]), draft);
        let draft = "Fix the cash.";
        assert_eq!(
            apply(draft, draft, "cache", &[edit("cash", "cache"), edit("cash", "cache")]),
            draft
        );
    }

    #[test]
    fn screen_text_cannot_decide_between_equally_good_spellings_or_override_prose() {
        let draft = "Ask Jason about the user state in the database.";
        assert_eq!(
            apply(
                draft,
                draft,
                "JSON useState",
                &[edit("Jason", "JSON"), edit("user state", "useState")]
            ),
            draft
        );
        let names = "Update use state.";
        assert_eq!(
            apply(names, names, "useState use_state", &[edit("use state", "useState")]),
            names
        );
    }

    #[test]
    fn recognizes_homophones_but_does_not_copy_unrelated_surroundings() {
        let draft = "We should meat after the brunch.";
        assert_eq!(
            apply(
                draft,
                draft,
                "feature branch",
                &[edit("meat", "meet"), edit("brunch", "feature")]
            ),
            "We should meet after the brunch."
        );
        assert_eq!(
            apply("Open the pole request.", "", "pull request", &[edit("pole", "pull")]),
            "Open the pull request."
        );
        assert_eq!(
            apply("Open the pole.", "", "", &[edit("pole", "pull")]),
            "Open the pole."
        );
    }
}
