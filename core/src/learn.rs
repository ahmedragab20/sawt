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

use std::fs;
use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};

use crate::context::sounds_alike;
use crate::{Error, Result};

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

    fn applies(&self, app: Option<&str>, terms: &[String]) -> bool {
        self.active()
            && (!self.real_word
                || (app.is_some() && self.app.as_deref() == app)
                || terms
                    .iter()
                    .any(|term| term.to_lowercase() == self.meant.to_lowercase()))
    }
}

/// A word of text with where it sits, and the part of it without surrounding
/// punctuation.
struct Token<'a> {
    start: usize,
    end: usize,
    core_start: usize,
    core_end: usize,
    core: &'a str,
}

fn tokens(text: &str) -> Vec<Token<'_>> {
    let mut out = Vec::new();
    let mut start = None;
    for (at, ch) in text.char_indices().chain(std::iter::once((text.len(), ' '))) {
        match (ch.is_whitespace(), start) {
            (false, None) => start = Some(at),
            (true, Some(first)) => {
                start = None;
                let word = &text[first..at];
                let core = word.trim_matches(|c: char| !c.is_alphanumeric());
                let (core, core_start) = if core.is_empty() {
                    (word, first)
                } else {
                    (core, first + word.find(core).unwrap_or(0))
                };
                out.push(Token {
                    start: first,
                    end: at,
                    core_start,
                    core_end: core_start + core.len(),
                    core,
                });
            }
            _ => {}
        }
    }
    out
}

