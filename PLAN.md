# sawt

Local voice dictation. Hold a key, speak, release, and the text lands in the app you are using.
`sawt` is a working name (Arabic for "voice").

Status, 2026-11-09: phases 0 and 1 done. Phases 2, 2a, 2b, and 2c are built, and phase 2 transcribes from the app binary.
The hold-Option path still needs a hands-on test, because it needs microphone and Accessibility grants, and the water
still needs judging by eye. The same goes for what a hold now does around the model: transcribing ahead at each pause,
the shorter wait after release, and parking an unused model.

2026-11-15: phase 3a built. Screen context and learning from fixes pass their tests; both still need a hands-on test,
including whether Rex and other terminals share their text with Accessibility.

2026-12-19 update. English dictation checks coding prompts and everyday messages locally. Waiting for a second
model on every hold made dictation too slow, so that step is now optional. Retest the faster path with a real
microphone in the target apps.

## Requirements

- Local-only: speech never leaves the machine.
- Very accurate, and proven with measurements on your own voice.
- Download and switch between models.
- Native on macOS, native on Windows and Linux.
- Gets better with use, from your corrections and, if you opt in, your saved voice clips.

## Decisions

| Decision | Choice | Why |
| --- | --- | --- |
| Fork or build | Build fresh | Hex (MIT) carries meetings, OpenCode, and annotate features. Its window is custom-drawn (Rune), not AppKit, and it takes no outside PRs. |
| Engine | `transcribe.cpp` through the `transcribe-cpp` crate (0.6.0) | MIT. Metal, Vulkan, CUDA, ROCm, and CPU. |
| Model format | GGUF from Hugging Face | Pre-built for every supported model, and published with WER checks. |
| Shared code | Rust core with a C ABI | Same core on every OS. roto already uses this pattern (`native/fff-bridge`, `Sources/CFFFBridge`). |
| macOS shell | Swift, AppKit, SwiftUI, built with SwiftPM | Matches roto. Works without Xcode. |
| Windows shell | Rust tray app on Win32 APIs | Provisional, decided when that phase starts. |
| Linux shell | GTK4 tray app, X11 and Wayland portals | Provisional, decided when that phase starts. |
| Network | Model downloads only | Pinned revision, SHA-256 checked. No telemetry, no cloud rewriting, no account. |
| Water look | The app's own `CABackdropLayer`, `CASDFLayer`, and `glassBackground` filter, which are the private parts of `NSGlassEffectView`. A masked `NSVisualEffectView` as frost where they're missing or Reduce Transparency is on | Apple's clear glass greys and frosts what's behind it, so the app sets its own recipe. The window server does the bending, so there's no Screen Recording, and the app learns one brightness number. The Models window is one sheet of the same glass, with a veil a colour matrix works out per pixel, so it needs no number at all. Found by name at runtime, with no private symbols linked. Boards: https://claude.ai/artifact/AW5WgXyNUnZB7XB3q85TzG |

## Architecture

```
macOS shell (Swift)   Windows shell     Linux shell
  hotkey, mic, paste, menu bar, model window
        |                 |                |
        +------ C ABI ----+----------------+
                     |
              Rust core
              catalog and downloads (catalog/models.json)
              silence trimming (Silero VAD)
              transcription (transcribe-cpp)
              vocabulary and corrections
              validation of proposed spelling changes
              WER evaluation (shared CLI)
```

## Dictation review

Keep the current audio engine and model picker. Parakeet can recognize the audio quickly but has no vocabulary
input in this build. Even perfect recognition of "Jason" can turn into "JSON" if a screen match overrides the
speaker. The app needs an independent check after recognition, and a way to recover the original words.

1. Start opening the microphone after 160 ms of holding Option. Read the target app, window and focused field.
   Use bounded visible text when the field is short. Pixel recognition still requires explicit opt-in. Use the
   available context without waiting for a window scan after release.
2. Apply spoken corrections and learned words. Check proposed spellings against the immediate phrase and the
   screen. Preserve ordinary prose when technical names would change the meaning.
3. Only when **Extra AI Review (Slower)** is enabled, prepare Apple's
   [on-device system model](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel)
   during the hold. Accept only short edits that pass the Rust checks. A failed or late review leaves the
   draft intact. The two-second limit covers this optional step. In either mode, format lists, verify the
   destination and check spacing just before pasting. Keep the result and original in memory for five minutes.
4. For quality checks use `Sawt --review` to replay recognition errors with fixed context. Compare accurate names,
   accidental substitutions, missing words and time to insertion. The existing `sawt eval` measures the speech
   model alone and counts some good formatting, such as "dot M D" becoming ".md", as errors.

