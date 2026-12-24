//! `sawt`: manage models, transcribe files, and score accuracy from a terminal.

use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::Instant;

use sawt_core::audio::read_wav;
use sawt_core::catalog::{Catalog, Role};
use sawt_core::editor::{Editor, Place};
use sawt_core::engine::Engine;
use sawt_core::eval;
use sawt_core::store::{Phase, Store};
use sawt_core::{Error, Result};
use serde::Deserialize;

const USAGE: &str = "\
Usage:
  sawt models                       List models
  sawt models pull <id>             Download and verify a model
  sawt models remove <id>           Delete a downloaded model
  sawt transcribe <clip.wav>        Transcribe a 16 kHz mono WAV
  sawt eval <manifest.jsonl>        Score models on labeled clips
  sawt edit                         Finish text as the app does; needs --thinker.
                                    Reads one JSON object per line, with text as it
                                    was heard and, optionally, screen for text nearby

Options:
  --model <id>      Model to use; eval takes it more than once to compare
  --language <code> Language hint for transcribe, such as en or ar; eval reads it
                    from each clip
  --thinker <file>  Finish each text as the app does, with this thinker.gguf, the
                    model's clean mode and the screen text in the manifest
";

struct Arguments {
    positional: Vec<String>,
    models: Vec<String>,
    language: Option<String>,
    thinker: Option<PathBuf>,
}

fn parse(arguments: impl Iterator<Item = String>) -> Option<Arguments> {
    let mut parsed = Arguments {
        positional: Vec::new(),
        models: Vec::new(),
        language: None,
        thinker: None,
    };
    let mut arguments = arguments;
    while let Some(argument) = arguments.next() {
        match argument.as_str() {
            "--model" => parsed.models.push(arguments.next()?),
            "--language" => parsed.language = Some(arguments.next()?),
            "--thinker" => parsed.thinker = Some(arguments.next()?.into()),
            flag if flag.starts_with("--") => return None,
            _ => parsed.positional.push(argument),
        }
    }
    Some(parsed)
}

