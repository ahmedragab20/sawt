//! Applies the edits an English speaker makes out loud: a correction ("at 3
//! pm. No wait. 4 pm."), "scratch that", fillers such as "um", a stammered
//! phrase, and "new line" or "new paragraph". Like the list rules it goes only by
//! what was said, and text without these cues comes back exactly as it was.
//!
//! Parakeet often hears a correction as sentences of their own, "Book the
//! flight for Tuesday. No wait. Wednesday morning.", so a cue that opens a
//! sentence corrects the sentence before it. Breaks are found first, while the
//! model's marks are still there, and every later step treats one as the end of
//! a sentence.

use std::ops::Range;

use Cue::{Bare, Correction, Scratch, Swap};

use crate::lists::{is_one_of, key, words};

mod restarts;

const SENTENCE_ENDS: &[char] = &['.', '!', '?', '؟'];
const CLAUSE_ENDS: &[char] = &['.', '!', '?', '؟', ':', ',', ';', '،', '؛'];
const QUESTION_ENDS: &[char] = &['?', '؟'];

#[derive(Clone, Copy, PartialEq)]
enum Cue {
    /// Replaces what was just said with what follows: "no wait", "sorry, I mean".
    Correction,
    /// Takes back what was just said, unless the speaker restates part of it.
    Scratch,
    /// A plain "No," which only counts when what follows plainly redoes part of
    /// what came before: "Send it to John. No, to Jane."
    Bare,
    /// A soft cue, also said in plain speech, which only swaps a number, day,
    /// month, or name for another: "on Tuesday, actually Wednesday".
    Swap,
}

/// Compared through [`key`], so case and the marks between the words don't
/// matter: "No. Wait." and "Wait, no," are cues too. Longer cues come first.
/// "Delete that" isn't one, because it is also a plain instruction: "Select the
/// old logo, delete that, then upload the new one."
const CUES: &[(&[&str], Cue)] = &[
    (&["sorry", "i", "mean"], Correction),
    (&["sorry", "i", "meant"], Correction),
    (&["no", "i", "mean"], Correction),
    (&["no", "i", "meant"], Correction),
    (&["no", "wait"], Correction),
    // How Parakeet often writes "no wait" after a list item.
    (&["no", "weight"], Correction),
    (&["wait", "no"], Correction),
    (&["actually", "no"], Correction),
    (&["no", "actually"], Correction),
    (&["no", "sorry"], Correction),
    (&["sorry", "no"], Correction),
    (&["or", "rather"], Correction),
    (&["correction"], Correction),
    (&["scratch", "that"], Scratch),
    (&["strike", "that"], Scratch),
    (&["i", "mean"], Swap),
    (&["i", "meant"], Swap),
    (&["make", "that"], Swap),
    (&["actually"], Swap),
    (&["no"], Bare),
];

/// Cues that may run straight into the correction: "Sorry, I mean Sam." Every
/// other cue needs a pause after it, which keeps "No wait for me" and "Scratch
/// that itch" as they are.
const OPEN_ENDED: &[&str] = &["mean", "meant", "rather"];

/// After "I mean", these insist rather than correct: "No, I mean it."
const NOT_A_CORRECTION: &[&str] = &[
    "it", "that", "this", "what", "to", "well", "like", "you", "i", "we", "they", "he", "she", "so", "no", "yes",
];

/// A sentence that only opens with the same one of these is a new sentence, not
/// a redo: "I was about to leave, oh, no wait, I forgot my keys."
const SUBJECTS: &[&str] = &["i", "we", "you", "they", "he", "she", "it"];

/// Little words that stay put when a correction replaces the words after them:
/// "for Tuesday. No wait. Wednesday" keeps "for".
const FUNCTION_WORDS: &[&str] = &[
    "a", "an", "the", "at", "on", "in", "to", "for", "from", "by", "with", "of", "about", "around", "before", "after",
    "until", "into", "near", "this", "that", "these", "those", "my", "your", "our", "their", "his", "her", "its",
    "some", "and", "or", "but",
];

const FILLERS: &[&str] = &["um", "umm", "uh", "uhh", "uhm", "erm", "er", "hmm"];

