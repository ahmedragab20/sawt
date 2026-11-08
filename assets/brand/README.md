# sawt brand

## The mark

The Arabic letter ص (Sād), the first letter of صوت, "voice". Two strokes: a loop at the top right and a bowl that drops from it and curls up on the left.

- **Never add a dot above it.** A dot makes it ض, a different letter.
- Keep clear space of at least the loop's height around it.
- Source: `sawt-mark.svg` (ink `#101619`) and `sawt-mark-dark.svg` (`#F3F5F4`). 120 × 120 canvas, stroke 13. Menu bar and icon sizes of 32 pt and below use stroke 14.
- The geometry is also in `Sources/SawtKit/SadMark.swift`. Change both together.

## Menu bar

An 18 × 18 pt template image. Water fills the loop to show state:

| State | Water |
| --- | --- |
| Ready | empty |
| Transcribing, loading | half |
| Listening | full |

Failures keep the system warning triangle. The menu opens on the same image beside the state, in two lines: what sawt
is doing, then what to do about it.

## Colour

| Name | Hex |
| --- | --- |
| Ink | `#101619` |
| Teal | `#0E6B72` |
| Rain | `#A9CDD0` |
| Pane | `#F3F5F4` |

App icon: **dusk** body gradient top to bottom `#0B2A45`, `#14566B` at 55%, `#2F8C8F`. **Fog** over it, top to bottom `#F2F6F7` to `#CCDAE0`, wiped away where the mark is, as if drawn with a finger on a fogged window.

- The body has Apple's continuous corners, not circular ones.
- The wipe's edge is clean, softened by 0.18 canvas units (0.25 at 32 pt and below).
- Above 32 pt, the wiped channel is shaded darker under its top edge and lit along its bottom one, so it reads as cut
  into the fog, and the drip carries a glint.
- From 64 px, the body's edge catches light along the top and a little shade along the bottom.

## Feel and sound

Each kind of moment has its cue: taps on a Force Touch trackpad, felt while a finger rests on it, and drops of water
you hear, each landing with its tap. Each cue can be told apart without looking. Every sound is a drip: a soft tone
whose pitch rises as it fades, the "bloop" of a drop falling into still water, with smaller drops sounding higher. The
drops are calm: eased in over 5 ms, quiet (peaks below −16 dBFS), and rising at most 0.7 octaves over 40 ms or more,
so they bloop rather than chirp. Source: `Sources/SawtKit/Cues.swift` and `CueSound.swift`.

| Cue | Taps | Sound | When |
| --- | --- | --- | --- |
| Start | one firm click | one short drop | the microphone turns on |
| Step | one light tick | a smaller, higher, quieter droplet | the key is let go; a download starts checking |
| Success | a tick, then a firm click | a drop, then the lighter one it throws up | text pastes; a model you chose is ready; a download finishes |
| Notice | one soft tap | one slow, low drop | a hold is cancelled; nothing was heard; a download stops; a model is deleted |
| Failure | three quick taps | three drops, each lower | anything the glass shows as an error; a download or delete fails |

- Beats stay at least 80 ms apart, and the last one comes within 200 ms.
- A new cue cuts off what's left of the last one.
- The sounds are sine waves made when the app starts, so no audio files ship.
- sawt never records its own sounds. The microphone records silence while one can be heard. The step's sound waits
  until the microphone closes, 0.2 s after the key is let go, so the last word is still recorded.
- The model loaded when sawt opens makes no cue, since nobody asked for it.
- **Haptic Feedback** and **Sound Effects** in the menu turn each half off.

## Type

- Wordmark: Reem Kufi 500, for "sawt" and "صوت".
- Body: Readex Pro.
- Taglines: "Your voice, written." and "صوتك، مكتوب."

## Regenerate the icon

```sh
make icon
```

Writes `AppIcon.icns` and `icon-512.png` here. `make bundle` copies the `.icns` into the app.
