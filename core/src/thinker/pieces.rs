//! Cuts words into the pieces the network knows, and tells how words look and
//! sound without their spelling.

use std::collections::HashMap;
use std::path::Path;

use super::file::ModelFile;
use crate::Result;

/// Written before every word, in the place of the space.
const SPACE: &str = "\u{2581}";

#[derive(Default)]
pub struct Vocabulary {
    /// Every piece in alphabetical order, one after the other.
    text: Vec<u8>,
    starts: Vec<u32>,
    /// The network's number for each piece. Pieces learned first have the
    /// lowest numbers, and those are what is written most.
    numbers: Vec<u32>,
    /// Letters and what is left of them without accents.
    folds: HashMap<char, String>,
    /// A single piece numbered below this is a word everybody uses.
    common: u32,
    /// The pieces that stand for single bytes, for letters nothing else covers.
    bytes: Vec<u32>,
}

impl Vocabulary {
    /// The word list of the thinker at `path`, without the thinker.
    pub fn open(path: &Path) -> Result<Self> {
        Self::read(&mut ModelFile::open(path)?)
    }

    pub fn read(file: &mut ModelFile) -> Result<Self> {
        let text = file.table("vocabulary.text")?;
        let folds = file.table("vocabulary.folds")?;
        let folds = String::from_utf8_lossy(&file.read(&folds)?)
            .split(' ')
            .filter_map(|fold| {
                let mut letters = fold.chars();
                Some((letters.next()?, letters.as_str().to_owned()))
            })
            .collect();
        let mut vocabulary = Self {
            text: file.read(&text)?,
            starts: file.whole_numbers("vocabulary.starts")?,
            numbers: file.whole_numbers("vocabulary.pieces")?,
            folds,
            common: file.setting("thinker.common")? as u32,
            bytes: Vec::new(),
        };
        vocabulary.bytes = (0..=255_u8)
            .map(|byte| {
                vocabulary
                    .find(format!("<0x{byte:02X}>").as_bytes())
                    .unwrap_or_default()
            })
            .collect();
        Ok(vocabulary)
    }

    /// Only these words, and everybody uses all of them.
    #[cfg(test)]
    pub fn of(words: &[&str]) -> Self {
        let mut pieces: Vec<String> = Vec::new();
        for word in words {
            let word = format!("{SPACE}{word}");
            // It is put together letter by letter.
            pieces.extend(word.chars().map(String::from));
            pieces.extend(word.char_indices().skip(1).map(|(at, _)| word[..at].to_owned()));
            pieces.push(word);
        }
        pieces.sort();
        pieces.dedup();
        let mut starts = vec![0];
        for piece in &pieces {
            starts.push(starts[starts.len() - 1] + piece.len() as u32);
        }
        Self {
            text: pieces.concat().into_bytes(),
            starts,
            numbers: vec![0; pieces.len()],
            common: 1,
            bytes: vec![1; 256],
            ..Self::default()
        }
    }

    fn find(&self, piece: &[u8]) -> Option<u32> {
        let at = |index: usize| &self.text[self.starts[index] as usize..self.starts[index + 1] as usize];
        let (mut low, mut high) = (0, self.numbers.len());
        while low < high {
            let middle = usize::midpoint(low, high);
            match at(middle).cmp(piece) {
                std::cmp::Ordering::Less => low = middle + 1,
                std::cmp::Ordering::Greater => high = middle,
                std::cmp::Ordering::Equal => return Some(self.numbers[middle]),
            }
        }
        None
    }

    /// The pieces of one word. It starts from single letters and keeps joining
    /// the two neighbours whose joined piece was learned first.
    pub fn pieces(&self, word: &str) -> Vec<u32> {
        let word = format!("{SPACE}{word}");
        // Where each piece ends, and its number.
        let mut parts: Vec<(usize, u32)> = Vec::new();
        for (start, letter) in word.char_indices() {
            let end = start + letter.len_utf8();
            match self.find(&word.as_bytes()[start..end]) {
                Some(number) => parts.push((end, number)),
                // Each byte is a piece of its own; empty ranges never join.
                None => parts.extend(
                    word.as_bytes()[start..end]
                        .iter()
                        .map(|byte| (end, self.bytes[usize::from(*byte)])),
                ),
            }
        }
        let joined = |parts: &[(usize, u32)], at: usize| {
            let start = if at == 0 { 0 } else { parts[at - 1].0 };
            let (middle, end) = (parts[at].0, parts.get(at + 1)?.0);
            if start == middle || middle == end {
                return None;
            }
            self.find(&word.as_bytes()[start..end])
        };
        let mut joins: Vec<Option<u32>> = (0..parts.len()).map(|at| joined(&parts, at)).collect();
        while let Some((number, at)) = joins
            .iter()
            .enumerate()
            .filter_map(|(at, number)| Some(((*number)?, at)))
            .min()
        {
            parts[at] = (parts[at + 1].0, number);
            parts.remove(at + 1);
            joins.remove(at + 1);
            joins[at] = joined(&parts, at);
            if at > 0 {
                joins[at - 1] = joined(&parts, at - 1);
            }
        }
        parts.into_iter().map(|(_, number)| number).collect()
    }

    /// True for a word that everybody uses.
    pub fn is_common(&self, word: &str) -> bool {
        self.is_among(word, self.common)
    }

    /// True for one of the `first` pieces in the list, which starts with those
    /// that are written most.
    pub fn is_among(&self, word: &str, first: u32) -> bool {
        matches!(self.pieces(&word.to_lowercase())[..], [piece] if piece < first)
    }