const BREAKS: &[(&[&str], &str)] = &[(&["new", "paragraph"], "\n\n"), (&["new", "line"], "\n")];

/// A line this short keeps its comma before a break: "Hi Sam," or "Best regards,".
/// A longer one ends with a period.
const SALUTATION_WORDS: usize = 3;

#[derive(Clone, Copy, PartialEq)]
enum Kind {
    Number,
    Day,
    Month,
}

const NUMBERS: &[&str] = &[
    "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
    "fifteen", "twenty", "thirty", "forty", "fifty", "hundred", "thousand", "half",
];
const DAYS: &[&str] = &[
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
    "today",
    "tonight",
    "tomorrow",
    "yesterday",
];
const MONTHS: &[&str] = &[
    "january",
    "february",
    "march",
    "april",
    "may",
    "june",
    "july",
    "august",
    "september",
    "october",
    "november",
    "december",
];

/// Returns `text` with the spoken edits made, and unchanged if there were none.
pub fn apply(text: &str) -> String {
    // A real line break is a hard boundary even if the words on either side
    // sound like a restart. Keep blank lines and their original separators.
    if text.contains(['\r', '\n']) {
        let mut result = String::with_capacity(text.len());
        for line in text.split_inclusive(['\r', '\n']) {
            let content = line.trim_end_matches(['\r', '\n']);
            result.push_str(&apply_line(content));
            result.push_str(&line[content.len()..]);
        }
        return result;
    }
    apply_line(text)
}

fn apply_line(text: &str) -> String {
    let heard = words(text);
    let said = repaired(restarts::resolve(without_fillers(&with_breaks(&heard))));
    if said == heard {
        return text.to_owned();
    }
    joined(&said)
}

fn without_fillers(words: &[String]) -> Vec<String> {
    let mut kept: Vec<String> = Vec::with_capacity(words.len());
    let mut capitalize = false;
    for (index, word) in words.iter().enumerate() {
        if !restarts::spoken(word).is_some_and(|spoken| FILLERS.iter().any(|f| spoken.eq_ignore_ascii_case(f))) {
            kept.push(if capitalize { capitalized(word) } else { word.clone() });
            capitalize = false;
            continue;
        }
        let ends = mark(word);
        let continues = words
            .get(index + 1)
            .is_some_and(|next| next.chars().next().is_some_and(char::is_lowercase));
        match kept.last_mut() {
            None => capitalize = true,
            Some(last) if ends_sentence(last) => capitalize = true,
            // "we should, um." ends the sentence where the filler did.
            Some(last) if ends.contains(SENTENCE_ENDS) => set_mark(last, ends),
            // The pause around the filler made the comma: "should, uh, ship".
            Some(last) if continues && last.ends_with(',') => {
                last.pop();
            }
            Some(_) => {}
        }
    }
    kept
}

fn repaired(mut words: Vec<String>) -> Vec<String> {
    let mut index = 0;
    while index < words.len() {
        match repair_at(&words, index) {
            // Each repair drops at least the cue, so this ends. Going on from
            // the repair lets "3, no wait, 4, no wait, 5" end on 5.
            Some((spliced, next)) => {
                words = spliced;
                index = next;
            }
            None => index += 1,
        }
    }
    words
}

/// How a correction lands on what it corrects, `said`.
enum Fix {
    /// The correction replaces `said[at..]`.
    From(usize),
    /// The correction replaces as many words at `said[at]`, and the rest stays:
    /// "three apples. No wait, five." gives "five apples."
    Over(usize),
    /// `said` goes, and whatever comes after the cue stays.
    Drop,
}

