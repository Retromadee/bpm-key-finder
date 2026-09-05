#!/usr/bin/env python3
"""BPM Detection Tests — Agent 1 of 4."""

import os
import sys
import tempfile
import numpy as np
import soundfile as sf

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from App import analyze_file


def create_bpm_test_file(bpm, filename, duration=15.0, sr=44100):
    """Create a mono wav with clear beat at target BPM."""
    n = int(sr * duration)
    t = np.arange(n) / sr
    beat_hz = bpm / 60.0
    # Amplitude modulation at beat frequency, with harmonics for stronger onset
    env = (0.5 + 0.5 * np.sin(2 * np.pi * beat_hz * t)) ** 2
    # Add a click-like transient at each beat peak via high-frequency burst
    click = np.zeros(n, dtype=np.float32)
    for beat_idx in range(int(bpm / 60.0 * duration)):
        peak_t = beat_idx / beat_hz
        peak_i = int(peak_t * sr)
        if peak_i < n - 100:
            burst = np.sin(2 * np.pi * 3000 * np.arange(100) / sr) * np.exp(-np.arange(100) / 15)
            click[peak_i:peak_i+100] += burst
    tone = 0.3 * np.sin(2 * np.pi * 440 * t) * env + 0.2 * click
    tone /= np.max(np.abs(tone)) + 1e-10
    sf.write(filename, tone.astype(np.float32), sr)
    return filename


def run_tests():
    results = []
    edge_cases = []

    # --- Standard BPM range ---
    test_bpms = [60, 80, 100, 120, 128, 140, 160, 180, 200, 240]
    for expected in test_bpms:
        fn = os.path.join(tempfile.gettempdir(), f"bpm_{expected}.wav")
        create_bpm_test_file(expected, fn)
        try:
            res = analyze_file(fn)
            diff = abs(res["bpm"] - expected) if res["bpm"] else 999
            passed = diff <= 15
        except Exception as e:
            res, diff, passed = {"error": str(e)}, 999, False
        results.append({
            "bpm_expected": expected,
            "bpm_detected": res.get("bpm"),
            "tolerance_bpm": diff,
            "passed": passed,
            "confidence": res.get("bpm_confidence"),
            "duration_s": res.get("duration"),
        })
        os.unlink(fn)

    # --- Edge cases ---
    # Very slow
    fn = os.path.join(tempfile.gettempdir(), "bpm_40.wav")
    create_bpm_test_file(40, fn)
    res = analyze_file(fn)
    edge_cases.append({
        "test_name": "Very slow (40 BPM)",
        "result": res,
        "passed": res.get("bpm") is not None and abs(res["bpm"] - 40) <= 25,
        "notes": f"detected {res.get('bpm')}, error={res.get('error')}"
    })
    os.unlink(fn)

    # Very fast
    fn = os.path.join(tempfile.gettempdir(), "bpm_300.wav")
    create_bpm_test_file(300, fn)
    res = analyze_file(fn)
    edge_cases.append({
        "test_name": "Very fast (300 BPM)",
        "result": res,
        "passed": res.get("bpm") is not None and 250 <= res["bpm"] <= 350,
        "notes": f"detected {res.get('bpm')}, error={res.get('error')}"
    })
    os.unlink(fn)

    # Non-existent
    res = analyze_file("/nonexistent/file.wav")
    edge_cases.append({
        "test_name": "Non-existent file",
        "result": res,
        "passed": res.get("error") is not None,
        "notes": f"error={res.get('error')}"
    })

    # Empty file
    fn = os.path.join(tempfile.gettempdir(), "empty.wav")
    sf.write(fn, np.zeros(100, dtype=np.float32), 44100)
    res = analyze_file(fn)
    edge_cases.append({
        "test_name": "Empty file",
        "result": res,
        "passed": res.get("error") is not None or res.get("bpm") is None,
        "notes": f"bpm={res.get('bpm')}, error={res.get('error')}"
    })
    os.unlink(fn)

    pass_count = sum(1 for r in results if r["passed"])
    overall = pass_count / len(results)

    return {
        "results": results,
        "overall_pass_rate": round(overall, 2),
        "edge_cases": edge_cases,
        "recommendations": [
            f"{pass_count}/{len(results)} standard BPM tests passed ({overall:.0%})."
        ] + ([] if overall >= 0.9 else ["Consider widening BPM tolerance or improving onset detection for slow/fast tracks."])
    }


if __name__ == "__main__":
    out = run_tests()
    import json
    print(json.dumps(out, indent=2, default=str))
