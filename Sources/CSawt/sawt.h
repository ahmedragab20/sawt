// The C API of the Rust core. Implemented in core/src/ffi.rs.
//
// Strings passed in are NUL-terminated UTF-8. Strings returned belong to the
// caller, who frees them with sawt_string_free. A failing call returns NULL or
// false and, when `error` is not NULL, stores a message there.

#ifndef SAWT_H
#define SAWT_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct SawtEngine SawtEngine;

// Phase is 0 while downloading and 1 while verifying. Return false to cancel.
typedef bool (*SawtProgress)(int32_t phase, uint64_t done, uint64_t total, void *context);

void sawt_string_free(char *text);
void sawt_disable_engine_logs(void);

// JSON: {default_model, models}, where each model also carries `installed` and
// `partial_bytes`, the size of an unfinished download.
char *sawt_catalog_json(char **error);

// These block; call them off the main thread.
bool sawt_model_install(const char *model_id, SawtProgress progress, void *context, char **error);
// Also deletes a partial download of the model.
bool sawt_model_remove(const char *model_id, char **error);
SawtEngine *sawt_engine_load(const char *model_id, char **error);

// Samples are 16 kHz mono floats. `language` may be NULL. The text is empty when
// the audio holds no speech. Use one engine from one thread at a time.
char *sawt_engine_transcribe(SawtEngine *engine, const float *samples, size_t count, const char *language, char **error);

// Transcribes ahead of time what is settled in a recording still being made, so
// sawt_engine_transcribe has less left to do when it ends. `samples` is the whole
// recording so far. The text comes out the same with or without this call. True if
// nothing is left to do unless more is said. During a pause, false means that the
// last word may not be over yet. Same thread as sawt_engine_transcribe.
bool sawt_engine_preview(SawtEngine *engine, const float *samples, size_t count, const char *language);
// Same inputs as a preview, but leave the growing last chunk alone.
void sawt_engine_checkpoint(SawtEngine *engine, const float *samples, size_t count, const char *language);

// Provisional words for display. `samples` is the whole recording so far. During
// a pause, NULL means that the last word may not be over yet. Free the result
// with sawt_string_free.
char *sawt_engine_caption(SawtEngine *engine, const float *samples, size_t count, const char *language, bool paused);
// After cancelling a hold, clear its cache on the transcription thread.
void sawt_engine_discard_previews(SawtEngine *engine);

// Ends the preview that is running and skips the ones waiting, until the next
// sawt_engine_transcribe. The one engine call that may come from any thread.
void sawt_engine_stop_previews(const SawtEngine *engine);
void sawt_engine_free(SawtEngine *engine);

// Select native disfluency removal on models with a clean transcript style.
// Same thread as sawt_engine_transcribe. Unsupported models ignore this.
void sawt_engine_set_clean(SawtEngine *engine, bool clean);

// Word edits ignoring punctuation and case, or -1 without a usable reference.
int32_t sawt_word_errors(const char *reference, const char *text);

// Tells a model that takes a vocabulary (Whisper, Qwen3-ASR) which terms to
// expect: a JSON array of strings, most useful first, or NULL for none. Other
// models ignore it. Same thread as sawt_engine_transcribe.
bool sawt_engine_takes_vocabulary(const SawtEngine *engine);
void sawt_engine_set_vocabulary(SawtEngine *engine, const char *terms_json);

// Makes the edits spoken in English text: corrections ("no wait"), "scratch
// that", fillers, and "new line". Other text comes back unchanged.
char *sawt_apply_edits(const char *text, char **error);

// Turns a dictated list into list text. Other text comes back unchanged.
char *sawt_format_lists(const char *text, char **error);

// Where a dictation lands, as JSON: {"screen": "text around it", "app": "bundle
// id"}, both optional. NULL means nothing is known.
//
// Terms a model should expect there, as a JSON array: what learned rules mean,
// then the terms on screen.
char *sawt_context_terms(const char *context_json, char **error);

// Applies learned rules, then puts terms on screen in place of words that
// sound like them. Other text comes back unchanged.
char *sawt_fit_context(const char *text, const char *context_json, char **error);

// Only accept grounded spelling edits to the draft. edits_json contains
// {"edits":[{"from":"cash","to":"cache"}]}. NULL means keep the draft.
char *sawt_review(const char *draft, const char *speech, const char *screen, const char *edits_json);

// The fixes between pasted text and what the field holds now that look like a
// mishearing put right, as a JSON array of {heard, meant}.
char *sawt_corrections(const char *pasted, const char *edited, char **error);

// Counts one more sighting of a fix. `app` may be NULL. `real_word` says the
// heard word is a real word, which limits where the rule applies.
bool sawt_rule_record(const char *heard, const char *meant, const char *app, bool real_word, char **error);

// The learned rules: a JSON array of {heard, meant, seen, app, real_word, active}.
char *sawt_rules_json(char **error);
bool sawt_rule_remove(const char *heard, const char *meant, char **error);

#endif
