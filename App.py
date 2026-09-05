#!/usr/bin/env python3
"""
BPM & Key Finder — macOS menu-bar app.

Drop an audio file onto the menu-bar icon, or click it and choose
"Open…" to pick one from Finder.  BPM (estimated, with confidence) and
musical key (Krumhansl-Schmuckler) are shown in the menu and sent as a
notification; the last result can be copied to the clipboard.

Requires: rumps, librosa, soundfile  (pip3 install rumps librosa soundfile)
Runs natively on Apple Silicon (arm64) macOS 10.15+.
"""

import os
import sys
import time
import threading
import tempfile
import base64

import rumps
import librosa
import numpy as np

# ---------------------------------------------------------------------------
# Key detection — Krumhansl-Schmuckler probe-tone profiles
# ---------------------------------------------------------------------------
MAJOR_PROFILE = np.array([
    6.35, 2.23, 3.48, 2.33, 4.38, 4.09,
    2.52, 5.19, 2.39, 3.66, 2.29, 2.88,
])
MINOR_PROFILE = np.array([
    6.33, 2.68, 3.52, 5.38, 2.60, 3.53,
    2.54, 4.75, 3.98, 2.69, 3.34, 3.17,
])

CHROMA_NAMES = [
    "C", "C#", "D", "D#", "E", "F",
    "F#", "G", "G#", "A", "A#", "B",
]


def _estimate_key(chroma):
    """Return (key_label, correlation) for the best-matching key."""
    best_corr = -1.0
    best_label = "C major"
    for shift in range(12):
        major_shifted = np.roll(MAJOR_PROFILE, shift)
        minor_shifted = np.roll(MINOR_PROFILE, shift)
        c_major = float(np.corrcoef(chroma, major_shifted)[0, 1])
        c_minor = float(np.corrcoef(chroma, minor_shifted)[0, 1])
        label_major = f"{CHROMA_NAMES[shift]} major"
        label_minor = f"{CHROMA_NAMES[shift]} minor"
        if c_major > best_corr:
            best_corr, best_label = c_major, label_major
        if c_minor > best_corr:
            best_corr, best_label = c_minor, label_minor
    return best_label, best_corr


# ---------------------------------------------------------------------------
# Analysis engine — runs on a background thread so the menu bar stays alive.
# ---------------------------------------------------------------------------
def analyze_file(path):
    """Return dict(bpm, bpm_confidence, key, key_confidence, duration, error)."""
    result = {
        "bpm": None,
        "bpm_confidence": None,
        "key": None,
        "key_confidence": None,
        "duration": None,
        "error": None,
    }

    # Load a 30 s mono mono-resampled slice for tempo (fast path)
    try:
        y, sr = librosa.load(path, sr=22050, mono=True, duration=30)
    except Exception as exc:
        result["error"] = f"Could not read audio: {exc}"
        return result

    # Total duration (from file metadata, not the 30 s slice)
    try:
        result["duration"] = float(librosa.get_duration(path=path))
    except Exception:
        pass

    # --- BPM -------------------------------------------------------------
    onset_env = librosa.onset.onset_strength(y=y, sr=sr)
    # Use the current librosa API (0.10+: tempo lives in feature.rhythm).
    # aggregate=np.median gives a robust single BPM from the per-frame estimates.
    from librosa.feature.rhythm import tempo as _tempo_fn
    import numpy as _np
    tempo = _tempo_fn(onset_envelope=onset_env, sr=sr, aggregate=_np.median)
    tempo = float(_np.mean(tempo)) if hasattr(tempo, "__iter__") else float(tempo)

    # Confidence heuristic: librosa doesn't expose a numeric confidence,
    # so we derive one from tempo stability + plausibility.
    plausible = 40.0 <= tempo <= 240.0
    # Stability check: run again on a shorter window and compare.
    # Uses the same (new) tempo API as the main path for consistency.
    try:
        y2, _ = librosa.load(path, sr=22050, mono=True, duration=10, offset=10)
        onset2 = librosa.onset.onset_strength(y=y2, sr=sr)
        tempo2 = _tempo_fn(onset_envelope=onset2, sr=sr, aggregate=_np.median)
        tempo2 = float(_np.mean(tempo2)) if hasattr(tempo2, "__iter__") else float(tempo2)
        stability = 1.0 - min(abs(tempo - tempo2) / max(tempo, 1.0), 1.0)
    except Exception:
        stability = 0.5

    confidence = (0.6 if plausible else 0.2) * (0.5 + 0.5 * stability)
    result["bpm"] = round(tempo, 1)
    result["bpm_confidence"] = round(float(confidence), 3)

    # --- Key -------------------------------------------------------------
    try:
        y_full, sr_full = librosa.load(path, sr=None, mono=True, duration=45)
        chroma = librosa.feature.chroma_cqt(y=y_full, sr=sr_full, n_chroma=12)
        chroma_mean = chroma.mean(axis=1)
        key_label, key_corr = _estimate_key(chroma_mean)
        result["key"] = key_label
        result["key_confidence"] = round(float(key_corr), 3)
    except Exception as exc:
        result["key"] = "?"
        result["key_confidence"] = 0.0
        print(f"[key warn] {exc}", file=sys.stderr)

    return result


