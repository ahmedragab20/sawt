//! Turns the network's scores into decisions, keeping only those it is sure
//! enough about. Everything else stays the way it was heard.

use std::ops::Range;

use super::Around;
use super::file::ModelFile;
use super::names::{Candidate, Source, is_name, is_plain};
use super::network::{MARKS, Scores};
use super::pieces::Vocabulary;
use super::words::{Mark, Word, key};
use super::write::number_before;
use crate::Result;

/// How likely something has to be before it is done.
#[derive(Clone, Copy, Debug)]
pub struct Sure {
    /// Taking away words that are said again right after.
    pub cut: f32,
    /// Taking away words that aren't.
    pub alone: f32,
    /// Taking away words a later correction is sure to replace.
    pub along: f32,
    /// Another mark after a word.
    pub end: f32,
    /// A comma more or less, with nothing else changing around it.
    pub comma: f32,
    pub case: f32,
    /// How likely something has to have been for what depends on it to wait for
    /// it: a capital for the end of a sentence, a gap for what fills it.
    pub tie: f32,
    pub line: f32,
    pub name: f32,
    /// A name that is an everyday word, or a remembered one in place of them.
    pub plain: f32,
    /// What starting or ending a slip costs.
    pub turn: f32,
    pub moved: f32,
}

impl Sure {
    pub fn read(file: &ModelFile) -> Result<Self> {
        let get = |name: &str| file.setting(&format!("thinker.sure.{name}"));
        Ok(Self {
            cut: get("cut")?,
            alone: get("alone")?,
            along: get("along")?,
            end: get("end")?,
            comma: get("comma")?,
            case: get("case")?,
            tie: get("tie")?,
            line: get("line")?,
            name: get("name")?,
            plain: get("plain")?,
            turn: get("turn")?,
            moved: get("moved")?,
        })
    }
}

/// How to write the first letter of a word.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Case {
    #[default]
    Same,
    Lower,
    Upper,
}

/// What starts at a word.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Line {
    #[default]
    None,
    Line,
    Paragraph,
    Bullet,
    Number,
    Box,
}

impl Line {
    pub fn is_item(self) -> bool {
        matches!(self, Self::Bullet | Self::Number | Self::Box)
    }
}

const CASES: [Case; 3] = [Case::Same, Case::Lower, Case::Upper];
const LINES: [Line; 6] = [
    Line::None,
    Line::Line,
    Line::Paragraph,
    Line::Bullet,
    Line::Number,
    Line::Box,
];

/// Where the kinds of list item are in [`LINES`].
const ITEMS: Range<usize> = 3..6;

/// The likeliest of several answers, by number, and how likely it is.
type Best = (usize, f32);

/// What the network makes of one word.
#[derive(Clone, Copy, Debug, Default)]
pub struct View {
    /// How strongly the word goes, before it is made a likelihood.
    gone: f32,
    mark: Best,
    /// How likely a sentence ends after it.
    ends: f32,
    case: Best,
    /// How likely each of [`LINES`] is to start at it.
    lines: [f32; LINES.len()],
    /// The word it belongs right before, if it doesn't stay.
    goes: (Option<usize>, f32),
    /// The next likeliest such word.
    else_goes: (Option<usize>, f32),
}

fn sigmoid(score: f32) -> f32 {
    1.0 / (1.0 + (-score).exp())
}

/// The highest of a few numbers, the first of equals.
fn top(numbers: &[f32]) -> Best {
    let numbers = numbers.iter().copied().enumerate();
    numbers.fold(
        (0, f32::NEG_INFINITY),
        |top, (at, number)| if number > top.1 { (at, number) } else { top },
    )
}

/// How likely answer `at` is among all that were scored.
fn likely(scores: &[f32], at: usize) -> f32 {
    1.0 / scores.iter().map(|score| (score - scores[at]).exp()).sum::<f32>()
}

fn best(scores: &[f32]) -> Best {
    let (at, _) = top(scores);
    (at, likely(scores, at))
}

/// Reads the scores of a window whose first word is word `from` of the
/// dictation. The last view is for the end of the text.
pub fn views(scores: &Scores, from: usize) -> Vec<View> {
    let words = scores.marks.len() / MARKS;
    let moves = scores.moves.chunks_exact(words + 1);
    scores
        .marks
        .chunks_exact(MARKS)
        .zip(moves)
        .enumerate()
        .map(|(at, (marks, moves))| {
            // A word can only go back, before a word that was said earlier.
            let moves = &moves[..=at];
            let (goes, sure) = best(moves);
            let mut others = moves.to_vec();
            others[0] = f32::NEG_INFINITY;
            others[goes] = f32::NEG_INFINITY;
            let (other, _) = top(&others);
            View {
                gone: marks[0],
                mark: best(&marks[1..7]),
                ends: (0..Mark::ALL.len())
                    .filter(|&mark| Mark::ALL[mark].ends_sentence())
                    .map(|mark| likely(&marks[1..7], mark))
                    .sum(),
                case: best(&marks[7..10]),
                lines: std::array::from_fn(|line| likely(&marks[10..16], line)),
                goes: (goes.checked_sub(1).map(|word| from + word), sure),
                else_goes: (other.checked_sub(1).map(|word| from + word), likely(moves, other)),
            }
        })
        .collect()
}

/// Everything that will be done to a dictation.
#[derive(Debug, Default)]
pub struct Plan {
    pub cut: Vec<bool>,
    /// The word each word goes right before.
    pub goes: Vec<Option<usize>>,
    /// The candidates to write, by number.
    pub names: Vec<usize>,
    pub marks: Vec<Option<Mark>>,
    pub cases: Vec<Case>,
    /// One for each word, then one for the end of the text.
    pub lines: Vec<Line>,
}

