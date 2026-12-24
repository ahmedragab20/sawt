//! Writes a dictation down once everything about it is decided.

use super::decide::{Case, Line, Plan};
use super::names::{Candidate, is_plain};
use super::pieces::Vocabulary;
use super::words::{Word, capital, closing, ends_sentence, has_dotless_i, possessive, small};

/// Marks a list item doesn't end with.
const ITEM_ENDS: [char; 7] = ['.', ',', ';', ':', '،', '؛', '。'];

/// A word, or the name that takes the place of a few.
struct Unit<'a> {
    first: usize,
    last: usize,
    name: Option<&'a str>,
    /// The marks after it.
    tail: String,
}

pub fn write(words: &[Word], candidates: &[Candidate], plan: &Plan, vocabulary: &Vocabulary) -> String {
    let units = in_order(words, candidates, plan);
    let dotless_i = has_dotless_i(words);
    let end = plan.lines[words.len()];
    let mut text = String::new();
    let mut starts_sentence = true;
    let mut number = 0;
    let mut kind = Line::None;
    for (at, unit) in units.iter().enumerate() {
        let (word, line) = (&words[unit.first], plan.lines[unit.first]);
        if line != Line::None {
            kind = line;
        }
        let ends_line = units
            .get(at + 1)
            .is_none_or(|next| plan.lines[next.first] != Line::None);
        let tail = if kind.is_item() && ends_line {
            unit.tail.trim_end_matches(ITEM_ENDS)
        } else {
            &unit.tail
        };

        number = if line == Line::Number {
            // The number that was said, or the next one.
            number_before(&words[..unit.first], &plan.cut)
                .unwrap_or(number + 1)
                .max(1)
        } else if line == Line::None {
            number
        } else {
            0
        };
        let before = match line {
            Line::None if at == 0 => String::new(),
            Line::None => word.gap.to_owned(),
            Line::Line => "\n".to_owned(),
            Line::Paragraph => "\n\n".to_owned(),
            Line::Bullet => "\n- ".to_owned(),
            Line::Number => format!("\n{number}. "),
            Line::Box => "\n- [ ] ".to_owned(),
        };
        let mut cue = (0..unit.first).rev().take_while(|&word| plan.cut[word]);
        let announced = cue.find_map(|word| (plan.lines[word] != Line::None).then_some(plan.lines[word]));
        if at > 0 && line.is_item() && announced == Some(Line::Paragraph) {
            text.push('\n');
        }
        text.push_str(if at == 0 && line.is_item() {
            &before[1..]
        } else {
            &before
        });
        text.push_str(word.before);
        let starts = starts_sentence || line != Line::None;
        let from = text.len();
        match unit.name {
            Some(name) => {
                // A name is written the way it is. Only an everyday word
                // becomes a capital at the start.
                if starts && is_plain(name, vocabulary) {
                    text.push_str(&capital(name, dotless_i));
                } else {
                    text.push_str(name);
                }
                text.push_str(possessive(words[unit.last].core, name));
            }
            None => {
                let case = plan.cases[unit.first];
                // "iPhone" and "URL" stay as they are, also at a start.
                let one_case = |mut letters: std::str::Chars| !letters.any(char::is_uppercase);
                let mut after_first = word.core.chars();
                after_first.next();
                if word.starts_small() {
                    let at_start = starts && !word.is_clipped() && one_case(after_first);
                    if case == Case::Upper || at_start && case != Case::Lower {
                        text.push_str(&capital(word.core, dotless_i));
                    } else {
                        text.push_str(word.core);
                    }
                } else if case == Case::Lower && !starts && after_first.next().is_none_or(char::is_lowercase) {
                    text.push_str(&small(word.core, dotless_i));
                } else {
                    text.push_str(word.core);
                }
            }
        }
        text.push_str(tail);
        starts_sentence = ends_sentence(&text[from..]) && !goes_on(words, plan, unit);
    }
    match end {
        Line::Line => text.push('\n'),
        Line::Paragraph => text.push_str("\n\n"),
        _ => {}
    }
    text
}