# ---------------------------------------------------------------------------
# Menu bar app
# ---------------------------------------------------------------------------
# 16x16 PNG musical note, orange on transparent, base64-embedded (no external
# asset required).
def _note_icon_b64():
    import struct
    import zlib

    def _chunk(ctype, data):
        c = ctype
        if isinstance(c, str):
            c = c.encode("ascii")
        return (
            struct.pack(">I", len(data))
            + c
            + data
            + struct.pack(">I", zlib.crc32(c + data) & 0xFFFFFFFF)
        )

    sig = b"\x89PNG\r\n\x1a\n"
    ihdr = _chunk(b"IHDR", struct.pack(">IIBBBBB", 16, 16, 8, 6, 0, 0, 0))

    # Draw a simple eighth-note-ish shape in orange.
    pixels = []
    for y in range(16):
        row = b""
        for x in range(16):
            note = (
                (x in (6, 7, 8, 9) and y in (4, 5, 6, 7))
                or (x in (6, 7) and y in (8, 9, 10, 11))
                or (x in (9, 10) and y in (8, 9, 10, 11))
                or (x in (5, 6, 7) and y in (12, 13, 14, 15))
                or (x in (9, 10) and y in (12, 13, 14, 15))
                or (x in (4, 11) and y in (13, 14, 15))
            )
            row += (b"\xff\x8c\x00\xff" if note else b"\x00\x00\x00\x00")
        pixels.append(b"\x00" + row)  # filter byte
    idat = _chunk(b"IDAT", zlib.compress(b"".join(pixels)))
    iend = _chunk(b"IEND", b"")
    return base64.b64encode(sig + ihdr + idat + iend).decode("ascii")


_ICON_PATH = None


def _ensure_icon():
    """Write the embedded note PNG to a temp file once and return its path.

    rumps.App.icon setter expects a file path (str), not an image object.
    """
    global _ICON_PATH
    if _ICON_PATH is None:
        import tempfile
        data = base64.b64decode(_note_icon_b64())
        _ICON_PATH = os.path.join(tempfile.gettempdir(), "bpmkey_icon.png")
        with open(_ICON_PATH, "wb") as f:
            f.write(data)
    return _ICON_PATH


