//! Learns from the fixes people make to what sawt pasted. When the text in the
//! field later differs from what was pasted by a few words that sound like
//! what was there ("salt" fixed to "sawt"), each fix becomes a rule. A rule
//! counts once it has been seen [`PROMOTE_AFTER`] times, so one stray edit
//! changes nothing. Rewording is not a mishearing and is ignored.
//!
//! A rule whose heard word is a real word ("salt") would break the text where
//! that word was meant, so it applies only in the app it was learned in, or
//! when its term is on screen. The shell decides what a real word is, with the
//! platform's spell checker.
//!
//! Rules are words only, stored as JSON in sawt's data folder. No audio, and
//! no text around them.

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::Result;

/// Sightings after which a rule applies.
pub const PROMOTE_AFTER: u32 = 2;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Rule {
    /// What the model wrote, as pasted: "salt".
    pub heard: String,
    /// What it was fixed to: "sawt".
    pub meant: String,
    /// How many times this fix was seen.
    pub seen: u32,
    /// The app it was learned in, such as a macOS bundle identifier.
    pub app: Option<String>,
    /// True if `heard` is a real word, which limits where the rule applies.
    pub real_word: bool,
}

impl Rule {
    /// True once the rule has been seen often enough to apply.
    pub fn active(&self) -> bool {
        self.seen >= PROMOTE_AFTER
    }
}

/// Word-level fixes between `pasted` and `edited` that look like a mishearing
/// put right, as `(heard, meant)` pairs. Each side of a pair is one to three
/// words, and the pair sounds alike. Empty when the edit rewords, adds, or
/// removes text, or changes more than a few places.
pub fn corrections(pasted: &str, edited: &str) -> Vec<(String, String)> {
    let _ = (pasted, edited);
    todo!("t2")
}

/// The learned rules, kept in one JSON file.
#[derive(Debug)]
pub struct Rules {
    path: PathBuf,
    rules: Vec<Rule>,
}

impl Rules {
    /// Rules at `<data dir>/rules.json`.
    pub fn open_default() -> Result<Self> {
        Self::open(&crate::store::data_dir()?.join("rules.json"))
    }

    /// Rules at `path`. A missing file is no rules yet.
    pub fn open(path: &Path) -> Result<Self> {
        let _ = path;
        todo!("t2")
    }

    pub fn list(&self) -> &[Rule] {
        &self.rules
    }

    /// Counts one more sighting of a fix and saves.
    pub fn record(&mut self, heard: &str, meant: &str, app: Option<&str>, real_word: bool) -> Result<()> {
        let _ = (heard, meant, app, real_word);
        todo!("t2")
    }

    /// Forgets a rule and saves. Forgetting one that isn't there is fine.
    pub fn remove(&mut self, heard: &str, meant: &str) -> Result<()> {
        let _ = (heard, meant);
        todo!("t2")
    }

    /// `text` with the active rules applied, whole words only. A real-word rule
    /// applies only when `app` is the app it was learned in, or `meant` is
    /// among `terms`.
    pub fn apply(&self, text: &str, app: Option<&str>, terms: &[String]) -> String {
        let _ = (text, app, terms);
        todo!("t2")
    }

    /// What the active rules mean, for models that take a vocabulary.
    pub fn vocabulary(&self) -> Vec<String> {
        todo!("t2")
    }
}
