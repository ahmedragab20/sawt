//! Finds names that sound like something in a dictation: names on screen and
//! names remembered. The network then decides which of them were meant.

use std::collections::{HashMap, HashSet};
use std::ops::Range;

use super::pieces::{Comparer, Form, Vocabulary, sound};
use super::words::Word;

/// The most words a name is heard as: "react dot use state". One with signs in
/// it can take more, see [`Way::parts`].
const MAX_WORDS: usize = 4;
/// Parts of a name can be cut up when they are heard: "T S", "con fig". So
/// these are more words than each takes to say.
const MORE_WORDS: usize = 3;
/// How alike each part of a name with signs has to be to what was said.
const MIN_PART: f32 = 0.45;
/// Letters in the shortest name that is looked for sign by sign.
const MIN_LETTERS: usize = 4;
/// Letters in the longest path that is offered whole.
const MAX_PATH: usize = 80;
/// Places kept for one name, for a dictation that says it again and again.
const MAX_PLACES: usize = 12;
/// Names of one kind on offer for the same word, so that "Hi Tobias", "Dear
/// Tobias" and "Tobias Meier" leave room for the others.
const MAX_RIVALS: usize = 2;
/// Runs of words whose nearest names are kept, enough for a long dictation.
const MAX_RUNS: usize = 8192;
/// Words used so often that they join others in any sentence, such as "and" or
/// "to". The network's word list starts with those that are written most.
const MOST_USED: u32 = 2300;

/// Where a name on offer comes from.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Screen = 1,
    Memory = 2,
}

/// A name the network may put in place of `from..to`.
#[derive(Clone, Debug, PartialEq)]
pub struct Candidate {
    pub from: usize,
    pub to: usize,
    pub name: String,
    pub source: Source,
    pub sounds: f32,
    pub looks: f32,
    /// It was found by a known way of saying it, not by its spelling.
    pub by_way: bool,
    /// How often it is on screen.
    pub seen: u32,
}

impl Candidate {
    /// The same name for the same words, or the one it is without its "'s".
    /// Only the closest is on offer: "Wendy" or "Wendy's".
    fn is_same(&self, other: &Self) -> bool {
        (self.from, self.to, owner(&self.name)) == (other.from, other.to, owner(&other.name))
    }
}

/// Names with the ways each is said, ready to be compared.
#[derive(Default)]
pub struct Names {
    names: Vec<String>,
    digits: Vec<String>,
    ways: Vec<Way>,
    /// Ways that aren't the name itself, in small letters: "cloud code".
    misheard: HashSet<String>,
    /// The ways that came near some letters before. A dictation is read again
    /// at every pause, and most of it hasn't changed.
    near: HashMap<String, Vec<Near>>,
}

struct Way {
    name: usize,
    sounds: Form,
    looks: Form,
    other: bool,
    /// What stands between the signs of a name that is read out sign by sign:
    /// "index", "test" and "ts". Nothing for any other way.
    parts: Vec<Part>,
}

struct Part {
    /// How many signs stand before it, not counting those the name starts with.
    signs: usize,
    /// The sign before it, if all signs before it are the same one.
    sign: Option<char>,
    /// How many copies of `sign` stand at the very start of the name (only for
    /// part 0, e.g. 1 for `/etc/hosts`, 2 for `--no-fail-fast`).
    lead: usize,
    /// How many words it takes to say.
    words: usize,
    sounds: Comparer,
    looks: Comparer,
}

/// A way that is alike enough to what was heard.
struct Near {
    way: usize,
    sounds: f32,
    looks: f32,
}

/// Some words of a dictation that may be a name.
struct Run {
    from: usize,
    to: usize,
    digits: String,
    /// The letters in them, without what was said for the signs of a name.
    letters: String,
}

/// A dictation, and what is known of its words before any name is looked for.
struct Said<'a> {
    words: &'a [Word<'a>],
    /// Where a sentence ends. The stop in "etc. and" is part of the word.
    ends: Vec<bool>,
    /// Words everybody uses.
    common: Vec<bool>,
    /// Those that are written like a name on screen already.
    right: Vec<Range<usize>>,
    vocabulary: &'a Vocabulary,
}

