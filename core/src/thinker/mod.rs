//! Reads a finished transcript the way a person would and tidies it: slips go,
//! late corrections move into place, sentences end where they end, lists and
//! lines take shape, and names are written the way they are on screen. A small
//! network decides all of it; no word is written into the code.

pub mod decide;
pub mod file;
mod ggml;
pub mod names;
pub mod network;
pub mod pieces;
pub mod sheet;
pub mod words;
pub mod write;

use std::ops::Range;
use std::path::Path;

use decide::{Sure, View};
use file::ModelFile;
use names::{Candidate, Names, Source};
use network::{Network, Scores, Sheet};
use pieces::Vocabulary;
use sheet::Edges;
use words::Word;

use crate::{Error, Result, context};

/// Pieces of a dictation that are read at once, about 350 words. The rest of
/// [`network::MAX_PIECES`] is for the names on offer.
const WINDOW: usize = 512;

/// Files with other tables, or decisions that mean something else, have another.
const VERSION: f32 = 1.0;

/// Nothing anybody says is a word of more pieces than this.
const LONGEST_WORD: usize = 64;

/// When each word was said, in milliseconds. `None` where that isn't known.
pub type WordTimes = Vec<Option<(i64, i64)>>;

/// Where a dictation lands, and what may be done to it.
#[derive(Clone, Copy, Debug, Default)]
pub struct Around<'a> {
    /// The text on screen.
    pub screen: &'a str,
    /// Slips, corrections and spoken line breaks stay as they were said.
    pub keeps_slips: bool,
    /// Lists stay sentences.
    pub keeps_lists: bool,
}

#[derive(Clone, Debug, Default, PartialEq)]
pub struct Thought {
    pub text: String,
    /// Names from the screen that were put right, worth knowing next time.
    pub names: Vec<String>,
}

pub struct Thinker {
    network: Network,
    vocabulary: Vocabulary,
    sure: Sure,
    edges: Edges,
    /// The names the network learned, each with a way it is heard.
    known: Vec<(String, String)>,
    /// The same names, and those learned here.
    memory: Names,
    /// The parts of the last dictation and their scores: when a long one goes
    /// on, only its end is new.
    last: Vec<(Sheet, Scores)>,
}

impl Thinker {
    /// Loads the model at `path` onto the GPU, or the processor without one.
    pub fn open(path: &Path) -> Result<Self> {
        Self::open_on(path, true)
    }

    pub fn open_on(path: &Path, on_gpu: bool) -> Result<Self> {
        let mut file = ModelFile::open(path)?;
        if file.setting("thinker.version")? != VERSION {
            return Err(Error::Thinker("the thinker's file is of another version".to_owned()));
        }
        let vocabulary = Vocabulary::read(&mut file)?;
        let table = file.table("names")?;
        let known: Vec<(String, String)> = String::from_utf8_lossy(&file.read(&table)?)
            .lines()
            .filter_map(|line| line.split_once('\t'))
            .map(|(name, way)| (name.to_owned(), way.to_owned()))
            .collect();
        let mut thinker = Self {
            sure: Sure::read(&file)?,
            edges: Edges {
                begin: file.setting("thinker.begin")? as u32,
                end: file.setting("thinker.end")? as u32,
            },
            network: Network::load(file, on_gpu)?,
            vocabulary,
            known,
            memory: Names::default(),
            last: Vec::new(),
        };
        thinker.remember(&[]);
        Ok(thinker)
    }

    /// Runs once, on a text as long as most and with a name on offer, so that
    /// the first dictation doesn't pay for setting up the GPU.
    pub fn warm_up(&mut self) -> Result<()> {
        let around = Around {
            screen: "Reddy",
            ..Around::default()
        };
        self.think(&"Ready ".repeat(100), None, &around)
            .map(|_| self.last.clear())
    }

    /// Adds names learned on this Mac to those the network came with, each
    /// with a way it is heard, which may be the name itself.
    pub fn remember(&mut self, learned: &[(String, String)]) {
        let pairs = learned.iter().chain(&self.known);
        self.memory = Names::new(pairs.map(|(name, way)| (name.as_str(), way.as_str())), &self.vocabulary);
    }