In a synthetic immediate-start check, muting the first 139 ms dropped the first word in 5 of 12 English clips.
Mixing the start sound into the same clips preserved all 12 Parakeet Unified transcripts. Both installed Parakeet
models returned empty text for the tone alone. This checks the mute decision. It cannot establish accuracy on
the user's microphone or replace recordings from the user.

## Accuracy

1. Pick the right model per language. See the table below.
2. Trim silence with Silero VAD. Whisper-style models invent text on silence.
3. Apply your vocabulary: engine hints where the model supports them, then corrections.
4. Measure. `sawt eval` scores each model on clips of your own voice, with word error rate and term recall.

Step 4 is what decides the default. Published benchmarks use clean, read speech, not a laptop mic.

Published error rates, all Q8 quantization. Only compare figures in the same column.

| Model | Size | LibriSpeech clean (en) | FLEURS en | FLEURS ar (Egyptian) |
| --- | --- | --- | --- | --- |
| Cohere Transcribe | 2.41 GB | 1.27% | not checked | not checked |
| Cohere Transcribe Arabic | 2.41 GB | 1.34% | 4.88% | 11.06% |
| [Cohere Transcribe 2](https://huggingface.co/handy-computer/cohere-transcribe-2.0-gguf) | 2.35 GB | 1.37% | not checked | not checked |
| [Cohere Transcribe 2 Nano](https://huggingface.co/handy-computer/cohere-transcribe-2.0-nano-gguf) | 0.53 GB | 1.59% | not checked | not checked |
| Parakeet Unified English | 0.73 GB | 1.60% (dataset unconfirmed) | n/a | n/a |
| Qwen3-ASR 1.7B | 2.19 GB | 1.62% | 3.23% | 14.91% |
| Parakeet Ultra | 0.74 GB | 1.80% | not checked | n/a |
| Whisper large-v3-turbo | 0.89 GB | 2.01% (dataset unconfirmed) | not checked | not checked |
| Parakeet Small | 0.14 GB | 2.43% | not checked | n/a |

Sources: transcribe.cpp model cards, and Hex's model catalog where marked unconfirmed.

Measured on this M1 Pro (16 GB, Metal, Q8), on clips from macOS `say`:

| Model | 6.1 s clip | 31.1 s clip | 11.1 s Arabic clip | WER on the 2 English clips |
| --- | --- | --- | --- | --- |
| Parakeet Ultra | 164 ms (37x) | 757 ms (41x) | n/a | 1.67% |
| Cohere Transcribe Arabic | 302 ms (20x) | 1561 ms (20x) | 548 ms (20x) | 1.67% |
| Whisper large-v3-turbo | 1030 ms (6x) | 2223 ms (14x) | 1114 ms (10x) | 2.50% |

- These show speed and that each model runs. They don't rank accuracy: synthetic speech and two clips can't do that.
- The one Arabic clip scored 29.41% on both models. That is one clip of a synthetic voice, so it decides nothing.
- Whisper dropped the first word and most punctuation of the long clip's first chunk.
- Peak footprint was 126 to 150 MB. It leaves out the mapped weights, which are file-backed and can be reclaimed.
- A model's first run after download or reboot takes seconds longer. The app prewarms, so dictation doesn't wait.
- While Option is held, the app transcribes ahead each time the speaker pauses, and reuses that text only for a chunk
  cut from the very same audio, so the result is identical. With a pause before release, a 6 s clip left 3 ms of work
  instead of 90 ms, and a 31 s clip 11 ms instead of 531 ms (Parakeet Ultra).
- After release the recording used to run on for a fixed 200 ms. Now, after a pause of 250 ms or more, it only waits
  for the audio the microphone had already heard. How long that is on a real microphone is logged, not yet measured.
- A model unused for 5 minutes is freed and loads again with the next hold. In a test harness that gave back 34 MB
  with Parakeet Unified and 52 MB with Ultra, about a quarter of the footprint, and loading again took about 65 ms.
  Over 160 reloads the footprint levelled off. The rest belongs to the engine's Metal state, which stays.
- Long speech is cut at the longest pause in the back half of a 25 s chunk. Cutting at the last pause before the limit
  ended a sentence early: "on your own voice. and switch between them".
- A chunk's length barely moves the footprint: 7 MB more after a 23 s chunk than after a 6 s one. So chunks stay long.
- Word timings were tried as a second sign of a pause and dropped: in 24 of 24 clips with a pause and no other cue,
  both Parakeet models already wrote a mark at the pause.

Known limits:

- The engine checks vocabulary and transcript style support when it loads a model.
- Cohere models use screen context after decoding. First-generation Cohere models need a language hint.
  Cohere Transcribe 2 and Nano support language detection and native clean transcripts.
- Upstream docs list Qwen3-ASR 1.7B at 30 languages. Hex's notes say 52. The catalog uses the 30.
- Parakeet Unified uses the NVIDIA Open Model License, so review it before distributing.

## Learning from your voice

`transcribe.cpp` only runs models, and GGUF weights never change in use. So improvement happens in three separate layers:

1. **Corrections.** Fix a pasted word in the field itself, and sawt compares the field with what it pasted at the next
   dictation or app switch, then counts the fix; seen twice, it becomes a rule (phase 3a). A History window would also
   cover apps that share no text. Works with every model, takes effect on the next dictation, and stores no audio.
   Real-word mistakes ("Hanks" for "Hex") can't be fixed by blind replacement, so those rules apply only in the app
   they were learned in, or when their term is on screen.
2. **Your voice dataset.** Off by default. When on, sawt keeps audio with its corrected text in a local folder you can
   delete at any time. `sawt eval` uses it to re-rank models on how you actually speak.
3. **Personal fine-tune.** Train on that dataset, convert to GGUF, and load it as a new catalog entry. Adopt it only if it
   beats the best stock model on clips held out of training. Training lives outside the app in an optional tool, so the
   app never depends on Python.

Layer 3 is proven only in part. Fine-tuned models do run in this engine: ivrit.ai Whisper cut Hebrew errors by 38%
compared with stock Whisper on the same test, using a community-scale dataset. Still unknown: training on a 16 GB M1 Pro,
how much of one person's audio is enough, and whether a Whisper fine-tune can beat Cohere's stock accuracy. Decide after
the spike in phase 6.

## Phases

| # | Phase | Done when | Status | Estimate |
| --- | --- | --- | --- | --- |
| 0 | Spike | `transcribe-cpp` builds without Xcode and transcribes on Metal. Speed recorded for this M1 Pro. | Done | |
| 1 | Rust core and CLI | `sawt models pull`, `sawt transcribe`, and `sawt eval` work. Tests pass. | Done | |
| 2 | macOS app | Hold Option in any app, speak, text pastes. Model window downloads and switches models. | Built, hands-on test pending | |
| 2a | Spoken lists | Spoken cues in English and Arabic paste as bullet, numbered, and to-do lists, as plain text in any app. | Built, hands-on test pending | |
| 2b | Water look | The pill is water that moves with your voice, the Models window is a sheet of glass with a pool of water under the model in use, and interrupted downloads offer Resume and Discard. | Built, judging by eye pending | |
| 2c | Spoken edits | English corrections ("no wait", "sorry, I mean", "scratch that"), fillers, stammers, and "new line" paste as meant, and speech that only sounds like a cue pastes unchanged, proven on Parakeet Ultra and Unified transcripts of three macOS voices. | Built, real-audio tests pass, hands-on test pending | |
| 3a | Screen context and learned fixes | Names in the focused field (or, opt-in, the window's recognized text) replace words that sound like them, Whisper and Qwen3-ASR get them as vocabulary, and a fix made twice to pasted text becomes a rule listed in the menu. | Built, tests pass, hands-on test pending | |
| 3b | On-device review | English drafts checked against nearby text, bounded fallback, destination check and transcript recovery. | Built, hands-on test pending | |
| 3 | Accuracy and learning | Recorded corpus of your voice, models ranked, default chosen, vocabulary added. Corrections become rules. Opt-in voice dataset works. | Not started | 2 days, plus 20 min recording |
| 4 | Linux | Core tests pass in a Linux container, shell works on a real desktop. | Not started | 2 to 3 days |
| 5 | Windows | Shell works on a real Windows PC. | Not started | 2 to 3 days |
| 6 | Personal fine-tune spike | One fine-tune trained, converted to GGUF, and scored on held-out clips of your voice. Go or no-go recorded. | Not started | 1 to 2 days of work, training time unmeasured |

## Risks

- The Linux and Windows desktop shells cannot be tested on this Mac.
- The water and the Models window's glass rely on private Core Animation layers and filter settings, looked up by name
  at runtime. A missing one falls back to frost, but an update that keeps the names and changes what they do could draw nothing. Only checked on
  macOS 27. It also keeps the app off the Mac App Store, which the event tap and Accessibility already do.
- The moving pool costs about 5% of one core on this M1 Pro while Option is held, plus about 7 points in the window
  server. Frost costs 30 to 35%, plus 12 to 14, because it redraws a mask every frame. Both stop once the water settles.
- Saved voice clips are sensitive data. Keep them opt-in, local, owner-only, and deletable.
- ggml aborts in a static destructor if a model is still loaded at exit. The app leaves with `_exit`, and the CLI frees
  its engine first; any new shell has to do one or the other.
