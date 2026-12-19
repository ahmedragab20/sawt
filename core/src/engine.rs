use std::ops::Range;
use std::time::Instant;

use transcribe_cpp::{
    CancelToken, Error as RunError, Feature, Model, RunOptions, Session, TimestampKind, Transcript, TranscriptStyle,
    VadOptions, VadSession,
};

use crate::audio::SAMPLE_RATE;
use crate::catalog::{Catalog, ModelEntry};
use crate::chunks::{self, MAX_CHUNK_SECONDS};
use crate::store::Store;
use crate::{Error, Result};

/// Context kept around speech, so soft word edges are not clipped.
const PAD_SAMPLES: usize = SAMPLE_RATE * 150 / 1000;

/// Silence this long after speech means the speaker may be done, so a preview
/// transcribes up to it. It is longer than the padding, so the last chunk is
/// the same one `transcribe` cuts when only more silence follows.
const SETTLED_SAMPLES: usize = SAMPLE_RATE * 200 / 1000;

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
    vad: Option<VadSession>,
    /// What previews heard in the recording still being made.
    previews: Vec<Heard>,
    stop_previews: CancelToken,
    /// True if the model takes vocabulary terms (Whisper, Qwen3-ASR).
    takes_vocabulary: bool,
    /// Terms the model is told to expect; empty for models that take none.
    vocabulary: Vec<String>,
    /// Default on models without style control. Otherwise verbatim or clean.
    style: TranscriptStyle,
}

/// What the model heard in one chunk of a recording.
struct Heard {
    span: Range<usize>,
    print: u64,
    language: Option<String>,
    text: String,
}

impl Heard {
    /// True if this is what the model would hear in `audio`, cut at `span`.
    fn is(&self, span: &Range<usize>, audio: &[f32], language: &Option<String>) -> bool {
        self.span == *span && self.language == *language && self.print == fingerprint(audio)
    }
}

