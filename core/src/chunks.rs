//! Decides which parts of a recording reach the model.
//!
//! Models split long audio on their own at a fixed window, which can land
//! mid-sentence and garble the words around the cut. Cutting at pauses first
//! avoids that. Pauses inside a chunk stay in it, because models read them as
//! punctuation; only leading and trailing silence is dropped.

use std::ops::Range;

/// Long enough for a full sentence, under the 30 s window of the models here.
pub const MAX_CHUNK_SECONDS: usize = 25;

/// Merges speech spans into chunks, each at most `max_len` samples long unless
/// a single span is longer. Speech that fits in one chunk stays whole. Longer
/// speech is cut at the longest pause in the back half of the chunk, because
/// that is the likeliest end of a sentence: a cut inside one makes the model
/// end it early, as in "on your own voice. and switch between them". `lead`
/// samples of context are kept before each chunk and `pad` after it, within
/// `0..total` and stopping halfway to the next chunk: audio in two chunks would
/// be transcribed twice.
pub fn plan(speech: &[Range<usize>], total: usize, max_len: usize, lead: usize, pad: usize) -> Vec<Range<usize>> {
    let spans: Vec<&Range<usize>> = speech.iter().filter(|span| span.start < span.end).collect();
    let mut chunks: Vec<Range<usize>> = Vec::new();
    let mut rest = spans.as_slice();
    while let Some(first) = rest.first() {
        let fitting = rest
            .iter()
            .take_while(|span| span.end - first.start <= max_len)
            .count()
            .max(1);
        let taken = if fitting == rest.len() {
            fitting
        } else {
            // Ties go to the later pause, which keeps more in the chunk.
            (1..=fitting)
                .filter(|&count| rest[count - 1].end - first.start >= max_len / 2)
                .max_by_key(|&count| (rest[count].start - rest[count - 1].end, count))
                .unwrap_or(fitting)
        };
        chunks.push(first.start..rest[taken - 1].end);
        rest = &rest[taken..];
    }
    let midpoints: Vec<usize> = chunks
        .windows(2)
        .map(|pair| (pair[0].end + pair[1].start) / 2)
        .collect();
    let starts = std::iter::once(0).chain(midpoints.iter().copied());
    let ends = midpoints.iter().copied().chain(std::iter::once(total));
    chunks
        .iter()
        .zip(starts.zip(ends))
        .map(|(chunk, (earliest, latest))| {
            chunk.start.saturating_sub(lead).max(earliest)..(chunk.end + pad).min(latest)
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_speech_means_no_chunks() {
        assert!(plan(&[], 1000, 100, 0, 0).is_empty());
    }

    #[test]
    fn nearby_speech_stays_together_with_its_pause() {
        assert_eq!(plan(&[10..20, 40..50], 100, 60, 0, 0), vec![10..50]);
    }

    #[test]
    fn cuts_at_the_longest_pause_in_the_back_half() {
        assert_eq!(plan(&[0..50, 60..90, 95..120], 200, 100, 0, 0), vec![0..50, 60..120]);
    }

    #[test]
    fn equal_pauses_cut_at_the_later_one() {
        assert_eq!(plan(&[0..60, 65..90, 95..120], 200, 100, 0, 0), vec![0..90, 95..120]);
    }

    #[test]
    fn a_pause_in_the_front_half_is_too_early_to_cut_at() {
        assert_eq!(plan(&[0..20, 60..90, 95..120], 200, 100, 0, 0), vec![0..90, 95..120]);
    }

    #[test]
    fn long_speech_is_cut_again_and_again() {
        assert_eq!(
            plan(&[0..60, 70..95, 100..160, 180..230, 235..260], 300, 100, 0, 0),
            vec![0..60, 70..160, 180..260]
        );
    }

    #[test]
    fn a_span_over_the_limit_stays_whole() {
        assert_eq!(plan(&[0..250], 300, 100, 0, 0), vec![0..250]);
    }

    #[test]
    fn padding_stays_inside_the_recording() {
        assert_eq!(plan(&[2..98], 100, 200, 5, 5), vec![0..100]);
    }

    #[test]
    fn touching_chunks_do_not_share_audio() {
        assert_eq!(plan(&[0..100, 100..150], 1000, 120, 20, 20), vec![0..100, 100..170]);
    }

    #[test]
    fn padding_meets_at_the_middle_of_a_short_gap() {
        assert_eq!(plan(&[0..100, 110..200], 1000, 120, 20, 20), vec![0..105, 105..220]);
    }

    #[test]
    fn padding_is_kept_in_full_across_a_long_gap() {
        assert_eq!(plan(&[0..100, 200..300], 1000, 120, 20, 20), vec![0..120, 180..320]);
    }

    #[test]
    fn the_lead_reaches_further_back_than_the_padding_reaches_on() {
        assert_eq!(plan(&[50..100, 200..300], 1000, 120, 80, 10), vec![0..110, 150..310]);
    }

    #[test]
    fn empty_spans_are_ignored() {
        assert_eq!(plan(&[5..5, 10..20], 100, 200, 0, 0), vec![10..20]);
    }
}