/// True if the stop after a word was heard before a small letter. It is part of
/// the word then, and no sentence ends there: "the U.S. market".
fn goes_on(words: &[Word], plan: &Plan, unit: &Unit) -> bool {
    let heard = &words[unit.last];
    heard.ends_sentence()
        && plan.goes[unit.first].is_none()
        && plan.marks[unit.last].is_none_or(|mark| heard.mark() == Some(mark))
        && words.get(unit.last + 1).is_some_and(Word::starts_small)
}

/// The number in digits that was heard for a list item. `words` are those
/// before it.
pub fn number_before(words: &[Word], cut: &[bool]) -> Option<usize> {
    let cue = words.last().filter(|_| cut[words.len() - 1])?;
    let digits: String = cue
        .whole
        .chars()
        .take(6)
        .skip_while(|letter| !letter.is_ascii_digit())
        .take_while(char::is_ascii_digit)
        .collect();
    digits.parse().ok()
}

/// What is left of the dictation, in the order it is written.
fn in_order<'a>(words: &[Word], candidates: &'a [Candidate], plan: &Plan) -> Vec<Unit<'a>> {
    let mut named: Vec<Option<&Candidate>> = vec![None; words.len()];
    for &name in &plan.names {
        let candidate = &candidates[name];
        named[candidate.from..candidate.to].fill(Some(candidate));
    }
    let heads: Vec<usize> = (0..words.len())
        .filter(|&at| !plan.cut[at] && named[at].is_none_or(|name| name.from == at))
        .collect();
    let mut order: Vec<usize> = Vec::with_capacity(heads.len());
    let mut moved: Vec<usize> = heads.iter().copied().filter(|&at| plan.goes[at].is_some()).collect();
    moved.sort_by_key(|&at| plan.goes[at]);
    let mut moved = moved.into_iter().peekable();
    let mut staying = heads.into_iter().filter(|&at| plan.goes[at].is_none()).peekable();
    for at in 0..words.len() {
        while let Some(word) = moved.next_if(|&word| plan.goes[word] == Some(at)) {
            order.push(word);
        }
        order.extend(staying.next_if_eq(&at));
    }
    let after_moved: Vec<bool> = order
        .iter()
        .enumerate()
        .map(|(at, &word)| order.get(at + 1).is_none_or(|&next| plan.goes[next] != plan.goes[word]))
        .collect();
    order
        .into_iter()
        .zip(after_moved)
        .map(|(first, is_last_moved)| {
            let last = named[first].map_or(first, |name| name.to - 1);
            let heard = heard_after(words, plan, first, last, is_last_moved);
            let tail = plan.marks[last].map_or_else(
                || heard.to_owned(),
                |mark| mark.after(words[last].whole).to_owned() + &closing(heard),
            );
            Unit {
                first,
                last,
                name: named[first].map(|name| name.name.as_str()),
                tail,
            }
        })
        .collect()
}

/// The marks after a word when the network has nothing to say: those that were
/// heard. A slip that closed the sentence leaves its stop behind, and moved
/// words take over the marks of what they replace.
fn heard_after<'a>(words: &[Word<'a>], plan: &Plan, first: usize, last: usize, is_last_moved: bool) -> &'a str {
    if let Some(place) = plan.goes[first] {
        let mut end = place;
        while end < words.len() && plan.cut[end] {
            end += 1;
        }
        return if end > place && is_last_moved {
            words[end - 1].after
        } else {
            ""
        };
    }
    if !words[last].ends_sentence() {
        let mut next = last + 1;
        let mut stop = None;
        while next < words.len() && (plan.cut[next] || plan.goes[next].is_some()) {
            if words[next].ends_sentence() {
                stop = Some(words[next].after);
            }
            next += 1;
        }
        if let Some(stop) = stop
            && words.get(next).is_none_or(Word::starts_with_capital)
        {
            return stop;
        }
    }
    words[last].after
}

#[cfg(test)]
mod tests {
    use super::super::words::{Mark, words};
    use super::*;

