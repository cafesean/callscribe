# HyprVox

Formerly CallScribe. A small macOS menu bar app that records your calls and transcribes them on your Mac.

It captures the call app's audio inside macOS with a Core Audio process tap, before the audio
reaches your headphones, so it works with AirPods and other headsets. Your microphone is recorded
to a separate track. After the call, NVIDIA Parakeet Unified English 0.6B, run by
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) on the GPU, transcribes both tracks locally and merges them by time into a Markdown transcript with
two speakers: you and the other side. Nothing is uploaded anywhere.

## Why

Recording a call on a Mac usually means a virtual audio device (BlackHole, an aggregate device)
and hoping the recorder reads the right channels. With headphones, a room mic hears nothing from
the other side. macOS 14.4 added process taps: an app can read another app's audio output
directly. HyprVox uses that.

## Features

- Auto-record: starts when an allowlisted call app holds the microphone for 3 s, stops about 20 s
  after it lets go. Manual start and stop from the menu too.
- Allowlist (editable): Chrome, Slack, Teams, Zoom, WhatsApp, FaceTime, Arc, Brave, Safari.
  Chrome's audio runs in `com.google.Chrome.helper` processes; every process whose bundle ID
  starts with the app's ID is tapped. Safari's audio runs in `com.apple.WebKit.GPU`, which
  every WebKit app shares, so only the one named "Safari Graphics and Media" counts.
- Dictation apps that also hold the mic (for example Superwhisper) are ignored.
- Microphone track survives device changes: when AirPods connect mid-call a new mic segment
  starts, and each segment keeps its start time.
