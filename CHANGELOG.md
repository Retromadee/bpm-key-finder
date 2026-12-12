# Changelog

## 2.0.0 (2026-12-12)
A rewrite. Version 1 was a Python app that often reported the wrong tempo and key.
- Native Swift app: about 1.5 MB instead of a bundled Python runtime, opens instantly, analyzes a 3-minute track in well under a second.
- New tempo detection: tenths of a BPM, half and double time shown, loop lengths used for exact values. 77 % exactly right on sample-pack loops, 88 % on song stems (version 1 used 30 seconds of audio and often doubled or halved the tempo).
- New key detection over the whole track, tuned for natural-minor music, with Camelot and Open Key and the runner-up key when it isn't sure.
- Confidence levels you can rely on: High, Medium or Low, measured against labelled files.
- Popover with the result and the last 50 files; drop files or folders on the icon or the popover; Open With from Finder; Open at Login.
- `bpmkey` command line tool, with `--json`.
- Updates inside the app.
- Requires macOS 13 or later.

## 1.0.0 (2026-09-05)
- First release (Python, rumps + librosa).
