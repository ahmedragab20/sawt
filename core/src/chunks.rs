//! Decides which parts of a recording reach the model.
//!
//! Models split long audio on their own at a fixed window, which can land
//! mid-sentence and garble the words around the cut. Cutting at pauses first
//! avoids that. Pauses inside a chunk stay in it, because models read them as
//! punctuation; only leading and trailing silence is dropped.

use std::ops::Range;

/// Long enough for a full sentence, under the 30 s window of the models here.
pub const MAX_CHUNK_SECONDS: usize = 25;

/// Merges speech spans into as few chunks as possible, each at most `max_len`
/// samples long unless a single span is longer. `pad` samples of context are
/// kept around each chunk, within `0..total` and stopping halfway to the next
/// chunk: audio in two chunks would be transcribed twice.
pub fn plan(speech: &[Range<usize>], total: usize, max_len: usize, pad: usize) -> Vec<Range<usize>> {
    let mut chunks: Vec<Range<usize>> = Vec::new();
    for span in speech.iter().filter(|span| span.start < span.end) {
        match chunks.last_mut() {
            Some(chunk) if span.end - chunk.start <= max_len => chunk.end = span.end,
            _ => chunks.push(span.clone()),
        }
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
        .map(|(chunk, (earliest, latest))| chunk.start.saturating_sub(pad).max(earliest)..(chunk.end + pad).min(latest))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn no_speech_means_no_chunks() {
        assert!(plan(&[], 1000, 100, 0).is_empty());
    }

    #[test]
    fn nearby_speech_stays_together_with_its_pause() {
        assert_eq!(plan(&[10..20, 40..50], 100, 60, 0), vec![10..50]);
    }

    #[test]
    fn cuts_at_the_pause_before_the_limit() {
        assert_eq!(plan(&[0..50, 60..90, 95..120], 200, 100, 0), vec![0..90, 95..120]);
    }

    #[test]
    fn a_span_over_the_limit_stays_whole() {
        assert_eq!(plan(&[0..250], 300, 100, 0), vec![0..250]);
    }

    #[test]
    fn padding_stays_inside_the_recording() {
        assert_eq!(plan(&[2..98], 100, 200, 5), vec![0..100]);
    }

    #[test]
    fn touching_chunks_do_not_share_audio() {
        assert_eq!(plan(&[0..100, 100..150], 1000, 120, 20), vec![0..100, 100..170]);
    }

    #[test]
    fn padding_meets_at_the_middle_of_a_short_gap() {
        assert_eq!(plan(&[0..100, 110..200], 1000, 120, 20), vec![0..105, 105..220]);
    }

    #[test]
    fn padding_is_kept_in_full_across_a_long_gap() {
        assert_eq!(plan(&[0..100, 200..300], 1000, 120, 20), vec![0..120, 180..320]);
    }

    #[test]
    fn empty_spans_are_ignored() {
        assert_eq!(plan(&[5..5, 10..20], 100, 200, 0), vec![10..20]);
    }
}