/// `views` has one more than there are words; `offers` one score a candidate.
pub fn decide(
    words: &[Word],
    candidates: &[Candidate],
    views: &[View],
    offers: &[f32],
    sure: &Sure,
    vocabulary: &Vocabulary,
    around: &Around,
) -> Plan {
    let gone = slips(words, views, sure);
    let mut late = if around.keeps_slips {
        Late::new(gone)
    } else {
        put_back(words, views, sure, gone)
    };
    stay_home(&mut late);
    // Nobody dictates nothing but slips, unless there is no doubt about it.
    if late.cut.iter().all(|cut| *cut) && views[..words.len()].iter().any(|view| sigmoid(view.gone) < 0.9) {
        late.cut.fill(false);
    }
    let mut lines = starts(views, sure, &late.cut);
    // Knowing a line or list starts here makes it likelier that what announced
    // it goes. If `keep_sentences` cancels the list or line, it comes back.
    for at in 1..=words.len() {
        if lines[at] == Line::None {
            continue;
        }
        let mut before = at;
        while before > 0
            && late.goes[before - 1].is_none()
            && !late.goes.contains(&Some(before - 1))
            && (late.cut[before - 1] || sigmoid(views[before - 1].gone) >= sure.along)
            && (before == at || lines[before] == Line::None)
        {
            before -= 1;
        }
        // For a line or paragraph break, only take a cue that begins where a
        // phrase can begin ("Our customers love the new line." stays whole).
        while !lines[at].is_item() && 0 < before && before < at && words[before - 1].mark() == Some(Mark::None) {
            before += 1;
        }
        late.cut[before..at].fill(true);
    }
    keep_sentences(words, &mut lines, &mut late, views, sure, around);
    let names = choose(words, candidates, offers, sure, vocabulary, &late);
    let is_name = |at: usize| is_name(words[at].core, |word| vocabulary.is_everyday(word));
    let marks: Vec<Option<Mark>> = (0..words.len())
        .map(|at| mark(words, views, sure, &late, &lines, is_name, at))
        .collect();
    let cases = (0..words.len())
        .map(|at| match case(words, views, sure, &late, &lines, &marks, at) {
            // A name doesn't become an everyday word.
            Case::Lower if late.is_inside(words, at) && is_name(at) => Case::Same,
            case => case,
        })
        .collect();
    // Keep what was announced on words that go, so a paragraph break before a
    // list isn't lost when the list item starts on the next kept word.
    if !around.keeps_slips {
        for at in 0..words.len() {
            if late.cut[at] && 1.0 - views[at].lines[0] >= sure.line {
                lines[at] = LINES[1 + top(&views[at].lines[1..]).0];
            }
        }
    }
    Plan {
        cut: late.cut,
        goes: late.goes,
        names,
        marks,
        cases,
        lines,
    }
}

/// The mark to write after a word, if it isn't the one that was heard.
fn mark(
    words: &[Word],
    views: &[View],
    sure: &Sure,
    late: &Late,
    lines: &[Line],
    is_name: impl Fn(usize) -> bool,
    at: usize,
) -> Option<Mark> {
    let (heard, (mark, mut likely)) = (words[at].mark(), views[at].mark);
    let mark = Mark::ALL[mark];
    let next = at + 1;
    if late.said[at] {
        return None;
    }
    if mark == Mark::None && late.home.contains(&at) {
        // Meant for the place it would have gone to. Here the sentence ends the
        // way it was heard to.
        let left = late.cut[next..].iter().take_while(|cut| **cut).count();
        return words[at + left].mark().filter(|mark| mark.ends_sentence());
    }
    // Beside words that go or move, "no mark" has to be said as well.
    let beside = late.goes[at].is_some() || next < words.len() && !late.stays(next);
    if late.cut[at] || heard == Some(mark) && !beside {
        return None;
    }
    // A sentence only runs on if it is also sure how the next word is written.
    // An everyday word that keeps its capital starts one.
    let ended = heard.is_some_and(Mark::ends_sentence);
    if ended && !mark.ends_sentence() && !beside && next < words.len() && lines[next] == Line::None {
        let (case, sure) = views[next].case;
        let mut letters = words[next].core.chars();
        let has_capital = letters.next().is_some_and(char::is_uppercase) && letters.next().is_some();
        if CASES[case] != Case::Lower && has_capital && !is_name(next) {
            return None;
        }
        likely *= sure;
    }
    let changes = beside || lines[next] != Line::None || at > 0 && late.cut[at - 1];
    let only_a_comma = matches!(
        (heard, mark),
        (Some(Mark::None), Mark::Comma) | (Some(Mark::Comma), Mark::None)
    );
    let needed = if only_a_comma && !changes { sure.comma } else { sure.end };
    // A dictation that was heard without a stop at its end keeps none.
    let adds_last_stop = next == words.len() && heard == Some(Mark::None) && mark == Mark::Stop;
    (likely >= needed && !adds_last_stop).then_some(mark)
}

/// How to write the first letter of a word.
fn case(
    words: &[Word],
    views: &[View],
    sure: &Sure,
    late: &Late,
    lines: &[Line],
    marks: &[Option<Mark>],
    at: usize,
) -> Case {
    let (case, likely) = views[at].case;
    let case = CASES[case];
    if late.said[at] || likely < sure.case {
        return Case::Same;
    }
    let before = (0..at).rev().find(|&before| !late.cut[before]);
    let (Case::Upper, Some(before)) = (case, before) else {
        return case;
    };
    // Asked for because the slip before it was to go or a sentence to end there,
    // and none of it happens.
    let hoped = sigmoid(views[before].gone).max(views[before].ends) >= sure.tie;
    let ends = marks[before].map_or(words[before].ends_sentence(), Mark::ends_sentence);
    let is_here = lines[at] == Line::None && late.stays(before) && late.stays(at);
    if hoped && !ends && is_here && words[at].starts_small() {
        Case::Same
    } else {
        case
    }
}

