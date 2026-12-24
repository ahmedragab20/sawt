use std::ops::Range;
use std::time::Instant;

use transcribe_cpp::{
    CancelToken, Error as RunError, Feature, Model, RunOptions, Session, TimestampKind, Transcript, TranscriptStyle,
};

use crate::audio::{SAMPLE_RATE, fingerprint};
use crate::catalog::{Catalog, ModelEntry};
use crate::chunks::{self, MAX_CHUNK_SECONDS};
use crate::speech::Detector;
use crate::store::Store;
use crate::thinker::WordTimes;
use crate::{Error, Result};

/// Context kept after speech, so soft word endings are not clipped. It is
/// shorter than the pause that ends speech, so by then the last chunk is
/// complete and a preview can transcribe it.
const PAD_SAMPLES: usize = SAMPLE_RATE * 80 / 1000;

/// Context kept before speech. The silence model is often late to a soft first
/// word, and the speech model then hears "In some cases" as "Is it".
const LEAD_SAMPLES: usize = SAMPLE_RATE;

/// Live words come from this much of the end of the recording.
const RECENT_SAMPLES: usize = SAMPLE_RATE * 6;

/// The most vocabulary terms passed to a model. More only dilutes the hint.
pub const MAX_VOCABULARY: usize = 50;

#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    pub text: String,
    pub audio_seconds: f64,
    pub compute_ms: f64,
    pub chunks: usize,
    /// How many of the chunks a [`Engine::preview`] had already transcribed.
    pub previewed: usize,
}

/// A loaded model, ready to transcribe. Holding one keeps dictation instant.
pub struct Engine {
    entry: ModelEntry,
    session: Session,
    detector: Option<Detector>,
    /// What previews heard in the recording still being made.
    previews: Vec<Heard>,
    stop_previews: CancelToken,
    /// True if the model takes vocabulary terms (Whisper, Qwen3-ASR, Parakeet).
    takes_vocabulary: bool,
    /// Terms the model is told to expect; empty for models that take none.
    vocabulary: Vec<String>,
    /// Default on models without style control. Otherwise verbatim or clean.
    style: TranscriptStyle,
    /// Words where the model can tell when each was said.
    timestamps: TimestampKind,
    /// The last complete text, for [`Engine::times`].
    said: Said,
}

/// What the model heard in one chunk of a recording.
struct Heard {
    span: Range<usize>,
    print: u64,
    language: Option<String>,
    said: Said,
}

/// Words, and when each of them was said.
#[derive(Debug, Clone, Default, PartialEq)]
struct Said {
    text: String,
    times: WordTimes,
}

impl Said {
    fn new(transcript: Transcript) -> Self {
        let text = transcript.text.trim().to_owned();
        let words = text.split_whitespace().count();
        let times = if transcript.words.len() == words {
            transcript
                .words
                .iter()
                .map(|word| Some((word.t0_ms, word.t1_ms)))
                .collect()
        } else {
            vec![None; words]
        };
        Self { text, times }
    }

    /// Adds what was said in the chunk of the recording that starts at `sample`.
    fn push(&mut self, chunk: &Self, sample: usize) {
        if chunk.text.is_empty() {
            return;
        }
        if !self.text.is_empty() {
            self.text.push(' ');
        }
        self.text.push_str(&chunk.text);
        let start = (sample * 1000 / SAMPLE_RATE) as i64;
        let times = chunk.times.iter();
        self.times
            .extend(times.map(|time| time.map(|(from, to)| (start + from, start + to))));
    }
}

impl Heard {
    /// True if this is what the model would hear in `audio`, cut at `span`.
    fn is(&self, span: &Range<usize>, audio: &[f32], language: &Option<String>) -> bool {
        self.span == *span && self.language == *language && self.print == fingerprint(audio)
    }
}

