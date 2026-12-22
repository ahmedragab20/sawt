//! The C API that native shells link. Declared in `Sources/CSawt/sawt.h`.
//!
//! Strings passed in are NUL-terminated UTF-8. Strings returned belong to the
//! caller, who frees them with [`sawt_string_free`]. A failing call returns
//! null or `false` and, when `error` is not null, stores a message there.

use std::ffi::{CStr, CString, c_char, c_void};
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr;

use serde::{Deserialize, Serialize};
use transcribe_cpp::CancelToken;

use crate::catalog::{Catalog, ModelEntry};
use crate::engine::Engine;
use crate::learn::{self, Rule, Rules};
use crate::store::{Phase, Store};
use crate::{Error, Result, context, edits, lists};

/// Opaque handle to a loaded model.
pub struct SawtEngine {
    engine: Engine,
    /// The engine's own token, kept beside it so [`sawt_engine_stop_previews`]
    /// can reach it from another thread while a call is using `engine`.
    stop_previews: CancelToken,
}

pub type SawtProgress = extern "C" fn(phase: i32, done: u64, total: u64, context: *mut c_void) -> bool;

fn to_c(text: &str) -> *mut c_char {
    // Interior NULs cannot come from a transcript in practice; drop any.
    let clean: Vec<u8> = text.bytes().filter(|byte| *byte != 0).collect();
    CString::new(clean).map_or(ptr::null_mut(), CString::into_raw)
}

fn store_error(slot: *mut *mut c_char, message: &str) {
    if !slot.is_null() {
        // SAFETY: the caller passes a valid out-pointer or null.
        unsafe { *slot = to_c(message) };
    }
}

/// Runs `body`, turning errors and panics into an error message.
fn guarded<T>(error: *mut *mut c_char, body: impl FnOnce() -> Result<T>) -> Option<T> {
    match catch_unwind(AssertUnwindSafe(body)) {
        Ok(Ok(value)) => Some(value),
        Ok(Err(failure)) => {
            store_error(error, &failure.to_string());
            None
        }
        Err(_) => {
            store_error(error, "internal error in the speech engine");
            None
        }
    }
}

/// # Safety
/// `text` must be null or a valid NUL-terminated string.
unsafe fn from_c<'a>(text: *const c_char) -> Result<Option<&'a str>> {
    if text.is_null() {
        return Ok(None);
    }
    // SAFETY: guaranteed by this function's contract.
    let text = unsafe { CStr::from_ptr(text) };
    text.to_str()
        .map(Some)
        .map_err(|_| Error::Audio("argument is not valid UTF-8".to_owned()))
}

/// # Safety
/// `text` must be null or a string returned by this library, not yet freed.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_string_free(text: *mut c_char) {
    if !text.is_null() {
        // SAFETY: guaranteed by this function's contract.
        drop(unsafe { CString::from_raw(text) });
    }
}

/// Silences the engine's own logging. Call once, before loading a model.
#[unsafe(no_mangle)]
pub extern "C" fn sawt_disable_engine_logs() {
    transcribe_cpp::disable_logging();
}

#[derive(Serialize)]
struct Listing<'a> {
    default_model: &'a str,
    models: Vec<Listed<'a>>,
}

#[derive(Serialize)]
struct Listed<'a> {
    #[serde(flatten)]
    entry: &'a ModelEntry,
    installed: bool,
    partial_bytes: u64,
}

/// Returns the catalog as JSON: `{default_model, models}`, where each model
/// also carries `installed` and `partial_bytes`, the size of an unfinished
/// download. Silence-trimming models are left out.
///
/// # Safety
/// `error` must be null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_catalog_json(error: *mut *mut c_char) -> *mut c_char {
    guarded(error, || {
        let catalog = Catalog::bundled();
        let store = Store::open_default()?;
        let models = catalog
            .models
            .iter()
            .filter(|entry| entry.id != catalog.vad_model)
            .map(|entry| Listed {
                entry,
                installed: store.is_installed(&entry.artifact),
                partial_bytes: store.partial_bytes(&entry.artifact),
            })
            .collect();
        let listing = Listing {
            default_model: &catalog.default_model,
            models,
        };
        Ok(serde_json::to_string(&listing).expect("the listing serializes"))
    })
    .map_or(ptr::null_mut(), |json| to_c(&json))
}

