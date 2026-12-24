//! Writes a dictation down the way the network reads it.

use super::names::{Candidate, Source};
use super::network::{MAX_PIECES, OFFER_SIGNALS, Offer, Sheet, WORD_SIGNALS};
use super::pieces::Vocabulary;
use super::words::Word;

/// A name longer than this many pieces is recognized by its start.
const MAX_NAME: usize = 12;

/// The pieces a text begins and ends with.
#[derive(Clone, Copy)]
pub struct Edges {
    pub begin: u32,
    pub end: u32,
}

/// `pieces` and `times` belong to `words`. Candidates there is no room for are
/// taken off the list.
pub fn write(
    words: &[Word],
    pieces: &[Vec<u32>],
    times: Option<&[Option<(i64, i64)>]>,
    candidates: &mut Vec<Candidate>,
    vocabulary: &Vocabulary,
    edges: Edges,
) -> Sheet {
    let mut sheet = Sheet::default();
    let mut add = |piece: u32, place: usize, source: u8| {
        sheet.pieces.push(piece);
        sheet.places.push(place as i32);
        sheet.sources.push(source);
        sheet.pieces.len() - 1
    };
    add(edges.begin, 0, 0);
    let mut place = 1;
    for pieces in pieces {
        let first = place;
        for piece in pieces {
            add(*piece, place, 0);
            place += 1;
        }
        sheet.words.push((first as i32, place as i32 - 1));
    }
    add(edges.end, place, 0);
    sheet.words.push((place as i32, place as i32));
    sheet.signals = (0..words.len()).map(|at| spoken(words, times, at)).collect();

    let common = |word: &str| f32::from(u8::from(vocabulary.is_common(word)));
    let average = |marks: Vec<f32>| marks.iter().sum::<f32>() / marks.len().max(1) as f32;
    candidates.truncate((MAX_PIECES - 1 - place) / MAX_NAME);
    for candidate in candidates {
        let start = sheet.words[candidate.from].0 as usize;
        let pieces: Vec<u32> = candidate
            .name
            .split_whitespace()
            .flat_map(|word| vocabulary.pieces(word))
            .collect();
        let first = add(pieces[0], start, candidate.source as u8);
        let mut last = first;
        for (at, piece) in pieces.iter().take(MAX_NAME).enumerate().skip(1) {
            last = add(*piece, start + at, candidate.source as u8);
        }
        let signals: [f32; OFFER_SIGNALS] = [
            candidate.sounds,
            candidate.looks,
            f32::from(u8::from(candidate.looks > 0.995)),
            f32::from(u8::from(candidate.by_way)),
            (candidate.to - candidate.from) as f32 / 4.0,
            candidate.name.chars().count() as f32 / 20.0,
            f32::from(u8::from(candidate.source == Source::Screen)),
            (candidate.seen as f32).ln_1p() / 3.0,
            average(
                words[candidate.from..candidate.to]
                    .iter()
                    .map(|word| common(word.core))
                    .collect(),
            ),
            average(candidate.name.split_whitespace().map(common).collect()),
        ];
        sheet.offers.push(Offer {
            name: (first as i32, last as i32),
            words: (candidate.from, candidate.to - 1),
            signals,
        });
    }
    sheet
}

/// How a word was spoken: whether that is known, the pause before it, the pause
/// after it, and how slowly it was said.
fn spoken(words: &[Word], times: Option<&[Option<(i64, i64)>]>, at: usize) -> [f32; WORD_SIGNALS] {
    let time = |at: usize| times.and_then(|times| *times.get(at)?);
    let Some((start, end)) = time(at) else {
        return [0.0; WORD_SIGNALS];
    };
    let pause = |from: Option<(i64, i64)>, to: Option<(i64, i64)>| match (from, to) {
        (Some((_, end)), Some((start, _))) => {
            let seconds = (start - end).clamp(0, 3000) as f32 / 1000.0;
            (5.0 * seconds).ln_1p() / 3.0
        }
        _ => 0.0,
    };
    let before = at.checked_sub(1).and_then(time);
    let letters = words[at].core.chars().count().max(1) as f32;
    let pace = ((end - start) as f32 / letters).min(300.0) / 300.0;
    [1.0, pause(before, time(at)), pause(time(at), time(at + 1)), pace]
}
