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
void sawt_engine_free(SawtEngine *engine);

// Turns a dictated list into list text. Other text comes back unchanged.
char *sawt_format_lists(const char *text, char **error);

#endif