impl<'a> Said<'a> {
    fn new(words: &'a [Word<'a>], screen: &[&str], memory: &Names, vocabulary: &'a Vocabulary) -> Self {
        let goes_on = |at: usize| words.get(at + 1).is_some_and(Word::starts_small);
        let ends = words.iter().enumerate();
        let ends: Vec<bool> = ends.map(|(at, word)| word.ends_sentence() && !goes_on(at)).collect();
        let screen: HashSet<&str> = screen.iter().copied().collect();
        let mut right = Vec::new();
        let mut misheard: Vec<Range<usize>> = Vec::new();
        for from in 0..words.len() {
            for to in from + 1..=(from + MAX_WORDS).min(words.len()) {
                if to - from > 1 && ends[to - 2] {
                    break;
                }
                let name = words[from..to]
                    .iter()
                    .map(|word| word.core)
                    .collect::<Vec<_>>()
                    .join(" ");
                // The first word of a sentence has its capital from there.
                let is_first = to - from == 1 && (from == 0 || ends[from - 1]);
                let is_seen = screen.contains(name.as_str()) || screen.contains(owner(&name));
                if is_seen && !(is_first && vocabulary.is_everyday(&name)) {
                    right.push(from..to);
                }
                if memory.misheard.contains(&name.to_lowercase()) && !memory.names.contains(&name) {
                    misheard.push(from..to);
                }
            }
        }
        // "Cloud Code" isn't right because "Cloud" is on screen, or because it
        // was misheard before.
        let is_inside = |run: &Range<usize>, other: &Range<usize>| other.start <= run.start && run.end <= other.end;
        right.retain(|run| !misheard.iter().any(|other| is_inside(run, other)));
        Self {
            words,
            ends,
            common: words.iter().map(|word| vocabulary.is_common(word.core)).collect(),
            right,
            vocabulary,
        }
    }

    /// True if `name` would take the place of one that was heard right, such as
    /// "index.test.ts" that of "index.ts". `looks` is how alike they look.
    fn spoils(&self, name: &str, run: &Run, looks: f32) -> bool {
        let letters = self.vocabulary.letters(name);
        if letters == run.letters {
            return self.right.contains(&(run.from..run.to));
        }
        let words = &self.words[run.from..run.to];
        // Heard with its sign, "button.css" is no "button.tsx" misheard.
        let consonants = |name: &str| consonants(name, self.vocabulary);
        if let [word] = words
            && consonants(word.core).len() > 1
            && looks < 0.999
            && consonants(word.core) != consonants(name)
        {
            return true;
        }
        self.right.iter().any(|right| {
            if right.end <= run.from || run.to <= right.start {
                return false;
            }
            // "Claude coat" can be "Claude Code", which has the right word in it,
            // and the rest sounds alike.
            let is_longer = run.from <= right.start && right.end <= run.to && right.len() < words.len();
            let right: Vec<&str> = self.words[right.clone()].iter().map(|word| word.core).collect();
            let right = right.join(" ");
            let rest = |letters: &str| letters.replacen(&self.vocabulary.letters(&right), "", 1);
            let (said, meant) = (rest(&run.letters), rest(&letters));
            let sounds = Comparer::new(&form(&sound(&said))).alike(&form(&sound(&meant)));
            let looks = Comparer::new(&form(&said)).alike(&form(&meant));
            !(is_longer
                && has_word(&name.to_lowercase(), &right.to_lowercase())
                && 0.4 * sounds + 0.6 * looks >= MIN_PART)
        })
    }

    /// True if the parts of `name` were said as they are, with only words between
    /// them that join others in any sentence: "input and output" is no
    /// `input_output`, nor is "Sarah and Priya" a "Sarah Priya".
    fn is_joined(&self, name: &str, run: &Run) -> bool {
        // Signs that are such a word themselves.
        if name.contains(['&', '@', '+']) {
            return false;
        }
        let words = &self.words[run.from..run.to];
        let letters = |words: &[Word]| -> String {
            self.vocabulary
                .letters(&words.iter().map(|word| word.core).collect::<String>())
        };
        let mut at = 0;
        let mut joins = false;
        for part in humps(name).split(|letter: char| is_sign(letter) || letter == ' ') {
            let part = self.vocabulary.letters(part);
            if part.is_empty() {
                continue;
            }
            let said = |at: usize| (at + 1..=words.len()).find(|&to| letters(&words[at..to]) == part);
            while at < words.len() && said(at).is_none() {
                if !self.vocabulary.is_among(words[at].core, MOST_USED) {
                    return false;
                }
                joins = true;
                at += 1;
            }
            let Some(to) = said(at) else {
                return false;
            };
            at = to;
        }
        joins && at == words.len()
    }
}

/// A name with a space before each capital inside a word: "input Output".
fn humps(name: &str) -> String {
    let mut apart = String::new();
    for letter in name.chars() {
        if letter.is_uppercase() && apart.ends_with(char::is_lowercase) {
            apart.push(' ');
        }
        apart.push(letter);
    }
    apart
}

/// True if `part` stands in `name`, and not inside another word.
fn has_word(name: &str, part: &str) -> bool {
    let is_edge = |letter: Option<char>| letter.is_none_or(|letter| !letter.is_alphanumeric() && letter != '_');
    name.match_indices(part).any(|(at, _)| {
        let after = &name[at + part.len()..];
        is_edge(name[..at].chars().next_back()) && is_edge(after.chars().next())
    })
}

/// How the parts of a name between its signs sound without their vowels: the
/// same for "cloud.md" and "CLAUDE.md".
fn consonants(name: &str, vocabulary: &Vocabulary) -> Vec<String> {
    let parts = name.split(is_sign).filter(|part| !part.trim().is_empty());
    let sounds = parts.map(|part| {
        let sound = sound(&vocabulary.letters(part));
        let is_heard = |(at, letter): &(usize, char)| *at == 0 || *letter != 'a';
        sound
            .char_indices()
            .filter(is_heard)
            .map(|(_, letter)| letter)
            .collect()
    });
    sounds.collect()
}

/// Looks at every way, so [`Names::near`] keeps what it finds.
fn nearest(ways: &[Way], letters: &str, floor: f32) -> Vec<Near> {
    let (sounds, looks) = (Comparer::new(&form(&sound(letters))), Comparer::new(&form(letters)));
    let mut near = Vec::new();
    for (at, way) in ways.iter().enumerate().filter(|(_, way)| way.parts.is_empty()) {
        if sounds.at_best(&way.sounds) < floor && looks.at_best(&way.looks) < floor {
            continue;
        }
        let (sounds, looks) = (sounds.alike(&way.sounds), looks.alike(&way.looks));
        if sounds.max(looks) >= floor {
            near.push(Near { way: at, sounds, looks });
        }
    }
    near
}

/// The words of a dictation, cut at the signs in them: "page.tsx" can be the
/// end of "src slash app slash page.tsx".
struct Heard<'a> {
    /// Each with the word it is from.
    parts: Vec<(usize, &'a str)>,
    /// Where the sentence of each ends.
    ends: Vec<usize>,
    /// How each sounds and looks, alone and together with those after it, up to
    /// the end of its sentence.
    runs: Vec<Vec<[Form; 2]>>,
}

