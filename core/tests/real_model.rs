//! Runs a real model on speech from macOS's `say`, because chunking bugs and
//! the shape of a spoken correction only show up in what the model hears.
//! Ignored by default: needs `sawt models pull parakeet-ultra` first. Run with
//! `make test-real`.

use std::path::Path;
use std::process::Command;
use std::sync::atomic::{AtomicUsize, Ordering};

use sawt_core::audio::{self, SAMPLE_RATE};
use sawt_core::catalog::Catalog;
use sawt_core::editor::{Editor, Place};
use sawt_core::engine::Engine;
use sawt_core::store::Store;
use sawt_core::wer::score;

const DICTATION: &str = "The new dictation tool runs entirely on this computer, nothing is sent to a server, and no \
    account is needed. When you hold the option key, it records from the microphone. When you let go, it trims the \
    silence, runs the speech model, and pastes the text into whatever app you are using. You can download other \
    models from the settings window, compare how accurate they are on your own voice, and switch between them at any \
    time. Larger models are slower but make fewer mistakes, so the right choice depends on your machine and on the \
    languages you speak.";

const DEFAULT_MODEL: &str = "cohere-transcribe-2.0";

/// Models the spoken-edit integration tests run against. Every downloaded one
/// is checked, since speech models punctuate the same audio differently.
const EDIT_MODELS: &[&str] = &[
    "cohere-transcribe-2.0",
    "cohere-transcribe-2.0-nano",
    "parakeet-ultra",
    "parakeet-unified-en",
];

fn engine(id: &str) -> Engine {
    if std::env::var_os("SAWT_ENGINE_LOGS").is_none() {
        transcribe_cpp::disable_logging();
    }
    let catalog = Catalog::bundled();
    let store = Store::open_default().expect("the model folder should open");
    let mut engine =
        Engine::load(&catalog, &store, id).unwrap_or_else(|error| panic!("run: sawt models pull {id} ({error})"));
    engine.prewarm().expect("the model should prewarm");
    engine
}

fn edit_engines() -> Vec<(&'static str, Engine)> {
    let catalog = Catalog::bundled();
    let store = Store::open_default().expect("the model folder should open");
    let mut engines = Vec::new();
    for &id in EDIT_MODELS {
        if store.is_installed(&catalog.model(id).expect("a catalog model").artifact) {
            engines.push((id, engine(id)));
        }
    }
    assert!(!engines.is_empty(), "run: sawt models pull {DEFAULT_MODEL}");
    engines
}

fn spoken(text: &str) -> Vec<f32> {
    spoken_by(None, text)
}

/// Writes the speech to a file; nothing plays on the speakers.
fn spoken_by(voice: Option<&str>, text: &str) -> Vec<f32> {
    static CLIPS: AtomicUsize = AtomicUsize::new(0);
    let clip = CLIPS.fetch_add(1, Ordering::Relaxed);
    let path = std::env::temp_dir().join(format!("sawt-real-model-{}-{clip}.wav", std::process::id()));
    let mut say = Command::new("say");
    if let Some(voice) = voice {
        say.args(["-v", voice]);
    }
    let status = say
        .arg("-o")
        .arg(&path)
        .args(["--data-format=LEI16@16000", "--channels=1", text])
        .status()
        .expect("say should run");
    assert!(status.success());
    let pcm = audio::read_wav(&path).expect("say should write a readable clip");
    std::fs::remove_file(&path).expect("the clip should delete");
    pcm
}

#[test]
#[ignore = "needs a downloaded model"]
fn speech_longer_than_one_model_window_stays_intact() {
    let outcome = engine(DEFAULT_MODEL)
        .transcribe(&spoken(DICTATION), None)
        .expect("transcription should work");

    assert!(
        outcome.chunks >= 2,
        "expected the clip to be split, got {} chunk(s)",
        outcome.chunks
    );
    let score = score(DICTATION, &outcome.text);
    assert_eq!((score.insertions, score.deletions), (0, 0), "heard: {}", outcome.text);
    // A cut in the middle of a sentence shows as a full stop before a small letter.
    let words: Vec<&str> = outcome.text.split_whitespace().collect();
    let seam = words
        .windows(2)
        .find(|pair| pair[0].ends_with('.') && pair[1].starts_with(char::is_lowercase));
    assert_eq!(seam, None, "heard: {}", outcome.text);
}

#[test]
#[ignore = "needs a downloaded model"]
fn silence_produces_no_text() {
    let outcome = engine(DEFAULT_MODEL)
        .transcribe(&vec![0.0; SAMPLE_RATE * 3], None)
        .expect("transcription should work");

    assert_eq!(outcome.text, "");
    assert_eq!(outcome.chunks, 0);
}

