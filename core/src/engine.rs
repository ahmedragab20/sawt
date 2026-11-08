use std::ops::Range;
use std::time::Instant;

use transcribe_cpp::{
    Error as RunError, Model, RunOptions, Session, TimestampKind, Transcript, VadOptions, VadSession,
};

use crate::audio::SAMPLE_RATE;
use crate::catalog::{Catalog, ModelEntry};
use crate::chunks::{self, MAX_CHUNK_SECONDS};
use crate::store::Store;
use crate::{Error, Result};

/// Context kept around speech, so soft word edges are not clipped.
const PAD_SAMPLES: usize = SAMPLE_RATE * 150 / 1000;

#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    pub text: String,
    pub audio_seconds: f64,
    pub compute_ms: f64,
    pub chunks: usize,
}

/// A loaded model, ready to transcribe. Holding one keeps dictation instant.
pub struct Engine {
    entry: ModelEntry,
    session: Session,
    vad: Option<VadSession>,
}

impl Engine {
    /// Loads `id`. Without the silence model it still works, on the whole clip.
    pub fn load(catalog: &Catalog, store: &Store, id: &str) -> Result<Self> {
        let entry = catalog.model(id)?.clone();
        if !store.is_installed(&entry.artifact) {
            return Err(Error::NotInstalled(id.to_owned()));
        }
        let session = Model::load(store.path(&entry.artifact))?.session()?;

        let vad_artifact = &catalog.vad().artifact;
        let vad = if store.is_installed(vad_artifact) {
            Some(Model::load(store.path(vad_artifact))?.vad_session()?)
        } else {
            None
        };
        Ok(Self { entry, session, vad })
    }

    pub fn model_id(&self) -> &str {
        &self.entry.id
    }

    /// Pays first-use costs now, such as compiling GPU shaders, so the first
    /// real dictation is as fast as the rest.
    pub fn prewarm(&mut self) -> Result<()> {
        let silence = vec![0.0; SAMPLE_RATE];
        let language = self.entry.language_hint(None)?;
        heard_text(self.session.run(&silence, &run_options(language)))?;
        Ok(())
    }

    /// Transcribes 16 kHz mono PCM. Audio with no speech returns empty text
    /// without reaching the model, which would otherwise invent some.
    pub fn transcribe(&mut self, pcm: &[f32], language: Option<&str>) -> Result<Outcome> {
        let language = self.entry.language_hint(language)?;
        let started = Instant::now();
        let spans = self.speech_chunks(pcm)?;

        let mut parts = Vec::with_capacity(spans.len());
        for span in &spans {
            let text = heard_text(self.session.run(&pcm[span.clone()], &run_options(language.clone())))?;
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
        })
    }

    fn speech_chunks(&mut self, pcm: &[f32]) -> Result<Vec<Range<usize>>> {
        if pcm.is_empty() {
            return Ok(Vec::new());
        }
        let Some(vad) = &mut self.vad else {
            return Ok(vec![0..pcm.len()]);
        };
        let options = VadOptions {
            max_speech_ms: (MAX_CHUNK_SECONDS * 1000) as i32,
            ..VadOptions::default()
        };
        let segments = vad.run(pcm, &options)?.segments;
        let speech: Vec<Range<usize>> = segments
            .iter()
            .map(|segment| segment.start_sample as usize..(segment.end_sample as usize).min(pcm.len()))
            .collect();
        Ok(chunks::plan(
            &speech,
            pcm.len(),
            MAX_CHUNK_SECONDS * SAMPLE_RATE,
            PAD_SAMPLES,
        ))
    }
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

fn run_options(language: Option<String>) -> RunOptions {
    RunOptions {
        language,
        timestamps: TimestampKind::None,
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