impl Engine {
    /// Loads `id`. Without the silence model it still works, on the whole clip.
    pub fn load(catalog: &Catalog, store: &Store, id: &str) -> Result<Self> {
        let entry = catalog.model(id)?.clone();
        if !store.is_installed(&entry.artifact) {
            return Err(Error::NotInstalled(id.to_owned()));
        }
        let model = Model::load(store.path(&entry.artifact))?;
        let takes_vocabulary = model.supports(Feature::Vocabulary);
        let style = if model.supports(Feature::TranscriptStyle) {
            TranscriptStyle::Verbatim
        } else {
            TranscriptStyle::Default
        };
        let timestamps = match model.capabilities()?.max_timestamp_kind {
            TimestampKind::Word | TimestampKind::Token => TimestampKind::Word,
            _ => TimestampKind::None,
        };
        let session = model.session()?;

        let vad_artifact = &catalog.vad().artifact;
        let detector = if store.is_installed(vad_artifact) {
            Some(Detector::new(&Model::load(store.path(vad_artifact))?)?)
        } else {
            None
        };
        Ok(Self {
            entry,
            session,
            detector,
            previews: Vec::new(),
            stop_previews: CancelToken::new(),
            takes_vocabulary,
            vocabulary: Vec::new(),
            style,
            timestamps,
            said: Said::default(),
        })
    }

    /// Stops previews from another thread: cancelling it ends the one running
    /// and skips the ones waiting, until the next `transcribe`.
    pub fn preview_stopper(&self) -> CancelToken {
        self.stop_previews.clone()
    }

    /// A cancelled hold has no final transcription to consume its cache.
    pub fn discard_previews(&mut self) {
        self.previews.clear();
        self.stop_previews.reset();
    }

    pub fn model_id(&self) -> &str {
        &self.entry.id
    }

    pub fn takes_vocabulary(&self) -> bool {
        self.takes_vocabulary
    }

    /// Remove false starts during decoding when supported. A preview made
    /// with the other style is no longer a valid answer for the same audio.
    pub fn set_clean(&mut self, clean: bool) {
        if self.style == TranscriptStyle::Default {
            return;
        }
        let next = if clean {
            TranscriptStyle::Clean
        } else {
            TranscriptStyle::Verbatim
        };
        if self.style != next {
            self.previews.clear();
            self.style = next;
        }
    }

    /// Tells a model that takes a vocabulary which terms to expect, most useful
    /// first; other models ignore it. New terms drop what previews heard, since
    /// the model could now hear the same audio differently.
    pub fn set_vocabulary(&mut self, mut terms: Vec<String>) {
        if !self.takes_vocabulary {
            terms.clear();
        }
        terms.truncate(MAX_VOCABULARY);
        if terms != self.vocabulary {
            self.previews.clear();
            self.vocabulary = terms;
        }
    }

    /// Pays first-use costs now, such as compiling GPU shaders, so the first
    /// real dictation is as fast as the rest.
    pub fn prewarm(&mut self) -> Result<()> {
        let silence = vec![0.0; SAMPLE_RATE];
        let language = self.entry.language_hint(None)?;
        heard(self.session.run(&silence, &self.options(language)))?;
        Ok(())
    }

    /// Transcribes 16 kHz mono PCM. Audio with no speech returns empty text
    /// without reaching the model, which would otherwise invent some. A chunk
    /// that a preview of this recording already transcribed isn't run again.
    pub fn transcribe(&mut self, pcm: &[f32], language: Option<&str>) -> Result<Outcome> {
        let language = self.entry.language_hint(language)?;
        let started = Instant::now();
        // The recording is over, so its previews serve here and nowhere else.
        let previews = std::mem::take(&mut self.previews);
        self.stop_previews.reset();
        let spans = match self.speech(pcm)? {
            Some(speech) => planned(&speech, pcm.len()),
            None if pcm.is_empty() => Vec::new(),
            None => vec![0..pcm.len()],
        };

        let mut all = Said::default();
        let mut previewed = 0;
        for span in &spans {
            let audio = &pcm[span.clone()];
            match previews.iter().find(|heard| heard.is(span, audio, &language)) {
                Some(heard) => {
                    previewed += 1;
                    all.push(&heard.said, span.start);
                }
                None => {
                    let options = self.options(language.clone());
                    all.push(&heard(self.session.run(audio, &options))?, span.start);
                }
            }
        }
        self.said = all;
        Ok(Outcome {
            text: self.said.text.clone(),
            audio_seconds: pcm.len() as f64 / SAMPLE_RATE as f64,
            compute_ms: started.elapsed().as_secs_f64() * 1000.0,
            chunks: spans.len(),
            previewed,
        })
    }

    /// When each word of `text`, as divided by spaces, was said, if that is what
    /// the last [`Engine::transcribe`] or [`Engine::caption`] at a pause heard.
    pub fn times(&self, text: &str) -> Option<&WordTimes> {
        (self.said.text == text).then_some(&self.said.times)
    }

