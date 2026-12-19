//! Scores a model on labeled clips, ideally of your own voice.
//!
//! A manifest is a JSONL file with one clip per line. Paths are relative to it:
//! `{"audio": "a.wav", "text": "what was said", "language": "en", "terms": ["Hex"]}`

use std::fs;
use std::path::{Path, PathBuf};
use std::time::Instant;

use serde::Deserialize;

use crate::audio::read_wav;
use crate::engine::Engine;
use crate::wer::{self, Score};
use crate::{Error, Result, context, edits, lists};

#[derive(Debug, Clone, PartialEq, Deserialize)]
pub struct Clip {
    pub audio: PathBuf,
    pub text: String,
    #[serde(default)]
    pub language: Option<String>,
    /// Names and jargon that must come through correctly.
    #[serde(default)]
    pub terms: Vec<String>,
    /// Nearby text for a reproducible dictation test, never read from the desktop.
    #[serde(default)]
    pub screen: String,
}

pub fn load_manifest(path: &Path) -> Result<Vec<Clip>> {
    let text = fs::read_to_string(path).map_err(|error| Error::Manifest(format!("{}: {error}", path.display())))?;
    let directory = path.parent().unwrap_or(Path::new("."));
    let mut clips = Vec::new();
    for (index, line) in text.lines().enumerate().filter(|(_, line)| !line.trim().is_empty()) {
        let mut clip: Clip = serde_json::from_str(line)
            .map_err(|error| Error::Manifest(format!("{}:{}: {error}", path.display(), index + 1)))?;
        clip.audio = directory.join(&clip.audio);
        clips.push(clip);
    }
    if clips.is_empty() {
        return Err(Error::Manifest(format!("{} has no clips", path.display())));
    }
    Ok(clips)
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct Report {
    pub clips: usize,
    pub score: Score,
    pub terms_expected: usize,
    pub terms_found: usize,
    pub audio_seconds: f64,
    pub compute_ms: f64,
    times_ms: Vec<f64>,
}

impl Report {
    fn add(&mut self, clip: &Clip, transcript: &str, audio_seconds: f64, compute_ms: f64) -> Score {
        let score = wer::score(&clip.text, transcript);
        self.clips += 1;
        self.score += score;
        self.terms_expected += clip.terms.len();
        self.terms_found += clip
            .terms
            .iter()
            .filter(|term| wer::contains_term(transcript, term))
            .count();
        self.audio_seconds += audio_seconds;
        self.compute_ms += compute_ms;
        self.times_ms.push(compute_ms);
        score
    }

    /// Warm processing times, without file I/O, previews, scoring or pasting.
    pub fn latencies_ms(&self) -> (f64, f64) {
        let mut times = self.times_ms.clone();
        if times.is_empty() {
            return (0.0, 0.0);
        }
        times.sort_unstable_by(f64::total_cmp);
        let median = (times[(times.len() - 1) / 2] + times[times.len() / 2]) / 2.0;
        (median, times[(95 * times.len()).div_ceil(100) - 1])
    }

    /// Seconds of speech handled per second of compute.
    pub fn speed(&self) -> f64 {
        if self.compute_ms == 0.0 {
            return 0.0;
        }
        self.audio_seconds * 1000.0 / self.compute_ms
    }
}

/// One clip's result, for printing as the run goes.
#[derive(Debug, Clone, PartialEq)]
pub struct ClipResult<'a> {
    pub clip: &'a Clip,
    pub transcript: String,
    pub score: Score,
}

/// Replay the standard edits using only the supplied context. Exclude personal
/// learned rules and optional AI review so the comparison is reproducible.
pub fn dictation_text(text: &str, terms: &[String], screen: &str) -> String {
    lists::format(&context::fit(&edits::apply(text), terms, screen))
}

pub fn run(
    engine: &mut Engine,
    clips: &[Clip],
    dictation: bool,
    on_clip: &mut dyn FnMut(ClipResult<'_>),
) -> Result<Report> {
    let mut report = Report::default();
    engine.set_clean(dictation);
    for clip in clips {
        let pcm = read_wav(&clip.audio)?;
        let start = Instant::now();
        let terms = if dictation {
            context::terms(&clip.screen)
        } else {
            Vec::new()
        };
        engine.set_vocabulary(terms.clone());
        let outcome = engine.transcribe(&pcm, clip.language.as_deref())?;
        let transcript = if dictation {
            dictation_text(&outcome.text, &terms, &clip.screen)
        } else {
            outcome.text
        };
        let score = report.add(
            clip,
            &transcript,
            outcome.audio_seconds,
            start.elapsed().as_secs_f64() * 1000.0,
        );
        on_clip(ClipResult {
            clip,
            transcript,
            score,
        });
    }
    Ok(report)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn manifest(contents: &str) -> PathBuf {
        let name = format!("sawt-eval-{}-{:x}.jsonl", std::process::id(), contents.len());
        let path = std::env::temp_dir().join(name);
        fs::write(&path, contents).unwrap();
        path
    }

    #[test]
    fn manifest_paths_resolve_next_to_the_manifest() {
        let path = manifest("{\"audio\": \"a.wav\", \"text\": \"hello\"}\n\n");
        let clips = load_manifest(&path).unwrap();
        assert_eq!(clips.len(), 1);
        assert_eq!(clips[0].audio, path.parent().unwrap().join("a.wav"));
        assert_eq!(clips[0].terms, Vec::<String>::new());
    }

    #[test]
    fn a_bad_line_is_reported_with_its_number() {
        let path = manifest("{\"audio\": \"a.wav\", \"text\": \"hi\"}\nnot json\n");
        let error = load_manifest(&path).unwrap_err().to_string();
        assert!(error.contains(":2:"), "{error}");
    }

    #[test]
    fn an_empty_manifest_is_refused() {
        assert!(matches!(load_manifest(&manifest("\n")), Err(Error::Manifest(_))));
    }

    #[test]
    fn a_report_totals_words_terms_and_speed() {
        let clip = Clip {
            audio: "a.wav".into(),
            text: "send it to Sarah".to_owned(),
            language: None,
            terms: vec!["Sarah".to_owned(), "Friday".to_owned()],
            screen: String::new(),
        };
        let mut report = Report::default();
        report.add(&clip, "send it to Sarah", 4.0, 100.0);
        report.add(&clip, "send to Sera", 4.0, 300.0);
        assert_eq!(report.score.reference_words, 8);
        assert_eq!(report.score.errors(), 2);
        assert_eq!((report.terms_found, report.terms_expected), (1, 4));
        assert_eq!(report.speed(), 20.0);
        assert_eq!(report.latencies_ms(), (200.0, 300.0));
    }

    #[test]
    fn dictation_scores_the_finished_text_with_only_the_supplied_context() {
        let screen = "const [value, setValue] = useState(false)";
        assert_eq!(
            dictation_text("Um, call use state.", &context::terms(screen), screen),
            "Call useState."
        );
        assert_eq!(dictation_text("Um, call use state.", &[], ""), "Call use state.");
    }
}