- Local transcription with Parakeet Unified English 0.6B (GGUF, Q8_0, 731 MB), the model
  [Handy](https://github.com/cjpais/Handy) uses. If Handy has already downloaded it, that copy is
  reused; otherwise it is downloaded once into `~/Library/Application Support/CallScribe/Models`.
- Output per call in `~/Library/Application Support/CallScribe/Recordings/<stamp>-<app>/`:
  `call.m4a` (the other side), `mic-N.m4a` (you), `session.json`, `transcript.md`.
- Optional notes folder (for example an Obsidian vault): a note with YAML frontmatter, a file
  name template, tags and extra frontmatter lines, all set in Settings.
- Start at login.

## Requirements

- macOS 14.4 or later (process taps)
- Xcode 15.3 or later (Swift 5.10 toolchain) to build
- Apple silicon recommended (the model runs on Metal)

## Build and install

```sh
# Prebuilt (Apple silicon, macOS 14.4+):
curl -fsSL https://raw.githubusercontent.com/cafesean/callscribe/main/scripts/install.sh | bash

# Or build from source:
git clone https://github.com/cafesean/callscribe.git
cd callscribe
scripts/build-app.sh --install
open /Applications/HyprVox.app
```

`build-app.sh` downloads the transcribe.cpp xcframework into `Vendor/` (sha256 checked,
`scripts/fetch-transcribe.sh`), builds with SwiftPM, assembles `dist/HyprVox.app` (and the release zips `dist/HyprVox.zip` and `dist/CallScribe.zip`), copies SwiftPM resource
bundles, and signs it. Sign with a stable identity so macOS keeps the permissions across
rebuilds: set `CALLSCRIBE_SIGN_IDENTITY` to a codesigning identity name or SHA-1, or let the
script pick the first "Apple Development" identity in your keychain. An ad hoc signature works
but macOS asks for permissions again after every build.

## Permissions

On first use macOS asks for two permissions:

| Permission | Why | Where to change it |
|---|---|---|
| Microphone | your side of the call | System Settings → Privacy & Security → Microphone |
| System audio recording | the call app's audio (process tap) | System Settings → Privacy & Security → Screen & System Audio Recording → System Audio Recording Only |

If the system-audio permission is denied, the tap records silence and the transcript has only
your side.

Dictation (off until you turn it on in Settings → Dictation) needs two more:

| Permission | Why | Where to change it |
|---|---|---|
| Input Monitoring | to see the dictation shortcut | System Settings → Privacy & Security → Input Monitoring |
| Accessibility | to paste the dictated text | System Settings → Privacy & Security → Accessibility |

Without Accessibility, dictated text is copied to the clipboard instead of pasted.

## Dictation

Hold **Right Shift + Right Command** (or the shortcut you set), speak, and let go: the words are
pasted where you are typing. Press **Esc** to cancel. While you speak, a small bubble at the
bottom of the screen shows a live voice wave; its close button stops and types. It never takes
the focus, so the words land in the app you were in. Any problem (no microphone, nothing heard,
could only copy) shows in the bubble for a few seconds.

Settings → Dictation:

- **Shortcut**: click it and press any combination, either modifiers only (sides count, for
  example Right Shift + Right Command) or modifiers plus one key (for example Option + Space).
  Esc cancels. A combination with a normal key keeps that key from being typed into the app.
- **How the shortcut works**: *Hold to talk* (hold while you speak, let go to type) or *Press to
  start / stop* (press once to start, press again or close the bubble to type). A press-to-start
  dictation stops by itself after 10 minutes and types what it heard. Your clipboard is put back afterwards unless you
copied something new meanwhile. Dictation uses the same Parakeet model as call transcripts,
loaded once, and works while a call is being recorded. The menu shows the dictation state, any
missing permission with a button to fix it, and **Copy Last Dictation**. The last dictation is
kept in memory only.

## Settings

Settings has four tabs: Dictation, Calls, Notes and Model.

| Setting | Default | Meaning |
|---|---|---|
| Your name | `Me` | speaker label for the mic track |
| Other side | `Them` | speaker label for the call track |
| Notes folder | empty (off) | where to write a note per call |
| Note file name | `{date} {app} call {time}` | tokens `{date}` (yyyy-MM-dd), `{time}` (HHmm), `{app}` |
| Note tags | `call` | comma separated, written to frontmatter `tags` |
| Extra frontmatter | empty | YAML lines added to every note |
| Speech model | empty (Parakeet Unified English 0.6B) | path to a GGUF file, or an https URL to one |
| Call apps | see above | apps, picked with + from a Finder window (stored as bundle IDs) |
| Never record these apps | `hyperwhisper`, `superwhisper` | apps picked with +, or name or bundle ID fragments |
| Shortcut | Right Shift + Right Command | dictation shortcut, set with the recorder |
| How the shortcut works | Hold to talk | or Press to start / stop |
| Start after / stop after | 3 s / 20 s | auto-record timing |

Settings are plain user defaults, so they can be scripted. The bundle id, the defaults domain and
the `CallScribe` folders in Application Support keep their names from before the rename:

```sh
defaults write io.github.cafesean.CallScribe notesFolder "$HOME/Notes"
defaults write io.github.cafesean.CallScribe noteFrontmatter 'type: meeting'
```

## Command line

```sh
APP=/Applications/HyprVox.app/Contents/MacOS/CallScribe   # the executable keeps its old name
$APP --list                     # audio process objects and their input/output state
open -W --stdout /dev/stdout -a HyprVox --args --test 10   # 10 s global tap + mic, then transcribe
$APP --transcribe <folder>      # transcribe a recording folder again
```

Run `--test` through `open` so the permission prompts belong to HyprVox rather than your
terminal. A quick end-to-end check: start `--test 10`, then run `say "this is a call recorder test"`;
the sentence appears under the other side's label in the printed transcript.

## Known limits

- On speakers (no headphones) the microphone also hears the other side, so their words can
  show up under your name as well. There is no echo cancellation across apps.
- A Chrome tap captures every Chrome tab's audio, not only the call tab.
- The tap is created when recording starts. A helper process the call app starts later in the
  call is not added.
- If your default input is a multi-channel aggregate device, the mic track mixes all of its
  channels. Pick a real microphone as the system input.
- iOS is out of scope: iOS does not let one app capture another app's audio.

## How it works

1. Every 2 s, HyprVox reads `kAudioHardwarePropertyProcessObjectList` and, for each process
   object, `kAudioProcessPropertyIsRunningInput`, `kAudioProcessPropertyBundleID` and
   `kAudioProcessPropertyPID`.
2. When a call starts it creates `CATapDescription(monoMixdownOfProcesses:)` for the app's
   process objects (or `monoGlobalTapButExcludeProcesses` for manual recordings), adds the tap
   to a private aggregate device (`kAudioAggregateDeviceTapListKey`, drift compensation on,
   tap auto-start), and writes the I/O proc's buffers to AAC mono at 64 kbps.
3. `AVAudioEngine` records the microphone to its own AAC file, starting a new segment on
   `AVAudioEngineConfigurationChange`.
4. After the call, each track is resampled to 16 kHz mono and transcribed by Parakeet; segments are placed on one timeline from
   each track's wall-clock start time and labelled by track.

Process tap code follows the approach in [insidegui/AudioCap](https://github.com/insidegui/AudioCap).

## License

MIT, see [LICENSE](LICENSE).

Third-party parts, not covered by that license:

- [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT, includes ggml under MIT):
  downloaded at build time by `scripts/fetch-transcribe.sh` and embedded in the app.
- NVIDIA Parakeet Unified English 0.6B (CC-BY-4.0), GGUF conversion by handy-computer: downloaded
  at first use, or reused from Handy; not part of this repository.
