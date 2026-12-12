# BPM Key Finder

Drop a track on the menu bar icon and get its tempo and key.

![BPM Key Finder](docs/screenshot.jpg)

## What it does

- Tells you the **tempo (BPM)** and **key** of any song, beat, loop or sample.
- Shows the key the way you like to read it: **A minor**, **8A** (Camelot) or **1m** (Open Key).
- Shows **half and double time** too, so a 140 beat also says 70.
- Tells you **how sure it is**. When it isn't sure about the key, it shows the next best guess.
- Drop **one file or a whole folder**. Your recent results stay in a list.
- Works with WAV, AIFF, MP3, M4A and FLAC. Everything stays on your Mac.

## Install

1. Download the **.dmg** file from the [latest release](https://github.com/Retromadee/bpm-key-finder/releases/latest).
2. Open it and drag **BPM Key Finder** into **Applications**.
3. Open it. The first time, macOS blocks it because it isn't from the App Store. Go to **System Settings › Privacy & Security**, scroll down and click **Open Anyway**.

Or with Homebrew:

```sh
brew tap retromadee/bpm-key-finder https://github.com/Retromadee/bpm-key-finder
brew install --cask retromadee/bpm-key-finder/bpm-key-finder
```

Needs macOS 13 or later.

## How to use it

- **Drag** audio files or a folder onto the ♪ icon in the menu bar.
- Or **right-click** a file in Finder and choose **Open With › BPM Key Finder**.
- Or **click** the ♪ and choose **Choose Files…**.

Click **Copy** to copy the result, like `128 BPM · A minor · 8A`.

Don't see the ♪? If you use an app that hides menu bar icons (like Hidden Bar or Bartender), hold ⌘ and drag the ♪ to where you can see it.

To start it with your Mac, click the ♪, then the gear, and turn on **Open at Login**.

## Good to know

- **Tempo** is very reliable on anything with a beat.
- **Key** is harder, especially on a vocal on its own. If it says *Low* or *Medium*, check it by ear.
- **Updates** come inside the app: when there's a new version, it asks and installs it for you.

## Uninstall

Click the ♪, then the gear, then **Quit BPM Key Finder**. Move **BPM Key Finder** from Applications to the Trash.

---

Free and open source (MIT). Developers: see [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).
