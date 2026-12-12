# Development

## Build

Needs the Xcode command line tools (`xcode-select --install`).

```sh
./scripts/build.sh          # build/BPM Key Finder.app and build/BPMKeyFinder-<version>.dmg
```

The app is two Swift files: `Sources/BPMKeyFinder/Analyzer.swift` (tempo and key detection) and `main.swift` (menu bar app, command line, updater). No dependencies beyond Apple's Accelerate and AVFoundation.

## Release

1. Put the new version in `VERSION`, add a section to `CHANGELOG.md`, run `./scripts/build.sh`.
2. Commit, tag `vX.Y.Z`, push, and create the GitHub release with `build/BPMKeyFinder-X.Y.Z.dmg` (keep that file name: the in-app updater downloads it by name).
3. Update `Casks/bpm-key-finder.rb` with the DMG's sha256, and `Formula/bpmkey.rb` with the sha256 of the tag's source tarball.

## How the detection works

- **Tempo:** an onset envelope (spectral flux), its autocorrelation scored over each beat and bar, then a pulse-train fit across the whole track in 0.01 BPM steps. Loops are cut to whole bars, so for files under 70 seconds the length itself is used when the onsets agree with it. Tempos are reported between 70 and 180 BPM.
- **Key:** a chromagram from an 11 kHz spectrogram (E1–C6), with the spectral floor removed so drums don't colour it, corrected for tuning when a recording is clearly off A440. It is matched against Temperley's key profiles, with the minor profile's ♭7 and leading tone swapped to fit the natural minor used in pop, hip-hop and dance music.
- **Confidence:** calibrated on labelled files. For tempo, below "Medium" about half are right and at "High" about 90 %.

## Accuracy

Measured on about 800 files whose names carry the tempo and key: sample-pack loops labelled by their authors, and stems of released songs.

| | Tempo exactly right | Key exactly right |
|---|---|---|
| Loops: drums, synths, bass, vocals, pads | 77 % | 55 % (another 20 % are the relative key or a fifth away) |
| Vocal stems of full songs | 88 % | 30 % |

## Command line

Install it with `brew install retromadee/bpm-key-finder/bpmkey` (after `brew tap retromadee/bpm-key-finder https://github.com/Retromadee/bpm-key-finder`), or run the app's own binary: `"/Applications/BPM Key Finder.app/Contents/MacOS/BPMKeyFinder" FILE…`.

`bpmkey [--json] FILE…` prints the tempo and key of each file. JSON fields: `bpm`, `bpm_confidence`, `key`, `camelot`, `open_key`, `key_confidence`, `tuning_cents`, `duration`, `file`.