impl<'a> Heard<'a> {
    fn new(said: &Said<'a>, most: usize) -> Self {
        let mut parts: Vec<(usize, &str)> = Vec::new();
        let mut ends = Vec::new();
        for (at, word) in said.words.iter().enumerate() {
            let before = parts.len();
            let between = word.core.split(is_sign).filter(|part| !part.trim().is_empty());
            parts.extend(between.map(|part| (at, part)));
            if parts.len() == before {
                parts.push((at, word.core));
            }
            if said.ends[at] || at + 1 == said.words.len() {
                ends.resize(parts.len(), parts.len());
            }
        }
        let runs = ends.iter().enumerate().map(|(from, &end)| {
            let mut joined = String::new();
            let parts = parts[from..end].iter().take(most);
            let together = parts.map(|(_, part)| {
                joined.push_str(part);
                let letters = said.vocabulary.letters(&joined);
                [form(&sound(&letters)), form(&letters)]
            });
            together.collect()
        });
        Self {
            runs: runs.collect(),
            parts,
            ends,
        }
    }

    fn starts_word(&self, at: usize) -> bool {
        at == 0 || self.parts[at - 1].0 != self.parts[at].0
    }

    fn ends_word(&self, at: usize) -> bool {
        at + 1 == self.parts.len() || self.starts_word(at + 1)
    }

    /// What says the parts of a name from `start` on, without what is said for
    /// the signs between them. A word or two may stand there, whatever they
    /// are: "dot", "Punkt", "tiret bas".
    fn read_out(&self, name: &[Part], start: usize) -> Option<Vec<Range<usize>>> {
        let end = self.ends[start];
        let mut said: Vec<Range<usize>> = Vec::with_capacity(name.len());
        for part in name {
            let next = said.last().map_or(start, |said| said.end);
            let most = if part.signs > 0 { part.signs + 1 } else { 0 };
            // Not "test" in "index.test.ts": that is no word for a sign.
            let is_word = |&at: &usize| self.starts_word(at) && self.ends_word(at);
            let skipped = (next..end).take(most).take_while(is_word).count();
            let (mut best, mut closest) = (0.0, 0..0);
            for from in (next..=next + skipped).take_while(|&from| from < end) {
                let runs = self.runs[from].iter().take(part.words + MORE_WORDS);
                for (more, [sounds, looks]) in runs.enumerate() {
                    if part.sounds.at_best(sounds).max(part.looks.at_best(looks)) < MIN_PART {
                        continue;
                    }
                    let alike = 0.4 * part.sounds.alike(sounds) + 0.6 * part.looks.alike(looks);
                    if alike > best + 1e-6 {
                        (best, closest) = (alike, from..from + more + 1);
                    }
                }
            }
            if best < MIN_PART {
                return None;
            }
            said.push(closest);
        }
        let is_whole = said.last().is_some_and(|said| self.ends_word(said.end - 1));
        is_whole.then_some(said)
    }

    /// Where a name that was read out starts, with what was said for a sign it
    /// begins with: in "slash etc slash hosts" or "dash dash no dash fail dash
    /// fast", that is the same as further on.
    fn start_with_sign(&self, name: &[Part], said: &[Range<usize>]) -> usize {
        let start = said[0].start;
        let lead = name[0].lead;
        if lead == 0 || name[0].sign.is_none() {
            return start;
        }
        let is_same = |at: &usize| name[*at].sign == name[0].sign;
        let Some(at) = (1..name.len()).find(is_same) else {
            return start;
        };
        let sign = &self.parts[said[at - 1].end..said[at].start];
        if sign.is_empty() {
            return start;
        }
        let need = sign.len() * lead;
        let Some(before) = start.checked_sub(need) else {
            return start;
        };
        let words = |parts: &[(usize, &str)]| parts.iter().map(|(_, part)| part.to_lowercase()).collect::<Vec<_>>();
        let repeated: Vec<String> = (0..lead).flat_map(|_| words(sign)).collect();
        if words(&self.parts[before..start]) == repeated
            && self.ends[before] == self.ends[start]
            && self.starts_word(before)
        {
            before
        } else {
            start
        }
    }
}

fn form(text: &str) -> Form {
    Form::new(if text.is_empty() { "-" } else { text })
}

/// How many words it takes to say a name, signs included: 5 for
/// "index.test.ts".
fn words_to_say(name: &str) -> usize {
    #[derive(PartialEq)]
    enum Kind {
        Space,
        Sign,
        Digit,
        Small,
        Capital,
    }
    let mut before = Kind::Space;
    let starts = name.chars().filter(|&letter| {
        let kind = match letter {
            _ if letter.is_whitespace() => Kind::Space,
            _ if letter.is_ascii_punctuation() => Kind::Sign,
            '0'..='9' => Kind::Digit,
            _ if letter.is_uppercase() => Kind::Capital,
            _ => Kind::Small,
        };
        let starts = match kind {
            Kind::Space => false,
            Kind::Sign => true,
            Kind::Digit => before != Kind::Digit,
            Kind::Small => !matches!(before, Kind::Small | Kind::Capital),
            Kind::Capital => before != Kind::Capital,
        };
        before = kind;
        starts
    });
    starts.count()
}

/// Nobody reads out an apostrophe.
fn is_sign(letter: char) -> bool {
    letter.is_ascii_punctuation() && letter != '\''
}

/// The parts of a name between its signs, if it has any inside.
fn between_signs(name: &str, vocabulary: &Vocabulary) -> Vec<Part> {
    let mut parts: Vec<Part> = Vec::new();
    let mut signs = 0;
    let mut at = 0;
    for text in name.split(is_sign) {
        if !text.trim().is_empty() {
            let letters = vocabulary.letters(text);
            let before = &name[..at];
            let first_part = parts.is_empty();
            let (sign, lead) = if first_part && (1..=2).contains(&signs) && before.len() == signs {
                let first_char = before.chars().next();
                if first_char.is_some_and(|ch| before.chars().all(|c| c == ch)) {
                    (first_char, signs)
                } else {
                    (None, 0)
                }
            } else {
                (before.chars().next_back().filter(|_| signs == 1), 0)
            };
            parts.push(Part {
                signs: if first_part { 0 } else { signs },
                sign,
                lead,
                words: words_to_say(text),
                sounds: Comparer::new(&form(&sound(&letters))),
                looks: Comparer::new(&form(&letters)),
            });
            signs = 0;
        }
        signs += 1;
        at += text.len() + 1;
    }
    let letters = vocabulary.letters(name).chars().count();
    if parts.len() > 1 && letters >= MIN_LETTERS {
        parts
    } else {
        Vec::new()
    }
}

