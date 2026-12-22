//! Where the speech is in a recording, which may still be going on.

use std::ops::Range;

use transcribe_cpp::{Model, VadSession};

use crate::Result;
use crate::audio::{SAMPLE_RATE, fingerprint, loudness};
use crate::chunks::MAX_CHUNK_SECONDS;

/// The silence model gives the odds that it hears speech. Speech starts at these.
const SPEECH: f32 = 0.5;
/// It is over once the odds have stayed below these for `PAUSE`.
const SILENCE: f32 = 0.35;
const PAUSE: usize = SAMPLE_RATE * 100 / 1000;

/// Shorter sounds are clicks. The silence model's usual limit of 250 ms also
/// drops a quick "yes" or "no".
const CLICK: usize = SAMPLE_RATE * 150 / 1000;

/// Speech that goes on for longer without a pause is cut anyway.
const LONGEST: usize = MAX_CHUNK_SECONDS * SAMPLE_RATE;

/// The silence model misses voices much quieter than the ones it learned from,
/// so it hears a quiet recording raised until the voice is about this loud, in
/// dBFS. The speech model always hears the recording as it is.
const LEVEL: f32 = -20.0;

/// The most a recording is raised, in dB. Any more finds no more voices, and
/// starts to find words in the noise of an empty room.
const MAX_RAISE: f32 = 24.0;

/// Recordings are raised in steps this large, in dB, so that one that goes on
/// is nearly always raised the same.
const RAISE_STEP: f32 = 6.0;

/// The silence model, listening along with a recording. Asked again when there
/// is more of it, it hears only the new part.
pub struct Detector {
    session: VadSession,
    /// How many samples it judges at a time.
    frame: usize,
    /// What it has heard of the recording: how many samples, what tells them
    /// from others, and how much they were raised.
    heard: usize,
    print: u64,
    gain: f32,
    /// The odds of speech in each frame of that.
    odds: Vec<f32>,
}

impl Detector {
    pub fn new(model: &Model) -> Result<Self> {
        Ok(Self {
            session: model.vad_session()?,
            frame: model.vad_info()?.frame_samples as usize,
            heard: 0,
            print: fingerprint(&[]),
            gain: 1.0,
            odds: Vec::new(),
        })
    }

    /// The stretches of speech in `pcm`, a recording from its start. The answer
    /// doesn't depend on what was asked before.
    pub fn speech(&mut self, pcm: &[f32]) -> Result<Vec<Range<usize>>> {
        let gain = raise(loudness(pcm));
        let goes_on = pcm
            .get(..self.heard)
            .is_some_and(|start| fingerprint(start) == self.print);
        if !goes_on || gain != self.gain {
            self.forget();
            self.gain = gain;
        }
        // A last part shorter than a frame waits for the next time.
        let whole = pcm.len() - pcm.len() % self.frame;
        if whole > self.heard {
            let new: Vec<f32> = pcm[self.heard..whole]
                .iter()
                .map(|sample| (sample * gain).clamp(-1.0, 1.0))
                .collect();
            match self.session.stream_feed(&new) {
                Ok(judged) => self.odds.extend(judged.probs),
                Err(error) => {
                    self.forget();
                    return Err(error.into());
                }
            }
            self.heard = whole;
            self.print = fingerprint(&pcm[..whole]);
        }
        Ok(spans(&self.odds, self.frame, pcm.len()))
    }

    fn forget(&mut self) {
        self.session.stream_reset();
        self.heard = 0;
        self.print = fingerprint(&[]);
        self.odds.clear();
    }
}

/// The stretches of speech in `total` samples, from the odds of it in each
/// `frame` of them. One that isn't over yet reaches the end.
fn spans(odds: &[f32], frame: usize, total: usize) -> Vec<Range<usize>> {
    let mut spans = Vec::new();
    let mut start = None;
    let mut quiet = None;
    for (index, &now) in odds.iter().enumerate() {
        let at = index * frame;
        if now >= SPEECH {
            quiet = None;
            let from = *start.get_or_insert(at);
            if at - from >= LONGEST {
                // The likeliest gap between two words in the back half, with
                // more than a click after it.
                let cut = ((from + LONGEST / 2) / frame..(at - CLICK) / frame)
                    .min_by(|&a, &b| odds[a].total_cmp(&odds[b]))
                    .map_or(at, |index| index * frame);
                spans.push(from..cut);
                start = Some(cut);
            }
        } else if now < SILENCE
            && let Some(from) = start
        {
            let until = *quiet.get_or_insert(at);
            if at - until >= PAUSE {
                spans.push(from..until);
                (start, quiet) = (None, None);
            }
        }
    }
    spans.extend(start.map(|from| from..total));
    spans.retain(|span| span.len() > CLICK);
    spans
}