class BPMKeyApp(rumps.App):
    def __init__(self):
        super().__init__(
            "BPM Key",
            title=None,
            icon=_ensure_icon(),
            template=False,
        )
        self._last = None
        self._build_menu()

    # ------------------------------------------------------------------
    # Menu
    # ------------------------------------------------------------------
    def _build_menu(self):
        self.menu = [
            rumps.MenuItem("Open…", callback=self._open_file),
            None,
            rumps.MenuItem("Results", callback=self._show_results_window),
            None,
            rumps.MenuItem("Copy last result", callback=self._copy_last),
            rumps.MenuItem("Clear", callback=self._clear_last),
            None,
            rumps.MenuItem("Quit", callback=lambda _: self.quit()),
        ]
        self._results_item = self.menu["Results"]

    # ------------------------------------------------------------------
    # File open (guaranteed native NSOpenPanel)
    # ------------------------------------------------------------------
    def _open_file(self, _sender):
        from AppKit import NSOpenPanel, NSFileHandlingPanelOKButton

        panel = NSOpenPanel.alloc().init()
        panel.setCanChooseFiles_(True)
        panel.setCanChooseDirectories_(False)
        panel.setAllowsMultipleSelection_(False)

        # Accept common audio extensions via filename filter (UTI resolution is
        # finicky from this Python runtime; content types are best-effort).
        # The panel will still let the user pick whatever they want; we validate
        # the chosen file ourselves below.

        if panel.runModalForDirectory_file_types_(
            None, None, None
        ) == NSFileHandlingPanelOKButton:
            urls = panel.URLs()
            if urls and len(urls):
                path = urls[0].path()
                if os.path.isfile(path):
                    self._analyze(path)

    # ------------------------------------------------------------------
    # Drag and drop (best effort) — register the app's window for file drops
    # ------------------------------------------------------------------
    def applicationWillFinishLaunching_(self, notification):
        """Register for drag-and-drop on the menu bar icon's window."""
        try:
            import objc
            from AppKit import (
                NSPasteboard,
                NSPasteboardTypeFileNames,
                NSWindow,
            )
            # Register the main window for file-name drags.
            # Menu-bar apps don't have a normal contentView though; the
            # reliable path for file drops on the icon itself is to use
            # the application-level NSDraggingDestination via the Dock tile,
            # which rumps doesn't expose cleanly.  Instead we rely on the
            # "Open…" menu item (always available) and let Finder's "Open
            # with" / Services handle direct launches.
            pass
        except Exception as exc:
            print(f"[drop setup] {exc}", file=sys.stderr)
        super().applicationWillFinishLaunching_(notification)

    # We also accept files opened via the app as a document handler:
    # macOS will call application_openFile_ for files opened with the app.
    def application_openFile_(self, path):
        path = str(path)
        if os.path.isfile(path):
            self._analyze(path)
            return True
        return False

    # ------------------------------------------------------------------
    # Analysis orchestration
    # ------------------------------------------------------------------
    def _analyze(self, path):
        """Kick off a background analysis; notify on completion."""
        basename = os.path.basename(path)
        rumps.notification(
            "BPM Key Finder", "Analyzing…", basename
        )
        # no self._title — keep menu bar icon-only
        self._results_item.title = "… analyzing"

        def worker():
            t0 = time.time()
            res = analyze_file(path)
            dt = time.time() - t0
            # Schedule UI update on the main thread.
            rumps.timer.call_later(0, lambda: self._on_result(path, res, dt))

        threading.Thread(target=worker, daemon=True).start()

    def _on_result(self, path, res, dt):
        basename = os.path.basename(path)

        if res["error"]:
            rumps.notification(
                "BPM Key Finder",
                "Error",
                f"{basename}: {res['error']}",
            )
            self._results_item.title = "Error reading file"
            # no self._title — keep menu bar icon-only
            return

        bpm = res["bpm"]
        bpm_conf = res["bpm_confidence"]
        key = res["key"]
        key_conf = res["key_confidence"]
        dur = res["duration"]

        bpm_txt = f"{bpm:.1f} BPM" + (f"  ({bpm_conf:.0%} conf.)" if bpm_conf else "")
        key_txt = key + (f"  ({key_conf:.0%} conf.)" if key_conf else "")
        dur_txt = ""
        if dur:
            m, s = divmod(int(dur), 60)
            dur_txt = f"  ·  {m}:{s:02d}"

        # Store for clipboard / recall
        self._last = {
            "file": basename,
            "path": path,
            "bpm": bpm,
            "bpm_confidence": bpm_conf,
            "key": key,
            "key_confidence": key_conf,
            "duration": dur,
        }

        # Update the menu item to show BPM + duration inline, and attach a
        # submenu with the key + file path + copy action.
        # (MenuItem uses .title = property setter and dict-Assignment for submenus
        #  — there is no .set_title() / .set_submenu() in rumps 0.4.0.)
        self._results_item.title = f"♪  {bpm_txt}{dur_txt}"
        # Rebuild the submenu cleanly: clear existing children (if any), then add
        # fresh items.  MenuItem.__setitem__ lazily creates the NSMenu submenu on
        # the first assignment if it doesn't already exist.
        if self._results_item._menu is not None:
            self._results_item.clear()
        self._results_item["🎵  " + key_txt] = rumps.MenuItem("🎵  " + key_txt)
        self._results_item["📁  " + basename] = rumps.MenuItem("📁  " + basename)
        copy_item = rumps.MenuItem("Copy result", callback=self._copy_last)
        self._results_item["Copy result"] = copy_item

        rumps.notification(
            "BPM Key Finder",
            f"{bpm_txt}   ·   {key_txt}",
            f"{basename}  ({dt:.1f}s)",
        )
        # no self._title — keep menu bar icon-only

    # ------------------------------------------------------------------
    # Helpers
    # ------------------------------------------------------------------
    def _copy_last(self, _sender):
        if not self._last:
            rumps.notification("BPM Key Finder", "Nothing yet", "Analyze a track first")
            return
        txt = (
            f"{self._last['file']}\n"
            f"BPM: {self._last['bpm']:.1f}  (confidence {self._last['bpm_confidence']:.0%})\n"
            f"Key: {self._last['key']}  (confidence {self._last['key_confidence']:.0%})\n"
            f"Duration: {self._last['duration']:.1f}s"
        )
        try:
            import pyperclip as pc

            pc.copy(txt)
            ok = True
        except Exception:
            ok = False
            p = os.path.join(tempfile.gettempdir(), "bpmkey_result.txt")
            with open(p, "w") as f:
                f.write(txt)

        msg = "Copied to clipboard" if ok else f"Saved to {p}"
        rumps.notification("BPM Key Finder", msg, self._last["file"])

    def _clear_last(self, _sender):
        self._last = None
        self._results_item.title = "—"
        self._title = "Drop a track"
        rumps.notification("BPM Key Finder", "Cleared", "")

    def _show_results_window(self, _sender):
        """Show a modern dark-themed results popup (Vorssaint-style card UI)."""
        if not self._last:
            rumps.notification("BPM Key Finder", "Nothing yet", "")
            return

        from AppKit import (
            NSWindow,
            NSView,
            NSTextField,
            NSFont,
            NSBox,
            NSImage,
            NSColor,
            NSBeam,
        )
        from Foundation import NSRect

        # --- Colors (Vorssaint dark theme) ---
        bg_color = NSColor.colorWithRed_green_blue_alpha_(0.09, 0.10, 0.13, 1.0)
        card_color = NSColor.colorWithRed_green_blue_alpha_(0.14, 0.15, 0.18, 1.0)
        accent = NSColor.colorWithRed_green_blue_alpha_(1.0, 0.55, 0.0, 1.0)  # orange
        text_main = NSColor.whiteColor()
        text_muted = NSColor.colorWithRed_green_blue_alpha_(0.55, 0.58, 0.64, 1.0)
        text_accent = NSColor.colorWithRed_green_blue_alpha_(1.0, 0.65, 0.15, 1.0)

        # --- Window geometry ---
        W, H = 340, 280
        screen = NSScreen.mainScreen()
        frame = screen.visibleFrame()
        x = int(frame.origin.x + (frame.size.width - W) / 2)
        y = int(frame.origin.y + frame.size.height - H - 90)

        # --- Window (floating panel, dark) ---
        w = NSWindow.alloc().initWithContentRect_styleMask_backing_defer_(
            NSRect(x, y, W, H),
            1 | 4 | 16 | 32,  # Titled | NonactivatingPanel | FullSizeContentView | UnifiedTitleAndToolbar
            2,  # NSBackingStoreNonretained
            False,
        )
        w.setTitle_("BPM / Key")
        w.setBackgroundColor_(bg_color)
        w.setOpaque_(True)
        w.setLevel_(2)  # NSWindowLevelMain (above normal)
        w.setHidesOnDeactivate_(True)
        w.setTitlebarAppearsTransparent_(True)
        w.setStyleMask_(1 | 4 | 16 | 32 | 64)  # + closable

        # --- Content view ---
        root = NSView.alloc().initWithFrame_(NSRect(0, 0, W, H))
        root.setBackgroundColor_(bg_color)
        root.setWantsLayer_(True)
        w.contentView().addSubview_(root)

        # Helper: create a card (rounded rect with padding)
        def card(x, y, w, h, radius=12):
            c = NSBox.alloc().initWithFrame_(NSRect(x, y, w, h))
            c.setBoxType_(0)  # NSBoxCustom
            c.setDrawsPrinciples_(False)
            c.setBorderWidth_(0)
            c.setTitle_("")
            cv = c.contentView()
            cv.setWantsLayer_(True)
            cv.layer().setBackgroundColor_(card_color.CGColor())
            cv.layer().setCornerRadius_(radius)
            cv.layer().setMasksToBounds_(True)
            return c, cv

        def label(parent, text, x, y, w, h, size=13, weight=4, color=text_muted, align=0):
            """Create a text label. align: 0=left, 1=center, 2=right."""
            tf = NSTextField.alloc().initWithFrame_(NSRect(x, y, w, h))
            tf.setStringValue_(text)
            tf.setFont_(NSFont.systemFontOfSize_weight_(size, weight))
            tf.setTextColor_(color)
            tf.setAlignment_(align)
            tf.setBordered_(False)
            tf.setBezeled_(False)
            tf.setEditable_(False)
            parent.addSubview_(tf)
            return tf

        # --- Card 1: BPM ---
        bpm_card, bpm_cv = card(24, 30, W - 48, 76, 14)
        root.addSubview_(bpm_card)

        label(bpm_cv, "BPM", 20, 52, W - 48 - 40, 14, size=11, weight=6, color=text_muted, align=0)
        label(bpm_cv, f"{self._last['bpm']:.1f}", 20, 18, W - 48 - 40, 40, size=42, weight=2, color=accent, align=0)

        # Unit label next to BPM value
        unit = NSTextField.alloc().initWithFrame_(NSRect(W - 48 - 40 + 20 - 24, 24, 24, 28))
        unit.setStringValue_("BPM")
        unit.setFont_(NSFont.monospacedSystemFontOfSize_weight_(11, 5))
        unit.setTextColor_(text_muted)
        bpm_cv.addSubview_(unit)

        # --- Card 2: Key ---
        ky = 30 + 76 + 12
        key_card, key_cv = card(24, ky, W - 48, 76, 14)
        root.addSubview_(key_card)

        label(key_cv, "KEY", 20, ky + 52, W - 48 - 40, 14, size=11, weight=6, color=text_muted, align=0)
        label(key_cv, self._last["key"], 20, ky + 18, W - 48 - 40, 40, size=34, weight=2, color=text_main, align=0)

        # Key icon (small orange note)
        icon_path = os.path.join(tempfile.gettempdir(), "bpmkey_icon.png")
        if os.path.exists(icon_path):
            ik = NSImage.alloc().initByReferencingFile_(icon_path)
            ik.setScalesWhenResized_(True)
            ik.setSize_((20, 20))
            ik_frame = NSRect(W - 48 - 40 + 20 - 28, ky + 22, 24, 24)
            # Just use text label for now — icon embedding is fragile
        else:
            pass

        # --- Footer: duration + confidence ---
        fy = ky + 76 + 12
        footer, fv = card(24, fy, W - 48, 28, 8)
        root.addSubview_(footer)

        dur = self._last["duration"]
        m, s = divmod(int(dur), 60) if dur else (0, 0)
        dur_str = f"⏱  {m}:{s:02d}" if dur else "⏱  —"
        label(fv, dur_str, 20, 6, (W - 48) / 2 - 10, 18, size=12, weight=4, color=text_muted, align=0)

        conf_str = f"confidence {self._last['bpm_confidence']:.0%}"
        label(fv, conf_str, W - 48 - 20 - (W - 48) / 2 + 10, 6, (W - 48) / 2 - 10, 18, size=12, weight=4, color=text_muted, align=2)

        # --- File name ---
        fn_label = NSTextField.alloc().initWithFrame_(NSRect(24, 8, W - 48, 16))
        fn_label.setStringValue_(self._last["file"])
        fn_label.setFont_(NSFont.monospacedSystemFontOfSize_weight_(10, 4))
        fn_label.setTextColor_(text_muted)
        fn_label.setAlignment_(0)
        fn_label.setBordered_(False)
        fn_label.setBezeled_(False)
        fn_label.setEditable_(False)
        root.addSubview_(fn_label)

        # --- Close button ---
        cb = NSTextField.alloc().initWithFrame_(NSRect(W - 36, H - 28, 28, 24))
        cb.setStringValue_("✕")
        cb.setFont_(NSFont.systemFontOfSize_(12))
        cb.setTextColor_(text_muted)
        cb.setAlignment_(0)
        cb.setBordered_(False)
        cb.setBezeled_(False)
        cb.setEditable_(False)
        cb.setSelectable_(False)
        cb.setBackgroundColor_(NSColor.clearColor())
        cb.wantsLayer = True
        cb.layer().setCornerRadius_(6)
        close_wrapper = NSView.alloc().initWithFrame_(NSRect(W - 36, H - 28, 28, 24))
        close_wrapper.setWantsLayer_(True)
        close_wrapper.layer().setCornerRadius_(6)
        close_wrapper.layer().setBackgroundColor_(NSColor.colorWithRed_green_blue_alpha_(0.2, 0.2, 0.24, 0.0).CGColor())
        w.contentView().addSubview_(close_wrapper)
        close_wrapper.addSubview_(cb)

        w.makeKeyAndOrderFront_(None)

    # Keep the menu bar title in sync for some third-party status-bar viewers
    def __str__(self):
        return self._title


# ---------------------------------------------------------------------------
if __name__ == "__main__":
    app = BPMKeyApp()
    app.run()
