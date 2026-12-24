<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/brand/sawt-mark-dark.svg">
  <img src="assets/brand/sawt-mark.svg" width="64" alt="sawt logo: the Arabic letter Sād">
</picture>

# sawt

Local voice dictation for macOS. Hold Option, speak, release, and the text lands in the app you are using.

- Your voice stays on your Mac. The only network use is downloading models, each checked against a pinned SHA-256.
- Choose from nine speech models, compare them on your own voice, and switch at any time.
- A small model on this Mac turns what you said into what you meant: slips go, corrections are made, names are written
  as they are on screen.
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

The model that finishes the text isn't in the repository. Put it at `models/thinker.gguf` before you build. Without it,
the app pastes what was heard and says so in its menu.

macOS forgets the Accessibility grant when an ad-hoc signature changes, so sign with a stable local identity if you
rebuild often. Set `CODESIGN_IDENTITY`, or create a code-signing certificate named `sawt-dev` or `roto-dev` in Keychain
Access. Run `make bundle` on an unlocked Mac: with a local identity, `codesign` hung on a locked one.

If Option does nothing while sawt's Accessibility switch is on, that switch belongs to an earlier build, and turning it
off and on doesn't update it. Run `tccutil reset Accessibility dev.sawt.app`, open sawt, and allow it again.

## Use

1. Open sawt. Look for the ص mark in the menu bar.
2. Allow the microphone and Accessibility when asked.
3. Pick a model in **Manage Models…** if you don't have one yet. The first download also fetches the silence model.
4. Click into any text field, hold Option, speak, and release.

A quick tap of Option does nothing. Pressing it gets the microphone ready, and only a 160 ms hold turns it on. Start
speaking when the water appears. Pressing another key cancels a hold, so shortcuts such as ⌥← still work.

**Live Words** is on by default. The water near the bottom of the screen moves with your voice.
Up to five words appear in the centre, with the newest in focus. Your local speech model updates the
line in short bursts, so guesses can change. Release Option to finish the full recording and paste once.
The water gathers into a bead while sawt finishes, then runs down the glass.

Choose **Preview Live Words** from the menu for a silent example without using the microphone. Turn off
**Live Words** to keep just the moving water. The glass bends what's behind it without Screen Recording
permission. On systems without the private glass layers, or with Reduce Transparency on at launch, sawt
uses frost. Reduce Motion holds the water still and shows each update at once.

You also hear each moment as a drop of water: one when the microphone turns on, a smaller droplet when it closes, a
drop and a lighter rebound when the text lands, a slow, low one for a cancel or silence, and three falling drops when
something's wrong. With a finger resting on a Force Touch trackpad, you feel each one as well. The microphone stays
live through the start sound so you can speak as soon as the water appears. Turn off **Sound Effects** or
**Haptic Feedback** under **Feedback** to stop either.

Sawt prepares the final transcript during pauses and works through completed sections of long recordings
while you speak, even with **Live Words** off. It reuses only matching audio with the same recognition
settings. The model normally unloads after five idle minutes, or sooner if macOS needs memory. Your next hold reloads it.

A cancelled download keeps what it fetched. **Manage Models…** shows how much, with **Resume** to continue from there and
**Discard** to delete it.

### Choosing a speech model

**Cohere Transcribe 2 Nano** (528 MB) and **Cohere Transcribe 2** (2.35 GB) offer automatic language detection
and a clean transcript mode. With **Apply Spoken Edits** enabled, they try to remove hesitations during speech
recognition. Turn off **Apply Spoken Edits** to request verbatim speech.

Choose **Compare My Voice…** from the menu or **Manage Models…**. Click **Record a sample**, say a short
message naturally, then click **Stop and compare**. Recording stops after 20 seconds. Leaving the window during
recording discards the sample. Nothing is pasted. The models run one at a time on the same in-memory audio.
Type your intended wording to count word errors and choose **Use** to switch. Try a few different messages.
The reference is only used for scoring in this comparison. Model loading, paste time and the text on screen don't count.
Close the window to clear the unsaved comparison.

### Learning from your sessions