fn digits(text: &str) -> String {
    text.chars().filter(|letter| letter.is_numeric()).collect()
}

impl Names {
    /// From pairs of a name and a way it is said, which may be the name itself.
    pub fn new<'a>(pairs: impl Iterator<Item = (&'a str, &'a str)>, vocabulary: &Vocabulary) -> Self {
        let mut names = Self::default();
        let mut places: HashMap<&str, usize> = HashMap::new();
        let mut known: HashSet<(&str, &str)> = HashSet::new();
        for (name, way) in pairs {
            if !known.insert((name, way)) {
                continue;
            }
            let at = *places.entry(name).or_insert_with(|| {
                names.names.push(name.to_owned());
                names.digits.push(digits(name));
                names.names.len() - 1
            });
            if name != way {
                names.misheard.insert(way.to_lowercase());
            }
            let letters = vocabulary.letters(way);
            let mut add = |other, parts| {
                names.ways.push(Way {
                    name: at,
                    sounds: form(&sound(&letters)),
                    looks: form(&letters),
                    other,
                    parts,
                });
            };
            add(name != way, Vec::new());
            if name == way {
                let parts = between_signs(name, vocabulary);
                if !parts.is_empty() {
                    add(true, parts);
                }
            }
        }
        names
    }

    /// The names that sound or look most like some run of one to four words, or
    /// like more when they are read out sign by sign, each tied to the places
    /// it fits best.
    fn find(&mut self, said: &Said, source: Source, limit: usize, floor: f32) -> Vec<Candidate> {
        struct Hit {
            way: usize,
            run: usize,
            rank: f32,
            sounds: f32,
            looks: f32,
        }
        let Said { words, vocabulary, .. } = *said;
        if self.near.len() > MAX_RUNS {
            self.near.clear();
        }
        let run = |from: usize, to: usize, letters: String| Run {
            from,
            to,
            digits: digits(&words[from..to].iter().map(|word| word.core).collect::<String>()),
            letters,
        };
        // Long names and words nobody uses are likelier to be a name.
        let bonus = |letters: &str, from: usize, to: usize| {
            let everyday = said.common[from..to].iter().filter(|common| **common).count();
            let length = letters.chars().count().clamp(1, 12);
            (0.015 * length as f64 - 0.1 * everyday as f64 / (to - from) as f64) as f32
        };
        let mut runs: Vec<Run> = Vec::new();
        let mut hits: Vec<Hit> = Vec::new();
        for from in 0..words.len() {
            for to in from + 1..=(from + MAX_WORDS).min(words.len()) {
                if to - from > 1 && said.ends[to - 2] {
                    break;
                }
                let joined: String = words[from..to].iter().map(|word| word.core).collect();
                let letters = vocabulary.letters(&joined);
                if sound(&letters).is_empty() {
                    continue;
                }
                let bonus = bonus(&letters, from, to);
                let near = self.near.entry(letters.clone());
                for near in near.or_insert_with_key(|letters| nearest(&self.ways, letters, floor)) {
                    let rank = 0.4 * near.sounds + 0.6 * near.looks + bonus;
                    if rank > 0.0 {
                        hits.push(Hit {
                            way: near.way,
                            run: runs.len(),
                            rank,
                            sounds: near.sounds,
                            looks: near.looks,
                        });
                    }
                }
                runs.push(run(from, to, letters));
            }
        }

        let parts = self.ways.iter().flat_map(|way| &way.parts);
        if let Some(most) = parts.map(|part| part.words + MORE_WORDS).max() {
            let heard = Heard::new(said, most);
            let starts: Vec<usize> = (0..heard.parts.len()).filter(|&at| heard.starts_word(at)).collect();
            for (at, way) in self.ways.iter().enumerate().filter(|(_, way)| !way.parts.is_empty()) {
                for &start in &starts {
                    let Some(parts) = heard.read_out(&way.parts, start) else {
                        continue;
                    };
                    let last = parts.last().map_or(start, |said| said.end - 1);
                    let start = heard.start_with_sign(&way.parts, &parts);
                    let (from, to) = (heard.parts[start].0, heard.parts[last].0 + 1);
                    let read: String = parts.into_iter().flatten().map(|at| heard.parts[at].1).collect();
                    let letters = vocabulary.letters(&read);
                    let sounds = Comparer::new(&form(&sound(&letters))).alike(&way.sounds);
                    let looks = Comparer::new(&form(&letters)).alike(&way.looks);
                    let rank = 0.4 * sounds + 0.6 * looks + bonus(&letters, from, to);
                    if sounds.max(looks) >= floor && rank > 0.0 {
                        hits.push(Hit {
                            way: at,
                            run: runs.len(),
                            rank,
                            sounds,
                            looks,
                        });
                        runs.push(run(from, to, letters));
                    }
                }
            }
        }

        // Best places first within a way, then ways by their best place.
        hits.sort_by(|a, b| {
            a.way
                .cmp(&b.way)
                .then(b.rank.total_cmp(&a.rank))
                .then(a.run.cmp(&b.run))
        });
        let mut ways: Vec<&[Hit]> = hits.chunk_by(|a, b| a.way == b.way).collect();
        ways.sort_by(|a, b| b[0].rank.total_cmp(&a[0].rank));
        let mut found: Vec<(f32, Candidate)> = Vec::new();
        let mut used: HashMap<usize, Vec<(usize, usize, f32)>> = HashMap::new();
        for hits in ways.into_iter().take(10 * limit) {
            let way = &self.ways[hits[0].way];
            let places = used.entry(way.name).or_default();
            for hit in hits.iter().take(4 * MAX_PLACES) {
                let run = &runs[hit.run];
                if places.len() == MAX_PLACES || places.first().is_some_and(|best| hit.rank < best.2 - 0.12) {
                    break;
                }
                if places.iter().any(|(from, to, _)| run.from < *to && *from < run.to) {
                    continue;
                }
                // Taken even if the name isn't for these words: then it isn't for
                // the ones around them either.
                places.push((run.from, run.to, hit.rank));
                let name = &self.names[way.name];
                let heard: Vec<&str> = words[run.from..run.to].iter().map(|word| word.core).collect();
                // A version or a port is never swapped for another.
                let is_other = !run.digits.is_empty() && run.digits != self.digits[way.name];
                // Who corrected "P and L" to "P/L" once means it.
                let is_taught = way.other && way.parts.is_empty() && hit.looks > 0.999;
                let is_joined = !is_taught && said.is_joined(name, run);
                // Nobody writes an underscore that wasn't said. Then only the
                // screen knows better.
                let is_spelled = source == Source::Memory
                    && !is_taught
                    && heard.iter().any(|word| word.contains('_'))
                    && !name.contains('_');
                let stays = is_other || is_joined || is_spelled || said.spoils(name, run, hit.looks);
                if heard.join(" ") != *name && !stays {
                    found.push((
                        hit.rank,
                        Candidate {
                            from: run.from,
                            to: run.to,
                            name: name.clone(),
                            source,
                            sounds: hit.sounds,
                            looks: hit.looks,
                            by_way: way.other,
                            seen: 0,
                        },
                    ));
                }
            }
        }
        found.sort_by(|a, b| b.0.total_cmp(&a.0));
        let mut names = vec![0; words.len()];
        let mut offered: Vec<Candidate> = Vec::new();
        for (_, candidate) in found {
            let words = candidate.from..candidate.to;
            let has_room = names[words.clone()].iter().all(|names| *names < MAX_RIVALS);
            if has_room && !offered.iter().any(|other| other.is_same(&candidate)) {
                names[words].iter_mut().for_each(|names| *names += 1);
                offered.push(candidate);
            }
            if offered.len() == limit {
                break;
            }
        }
        offered
    }
}