    /// Tidies `text`. `times` belong to its words, as divided by spaces.
    pub fn think(&mut self, text: &str, times: Option<&WordTimes>, around: &Around) -> Result<Thought> {
        let unchanged = || Thought {
            text: text.to_owned(),
            names: Vec::new(),
        };
        let words = words::words(text);
        let pieces: Vec<Vec<u32>> = words.iter().map(|word| self.vocabulary.pieces(word.whole)).collect();
        if words.is_empty() || words::has_no_spaces(text) || pieces.iter().any(|pieces| pieces.len() > LONGEST_WORD) {
            return Ok(unchanged());
        }
        let times = times.filter(|times| times.len() == words.len());
        let is_everyday = |word: &str| self.vocabulary.is_everyday(word);
        let screen = names::on_screen(around.screen, is_everyday);
        let mut found: Vec<Candidate> = Vec::new();
        let mut offers: Vec<f32> = Vec::new();
        let mut views: Vec<View> = Vec::new();
        let mut before = std::mem::take(&mut self.last);
        for Window { read, kept } in windows(&words, &pieces) {
            let part = &words[read.clone()];
            let mut candidates = names::candidates(part, &screen, &mut self.memory, &self.vocabulary);
            let sheet = sheet::write(
                part,
                &pieces[read.clone()],
                times.map(|times| &times[read.clone()]),
                &mut candidates,
                &self.vocabulary,
                self.edges,
            );
            let scores = match before.iter().position(|(part, _)| *part == sheet) {
                Some(at) => before.swap_remove(at).1,
                None => self.network.read(&sheet)?,
            };
            let last = read.end == words.len();
            let these = kept.start - read.start..kept.end - read.start + usize::from(last);
            views.extend_from_slice(&decide::views(&scores, read.start)[these]);
            for (mut candidate, &score) in candidates.into_iter().zip(&scores.offers) {
                candidate.from += read.start;
                candidate.to += read.start;
                if kept.contains(&candidate.from) {
                    found.push(candidate);
                    offers.push(score);
                }
            }
            self.last.push((sheet, scores));
        }

        let plan = decide::decide(&words, &found, &views, &offers, &self.sure, &self.vocabulary, around);
        let put_right = plan.names.iter().map(|&name| &found[name]);
        let on_screen = put_right.filter(|name| name.source == Source::Screen);
        let mut said: Vec<String> = Vec::new();
        for name in on_screen.map(|name| name.name.as_str()) {
            if names::is_name(name, is_everyday) {
                // Nobody can tell whether it is "Wendy's" or something of hers.
                let owner = names::owner(name);
                said.extend((owner != name).then(|| owner.to_owned()));
                said.push(name.to_owned());
            }
        }
        Ok(Thought {
            text: write::write(&words, &found, &plan, &self.vocabulary),
            names: said,
        })
    }

    /// The names on screen where a dictation lands that a speech model should be
    /// told about.
    pub fn terms(&self, screen: &str) -> Vec<String> {
        context::terms(screen, |word| self.vocabulary.is_known(word))
    }
}

/// Words that are read together, and those among them whose decisions count.
#[derive(Debug, PartialEq)]
struct Window {
    read: Range<usize>,
    kept: Range<usize>,
}

/// Cuts a long dictation into parts that overlap, so that every word is read
/// with what stands around it. Parts meet at the end of a sentence if they can.
fn windows(words: &[Word], pieces: &[Vec<u32>]) -> Vec<Window> {
    let mut all = Vec::new();
    let (mut from, mut kept) = (0, 0);
    loop {
        let mut size = 0;
        let mut to = from;
        while to < words.len() && size + pieces[to].len() <= WINDOW {
            size += pieces[to].len();
            to += 1;
        }
        if to == words.len() {
            all.push(Window {
                read: from..to,
                kept: kept..to,
            });
            return all;
        }
        let shared = (to - from) / 3;
        let meet = (to - shared * 3 / 4..to - shared / 4)
            .rev()
            .find(|&at| words[at - 1].ends_sentence())
            .unwrap_or(to - shared / 2);
        all.push(Window {
            read: from..to,
            kept: kept..meet,
        });
        (from, kept) = (to - shared, meet);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn long_dictations_are_read_in_parts_that_overlap() {
        let text = "one two three four five six seven eight nine ten. ".repeat(130);
        let words = words::words(&text);
        let pieces = vec![vec![0]; words.len()];
        let all = windows(&words, &pieces);
        assert_eq!(all[0].read, 0..WINDOW);
        assert_eq!(all.first().unwrap().kept.start, 0);
        assert_eq!(all.last().unwrap().kept.end, words.len());
        for pair in all.windows(2) {
            assert_eq!(pair[0].kept.end, pair[1].kept.start, "every word counts once");
            assert_eq!(pair[0].kept.end % 10, 0, "parts meet between sentences");
            assert!(pair[1].read.start + 40 < pair[1].kept.start && pair[0].kept.end + 40 < pair[0].read.end);
        }
        assert_eq!(windows(&words[..5], &pieces[..5]).len(), 1);
    }
}
