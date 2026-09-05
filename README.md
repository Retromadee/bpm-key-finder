# BPM Key Finder

macOS menu-bar app that detects **BPM** and **musical key** from any audio file. Just drop a track on the icon or open one from Finder — no Python needed.

## What it does

- **BPM detection** — estimated tempo with confidence score
- **Key detection** — musical key (e.g. C major, A minor) via Krumhansl-Schmuckler probe-tone profiles
- **Modern dark popup** — Vorssaint-style card UI showing BPM, key, duration, and confidence
- **Menu bar only** — icon in the menu bar, no text beside it
- **Menu items** — Open…, Results (shows last analysis), Copy last result, Clear, Quit

## Usage

1. Click the orange note icon in your menu bar (top-right)
2. Choose **Open…** to pick an audio file, or drag one onto the icon
3. Results appear as a macOS notification + in the **Results** menu
4. Click **Copy last result** to copy the analysis to clipboard

Supported formats: MP3, WAV, AIFF, M4A, OGG (anything librosa can read).

## System requirements

- macOS 10.15+ (Catalina and later)
- Apple Silicon (M1/M2/M3) or Intel
- No Python installation required (the bundled `.app` is self-contained)

## Building from source

```bash
# Install dependencies
pip3 install rumps librosa soundfile pyperclip

# Run in dev mode
python3 App.py

# Build standalone .app with PyInstaller
pyinstaller --name "BPM Key" --windowed --icon bpmkey.icns \
  --osx-bundle-identifier com.retromadee.bpmkey App.py

# Create DMG
hdiutil create -volname "BPM Key" -srcfolder "dist/BPM Key.app" \
  -ov -format UDZO bpmkey.dmg
```

## Tech

- **BPM**: librosa onset strength + median tempo, with stability confidence heuristic
- **Key**: Krumhansl-Schmuckler chroma correlation against major/minor probe-tone profiles
- **UI**: rumps (menu bar) + Cocoa/PyObjC (popup window)

## License

MIT