/// The words with the edit spoken at `index` made, and where to look next.
fn repair_at(words: &[String], index: usize) -> Option<(Vec<String>, usize)> {
    if !opens_clause(words, index) {
        return None;
    }
    let &(spoken, cue) = CUES.iter().find(|(spoken, _)| said_at(words, index, spoken))?;
    let after = index + spoken.len();
    let last = &words[after - 1];
    let paused = ends_clause(last) || words.get(after).is_some_and(|next| is_break(next));
    let open_ended = is_one_of(last, OPEN_ENDED);
    let fits = match cue {
        Correction => paused || open_ended,
        Scratch => paused || after == words.len(),
        Bare => last.ends_with(','),
        Swap => true,
    };
    if !fits {
        return None;
    }
    let taken = taken_back(words, index, cue)?;
    let said = &words[taken.clone()];
    // A break isn't part of the correction; a mark is.
    let end = words[after..]
        .iter()
        .position(|word| ends_clause(word))
        .map_or(words.len(), |at| {
            after + at + usize::from(!is_break(&words[after + at]))
        });
    let correction = &words[after..end];

    let first = correction.first();
    let matching = first
        .and_then(|first| said.iter().rposition(|word| key(word) == key(first)))
        // After a subject, the word that followed it has to come again too.
        .filter(|&at| !is_one_of(&said[at], SUBJECTS) || says_again(said, at, &correction[..correction.len().min(2)]));
    let same_kind = first
        .and_then(|first| kind(first))
        .and_then(|wanted| said.iter().rposition(|word| kind(word) == Some(wanted)));
    // A question normally ends the thought. A second, short question
    // explicitly replacing its date or time is part of the same thought.
    if words[taken.end - 1].ends_with(QUESTION_ENDS)
        && !(cue == Correction
            && correction.len() <= 3
            && correction.last().is_some_and(|word| word.ends_with(QUESTION_ENDS))
            && same_kind.is_some_and(|at| says_again(said, at, correction)))
    {
        return None;
    }
    // After a full stop the correction's capital would only show a new sentence.
    let names = names_start(said, correction).filter(|_| !opens_sentence(words, after));
    let insists = first.is_some_and(|first| is_one_of(first, NOT_A_CORRECTION));
    let over_or_from = |at: usize| {
        if at + correction.len() < said.len() {
            Fix::Over(at)
        } else {
            Fix::From(at)
        }
    };
    let fix = match cue {
        Scratch => matching.map_or(Fix::Drop, Fix::From),
        _ if correction.is_empty() || (insists && (open_ended || matching.is_none())) => return None,
        Correction => matching
            .map(Fix::From)
            .or(same_kind.or(names).map(over_or_from))
            .unwrap_or_else(|| Fix::From(tail_start(said, correction))),
        Bare | Swap => {
            let whole = end == words.len() || ends_sentence(&words[end - 1]) || is_break(&words[end]);
            if correction.len() > 3 || !whole {
                return None;
            }
            // A redo is no longer than what it redoes, so "the train. No, the
            // bus wins." is the speaker carrying on.
            let echo = matching.filter(|&at| cue == Bare && at + correction.len() <= said.len());
            let swap = same_kind.filter(|&at| {
                says_again(said, at, correction) || (at + 1 == said.len() && cue == Swap && adds_unit(correction))
            });
            let name = names.filter(|_| cue == Swap);
            echo.map(Fix::From).or(swap.or(name).map(over_or_from))?
        }
    };

    let (at, inserted) = match fix {
        Fix::From(at) => (at, correction.to_vec()),
        Fix::Over(at) => {
            let span_end = at + correction.len();
            let mut inserted = correction.to_vec();
            let correction_mark = mark(&correction[correction.len() - 1]).to_owned();
            set_mark(inserted.last_mut()?, mark(&said[span_end - 1]));
            inserted.extend_from_slice(&said[span_end..]);
            set_mark(inserted.last_mut()?, &correction_mark);
            (at, inserted)
        }
        Fix::Drop => (0, Vec::new()),
    };
    let start = taken.start + at;
    let rest = if matches!(fix, Fix::Drop) { after } else { end };
    let mut spliced = words[..start].to_vec();
    spliced.extend(inserted);
    spliced.extend_from_slice(&words[rest..]);
    // "Hi Sam, I'll be late, scratch that." ends after "Hi Sam".
    if rest == words.len()
        && let Some(last) = spliced.last_mut()
        && last.ends_with(',')
    {
        set_mark(last, ".");
    }
    let opens = opens_sentence(&spliced, start);
    if let Some(first) = spliced.get_mut(start) {
        if opens {
            *first = capitalized(first);
        } else if opens_sentence(words, after) && is_one_of(first, FUNCTION_WORDS) {
            // Its capital only came from the sentence the cue ended.
            *first = lowercased(first);
        }
    }
    Some((spliced, start))
}