/// Finds whole slips: the likeliest way to split the text into stretches that
/// stay and stretches that go, where every turn between the two costs something.
fn slips(words: &[Word], views: &[View], sure: &Sure) -> Vec<bool> {
    let count = words.len();
    let likely: Vec<f32> = views[..count].iter().map(|view| sigmoid(view.gone)).collect();
    let mut cut = vec![false; count];
    if likely.iter().all(|likely| *likely < 0.3) {
        return cut;
    }
    let score = |at: usize| f64::from(views[at].gone).clamp(-9.21, 9.21);
    let turn = f64::from(sure.turn);
    let (mut stays, mut goes) = (0.0, score(0) - turn);
    // Whether the best way to each of the two came from a word that goes.
    let mut from: Vec<(bool, bool)> = Vec::with_capacity(count);
    for at in 1..count {
        let (stops, starts) = (goes - turn, stays - turn);
        from.push((stops > stays, goes >= starts));
        (stays, goes) = (stays.max(stops), goes.max(starts) + score(at));
    }
    let mut going = goes > stays;
    let mut path = vec![going; count];
    for at in (0..count - 1).rev() {
        going = if going { from[at].1 } else { from[at].0 };
        path[at] = going;
    }

    let mut at = 0;
    for run in path.chunk_by(|a, b| a == b) {
        let (start, end) = (at, at + run.len());
        at = end;
        if !run[0] || is_another_step(words, start, end) {
            continue;
        }
        // Words that are said again right away are a safe cut. Others are only
        // cut when it is nearly certain.
        let slip = keys(&words[start..end]);
        let limit = count.min(end + run.len() + 3);
        let upto = (end..limit)
            .find(|&at| words[at].ends_sentence())
            .map_or(limit, |at| at + 1);
        let next = keys(&words[end..upto]);
        let same = in_common(&slip, &next);
        let again = !words[end - 1].ends_sentence()
            && if slip.len() == 1 {
                next.first() == slip.first()
            } else {
                same >= 2 && 2 * same >= slip.len()
            };
        let copies = !words[start..end].iter().any(|word| word.ends_sentence())
            && (1..=slip.len()).any(|size| {
                slip.len().is_multiple_of(size)
                    && (size > 1 || slip.len() > size)
                    && next.len() >= size
                    && slip.chunks(size).all(|copy| copy == &next[..size])
            });
        let mean = likely[start..end].iter().sum::<f32>() / run.len() as f32;
        let needed = if copies {
            sure.cut.min(0.6)
        } else if again {
            sure.cut
        } else {
            sure.alone
        };
        if mean >= needed {
            cut[start..end].fill(true);
        }
    }
    cut
}

/// True when two steps are about one thing, and nothing is put right: "Sign the
/// contract. Scan the contract and send it off." The first one is over, and the
/// next one starts with another word and names the same thing again.
fn is_another_step(words: &[Word], start: usize, end: usize) -> bool {
    let is_over = |at: usize| at == 0 || words[at - 1].mark() != Some(Mark::None);
    if end == words.len() || !is_over(start) || !is_over(end) {
        return false;
    }
    let from = (start + 1..end).rev().find(|&at| is_over(at)).unwrap_or(start);
    let step = keys(&words[from..end]);
    let next = keys(&words[end..words.len().min(end + end - from + 1)]);
    let starts_again = next.first().is_some_and(|word| keys(&words[start..end]).contains(word));
    step.len() > 2 && !starts_again && in_common(&step, &next) >= 2
}

/// The words as they are compared, without marks and capitals.
fn keys(words: &[Word]) -> Vec<String> {
    words
        .iter()
        .map(|word| key(word.whole))
        .filter(|key| !key.is_empty())
        .collect()
}

/// What starts at each word and at the end: first whether anything does, then
/// what. A list has one kind of item, the likeliest for all of them together.
fn starts(views: &[View], sure: &Sure, cut: &[bool]) -> Vec<Line> {
    let mut lines: Vec<Line> = views
        .iter()
        .enumerate()
        .map(|(at, view)| {
            let stays = cut.get(at).is_none_or(|cut| !cut);
            if stays && 1.0 - view.lines[0] >= sure.line {
                LINES[1 + top(&view.lines[1..]).0]
            } else {
                Line::None
            }
        })
        .collect();
    let started: Vec<usize> = (0..lines.len()).filter(|&at| lines[at] != Line::None).collect();
    let mut from = 0;
    while from < started.len() {
        let items = started[from..].iter().take_while(|&&at| lines[at].is_item()).count();
        let list = &started[from..from + items];
        let together: Vec<f32> = ITEMS
            .map(|kind| list.iter().map(|&at| (views[at].lines[kind] + 1e-6).ln()).sum())
            .collect();
        list.iter()
            .for_each(|&at| lines[at] = LINES[ITEMS.start + top(&together).0]);
        from += items.max(1);
    }
    lines
}

/// Not everything that sounds like a list is one, and a setting can keep
/// slips, spoken line breaks or lists. What was said for them comes back then.
fn keep_sentences(words: &[Word], lines: &mut [Line], late: &mut Late, views: &[View], sure: &Sure, around: &Around) {
    let end = lines.len() - 1;
    // Nothing follows the last cue: "Number two."
    if lines[end].is_item() {
        lines[end] = Line::None;
        late.bring_cue_back(end);
    }
    let items: Vec<usize> = (0..end).filter(|&at| lines[at].is_item()).collect();
    let one = if let [item] = items[..] { Some(item) } else { None };
    // Nor is "page 3 … page 7" a list: numbers that were heard count on.
    let number = |item: usize| number_before(&words[..item], &late.cut);
    let counts = items.windows(2).all(|pair| match (number(pair[0]), number(pair[1])) {
        (Some(before), Some(after)) => after == before + 1 || after == 1,
        _ => true,
    });
    // One item is no list, unless it was asked for: "bullet point, call Sarah".
    // The "number two" of a list that began in another dictation stays.
    let is_list = !around.keeps_lists
        && counts
        && one.is_none_or(|item| {
            let is_sure = views[item].lines[lines[item] as usize] >= sure.alone;
            late.cue(item) < item && lines[item] != Line::Number && is_sure
        });
    if !is_list {
        items.iter().for_each(|&item| lines[item] = Line::None);
        for &item in &items {
            let next = (item + 1..end).find(|at| lines[*at] != Line::None || items.contains(at));
            let last = (item..next.unwrap_or(end)).rev().find(|&at| !late.cut[at]);
            late.bring_back(late.cue(item)..item);
            late.keep(item..item + 1);
            // It ends the way it was heard to.
            last.into_iter().for_each(|last| late.keep(last..last + 1));
        }
    }
    if around.keeps_slips {
        // Only what was said to start an item goes.
        let stays = |at: &usize| *at == end || !late.cut[*at];
        let others = (0..=end).filter(|at| stays(at) && !lines[*at].is_item());
        for at in others.collect::<Vec<_>>() {
            lines[at] = Line::None;
            late.bring_cue_back(at);
        }
    }
}

