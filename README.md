<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/brand/sawt-mark-dark.svg">
  <img src="assets/brand/sawt-mark.svg" width="64" alt="sawt logo: the Arabic letter Sād">
</picture>

# sawt

Local voice dictation for macOS. Hold Option, speak, release, and the text lands in the app you are using.

- Your voice stays on your Mac. The only network use is downloading models, each checked against a pinned SHA-256.
- Choose from seven speech models, including ones for Arabic and other languages. Switch at any time.
- Works in any app that accepts paste.

Windows and Linux are planned. See [PLAN.md](PLAN.md).

## Install

Needs a Mac with Apple silicon (M1 or later) and macOS 14 or later.

1. Download `Sawt-<version>.zip` from [Releases](https://github.com/ahmedragab20/sawt/releases) and open it.
2. Drag `Sawt.app` into Applications.
3. Open it. macOS says it can't check the app for malware, because sawt isn't notarized by Apple yet. Click **Done**.
4. Open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to the sawt message.
   Confirm with your password.

Instead of steps 3 and 4, you can run `xattr -dr com.apple.quarantine /Applications/Sawt.app` once.

Each release is signed with the same certificate, so a new version keeps your microphone and Accessibility grants. To
check a download, compare `shasum -a 256 Sawt-<version>.zip` with the `.sha256` file next to it on the release page.

## Build

Building needs the Xcode Command Line Tools with the macOS 26 SDK, Rust, and CMake. Full Xcode isn't needed. The app
itself runs on macOS 14 or later.

```sh
make run        # builds build/Sawt.app and opens it
make install    # copies it to /Applications
make release    # packs build/Sawt-<version>.zip and its SHA-256
```

macOS forgets the Accessibility grant when an ad-hoc signature changes, so sign with a stable local identity if you
rebuild often. Set `CODESIGN_IDENTITY`, or create a code-signing certificate named `sawt-dev` or `roto-dev` in Keychain
Access. Run `make bundle` on an unlocked Mac: with a local identity, `codesign` hung on a locked one.

If Option does nothing while sawt's Accessibility switch is on, that switch belongs to an earlier build, and turning it
off and on doesn't update it. Run `tccutil reset Accessibility dev.sawt.app`, open sawt, and allow it again.

## Use

1. Open sawt. A waveform icon appears in the menu bar.
2. Allow the microphone and Accessibility when asked.
3. Pick a model in **Manage Models…** if you don't have one yet. The first download also fetches the silence model.
4. Click into any text field, hold Option, speak, and release.

A quick tap of Option does nothing, and shortcuts such as ⌥← keep working: the microphone turns on only once you've held
Option for a moment, when the water appears, so start speaking then. Press another key during a hold to cancel it.

Water on the glass near the bottom of the screen shows what's happening. It moves with your voice while you hold Option,
gathers into a bead while the text is worked out, and runs down the glass when it's done. Like a drop on a window, it has
no colour of its own and bends what's behind it, other apps included, with no Screen Recording permission. It relies on
private system layers, so a macOS without them gets frost, which blurs what's behind it but can't bend it. Reduce
Transparency gets frost too, the next time sawt starts, and Reduce Motion holds the water still.

You also hear each moment as a drop of water: one when the microphone turns on, a smaller droplet when it closes, a
drop and a lighter rebound when the text lands, a slow, low one for a cancel or silence, and three falling drops when
something's wrong. With a finger
resting on a Force Touch trackpad, you feel each one as well. sawt never records its own sounds. Turn off **Sound
Effects** or **Haptic Feedback** in the menu to stop either.

sawt starts on the text while you are still holding Option: each time you pause, it transcribes what you have said so
far, so little is left to do when you let go. The text is the same either way. A model you haven't used for five
minutes gives part of its memory back and loads again, in a fraction of a second, with your next hold.

A cancelled download keeps what it fetched. **Manage Models…** shows how much, with **Resume** to continue from there and
**Discard** to delete it.

## Spoken lists

Say a heading, then pause briefly between items. The pause makes the model write a comma or period, which is how sawt
finds them.

| Say | Pastes |
| --- | --- |
| "To-do list. Call Sarah. Send the report." | `- [ ] Call Sarah`, then `- [ ] Send the report` |
| "Bullet points, milk, eggs, bread." | `- Milk`, `- Eggs`, `- Bread` |
| "Numbered list. Wake up early. Go for a run." | `1. Wake up early`, `2. Go for a run` |
| "First, call Sarah. Second, send the report." | `1. Call Sarah`, `2. Send the report` |
| "Number one, eggs. Number two, milk." | `1. Eggs`, `2. Milk` |

Other headings: "checklist", "task list", "shopping list", "grocery list", "ordered list". "Step one… step two…" works
like "number one", and "Here is my to-do list." stays as a line above the list. The Arabic cues are قائمة مهام, نقاط,
قائمة مرقمة, أولاً… ثانياً, and رقم واحد… رقم اثنين.

The rules go only by these cues, so "I need milk, eggs, and bread" stays a sentence. Everything after a heading becomes
part of the list. Two markers in order make a list even in ordinary speech, so an argument that goes "First, … Second, …"
comes out numbered. Turn off **Format Spoken Lists** in the menu if that gets in your way.

Lists are pasted as plain text, so they work in any app. Apps that read Markdown show them as real lists; others show
the characters as written.

## Screen context and learning

sawt reads the text field you're dictating into, so names on screen come out right. With `useState` or `PLAN.md` in
the field, "use state" and "plan dot md" paste as `useState` and `PLAN.md`. A word is only ever swapped for a term
that is on screen. This works with every model, after it has run; Whisper and Qwen3-ASR also get the terms before
they transcribe. Turn off **Use Screen Context** in the menu to stop it.

Terminals and some other apps share no text. **Read Screen Text** reads their window with on-device text recognition
instead, only when the app shares none. It is off until you turn it on, and needs Screen Recording, which macOS asks
for then.

When you fix a word sawt got wrong, such as "salt" to "sawt", **Learn From Corrections** notices the next time you
dictate or switch apps. After the same fix twice, sawt writes it your way. A fix to a real word, such as "salt", only
applies in the app you made it in, or when its term is on screen. **Learned Words** lists what it has learned; choose
one to forget it.

Nothing read from the screen is stored. The only thing kept is the learned word pairs, in
`~/Library/Application Support/sawt/rules.json`.

## Spoken edits

Correct yourself out loud and sawt pastes only what you meant. These cues work in English.

| Say | Pastes |
| --- | --- |
| "Let's meet at 3 PM, no wait, 4 PM." | `Let's meet at 4 PM.` |
| "Forward the invoice to Sarah, sorry, I mean Sam." | `Forward the invoice to Sam.` |
| "I need 3 apples, no wait, 5." | `I need 5 apples.` |
| "Tell Sarah to bring the cake, no wait, Sam." | `Tell Sam to bring the cake.` |
| "Let's meet on Tuesday, actually Wednesday." | `Let's meet on Wednesday.` |
| "Order 3 pizzas, make that 4." | `Order 4 pizzas.` |
| "The budget is 500 dollars. Scratch that. The budget is 700 dollars." | `The budget is $700.` |
| "I think, um, we should, uh, ship it on Friday." | `I think we should ship it on Friday.` |
| "Hi Sam, new paragraph. Thanks for the report. New line. See you soon." | `Hi Sam,`, a blank line, `Thanks for the report.`, `See you soon.` |

Other cues: "wait, no", "actually no", "no, sorry", "or rather", "correction", and "strike that". A plain "No,"
corrects only a short repeat of what came before, as in "Send it to John. No, to Jane.", so "We could go on Monday. No,
Tuesday is better." pastes as said. A corrected number, day, month, or name replaces the one it corrects wherever it
stands. "I mean", "actually", and "make that" are soft cues, because people also say them in passing: they only swap a
number, day, month, or name for another, so "Ask Sam for the numbers. Actually, never mind." pastes as said. "Scratch
that" takes back the last sentence, or the last item in a list said with commas. A stammered "I I" or "the the" becomes
one word.

Each cue needs a pause after it, so "Please, no, wait for me", "I mean it", and "a new line of products" paste as said.
"Delete that" is never a cue, because it is also an ordinary instruction: "Select the old logo. Delete that." Edits run
before lists, so "Shopping list, milk, eggs, no wait, bread." pastes `- Milk` and `- Bread`. Turn off **Apply Spoken
Edits** in the menu to paste exactly what the model heard.

`make test-real` proves this on speech: three macOS voices (American, British, and Australian) say each example to a
file, each downloaded Parakeet model (Ultra and Unified English) transcribes it, and the test checks what would be
pasted. The two write the same speech with different punctuation, so both are checked. It also checks that 22 lines of
ordinary speech that only sound like cues paste unchanged.

## Command line

```sh
cd core
cargo run --release --bin sawt -- models
cargo run --release --bin sawt -- models pull parakeet-ultra
cargo run --release --bin sawt -- transcribe clip.wav --language en
cargo run --release --bin sawt -- eval clips.jsonl --model parakeet-ultra --model whisper-large-v3-turbo
```

`transcribe` takes 16 kHz mono WAV. `eval` scores models on your own recordings, with one JSON object per line:

```json
{"audio": "clips/one.wav", "text": "what you said", "language": "en", "terms": ["names to check"]}
```

## Test

```sh
make test       # unit tests
make test-real  # runs a real model on spoken examples; needs parakeet-ultra downloaded, takes about 2 minutes
```

Set `SAWT_HOME=<folder>` to use another data folder, which keeps tests away from your installed models. Set
`SAWT_ENGINE_LOGS=1` to see the engine's logs from the `sawt` command.

`build/Sawt.app/Contents/MacOS/Sawt --transcribe-file clip.wav` runs the app's own binary on a 16 kHz mono WAV, with no
microphone or permissions.

`log show --last 10m --predicate 'subsystem == "dev.sawt.app"'` shows how long the microphone took to turn on and how
long each dictation took from letting go to the text. Only times are logged, never what was said.

`build/Sawt.app/Contents/MacOS/Sawt --water-demo` plays the water's states over whatever is on screen, with their
sounds and haptics, for about 17 seconds, with no microphone or model. Add `plain` to see the frost.

## How it's built

A Rust core in `core/` handles the catalog, downloads, silence trimming, and transcription through
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp). The app in `Sources/` is Swift and links the core
through a small C API. The model list lives in `catalog/models.json`.

Inspired by [Hex](https://anoma.ly/hex/).

## License

sawt is [MIT](LICENSE). The speech models aren't part of sawt: each is downloaded from Hugging Face under its own
license, which you should read before relying on it. Parakeet Unified English uses the NVIDIA Open Model License.