/// "Set it to five. Actually, fifteen seconds." The first number has no
/// unit yet. Requiring a unit keeps "actually, 25 showed up" a new thought.
fn adds_unit(correction: &[String]) -> bool {
    const UNITS: &[&str] = &[
        "second",
        "seconds",
        "millisecond",
        "milliseconds",
        "minute",
        "minutes",
        "hour",
        "hours",
        "day",
        "days",
        "week",
        "weeks",
        "dollar",
        "dollars",
        "ms",
        "bytes",
        "megabytes",
        "gigabytes",
    ];
    matches!(correction, [value, unit] if kind(value) == Some(Kind::Number) && is_one_of(unit, UNITS))
}

/// What a cue at `index` takes back: the sentence before it if it opens one.
/// Otherwise a correction looks back over the sentence so far, and "scratch
/// that" takes back only the last clause, so in "to-do list, call Sarah, send
/// the report, scratch that" only "send the report" goes.
fn taken_back(words: &[String], index: usize, cue: Cue) -> Option<Range<usize>> {
    let start = sentence_start(words, index);
    if start == index {
        return (index > 0).then(|| sentence_start(words, index - 1)..index);
    }
    if cue == Scratch {
        let clause = (start..index - 1)
            .rev()
            .find(|&at| ends_clause(&words[at]))
            .map_or(start, |at| at + 1);
        return Some(clause..index);
    }
    Some(start..index)
}

/// Where a correction that repeats none of `said` starts: as many words from the
/// end as it has, keeping a little word like "for" or "at" in front of it.
fn tail_start(said: &[String], correction: &[String]) -> usize {
    let at = said.len().saturating_sub(correction.len());
    let keeps_little_word =
        at + 1 < said.len() && is_one_of(&said[at], FUNCTION_WORDS) && !is_one_of(&correction[0], FUNCTION_WORDS);
    at + usize::from(keeps_little_word)
}

/// True if `correction` says `said[at..]` again with a new first word: "4 pm"
/// over "3 pm". "Tuesday is better" over "Monday" doesn't, so it's a new clause.
fn says_again(said: &[String], at: usize, correction: &[String]) -> bool {
    at + correction.len() <= said.len()
        && correction[1..]
            .iter()
            .zip(&said[at + 1..])
            .all(|(new, old)| key(new) == key(old))
}

/// Where a correction made only of names lands in `said`: on the names said
/// last, as many as it has, so "Jane Doe" replaces "John Smith" wherever it
/// stands. The word that opens `said` never counts, since its capital only
/// shows where the sentence starts.
fn names_start(said: &[String], correction: &[String]) -> Option<usize> {
    if correction.is_empty() || !correction.iter().all(|word| is_name(word)) {
        return None;
    }
    let last = said.iter().rposition(|word| is_name(word))?;
    let start = (last + 1).checked_sub(correction.len()).filter(|&start| start > 0)?;
    said[start..=last].iter().all(|word| is_name(word)).then_some(start)
}

/// A capitalized word that isn't a day, a month, "I", or initials like "PM".
fn is_name(word: &str) -> bool {
    let mut letters = word.chars();
    letters.next().is_some_and(char::is_uppercase)
        && letters.next().is_some_and(char::is_lowercase)
        && kind(word).is_none()
}

/// Swaps "new line" and "new paragraph" for the breaks themselves.
fn with_breaks(words: &[String]) -> Vec<String> {
    let mut kept: Vec<String> = Vec::with_capacity(words.len());
    let mut capitalize = false;
    let mut index = 0;
    while index < words.len() {
        let spoken = BREAKS.iter().find(|(spoken, _)| {
            let after = index + spoken.len();
            said_at(words, index, spoken)
                && opens_clause(words, index)
                && (after == words.len() || ends_clause(&words[after - 1]))
        });
        if let Some((spoken, gap)) = spoken {
            let line = kept.iter().rev().take_while(|word| !is_break(word)).count();
            if line > SALUTATION_WORDS
                && let Some(last) = kept.last_mut()
                && last.ends_with(',')
            {
                set_mark(last, ".");
            }
            kept.push((*gap).to_owned());
            capitalize = true;
            index += spoken.len();
            continue;
        }
        let word = &words[index];
        kept.push(if capitalize { capitalized(word) } else { word.clone() });
        capitalize = false;
        index += 1;
    }
    kept
}