/// How many words two texts share in the same order.
fn in_common(a: &[String], b: &[String]) -> usize {
    let mut row = vec![0; b.len() + 1];
    for a in a {
        let mut diagonal = 0;
        for (at, b) in b.iter().enumerate() {
            let above = row[at + 1];
            row[at + 1] = if a == b { diagonal + 1 } else { above.max(row[at]) };
            diagonal = above;
        }
    }
    row[b.len()]
}

/// What goes, and what becomes of corrections that came late.
struct Late {
    cut: Vec<bool>,
    /// The word each word goes right before.
    goes: Vec<Option<usize>>,
    /// The last word of each correction that already stands where it belongs.
    home: Vec<usize>,
    /// The words that stay exactly as they were said.
    said: Vec<bool>,
}

impl Late {
    fn new(cut: Vec<bool>) -> Self {
        let count = cut.len();
        Self {
            cut,
            goes: vec![None; count],
            home: Vec::new(),
            said: vec![false; count],
        }
    }

    /// Where the words begin that go right before `at`, unless a correction
    /// takes their place.
    fn cue(&self, at: usize) -> usize {
        let goes = |before: &usize| self.cut[*before] && !self.goes.contains(&Some(*before));
        at - (0..at).rev().take_while(goes).count()
    }

    /// These words are written as they were said.
    fn keep(&mut self, words: Range<usize>) {
        for at in words {
            self.said[at] = self.goes[at].is_none();
        }
    }

    /// These words don't go, and what stands before them ends as it was heard.
    fn bring_back(&mut self, words: Range<usize>) {
        self.cut[words.clone()].fill(false);
        self.keep(words.start.saturating_sub(1)..words.end);
    }

    /// What was said for something to start at `at` doesn't go.
    fn bring_cue_back(&mut self, at: usize) {
        let cue = self.cue(at);
        if cue < at {
            self.bring_back(cue..at);
        }
    }

    fn stays(&self, at: usize) -> bool {
        !self.cut[at] && self.goes[at].is_none()
    }

    /// True if the word before stays and no sentence was heard to end there.
    fn is_inside(&self, words: &[Word], at: usize) -> bool {
        at > 0 && !self.cut[at - 1] && !words[at - 1].ends_sentence()
    }

    /// The words that go right before `place`, in order.
    fn moved_to(&self, place: usize) -> Vec<usize> {
        (0..self.goes.len())
            .filter(|&at| self.goes[at] == Some(place))
            .collect()
    }

    /// Brings back what was to go for a correction that stays at `start`, and
    /// the words that called it off. What goes for another correction stays
    /// gone. Returns the first word that came back.
    fn give_back(&mut self, place: usize, start: usize) -> usize {
        let taken = self.goes.contains(&Some(place));
        let (mut first, mut at) = (start, place);
        while at < start {
            let end = at + self.cut[at..start].iter().take_while(|cut| **cut).count();
            if end == at {
                at += 1;
                continue;
            }
            let of_another = taken || self.goes[end].is_some() || at > 0 && self.goes[at - 1].is_some();
            if end == start || !of_another {
                self.cut[at..end].fill(false);
                first = first.min(at);
            }
            at = end;
        }
        first
    }
}

/// A correction that came late goes back into place, whole. If that isn't sure,
/// everything around it stays as it was said.
fn put_back(words: &[Word], views: &[View], sure: &Sure, cut: Vec<bool>) -> Late {
    let count = words.len();
    let mut late = Late::new(cut);
    let mut corrections: Vec<Range<usize>> = Vec::new();
    let mut at = 0;
    while at < count {
        let Some(place) = views[at].goes.0.filter(|_| !late.cut[at]) else {
            at += 1;
            continue;
        };
        let start = at;
        while at < count && !late.cut[at] && views[at].goes.0 == Some(place) {
            at += 1;
        }
        let mean = views[start..at].iter().map(|view| view.goes.1).sum::<f32>() / (at - start) as f32;
        let was_called_for = start > 0 && late.cut[start - 1];
        let moves = mean >= sure.moved && (was_called_for || is_whole(words, views, &late, at));
        corrections.push(start..at);
        if moves && !late.cut[place] {
            // Knowing what comes instead makes it likelier that a word goes.
            let replaced = (place..start).take_while(|&at| !late.cut[at] && sigmoid(views[at].gone) >= sure.along);
            let replaced = replaced.count();
            late.cut[place..place + replaced].fill(true);
        }
        // Nothing goes before a sentence that stays.
        let opens = place == 0 || words[place - 1].ends_sentence();
        if moves && (late.cut[place] || !opens && sigmoid(views[place].gone) < 0.3) {
            late.goes[start..at].fill(Some(place));
            continue;
        }
        // What was said with it doesn't move either: "…, not Kraków".
        let mut first = late.give_back(place, start);
        while at < count && !words[at - 1].ends_sentence() {
            if let Some(place) = views[at].goes.0.filter(|place| *place < start) {
                first = first.min(late.give_back(place, start));
            }
            at += 1;
        }
        late.cut[start..at].fill(false);
        for word in first..at {
            late.said[word] = late.goes[word].is_none();
        }
    }
    fill_gaps(&mut late, views, sure, &corrections);
    late
}