    /// The words to show while `pcm`, the recording so far, goes on. During
    /// speech they are a guess at the last few seconds. At a pause they are the
    /// result of the usual, reusable preview, or `None` if the last word may not
    /// be over yet.
    pub fn caption(&mut self, pcm: &[f32], language: Option<&str>, paused: bool) -> Result<Option<String>> {
        if pcm.is_empty() || self.stop_previews.is_cancelled() {
            return Ok(Some(String::new()));
        }
        if paused && self.detector.is_some() {
            let ready = self.prepare_preview(pcm, language, true)?;
            let mut all = Said::default();
            self.previews
                .iter()
                .for_each(|heard| all.push(&heard.said, heard.span.start));
            self.said = all;
            return Ok(ready.then(|| self.said.text.clone()));
        }
        let language = self.entry.language_hint(language)?;
        let from = pcm.len().saturating_sub(RECENT_SAMPLES);
        let recent = match self.speech(pcm)? {
            Some(mut speech) => {
                speech.retain(|span| span.end > from);
                match planned(&speech, pcm.len()).last() {
                    Some(span) => &pcm[span.start.max(from)..span.end],
                    None => return Ok(Some(String::new())),
                }
            }
            None => &pcm[from..],
        };
        // Only what is pasted needs to know when each word was said.
        let options = RunOptions {
            timestamps: TimestampKind::None,
            ..self.options(language)
        };
        Ok(Some(self.try_preview(recent, options)?.unwrap_or_default().text))
    }

    fn try_preview(&mut self, audio: &[f32], options: RunOptions) -> Result<Option<Said>> {
        if self.stop_previews.is_cancelled() {
            return Ok(None);
        }
        self.session.set_cancel_token(&self.stop_previews);
        let run = self.session.run(audio, &options);
        self.session.clear_cancel_token();
        match run {
            Err(RunError::Aborted { .. }) => Ok(None),
            run => heard(run).map(Some),
        }
    }

    /// Transcribes ahead of time what is already settled in a recording still
    /// being made, so `transcribe` has less left to do once it ends: every chunk
    /// that later speech can't change, and the last one while the speaker is
    /// pausing. `pcm` is the recording so far, from its start. What it hears is
    /// used only if `transcribe` cuts the very same chunk from the same audio,
    /// so the text is the same with or without previews.
    ///
    /// True if that leaves nothing to do unless more is said. During a pause a
    /// false means that the last word may not be over: try again a little later.
    pub fn preview(&mut self, pcm: &[f32], language: Option<&str>) -> Result<bool> {
        self.prepare_preview(pcm, language, true)
    }

    /// During continuous dictation only prepare closed chunks. The end of
    /// the recording is still growing, even if the detector found a gap.
    pub fn checkpoint(&mut self, pcm: &[f32], language: Option<&str>) -> Result<()> {
        self.prepare_preview(pcm, language, false).map(|_| ())
    }

    /// True only if the preview covers the most recent speech.
    fn prepare_preview(&mut self, pcm: &[f32], language: Option<&str>, include_pause: bool) -> Result<bool> {
        if self.stop_previews.is_cancelled() {
            return Ok(false);
        }
        let language = self.entry.language_hint(language)?;
        let Some(speech) = self.speech(pcm)? else {
            return Ok(false);
        };
        // With all its padding there, the last chunk is the same one that
        // `transcribe` cuts if only more silence follows.
        let spoken_until = speech.last().map_or(0, |span| span.end);
        let pausing = include_pause && pcm.len() - spoken_until >= PAD_SAMPLES;
        let spans = planned(&speech, pcm.len());
        let settled = spans.len() - usize::from(!pausing && !spans.is_empty());

        // Whatever stops the loop, the previews made so far are kept.
        let mut heard = Vec::with_capacity(settled);
        let mut outcome = Ok(());
        for span in &spans[..settled] {
            let audio = &pcm[span.clone()];
            let known = self.previews.iter().position(|heard| heard.is(span, audio, &language));
            if let Some(known) = known {
                heard.push(self.previews.swap_remove(known));
                continue;
            }
            match self.try_preview(audio, self.options(language.clone())) {
                Ok(Some(said)) => heard.push(Heard {
                    span: span.clone(),
                    print: fingerprint(audio),
                    language: language.clone(),
                    said,
                }),
                Ok(None) => break,
                Err(error) => {
                    outcome = Err(error);
                    break;
                }
            }
        }
        self.previews = heard;
        outcome.map(|()| pausing && self.previews.len() == spans.len() && !self.stop_previews.is_cancelled())
    }