/// Joins words with spaces, except around a line break.
fn joined(words: &[String]) -> String {
    let mut text = String::new();
    for word in words {
        if !word.starts_with('\n') && !text.is_empty() && !text.ends_with('\n') {
            text.push(' ');
        }
        text.push_str(word);
    }
    text
}

fn said_at(words: &[String], index: usize, spoken: &[&str]) -> bool {
    words
        .get(index..index + spoken.len())
        .is_some_and(|heard| heard.iter().zip(spoken).all(|(word, spoken)| key(word) == *spoken))
}

fn is_break(word: &str) -> bool {
    word.starts_with('\n')
}

fn ends_sentence(word: &str) -> bool {
    word.ends_with(SENTENCE_ENDS) || is_break(word)
}

fn ends_clause(word: &str) -> bool {
    word.ends_with(CLAUSE_ENDS) || is_break(word)
}

fn opens_clause(words: &[String], index: usize) -> bool {
    index == 0 || ends_clause(&words[index - 1])
}

fn opens_sentence(words: &[String], index: usize) -> bool {
    index == 0 || ends_sentence(&words[index - 1])
}

fn sentence_start(words: &[String], index: usize) -> usize {
    (0..index)
        .rev()
        .find(|&at| ends_sentence(&words[at]))
        .map_or(0, |at| at + 1)
}

fn kind(word: &str) -> Option<Kind> {
    let word = key(word);
    // "3pm" counts like "3".
    let digits = word
        .strip_suffix("pm")
        .or_else(|| word.strip_suffix("am"))
        .unwrap_or(&word);
    if !digits.is_empty() && digits.chars().all(|c| c.is_ascii_digit()) || NUMBERS.contains(&word.as_str()) {
        Some(Kind::Number)
    } else if DAYS.contains(&word.as_str()) {
        Some(Kind::Day)
    } else if MONTHS.contains(&word.as_str()) {
        Some(Kind::Month)
    } else {
        None
    }
}

/// The marks a word ends with, such as "," or ".".
fn mark(word: &str) -> &str {
    &word[word.trim_end_matches(CLAUSE_ENDS).len()..]
}

fn set_mark(word: &mut String, ends: &str) {
    word.truncate(word.trim_end_matches(CLAUSE_ENDS).len());
    word.push_str(ends);
}

fn capitalized(word: &str) -> String {
    let mut chars = word.chars();
    chars
        .next()
        .map_or_else(String::new, |first| first.to_uppercase().chain(chars).collect())
}

fn lowercased(word: &str) -> String {
    let mut chars = word.chars();
    chars
        .next()
        .map_or_else(String::new, |first| first.to_lowercase().chain(chars).collect())
}

#[cfg(test)]
mod tests {
    use super::apply;

    fn assert_each(cases: &[(&str, &str)]) {
        for (heard, expected) in cases {
            assert_eq!(&apply(heard), expected, "for: {heard}");
        }
    }

    fn assert_unchanged(cases: &[&str]) {
        for text in cases {
            assert_eq!(&apply(text), text);
        }
    }

