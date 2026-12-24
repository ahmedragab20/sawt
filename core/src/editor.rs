//! Everything between hearing and pasting: the thinker tidies what was heard,
//! and fixes learned from the user have the last word.

use std::path::{Path, PathBuf};

use serde::Deserialize;

use crate::Result;
use crate::learn::{Rules, SaidNames};
use crate::thinker::{Around, Thinker, Thought, WordTimes};

/// Where a dictation lands, and what the user wants done to it.
#[derive(Debug, Clone, PartialEq, Eq, Deserialize)]
#[serde(default)]
pub struct Place {
    /// The text on screen around it.
    pub screen: String,
    /// The app, such as a macOS bundle identifier.
    pub app: Option<String>,
    /// Slips go, and corrections and line breaks that were spoken are made.
    pub edits: bool,
    /// Dictated lists become lists.
    pub lists: bool,
    /// What was learned from the user counts.
    pub personal: bool,
    /// Names on screen that were put right may be remembered.
    pub learns: bool,
}

impl Default for Place {
    fn default() -> Self {
        Self {
            screen: String::new(),
            app: None,
            edits: true,
            lists: true,
            personal: true,
            learns: false,
        }
    }
}

#[derive(Default)]
pub struct Editor {
    /// Without one, only what was learned from the user counts.
    thinker: Option<Loaded>,
    /// Names learned here, each with a way it is heard.
    learned: Vec<(String, String)>,
    /// A pause at the end of a hold has the answer ready before the key comes up.
    last: Option<Answer>,
}

/// The thinker, and the file it came from.
struct Loaded {
    path: PathBuf,
    thinker: Thinker,
}

/// What went in, and what the thinker made of it.
struct Answer {
    heard: String,
    screen: String,
    edits: bool,
    lists: bool,
    thought: Thought,
}

impl Answer {
    fn answers(&self, heard: &str, place: &Place) -> bool {
        self.heard == heard && self.screen == place.screen && (self.edits, self.lists) == (place.edits, place.lists)
    }
}

impl Editor {
    /// Loads the thinker at `path`, ready to answer at full speed.
    pub fn open(path: &Path) -> Result<Self> {
        let mut thinker = Thinker::open(path)?;
        thinker.warm_up()?;
        let thinker = Loaded {
            path: path.to_owned(),
            thinker,
        };
        Ok(Self {
            thinker: Some(thinker),
            ..Self::default()
        })
    }

    /// Turns what was heard into what is pasted. `times` say when each word of
    /// `heard`, as divided by spaces, was said.
    pub fn edit(&mut self, heard: &str, times: Option<&WordTimes>, place: &Place) -> Result<String> {
        let rules = rules(place);
        let mut said = place.personal.then(|| SaidNames::open_default().ok()).flatten();
        let learned = learned(rules.as_ref(), said.as_ref());
        if learned != self.learned {
            if let Some(loaded) = &mut self.thinker {
                loaded.thinker.remember(&learned);
            }
            self.learned = learned;
            self.last = None;
        }
        let answer = match self.last.take() {
            Some(last) if last.answers(heard, place) => last,
            _ => Answer {
                heard: heard.to_owned(),
                screen: place.screen.clone(),
                edits: place.edits,
                lists: place.lists,
                thought: self.think(heard, times, place)?,
            },
        };
        if let Some(said) = said.as_mut().filter(|_| place.learns) {
            // The text matters more than remembering a name in it.
            let _ = said.note(&answer.thought.names);
        }
        let text = self.apply(rules.as_ref(), &answer.thought.text, place);
        self.last = Some(answer);
        Ok(text)
    }

    /// What the learned fixes alone make of `heard`, for when `edit` fails.
    pub fn fix(&self, heard: &str, place: &Place) -> String {
        self.apply(rules(place).as_ref(), heard, place)
    }

    /// The learned fixes come last. Without any, the screen isn't searched.
    fn apply(&self, rules: Option<&Rules>, text: &str, place: &Place) -> String {
        match rules.filter(|rules| !rules.list().is_empty()) {
            Some(rules) => rules.apply(text, place.app.as_deref(), &self.on_screen(place)),
            None => text.to_owned(),
        }
    }

    /// The names on screen. Words that everybody uses aren't among them: "will"
    /// on screen doesn't mean that Will is there.
    fn on_screen(&self, place: &Place) -> Vec<String> {
        let names = |loaded: &Loaded| loaded.thinker.terms(&place.screen);
        self.thinker.as_ref().map(names).unwrap_or_default()
    }

    /// What a speech model should expect in this place: what learned fixes
    /// mean, then the names on screen.
    pub fn terms(&self, place: &Place) -> Vec<String> {
        let screen = self.on_screen(place);
        let mut terms = match rules(place) {
            Some(rules) => rules.vocabulary(place.app.as_deref(), &screen),
            None => Vec::new(),
        };
        for term in screen {
            if !terms.contains(&term) {
                terms.push(term);
            }
        }
        terms
    }

    /// Tries again with a fresh thinker if this one fails: after one failed GPU
    /// command it refuses everything that follows.
    fn think(&mut self, heard: &str, times: Option<&WordTimes>, place: &Place) -> Result<Thought> {
        let Some(Loaded { path, thinker }) = &mut self.thinker else {
            return Ok(Thought {
                text: heard.to_owned(),
                names: Vec::new(),
            });
        };
        let around = Around {
            screen: &place.screen,
            keeps_slips: !place.edits,
            keeps_lists: !place.lists,
        };
        if let Ok(thought) = thinker.think(heard, times, &around) {
            return Ok(thought);
        }
        *thinker = Thinker::open(path)?;
        thinker.remember(&self.learned);
        thinker.think(heard, times, &around)
    }
}

/// Fixes learned from the user, if they count here. A broken file of them must
/// not stop dictation.
fn rules(place: &Place) -> Option<Rules> {
    place.personal.then(|| Rules::open_default().ok()).flatten()
}

/// Everything learned on this Mac that a dictation may mean. The thinker
/// decides where it does, so a fix counts from the first time it is seen.
fn learned(rules: Option<&Rules>, said: Option<&SaidNames>) -> Vec<(String, String)> {
    let rules = rules.map(Rules::list).unwrap_or_default().iter();
    let fixes = rules.flat_map(|rule| [&rule.heard, &rule.meant].map(|way| (rule.meant.clone(), way.clone())));
    let said = said.map(SaidNames::list).unwrap_or_default().iter();
    fixes.chain(said.map(|name| (name.clone(), name.clone()))).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_place_reads_what_the_app_sends_and_assumes_the_usual_for_the_rest() {
        let place: Place = serde_json::from_str("{}").unwrap();
        assert_eq!(place, Place::default());
        let sent = r#"{"screen":"a","app":"b","edits":false,"lists":false,"personal":false,"learns":true}"#;
        let expected = Place {
            screen: "a".to_owned(),
            app: Some("b".to_owned()),
            edits: false,
            lists: false,
            personal: false,
            learns: true,
        };
        assert_eq!(serde_json::from_str::<Place>(sent).unwrap(), expected);
    }
}