/// Word-level fixes between `pasted` and `edited` that look like a mishearing
/// put right, as `(heard, meant)` pairs. Each side of a pair is one to three
/// words, and the pair sounds alike. Empty when the edit rewords, adds, or
/// removes text, or changes more than a few places.
pub fn corrections(pasted: &str, edited: &str) -> Vec<(String, String)> {
    const MAX_GROUPS: usize = 3;
    const MAX_SIDE: usize = 3;
    const MAX_PURE: usize = 2;

    let a: Vec<&str> = tokens(pasted).iter().map(|t| t.core).collect();
    let b: Vec<&str> = tokens(edited).iter().map(|t| t.core).collect();
    if a.is_empty() || b.is_empty() || a == b {
        return Vec::new();
    }

    // Each accepted edit can skip at most MAX_SIDE words on either side.
    // Any alignment outside this band already has too many changes to learn.
    // Store only the band and two zero columns for its neighbours.
    const LIMIT: usize = MAX_GROUPS * MAX_SIDE;
    const MID: usize = LIMIT + 1;
    let original_len = a.len();
    if a.len().abs_diff(b.len()) > LIMIT {
        return Vec::new();
    }
    let prefix = a.iter().zip(&b).take_while(|(old, new)| old == new).count();
    let (a, b) = (&a[prefix..], &b[prefix..]);
    let (n, m) = (a.len(), b.len());
    let mut lcs = vec![[0u32; 2 * MID + 1]; n + 1];
    for i in (0..n).rev() {
        for j in (i.saturating_sub(LIMIT)..m.min(i + LIMIT + 1)).rev() {
            let col = j + MID - i;
            lcs[i][col] = if a[i] == b[j] {
                lcs[i + 1][col] + 1
            } else {
                lcs[i + 1][col - 1].max(lcs[i][col + 1])
            };
        }
    }
    if n.max(m) - lcs[0][MID] as usize > LIMIT {
        return Vec::new();
    }

    // Runs of words that differ, as (pasted range, edited range).
    let mut runs: Vec<(std::ops::Range<usize>, std::ops::Range<usize>)> = Vec::new();
    let (mut i, mut j) = (0, 0);
    let (mut run_i, mut run_j) = (0, 0);
    let mut in_run = false;
    while i < n || j < m {
        if i < n && j < m && a[i] == b[j] {
            if in_run {
                runs.push((run_i..i, run_j..j));
                in_run = false;
            }
            i += 1;
            j += 1;
            continue;
        }
        if !in_run {
            (run_i, run_j, in_run) = (i, j, true);
        }
        let col = j + MID - i;
        if j >= m || (i < n && lcs[i + 1][col - 1] >= lcs[i][col + 1]) {
            i += 1;
        } else {
            j += 1;
        }
    }
    if in_run {
        runs.push((run_i..n, run_j..m));
    }

    let mut changed = 0;
    let mut groups = Vec::new();
    for (old, new) in &runs {
        let (removed, added) = (old.len(), new.len());
        changed += removed.max(added);
        if removed == 0 || added == 0 {
            if removed.max(added) > MAX_PURE {
                return Vec::new();
            }
            continue;
        }
        if removed > MAX_SIDE || added > MAX_SIDE {
            return Vec::new();
        }
        groups.push((a[old.clone()].join(" "), b[new.clone()].join(" "), removed, added));
    }
    if runs.len() > MAX_GROUPS || changed * 2 > original_len {
        return Vec::new();
    }

    groups
        .into_iter()
        .filter(|(heard, meant, removed, added)| {
            if !sounds_alike(heard, meant) {
                return false;
            }
            if heard.to_lowercase() == meant.to_lowercase() {
                // Only a case fix of a single word is worth learning.
                return *removed == 1 && *added == 1;
            }
            true
        })
        .map(|(heard, meant, _, _)| (heard, meant))
        .collect()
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
        let rules = match fs::read(path) {
            Ok(bytes) => {
                serde_json::from_slice(&bytes).map_err(|err| Error::Manifest(format!("{}: {err}", path.display())))?
            }
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => Vec::new(),
            Err(err) => return Err(err.into()),
        };
        Ok(Self {
            path: path.to_owned(),
            rules,
        })
    }

    pub fn list(&self) -> &[Rule] {
        &self.rules
    }

    /// Counts one more sighting of a fix and saves.
    pub fn record(&mut self, heard: &str, meant: &str, app: Option<&str>, real_word: bool) -> Result<()> {
        if heard.is_empty() || meant.is_empty() || heard == meant {
            return Ok(());
        }
        let lower = heard.to_lowercase();
        match self
            .rules
            .iter_mut()
            .find(|r| r.heard.to_lowercase() == lower && r.meant == meant)
        {
            Some(rule) => {
                rule.seen = rule.seen.saturating_add(1);
                if let Some(app) = app {
                    rule.app = Some(app.to_owned());
                }
                rule.real_word |= real_word;
            }
            None => self.rules.push(Rule {
                heard: heard.to_owned(),
                meant: meant.to_owned(),
                seen: 1,
                app: app.map(str::to_owned),
                real_word,
            }),
        }
        self.save()
    }

    /// Forgets a rule and saves. Forgetting one that isn't there is fine.
    pub fn remove(&mut self, heard: &str, meant: &str) -> Result<()> {
        let lower = heard.to_lowercase();
        self.rules
            .retain(|r| !(r.heard.to_lowercase() == lower && r.meant == meant));
        self.save()
    }

    /// Writes the rules to a temp file beside the real one, then renames it
    /// over, so a crash never leaves half a file.
    fn save(&self) -> Result<()> {
        if let Some(dir) = self.path.parent().filter(|d| !d.as_os_str().is_empty()) {
            fs::create_dir_all(dir)?;
        }
        let mut temp = self.path.as_os_str().to_owned();
        temp.push(".tmp");
        let temp = PathBuf::from(temp);
        let json = serde_json::to_vec_pretty(&self.rules).map_err(|err| Error::Manifest(err.to_string()))?;
        fs::write(&temp, json)?;
        if let Err(err) = fs::rename(&temp, &self.path) {
            let _ = fs::remove_file(&temp);
            return Err(err.into());
        }
        Ok(())
    }

    /// `text` with the active rules applied, whole words only. A real-word rule
    /// applies only when `app` is the app it was learned in, or `meant` is
    /// among `terms`.
    pub fn apply(&self, text: &str, app: Option<&str>, terms: &[String]) -> String {
        struct Usable {
            words: Vec<String>,
            meant: String,
            seen: u32,
        }
        let mut usable: Vec<Usable> = self
            .rules
            .iter()
            .filter(|r| r.applies(app, terms))
            .filter_map(|r| {
                let words: Vec<String> = tokens(&r.heard).iter().map(|t| t.core.to_lowercase()).collect();
                (!words.is_empty()).then(|| Usable {
                    words,
                    meant: r.meant.clone(),
                    seen: r.seen,
                })
            })
            .collect();
        if usable.is_empty() {
            return text.to_owned();
        }
        usable.sort_by(|x, y| y.words.len().cmp(&x.words.len()).then(y.seen.cmp(&x.seen)));

        let toks = tokens(text);
        let lowered: Vec<String> = toks.iter().map(|t| t.core.to_lowercase()).collect();
        let mut out = String::with_capacity(text.len());
        let mut copied = 0;
        let mut i = 0;
        while i < toks.len() {
            let hit = usable.iter().find(|rule| {
                let n = rule.words.len();
                i + n <= toks.len()
                    && (0..n).all(|k| {
                        let t = &toks[i + k];
                        lowered[i + k] == rule.words[k]
                            && !text[t.start..t.core_start].contains(['-', '@', '/', '`', '#', '$', '_'])
                            && !text[t.core_end..t.end].contains(['/', '`', '_'])
                            // Punctuation between the words of a phrase breaks it.
                            && (k == 0 || (t.core_start == t.start
                                && !text[toks[i + k - 1].end..t.start].contains(['\n', '\r'])))
                            && (k + 1 == n || t.core_end == t.end)
                    })
            });
            match hit {
                Some(rule) => {
                    let last = &toks[i + rule.words.len() - 1];
                    out.push_str(&text[copied..toks[i].core_start]);
                    out.push_str(&rule.meant);
                    copied = last.core_end;
                    i += rule.words.len();
                }
                None => i += 1,
            }
        }
        out.push_str(&text[copied..]);
        out
    }

    /// Hints must obey the same scope as replacements. An out-of-app hint can
    /// otherwise change the transcript before the correction rules even run.
    pub fn vocabulary(&self, app: Option<&str>, terms: &[String]) -> Vec<String> {
        let mut active: Vec<&Rule> = self.rules.iter().filter(|r| r.applies(app, terms)).collect();
        active.sort_by_key(|rule| std::cmp::Reverse(rule.seen));
        let mut out: Vec<String> = Vec::new();
        for rule in active {
            if !out.contains(&rule.meant) {
                out.push(rule.meant.clone());
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use std::sync::atomic::{AtomicUsize, Ordering};

    use super::*;

    static NEXT_DIR: AtomicUsize = AtomicUsize::new(0);

    fn temp_dir() -> PathBuf {
        let id = NEXT_DIR.fetch_add(1, Ordering::Relaxed);
        let dir = std::env::temp_dir().join(format!("sawt-learn-{}-{id}", std::process::id()));
        let _ = fs::remove_dir_all(&dir);
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn pair(heard: &str, meant: &str) -> (String, String) {
        (heard.to_owned(), meant.to_owned())
    }

    fn rules_with(entries: &[(&str, &str, u32, Option<&str>, bool)]) -> Rules {
        Rules {
            path: temp_dir().join("rules.json"),
            rules: entries
                .iter()
                .map(|&(heard, meant, seen, app, real_word)| Rule {
                    heard: heard.into(),
                    meant: meant.into(),
                    seen,
                    app: app.map(str::to_owned),
                    real_word,
                })
                .collect(),
        }
    }

    #[test]
    fn a_single_swap_is_a_correction() {
        assert_eq!(corrections("Open salt.", "Open sawt."), vec![pair("salt", "sawt")]);
    }

    #[test]
    fn two_words_become_one() {
        assert_eq!(
            corrections("Call use state in the hook", "Call useState in the hook"),
            vec![pair("use state", "useState")]
        );
    }

    #[test]
    fn a_case_fix_of_one_word_is_kept() {
        assert_eq!(
            corrections("push to github now", "push to GitHub now"),
            vec![pair("github", "GitHub")]
        );
    }

    #[test]
    fn rewording_is_ignored() {
        assert!(corrections("Please send the report today", "Kindly mail the summary tomorrow").is_empty());
        assert!(corrections("send the report", "send the quarterly financial report").is_empty());
        assert!(corrections("Start a new event, please.", "Start Neovim, please.").is_empty());
        assert!(
            corrections(
                "Please start a new event in this window.",
                "Please start Neovim in this window."
            )
            .is_empty()
        );
    }

    #[test]
    fn an_added_sentence_is_ignored() {
        assert!(
            corrections(
                "Open salt.",
                "Open sawt. Then close every window and restart the machine."
            )
            .is_empty()
        );
    }

    #[test]
    fn several_fixes_in_one_edit_are_all_returned() {
        assert_eq!(
            corrections(
                "Open salt and push to get hub with the jason file from the old repo",
                "Open sawt and push to GitHub with the JSON file from the old repo"
            ),
            vec![pair("salt", "sawt"), pair("get hub", "GitHub"), pair("jason", "JSON")]
        );
    }

    #[test]
    fn sparse_fixes_in_a_long_take_keep_their_alignment_and_change_budget() {
        let between = "Please leave the rest of the text as it is. ".repeat(120);
        let pasted = format!("Open salt. {between}Push to get hub. {between}Use the jason");
        let edited = format!("Open sawt. {between}Push to GitHub. {between}Use the JSON");
        assert_eq!(
            corrections(&pasted, &edited),
            vec![pair("salt", "sawt"), pair("get hub", "GitHub"), pair("jason", "JSON")]
        );
        assert_eq!(
            corrections(&between, &format!("{between} {}", "more ".repeat(10))),
            vec![]
        );
        assert_eq!(
            corrections("Please open salt", "Please open sawt"),
            vec![pair("salt", "sawt")]
        );
    }

    #[test]
    fn too_many_fixes_learn_nothing() {
        assert!(
            corrections(
                "salt jason get hub use state one two three four five six seven eight nine ten",
                "sawt JSON GitHub useState one two three four five six seven eight nine ten"
            )
            .is_empty()
        );
    }

    #[test]
    fn punctuation_only_changes_are_not_fixes() {
        assert!(corrections("Open salt", "Open salt.").is_empty());
        assert!(corrections("Hello, world", "Hello world!").is_empty());
    }

    #[test]
    fn identical_or_empty_edits_learn_nothing() {
        assert!(corrections("Open salt", "Open salt").is_empty());
        assert!(corrections("Open salt", "").is_empty());
        assert!(corrections("", "Open salt").is_empty());
    }

    #[test]
    fn a_swap_of_words_that_do_not_sound_alike_is_ignored() {
        assert!(corrections("Open the red door", "Open the blue door").is_empty());
    }

    #[test]
    fn arabic_text_does_not_panic() {
        let _ = corrections("افتح الملف الآن من فضلك", "افتح المف الآن من فضلك");
        let _ = corrections("افتح salt الآن", "افتح sawt الآن");
        assert!(corrections("مرحبا بالعالم", "مرحبا بالعالم!").is_empty());
    }

    #[test]
    fn rules_round_trip_through_a_file() {
        let path = temp_dir().join("nested").join("rules.json");
        let mut rules = Rules::open(&path).unwrap();
        assert!(rules.list().is_empty());

        rules.record("salt", "sawt", Some("com.apple.Terminal"), false).unwrap();
        assert!(!rules.list()[0].active());
        assert!(rules.vocabulary(Some("com.apple.Terminal"), &[]).is_empty());

        rules.record("Salt", "sawt", Some("dev.zed.Zed"), true).unwrap();
        let rule = &rules.list()[0];
        assert_eq!(
            (rule.seen, rule.app.as_deref(), rule.real_word),
            (2, Some("dev.zed.Zed"), true)
        );
        assert_eq!(rules.list().len(), 1);
        assert_eq!(rules.vocabulary(Some("dev.zed.Zed"), &[]), vec!["sawt"]);
        assert!(rules.vocabulary(Some("com.apple.Notes"), &[]).is_empty());
        assert_eq!(rules.vocabulary(None, &["Sawt".to_owned()]), vec!["sawt"]);

        let mut reopened = Rules::open(&path).unwrap();
        assert_eq!(reopened.list(), rules.list());
        assert!(!path.with_file_name("rules.json.tmp").exists());

        reopened.remove("SALT", "sawt").unwrap();
        assert!(reopened.list().is_empty());
        assert!(Rules::open(&path).unwrap().list().is_empty());
        reopened.remove("salt", "sawt").unwrap();
    }

    #[test]
    fn record_ignores_empty_and_unchanged_fixes() {
        let path = temp_dir().join("rules.json");
        let mut rules = Rules::open(&path).unwrap();
        rules.record("", "sawt", None, false).unwrap();
        rules.record("salt", "", None, false).unwrap();
        rules.record("sawt", "sawt", None, false).unwrap();
        assert!(rules.list().is_empty());
        assert!(!path.exists());
    }

    #[test]
    fn a_corrupt_file_is_an_error() {
        let path = temp_dir().join("rules.json");
        fs::write(&path, "{ not json").unwrap();
        assert!(Rules::open(&path).is_err());
    }

    #[test]
    fn vocabulary_is_distinct_and_most_seen_first() {
        let rules = rules_with(&[
            ("salt", "sawt", 2, None, false),
            ("jason", "JSON", 5, None, false),
            ("sought", "sawt", 3, None, false),
            ("hex", "Hex", 1, None, false),
        ]);
        assert_eq!(rules.vocabulary(None, &[]), vec!["JSON", "sawt"]);
    }

    #[test]
    fn apply_replaces_whole_words_and_keeps_punctuation() {
        let rules = rules_with(&[
            ("salt", "sawt", 2, None, false),
            ("use state", "useState", 2, None, false),
        ]);
        assert_eq!(
            rules.apply("Open Salt, then (salt).\nUse   state!", None, &[]),
            "Open sawt, then (sawt).\nuseState!"
        );
        assert_eq!(rules.apply("salty salt-water", None, &[]), "salty salt-water");
        assert_eq!(rules.apply("use, state", None, &[]), "use, state");
        assert_eq!(rules.apply("use\nstate", None, &[]), "use\nstate");
        assert_eq!(rules.apply("--salt @salt `salt`", None, &[]), "--salt @salt `salt`");
    }

    #[test]
    fn apply_prefers_longer_phrases_and_does_not_rereplace() {
        let rules = rules_with(&[
            ("get", "git", 2, None, false),
            ("get hub", "GitHub", 2, None, false),
            ("hub", "get", 2, None, false),
        ]);
        assert_eq!(rules.apply("get hub", None, &[]), "GitHub");
        assert_eq!(rules.apply("hub", None, &[]), "get");
    }

    #[test]
    fn apply_keeps_lowercase_identifiers_at_a_sentence_start() {
        let rules = rules_with(&[
            ("use state", "useState", 2, None, false),
            ("salt", "sawt", 2, None, false),
        ]);
        assert_eq!(
            rules.apply("Salt is ready. Use state works.", None, &[]),
            "sawt is ready. useState works."
        );
    }

    #[test]
    fn inactive_rules_never_apply() {
        let rules = rules_with(&[("salt", "sawt", 1, None, false)]);
        assert_eq!(rules.apply("Open salt", None, &[]), "Open salt");
    }

    #[test]
    fn real_word_rules_apply_in_their_app_or_with_the_term_on_screen() {
        let rules = rules_with(&[("salt", "sawt", 3, Some("com.apple.Terminal"), true)]);
        let none: &[String] = &[];
        assert_eq!(rules.apply("Open salt", Some("com.apple.Terminal"), none), "Open sawt");
        assert_eq!(rules.apply("Open salt", Some("com.apple.Notes"), none), "Open salt");
        assert_eq!(rules.apply("Open salt", None, none), "Open salt");
        assert_eq!(
            rules.apply("Open salt", Some("com.apple.Notes"), &["SAWT".to_owned()]),
            "Open sawt"
        );
    }
}