    /// Most inputs here are what Parakeet Ultra wrote for macOS voices saying them.
    #[test]
    fn a_correction_replaces_what_it_corrects() {
        assert_each(&[
            ("Let's meet at 3 pm. No wait. 4 p.m.", "Let's meet at 4 p.m."),
            ("Let's meet at 3 p.m. No wait, 4 pm.", "Let's meet at 4 pm."),
            ("Send the file to Sarah. Sorry, I mean Sam.", "Send the file to Sam."),
            ("Send the file to Sarah, sorry, I mean Sam.", "Send the file to Sam."),
            (
                "Book the flight for Tuesday. No wait. Wednesday morning.",
                "Book the flight for Wednesday morning.",
            ),
            (
                "I'll call you tomorrow. No wait, I'll call you tonight.",
                "I'll call you tonight.",
            ),
            (
                "Let's go with the blue one. Actually no, the red one.",
                "Let's go with the red one.",
            ),
            (
                "Let's meet at the cafe. Wait, no, at the office.",
                "Let's meet at the office.",
            ),
            ("Meet at the cafe, or rather, at the office.", "Meet at the office."),
            (
                "The meeting is at 3. Correction, the meeting is at 4.",
                "The meeting is at 4.",
            ),
            ("I can do Tuesday. No wait, I can do Wednesday.", "I can do Wednesday."),
        ]);
    }

    #[test]
    fn a_number_or_day_is_corrected_in_place() {
        assert_each(&[
            ("I need three apples, no wait, five.", "I need five apples."),
            ("I need 3 apples. No wait, 5.", "I need 5 apples."),
            (
                "I need 3 apples, no wait, 5, for the pie.",
                "I need 5 apples, for the pie.",
            ),
            ("See you Monday at noon. No wait, Tuesday.", "See you Tuesday at noon."),
            // Parakeet Unified writes the time as one word.
            (
                "Let's meet at 3pm tomorrow. No wait, 4pm.",
                "Let's meet at 4pm tomorrow.",
            ),
        ]);
    }

    #[test]
    fn a_question_can_repair_its_own_time_but_not_its_answer() {
        assert_each(&[
            ("Can we meet at three? No wait, four?", "Can we meet at four?"),
            ("Is it on Monday? Sorry, I mean Tuesday?", "Is it on Tuesday?"),
        ]);
        assert_unchanged(&[
            "Is it three? No, four.",
            "Should I go now? No wait, stay.",
            "Can we meet at three? No wait, four people are coming.",
        ]);
    }

    /// What both Parakeet models wrote for these.
    #[test]
    fn a_name_is_corrected_in_place() {
        assert_each(&[
            (
                "Tell Sarah to bring the cake. No wait, Sam.",
                "Tell Sam to bring the cake.",
            ),
            (
                "Tell Zara to bring the cake, no wait, Sam.",
                "Tell Sam to bring the cake.",
            ),
            (
                "Email John Smith about the invoice. Sorry, I mean Jane Doe.",
                "Email Jane Doe about the invoice.",
            ),
            (
                "Meet me in London on the fifth. No wait, Paris.",
                "Meet me in Paris on the fifth.",
            ),
            // Not a name, so it replaces the words said last.
            (
                "Tell Sarah to bring the cake. No wait, pie.",
                "Tell Sarah to bring the pie.",
            ),
        ]);
    }

    /// What the Parakeet models wrote for these.
    #[test]
    fn a_soft_cue_swaps_only_a_word_of_the_same_kind() {
        assert_each(&[
            ("Send the file to Sarah, I mean Sam.", "Send the file to Sam."),
            ("Send the file to Sarah. I mean Sam", "Send the file to Sam"),
            ("Let's meet on Tuesday, actually Wednesday.", "Let's meet on Wednesday."),
            ("Book it for Tuesday, actually, Wednesday.", "Book it for Wednesday."),
            ("The budget is $500, make that $700.", "The budget is $700."),
            ("The budget is $500. Make that $700.", "The budget is $700."),
            ("I need three apples, I mean five.", "I need five apples."),
        ]);
        assert_unchanged(&[
            "Ask Sam for the numbers, actually, never mind.",
            "Ask Sam for the numbers. Actually, never mind.",
            "Take the old logo and make that the header.",
            "Take the old logo, make that the header.",
            "I like Tuesday, actually Wednesday is fine too.",
            "I trust Sarah, I mean she is always on time.",
            "We planned for 20 people, actually 25 showed up.",
            "We planned for 20 people. Actually, 25 showed up",
        ]);
    }

