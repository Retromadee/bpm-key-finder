# BPM Key Finder

Drop a track on the menu bar icon to get its tempo and musical key.

- **Tempo** to a tenth of a BPM, with half and double time alongside (so a 140 trap beat also shows 70).
- **Key** as a name (A minor), Camelot (8A) and Open Key (1m). When the key isn't clear, it says so and shows the runner-up, such as "F minor, or C major".
- A **confidence** level for each (High, Medium, Low), so you know when to trust your ears over the app.
- Drop several files or a whole folder at once. The last 50 results are kept in a list; right-click one to copy it, show it in Finder or analyze it again.
- Also works with **Open With › BPM Key Finder** in Finder, and from Terminal (see [Command line](#command-line)).
- Reads WAV, AIFF, MP3, M4A/AAC, ALAC, FLAC and CAF: anything macOS can play.
- Everything is analyzed on your Mac. Nothing is uploaded. A 3-minute track takes well under a second.

Native app for macOS 13 Ventura and later (including Sequoia). Universal for Apple Silicon and Intel, about 1.5 MB.

## Install

1. Download `BPMKeyFinder-x.y.z.dmg` from the [latest release](https://github.com/Retromadee/bpm-key-finder/releases/latest).
2. Open it and drag **BPM Key Finder** into **Applications**.
3. Open it from Applications. macOS will block it the first time, because the app isn't notarized by Apple (that needs a paid developer account). Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to "BPM Key Finder".

A note icon appears in the menu bar. If you use a menu bar manager such as Hidden Bar or Bartender, it may hide new icons: ⌘-drag the note to where you can see it. Turn on **Open at Login** from the gear menu to keep it there.

### Homebrew

```sh
brew tap retromadee/bpm-key-finder https://github.com/Retromadee/bpm-key-finder
brew install --cask retromadee/bpm-key-finder/bpm-key-finder   # the app
brew install retromadee/bpm-key-finder/bpmkey                  # the command line tool, built from source
```

## Command line

```sh
$ bpmkey "slapers - 136 bpm.wav" loops/*.wav
slapers - 136 bpm.wav	136 BPM	F minor (4A)
...
$ bpmkey --json track.mp3
{"bpm":128,"bpm_confidence":0.93,"camelot":"8A","duration":212.4,"file":"/…/track.mp3","key":"A minor","key_confidence":0.71,"open_key":"1m","tuning_cents":0}
```

The app's own binary works too: `"/Applications/BPM Key Finder.app/Contents/MacOS/BPMKeyFinder" FILE…`.

## How accurate is it?

Tested on about 800 files whose names carry the tempo and key: sample-pack loops (labelled by the pack's authors) and stems of released songs.

| | Tempo exactly right | Key exactly right |
|---|---|---|
| Loops: drums, synths, bass, vocals, pads | 77 % | 55 % (another 20 % are the relative key or a fifth away) |
| Vocal stems of full songs | 88 % | 30 % |

Tempo is reliable on anything with a beat; most misses are pads and vocal phrases without one, where the result is marked Low. Key detection is harder, especially on a vocal alone or a single synth line. Treat a Low or Medium key as a starting point and check it by ear. When the confidence is High, it is right much more often.

## How it works

- **Tempo:** an onset envelope (spectral flux), its autocorrelation scored over each beat and bar, then a pulse-train fit across the whole track in 0.01 BPM steps. Loops are cut to whole bars, so for short files the length itself is used when the onsets agree with it. Tempos are reported between 70 and 180 BPM.
- **Key:** a chromagram from an 11 kHz spectrogram (E1–C6), with the spectral floor removed so drums don't colour it, corrected for tuning when a recording is clearly off A440. It is matched against major and minor key profiles. The minor profile follows the natural minor (♭7) used in pop, hip-hop and dance music, not the classical leading tone.

Built with Accelerate and AVFoundation; no other dependencies.

## Updates

BPM Key Finder checks for a new version at launch and once a day, and offers **Install and Relaunch**. The check asks GitHub for the latest release number and nothing else.

## Build from source

```sh
./scripts/build.sh          # build/BPM Key Finder.app and build/BPMKeyFinder-<version>.dmg
```

Needs the Xcode command line tools (`xcode-select --install`).

## License

MIT