/// Downloads a model. Blocks; call it off the main thread. `progress` runs on
/// the calling thread with phase 0 (downloading) or 1 (verifying), and
/// returning `false` cancels.
///
/// # Safety
/// `model_id` must be a valid string, `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_model_install(
    model_id: *const c_char,
    progress: SawtProgress,
    context: *mut c_void,
    error: *mut *mut c_char,
) -> bool {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let id = unsafe { from_c(model_id) }?.unwrap_or_default();
        let catalog = Catalog::bundled();
        let entry = catalog.model(id)?;
        let store = Store::open_default()?;
        store.install(&catalog, entry, &mut |update| {
            let phase = match update.phase {
                Phase::Downloading => 0,
                Phase::Verifying => 1,
            };
            progress(phase, update.done, update.total, context)
        })
    })
    .is_some()
}

/// Deletes a downloaded model and any partial download of it.
///
/// # Safety
/// `model_id` must be a valid string, `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_model_remove(model_id: *const c_char, error: *mut *mut c_char) -> bool {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let id = unsafe { from_c(model_id) }?.unwrap_or_default();
        let catalog = Catalog::bundled();
        Store::open_default()?.remove(&catalog.model(id)?.artifact)
    })
    .is_some()
}

/// Loads and prewarms a model. Blocks; call it off the main thread.
///
/// # Safety
/// `model_id` must be a valid string, `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_load(model_id: *const c_char, error: *mut *mut c_char) -> *mut SawtEngine {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let id = unsafe { from_c(model_id) }?.unwrap_or_default();
        let catalog = Catalog::bundled();
        let mut engine = Engine::load(&catalog, &Store::open_default()?, id)?;
        engine.prewarm()?;
        let stop_previews = engine.preview_stopper();
        Ok(Box::into_raw(Box::new(SawtEngine { engine, stop_previews })))
    })
    .unwrap_or(ptr::null_mut())
}

/// Transcribes 16 kHz mono floats. Returns the text, empty when the audio holds
/// no speech. `language` may be null. Use one engine from one thread at a time.
///
/// # Safety
/// `engine` must come from [`sawt_engine_load`], `samples` must point to `count`
/// floats, and the other pointers must be null or valid.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_transcribe(
    engine: *mut SawtEngine,
    samples: *const f32,
    count: usize,
    language: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract. Only the `engine`
        // field is borrowed, which leaves `stop_previews` to another thread.
        let engine = unsafe { &mut (*engine).engine };
        // SAFETY: guaranteed by this function's contract.
        let pcm = unsafe { pcm(samples, count) };
        // SAFETY: guaranteed by this function's contract.
        let language = unsafe { from_c(language) }?;
        Ok(engine.transcribe(pcm, language)?.text)
    })
    .map_or(ptr::null_mut(), |text| to_c(&text))
}

/// Transcribes ahead of time what is settled in a recording still being made,
/// so [`sawt_engine_transcribe`] has less left to do when it ends. `samples` is
/// the whole recording so far. The text comes out the same with or without
/// this call, and a failure here only means the work is done at the end.
/// Returns true if nothing is left to do unless more is said.
///
/// # Safety
/// As for [`sawt_engine_transcribe`], from the same thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_preview(
    engine: *mut SawtEngine,
    samples: *const f32,
    count: usize,
    language: *const c_char,
) -> bool {
    guarded(ptr::null_mut(), || {
        // SAFETY: guaranteed by this function's contract. Only the `engine`
        // field is borrowed, which leaves `stop_previews` to another thread.
        let engine = unsafe { &mut (*engine).engine };
        // SAFETY: guaranteed by this function's contract.
        let pcm = unsafe { pcm(samples, count) };
        // SAFETY: guaranteed by this function's contract.
        let language = unsafe { from_c(language) }?;
        engine.preview(pcm, language)
    })
    .unwrap_or(false)
}

/// Prepare only closed chunks of the recording during continuous speech.
///
/// # Safety
/// As for [`sawt_engine_preview`], including the same thread and full audio.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_checkpoint(
    engine: *mut SawtEngine,
    samples: *const f32,
    count: usize,
    language: *const c_char,
) {
    let _ = guarded(ptr::null_mut(), || {
        // SAFETY: only the engine field is borrowed, as for a live caption.
        unsafe { (*engine).engine.checkpoint(pcm(samples, count), from_c(language)?) }
    });
}