    #[test]
    fn corrections_chain_and_keep_what_follows() {
        assert_each(&[
            ("Meet at 3, no wait, 4, no wait, 5.", "Meet at 5."),
            (
                "Book it for Tuesday. No wait, Wednesday. Thanks, Sam.",
                "Book it for Wednesday. Thanks, Sam.",
            ),
            ("Hi Sam. Meet at 3. No wait. 4. See you.", "Hi Sam. Meet at 4. See you."),
        ]);
    }

    #[test]
    fn a_plain_no_corrects_only_a_short_echo() {
        assert_each(&[
            ("Send it to John. No, to Jane.", "Send it to Jane."),
            ("Send it to John, no, to Jane.", "Send it to Jane."),
            ("I'll take the train. No, the bus.", "I'll take the bus."),
            ("I need 3 apples. No, 5.", "I need 5 apples."),
            ("Meet at 3 p.m. No, 4 pm.", "Meet at 4 pm."),
        ]);
        assert_unchanged(&[
            // A new clause, not a redo. Both Parakeet models wrote the first two.
            "We could go on Monday, no, Tuesday is better.",
            "We could go on Monday. No, Tuesday is better.",
            "We could go on Monday if you like. No, Tuesday is better.",
            "I'll take the train. No, the bus wins.",
            "No, thanks, I'm full.",
            "Is it ready? No, it is not.",
            "I asked him to stay. No, he said, he had to go home now.",
            "Please, no, wait for me at the door.",
            "We tried the old plan. No, it did not work.",
        ]);
    }

    #[test]
    fn scratch_that_takes_back_what_was_just_said() {
        assert_each(&[
            (
                "The budget is $500. Scratch that. The budget is $700.",
                "The budget is $700.",
            ),
            ("I can do Tuesday. Scratch that. Wednesday works.", "Wednesday works."),
            ("I can do Tuesday, scratch that, Wednesday works.", "Wednesday works."),
            ("Thanks, Sam. I'll be late. Scratch that.", "Thanks, Sam."),
            ("Hi Sam, I'll be late, scratch that.", "Hi Sam."),
            (
                "to-do list, call Sarah, send the report, scratch that, book the flights.",
                "to-do list, call Sarah, book the flights.",
            ),
            ("I'll bring the cake, scratch that, the pie.", "I'll bring the pie."),
            ("Hi Sam. Call me later. Strike that. Email me.", "Hi Sam. Email me."),
        ]);
    }

    #[test]
    fn restarts_keep_the_completed_thought() {
        assert_each(&[
            (
                "It should should be able to reconstruct the sentence.",
                "It should be able to reconstruct the sentence.",
            ),
            (
                "Please change the, uh, change the default branch to main.",
                "Please change the default branch to main.",
            ),
            (
                "I want you to… um… I want you to review the implementation.",
                "I want you to review the implementation.",
            ),
            (
                "Or if there is an or if there is a faster model, suggest it to me.",
                "Or if there is a faster model, suggest it to me.",
            ),
            ("I want to. I want to fix this.", "I want to fix this."),
            ("Please re- re- refactor the parser.", "Please refactor the parser."),
            ("Please re-re-refactor the parser.", "Please refactor the parser."),
            ("I-I-I think we should try it.", "I think we should try it."),
            ("P-p-please change the setting.", "Please change the setting."),
            (
                "Can you check the? Check the settings page on mobile?",
                "Can you check the settings page on mobile?",
            ),
            (
                "We should should run git diff -- src && git status.",
                "We should run git diff -- src && git status.",
            ),
            ("We should, we should, we should test it.", "We should test it."),
            (
                "Can you check the. The failing tests?",
                "Can you check the failing tests?",
            ),
            (
                "I need something that matches the or fits with the context.",
                "I need something that matches or fits with the context.",
            ),
            (
                "Please check the, ah, the pull request.",
                "Please check the pull request.",
            ),
            ("It should. Should be able to do that.", "It should be able to do that."),
            ("We need to… Update the tests.", "We need to update the tests."),
            ("Please update the. Failing tests.", "Please update the failing tests."),
            (
                "Set the timeout to 5. Actually, 15 seconds.",
                "Set the timeout to 15 seconds.",
            ),
            (
                "Change it to five... actually, fifteen seconds.",
                "Change it to fifteen seconds.",
            ),
        ]);
    }