/// Tells one stretch of audio from another (FNV-1a).
fn fingerprint(audio: &[f32]) -> u64 {
    audio.iter().fold(0xcbf2_9ce4_8422_2325, |hash, sample| {
        (hash ^ u64::from(sample.to_bits())).wrapping_mul(0x0100_0000_01b3)
    })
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
        let session = model.session()?;

        let vad_artifact = &catalog.vad().artifact;
        let vad = if store.is_installed(vad_artifact) {
            Some(Model::load(store.path(vad_artifact))?.vad_session()?)
        } else {
            None
        };
        Ok(Self {
            entry,
            session,
            vad,
            previews: Vec::new(),
            stop_previews: CancelToken::new(),
            takes_vocabulary,
            vocabulary: Vec::new(),
            style,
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
        heard_text(self.session.run(&silence, &run_options(language, &[], self.style)))?;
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

        let mut parts = Vec::with_capacity(spans.len());
        let mut previewed = 0;
        for span in &spans {
            let audio = &pcm[span.clone()];
            let text = match previews.iter().find(|heard| heard.is(span, audio, &language)) {
                Some(heard) => {
                    previewed += 1;
                    heard.text.clone()
                }
                None => heard_text(
                    self.session
                        .run(audio, &run_options(language.clone(), &self.vocabulary, self.style)),
                )?,
            };
            let text = text.trim();
            if !text.is_empty() {
                parts.push(text.to_owned());
            }
        }
        Ok(Outcome {
            text: parts.join(" "),
            audio_seconds: pcm.len() as f64 / SAMPLE_RATE as f64,
            compute_ms: started.elapsed().as_secs_f64() * 1000.0,
            chunks: spans.len(),
            previewed,
        })
    }

    /// During speech the caller supplies only the most recent few seconds. This
    /// changing window is for display only. At a pause we get the entire take
    /// and can show the result of the usual, reusable preview instead.
    pub fn caption(&mut self, pcm: &[f32], language: Option<&str>, paused: bool) -> Result<String> {
        if pcm.is_empty() || self.stop_previews.is_cancelled() {
            return Ok(String::new());
        }
        if paused && self.vad.is_some() && self.prepare_preview(pcm, language, true)? {
            return Ok(self
                .previews
                .iter()
                .map(|part| part.text.trim())
                .collect::<Vec<_>>()
                .join(" "));
        }
        // A quiet buffer isn't necessarily the end of speech. Show a
        // provisional ending even when the last chunk isn't reusable yet.
        let pcm = &pcm[pcm.len().saturating_sub(6 * SAMPLE_RATE)..];
        let language = self.entry.language_hint(language)?;
        let recent = match self.preview_speech(pcm)? {
            Some(speech) => match planned(&speech, pcm.len()).last() {
                Some(span) => &pcm[span.clone()],
                None => return Ok(String::new()),
            },
            None => pcm,
        };
        Ok(self.try_preview(recent, language)?.unwrap_or_default())
    }

    fn try_preview(&mut self, audio: &[f32], language: Option<String>) -> Result<Option<String>> {
        if self.stop_previews.is_cancelled() {
            return Ok(None);
        }
        self.session.set_cancel_token(&self.stop_previews);
        let run = self
            .session
            .run(audio, &run_options(language, &self.vocabulary, self.style));
        self.session.clear_cancel_token();
        match run {
            Err(RunError::Aborted { .. }) => Ok(None),
            run => heard_text(run).map(Some),
        }
    }

    /// Transcribes ahead of time what is already settled in a recording still
    /// being made, so `transcribe` has less left to do once it ends: every chunk
    /// that later speech can't change, and the last one while the speaker is
    /// pausing. `pcm` is the recording so far, from its start. What it hears is
    /// used only if `transcribe` cuts the very same chunk from the same audio,
    /// so the text is the same with or without previews.
    pub fn preview(&mut self, pcm: &[f32], language: Option<&str>) -> Result<()> {
        self.prepare_preview(pcm, language, true).map(|_| ())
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
        let Some(speech) = self.preview_speech(pcm)? else {
            return Ok(false);
        };
        let spoken_until = speech.last().map_or(0, |span| span.end);
        let pausing = include_pause && pcm.len() - spoken_until >= SETTLED_SAMPLES;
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
            match self.try_preview(audio, language.clone()) {
                Ok(Some(text)) => heard.push(Heard {
                    span: span.clone(),
                    print: fingerprint(audio),
                    language: language.clone(),
                    text,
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

    /// Releasing the key can also interrupt the scan for speech, before
    /// recognition starts. Never leave the stop token on the final pass.
    fn preview_speech(&mut self, pcm: &[f32]) -> Result<Option<Vec<Range<usize>>>> {
        let Some(vad) = &mut self.vad else { return Ok(None) };
        vad.set_cancel_token(&self.stop_previews);
        let speech = self.speech(pcm);
        if let Some(vad) = &mut self.vad {
            vad.clear_cancel_token();
        }
        match speech {
            Err(Error::Engine(RunError::Aborted { .. })) => Ok(None),
            other => other,
        }
    }

    /// Where the speech is, or `None` without the silence model.
    fn speech(&mut self, pcm: &[f32]) -> Result<Option<Vec<Range<usize>>>> {
        let Some(vad) = &mut self.vad else {
            return Ok(None);
        };
        if pcm.is_empty() {
            return Ok(Some(Vec::new()));
        }
        let options = VadOptions {
            max_speech_ms: (MAX_CHUNK_SECONDS * 1000) as i32,
            ..VadOptions::default()
        };
        let segments = vad.run(pcm, &options)?.segments;
        Ok(Some(
            segments
                .iter()
                .map(|segment| segment.start_sample as usize..(segment.end_sample as usize).min(pcm.len()))
                .collect(),
        ))
    }
}

fn planned(speech: &[Range<usize>], total: usize) -> Vec<Range<usize>> {
    chunks::plan(speech, total, MAX_CHUNK_SECONDS * SAMPLE_RATE, PAD_SAMPLES)
}

/// The text of a run. A model stopped by its repetition or length guard still
/// returns what it heard before that, which beats losing the whole dictation.
fn heard_text(run: transcribe_cpp::Result<Transcript>) -> Result<String> {
    match run {
        Ok(transcript) => Ok(transcript.text),
        Err(
            RunError::OutputTruncated {
                partial: Some(partial), ..
            }
            | RunError::OutputRepetition {
                partial: Some(partial), ..
            },
        ) => Ok(partial.text),
        Err(error) => Err(error.into()),
    }
}

fn run_options(language: Option<String>, vocabulary: &[String], style: TranscriptStyle) -> RunOptions {
    RunOptions {
        language,
        transcript_style: style,
        timestamps: TimestampKind::None,
        vocabulary: vocabulary.to_vec(),
        ..RunOptions::default()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn partial(text: &str) -> Option<Box<Transcript>> {
        Some(Box::new(Transcript {
            text: text.to_owned(),
            ..Transcript::default()
        }))
    }

    #[test]
    fn a_repetition_stop_keeps_what_was_heard() {
        let run = Err(RunError::OutputRepetition {
            message: "loop".to_owned(),
            partial: partial("so far"),
        });
        assert_eq!(heard_text(run).unwrap(), "so far");
    }

    #[test]
    fn a_truncation_stop_keeps_what_was_heard() {
        let run = Err(RunError::OutputTruncated {
            message: "budget".to_owned(),
            partial: partial("so far"),
        });
        assert_eq!(heard_text(run).unwrap(), "so far");
    }

    #[test]
    fn a_guard_stop_with_nothing_heard_is_an_error() {
        let run = Err(RunError::OutputRepetition {
            message: "loop".to_owned(),
            partial: None,
        });
        assert!(matches!(
            heard_text(run),
            Err(crate::Error::Engine(RunError::OutputRepetition { partial: None, .. }))
        ));
    }

    #[test]
    fn other_failures_stay_failures() {
        let run = Err(RunError::InputTooLong("too much audio".to_owned()));
        assert!(heard_text(run).unwrap_err().to_string().contains("too much audio"));
    }
}