/// A soft voice, or a microphone across the desk. The silence model alone takes
/// most of these for silence, and nothing is pasted.
#[test]
#[ignore = "needs a downloaded model"]
fn a_quiet_voice_is_heard_like_a_normal_one() {
    let mut engine = engine(DEFAULT_MODEL);
    for text in ["There we go.", "Let's meet at the office on Friday."] {
        for voice in VOICES {
            let normal = spoken_by(Some(voice), text);
            let quiet: Vec<f32> = normal.iter().map(|sample| sample * 0.02).collect();
            let normal = engine.transcribe(&normal, None).expect("transcription should work");
            let quiet = engine.transcribe(&quiet, None).expect("transcription should work");
            assert_eq!(
                score(&normal.text, &quiet.text).errors(),
                0,
                "{voice}: {:?}",
                quiet.text
            );
            assert!(!quiet.text.is_empty(), "{voice}: {text}");
        }
    }
}

/// Raising a quiet recording must not turn its hiss into speech.
#[test]
#[ignore = "needs a downloaded model"]
fn a_quiet_room_produces_no_text() {
    let mut seed = 1u32;
    let hiss: Vec<f32> = (0..SAMPLE_RATE * 3)
        .map(|_| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed as f32 / u32::MAX as f32 - 0.5) * 0.004
        })
        .collect();
    let outcome = engine(DEFAULT_MODEL)
        .transcribe(&hiss, None)
        .expect("transcription should work");
    assert_eq!((outcome.text.as_str(), outcome.chunks), ("", 0));
}

fn silence(seconds: f64) -> Vec<f32> {
    vec![0.0; (seconds * SAMPLE_RATE as f64) as usize]
}

/// What the app does while the key is held: a preview of the recording so far,
/// every `step` seconds.
fn previewed_while_recording(engine: &mut Engine, clip: &[f32], step: f64) {
    let step = (step * SAMPLE_RATE as f64) as usize;
    for so_far in (step..=clip.len()).step_by(step) {
        engine.preview(&clip[..so_far], None).expect("the preview should work");
    }
}

#[test]
#[ignore = "needs a downloaded model"]
fn live_words_arrive_mid_sentence_without_committing_a_guess() {
    let mut engine = engine(DEFAULT_MODEL);
    let clip = spoken("Please send the updated meeting notes to the team on Friday morning.");
    let final_text = engine.transcribe(&clip, None).unwrap().text;
    let middle = &clip[..clip.len() / 2];
    let words = engine.caption(middle, None, false).unwrap().unwrap();
    assert!(words.to_lowercase().contains("send"), "heard: {words}");
    assert!(!words.to_lowercase().contains("friday"));
    // The level meter can call a pause before the speech detector does. Ask to
    // be called again, and don't cache a cut-off ending for release.
    assert_eq!(engine.caption(middle, None, true).unwrap(), None);
    assert!(!engine.preview(middle, None).unwrap());
    let result = engine.transcribe(&clip, None).unwrap();
    assert_eq!(result.text, final_text);
    assert_eq!(result.previewed, 0);

    assert_eq!(engine.caption(&silence(1.0), None, false).unwrap().unwrap(), "");
    engine.preview_stopper().cancel();
    assert_eq!(engine.caption(middle, None, false).unwrap().unwrap(), "");
    engine.discard_previews();
    let mut paused = clip.clone();
    paused.extend(silence(0.6));
    let words = engine.caption(&paused, None, true).unwrap().unwrap();
    assert!(words.to_lowercase().contains("friday"), "heard: {words}");
    let result = engine.transcribe(&paused, None).unwrap();
    assert_eq!(result.previewed, 1);
    assert_eq!(result.text, words);
}

#[test]
#[ignore = "needs a downloaded model"]
fn a_pause_before_letting_go_leaves_nothing_to_transcribe() {
    let mut engine = engine(DEFAULT_MODEL);
    let mut clip = spoken("Let's meet at the office on Friday, and bring the signed contract with you.");
    clip.extend(silence(0.6));
    let plain = engine.transcribe(&clip, None).expect("transcription should work");
    assert_eq!((plain.chunks, plain.previewed), (1, 0));

    previewed_while_recording(&mut engine, &clip, 0.25);
    // The key comes up a little later, so the recording ends in more silence.
    clip.extend(silence(0.2));
    let outcome = engine.transcribe(&clip, None).expect("transcription should work");

    assert_eq!(outcome.text, plain.text);
    assert_eq!((outcome.chunks, outcome.previewed), (1, 1));
    println!(
        "{:.0} ms without previews, {:.0} ms with",
        plain.compute_ms, outcome.compute_ms
    );
}