/// What is on screen: each name or word, and how often.
pub type Screen = Vec<(String, u32)>;

/// Every word on a screen longer than two letters, whole paths, names inside a
/// longer word, and names of up to three words, each with how often it is there.
/// What ends in "'s" can be a whole name, "Wendy's", or something of Priya's.
pub fn on_screen(text: &str, is_everyday: impl Fn(&str) -> bool) -> Screen {
    let mut places: HashMap<String, usize> = HashMap::new();
    let mut screen: Screen = Vec::new();
    let mut add = |name: String| match places.get(&name) {
        Some(&at) => screen[at].1 += 1,
        None => {
            places.insert(name.clone(), screen.len());
            screen.push((name, 1));
        }
    };
    let long = |word: &str| word.chars().count() > 2 && !word.chars().all(char::is_numeric);
    for run in text.split(|letter: char| !is_inside(letter)) {
        if let Some(rest) = run.strip_prefix("--")
            && !rest.starts_with('-')
        {
            let flag = rest.trim_end_matches(|letter: char| !letter.is_alphanumeric());
            if flag.chars().next().is_some_and(char::is_alphabetic) && flag.chars().count() >= 2 {
                add(format!("--{flag}"));
            }
        }
        let (whole, word) = (trimmed(run), owner(trimmed(run)));
        if long(word) {
            add(word.to_owned());
        }
        if whole != word && whole.starts_with(char::is_uppercase) {
            add(whole.to_owned());
        }
        parts(word)
            .filter(|part| part.len() < word.len() && long(part) && is_name(part, &is_everyday))
            .for_each(|part| add(part.to_owned()));
    }
    let is_path = |letter: char| is_inside(letter) || matches!(letter, '/' | '~' | '@');
    for path in text.split(|letter: char| !is_path(letter)) {
        let path = path.trim_start_matches(['\'', '’']);
        let path = path.trim_end_matches(|letter: char| !letter.is_alphanumeric());
        let after = path.trim_start_matches(|letter: char| !letter.is_alphanumeric());
        // The sign it starts with can belong to it: "/etc/hosts", "@scope/pkg",
        // and the dot in "~/.claude/settings.json".
        let before = &path[..path.len() - after.len()];
        let is_own = before == "/" || before == "@" || before.ends_with('.') && !before.ends_with("..");
        let path = &path[before.len() - usize::from(is_own)..];
        let letters = path.chars().filter(|letter| letter.is_alphanumeric());
        if path.contains('/')
            && (MIN_LETTERS..=MAX_PATH).contains(&letters.count())
            && path.contains(char::is_alphabetic)
        {
            add(path.to_owned());
        }
    }
    let is_scoped = |letter: char| letter.is_alphanumeric() || matches!(letter, '_' | ':');
    for run in text.split(|letter: char| !is_scoped(letter)) {
        let scoped = trimmed(run);
        if scoped.contains("::")
            && !scoped.contains(":::")
            && scoped.split("::").all(|part| !part.is_empty() && !part.contains(':'))
        {
            let letters = scoped.chars().filter(|letter| letter.is_alphanumeric()).count();
            if (MIN_LETTERS..=MAX_PATH).contains(&letters) && scoped.contains(char::is_alphabetic) {
                add(scoped.to_owned());
            }
        }
    }
    let is_var = |letter: char| letter.is_alphanumeric() || matches!(letter, '_' | '$');
    for run in text.split(|letter: char| !is_var(letter)) {
        if let Some(body) = run.strip_prefix('$')
            && !body.contains('$')
            && body.chars().next().is_some_and(char::is_alphabetic)
            && (3..=MAX_PATH).contains(&body.chars().count())
        {
            add(run.to_owned());
        }
    }
    text.lines().for_each(|line| names_in(line, &mut add));
    screen
}

fn is_inside(letter: char) -> bool {
    letter.is_alphanumeric() || matches!(letter, '_' | '\'' | '’' | '.' | '-')
}