/// Returns provisional words for the whole recording so far, or null if the
/// preview failed. During a pause, null also means that the last word may not be
/// over yet.
///
/// # Safety
/// As for [`sawt_engine_transcribe`], from the same thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_caption(
    engine: *mut SawtEngine,
    samples: *const f32,
    count: usize,
    language: *const c_char,
    paused: bool,
) -> *mut c_char {
    guarded(ptr::null_mut(), || {
        // SAFETY: only the engine field is borrowed. Pointers obey the caller contract.
        unsafe { (*engine).engine.caption(pcm(samples, count), from_c(language)?, paused) }
    })
    .flatten()
    .map_or(ptr::null_mut(), |text| to_c(&text))
}

/// Forget the cancelled take and allow previews on the next one.
///
/// # Safety
/// A live engine on the same thread as [`sawt_engine_transcribe`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_discard_previews(engine: *mut SawtEngine) {
    // SAFETY: only the engine field is borrowed, under the caller's contract.
    unsafe { (*engine).engine.discard_previews() };
}

/// Ends the preview that is running and skips the ones still waiting, until
/// the next [`sawt_engine_transcribe`]. Call it when a preview no longer covers
/// what was said, so the transcription doesn't wait behind it. Unlike the other
/// engine calls, this one may come from any thread while another is running.
///
/// # Safety
/// `engine` must come from [`sawt_engine_load`] and not be freed during the call.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_stop_previews(engine: *const SawtEngine) {
    // SAFETY: guaranteed by this function's contract. Only the `stop_previews`
    // field is read, and the calls that use the engine borrow only the other.
    unsafe { (*engine).stop_previews.cancel() };
}

/// # Safety
/// `samples` must point to `count` floats that outlive `'a`, unless `count` is 0.
unsafe fn pcm<'a>(samples: *const f32, count: usize) -> &'a [f32] {
    if count == 0 {
        &[]
    } else {
        // SAFETY: guaranteed by this function's contract.
        unsafe { std::slice::from_raw_parts(samples, count) }
    }
}

/// Turns a dictated list into list text. Other text comes back unchanged.
///
/// # Safety
/// `text` must be a valid string, and `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_format_lists(text: *const c_char, error: *mut *mut c_char) -> *mut c_char {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let text = unsafe { from_c(text) }?.unwrap_or_default();
        Ok(lists::format(text))
    })
    .map_or(ptr::null_mut(), |text| to_c(&text))
}

/// Makes the edits spoken in English text: corrections, "scratch that", fillers,
/// and "new line". Other text comes back unchanged.
///
/// # Safety
/// `text` must be a valid string, and `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_apply_edits(text: *const c_char, error: *mut *mut c_char) -> *mut c_char {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let text = unsafe { from_c(text) }?.unwrap_or_default();
        Ok(edits::apply(text))
    })
    .map_or(ptr::null_mut(), |text| to_c(&text))
}

/// The same word error count used by `sawt eval`. Negative if there is no
/// reference to score against.
///
/// # Safety
/// Both arguments must be null or valid NUL-terminated strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_word_errors(reference: *const c_char, text: *const c_char) -> i32 {
    guarded(ptr::null_mut(), || {
        // SAFETY: guaranteed by this function's contract.
        let reference = unsafe { from_c(reference) }?.unwrap_or_default();
        let text = unsafe { from_c(text) }?.unwrap_or_default();
        let score = crate::wer::score(reference, text);
        Ok(if score.reference_words == 0 {
            -1
        } else {
            score.errors() as i32
        })
    })
    .unwrap_or(-1)
}

/// Selects native disfluency removal on models with a clean transcript style.
///
/// # Safety
/// `engine` must come from [`sawt_engine_load`]. Same thread as [`sawt_engine_transcribe`].
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_set_clean(engine: *mut SawtEngine, clean: bool) {
    // SAFETY: the caller owns the engine queue. The separate stop token can
    // still be used concurrently.
    let engine = unsafe { &mut (*engine).engine };
    engine.set_clean(clean);
}

/// Check the model before reading and encoding a list of terms.
///
/// # Safety
/// A live engine on the transcription thread.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_takes_vocabulary(engine: *const SawtEngine) -> bool {
    // SAFETY: only the engine field is read. The other field can be used to stop a preview.
    unsafe { (*engine).engine.takes_vocabulary() }
}

