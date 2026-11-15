//! Fits a transcript to what is on screen where it will land. The text there
//! names things a speech model can't know, such as `useState`, `PLAN.md`, or
//! `sawt`, and the model writes what they sound like instead: "use state",
//! "plan dot md", "salt". [`terms`] picks those names out of the screen text,
//! and [`fit`] puts them back in place of words that sound like them.
//!
//! Both work for every model, after it has run. Models that take a vocabulary
//! (Whisper, Qwen3-ASR) also get the terms before they run.
//!
//! A swap only ever goes toward a term that is on screen, so nothing is made
//! up, and a word that is itself on screen is never swapped.

/// Terms on screen that a speech model is likely to get wrong: identifiers,
/// file names and path parts, and words with capitals or digits inside.
/// Distinct, most useful first, at most [`MAX_TERMS`].
pub fn terms(screen: &str) -> Vec<String> {
    let _ = screen;
    todo!("t1")
}

/// The most terms [`terms`] returns.
pub const MAX_TERMS: usize = 300;

/// `text` with each word, or run of up to three words, that sounds like one of
/// `terms` replaced by that term. Everything else, spacing and punctuation
/// included, comes back exactly as it was. `screen` is the text the terms came
/// from: a word found in it as a word of its own is never swapped.
pub fn fit(text: &str, terms: &[String], screen: &str) -> String {
    let _ = (text, terms, screen);
    todo!("t1")
}

/// True if `heard` (one or more words) sounds like `meant`, closely enough that
/// a speech model would write one for the other: "salt" and "sawt", "use state"
/// and "useState", "hanks" and "Hex". Case and punctuation don't matter.
pub fn sounds_alike(heard: &str, meant: &str) -> bool {
    let _ = (heard, meant);
    todo!("t1")
}