**Context & Learning → Learn From Sessions** is on by default. Sawt counts successful dictations by
local hour and keeps the last three short recordings (up to 20 seconds each) in memory for five minutes.
After three short dictations within five minutes in your busiest hour, the model can stay warm for ten
idle minutes. It still unloads under memory pressure. Turning the setting off clears recent clips and
hourly counts. **Learn From Corrections** is a separate setting.

In **Compare My Voice…**, choose a recent dictation or record a sample. Correct **Intended wording**
and press **Save sample on this Mac**. This keeps the audio, confirmed wording and source app ID
when available in `~/Library/Application Support/sawt/VoiceSamples`. No screen context is saved.
For Rex terminal samples, saving a correction also counts toward the two sightings needed to learn
a word when **Learn From Corrections** is enabled. Ordinary editable fields already have a correction watcher.

**Replay all** runs each installed model over the same saved recordings, up to 50. Compare word errors
with and without what sawt has learned from you, look at the differences, and check median processing time. These samples
can include words Sawt has learned, so use fresh recordings too when judging accuracy. Expand **Saved samples**
to delete individual recordings and references. Saved samples last until deleted. Remove learned word
pairs separately under **Learned Words**.

### From what you said to what you meant

A small model inside the app reads each dictation before it's pasted, the way a person would. It leaves out
hesitations and false starts, makes the corrections you say, ends sentences where they end, shapes lines and lists,
and writes names the way they are on screen. There are no commands to learn: it goes by meaning, so the same words
can be a correction in one sentence and stay in the next.

| Say | Pastes |
| --- | --- |
| "Um, can you, can you send me the the report by Friday?" | Can you send me the report by Friday? |
| "Let's meet on Tuesday, no wait, Wednesday at 10." | Let's meet on Wednesday at 10. |
| "There was no wait at the clinic today." | There was no wait at the clinic today. |
| "First, book the flights. Second, call the hotel." | 1. Book the flights<br>2. Call the hotel |
| "Update plan dot md with what we decided.", with `PLAN.md` on screen | Update PLAN.md with what we decided. |
| "Nos vemos el lunes, no, perdón, el martes." | Nos vemos el martes. |

It learned from examples in 17 languages: English, Arabic, German, French, Spanish, Italian, Portuguese, Dutch, Polish,
Greek, Russian, Turkish, Swedish, Romanian, Indonesian, Vietnamese and Korean. English and Arabic got the most. Text in
scripts without spaces between words, such as Chinese or Japanese, is pasted as it was heard.

It only acts when it's sure, and otherwise leaves your words alone. It can still get one wrong. **Copy Original
Transcript** in the menu gives you what the speech model heard. Turn off **Apply Spoken Edits** in **Writing** to keep
every word you say, and **Format Spoken Lists** to keep lists as sentences.

Lists are pasted as plain text, so they work in any app. Apps that read Markdown show them as real lists; others show
the characters as written.

### If your text doesn't appear

Sawt checks the app, window, field and selection before pasting. It avoids known password fields.
In a read-only Rex terminal pane, incoming output can move the reported cursor without changing
where a paste goes. Sawt allows that movement if the same pane is focused and no text is selected.
With screen context enabled, Sawt can add a space between consecutive dictations in that pane.
It uses the ending of its own paste, never the scrollback, to decide on spacing. Typing, clicking,
switching apps or going 60 seconds between pastes clears that assumption.

If sawt pauses a paste, click the field where you want the words, then click **Insert** in the
**Dictation ready** notice. Or click **Copy** and press ⌘V yourself. The notice stays for 30 seconds.
The sawt menu also has **Insert Last Dictation**, **Copy Last Dictation** and, when needed,
**Earlier Unpasted Dictations**. Choose **Copy Original Transcript** for the model's own version
when it differs from the finished text.

Sawt keeps the latest result and any earlier unpasted results in memory, up to five total.
Each expires after five minutes. Only explicitly saved voice samples keep audio on disk. Screen captures are never saved.

## Screen context and learning