/// True if what is said before word `at` ends where a phrase can end: at the
/// end, at a mark, or before a word that goes or starts a sentence.
fn is_whole(words: &[Word], views: &[View], late: &Late, at: usize) -> bool {
    let opens = || views[at].case.0 == Case::Upper as usize && words[at].starts_small();
    at == words.len() || late.cut[at] || words[at - 1].mark() != Some(Mark::None) || opens()
}

/// A correction fills one place. What was cut elsewhere for it comes back.
fn fill_gaps(late: &mut Late, views: &[View], sure: &Sure, corrections: &[Range<usize>]) {
    let mut at = 0;
    while at < late.cut.len() {
        let gap = at..at + late.cut[at..].iter().take_while(|cut| **cut).count();
        at = gap.end + 1;
        let is_filled = late.goes.iter().flatten().any(|place| gap.contains(place));
        // The words right before a correction are those that called it off.
        if is_filled || corrections.iter().any(|words| words.start == gap.end) {
            continue;
        }
        let hoped = corrections.iter().filter(|words| gap.end < words.start).any(|words| {
            let others = views[words.clone()].iter().map(|view| view.else_goes);
            let here = others.filter(|(place, _)| place.is_some_and(|place| gap.contains(&place)));
            here.map(|(_, likely)| likely).sum::<f32>() >= sure.tie * words.len() as f32
        });
        if hoped {
            late.cut[gap].fill(false);
        }
    }
}

/// Where words are moved to, each place once.
fn places(goes: &[Option<usize>]) -> Vec<usize> {
    let mut places: Vec<usize> = goes.iter().flatten().copied().collect();
    places.sort_unstable();
    places.dedup();
    places
}

/// A correction with nothing left between it and its place stays: it already
/// stands there.
fn stay_home(late: &mut Late) {
    for place in places(&late.goes) {
        let moved = late.moved_to(place);
        if late.cut[place..moved[0]].iter().all(|cut| *cut) {
            moved.iter().for_each(|&at| late.goes[at] = None);
            late.home.extend(moved.last());
        }
    }
}

