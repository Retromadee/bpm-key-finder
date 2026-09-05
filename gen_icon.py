#!/usr/bin/env python3
"""Generate a clean 16x16 RGBA PNG icon and verify it loads as NSImage.

No Pillow needed — pure stdlib (struct + zlib + base64).
Prints the verified base64 string to stdout for embedding.
"""
import struct
import zlib
import base64
import os
import sys
import tempfile

from AppKit import NSImage


def make_png(width, height, pixels):
    """Return PNG bytes for an RGBA image.

    pixels: list of rows, each row is bytes of length width*4 (R,G,B,A).
    """
    def chunk(ctype, data):
        c = ctype
        if isinstance(c, str):
            c = c.encode("ascii")
        return struct.pack(">I", len(data)) + c + data + struct.pack(">I", zlib.crc32(c + data) & 0xFFFFFFFF)

    sig = b"\x89PNG\r\n\x1a\n"

    # IHDR
    ihdr = chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))

    # IDAT — raw filtered rows
    raw = bytearray()
    for row in pixels:
        raw.append(0)  # filter: None
        raw.extend(row)
    compressed = zlib.compress(bytes(raw))
    idat = chunk(b"IDAT", compressed)

    # IEND
    iend = chunk(b"IEND", b"")

    return sig + ihdr + idat + iend


def draw_note():
    """Return 16 rows of RGBA bytes forming an orange musical note."""
    W, H = 16, 16
    ORANGE = (0xFF, 0x8C, 0x00, 0xFF)
    transparent = (0, 0, 0, 0)

    def is_note(x, y):
        # eighth-note-ish shape
        return (
            (x in (6, 7, 8, 9) and y in (4, 5, 6, 7))  # note head
            or (x in (6, 7) and y in (8, 9, 10, 11))  # stem
            or (x in (9, 10) and y in (8, 9, 10, 11))  # stem other side
            or (x in (5, 6, 7) and y in (12, 13, 14, 15))  # flag top
            or (x in (9, 10) and y in (12, 13, 14, 15))  # flag bottom
            or (x in (4, 11) and y in (13, 14, 15))  # flag curves
        )

    rows = []
    for y in range(H):
        row = bytearray()
        for x in range(W):
            row.extend(ORANGE if is_note(x, y) else transparent)
        rows.append(bytes(row))
    return rows


PNG_BYTES = make_png(16, 16, draw_note())
PNG_B64 = base64.b64encode(PNG_BYTES).decode("ascii")


def verify_nsimage(png_bytes):
    """Load the PNG bytes into an NSImage (from a temp file) and report."""
    tf = os.path.join(tempfile.gettempdir(), "bpmkey_verify.png")
    with open(tf, "wb") as f:
        f.write(png_bytes)
    img = NSImage.alloc().initByReferencingFile_(tf)
    os.unlink(tf)
    size = img.size() if img else None
    valid = img.isValid() if img else False
    return img, size, valid


if __name__ == "__main__":
    print(f"PNG bytes: {len(PNG_BYTES)}  (expect ~1KB+)")
    print(f"PNG b64 length: {len(PNG_B64)}")

    img, size, valid = verify_nsimage(PNG_BYTES)
    print(f"NSImage loaded: {img is not None}")
    print(f"NSImage size: {size}")
    print(f"NSImage valid: {valid}")

    if not valid or size.width == 0 or size.height == 0:
        print("ERROR: generated PNG is not a valid NSImage!", file=sys.stderr)
        sys.exit(1)

    # Write the verified PNG to the real TMPDIR (what the app uses at runtime)
    out_path = os.path.join(tempfile.gettempdir(), "bpmkey_icon.png")
    with open(out_path, "wb") as f:
        f.write(PNG_BYTES)
    print(f"\nWrote verified icon to: {out_path}")
    print(f"File size: {os.path.getsize(out_path)} bytes")

    # Print the base64 string (for embedding in App.py)
    print(f"\n=== BASE64 ({len(PNG_B64)} chars) ===")
    print(PNG_B64)

    # Also report what it looks like as RGBA hex dump
    print("\n=== RGBA pixel map (16x16) ===")
    rows = draw_note()
    for y, row in enumerate(rows):
        line = ""
        for x in range(16):
            r, g, b, a = row[x*4:(x+1)*4]
            ch = "●" if (r, g, b, a) == (0xFF, 0x8C, 0x00, 0xFF) else "·"
            line += ch
        print(f"  {y:2d}: {line}")