    fn options(&self, language: Option<String>) -> RunOptions {
        RunOptions {
            language,
            transcript_style: self.style,
            timestamps: self.timestamps,
            vocabulary: self.vocabulary.clone(),
            ..RunOptions::default()
        }
    }

    /// Where the speech is, or `None` without the silence model.
    fn speech(&mut self, pcm: &[f32]) -> Result<Option<Vec<Range<usize>>>> {
        self.detector.as_mut().map(|detector| detector.speech(pcm)).transpose()
    }
}

fn planned(speech: &[Range<usize>], total: usize) -> Vec<Range<usize>> {
    chunks::plan(
        speech,
        total,
        MAX_CHUNK_SECONDS * SAMPLE_RATE,
        LEAD_SAMPLES,
        PAD_SAMPLES,
    )
}

/// What a run heard. A model stopped by its repetition or length guard still
/// returns what it heard before that, which beats losing the whole dictation.
fn heard(run: transcribe_cpp::Result<Transcript>) -> Result<Said> {
    match run {
        Ok(transcript) => Ok(Said::new(transcript)),
        Err(
            RunError::OutputTruncated {
                partial: Some(partial), ..
            }
            | RunError::OutputRepetition {
                partial: Some(partial), ..
            },
        ) => Ok(Said::new(*partial)),
        Err(error) => Err(error.into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_start_of_a_recording_reaches_the_model_when_speech_comes_early() {
        let second = SAMPLE_RATE;
        assert_eq!(planned(&[second / 2..2 * second], 3 * second)[0].start, 0);
        assert_eq!(planned(&[4 * second..6 * second], 7 * second)[0].start, 3 * second);
    }

    fn partial(text: &str) -> Option<Box<Transcript>> {
        Some(Box::new(Transcript {
            text: text.to_owned(),
            ..Transcript::default()
        }))
    }

    #[test]
    fn every_word_knows_when_it_was_said_in_the_recording() {
        let word = |text: &str, from, to| transcribe_cpp::Word {
            text: text.to_owned(),
            t0_ms: from,
            t1_ms: to,
            ..Default::default()
        };
        let heard = |text: &str, words| {
            Said::new(Transcript {
                text: text.to_owned(),
                words,
                ..Transcript::default()
            })
        };
        let mut all = Said::default();
        all.push(
            &heard(" So far. ", vec![word("So", 80, 200), word("far.", 240, 600)]),
            0,
        );
        all.push(&heard("", Vec::new()), SAMPLE_RATE);
        all.push(&heard("So good.", vec![word("So", 100, 300)]), 2 * SAMPLE_RATE);
        all.push(&heard("Yes.", vec![word("Yes.", 100, 300)]), 5 * SAMPLE_RATE);
        assert_eq!(all.text, "So far. So good. Yes.");
        let times = [Some((80, 200)), Some((240, 600)), None, None, Some((5100, 5300))];
        assert_eq!(all.times, times);
    }

    #[test]
    fn a_repetition_stop_keeps_what_was_heard() {
        let run = Err(RunError::OutputRepetition {
            message: "loop".to_owned(),
            partial: partial("so far"),
        });
        assert_eq!(heard(run).unwrap().text, "so far");
    }

    #[test]
    fn a_truncation_stop_keeps_what_was_heard() {
        let run = Err(RunError::OutputTruncated {
            message: "budget".to_owned(),
            partial: partial("so far"),
        });
        assert_eq!(heard(run).unwrap().text, "so far");
    }

    #[test]
    fn a_guard_stop_with_nothing_heard_is_an_error() {
        let run = Err(RunError::OutputRepetition {
            message: "loop".to_owned(),
            partial: None,
        });
        assert!(matches!(
            heard(run),
            Err(crate::Error::Engine(RunError::OutputRepetition { partial: None, .. }))
        ));
    }

    #[test]
    fn other_failures_stay_failures() {
        let run = Err(RunError::InputTooLong("too much audio".to_owned()));
        assert!(heard(run).unwrap_err().to_string().contains("too much audio"));
    }
}