    #[test]
    fn restarts_do_not_swallow_meaningful_repetition_or_code() {
        assert_unchanged(&[
            "I really, really need this.",
            "We can can the tomatoes.",
            "I think that that is right.",
            "Go go go!",
            "Let's go. Let's go home.",
            "We should. We should?",
            "Do not delete it. Do not delete it.",
            "I need two two-factor codes.",
            "Use -i -i and --no-verify.",
            "Pass --to --to and a.b a.b.",
            "Print `the` `the`.",
            "Type the word the or a.",
            "Please keep the old or the new API.",
            "If we do not, if we do need it, tell me.",
            "I want to\nI want to keep these on separate lines.",
            "I want to. I just need more time.",
            "Use option A. The other one is slow.",
            "Send the report to Sam. Actually, 15 seconds.",
            "Use --um and --er.",
            "Read the OR operator.",
            "Should we? Should we tell them?",
            "We need to re-enter the start-up code.",
            "Set --no-no-verify and use a-b-c.",
            "Explain how to re-re-create an account.",
            "The dictionary says the. The next entry says a.",
            "Do you know what we need? We need a break.",
            "Set the API key. Then restart.",
            "The first ticket is A. The second ticket is B.",
        ]);
    }

    #[test]
    fn fillers_and_stammers_go() {
        assert_each(&[
            (
                "Um, I think we should, uh, ship it on Friday.",
                "I think we should ship it on Friday.",
            ),
            ("So um we are done.", "So we are done."),
            ("Yes, um, I agree.", "Yes, I agree."),
            ("Um.", ""),
            ("I I think the the report is ready.", "I think the report is ready."),
            ("The the plan works.", "The plan works."),
        ]);
    }

    #[test]
    fn spoken_breaks_start_a_line_or_paragraph() {
        assert_each(&[
            (
                "Hi Sam, new paragraph. Thanks for the report. New line. See you soon.",
                "Hi Sam,\n\nThanks for the report.\nSee you soon.",
            ),
            ("Milk. New line, eggs.", "Milk.\nEggs."),
            ("Thanks. New line", "Thanks.\n"),
            ("Best regards, new line, Sam.", "Best regards,\nSam."),
            (
                "Thanks for the report, new line, see you soon.",
                "Thanks for the report.\nSee you soon.",
            ),
        ]);
    }

    /// What Parakeet wrote for Daniel saying it all in one breath.
    #[test]
    fn breaks_survive_the_other_edits_around_them() {
        assert_each(&[
            (
                "Book the flight for Tuesday, no wait, Wednesday morning, new paragraph, um, shopping list, milk.",
                "Book the flight for Wednesday morning.\n\nShopping list, milk.",
            ),
            ("Thanks, um, new line, see you.", "Thanks,\nSee you."),
            (
                "Meet at 3, no wait, 4, new line, bring cake.",
                "Meet at 4.\nBring cake.",
            ),
        ]);
    }

    #[test]
    fn ordinary_sentences_are_left_alone() {
        assert_unchanged(&[
            "",
            "I mean it, this is the best plan.",
            "You can't go. No, I mean it.",
            "We are launching a new line of products.",
            "The new line. It looks great.",
            "Delete that file from the server.",
            // An instruction, as both Parakeet models wrote it.
            "Select the old logo, delete that, then upload the new one.",
            "Hi Sam. Call me later. Delete that. Email me.",
            "It still hurts. Scratch that itch for me.",
            "I was about to leave. Oh, no wait, I forgot my keys.",
            // The same, as Parakeet Unified wrote it.
            "I was about to leave, oh, no wait, I forgot my keys.",
            "No wait, it is fine.",
            "Should I go now? No wait, stay.",
            "There is no weight limit.",
            "Actually, no one came.",
            "I think that that is fine.",
            "She had had enough.",
            "Very very good.",
            "قائمة مهام. اتصل بسارة. أرسل التقرير.",
            "Spaces  and\nlines stay as they were.",
        ]);
    }
}
