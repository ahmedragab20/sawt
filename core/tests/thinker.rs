//! What the thinker makes of a dictation, from the text on. Ignored by default:
//! needs its model at `models/thinker.gguf`. Run with `make test-real`.

use std::path::{Path, PathBuf};

use sawt_core::editor::{Editor, Place};
use sawt_core::thinker::{Around, Thinker};
use serde::Deserialize;

/// A dictation a line, in every language the thinker learned: what was heard,
/// what is on screen, and what is pasted. The model gets all of them right, and
/// they keep a change in the code from spoiling that. The file is made again for
/// a new model: what it no longer gets right is printed and has to be read then.
const DICTATIONS: &str = include_str!("thinker.jsonl");

const LONG: &str = "Hi everyone, here is where we stand. The new screen is done, um, and it looks good on every phone we \
    tried. The search is still slow, so so I moved it to the background. We wanted to ship on Tuesday, no, on Thursday. \
    I also talked to the shop about the the prices, and they are fine with the change. Please read the notes before \
    the meeting and tell me what is missing.";

#[derive(Deserialize)]
struct Dictation {
    heard: String,
    #[serde(default)]
    screen: String,
    pasted: String,
    /// A dictation a previous model got right that the current one misses.
    /// Kept in the file so regressions stay visible in the diff.
    #[serde(default)]
    known: bool,
}

fn model() -> PathBuf {
    if std::env::var_os("SAWT_ENGINE_LOGS").is_none() {
        transcribe_cpp::disable_logging();
    }
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../models/thinker.gguf")
}

/// Nothing learned on this Mac counts, so the answers are the same everywhere.
fn at(screen: &str) -> Place {
    Place {
        screen: screen.to_owned(),
        personal: false,
        ..Place::default()
    }
}

fn words(text: &str) -> Vec<String> {
    let letters = |word: &str| -> String { word.chars().filter(|letter| letter.is_alphanumeric()).collect() };
    let words = text.split_whitespace().map(|word| letters(word).to_lowercase());
    words.filter(|word| !word.is_empty()).collect()
}

#[test]
#[ignore = "needs models/thinker.gguf"]
fn dictations_come_out_the_way_they_were_meant() {
    let mut editor = Editor::open(&model()).expect("the thinker should load");
    let mut wrong = Vec::new();
    let mut known_misses = 0;
    for line in DICTATIONS.lines() {
        let said: Dictation = serde_json::from_str(line).expect("a dictation a line");
        let pasted = editor
            .edit(&said.heard, None, &at(&said.screen))
            .expect("it should answer");
        if pasted != said.pasted {
            if said.known {
                known_misses += 1;
                eprintln!(
                    "known miss: {:?}\n  pasted {pasted:?}\n  want   {:?}",
                    said.heard, said.pasted
                );
            } else {
                wrong.push(format!(
                    "{:?}\n  pasted {pasted:?}\n  not    {:?}",
                    said.heard, said.pasted
                ));
            }
        }
    }
    if known_misses > 0 {
        eprintln!("{known_misses} known dictation misses still open");
    }
    assert!(wrong.is_empty(), "{} went wrong:\n{}", wrong.len(), wrong.join("\n"));
}

/// The app edits a dictation at every pause, and keeps what it already read.
#[test]
#[ignore = "needs models/thinker.gguf"]
fn a_dictation_that_grows_reads_like_one_said_at_once() {
    let mut thinker = Thinker::open(&model()).expect("the thinker should load");
    let long = [LONG; 6].join(" ");
    for stop in ["on.", "Thursday.", "missing."] {
        let end = long.rfind(stop).unwrap_or_default() + stop.len();
        thinker
            .think(&long[..end], None, &Around::default())
            .expect("it should answer");
    }
    let grown = thinker
        .think(&long, None, &Around::default())
        .expect("it should answer");
    let mut fresh = Thinker::open(&model()).expect("the thinker should load");
    let at_once = fresh.think(&long, None, &Around::default()).expect("it should answer");
    assert_eq!(grown, at_once);
}

#[test]
#[ignore = "needs models/thinker.gguf"]
fn switched_off_parts_keep_every_word() {
    let mut editor = Editor::open(&model()).expect("the thinker should load");
    let lists = [
        "Shopping list, milk, eggs and bread.",
        "Number one, buy eggs. Number two, buy milk.",
        "To-do list, call Sarah, send the report.",
    ];
    for (heard, edits) in lists
        .iter()
        .flat_map(|list| [(list, false), (list, true)])
        .chain([(&LONG, false)])
    {
        let place = Place {
            edits,
            lists: false,
            ..at("")
        };
        let pasted = editor.edit(heard, None, &place).expect("it should answer");
        assert_eq!(words(&pasted), words(heard));
        assert!(!pasted.contains('\n'), "{pasted}");
    }
    // Lists still take shape when only slips are kept.
    let place = Place { edits: false, ..at("") };
    let pasted = editor.edit(lists[1], None, &place).expect("it should answer");
    assert_eq!(pasted, "1. Buy eggs\n2. Buy milk");
}

#[test]
#[ignore = "needs models/thinker.gguf"]
fn scripts_without_spaces_are_pasted_as_heard() {
    let mut editor = Editor::open(&model()).expect("the thinker should load");
    for heard in ["今日は、えっと、晴れです。", "我们明天、不、后天见面。"] {
        assert_eq!(editor.edit(heard, None, &at("")).expect("it should answer"), heard);
    }
}
