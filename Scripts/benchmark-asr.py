#!/usr/bin/env python3
"""M0 M1 Benchmark Gate: Compares Nara SAR vs Raj-0.6B MLX vs Freococo ONNX."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
import uuid
import wave
from pathlib import Path

SUPPORT_DIR = Path.home() / "Library" / "Application Support" / "MBoard"
VENV_PY = SUPPORT_DIR / "asr-venv" / "bin" / "python"
WORKER_PATH = Path(__file__).resolve().parent.parent / "Worker" / "asr_worker.py"


def _make_speech_wav(text: str, out_wav: Path, target_seconds: float | None = None) -> float:
    with tempfile.NamedTemporaryFile(suffix=".aiff", delete=False) as tf:
        aiff_path = Path(tf.name)
    try:
        subprocess.run(["say", "-o", str(aiff_path), text], check=True)
        subprocess.run(
            [
                "afconvert",
                "-f",
                "WAVE",
                "-d",
                "LEI16@16000",
                "-c",
                "1",
                str(aiff_path),
                str(out_wav),
            ],
            check=True,
        )
    finally:
        aiff_path.unlink(missing_ok=True)

    if target_seconds is not None:
        with wave.open(str(out_wav), "rb") as wf:
            frames = wf.readframes(wf.getnframes())
        target_bytes = int(target_seconds * 16000) * 2
        if len(frames) < target_bytes:
            # Repeat with brief pause until target duration is reached
            pause = b"\x00" * (16000 * 2 // 2)
            buf = bytearray()
            while len(buf) < target_bytes:
                buf.extend(frames)
                buf.extend(pause)
            frames = bytes(buf[:target_bytes])
        else:
            frames = frames[:target_bytes]
        with wave.open(str(out_wav), "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(16000)
            wf.writeframes(frames)

    with wave.open(str(out_wav), "rb") as wf:
        return wf.getnframes() / float(wf.getframerate())


def _make_silence_wav(seconds: float, out_wav: Path) -> None:
    with wave.open(str(out_wav), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(16000)
        wf.writeframes(b"\x00" * int(seconds * 16000 * 2))


def _rpc(proc: subprocess.Popen[str], payload: dict) -> dict:
    payload = {"id": str(uuid.uuid4())[:8], **payload}
    assert proc.stdin is not None and proc.stdout is not None
    proc.stdin.write(json.dumps(payload) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    if not line:
        stderr_tail = proc.stderr.read() if proc.stderr else ""
        raise RuntimeError(f"Worker exited prematurely. stderr:\n{stderr_tail}")
    resp = json.loads(line)
    if not resp.get("ok"):
        raise RuntimeError(f"Worker error for {payload}: {resp}")
    return resp


def main() -> int:
    if not VENV_PY.is_file():
        print(f"Missing venv python at {VENV_PY}. Run Scripts/setup-asr-runtime.sh first.", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        clip_3s = tmp / "speech_3s.wav"
        clip_10s = tmp / "speech_10s.wav"
        clip_sil = tmp / "silence_2s.wav"

        d3 = _make_speech_wav(
            "Good morning team, let us review the pull request and push to main.",
            clip_3s,
            target_seconds=3.5,
        )
        d10 = _make_speech_wav(
            "Today we are benchmarking local speech recognition models on Apple M1 with eight gigabytes of memory. "
            "Testing mixed technical terms like OpenRouter, SwiftUI, and macOS.",
            clip_10s,
            target_seconds=10.0,
        )
        _make_silence_wav(2.0, clip_sil)
        print(f"Generated test clips: {d3:.2f}s, {d10:.2f}s, 2.00s silence")

        proc = subprocess.Popen(
            [str(VENV_PY), str(WORKER_PATH)],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            bufsize=1,
        )
        try:
            ping = _rpc(proc, {"cmd": "ping"})
            print(f"Worker ping OK (baseline RSS={ping['rss_mb']} MB)")

            results = {}
            for engine in ["nara", "raj", "freococo"]:
                print(f"\n=== Benchmarking engine: {engine} ===")
                warm = _rpc(proc, {"cmd": "warmup", "engine": engine})
                r3 = _rpc(proc, {"cmd": "transcribe", "engine": engine, "wav_path": str(clip_3s)})
                r10 = _rpc(proc, {"cmd": "transcribe", "engine": engine, "wav_path": str(clip_10s)})
                rsil = _rpc(proc, {"cmd": "transcribe", "engine": engine, "wav_path": str(clip_sil)})
                unload = _rpc(proc, {"cmd": "unload", "engine": engine})

                summary = {
                    "cold_load_ms": warm["load_ms"],
                    "rss_after_load_mb": warm["rss_mb"],
                    "warm_3s_ms": r3["infer_ms"],
                    "warm_3s_rtf": round(r3["infer_ms"] / (d3 * 1000.0), 3),
                    "warm_3s_text": r3["text"],
                    "warm_10s_ms": r10["infer_ms"],
                    "warm_10s_rtf": round(r10["infer_ms"] / (d10 * 1000.0), 3),
                    "warm_10s_text": r10["text"],
                    "silence_text": rsil["text"],
                    "peak_rss_mb": max(warm["rss_mb"], r3["rss_mb"], r10["rss_mb"]),
                    "rss_after_unload_mb": unload["rss_mb"],
                }
                results[engine] = summary
                print(json.dumps(summary, ensure_ascii=False, indent=2))

            _rpc(proc, {"cmd": "shutdown"})
            proc.wait(timeout=5)
            print("\n=== BENCHMARK COMPLETE ===")
            print(json.dumps(results, ensure_ascii=False, indent=2))
            return 0
        finally:
            if proc.poll() is None:
                proc.kill()


if __name__ == "__main__":
    raise SystemExit(main())