/// How much louder the silence model should hear a recording whose voice is at
/// `loudness` dBFS, as a factor. Never quieter.
fn raise(loudness: f32) -> f32 {
    let steps = ((LEVEL - loudness) / RAISE_STEP).round();
    10f32.powf(steps.clamp(0.0, MAX_RAISE / RAISE_STEP) * RAISE_STEP / 20.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    const FRAME: usize = 512;

    /// Spans, in frames, of runs of frames with the same odds.
    fn heard(runs: &[(usize, f32)]) -> Vec<Range<usize>> {
        let odds: Vec<f32> = runs.iter().flat_map(|&(count, odds)| vec![odds; count]).collect();
        spans(&odds, FRAME, odds.len() * FRAME)
            .iter()
            .map(|span| span.start / FRAME..span.end / FRAME)
            .collect()
    }

    #[test]
    fn speech_ends_after_a_pause_and_not_in_a_gap_between_words() {
        assert_eq!(heard(&[(10, 0.0), (20, 0.9), (10, 0.1)]), vec![10..30]);
        assert_eq!(heard(&[(20, 0.9), (3, 0.1), (20, 0.9), (10, 0.1)]), vec![0..43]);
        assert_eq!(heard(&[(20, 0.9), (6, 0.1), (20, 0.9), (10, 0.1)]), vec![0..20, 26..46]);
        // Neither sure of speech nor of silence: whatever it was goes on.
        assert_eq!(heard(&[(20, 0.4), (20, 0.9), (30, 0.4), (10, 0.1)]), vec![20..70]);
        assert!(heard(&[(50, 0.4)]).is_empty());
        assert!(heard(&[]).is_empty());
    }

    #[test]
    fn speech_that_may_go_on_reaches_the_end() {
        assert_eq!(heard(&[(10, 0.0), (20, 0.9)]), vec![10..30]);
        assert_eq!(heard(&[(10, 0.0), (20, 0.9), (4, 0.1)]), vec![10..34]);
        assert_eq!(heard(&[(10, 0.0), (20, 0.9), (5, 0.1)]), vec![10..30]);
        assert_eq!(spans(&[0.9; 10], FRAME, 10 * FRAME + 100), vec![0..10 * FRAME + 100]);
    }

    #[test]
    fn a_click_is_not_speech_and_a_quick_yes_is() {
        assert!(heard(&[(10, 0.0), (4, 0.9), (10, 0.1)]).is_empty());
        assert_eq!(heard(&[(10, 0.0), (6, 0.9), (10, 0.1)]), vec![10..16]);
    }

    #[test]
    fn endless_speech_is_cut_at_its_weakest_moment_not_in_a_word() {
        let longest = LONGEST / FRAME;
        let cut = longest * 2 / 3;
        let runs = [(cut, 0.9), (1, 0.6), (longest / 2, 0.9), (10, 0.1)];
        assert_eq!(heard(&runs), vec![0..cut, cut..cut + 1 + longest / 2]);
        // The same cut once there is more of it.
        assert_eq!(heard(&[(cut, 0.9), (1, 0.6), (longest, 0.9)])[0], 0..cut);
    }

    #[test]
    fn the_end_of_endless_speech_does_not_pass_for_a_click() {
        let longest = LONGEST / FRAME;
        let spans = heard(&[(longest - 1, 0.9), (1, 0.6), (3, 0.9), (10, 0.1)]);
        assert_eq!((spans[0].end, spans[1].end), (spans[1].start, longest + 3));
    }

    #[test]
    fn only_quiet_recordings_are_raised_and_in_steps() {
        let decibels = |loudness| (20.0 * raise(loudness).log10()).round();
        assert_eq!(decibels(-10.0), 0.0);
        assert_eq!(decibels(-20.0), 0.0);
        assert_eq!(decibels(-22.0), 0.0);
        assert_eq!(decibels(-32.0), 12.0);
        // A little more of the same voice changes nothing.
        assert_eq!(raise(-33.5), raise(-31.0));
        assert_eq!(decibels(-50.0), 24.0);
        assert_eq!(decibels(-100.0), 24.0);
    }
}
