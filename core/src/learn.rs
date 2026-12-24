//! Learns from the fixes people make to what sawt pasted. When the text in the
//! field later differs from what was pasted by a few words that look like what
//! was there ("salt" fixed to "sawt"), each fix becomes a rule. A rule counts
//! once it has been seen [`PROMOTE_AFTER`] times, so one stray edit changes
//! nothing. Rewording is not a mishearing and is ignored.
//!
//! A rule whose heard word is a real word ("salt") would break the text where
//! that word was meant, so it applies only in the app it was learned in, or
//! when its term is on screen. The shell decides what a real word is, with the
//! platform's spell checker. Between two words that everybody uses nothing is
//! learned, unless one is a name for the other; the thinker's word list, which
//! covers every language, tells which words those are.
//!
//! Names on screen that sawt put right are remembered as well, so that saying
//! them later finds them where they aren't on screen.
//!
//! Both are words only, stored as JSON in sawt's data folder. No audio, and
//! no text around them.

use std::fs;
use std::path::{Path, PathBuf};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::thinker::pieces::{Comparer, Form};
use crate::thinker::words::ends_sentence;
use crate::{Error, Result};

/// Sightings after which a rule applies.
pub const PROMOTE_AFTER: u32 = 2;

/// How alike a mishearing and what was meant are at least: one letter in four
/// may differ. A name everybody uses has to be closer to another, "Katherine"
/// to "Catherine".
const ALIKE: f32 = 3.0 / 4.0;
const NAMES_ALIKE: f32 = 5.0 / 6.0;

/// Names remembered. The ones not said for longest go first.
const MAX_NAMES: usize = 300;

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
/// words, and the two look alike. Empty when the edit rewords, adds, or removes
/// text, or changes more than a few places.
///
/// Between words that everybody uses, as `is_everyday` tells, a fix is likelier
/// a change of mind: "Thursday" to "Tuesday". Of those only a name for one that
/// is nearly the same counts, and an abbreviation: "json" to "JSON".
pub fn corrections(pasted: &str, edited: &str, is_everyday: impl Fn(&str) -> bool) -> Vec<(String, String)> {
    const MAX_GROUPS: usize = 3;
    const MAX_SIDE: usize = 3;
    const MAX_PURE: usize = 2;

    let edited_tokens = tokens(edited);
    let a: Vec<&str> = tokens(pasted).iter().map(|t| t.core).collect();
    let b: Vec<&str> = edited_tokens.iter().map(|t| t.core).collect();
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
        let before = edited_tokens[..prefix + new.start].last();
        groups.push(Group {
            heard: a[old.clone()].join(" "),
            meant: b[new.clone()].join(" "),
            one_word: removed == 1 && added == 1,
            starts_sentence: before.is_none_or(|word| ends_sentence(&edited[word.start..word.end])),
        });
    }
    if runs.len() > MAX_GROUPS || changed * 2 > original_len {
        return Vec::new();
    }

    let is_everyday = |text: &str| {
        text.split([' ', '-', '\'', '’'])
            .all(|word| word.chars().all(char::is_alphabetic) && is_everyday(word))
    };
    groups
        .into_iter()
        .filter(|group| {
            let everyday = is_everyday(&group.heard) && is_everyday(&group.meant);
            if group.heard.to_lowercase() == group.meant.to_lowercase() {
                // Only a case fix of a single word is worth learning.
                return group.one_word && (!everyday || group.is_abbreviation());
            }
            let alike = alike(&group.heard, &group.meant);
            if everyday {
                return group.is_name() && (NAMES_ALIKE..1.0).contains(&alike);
            }
            alike >= ALIKE
        })
        .map(|group| (group.heard, group.meant))
        .collect()
}

/// A few words that were replaced.
struct Group {
    heard: String,
    meant: String,
    one_word: bool,
    starts_sentence: bool,
}

impl Group {
    /// It was given a capital that isn't just the first of a sentence.
    fn is_name(&self) -> bool {
        let own = usize::from(self.starts_sentence);
        self.meant.chars().skip(own).any(char::is_uppercase)
    }

    /// It was given a capital further in. With two letters it could be a word
    /// that is said all the time: "us" and "US".
    fn is_abbreviation(&self) -> bool {
        let mut letters = self.meant.chars().skip(1);
        letters.any(char::is_uppercase) && self.meant.chars().count() > 2
    }
}

/// How alike two texts are, from 0 to 1. Case, spaces and marks don't matter.
fn alike(heard: &str, meant: &str) -> f32 {
    let form = |text: &str| {
        let letters = text.chars().filter(|letter| letter.is_alphanumeric());
        Form::new(&letters.flat_map(char::to_lowercase).collect::<String>())
    };
    Comparer::new(&form(heard)).alike(&form(meant))
}

/// The list in the JSON file at `path`. A missing file is an empty list.
fn read<T: DeserializeOwned>(path: &Path) -> Result<Vec<T>> {
    match fs::read(path) {
        Ok(bytes) => {
            serde_json::from_slice(&bytes).map_err(|err| Error::Manifest(format!("{}: {err}", path.display())))
        }
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(Vec::new()),
        Err(err) => Err(err.into()),
    }
}

/// Writes `list` to a temp file beside the real one, then renames it over, so
/// a crash never leaves half a file.
fn write<T: Serialize>(path: &Path, list: &[T]) -> Result<()> {
    if let Some(dir) = path.parent().filter(|d| !d.as_os_str().is_empty()) {
        fs::create_dir_all(dir)?;
    }
    let mut temp = path.as_os_str().to_owned();
    temp.push(".tmp");
    let temp = PathBuf::from(temp);
    let json = serde_json::to_vec_pretty(list).map_err(|err| Error::Manifest(err.to_string()))?;
    fs::write(&temp, json)?;
    if let Err(err) = fs::rename(&temp, path) {
        let _ = fs::remove_file(&temp);
        return Err(err.into());
    }
    Ok(())
}