#[test]
#[ignore = "needs a downloaded model"]
fn speech_after_a_preview_is_heard_too() {
    let mut engine = engine(DEFAULT_MODEL);
    let mut clip = spoken("Let's meet at the office on Friday.");
    clip.extend(silence(0.5));
    let paused_at = clip.len();
    clip.extend(spoken("Bring the signed contract with you."));
    let plain = engine.transcribe(&clip, None).expect("transcription should work");

    engine
        .preview(&clip[..paused_at], None)
        .expect("the preview should work");
    let outcome = engine.transcribe(&clip, None).expect("transcription should work");

    assert_eq!(outcome.text, plain.text);
    assert_eq!(outcome.previewed, 0, "the chunk grew after the preview");
}

#[test]
#[ignore = "uses locally installed Cohere Transcribe 2 models and macOS speech"]
fn cohere_resumes_after_a_pause_and_never_reuses_the_other_transcript_style() {
    let catalog = Catalog::bundled();
    let store = Store::open_default().unwrap();
    for id in ["cohere-transcribe-2.0-nano", "cohere-transcribe-2.0"] {
        if !store.is_installed(&catalog.model(id).unwrap().artifact) {
            continue;
        }
        let mut engine = engine(id);
        let mut clip = spoken_by(Some("Samantha"), "I want you to");
        clip.extend(silence(0.8));
        engine.set_clean(true);
        engine.preview(&clip, None).unwrap();
        clip.extend(spoken_by(Some("Samantha"), "I want you to review the implementation."));
        clip.extend(silence(0.6));
        let finished = engine.transcribe(&clip, None).unwrap();
        assert_eq!(finished.previewed, 0, "{id} reused the unfinished take");
        let text = pasted(&mut editor(), &engine, &finished.text);
        assert_eq!(
            score("I want you to review the implementation.", &text).errors(),
            0,
            "{id}: {text}"
        );

        engine.preview(&clip, None).unwrap();
        engine.set_clean(true);
        let reused = engine.transcribe(&clip, None).unwrap();
        assert_eq!(reused.previewed, 1, "{id}");
        assert_eq!(reused.text, finished.text, "{id}");

        engine.preview(&clip, None).unwrap();
        engine.set_clean(false);
        let verbatim = engine.transcribe(&clip, None).unwrap();
        assert_eq!(verbatim.previewed, 0, "{id} reused clean text in verbatim mode");
        assert_eq!(verbatim.text, engine.transcribe(&clip, None).unwrap().text, "{id}");
    }
}

#[test]
#[ignore = "needs a downloaded model"]
fn long_speech_is_mostly_transcribed_while_it_is_recorded() {
    let mut engine = engine(DEFAULT_MODEL);
    let mut clip = spoken(DICTATION);
    clip.extend(silence(0.6));
    let plain = engine.transcribe(&clip, None).expect("transcription should work");
    assert!(plain.chunks >= 2);

    previewed_while_recording(&mut engine, &clip, 0.25);
    let outcome = engine.transcribe(&clip, None).expect("transcription should work");

    assert_eq!(outcome.text, plain.text);
    assert_eq!(outcome.previewed, outcome.chunks);
    println!(
        "{:.0} ms without previews, {:.0} ms with",
        plain.compute_ms, outcome.compute_ms
    );
}

#[test]
#[ignore = "needs a downloaded model"]
fn a_checkpoint_reuses_only_closed_chunks_of_the_same_take() {
    let mut engine = engine(DEFAULT_MODEL);
    let mut clip = spoken(DICTATION);
    clip.extend(silence(0.6));
    let plain = engine.transcribe(&clip, None).unwrap();
    assert!(plain.chunks >= 2);

    // Even a gap in the last chunk is not final during continuous speech.
    engine.checkpoint(&clip, None).unwrap();
    let ready = engine.transcribe(&clip, None).unwrap();
    assert_eq!(ready.previewed, plain.chunks - 1);
    assert_eq!(ready.text, plain.text);

    engine.checkpoint(&clip, None).unwrap();
    engine.discard_previews();
    assert_eq!(engine.transcribe(&clip, None).unwrap().previewed, 0);
    engine.checkpoint(&clip, None).unwrap();
    let different = spoken("This is a completely different recording.");
    let next = engine.transcribe(&different, None).unwrap();
    assert_eq!(next.previewed, 0);
    assert_eq!(next.text, engine.transcribe(&different, None).unwrap().text);
}