The **Context & Learning** submenu holds these controls. With **Use Screen Context** on, sawt reads the focused
window title and the text around the cursor, keeping selected text separate. When a draft
is short it also looks for visible text in the same window through Accessibility, such as the discussion above
a reply box. With `useState`, `getUserById`, `PLAN.md`, `@scope/pkg`, `std::collections::HashMap`, `--dry-run` or
`$DATABASE_URL` in view, spoken equivalents can take those spellings. This works with every speech model. Slow window
reads can miss a spelling, but they don't hold up transcription.

Whisper, Qwen3-ASR and Parakeet also receive vocabulary hints while listening. In a Rex terminal pane, Sawt reads
Homebrew command links in `/opt/homebrew/bin` and `/usr/local/bin` once per launch. If the window title
names a command, its package name can help recognition. In a pane with little context, Sawt can suggest
up to twelve package names whose commands abbreviate them. These hints stay in memory and never trigger
text replacements. Sawt never runs the commands or reads shell history files. Turn off **Use Screen Context**
to stop using window text and command links.

Terminals and some other apps share little text. **Read Screen Text** uses on-device text recognition on the focused
window when Accessibility has little context. It is off until you turn it on, and needs Screen Recording, which macOS asks
for then.

When you fix a word sawt got wrong, such as "salt" to "sawt", **Learn From Corrections** notices the next time you
dictate or switch apps. From then on it writes "sawt" where the sentence calls for it, and after the same fix twice, always.
A fix to a real word, such as "salt", only applies on its own in the app you made it in, or when its term is on screen.
Swapping one real word for another, such as "Thursday" for "Tuesday", teaches it nothing, since that's likelier a change
of plan. A name for one spelled almost the same, such as "Catherine" for "Katherine", still counts.
Names it puts right from your screen are remembered too, up to 300, so they come out right when they're no longer in view.
**Learned Words** lists both. Choose a word to forget it.

Sawt discards screen context. It keeps learned word pairs in `~/Library/Application Support/sawt/rules.json`, and the
names in `names.json` beside it.

## Command line

```sh
cd core
cargo run --release --bin sawt -- models
cargo run --release --bin sawt -- models pull parakeet-ultra
cargo run --release --bin sawt -- transcribe clip.wav --language en
cargo run --release --bin sawt -- eval clips.jsonl --model parakeet-ultra --model whisper-large-v3-turbo
cargo run --release --bin sawt -- eval clips.jsonl --thinker ../models/thinker.gguf --model cohere-transcribe-2.0-nano --model cohere-transcribe-2.0
echo '{"text":"Update plan dot md with what we decided.","screen":"PLAN.md"}' | cargo run --release --bin sawt -- edit --thinker ../models/thinker.gguf
```

`transcribe` takes 16 kHz mono WAV. `eval` scores models on your own recordings, with one JSON object per line:

```json
{"audio": "clips/one.wav", "text": "what you said", "language": "en", "terms": ["names to check"]}
```

By default, score the raw transcript against what you said. With `--thinker`, the text is finished as in the app, so use
the intended wording as `text`. You can supply a `screen` string per clip to test names on screen. Omit `--model` to
compare all installed models. Each row reports word error rate, term recall, speed, median and 95th percentile
processing time. File reading, model loading, previews and paste are excluded. `transcribe` also accepts `--thinker`.

`edit` finishes text without any audio. It reads one JSON object per line, with the `text` as it was heard and, if you
like, `screen`, `app`, `edits`, `lists` and `personal`, and prints the finished text and how long it took. It uses what
sawt has learned from you unless `personal` is `false`.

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
long each dictation took from letting go to the text. Diagnostics include timing and counts. They exclude dictation and
screen contents.

`build/Sawt.app/Contents/MacOS/Sawt --water-demo` shows sample words, transcription and notices on screen
with sounds and haptics for about 13 seconds, without using a microphone or model. Add `plain` to see the frost
or `words` for just the silent Live Words example.

## How it's built

A Rust core in `core/` handles the catalog, downloads, silence trimming, and transcription through
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp). The app in `Sources/` is Swift and links the core
through a small C API. The model list lives in `catalog/models.json`.

Inspired by [Hex](https://anoma.ly/hex/).

## License

sawt is [MIT](LICENSE). The speech models aren't part of sawt: each is downloaded from Hugging Face under its own
license, which you should read before relying on it. Parakeet Unified English uses the NVIDIA Open Model License.