/// Names on screen that were put right when they were said, the latest last.
#[derive(Debug)]
pub struct SaidNames {
    path: PathBuf,
    names: Vec<String>,
}

impl SaidNames {
    /// Names at `<data dir>/names.json`.
    pub fn open_default() -> Result<Self> {
        Self::open(&crate::store::data_dir()?.join("names.json"))
    }

    pub fn open(path: &Path) -> Result<Self> {
        Ok(Self {
            path: path.to_owned(),
            names: read(path)?,
        })
    }

    pub fn list(&self) -> &[String] {
        &self.names
    }

    /// Remembers names that were just said, and saves if any of them is new or
    /// hadn't been said for long.
    pub fn note(&mut self, said: &[String]) -> Result<()> {
        let mut changed = false;
        for name in said {
            let known = self.names.iter().position(|known| known == name);
            if known.is_some_and(|at| at >= self.names.len() / 2) {
                continue;
            }
            if let Some(at) = known {
                self.names.remove(at);
            }
            self.names.push(name.clone());
            changed = true;
        }
        if !changed {
            return Ok(());
        }
        let extra = self.names.len().saturating_sub(MAX_NAMES);
        self.names.drain(..extra);
        write(&self.path, &self.names)
    }

    /// Forgets `name`, or every name without one, and saves.
    pub fn forget(&mut self, name: Option<&str>) -> Result<()> {
        self.names.retain(|known| name.is_some_and(|name| known != name));
        write(&self.path, &self.names)
    }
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
        Ok(Self {
            path: path.to_owned(),
            rules: read(path)?,
        })
    }

    pub fn list(&self) -> &[Rule] {
        &self.rules
    }

    /// Counts one more sighting of a fix and saves. `real_word` says whether
    /// `heard` is a real word.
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

    fn save(&self) -> Result<()> {
        write(&self.path, &self.rules)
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

    /// What is learned if no word is an everyday one.
    fn corrections(pasted: &str, edited: &str) -> Vec<(String, String)> {
        super::corrections(pasted, edited, |_| false)
    }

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
    fn names_that_were_said_are_kept_until_newer_ones_need_the_room() {
        let path = temp_dir().join("names.json");
        let names = |range: std::ops::Range<usize>| range.map(|at| format!("name{at}")).collect::<Vec<_>>();
        let mut said = SaidNames::open(&path).unwrap();
        said.note(&names(0..MAX_NAMES)).unwrap();
        // Saying the oldest one again keeps it.
        said.note(&names(0..1)).unwrap();
        said.note(&["Kubernetes".to_owned()]).unwrap();

        let mut said = SaidNames::open(&path).unwrap();
        assert_eq!(said.list().len(), MAX_NAMES);
        assert_eq!(said.list().last().unwrap(), "Kubernetes");
        assert!(said.list().contains(&"name0".to_owned()) && !said.list().contains(&"name1".to_owned()));
        said.forget(Some("Kubernetes")).unwrap();
        assert!(
            !SaidNames::open(&path)
                .unwrap()
                .list()
                .contains(&"Kubernetes".to_owned())
        );
        said.forget(None).unwrap();
        assert!(SaidNames::open(&path).unwrap().list().is_empty());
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
    fn a_mishearing_looks_like_what_was_meant_in_every_language() {
        for (heard, meant) in [
            ("salt", "sawt"),
            ("jason", "JSON"),
            ("get hub", "GitHub"),
            ("user state", "useState"),
            ("plan dot md", "PLAN.md"),
            ("snake case", "snake_case"),
            ("ok", "OK"),
            ("Miller", "Müller"),
            ("Łukasa", "Łukasza"),
            ("احمد", "أحمد"),
            ("Γιάννι", "Γιάννη"),
        ] {
            assert_eq!(
                corrections(&format!("1 2 3 {heard} 4"), &format!("1 2 3 {meant} 4")),
                [pair(heard, meant)]
            );
        }
        for (old, new) in [
            ("red", "blue"),
            ("a new event", "Neovim"),
            ("Hi", "Hey"),
            ("Thanks", "Thank you"),
        ] {
            assert!(corrections(&format!("1 2 3 {old} 4"), &format!("1 2 3 {new} 4")).is_empty());
        }
    }

    #[test]
    fn between_everyday_words_only_a_name_nearly_the_same_is_learned() {
        let is_everyday = |word: &str| !["sawt", "Zustand", "useState", "أحمد"].contains(&word);
        let learned = |pasted: &str, edited: &str| super::corrections(pasted, edited, is_everyday);
        for (heard, meant) in [
            ("cast", "cost"),
            ("parser", "parse"),
            ("Thursday", "Tuesday"),
            // The same word, written another way.
            ("will", "Will"),
            ("us", "US"),
            ("its", "it's"),
            ("follow up", "follow-up"),
        ] {
            assert_eq!(learned(&format!("1 2 3 {heard} 4"), &format!("1 2 3 {meant} 4")), []);
        }
        for (heard, meant) in [
            ("Catherine", "Katherine"),
            ("salt", "sawt"),
            ("zoo stand", "Zustand"),
            ("use state", "useState"),
            ("package jason", "package.json"),
            ("json", "JSON"),
            ("Url", "URL"),
            ("احمد", "أحمد"),
        ] {
            let fixes = learned(&format!("1 2 3 {heard} 4"), &format!("1 2 3 {meant} 4"));
            assert_eq!(fixes, [pair(heard, meant)]);
        }
        // Any word has a capital at the start of a sentence.
        assert_eq!(
            learned("It is late. Your right, go on.", "It is late. You're right, go on."),
            []
        );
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