/// Tells a model that takes a vocabulary (Whisper, Qwen3-ASR) which terms to
/// expect: a JSON array of strings, most useful first, or null for none. Other
/// models ignore it. Same thread as [`sawt_engine_transcribe`].
///
/// # Safety
/// `engine` must come from [`sawt_engine_load`], `terms_json` null or a valid string.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_set_vocabulary(engine: *mut SawtEngine, terms_json: *const c_char) {
    let _ = guarded(ptr::null_mut(), || {
        // SAFETY: guaranteed by this function's contract. Only the `engine`
        // field is borrowed, which leaves `stop_previews` to another thread.
        let engine = unsafe { &mut (*engine).engine };
        // SAFETY: guaranteed by this function's contract.
        let terms = match unsafe { from_c(terms_json) }? {
            Some(json) => serde_json::from_str(json).map_err(|error| Error::Manifest(error.to_string()))?,
            None => Vec::new(),
        };
        engine.set_vocabulary(terms);
        Ok(())
    });
}

/// Where a dictation lands: the text on screen around it, and the app.
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
struct Surroundings {
    screen: String,
    app: Option<String>,
}

/// # Safety
/// `json` must be null or a valid string.
unsafe fn surroundings(json: *const c_char) -> Result<Surroundings> {
    // SAFETY: guaranteed by this function's contract.
    match unsafe { from_c(json) }? {
        Some(json) => serde_json::from_str(json).map_err(|error| Error::Manifest(error.to_string())),
        None => Ok(Surroundings::default()),
    }
}

/// Learned rules, or none if the file can't be read: a broken rules file must
/// not stop dictation.
fn learned() -> Option<Rules> {
    Rules::open_default().ok()
}

/// Terms a model should expect where a dictation lands, as a JSON array: what
/// learned rules mean, then the terms on screen. `context_json` is
/// `{"screen": "...", "app": "bundle id"}`, both optional, or null.
///
/// # Safety
/// `context_json` must be null or a valid string, `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_context_terms(context_json: *const c_char, error: *mut *mut c_char) -> *mut c_char {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let around = unsafe { surroundings(context_json) }?;
        let screen = context::terms(&around.screen);
        let mut terms = learned()
            .map(|rules| rules.vocabulary(around.app.as_deref(), &screen))
            .unwrap_or_default();
        for term in screen {
            if !terms.contains(&term) {
                terms.push(term);
            }
        }
        Ok(serde_json::to_string(&terms).expect("terms serialize"))
    })
    .map_or(ptr::null_mut(), |json| to_c(&json))
}

/// Validates suggested edits against the original speech, draft, and context.
/// No model-generated full text crosses the insertion boundary.
///
/// # Safety
/// All arguments must be valid NUL-terminated strings.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_review(
    draft: *const c_char,
    speech: *const c_char,
    screen: *const c_char,
    edits_json: *const c_char,
) -> *mut c_char {
    #[derive(Deserialize)]
    struct Review {
        edits: Vec<context::review::Edit>,
    }
    guarded(ptr::null_mut(), || {
        // SAFETY: guaranteed by this function's contract.
        let (draft, speech, screen, json) =
            unsafe { (from_c(draft)?, from_c(speech)?, from_c(screen)?, from_c(edits_json)?) };
        let (Some(draft), Some(speech), Some(screen), Some(json)) = (draft, speech, screen, json) else {
            return Err(Error::Manifest("missing review input".to_owned()));
        };
        let review: Review = serde_json::from_str(json).map_err(|error| Error::Manifest(error.to_string()))?;
        Ok(context::review::apply(draft, speech, screen, &review.edits))
    })
    .map_or(ptr::null_mut(), |text| to_c(&text))
}

/// Fits a transcript to where it lands: applies learned rules, then puts terms
/// on screen in place of words that sound like them. `context_json` is as for
/// [`sawt_context_terms`].
///
/// # Safety
/// `text` must be a valid string, `context_json` null or a valid string, and
/// `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_fit_context(
    text: *const c_char,
    context_json: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let text = unsafe { from_c(text) }?.unwrap_or_default();
        // SAFETY: guaranteed by this function's contract.
        let around = unsafe { surroundings(context_json) }?;
        let terms = context::terms(&around.screen);
        let text = match learned() {
            Some(rules) => rules.apply(text, around.app.as_deref(), &terms),
            None => text.to_owned(),
        };
        Ok(context::fit_in_app(
            &text,
            &terms,
            &around.screen,
            around.app.as_deref(),
        ))
    })
    .map_or(ptr::null_mut(), |text| to_c(&text))
}

