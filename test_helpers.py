#!/usr/bin/env python3
"""Test infrastructure for BPM Key Finder — shared fixtures and helpers."""

import os
import sys
import tempfile
import numpy as np
import soundfile as sf

# Add project to path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import App  # noqa: E401


def create_test_audio(bpm, key_sharp=0, duration=15.0, sr=44100, filename=None):
    """Generate a synthetic audio file with known BPM and tonal center.

    Creates a loop with emphasis at the target BPM, using a chord progression
    to give librosa's chroma analysis something to latch onto.
    """
    if filename is None:
        filename = os.path.join(tempfile.gettempdir(), f"test_bpm_{bpm}.wav")

    n_samples = int(sr * duration)
    t = np.arange(n_samples) / sr

    # Beat envelope: amplitude modulation at target BPM
    beat_hz = bpm / 60.0
    beat_env = 0.5 + 0.5 * np.sin(2 * np.pi * beat_hz * t) ** 2

    # Create a simple chord progression (I-IV-V-I in C major)
    # A4 = 440Hz, and we'll modulate through chord tones
    chord_tones = [
        [440.0, 523.25, 659.25],   # C major (A4, C5, E5)
        [440.0, 587.33, 739.99],   # F major
        [440.0, 523.25, 698.46],   # G major
        [440.0, 523.25, 659.25],   # C major
    ]

    # Cycle through chords every 4 beats
    chord_change_hz = beat_hz / 4.0
    waveform = np.zeros(n_samples, dtype=np.float32)

    for i, tone_freq in enumerate(chord_tones):
        start_sample = int(i * 4 * (sr / bpm))
        if start_sample >= n_samples:
            break
        end_sample = min(start_sample + int(4 * sr / bpm), n_samples)
        segment_t = np.arange(end_sample - start_sample) / sr
        segment = np.zeros(len(segment_t), dtype=np.float32)
        for freq in tone_freq:
            segment += 0.15 * np.sin(2 * np.pi * freq * segment_t)
        waveform[start_sample:end_sample] = segment

    # Apply beat envelope and normalize
    waveform *= beat_env
    waveform /= np.max(np.abs(waveform)) + 1e-10

    sf.write(filename, waveform, sr)
    return filename


def assert_bpm_in_range(result, expected, tolerance=20):
    """Assert BPM is within tolerance of expected."""
    assert result["bpm"] is not None, "BPM is None"
    assert abs(result["bpm"] - expected) <= tolerance, \
        f"BPM {result['bpm']} not within {tolerance} of expected {expected}"


def assert_key_valid(result):
    """Assert key detection returned a valid key name."""
    assert result["key"] is not None and result["key"] != "?", \
        f"Key is None or unknown: {result['key']}"
    valid_keys = [f"{n} major" for n in App.CHROMA_NAMES] + \
                 [f"{n} minor" for n in App.CHROMA_NAMES]
    assert result["key"] in valid_keys, f"Invalid key: {result['key']}"


def assert_no_error(result):
    """Assert analysis completed without errors."""
    assert result["error"] is None or result["error"] == "", \
        f"Analysis error: {result['error']}"


def assert_duration_valid(result, min_duration=0.5):
    """Assert duration was detected."""
    assert result["duration"] is not None and result["duration"] >= min_duration, \
        f"Invalid duration: {result['duration']}"