    /// `text` as it is written when nothing happens to it but `change`.
    fn written(text: &str, change: impl FnOnce(&mut Plan)) -> String {
        let words = words(text);
        let mut plan = Plan {
            cut: vec![false; words.len()],
            goes: vec![None; words.len()],
            names: Vec::new(),
            marks: vec![None; words.len()],
            cases: vec![Case::Same; words.len()],
            lines: vec![Line::None; words.len() + 1],
        };
        change(&mut plan);
        write(&words, &[], &plan, &Vocabulary::default())
    }

    #[test]
    fn a_stop_before_a_small_letter_ends_no_sentence() {
        for text in [
            "The U.S. market is slow this week.",
            "We close at 3 p.m. if the train is late.",
            "\"Are you coming?\" she asked.",
            "Am 24. ist das Büro zu.",
        ] {
            assert_eq!(written(text, |_| ()), text);
        }
        assert_eq!(
            written("The U.S. um, market is slow.", |plan| plan.cut[2] = true),
            "The U.S. market is slow."
        );
    }

    #[test]
    fn a_new_start_gets_a_capital() {
        assert_eq!(
            written("I'm home. Um, we should eat.", |plan| plan.cut[2] = true),
            "I'm home. We should eat."
        );
        assert_eq!(
            written("so I left it was late", |plan| plan.marks[2] = Some(Mark::Stop)),
            "So I left. It was late"
        );
        assert_eq!(
            written("bring milk iPhone cables", |plan| plan.lines[..3].fill(Line::Bullet)),
            "- Bring\n- Milk\n- iPhone cables"
        );
        assert_eq!(
            written("Eh, 's ochtends drink ik koffie.", |plan| plan.cut[0] = true),
            "'s ochtends drink ik koffie."
        );
    }

    #[test]
    fn a_list_goes_on_from_the_number_that_was_heard() {
        let list = |plan: &mut Plan| {
            for cue in [0, 2] {
                plan.cut[cue] = true;
                plan.lines[cue + 1] = Line::Number;
            }
        };
        assert_eq!(written("2. Milk. 3. Eggs.", list), "2. Milk\n3. Eggs");
        assert_eq!(written("One: milk. Two: eggs.", list), "1. Milk\n2. Eggs");
        // A number that stays has nothing to do with it.
        assert_eq!(
            written("Bus 12 leaves.", |plan| plan.lines[2] = Line::Number),
            "Bus 12\n1. Leaves"
        );
    }

    #[test]
    fn a_paragraph_announced_on_a_list_cue_keeps_its_blank_line() {
        assert_eq!(
            written("Thanks. New paragraph. Shopping list, milk, eggs.", |plan| {
                plan.cut[1..5].fill(true);
                plan.lines[3] = Line::Paragraph;
                plan.lines[5] = Line::Bullet;
                plan.lines[6] = Line::Bullet;
            }),
            "Thanks.\n\n- Milk\n- Eggs"
        );
    }

    #[test]
    fn turkish_has_two_letters_i() {
        let first_goes = |plan: &mut Plan| plan.cut[0] = true;
        assert_eq!(written("şey, iyi olur, değil mi?", first_goes), "İyi olur, değil mi?");
        assert_eq!(written("şey, iyi olur bence", first_goes), "İyi olur bence");
        assert_eq!(written("deci, iar plouă şi azi", first_goes), "Iar plouă şi azi");
        assert_eq!(written("eh, ılık bir gün", first_goes), "Ilık bir gün");
        assert_eq!(written("um, imagine that", first_goes), "Imagine that");
        // One name says nothing about the language around it.
        assert_eq!(written("um, if Erdoğan wins", first_goes), "If Erdoğan wins");
        let small = |plan: &mut Plan| plan.cases[1] = Case::Lower;
        assert_eq!(written("Ve Isı arttı", small), "Ve ısı arttı");
        assert_eq!(written("Ve İlk ağaç", small), "Ve ilk ağaç");
        assert_eq!(written("And It rains", small), "And it rains");
    }
}