#[derive(Serialize)]
struct Fix<'a> {
    heard: &'a str,
    meant: &'a str,
}

/// The fixes between what was pasted and what the field holds now that look
/// like a mishearing put right, as a JSON array of `{heard, meant}`.
///
/// # Safety
/// `pasted` and `edited` must be valid strings, `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_corrections(
    pasted: *const c_char,
    edited: *const c_char,
    error: *mut *mut c_char,
) -> *mut c_char {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let pasted = unsafe { from_c(pasted) }?.unwrap_or_default();
        // SAFETY: guaranteed by this function's contract.
        let edited = unsafe { from_c(edited) }?.unwrap_or_default();
        let fixes = learn::corrections(pasted, edited);
        let fixes: Vec<Fix> = fixes.iter().map(|(heard, meant)| Fix { heard, meant }).collect();
        Ok(serde_json::to_string(&fixes).expect("fixes serialize"))
    })
    .map_or(ptr::null_mut(), |json| to_c(&json))
}

/// Counts one more sighting of a fix. `app` may be null. `real_word` says the
/// heard word is a real word, which limits where the rule applies.
///
/// # Safety
/// `heard` and `meant` must be valid strings, `app` null or a valid string, and
/// `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_rule_record(
    heard: *const c_char,
    meant: *const c_char,
    app: *const c_char,
    real_word: bool,
    error: *mut *mut c_char,
) -> bool {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let heard = unsafe { from_c(heard) }?.unwrap_or_default();
        // SAFETY: guaranteed by this function's contract.
        let meant = unsafe { from_c(meant) }?.unwrap_or_default();
        // SAFETY: guaranteed by this function's contract.
        let app = unsafe { from_c(app) }?;
        Rules::open_default()?.record(heard, meant, app, real_word)
    })
    .is_some()
}

#[derive(Serialize)]
struct ListedRule<'a> {
    #[serde(flatten)]
    rule: &'a Rule,
    active: bool,
}

/// The learned rules as a JSON array of `{heard, meant, seen, app, real_word,
/// active}`.
///
/// # Safety
/// `error` must be null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_rules_json(error: *mut *mut c_char) -> *mut c_char {
    guarded(error, || {
        let rules = Rules::open_default()?;
        let listed: Vec<ListedRule> = rules
            .list()
            .iter()
            .map(|rule| ListedRule {
                rule,
                active: rule.active(),
            })
            .collect();
        Ok(serde_json::to_string(&listed).expect("rules serialize"))
    })
    .map_or(ptr::null_mut(), |json| to_c(&json))
}

/// Forgets a learned rule.
///
/// # Safety
/// `heard` and `meant` must be valid strings, `error` null or a valid out-pointer.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_rule_remove(heard: *const c_char, meant: *const c_char, error: *mut *mut c_char) -> bool {
    guarded(error, || {
        // SAFETY: guaranteed by this function's contract.
        let heard = unsafe { from_c(heard) }?.unwrap_or_default();
        // SAFETY: guaranteed by this function's contract.
        let meant = unsafe { from_c(meant) }?.unwrap_or_default();
        Rules::open_default()?.remove(heard, meant)
    })
    .is_some()
}

