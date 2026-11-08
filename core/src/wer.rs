//! Word error rate: how many words must change to turn the transcript into
//! what was actually said, relative to the words said.
//!
//! Spoken numbers are not normalized, so "three thirty" against "3:30" counts
//! as errors. Write reference text the way the model is expected to print it.

use std::ops::AddAssign;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct Score {
    pub substitutions: usize,
    pub deletions: usize,
    pub insertions: usize,
    pub reference_words: usize,
}

impl Score {
    pub fn errors(&self) -> usize {
        self.substitutions + self.deletions + self.insertions
    }

    /// As a percentage. Can pass 100, since insertions have no upper bound.
    pub fn percent(&self) -> f64 {
        if self.reference_words == 0 {
            return if self.errors() == 0 { 0.0 } else { 100.0 };
        }
        self.errors() as f64 * 100.0 / self.reference_words as f64
    }
}

impl AddAssign for Score {
    fn add_assign(&mut self, other: Self) {
        self.substitutions += other.substitutions;
        self.deletions += other.deletions;
        self.insertions += other.insertions;
        self.reference_words += other.reference_words;
    }
}

/// Lowercased words without punctuation. Arabic diacritics are dropped and
/// letter variants folded, since writers and models use them interchangeably.
pub fn normalize(text: &str) -> Vec<String> {
    let mut folded = String::with_capacity(text.len());
    for character in text.chars().flat_map(char::to_lowercase) {
        match character {
            '\'' | '’' | '\u{0640}' | '\u{064B}'..='\u{065F}' | '\u{0670}' => {}
            'أ' | 'إ' | 'آ' => folded.push('ا'),
            'ى' => folded.push('ي'),
            'ة' => folded.push('ه'),
            character if character.is_alphanumeric() => folded.push(character),
            _ => folded.push(' '),
        }
    }
    folded.split_whitespace().map(str::to_owned).collect()
}

/// Aligns the two texts word by word and counts the edits.
pub fn score(reference: &str, hypothesis: &str) -> Score {
    let reference = normalize(reference);
    let hypothesis = normalize(hypothesis);
    align(&reference, &hypothesis)
}

fn align(reference: &[String], hypothesis: &[String]) -> Score {
    // Each cell holds the cheapest alignment of the two prefixes.
    let mut previous: Vec<Score> = (0..=hypothesis.len())
        .map(|insertions| Score {
            insertions,
            ..Score::default()
        })
        .collect();
    for (row, word) in reference.iter().enumerate() {
        let mut current = vec![Score {
            deletions: row + 1,
            ..Score::default()
        }];
        for (column, candidate) in hypothesis.iter().enumerate() {
            let mut diagonal = previous[column];
            if word != candidate {
                diagonal.substitutions += 1;
            }
            let mut deletion = previous[column + 1];
            deletion.deletions += 1;
            let mut insertion = current[column];
            insertion.insertions += 1;
            let best = [diagonal, deletion, insertion].into_iter().min_by_key(Score::errors);
            current.push(best.expect("three candidates"));
        }
        previous = current;
    }
    Score {
        reference_words: reference.len(),
        ..previous[hypothesis.len()]
    }
}

/// Whether `term` appears in the transcript as whole words, in any case.
pub fn contains_term(transcript: &str, term: &str) -> bool {
    let words = normalize(transcript);
    let term = normalize(term);
    !term.is_empty() && words.windows(term.len()).any(|window| window == term)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn identical_text_scores_zero_regardless_of_case_and_punctuation() {
        assert_eq!(score("Hello, world.", "hello world").percent(), 0.0);
    }

    #[test]
    fn counts_each_kind_of_error() {
        let result = score("the quick brown fox", "the slow brown");
        assert_eq!((result.substitutions, result.deletions, result.insertions), (1, 1, 0));
        assert_eq!(result.reference_words, 4);
        assert_eq!(result.percent(), 50.0);
        assert_eq!(score("one two", "one two three").insertions, 1);
    }

    #[test]
    fn insertions_can_exceed_one_hundred_percent() {
        assert_eq!(score("hi", "hi there big world").percent(), 300.0);
    }

    #[test]
    fn an_empty_reference_is_defined() {
        assert_eq!(score("", "").percent(), 0.0);
        assert_eq!(score("", "invented text").percent(), 100.0);
    }

    #[test]
    fn apostrophes_do_not_split_words() {
        assert_eq!(normalize("don't stop"), vec!["dont", "stop"]);
    }

    #[test]
    fn arabic_diacritics_and_letter_forms_fold_together() {
        assert_eq!(score("أَحْمَد ذهبَ إلى المدرسة", "احمد ذهب الي المدرسه").errors(), 0);
    }

    #[test]
    fn scores_add_up_across_clips() {
        let mut total = score("one two", "one");
        total += score("three four five six", "three four five six");
        assert_eq!(total.percent(), 100.0 / 6.0);
    }

    #[test]
    fn terms_match_whole_words_only() {
        assert!(contains_term("Open the Hex app.", "hex"));
        assert!(!contains_term("Check the hexagon", "hex"));
        assert!(contains_term("We use open code daily", "open code"));
        assert!(!contains_term("anything", ""));
    }
}