#[test]
#[ignore = "needs a downloaded model"]
fn a_stopped_preview_changes_nothing() {
    let mut engine = engine(DEFAULT_MODEL);
    let mut clip = spoken("Let's meet at the office on Friday.");
    clip.extend(silence(0.6));
    let plain = engine.transcribe(&clip, None).expect("transcription should work");

    engine.preview_stopper().cancel();
    engine.preview(&clip, None).expect("the preview should work");
    let outcome = engine.transcribe(&clip, None).expect("transcription should work");
    assert_eq!((outcome.text.as_str(), outcome.previewed), (plain.text.as_str(), 0));

    // The stop lasts only until that recording is transcribed.
    engine.preview(&clip, None).expect("the preview should work");
    let outcome = engine.transcribe(&clip, None).expect("transcription should work");
    assert_eq!((outcome.text.as_str(), outcome.previewed), (plain.text.as_str(), 1));
}

/// An American, a British, and an Australian voice.
const VOICES: &[&str] = &["Samantha", "Daniel", "Karen"];

/// What is said, and what should be pasted once the spoken edits and lists are
/// applied. Compared word by word and line by line, ignoring case, marks, and
/// whether a number is written in digits or words.
const EDITED: &[(&str, &str)] = &[
    ("Let's meet at 3 PM, no wait, 4 PM.", "Let's meet at 4 PM."),
    (
        "Forward the invoice to Sarah, sorry, I mean Sam.",
        "Forward the invoice to Sam.",
    ),
    (
        "Book the flight for Tuesday, no wait, Wednesday morning.",
        "Book the flight for Wednesday morning.",
    ),
    (
        "I'll call you tomorrow. No wait, I'll call you tonight.",
        "I'll call you tonight.",
    ),
    (
        "Let's go with the blue one, actually no, the red one.",
        "Let's go with the red one.",
    ),
    (
        "Let's meet at the cafe, wait, no, at the office.",
        "Let's meet at the office.",
    ),
    ("I need 3 apples, no wait, 5.", "I need 5 apples."),
    ("Send it to John, no, to Jane.", "Send it to Jane."),
    (
        "Tell Sarah to bring the cake, no wait, Sam.",
        "Tell Sam to bring the cake.",
    ),
    (
        "Email John Smith about the invoice, sorry, I mean Jane Doe.",
        "Email Jane Doe about the invoice.",
    ),
    (
        "The budget is 500 dollars. Scratch that. The budget is 700 dollars.",
        "The budget is $700.",
    ),
    ("I can do Tuesday, scratch that, Wednesday works.", "Wednesday works."),
    (
        // An "Um" that opens the sentence comes out as "Come" in Karen's voice on Parakeet Unified.
        "I think, um, we should, uh, ship it on Friday.",
        "I think we should ship it on Friday.",
    ),
    ("Let's meet on Tuesday, actually Wednesday.", "Let's meet on Wednesday."),
    ("I need 3 apples, I mean 5.", "I need 5 apples."),
    ("Order 3 pizzas, make that 4.", "Order 4 pizzas."),
    (
        "Hi Sam, new paragraph. Thanks for the report. New line. See you soon.",
        "Hi Sam,\n\nThanks for the report.\nSee you soon.",
    ),
    ("Shopping list, milk, eggs, no wait, bread.", "- Milk\n- Bread"),
    (
        // "Call Sarah" in Karen's voice comes out as "calls error".
        "To-do list. Call the bank. Send the report. Scratch that. Book the flights.",
        "- [ ] Call the bank\n- [ ] Book the flights",
    ),
    // Fillers have their own case: "Um" here comes out as "gum" in Karen's voice.
    (
        "Book the flight for Tuesday, no wait, Wednesday morning. New paragraph. Shopping list, milk, eggs, no \
         wait, bread.",
        "Book the flight for Wednesday morning.\n\n- Milk\n- Bread",
    ),
];