    /// True for a word everybody uses, with the capital some of them have:
    /// "Monday". One with a capital further in is a name: `useState`.
    pub fn is_everyday(&self, word: &str) -> bool {
        let mut letters = word.chars();
        letters.next();
        let is_name = letters.any(char::is_uppercase) && word.contains(char::is_lowercase);
        !is_name && (matches!(self.pieces(word)[..], [piece] if piece < self.common) || self.is_common(word))
    }

    /// True for a word that is written a lot in some language, as it is or in
    /// small letters.
    pub fn is_known(&self, word: &str) -> bool {
        [word, &word.to_lowercase()]
            .iter()
            .any(|word| self.pieces(word).len() == 1)
    }

    /// Only letters and digits, small, without accents.
    pub fn letters(&self, text: &str) -> String {
        let mut letters = String::with_capacity(text.len());
        for letter in text.to_lowercase().chars() {
            match self.folds.get(&letter) {
                Some(plain) => letters.push_str(plain),
                None if letter.is_alphanumeric() => letters.push(letter),
                None => {}
            }
        }
        letters
    }
}

/// Letters that are easily heard as each other, in the order they are merged.
const SOUNDS: [(&str, &str); 16] = [
    ("ph", "f"),
    ("ck", "k"),
    ("qu", "kw"),
    ("x", "ks"),
    ("c", "k"),
    ("q", "k"),
    ("z", "s"),
    ("v", "f"),
    ("b", "p"),
    ("d", "t"),
    ("g", "k"),
    ("j", "k"),
    ("y", "i"),
    ("w", "u"),
    ("th", "t"),
    ("h", ""),
];

/// Roughly how letters sound: those heard as each other become one, vowels
/// after the first letter all sound the same, and doubles are said once.
pub fn sound(letters: &str) -> String {
    let mut sound = letters.to_owned();
    for (from, to) in SOUNDS {
        if sound.contains(from) {
            sound = sound.replace(from, to);
        }
    }
    let mut out = String::with_capacity(sound.len());
    let mut in_vowels = false;
    for (at, letter) in sound.char_indices() {
        let vowel = at > 0 && matches!(letter, 'a' | 'e' | 'i' | 'o' | 'u');
        let letter = if vowel { 'a' } else { letter };
        if !(out.ends_with(letter) || vowel && in_vowels) {
            out.push(letter);
        }
        in_vowels = vowel;
    }
    out
}

/// Text ready to be compared with others: at most 64 letters, each one byte.
#[derive(Clone, Default)]
pub struct Form {
    codes: Vec<u8>,
    /// Which letters it holds, one bit for each of 64 groups.
    holds: u64,
}

impl Form {
    pub fn new(text: &str) -> Self {
        let codes: Vec<u8> = text
            .chars()
            .take(64)
            .map(|letter| {
                if letter.is_ascii() {
                    letter as u8
                } else {
                    128 + (u32::from(letter) % 127) as u8
                }
            })
            .collect();
        let holds = codes.iter().fold(0, |holds, code| holds | 1 << (code & 63));
        Self { codes, holds }
    }

    pub fn is_empty(&self) -> bool {
        self.codes.is_empty()
    }
}

/// One text, set up to be compared with many.
pub struct Comparer {
    /// For each letter, the places where the text has it.
    places: Box<[u64; 256]>,
    length: usize,
    holds: u64,
}

impl Comparer {
    pub fn new(form: &Form) -> Self {
        let mut places = Box::new([0; 256]);
        for (at, code) in form.codes.iter().enumerate() {
            places[usize::from(*code)] |= 1 << at;
        }
        Self {
            places,
            length: form.codes.len(),
            holds: form.holds,
        }
    }

    /// The most alike the two can possibly be, found without comparing them.
    pub fn at_best(&self, other: &Form) -> f32 {
        let (a, b) = (self.length, other.codes.len());
        let mine = a - ((self.holds & !other.holds).count_ones() as usize).min(a);
        let theirs = b - ((other.holds & !self.holds).count_ones() as usize).min(b);
        2.0 * mine.min(theirs) as f32 / (a + b).max(1) as f32
    }

    /// How alike two texts are, from 0 to 1: the share of their letters that
    /// appear in both in the same order.
    pub fn alike(&self, other: &Form) -> f32 {
        let mut free = u64::MAX;
        for code in &other.codes {
            let hits = free & self.places[usize::from(*code)];
            free = free.wrapping_add(hits) | (free - hits);
        }
        let shared = if self.length == 64 {
            free.count_zeros()
        } else {
            (free | (u64::MAX << self.length)).count_zeros()
        };
        let total = self.length + other.codes.len();
        if total == 0 {
            0.0
        } else {
            2.0 * shared as f32 / total as f32
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn alike(a: &str, b: &str) -> f32 {
        let comparer = Comparer::new(&Form::new(a));
        let other = Form::new(b);
        assert!(comparer.at_best(&other) >= comparer.alike(&other) - 1e-6, "{a} {b}");
        comparer.alike(&other)
    }

    #[test]
    fn letters_in_the_same_order_make_texts_alike() {
        assert_eq!(alike("cache", "cache"), 1.0);
        assert_eq!(alike("cache", "cash"), 2.0 * 3.0 / 9.0);
        assert_eq!(alike("abc", "xyz"), 0.0);
        assert_eq!(alike("", "abc"), 0.0);
        let long = "abcdefghij".repeat(9);
        assert_eq!(alike(&long, &long), 1.0);
    }

    #[test]
    fn words_heard_as_each_other_sound_the_same() {
        assert_eq!(sound("post gress".replace(' ', "").as_str()), sound("postgres"));
        assert_eq!(sound("kwen"), sound("quen"));
        assert_eq!(sound("salt"), "salt");
        assert_eq!(sound("eye"), "ea");
    }
}
