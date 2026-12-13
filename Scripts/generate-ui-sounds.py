#!/usr/bin/env python3
"""Generates ultra-clean, warm 'creamy' 48 kHz mono PCM16 WAV UI cues for MBoard Start & Stop."""
from __future__ import annotations

import argparse
import math
import struct
import wave
from pathlib import Path

SAMPLE_RATE = 48_000


def write_pcm16_mono_wav(path: Path, samples: list[float], sample_rate: int = SAMPLE_RATE) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(sample_rate)
        frames = bytearray()
        for s in samples:
            clamped = max(-0.98, min(0.98, s))
            frames.extend(struct.pack("<h", int(round(clamped * 32767.0))))
        wf.writeframes(bytes(frames))


def two_pole_lowpass(samples: list[float], cutoff_hz: float, sample_rate: int = SAMPLE_RATE) -> list[float]:
    rc = 1.0 / (2.0 * math.pi * cutoff_hz)
    dt = 1.0 / sample_rate
    alpha = dt / (rc + dt)
    y1 = 0.0
    y2 = 0.0
    out = []
    for x in samples:
        y1 = y1 + alpha * (x - y1)
        y2 = y2 + alpha * (y1 - y2)
        out.append(y2)
    return out


def normalize_peak_dbfs(samples: list[float], target_dbfs: float = -13.5) -> list[float]:
    peak = max((abs(s) for s in samples), default=0.0)
    if peak < 1e-6:
        return samples
    gain = (10.0 ** (target_dbfs / 20.0)) / peak
    return [s * gain for s in samples]


def creamy_droplet(
    *,
    duration_ms: float,
    f0: float,
    f1: float,
    tau_ms: float,
    cutoff_hz: float = 1750.0,
    target_dbfs: float = -13.5,
) -> list[float]:
    n = int(round(SAMPLE_RATE * duration_ms / 1000.0))
    att_n = int(round(SAMPLE_RATE * 0.0055))
    tail_n = int(round(SAMPLE_RATE * 0.028))

    phase1 = 0.0
    phase2 = 0.0
    raw = []
    for i in range(n):
        t = i / SAMPLE_RATE
        u = i / max(1, n - 1)
        curve = 1.0 - (1.0 - u) ** 2.2
        freq = f0 + (f1 - f0) * curve

        phase1 += 2.0 * math.pi * freq / SAMPLE_RATE
        phase2 += 2.0 * math.pi * (freq * 1.995) / SAMPLE_RATE

        att = 0.5 * (1.0 - math.cos(math.pi * i / att_n)) if i < att_n else 1.0
        decay = math.exp(-t / (tau_ms / 1000.0))
        if i >= n - tail_n:
            ru = (n - 1 - i) / max(1, tail_n)
            rel = 0.5 * (1.0 - math.cos(math.pi * ru))
        else:
            rel = 1.0

        # Warm wooden marimba body + subtle airless creaminess on the 2nd harmonic
        sig = math.sin(phase1) + 0.16 * math.sin(phase2) * math.exp(-t / 0.026)
        raw.append(sig * att * decay * rel)

    warm = two_pole_lowpass(raw, cutoff_hz=cutoff_hz)
    out = normalize_peak_dbfs(warm, target_dbfs=target_dbfs)
    if out:
        out[0] = 0.0
        out[-1] = 0.0
    return out


def make_start_cue() -> list[float]:
    # Gentle rising creamy double-pop (like a soft macOS wooden droplet): F#4 -> B4
    first = creamy_droplet(duration_ms=72.0, f0=370.0, f1=440.0, tau_ms=26.0, cutoff_hz=1550.0, target_dbfs=-15.5)
    second = creamy_droplet(duration_ms=118.0, f0=494.0, f1=587.3, tau_ms=42.0, cutoff_hz=1800.0, target_dbfs=-13.0)
    offset = int(round(SAMPLE_RATE * 0.044))
    total = max(len(first), offset + len(second))
    mix = [0.0] * total
    for i, v in enumerate(first):
        mix[i] += v
    for i, v in enumerate(second):
        mix[offset + i] += v
    mix = normalize_peak_dbfs(mix, target_dbfs=-13.0)
    mix[0] = 0.0
    mix[-1] = 0.0
    return mix


def make_stop_cue() -> list[float]:
    # Gentle falling creamy velvet settle tap: B4 -> F#4
    first = creamy_droplet(duration_ms=68.0, f0=494.0, f1=415.0, tau_ms=24.0, cutoff_hz=1500.0, target_dbfs=-15.5)
    second = creamy_droplet(duration_ms=110.0, f0=370.0, f1=293.66, tau_ms=38.0, cutoff_hz=1350.0, target_dbfs=-13.5)
    offset = int(round(SAMPLE_RATE * 0.042))
    total = max(len(first), offset + len(second))
    mix = [0.0] * total
    for i, v in enumerate(first):
        mix[i] += v
    for i, v in enumerate(second):
        mix[offset + i] += v
    mix = normalize_peak_dbfs(mix, target_dbfs=-13.5)
    mix[0] = 0.0
    mix[-1] = 0.0
    return mix


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--out-dir", default="MBoardApp/Resources/Sounds")
    args = parser.parse_args()
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    start_path = out_dir / "cue_start.wav"
    stop_path = out_dir / "cue_stop.wav"
    write_pcm16_mono_wav(start_path, make_start_cue())
    write_pcm16_mono_wav(stop_path, make_stop_cue())
    print(f"Generated creamy cues: {start_path} ({start_path.stat().st_size} B), {stop_path} ({stop_path.stat().st_size} B)")


if __name__ == "__main__":
    main()