/// A word on screen without the marks around it.
fn trimmed(text: &str) -> &str {
    text.trim_matches(|letter: char| !letter.is_alphanumeric())
}

/// A name as it is when nothing is anybody's: "Priya" for "Priya's".
pub fn owner(name: &str) -> &str {
    let owner = name.strip_suffix("'s").or_else(|| name.strip_suffix("’s"));
    owner.unwrap_or(name)
}

/// The parts of a longer word: `useState` in `useState.ts`, "Anneliese" in
/// "l'Anneliese". What follows the last dot tells what kind of file it is.
fn parts(word: &str) -> impl Iterator<Item = &str> {
    let stem = word.rsplit_once('.').map_or(word, |(stem, _)| stem);
    stem.split(['.', '\'', '’'])
}

/// Finds names of two or three words: next to each other, each with a capital,
/// or a number after the first: "Claude Code", "Windows 11".
fn names_in(line: &str, add: &mut impl FnMut(String)) {
    let mut run: Vec<&str> = Vec::new();
    for part in line.split(' ') {
        let (whole, word) = (trimmed(part), owner(trimmed(part)));
        // Marks before or after a word keep it apart from its neighbour.
        if !part.starts_with(word) {
            run.clear();
        }
        let starts = |of: fn(char) -> bool| word.chars().next().is_some_and(of);
        if word.chars().all(is_inside) && (starts(char::is_uppercase) || !run.is_empty() && starts(char::is_numeric)) {
            run.push(word);
            for length in 2..=run.len().min(3) {
                let name = &run[run.len() - length..];
                if name[0].starts_with(char::is_uppercase) {
                    add(name.join(" "));
                    if whole != word {
                        add([&name[..length - 1], &[whole]].concat().join(" "));
                    }
                }
            }
        } else {
            run.clear();
        }
        if !part.ends_with(word) {
            run.clear();
        }
    }
}

/// Everything the network may choose from in this dictation.
pub fn candidates(words: &[Word], screen: &Screen, memory: &mut Names, vocabulary: &Vocabulary) -> Vec<Candidate> {
    let more = words.len() / 12;
    // An everyday word on screen has to sound almost the same.
    let (plain, special): (Vec<&str>, Vec<&str>) = screen
        .iter()
        .map(|(name, _)| name.as_str())
        .partition(|name| is_plain(name, vocabulary));
    let said = Said::new(words, &special, memory, vocabulary);
    let of = |names: Vec<&str>| Names::new(names.into_iter().map(|name| (name, name)), vocabulary);
    let mut all = of(special).find(&said, Source::Screen, 6 + more, 0.6);
    all.extend(of(plain).find(&said, Source::Screen, 4 + more / 2, 0.8));
    let remembered = memory.find(&said, Source::Memory, 16 + 2 * more, 0.7);
    let remembered: Vec<Candidate> = remembered
        .into_iter()
        .filter(|new| !all.iter().any(|old| old.is_same(new)))
        .take(6 + more)
        .collect();
    all.extend(remembered);
    for candidate in &mut all {
        candidate.seen = screen
            .iter()
            .find(|(name, _)| *name == candidate.name)
            .map_or(0, |(_, seen)| *seen);
    }
    all
}

/// An everyday word: small letters only, and used by everybody.
pub fn is_plain(name: &str, vocabulary: &Vocabulary) -> bool {
    name == name.to_lowercase() && name.chars().all(char::is_alphabetic) && vocabulary.is_common(name)
}

