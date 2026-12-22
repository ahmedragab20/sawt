<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/brand/sawt-mark-dark.svg">
  <img src="assets/brand/sawt-mark.svg" width="64" alt="sawt logo: the Arabic letter Sād">
</picture>

# sawt

Local voice dictation for macOS. Hold Option, speak, release, and the text lands in the app you are using.

- Your voice stays on your Mac. The only network use is downloading models, each checked against a pinned SHA-256.
- Choose from nine speech models, compare them on your own voice, and switch at any time.
- Check names and spellings against the current window. An optional second pass uses Apple Intelligence on this Mac.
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
recognition. The normal editing pass also checks the entire hold for restarts before fitting nearby spellings.
Turn off **Apply Spoken Edits** to request verbatim speech. Other settings such as list formatting still apply.

Choose **Compare My Voice…** from the menu or **Manage Models…**. Click **Record a sample**, say a short
message naturally, then click **Stop and compare**. Recording stops after 20 seconds. Leaving the window during
recording discards the sample. Nothing is pasted. The models run one at a time on the same in-memory audio.
Type your intended wording to count word errors and choose **Use** to switch. Try a few different messages.
The reference is only used for scoring in this comparison. A single take excludes app and spelling corrections,
screen context, extra AI review, model loading time and paste time. Close the window to clear the unsaved comparison.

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
before and after app and spelling corrections, review differences, and check median processing time. These samples
can include words Sawt has learned, so use fresh recordings too when judging accuracy. Expand **Saved samples**
to delete individual recordings and references. Saved samples last until deleted. Remove learned word
pairs separately under **Learned Words**.

### Review before pasting

With **Use Screen Context** on, sawt checks nearby wording and visible spellings before pasting. For example,
when "cache" is on screen, it can repair "cash invalidation" and leave "paid in cash" alone. It also checks
spacing at the cursor. These checks run by default using context that arrives during recording and transcription.
Slow window reads can miss a spelling, but they don't hold up transcription. Live Words also uses the
context available at each update. Sawt uses the surrounding phrase to distinguish "ask Claude Code to
review this" from "deploy our cloud code." When the wording is ambiguous, the active app or a visible
tool name can help.

**Extra AI Review (Slower)** under **Writing** is off by default. On supported Macs running macOS 26 or later, it gives Apple
Intelligence up to two extra seconds to check English dictation on this Mac. The model suggests short edits.
Sawt checks them against the draft, original wording and context. It rejects ambiguous edits, changed digits,
negations and unsupported rewrites. It can still miss or misinterpret a word. The menu shows the last review
outcome. If the model is unavailable, fails or runs out of time, sawt keeps the draft.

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
comes out numbered. Turn off **Format Spoken Lists** in **Writing** if that gets in your way.

Lists are pasted as plain text, so they work in any app. Apps that read Markdown show them as real lists; others show
the characters as written.

## Screen context and learning

The **Context & Learning** submenu holds these controls. With **Use Screen Context** on, sawt reads the focused
window title and the text around the cursor, keeping selected text separate. When a draft
is short it also looks for visible text in the same window through Accessibility, such as the discussion above
a reply box. With `useState`, `getUserById` or `PLAN.md` in view, "use state", "get user by ID" and "plan dot md"
can take those spellings. This works with every speech model. A visible name can also resolve a split spelling
when all the letters match and the separate words aren't also on screen.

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
dictate or switch apps. After the same fix twice, sawt writes it your way. A fix to a real word, such as "salt", only
applies in the app you made it in, or when its term is on screen. **Learned Words** lists what it has learned.
Choose a word to forget it.

Sawt discards screen context. It keeps learned word pairs in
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
| "Please change the, um, change the default branch to main." | `Please change the default branch to main.` |
| "I want you to… I want you to review the implementation." | `I want you to review the implementation.` |
| "Set the timeout to five. Actually, fifteen seconds." | `Set the timeout to 15 seconds.` |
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
Edits** in **Writing** to keep the spoken cues. The other formatting and review settings still apply.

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
cargo run --release --bin sawt -- eval clips.jsonl --dictation --model parakeet-unified-en --model cohere-transcribe-2.0-nano --model cohere-transcribe-2.0
```

`transcribe` takes 16 kHz mono WAV. `eval` scores models on your own recordings, with one JSON object per line:

```json
{"audio": "clips/one.wav", "text": "what you said", "language": "en", "terms": ["names to check"]}
```

By default, score the raw transcript against what you said. With `--dictation`, use the intended finished wording
as `text`. This mode includes the model's clean style where available, spoken edits and lists. You can supply a
`screen` string per clip to test contextual corrections. Omit `--model` to compare all installed models.
Each row reports word error rate, term recall, speed, median and 95th percentile processing time. File reading,
model loading, previews and paste are excluded. `transcribe` also accepts `--dictation`.

## Test

```sh
make test       # unit tests
make test-real  # runs a real model on spoken examples; needs parakeet-ultra downloaded, takes about 2 minutes
```

Set `SAWT_HOME=<folder>` to use another data folder, which keeps tests away from your installed models. Set
`SAWT_ENGINE_LOGS=1` to see the engine's logs from the `sawt` command.

`build/Sawt.app/Contents/MacOS/Sawt --transcribe-file clip.wav` runs the app's own binary on a 16 kHz mono WAV, with no
microphone or permissions.

To replay a recognition error with your own example, pass one JSON object per line to the built app. The command
prints the draft, final text, review outcome and elapsed milliseconds. It uses your learned rules and only the
context you supply. It follows the app's extra review setting. Add `"extraReview":true` or `"extraReview":false`
to compare modes without changing the setting. It never touches the microphone, other windows or clipboard.

```sh
echo '{"text":"Fix the cash invalidation bug.","screen":"The Redis cache is stale."}' | build/Sawt.app/Contents/MacOS/Sawt --review
```

`log show --last 10m --predicate 'subsystem == "dev.sawt.app"'` shows how long the microphone took to turn on and how
long each dictation took from letting go to the text. Diagnostics include timing, counts and review status. They
exclude dictation and screen contents.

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