fn main() -> ExitCode {
    if std::env::var_os("SAWT_ENGINE_LOGS").is_none() {
        transcribe_cpp::disable_logging();
    }
    let Some(arguments) = parse(std::env::args().skip(1)) else {
        eprint!("{USAGE}");
        return ExitCode::from(2);
    };
    let words: Vec<&str> = arguments.positional.iter().map(String::as_str).collect();
    let result = match words.as_slice() {
        ["models"] => list(),
        ["models", "pull", id] => pull(id),
        ["models", "remove", id] => remove(id),
        ["transcribe", clip] => transcribe(Path::new(clip), &arguments),
        ["eval", manifest] => evaluate(Path::new(manifest), &arguments),
        ["edit"] if arguments.thinker.is_some() => edit(&arguments),
        _ => {
            eprint!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    match result {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            eprintln!("error: {error}");
            ExitCode::FAILURE
        }
    }
}

fn gigabytes(bytes: u64) -> f64 {
    bytes as f64 / 1e9
}

fn list() -> Result<()> {
    let catalog = Catalog::bundled();
    let store = Store::open_default()?;
    for entry in catalog.models.iter().filter(|entry| entry.role == Role::Transcribe) {
        let state = if store.is_installed(&entry.artifact) {
            "installed"
        } else {
            "-"
        };
        println!(
            "{:<34} {:>6.2} GB  {:<10} {}",
            entry.id,
            gigabytes(entry.artifact.size_bytes),
            state,
            entry.summary
        );
    }
    Ok(())
}

fn pull(id: &str) -> Result<()> {
    let catalog = Catalog::bundled();
    let store = Store::open_default()?;
    let entry = catalog.model(id)?;
    let mut last = -1;
    store.install(&catalog, entry, &mut |progress| {
        let percent = (progress.done * 100 / progress.total.max(1)) as i64;
        if percent != last {
            last = percent;
            let verb = match progress.phase {
                Phase::Downloading => "downloading",
                Phase::Verifying => "verifying",
            };
            eprint!("\r{verb} {percent:>3}%   ");
            let _ = std::io::stderr().flush();
        }
        true
    })?;
    eprintln!();
    println!("{}", store.path(&entry.artifact).display());
    Ok(())
}

fn remove(id: &str) -> Result<()> {
    let catalog = Catalog::bundled();
    Store::open_default()?.remove(&catalog.model(id)?.artifact)
}

fn load(catalog: &Catalog, store: &Store, id: &str) -> Result<Engine> {
    let mut engine = Engine::load(catalog, store, id)?;
    engine.prewarm()?;
    Ok(engine)
}

fn open_editor(arguments: &Arguments) -> Result<Option<Editor>> {
    arguments.thinker.as_deref().map(Editor::open).transpose()
}

/// Replays finishing the text, without recording, reading a window or pasting.
fn edit(arguments: &Arguments) -> Result<()> {
    #[derive(Deserialize)]
    struct Heard {
        text: String,
        #[serde(flatten)]
        place: Place,
    }
    let mut editor = open_editor(arguments)?.expect("checked by the caller");
    for line in std::io::stdin().lines() {
        let heard: Heard = serde_json::from_str(&line?).map_err(|error| Error::Manifest(error.to_string()))?;
        let start = Instant::now();
        let text = editor.edit(&heard.text, None, &heard.place)?;
        let milliseconds = start.elapsed().as_millis();
        println!("{}", serde_json::json!({ "text": text, "milliseconds": milliseconds }));
    }
    Ok(())
}

fn transcribe(clip: &Path, arguments: &Arguments) -> Result<()> {
    let catalog = Catalog::bundled();
    let store = Store::open_default()?;
    let id = arguments.models.first().unwrap_or(&catalog.default_model);
    let mut engine = load(&catalog, &store, id)?;
    let mut editor = open_editor(arguments)?;
    engine.set_clean(editor.is_some());
    let outcome = engine.transcribe(&read_wav(clip)?, arguments.language.as_deref())?;
    match &mut editor {
        Some(editor) => {
            let times = engine.times(&outcome.text);
            println!("{}", editor.edit(&outcome.text, times, &Place::default())?);
        }
        None => println!("{}", outcome.text),
    }
    eprintln!(
        "{}: {:.1} s of audio in {:.0} ms ({:.0}x), {} chunk(s)",
        engine.model_id(),
        outcome.audio_seconds,
        outcome.compute_ms,
        outcome.audio_seconds * 1000.0 / outcome.compute_ms.max(1.0),
        outcome.chunks
    );
    Ok(())
}

fn evaluate(manifest: &Path, arguments: &Arguments) -> Result<()> {
    let catalog = Catalog::bundled();
    let store = Store::open_default()?;
    let clips = eval::load_manifest(manifest)?;
    let mut editor = open_editor(arguments)?;
    let installed: Vec<String> = catalog
        .models
        .iter()
        .filter(|entry| entry.role == Role::Transcribe && store.is_installed(&entry.artifact))
        .map(|entry| entry.id.clone())
        .collect();
    let models = if arguments.models.is_empty() {
        &installed
    } else {
        &arguments.models
    };
    if models.is_empty() {
        return Err(Error::Manifest(
            "no models downloaded; run `sawt models pull <id>`".to_owned(),
        ));
    }

    println!(
        "{:<34} {:>7} {:>8} {:>7} {:>7} {:>8} {:>8}",
        "model", "clips", "WER", "terms", "speed", "median", "p95"
    );
    for id in models {
        let mut engine = load(&catalog, &store, id)?;
        let report = eval::run(&mut engine, editor.as_mut(), &clips, &mut |result| {
            if result.score.errors() > 0 {
                eprintln!(
                    "  [{id}] {:.1}% {}",
                    result.score.percent(),
                    result.clip.audio.display()
                );
                eprintln!("    said:  {}", result.clip.text);
                eprintln!("    heard: {}", result.transcript);
            }
        })?;
        let terms = if report.terms_expected == 0 {
            "-".to_owned()
        } else {
            format!("{}/{}", report.terms_found, report.terms_expected)
        };
        let (median, p95) = report.latencies_ms();
        println!(
            "{:<34} {:>7} {:>7.2}% {:>7} {:>6.0}x {:>6.0}ms {:>6.0}ms",
            id,
            report.clips,
            report.score.percent(),
            terms,
            report.speed(),
            median,
            p95,
        );
    }
    Ok(())
}
