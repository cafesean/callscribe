# CallScribe stories

Status: `todo`, `built` (code in main), `proven` (proof recorded).

| ID | Story | Status | Proof |
|---|---|---|---|
| CS-01 | `--list` prints every Core Audio process object with pid, bundle ID, input and output state | todo | |
| CS-02 | Process tap records the call app's audio (or a global tap excluding self) to `call.m4a`, AAC mono 64 kbps | todo | |
| CS-03 | Mic recorded to `mic-N.m4a`; a device change starts a new segment with its own start time | todo | |
| CS-04 | Auto-record: allowlisted app holds the mic 3 s → start; mic free 20 s → stop; own pid and dictation apps ignored | todo | |
| CS-05 | Parakeet Unified English 0.6B (GGUF, transcribe.cpp, Metal) transcribes both tracks locally; Handy's copy of the model is reused, else downloaded once to Application Support | built | `--transcribe` on a 16 kHz-clock test: "16 kHz test, the quick brown fox jumps over the lazy dog." |
| CS-06 | Transcript merges both tracks by absolute time with "Me"/"Them" labels from settings | todo | |
| CS-07 | Optional note in a notes folder: file name template, frontmatter date/tags + extra lines | todo | |
| CS-08 | Menu bar UI: idle/recording icon, auto-record toggle, manual start/stop, open last transcript, start at login, settings | todo | |
| CS-09 | `build-app.sh` packages and signs the .app with a stable identity, copies resource bundles, installs to /Applications | todo | |
| CS-10 | `--test N` end to end: global tap + mic, `say` sentence appears under "Them" | todo | |
| CS-11 | One real Meet or Slack call with AirPods produces a note in the notes folder | todo | needs the owner on a real call |
| CS-12 | Public repo: MIT, README with setup and permissions, nothing personal or secret in the tree | todo | |
| CS-13 | Call audio plays at real speed when the output device runs a call rate (AirPods 16/24 kHz): buffers labelled with the aggregate device rate, resampled to the file rate, tap stream picked from the I/O buffer list | built | `--test 10 --clock-device "BlackHole 2ch"` at 16 kHz: 16048 frames/s from the device, call.m4a 10.6 s for 10.6 s wall |
| CS-14 | Live level meters (menu bar and menu) prove sound is arriving on both tracks while recording | built | `--test` prints a meter per second |
| CS-15 | Menu warns "Your mic is silent: pick a real microphone" when the input is an aggregate device or the mic stays silent for 30 s | built | `--test 35` with a silent input prints the warning at 30 s |