/// The names that were meant, the surest first, none over another.
fn choose(
    words: &[Word],
    candidates: &[Candidate],
    offers: &[f32],
    sure: &Sure,
    vocabulary: &Vocabulary,
    late: &Late,
) -> Vec<usize> {
    let mut order: Vec<usize> = (0..candidates.len()).collect();
    order.sort_by(|a, b| offers[*b].total_cmp(&offers[*a]));
    let mut chosen: Vec<usize> = Vec::new();
    for at in order {
        let candidate = &candidates[at];
        let (from, to) = (candidate.from, candidate.to);
        let everyday = is_plain(&candidate.name, vocabulary)
            || candidate.source == Source::Memory && words[from..to].iter().all(|word| vocabulary.is_common(word.core));
        let needed = if everyday { sure.name.max(sure.plain) } else { sure.name };
        if sigmoid(offers[at]) >= needed
            && !late.cut[from..to].contains(&true)
            && late.goes[from..to].iter().all(|place| *place == late.goes[from])
            && !chosen
                .iter()
                .any(|other| from < candidates[*other].to && candidates[*other].from < to)
        {
            chosen.push(at);
        }
    }
    chosen
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_in_common_keep_their_order() {
        let words = |text: &str| -> Vec<String> { text.split(' ').map(str::to_owned).collect() };
        assert_eq!(in_common(&words("the cat sat"), &words("cat the sat")), 2);
        assert_eq!(in_common(&words("a b"), &words("c d")), 0);
        assert_eq!(in_common(&[], &words("c d")), 0);
    }

    const SURE: Sure = Sure {
        cut: 0.6,
        alone: 0.8,
        along: 0.4,
        end: 0.6,
        comma: 0.9,
        case: 0.6,
        tie: 0.1,
        line: 0.6,
        name: 0.6,
        plain: 0.8,
        turn: 0.7,
        moved: 0.6,
    };

    /// A word that stays where it is, with nothing starting at it.
    fn stays() -> View {
        View {
            gone: -9.0,
            lines: [1.0, 0.0, 0.0, 0.0, 0.0, 0.0],
            goes: (None, 1.0),
            else_goes: (None, 0.0),
            ..View::default()
        }
    }

    fn goes(place: usize, likely: f32) -> View {
        View {
            goes: (Some(place), likely),
            ..stays()
        }
    }

    fn gone(score: f32) -> View {
        View { gone: score, ..stays() }
    }

    /// What `put_back` leaves of `text`, with the moved words in place.
    fn put(text: &str, views: &[View]) -> String {
        let words = super::super::words::words(text);
        let late = put_back(&words, views, &SURE, slips(&words, views, &SURE));
        let mut left = Vec::new();
        for at in 0..words.len() {
            left.extend((0..words.len()).filter(|&word| late.goes[word] == Some(at)));
            left.extend(late.stays(at).then_some(at));
        }
        left.iter().map(|&at| words[at].whole).collect::<Vec<_>>().join(" ")
    }

    #[test]
    fn a_late_correction_takes_what_it_replaces_with_it() {
        // Not sure enough to go on its own, but what comes instead settles it.
        let views = [stays(), gone(0.0), stays(), gone(9.0), gone(9.0), goes(1, 0.9), stays()];
        assert_eq!(put("Buy 3 apples. No wait, 5.", &views), "Buy 5. apples.");
    }

    #[test]
    fn an_unsure_correction_leaves_everything_as_it_was_said() {
        let views = [stays(), gone(0.0), stays(), gone(9.0), gone(9.0), goes(1, 0.5), stays()];
        assert_eq!(put("Buy 3 apples. No wait, 5.", &views), "Buy 3 apples. No wait, 5.");
    }

    #[test]
    fn two_steps_about_one_thing_both_stay() {
        let first_go = |count: usize| {
            let mut views = vec![stays(); 12];
            views[..count].fill(gone(9.0));
            views
        };
        for heard in [
            "Sign the contract. Scan the contract and send it off.",
            "Copy the link, paste the link into the new chat.",
        ] {
            assert_eq!(put(heard, &first_go(3)), heard);
        }
        // Called off, or said anew.
        assert_eq!(
            put("Sign the contract. No, scan the contract and send it.", &first_go(4)),
            "scan the contract and send it."
        );
        assert_eq!(
            put(
                "Make the button green. Make the button blue and very big.",
                &first_go(4)
            ),
            "Make the button blue and very big."
        );
    }

    #[test]
    fn only_true_repeats_get_the_lower_cut_threshold() {
        let sure = Sure {
            cut: 0.75,
            alone: 0.9,
            ..SURE
        };
        // Logit 1.5 beats the Viterbi turn cost (2 * 0.7 = 1.4) and sits
        // between `sure.cut` (0.75) and `sure.alone` (0.9): sigmoid(1.5) ~= 0.82.
        let borderline = gone(1.5);
        let kept = |text: &str, views: &[View]| -> String {
            let words = super::super::words::words(text);
            let cut = slips(&words, views, &sure);
            words
                .iter()
                .enumerate()
                .filter(|(at, _)| !cut[*at])
                .map(|(_, word)| word.whole)
                .collect::<Vec<_>>()
                .join(" ")
        };
        // Immediate single-word repeat: cut.
        assert_eq!(kept("the the cat", &[borderline, stays(), stays()]), "the cat");
        // Single word repeated further away: stays.
        assert_eq!(
            kept(
                "I, for one, I love it.",
                &[borderline, stays(), stays(), stays(), stays(), stays()]
            ),
            "I, for one, I love it."
        );
        // Two words sharing only one word with what follows: stays.
        assert_eq!(
            kept(
                "a simple, a regular chip",
                &[borderline, borderline, stays(), stays(), stays()]
            ),
            "a simple, a regular chip"
        );
        // Repeat across a sentence end: stays.
        assert_eq!(
            kept(
                "I've never been. I've lived here.",
                &[borderline, borderline, stays(), stays(), stays(), stays()]
            ),
            "I've never been. I've lived here."
        );
    }

    #[test]
    fn a_confirmed_list_item_cuts_its_cue_even_below_alone() {
        let sure = Sure {
            cut: 0.9,
            alone: 0.95,
            ..SURE
        };
        let words = super::super::words::words("Number one, buy eggs. Number two, buy milk.");
        let mut item = stays();
        item.lines = [0.05, 0.0, 0.0, 0.0, 0.95, 0.0];
        // Cue scores (~0.73) sit below `sure.alone` (0.95) but above `sure.along` (0.4).
        let cue = gone(1.0);
        let views = [cue, cue, item, stays(), cue, cue, item, stays(), stays()];
        let plan = decide(
            &words,
            &[],
            &views,
            &[],
            &sure,
            &Vocabulary::default(),
            &Around::default(),
        );
        assert_eq!(plan.cut, vec![true, true, false, false, true, true, false, false]);
        // When lists are off, those cue words come right back.
        let keep_lists = Around {
            keeps_lists: true,
            ..Around::default()
        };
        let kept_plan = decide(&words, &[], &views, &[], &sure, &Vocabulary::default(), &keep_lists);
        assert_eq!(kept_plan.cut, vec![false; 8]);
    }

    #[test]
    fn exact_multiword_or_triple_copies_use_the_lower_cut_bar() {
        let sure = Sure {
            cut: 0.9,
            alone: 0.95,
            ..SURE
        };
        let words = super::super::words::words("We should, we should, we should test it.");
        // Mean of [0.56, 0.97, 0.99, 0.99] is ~0.88: below `sure.cut` (0.9), above 0.6.
        let views = [
            gone(0.25),
            gone(3.5),
            gone(5.0),
            gone(5.0),
            stays(),
            stays(),
            stays(),
            stays(),
        ];
        assert_eq!(
            slips(&words, &views, &sure),
            vec![true, true, true, true, false, false, false, false]
        );
    }

    #[test]
    fn a_line_cue_does_not_eat_words_mid_clause() {
        let sure = Sure {
            cut: 0.9,
            alone: 0.95,
            ..SURE
        };
        let words = super::super::words::words("Our customers love the new line. Sales doubled.");
        let mut line_start = stays();
        line_start.lines = [0.1, 0.9, 0.0, 0.0, 0.0, 0.0];
        let cue = gone(1.0); // ~0.73: above `sure.along` (0.4) but below `sure.alone` (0.95)
        let views = [
            stays(),
            stays(),
            stays(),
            stays(),
            cue,
            cue,
            line_start,
            stays(),
            stays(),
        ];
        let plan = decide(
            &words,
            &[],
            &views,
            &[],
            &sure,
            &Vocabulary::default(),
            &Around::default(),
        );
        assert_eq!(plan.cut, vec![false; 8]);
    }

    #[test]
    fn a_correction_ends_where_a_phrase_can_unless_it_was_called_for() {
        // Two things to do, and the second one goes on.
        let mut views = vec![stays(); 7];
        views[0] = gone(9.0);
        views[3] = goes(0, 0.9);
        let heard = "Start the server. Stop the old one.";
        assert_eq!(put(heard, &views), heard);
        assert_eq!(
            put("Start the server. Stop, the old one.", &views),
            "Stop, the server. the old one."
        );

        let mut views = vec![stays(); 8];
        views[2] = gone(9.0);
        views[3] = gone(9.0);
        views[4] = goes(2, 0.9);
        assert_eq!(
            put("Meet on Monday no Friday if you can", &views),
            "Meet on Friday if you can"
        );
    }

    #[test]
    fn nothing_goes_before_a_sentence_that_stays() {
        let mut views = vec![stays(); 6];
        views[3] = goes(0, 0.9);
        views[4] = goes(0, 0.9);
        views[5] = goes(0, 0.9);
        let heard = "Check the title. Fix the date.";
        assert_eq!(put(heard, &views), heard);
        for view in &mut views[3..] {
            view.goes.0 = Some(1);
        }
        assert_eq!(put(heard, &views), "Check Fix the date. the title.");
    }

    #[test]
    fn a_correction_that_stays_gives_back_all_that_went_for_it() {
        // The first try goes one word further on than the correction says.
        let mut views = vec![stays(); 9];
        views[3] = gone(9.0);
        views[4] = gone(9.0);
        views[7] = goes(2, 0.5);
        views[8] = goes(2, 0.5);
        let heard = "Tell Priya that the report is ready, the summary.";
        assert_eq!(put(heard, &views), heard);
        // But not what goes for another one.
        let mut views = vec![stays(); 10];
        views[1] = gone(9.0);
        views[5] = gone(9.0);
        views[6] = goes(1, 0.9);
        views[7] = gone(9.0);
        views[8] = goes(4, 0.5);
        views[9] = goes(4, 0.5);
        assert_eq!(
            put("Tell Sarah to come Friday. No, Jo. No, on Monday.", &views),
            "Tell Jo. to come Friday. No, on Monday."
        );
    }

    #[test]
    fn a_second_correction_that_is_unsure_leaves_the_first_alone() {
        let mut views = vec![stays(); 8];
        views[2] = gone(9.0);
        views[4] = gone(9.0);
        views[5] = goes(2, 0.9);
        views[6] = gone(9.0);
        views[7] = goes(2, 0.5);
        let heard = "Move it Thursday morning. Actually, Monday. No, Friday.";
        assert_eq!(put(heard, &views), "Move it Monday. morning. No, Friday.");
    }

    #[test]
    fn a_correction_fills_only_one_gap() {
        let mut views = vec![stays(); 10];
        for at in [2, 6, 8] {
            views[at] = gone(9.0);
        }
        views[9] = goes(6, 0.8);
        let heard = "Tests in Go and run on CI again. Sorry, Linux.";
        assert_eq!(put(heard, &views), "Tests in and run on Linux. again.");
        // It might have been meant for the other one.
        views[9].else_goes = (Some(2), 0.2);
        assert_eq!(put(heard, &views), "Tests in Go and run on Linux. again.");
    }

    #[test]
    fn two_things_put_right_in_one_breath_both_go_back() {
        let mut views = vec![stays(); 10];
        for at in [1, 6, 7] {
            views[at] = gone(9.0);
        }
        views[8] = goes(1, 0.9);
        views[9] = goes(6, 0.9);
        assert_eq!(
            put("Tell Sarah to come on time Monday, no Sam Tuesday", &views),
            "Tell Sam to come on time Tuesday"
        );
    }

    /// `text` as it is written when the network sees `views` in it.
    fn written(text: &str, views: &[View]) -> String {
        written_as_set(text, views, &Around::default())
    }

    fn written_as_set(text: &str, views: &[View], around: &Around) -> String {
        written_knowing(&[], text, views, around)
    }

    /// The same when these are the words that everybody uses.
    fn written_knowing(everyday: &[&str], text: &str, views: &[View], around: &Around) -> String {
        let (words, vocabulary) = (super::super::words::words(text), Vocabulary::of(everyday));
        let plan = decide(&words, &[], views, &[], &SURE, &vocabulary, around);
        super::super::write::write(&words, &[], &plan, &vocabulary)
    }

    /// A word that starts a list item of the kind with this number, and is the
    /// only one in it.
    fn item(kind: usize) -> View {
        let mut lines = [0.0; LINES.len()];
        lines[kind] = 1.0;
        View { lines, ..stays() }
    }

    #[test]
    fn one_item_is_no_list_unless_it_was_asked_for() {
        // It ends the way it was heard to, and doesn't get a capital.
        let mut number = [gone(9.0), gone(9.0), item(4), stays(), stays()];
        number[2].case = (2, 0.9);
        number[3].mark = (0, 0.9);
        assert_eq!(written("Number two, buy eggs.", &number), "Number two, buy eggs.");
        let bullet = [gone(9.0), gone(9.0), item(3), stays()];
        assert_eq!(written("Bullet point, eggs.", &bullet), "- Eggs");
        // Nobody asked for this one.
        assert_eq!(
            written("I like eggs.", &[stays(), stays(), item(3), stays()]),
            "I like eggs."
        );
    }

    #[test]
    fn numbers_of_things_are_no_list_unless_they_count_up() {
        let views = [gone(9.0), gone(9.0), item(4), gone(9.0), gone(9.0), item(4), stays()];
        let heard = "Line 40, rename. Line 52, remove.";
        assert_eq!(written(heard, &views[..]), heard);
        assert_eq!(
            written("Step 2, rename. Step 3, remove.", &views[..]),
            "2. Rename\n3. Remove"
        );
        // A second list starts again.
        assert_eq!(
            written("Step 2, rename. Step 1, remove.", &views[..]),
            "2. Rename\n1. Remove"
        );
    }

    #[test]
    fn a_cue_with_nothing_after_it_stays() {
        let views = [gone(9.0), gone(9.0), item(4), gone(9.0), gone(9.0), item(4)];
        let heard = "Number one, eggs. Number two.";
        assert_eq!(written(heard, &views), heard);
    }

    #[test]
    fn a_name_does_not_become_an_everyday_word() {
        let mut views = vec![stays(); 4];
        views[1].case = (1, 0.9);
        assert_eq!(written("the Zustant login", &views), "The Zustant login");
        // It only had its capital because a sentence was heard to start there.
        assert_eq!(written("the. Zustant login", &views), "The. Zustant login");
    }

    #[test]
    fn each_setting_keeps_only_what_it_is_for() {
        let views = [
            gone(9.0),
            gone(9.0),
            item(4),
            gone(9.0),
            gone(9.0),
            gone(9.0),
            item(4),
            stays(),
        ];
        let heard = "Number one, eggs. Uh, number two, milk.";
        let as_set = |keeps_slips, keeps_lists| {
            let around = Around {
                keeps_slips,
                keeps_lists,
                ..Around::default()
            };
            written_as_set(heard, &views, &around)
        };
        assert_eq!(as_set(false, false), "1. Eggs\n2. Milk");
        assert_eq!(as_set(true, false), "1. Eggs\n2. Milk");
        assert_eq!(as_set(false, true), heard);
        assert_eq!(as_set(true, true), heard);

        let mut line = [stays(), gone(9.0), stays(), gone(9.0), gone(9.0), item(1), stays()];
        line[2].mark = (2, 0.9);
        let (slip, set) = ("Ask, um, Sam new line thanks.", |keeps_slips| Around {
            keeps_slips,
            ..Around::default()
        });
        assert_eq!(written_as_set(slip, &line, &set(false)), "Ask, Sam.\nThanks.");
        assert_eq!(written_as_set(slip, &line, &set(true)), slip);

        // Marks and capitals are no slips.
        let mut asks = [stays(); 4];
        asks[1].case = (2, 0.9);
        asks[2].mark = (3, 0.9);
        assert_eq!(written_as_set("Is sam in.", &asks, &set(true)), "Is Sam in?");
    }

    #[test]
    fn a_capital_meant_for_a_new_sentence_is_not_left_after_a_slip() {
        let mut views = vec![stays(); 6];
        views[1].gone = 9.0;
        views[0].ends = 0.5;
        views[2].case = (2, 0.9);
        assert_eq!(written("Buttons and and links too.", &views), "Buttons and links too.");
        // The slip was all there was before it.
        views[0].gone = 9.0;
        assert_eq!(written("Buttons and and links too.", &views), "And links too.");
    }

    #[test]
    fn a_capital_meant_for_when_a_slip_goes_waits_for_it() {
        let mut views = vec![gone(-1.0), stays(), stays(), stays(), stays()];
        views[0].mark = (1, 1.0);
        views[1].case = (2, 0.99);
        assert_eq!(written("Uh, are you coming?", &views), "Uh, are you coming?");
        views[0].gone = -5.0;
        assert_eq!(written("Uh, are you coming?", &views), "Uh, Are you coming?");
    }

    #[test]
    fn a_correction_that_stands_where_it_belongs_ends_like_its_sentence() {
        let mut views = vec![
            stays(),
            gone(9.0),
            gone(9.0),
            goes(1, 0.9),
            gone(9.0),
            gone(9.0),
            stays(),
        ];
        views[0].mark = (0, 0.9);
        views[3].mark = (0, 0.9);
        assert_eq!(written("Ask Tom. No Sam, not Tom.", &views), "Ask Sam.");
        assert_eq!(written("Ask Tom? No Sam? not Tom", &views), "Ask Sam?");
    }

    #[test]
    fn a_correction_that_does_not_move_stays_as_it_was_said() {
        let mut views = vec![stays(), stays(), gone(9.0), goes(0, 0.5), goes(0, 0.5), stays()];
        views[3].case = (2, 0.9);
        views[4].mark = (0, 0.9);
        let heard = "Ask Sam. Actually, never mind.";
        assert_eq!(written(heard, &views), heard);
    }

    #[test]
    fn a_capital_meant_for_a_new_sentence_waits_for_its_stop() {
        let mut views = vec![stays(); 7];
        views[1].mark = (1, 0.5);
        views[1].ends = 0.4;
        views[2].case = (2, 0.9);
        let heard = "He's young, he will heal soon.";
        assert_eq!(written(heard, &views), heard);
        views[1].ends = 0.0;
        assert_eq!(written(heard, &views), "He's young, He will heal soon.");
        views[1] = View {
            mark: (2, 0.9),
            ends: 0.9,
            ..stays()
        };
        assert_eq!(written(heard, &views), "He's young. He will heal soon.");
    }

    #[test]
    fn a_sentence_runs_on_when_the_next_word_is_clear_as_well() {
        let mut views = vec![stays(); 7];
        views[1].mark = (0, 0.8);
        views[2].case = (1, 0.7);
        let heard = "Come in. The door is open.";
        assert_eq!(written(heard, &views), heard);
        views[2].case = (1, 0.9);
        assert_eq!(written(heard, &views), "Come in the door is open.");
        // An everyday word that keeps its capital starts a sentence, a name
        // doesn't have to.
        views[2].case = (0, 0.9);
        let knowing = |everyday| written_knowing(everyday, heard, &views, &Around::default());
        assert_eq!(knowing(&["the"]), heard);
        assert_eq!(knowing(&[]), "Come in The door is open.");
    }

    #[test]
    fn a_line_starts_when_only_its_kind_is_in_doubt() {
        let mut torn = stays();
        torn.lines = [0.1, 0.4, 0.5, 0.0, 0.0, 0.0];
        assert_eq!(
            starts(&[stays(), torn, stays()], &SURE, &[false; 2])[1],
            Line::Paragraph
        );
    }

    #[test]
    fn a_list_has_one_kind_of_item() {
        let item = |bullet, number| View {
            lines: [0.0, 0.0, 0.0, bullet, number, 0.0],
            ..stays()
        };
        let views = [item(0.4, 0.6), item(0.9, 0.1), item(0.4, 0.6), stays()];
        assert_eq!(starts(&views, &SURE, &[false; 3])[..3], [Line::Bullet; 3]);
    }

    #[test]
    fn the_best_answer_comes_with_how_likely_it_is() {
        assert_eq!(best(&[0.0, 0.0]).1, 0.5);
        let (at, likely) = best(&[1.0, 9.0, 2.0]);
        assert!(at == 1 && likely > 0.99);
    }
}