/// # Safety
/// `engine` must be null or come from [`sawt_engine_load`], and not be used after.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn sawt_engine_free(engine: *mut SawtEngine) {
    if !engine.is_null() {
        // SAFETY: guaranteed by this function's contract.
        drop(unsafe { Box::from_raw(engine) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_voice_comparison_scores_words_but_never_an_empty_reference() {
        // SAFETY: static C strings valid for the call.
        unsafe {
            assert_eq!(sawt_word_errors(c"Hi, Sam!".as_ptr(), c"hi sam".as_ptr()), 0);
            assert_eq!(sawt_word_errors(c"Do not merge".as_ptr(), c"Do merge".as_ptr()), 1);
            assert_eq!(sawt_word_errors(c"…".as_ptr(), c"hello".as_ptr()), -1);
        }
    }

    #[test]
    fn errors_reach_the_out_pointer_and_panics_do_not_unwind_into_c() {
        let mut error: *mut c_char = ptr::null_mut();
        let result: Option<()> = guarded(&mut error, || Err(Error::Cancelled));
        assert_eq!(result, None);
        // SAFETY: `guarded` stored a string from `to_c`.
        let message = unsafe { CStr::from_ptr(error) }.to_str().unwrap().to_owned();
        assert_eq!(message, "cancelled");
        // SAFETY: returned by this library and not yet freed.
        unsafe { sawt_string_free(error) };

        let mut error: *mut c_char = ptr::null_mut();
        let result: Option<()> = guarded(&mut error, || panic!("boom"));
        assert_eq!(result, None);
        // SAFETY: `guarded` stored a string from `to_c`.
        let message = unsafe { CStr::from_ptr(error) }.to_str().unwrap().to_owned();
        assert_eq!(message, "internal error in the speech engine");
        // SAFETY: returned by this library and not yet freed.
        unsafe { sawt_string_free(error) };
    }

    #[test]
    fn interior_nuls_do_not_lose_the_transcript() {
        let text = to_c("a\0b");
        // SAFETY: `to_c` returned a valid string.
        let value = unsafe { CStr::from_ptr(text) }.to_str().unwrap().to_owned();
        assert_eq!(value, "ab");
        // SAFETY: returned by this library and not yet freed.
        unsafe { sawt_string_free(text) };
    }

    #[test]
    fn list_formatting_crosses_the_c_boundary_intact() {
        let spoken = CString::new("نقاط، حليب، بيض").unwrap();
        // SAFETY: `spoken` is a valid string and the error slot may be null.
        let text = unsafe { sawt_format_lists(spoken.as_ptr(), ptr::null_mut()) };
        assert!(!text.is_null());
        // SAFETY: returned non-null by this library.
        let value = unsafe { CStr::from_ptr(text) }.to_str().unwrap().to_owned();
        assert_eq!(value, "- حليب\n- بيض");
        // SAFETY: returned by this library and not yet freed.
        unsafe { sawt_string_free(text) };
    }

    #[test]
    fn spoken_edits_cross_the_c_boundary_intact() {
        let spoken = CString::new("Meet at 3 pm. No wait. 4 pm. New line. Thanks").unwrap();
        // SAFETY: `spoken` is a valid string and the error slot may be null.
        let text = unsafe { sawt_apply_edits(spoken.as_ptr(), ptr::null_mut()) };
        assert!(!text.is_null());
        // SAFETY: returned non-null by this library.
        let value = unsafe { CStr::from_ptr(text) }.to_str().unwrap().to_owned();
        assert_eq!(value, "Meet at 4 pm.\nThanks");
        // SAFETY: returned by this library and not yet freed.
        unsafe { sawt_string_free(text) };
    }

    #[test]
    fn review_uses_only_checked_spans_and_rejects_free_form_output() {
        let draft = c"Fix the cash. Do not deploy.";
        let review = |json: &CStr| {
            // SAFETY: all arguments are valid C strings for the call.
            unsafe { sawt_review(draft.as_ptr(), draft.as_ptr(), c"cache".as_ptr(), json.as_ptr()) }
        };
        assert!(review(c"Deploy now.").is_null());
        let text = review(cr#"{"edits":[{"from":"cash","to":"cache"},{"from":"not","to":"now"}]}"#);
        assert!(!text.is_null());
        // SAFETY: returned non-null by this library, freed after the copy.
        let value = unsafe { CStr::from_ptr(text).to_owned() };
        unsafe { sawt_string_free(text) };
        assert_eq!(value.as_c_str(), c"Fix the cache. Do not deploy.");
    }

    #[test]
    fn the_listing_flattens_models_and_hides_the_silence_model() {
        let mut error: *mut c_char = ptr::null_mut();
        // SAFETY: `error` is a valid out-pointer.
        let json = unsafe { sawt_catalog_json(&mut error) };
        assert!(!json.is_null());
        // SAFETY: returned non-null by this library.
        let text = unsafe { CStr::from_ptr(json) }.to_str().unwrap().to_owned();
        // SAFETY: returned by this library and not yet freed.
        unsafe { sawt_string_free(json) };
        let value: serde_json::Value = serde_json::from_str(&text).unwrap();
        let models = value["models"].as_array().unwrap();
        assert!(
            models
                .iter()
                .any(|model| model["id"] == "parakeet-ultra" && model["installed"].is_boolean())
        );
        assert!(models.iter().all(|model| model["role"] == "transcribe"));
    }
}