/// True for a name, and not for a number, such as a phone's or a card's, or for
/// words everybody uses, also run together: "I've", "Follow-up".
pub fn is_name(text: &str, is_everyday: impl Fn(&str) -> bool) -> bool {
    /// Digits in names such as `gpt4` or `H100`. More of them are a number that
    /// is nobody's business.
    const MAX_DIGITS: usize = 3;
    let mut parts = text.split(|letter: char| !letter.is_alphanumeric());
    text.chars().filter(|letter| letter.is_numeric()).count() <= MAX_DIGITS
        && parts.any(|part| part.contains(char::is_alphabetic) && !is_everyday(part))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers_and_everyday_words_are_no_names() {
        let common = ["i", "ve", "we", "re", "follow", "up", "thursday", "pm"];
        let is_name = |text: &str| is_name(text, |word| common.contains(&word.to_lowercase().as_str()));
        for name in [
            "Priya",
            "O'Brien",
            "useState",
            "PLAN.md",
            "gpt4",
            "snake_case",
            "Müller",
            "منى",
        ] {
            assert!(is_name(name), "{name}");
        }
        for other in [
            "555-123-4567",
            "078-05-1120",
            "4111-1111-1111-1111",
            "1284.50",
            "2026-12-31",
            "AB12345C",
            "I've",
            "We’re",
            "Follow-up",
            "Thursday",
        ] {
            assert!(!is_name(other), "{other}");
        }
    }

    /// What is on screen, where these are the words everybody uses.
    fn seen(text: &str) -> Vec<(String, u32)> {
        let common = ["swift", "json", "package", "don", "plan"];
        on_screen(text, |word| common.contains(&word.to_lowercase().as_str()))
    }

    #[test]
    fn a_screen_becomes_words_with_their_counts() {
        let screen = seen("const cache = useCache()\n// cache v1.2 is it 42?");
        let expected = [("const", 1), ("cache", 2), ("useCache", 1), ("v1.2", 1)];
        assert_eq!(screen, expected.map(|(name, seen)| (name.to_owned(), seen)));
    }

    #[test]
    fn names_are_found_inside_longer_words() {
        for (text, names) in [
            ("SpeechEngine.swift", vec!["SpeechEngine.swift", "SpeechEngine"]),
            ("PLAN.md", vec!["PLAN.md"]),
            ("package.json", vec!["package.json"]),
            ("Priya's notes", vec!["Priya", "Priya's", "notes"]),
            ("today’s", vec!["today"]),
            (
                "Trader Joe's",
                vec!["Trader", "Joe", "Joe's", "Trader Joe", "Trader Joe's"],
            ),
            ("chez l'Anneliese", vec!["chez", "l'Anneliese", "Anneliese"]),
            ("don't", vec!["don't"]),
            ("docs/gpt-4.1", vec!["docs", "gpt-4.1", "gpt-4", "docs/gpt-4.1"]),
        ] {
            let found: Vec<String> = seen(text).into_iter().map(|(name, _)| name).collect();
            assert_eq!(found, names, "{text}");
        }
    }

    #[test]
    fn paths_are_seen_whole() {
        let text = "M ./src/app/page.tsx:12, ~/.claude/a_b.json and https://sawt.dev/docs/. On 12/24/2026 at 90 km/h, \
            get('/api/users'), ~/Projects/sawt or ../lib/a.rs";
        let paths = seen(text).into_iter().map(|(name, _)| name);
        assert_eq!(
            paths.filter(|name| name.contains('/')).collect::<Vec<_>>(),
            [
                "src/app/page.tsx",
                ".claude/a_b.json",
                "sawt.dev/docs",
                "/api/users",
                "Projects/sawt",
                "lib/a.rs"
            ]
        );
        let long = "a/".repeat(MAX_PATH + 1);
        assert!(!seen(&long).iter().any(|(name, _)| name.contains('/')));
    }

    /// The words of `text` each name in it is offered for, best first.
    fn offered(names: &[&str], text: &str) -> Vec<(String, String)> {
        offered_with(&[], names, text)
    }

    /// The same, with names remembered and a way each is misheard.
    fn offered_with(memory: &[(&str, &str)], names: &[&str], text: &str) -> Vec<(String, String)> {
        let vocabulary = Vocabulary::of(&["and", "or", "a", "to"]);
        let words = super::super::words::words(text);
        let memory = Names::new(memory.iter().copied(), &vocabulary);
        let said = Said::new(&words, names, &memory, &vocabulary);
        let mut names = Names::new(names.iter().map(|name| (*name, *name)), &vocabulary);
        for_words(&words, &names.find(&said, Source::Screen, 6, 0.6))
    }

    /// The words of `text` each remembered name is offered for.
    fn remembered(memory: &[(&str, &str)], text: &str) -> Vec<(String, String)> {
        let vocabulary = Vocabulary::of(&[]);
        let words = super::super::words::words(text);
        let mut memory = Names::new(memory.iter().copied(), &vocabulary);
        let said = Said::new(&words, &[], &memory, &vocabulary);
        for_words(&words, &memory.find(&said, Source::Memory, 6, 0.6))
    }

    fn for_words(words: &[Word], found: &[Candidate]) -> Vec<(String, String)> {
        let said = |found: &Candidate| words[found.from..found.to].iter().map(|word| word.whole);
        found
            .iter()
            .map(|found| (said(found).collect::<Vec<_>>().join(" "), found.name.clone()))
            .collect()
    }

    #[test]
    fn a_name_with_signs_takes_the_words_said_for_them_in_any_language() {
        for (said, name) in [
            ("index dot test dot ts", "index.test.ts"),
            ("index Punkt test Punkt T S", "index.test.ts"),
            (
                "user guion bajo profile guion bajo view punto py",
                "user_profile_view.py",
            ),
            ("docker شرطة compose نقطة yml", "docker-compose.yml"),
            ("user underscore id", "user_id"),
            ("docker compose up dash d", "docker compose up -d"),
            ("max tokens", "max_tokens"),
            ("source slash app slash page.tsx", "src/app/page.tsx"),
            ("docker-compose dot dev.yml", "docker-compose.dev.yml"),
            ("slash api slash users", "/api/users"),
            ("barra etc. barra hosts", "/etc/hosts"),
        ] {
            let text = format!("Now open {said} please.");
            assert_eq!(offered(&[name], &text)[0], (said.to_owned(), name.to_owned()), "{said}");
        }
        // The next sentence is about something else.
        let found = offered(&["index.test.ts"], "Open index. Dot test dot ts.");
        assert!(found.iter().all(|(said, _)| !said.contains(". ")), "{found:?}");
        assert_eq!(words_to_say("GPT-4o"), 4);
    }

    #[test]
    fn a_name_heard_right_is_not_replaced_by_one_like_it() {
        for (names, text) in [
            (["index.ts", "index.test.ts"], "Open index.ts please."),
            (["getUser", "getUsers"], "Rename getUsers again."),
            (["Tim", "Tom"], "Is Tim coming?"),
            (["Sarah", "Sarah Priya"], "Ask Sarah to check it."),
            (["page.tsx", "src/app/page.tsx"], "Open page.tsx please."),
            (["page.tsx", "src/app/page.tsx"], "Refactor page.tsx please."),
            (["index.ts", "index.test.ts"], "Open index.test.ts please."),
            (["store.rs", "store_tests.rs"], "Open store_tests.rs please."),
        ] {
            assert_eq!(offered(&names, text), [], "{text}");
        }
        // It can still be a part of a longer one, or need other capitals.
        let name = |said: &str, name: &str| (said.to_owned(), name.to_owned());
        let offers = offered(&["Claude", "Claude Code"], "Ask Claude coat about it.");
        assert_eq!(offers, [name("Claude coat", "Claude Code")]);
        assert_eq!(
            offered(&["Readme.md"], "Open readme.md please."),
            [name("readme.md", "Readme.md")]
        );
    }

    #[test]
    fn a_name_heard_right_is_not_replaced_by_its_twin() {
        let twins = ["userId", "user_id"];
        assert_eq!(offered(&twins, "The bug is in userId."), []);
        let offers = offered(&twins, "The bug is in user id.");
        assert_eq!(offers.len(), MAX_RIVALS);
        // Memory doesn't know better than who said "underscore", only the screen
        // and who put it right before.
        let heard = "The bug is in user_id now.";
        let offer = [("user_id".to_owned(), "userId".to_owned())];
        assert_eq!(remembered(&[("userId", "userId")], heard), []);
        assert_eq!(remembered(&[("userId", "user_id")], heard), offer);
        assert_eq!(offered(&["userId"], heard), offer);
    }

    #[test]
    fn a_name_misheard_before_is_no_name_on_screen() {
        let memory = [("Claude Code", "cloud code"), ("Terraform", "terra form")];
        for (screen, said, name) in [
            ("Cloud", "Cloud Code", "Claude Code"),
            ("Cloud Code", "Cloud Code", "Claude Code"),
            ("Terra Form", "Terra Form", "Terraform"),
        ] {
            let offers = offered_with(&memory, &[screen, name], &format!("Ask {said} about it."));
            assert_eq!(offers, [(said.to_owned(), name.to_owned())]);
        }
        let other = offered_with(&memory, &["Google Cloud", "Claude Code"], "Open Google Cloud Code.");
        assert_eq!(other, []);
    }

    #[test]
    fn words_that_join_others_are_not_said_for_a_sign() {
        for (name, text) in [
            ("input_output", "Turn the input and output around."),
            ("read/write", "Is it a read or a write?"),
            ("login-signup", "Test log in and sign up."),
            ("inputOutput", "Turn the input and output around."),
            ("Sarah Priya", "Ask Sarah and Priya about it."),
        ] {
            assert_eq!(offered(&[name], text), [], "{text}");
        }
        let company = offered(&["Weights & Biases"], "Log it to weights and biases.");
        assert_eq!(company[0].0, "weights and biases.");
        let vocabulary = Vocabulary::of(&["or"]);
        let mut taught = Names::new([("read/write", "read or write")].into_iter(), &vocabulary);
        let words = super::super::words::words("Is it a read or write?");
        let found = candidates(&words, &Vec::new(), &mut taught, &vocabulary);
        assert_eq!((found[0].from, found[0].to), (3, 6));
        for (name, said) in [
            ("drag-and-drop", "drag and drop"),
            ("input_output", "input underscore output"),
            ("read/write", "read write"),
        ] {
            assert_eq!(offered(&[name], &format!("Fix {said} now."))[0].0, said);
        }
    }

    #[test]
    fn a_name_is_offered_each_time_it_was_said() {
        let text = "Open salt now. If salt is slow, close salt, and open salt again.";
        let offers = offered(&["sawt"], text);
        assert_eq!(
            offers.iter().filter(|(said, _)| said.starts_with("salt")).count(),
            4,
            "{offers:?}"
        );
    }

    #[test]
    fn a_name_heard_with_a_sign_only_takes_one_that_sounds_the_same() {
        let one = |name: &str, text: &str| offered(&[name], text);
        assert_eq!(one("button.tsx", "Delete button.css now."), []);
        assert_eq!(one("settings.dev.py", "Delete settings.py now."), []);
        assert_eq!(one("package.json", "Delete package-lock.json now."), []);
        assert_eq!(one("route.ts", "Open root.ts.")[0].1, "route.ts");
        assert_eq!(one("CLAUDE.md", "Open cloud.md.")[0].1, "CLAUDE.md");
    }

    #[test]
    fn a_name_with_or_without_its_s_is_offered_as_it_was_said() {
        for (said, name) in [("wendys", "Wendy's"), ("wendi", "Wendy")] {
            let offers = offered(&["Wendy", "Wendy's"], &format!("Meet at {said} later."));
            assert_eq!(offers, [(said.to_owned(), name.to_owned())]);
        }
    }

    #[test]
    fn two_names_for_a_word_leave_room_for_others() {
        let names = ["Tobias", "Tobiasz", "Tobiass", "Toby"];
        assert_eq!(offered(&names, "Ask Tobiaz.").len(), MAX_RIVALS);
    }

    #[test]
    fn names_of_several_words_are_seen_whole() {
        let names = |text: &str| -> Vec<String> {
            let screen = seen(text).into_iter().map(|(name, _)| name);
            screen.filter(|name| name.contains(' ')).collect()
        };
        assert_eq!(
            names("Ask Priya Raman about Claude Code's Windows 11 (Pro) and Tom."),
            [
                "Ask Priya",
                "Priya Raman",
                "Ask Priya Raman",
                "Claude Code",
                "Claude Code's",
                "Windows 11"
            ]
        );
        assert!(names("Settings  General\nDisplay, Sound; 11 Tips").is_empty());
    }

    #[test]
    fn dev_tokens_are_seen_on_screen() {
        let text = "use std::collections::HashMap; tokio::spawn(); \
            npm i @anthropic-ai/sdk @tanstack/react-query; \
            git push --force-with-lease --dry-run; --- \
            export $OPENAI_API_KEY $state $50 $a; \
            mail user@example.com at 12:30 or 12::34 error: foo.";
        let found: Vec<String> = seen(text).into_iter().map(|(name, _)| name).collect();
        for want in [
            "std::collections::HashMap",
            "tokio::spawn",
            "@anthropic-ai/sdk",
            "@tanstack/react-query",
            "--force-with-lease",
            "--dry-run",
            "$OPENAI_API_KEY",
            "$state",
        ] {
            assert!(found.contains(&want.to_owned()), "missing {want} in {found:?}");
        }
        for bad in ["---", "$50", "$a", "12::34", "12:30", "user@example.com"] {
            assert!(!found.contains(&bad.to_owned()), "unexpected {bad} in {found:?}");
        }
    }

    #[test]
    fn flags_and_scoped_paths_match_when_read_out() {
        for (said, name) in [
            ("dash dash no dash fail dash fast", "--no-fail-fast"),
            ("tokio colon colon spawn", "tokio::spawn"),
            ("anthropic AI slash SDK", "@anthropic-ai/sdk"),
        ] {
            let text = format!("Now use {said} please.");
            assert_eq!(offered(&[name], &text)[0], (said.to_owned(), name.to_owned()), "{said}");
        }
    }
}