/// Ordinary speech that sounds like a cue. It must paste exactly as heard.
const PROSE: &[&str] = &[
    "Please, no, wait for me at the door.",
    "I mean it, this is the best plan.",
    "We are launching a new line of products.",
    "Is it ready? No, it is not.",
    "You can't go. No, I mean it.",
    "I was about to leave. Oh, no wait, I forgot my keys.",
    "Delete that file from the server.",
    "No, thanks, I'm full.",
    "Actually, no one came to the party.",
    "There is no weight limit on this bag.",
    "I think that that is fine.",
    "We tried the old plan. No, it did not work.",
    "We could go on Monday. No, Tuesday is better.",
    "Ask Sam for the numbers. Actually, never mind.",
    "I like Tuesday, actually Wednesday is fine too.",
    "I trust Sarah, I mean she is always on time.",
    "We planned for 20 people, actually 25 showed up.",
    "Take the old logo and make that the header.",
    "Select the old logo. Delete that. Then upload the new one.",
    "Sorry, I am late. The train was slow.",
    "Correct me if I am wrong, but the deadline is Friday.",
    DICTATION,
];

fn editor() -> Editor {
    let thinker = Path::new(env!("CARGO_MANIFEST_DIR")).join("../models/thinker.gguf");
    Editor::open(&thinker).expect("the thinker should open")
}

/// What sawt pastes for what an engine just heard, without anything learned on
/// this Mac.
fn pasted(editor: &mut Editor, engine: &Engine, heard: &str) -> String {
    let place = Place {
        personal: false,
        ..Place::default()
    };
    editor
        .edit(heard, engine.times(heard), &place)
        .expect("editing should work")
}

/// Words a person would read, with numbers up to ten spelled out and "p.m."
/// as "pm", since voices and models write them either way.
fn readable(line: &str) -> String {
    const SPELLED: &[&str] = &[
        "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
    ];
    let line = line.replace("p.m.", "pm").replace("a.m.", "am");
    sawt_core::wer::normalize(&line)
        .into_iter()
        // Parakeet Unified can write "4 pm" as "4pm".
        .flat_map(
            |word| match word.strip_suffix("pm").or_else(|| word.strip_suffix("am")) {
                Some(hour) if hour.parse::<usize>().is_ok() => {
                    vec![hour.to_owned(), word[hour.len()..].to_owned()]
                }
                _ => vec![word],
            },
        )
        .map(|word| match word.parse::<usize>() {
            Ok(number) if number < SPELLED.len() => SPELLED[number].to_owned(),
            _ => word,
        })
        .collect::<Vec<_>>()
        .join(" ")
}

fn same_lines(expected: &str, actual: &str) -> bool {
    let expected: Vec<String> = expected.split('\n').map(readable).collect();
    let actual: Vec<String> = actual.split('\n').map(readable).collect();
    expected == actual
}

#[test]
#[ignore = "needs a downloaded model"]
fn spoken_edits_land_for_every_voice() {
    let mut engines = edit_engines();
    let mut editor = editor();
    let mut failures = Vec::new();
    for voice in VOICES {
        for (said, expected) in EDITED {
            let clip = spoken_by(Some(voice), said);
            for (model, engine) in &mut engines {
                let heard = engine
                    .transcribe(&clip, Some("en"))
                    .expect("transcription should work")
                    .text;
                let pasted = pasted(&mut editor, engine, &heard);
                let landed = pasted != heard && same_lines(expected, &pasted);
                println!(
                    "{} [{model}, {voice}] {heard:?} -> {pasted:?}",
                    if landed { "ok  " } else { "FAIL" }
                );
                if !landed {
                    failures.push(format!(
                        "[{model}, {voice}] said {said:?}, heard {heard:?}, pasted {pasted:?}"
                    ));
                }
            }
        }
    }
    assert!(
        failures.is_empty(),
        "{} of {} missed:\n{}",
        failures.len(),
        engines.len() * VOICES.len() * EDITED.len(),
        failures.join("\n")
    );
}

#[test]
#[ignore = "needs a downloaded model"]
fn speech_that_only_sounds_like_an_edit_is_left_alone() {
    let mut engines = edit_engines();
    let mut editor = editor();
    let mut failures = Vec::new();
    for voice in VOICES {
        for said in PROSE {
            let clip = spoken_by(Some(voice), said);
            for (model, engine) in &mut engines {
                let heard = engine
                    .transcribe(&clip, Some("en"))
                    .expect("transcription should work")
                    .text;
                let edited = pasted(&mut editor, engine, &heard);
                let kept = same_lines(&heard, &edited);
                println!("{} [{model}, {voice}] {heard:?}", if kept { "ok  " } else { "FAIL" });
                if !kept {
                    failures.push(format!("[{model}, {voice}] heard {heard:?}, changed to {edited:?}"));
                }
            }
        }
    }
    assert!(
        failures.is_empty(),
        "{} of {} changed:\n{}",
        failures.len(),
        engines.len() * VOICES.len() * PROSE.len(),
        failures.join("\n")
    );
}
