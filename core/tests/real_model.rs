//! Runs a real model on speech from macOS's `say`, because chunking bugs only
//! show up in what the model hears. Ignored by default: needs
//! `sawt models pull parakeet-ultra` first. Run with `make test-real`.

use std::process::Command;

use sawt_core::audio::{self, SAMPLE_RATE};
use sawt_core::catalog::Catalog;
use sawt_core::engine::Engine;
use sawt_core::store::Store;
use sawt_core::wer::score;

const DICTATION: &str = "The new dictation tool runs entirely on this computer, nothing is sent to a server, and no \
    account is needed. When you hold the option key, it records from the microphone. When you let go, it trims the \
    silence, runs the speech model, and pastes the text into whatever app you are using. You can download other \
    models from the settings window, compare how accurate they are on your own voice, and switch between them at any \
    time. Larger models are slower but make fewer mistakes, so the right choice depends on your machine and on the \
    languages you speak.";

fn engine() -> Engine {
    let catalog = Catalog::bundled();
    let store = Store::open_default().expect("the model folder should open");
    let mut engine = Engine::load(&catalog, &store, "parakeet-ultra").expect("run: sawt models pull parakeet-ultra");
    engine.prewarm().expect("the model should prewarm");
    engine
}

fn spoken(text: &str) -> Vec<f32> {
    let path = std::env::temp_dir().join(format!("sawt-real-model-{}.wav", std::process::id()));
    let status = Command::new("say")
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
    let outcome = engine()
        .transcribe(&spoken(DICTATION), None)
        .expect("transcription should work");

    assert!(
        outcome.chunks >= 2,
        "expected the clip to be split, got {} chunk(s)",
        outcome.chunks
    );
    let score = score(DICTATION, &outcome.text);
    assert_eq!((score.insertions, score.deletions), (0, 0), "heard: {}", outcome.text);
}

#[test]
#[ignore = "needs a downloaded model"]
fn silence_produces_no_text() {
    let outcome = engine()
        .transcribe(&vec![0.0; SAMPLE_RATE * 3], None)
        .expect("transcription should work");

    assert_eq!(outcome.text, "");
    assert_eq!(outcome.chunks, 0);
}
