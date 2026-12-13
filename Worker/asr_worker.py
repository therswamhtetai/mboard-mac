#!/usr/bin/env python3
"""Managed local ASR stdio JSON-lines worker for MBoard macOS.

Supports three swappable local engines (one kept warm in memory at a time):
  - "nara":     YeeNyunn/nara-sar (INT8 ONNX acoustic + bilingual 6-gram LM)
  - "raj":      aungzaythant/Raj-0.6B (MLX 8-bit Qwen3-ASR)
  - "freococo": MBoard original thura2/freococo-myanmar-asr-onnx (Burmese-only CTC)

Protocol:
  Reads one JSON object per line from stdin and writes one JSON object per line
  to the saved stdout file descriptor. All diagnostics and third-party logs are
  routed to stderr so stdout never carries non-JSON bytes.
"""

from __future__ import annotations

import os
import sys

# Isolate fd 1 strictly for JSON responses before importing MLX/ONNX Runtime.
_JSON_FD = os.dup(1)
os.dup2(2, 1)
_JSON_OUT = os.fdopen(_JSON_FD, "w", encoding="utf-8", buffering=1)
sys.stdout = sys.stderr

import ctypes
import ctypes.util
import gc
import hashlib
import json
import math
import re
import threading
import time
import types
import wave
from pathlib import Path
from typing import Any

import numpy as np

_NARA_PINNED_PY_SHA256 = {
    "sar_decoder.py": "34325facd721859501b32419aadb6b77f990ce4d7ef28f5ee33c7c4bb410a1b3",
    "sar_syllables.py": "09c3a770b1d2f3d2adc42a8c90124dafdb6346ceb093fa8965c79b6a9b267a94",
}

_ASR_PREFIX_RE = re.compile(r"^\s*language\s+[^<]*<asr_text>\s*", re.IGNORECASE)
_INITIAL_PPID = os.getppid()
_WORKER_LOCK = threading.Lock()


def _emit(payload: dict[str, Any]) -> None:
    _JSON_OUT.write(json.dumps(payload, ensure_ascii=False) + "\n")
    _JSON_OUT.flush()


def _log(msg: str) -> None:
    sys.stderr.write(f"[asr_worker] {msg}\n")
    sys.stderr.flush()


def _rss_mb() -> float:
    """Return current resident set size (MB) on macOS via mach_task_basic_info."""
    try:
        libc = ctypes.CDLL(ctypes.util.find_library("System") or "/usr/lib/libSystem.B.dylib")

        class _TimeValue(ctypes.Structure):
            _fields_ = [("seconds", ctypes.c_int32), ("microseconds", ctypes.c_int32)]

        class _MachTaskBasicInfo(ctypes.Structure):
            _fields_ = [
                ("virtual_size", ctypes.c_uint64),
                ("resident_size", ctypes.c_uint64),
                ("resident_size_max", ctypes.c_uint64),
                ("user_time", _TimeValue),
                ("system_time", _TimeValue),
                ("policy", ctypes.c_int32),
                ("suspend_count", ctypes.c_int32),
            ]

        MACH_TASK_BASIC_INFO = 20
        info = _MachTaskBasicInfo()
        count = ctypes.c_uint32(ctypes.sizeof(info) // 4)
        task = libc.mach_task_self()
        kr = libc.task_info(task, MACH_TASK_BASIC_INFO, ctypes.byref(info), ctypes.byref(count))
        if kr == 0:
            return round(info.resident_size / (1024 * 1024), 1)
    except Exception:
        pass
    import resource

    return round(resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / (1024 * 1024), 1)


def _start_parent_watchdog() -> None:
    def _watch() -> None:
        while True:
            time.sleep(2.0)
            ppid = os.getppid()
            if ppid != _INITIAL_PPID or ppid <= 1:
                _log("Parent process exited; shutting down worker.")
                os._exit(0)

    t = threading.Thread(target=_watch, name="parent-watchdog", daemon=True)
    t.start()


def _default_models_root() -> Path:
    return Path.home() / "Library" / "Application Support" / "MBoard" / "models"


def _read_wav_16k_mono(wav_path: Path) -> np.ndarray:
    if not wav_path.is_file():
        raise FileNotFoundError(f"Audio file not found: {wav_path}")
    with wave.open(str(wav_path), "rb") as wf:
        channels = wf.getnchannels()
        sampwidth = wf.getsampwidth()
        rate = wf.getframerate()
        nframes = wf.getnframes()
        raw = wf.readframes(nframes)

    if sampwidth == 2:
        pcm = np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    elif sampwidth == 4:
        pcm = np.frombuffer(raw, dtype="<i4").astype(np.float32) / 2147483648.0
    elif sampwidth == 1:
        pcm = (np.frombuffer(raw, dtype=np.uint8).astype(np.float32) - 128.0) / 128.0
    else:
        raise ValueError(f"Unsupported WAV sample width: {sampwidth} bytes")

    if channels > 1:
        pcm = pcm.reshape(-1, channels).mean(axis=1, dtype=np.float64).astype(np.float32)

    if rate != 16000 and len(pcm) > 0:
        out_len = max(1, int(len(pcm) * 16000 / rate))
        positions = np.arange(out_len, dtype=np.float64) * (rate / 16000.0)
        low = np.minimum(positions.astype(np.int64), len(pcm) - 1)
        high = np.minimum(low + 1, len(pcm) - 1)
        frac = (positions - low).astype(np.float32)
        pcm = pcm[low] * (1.0 - frac) + pcm[high] * frac

    if not np.isfinite(pcm).all():
        raise ValueError("WAV contains non-finite samples")
    return pcm.astype(np.float32, copy=False)


def _split_quiet_chunks(
    samples: np.ndarray,
    max_samples: int,
    search_back: int = 32000,
    min_chunk: int = 128000,
    tail_merge: int = 4000,
) -> list[tuple[int, int]]:
    out: list[tuple[int, int]] = []
    n = len(samples)
    start = 0
    while start < n:
        end = min(start + max_samples, n)
        if end < n and (end - start) > search_back:
            limit = end
            quietest = math.inf
            best = end
            for at in range(limit - search_back, limit - 3200 + 1, 320):
                window = samples[at : at + 3200].astype(np.float64)
                energy = float(np.sum(window * window))
                if energy < quietest:
                    quietest = energy
                    best = max(start + min(min_chunk, max_samples), at + 1600)
            end = min(best, start + max_samples)
        if n - end < tail_merge:
            end = n
        if end <= start:
            end = min(start + max_samples, n)
        out.append((start, end))
        start = end
    return out


class _EngineManager:
    def __init__(self) -> None:
        self.active_engine: str | None = None
        # Nara state
        self._nara_session: Any = None
        self._nara_decoder: Any = None
        self._nara_dir: Path | None = None
        # Raj state
        self._raj_session: Any = None
        self._raj_dir: Path | None = None
        # Freococo state
        self._freococo_session: Any = None
        self._freococo_vocab: dict[int, str] | None = None
        self._freococo_input_name: str = "audio"
        self._freococo_output_name: str = "ids"
        self._freococo_path: Path | None = None

    def unload(self, engine: str | None = None) -> dict[str, Any]:
        target = engine or self.active_engine
        if target in (None, "nara"):
            if self._nara_decoder is not None:
                try:
                    self._nara_decoder.close()
                except Exception:
                    pass
                self._nara_decoder = None
            self._nara_session = None
            self._nara_dir = None

        if target in (None, "raj"):
            if self._raj_session is not None:
                self._raj_session = None
                self._raj_dir = None
                try:
                    import mlx.core as mx

                    if hasattr(mx, "clear_cache"):
                        mx.clear_cache()
                    elif hasattr(mx, "metal") and hasattr(mx.metal, "clear_cache"):
                        mx.metal.clear_cache()
                except Exception:
                    pass

        if target in (None, "freococo"):
            self._freococo_session = None
            self._freococo_vocab = None
            self._freococo_path = None

        if engine is None or engine == self.active_engine:
            self.active_engine = None

        gc.collect()
        return {"loaded": False, "active_engine": self.active_engine, "rss_mb": _rss_mb()}

    def _ensure_exclusive(self, engine: str) -> None:
        if self.active_engine is not None and self.active_engine != engine:
            self.unload(self.active_engine)

    # ---- Nara SAR ----

    def _ensure_nara(self, model_dir: Path) -> tuple[float, bool]:
        if (
            self.active_engine == "nara"
            and self._nara_session is not None
            and self._nara_decoder is not None
            and self._nara_dir == model_dir
        ):
            return 0.0, False

        self._ensure_exclusive("nara")
        t0 = time.perf_counter()
        if not model_dir.is_dir():
            raise FileNotFoundError(f"Nara SAR model directory not found: {model_dir}")

        metadata = json.loads((model_dir / "sar.json").read_text(encoding="utf-8"))
        expected = {
            "checkpoint": "run3-step_6000",
            "sampleRate": 16000,
            "blankId": 0,
            "vocabSize": 9865,
            "beam": 16,
            "topk": 10,
            "alpha": 0.6,
            "beta": 0,
        }
        for key, value in expected.items():
            if metadata.get(key) != value:
                raise ValueError(f"Unexpected Nara SAR sar.json field {key}={metadata.get(key)}")

        import onnxruntime as ort

        syllables_mod = self._load_verified_module(
            "sar_syllables",
            model_dir / "sar_syllables.py",
            _NARA_PINNED_PY_SHA256["sar_syllables.py"],
        )
        # Replace module before importing sar_decoder so it resolves our SHA-verified module directly
        # without ever adding the writable model directory to sys.path.
        sys.modules["sar_syllables"] = syllables_mod
        decoder_mod = self._load_verified_module(
            "sar_decoder",
            model_dir / "sar_decoder.py",
            _NARA_PINNED_PY_SHA256["sar_decoder.py"],
        )
        Decoder = decoder_mod.Decoder

        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 4
        opts.inter_op_num_threads = 1
        session = ort.InferenceSession(
            str(model_dir / "onnx" / "acoustic.onnx"),
            opts,
            providers=["CPUExecutionProvider"],
        )
        decoder = Decoder(model_dir)

        # Warmup ORT kernels cleanly with a tiny non-zero synthetic frame
        dummy = np.zeros((1, 8000), dtype=np.float32)
        session.run(None, {"audio": dummy})

        self._nara_session = session
        self._nara_decoder = decoder
        self._nara_dir = model_dir
        self.active_engine = "nara"
        return round((time.perf_counter() - t0) * 1000.0, 1), True

    @staticmethod
    def _load_verified_module(name: str, file_path: Path, expected_sha256: str) -> types.ModuleType:
        if not file_path.is_file():
            raise FileNotFoundError(f"Missing Nara decoder file: {file_path}")
        raw_bytes = file_path.read_bytes()
        got_sha = hashlib.sha256(raw_bytes).hexdigest().lower()
        if got_sha != expected_sha256.lower():
            raise ValueError(
                f"Integrity check failed for {file_path.name}: got {got_sha}, expected {expected_sha256}"
            )
        module = types.ModuleType(name)
        module.__file__ = str(file_path)
        sys.modules[name] = module
        try:
            code = compile(raw_bytes.decode("utf-8"), str(file_path), "exec")
            exec(code, module.__dict__)
        except Exception:
            sys.modules.pop(name, None)
            raise
        return module

    @staticmethod
    def _nara_normalize(samples: np.ndarray) -> np.ndarray:
        values = samples.astype(np.float64)
        values -= values.mean()
        return (values / math.sqrt(float(np.mean(values * values)) + 1e-5)).astype(np.float32)

    @staticmethod
    def _nara_top_rows(logits: np.ndarray):
        for row in logits:
            ids = np.argsort(-row, kind="stable")[:10]
            yield [(int(idx), float(row[idx])) for idx in ids]

    def _transcribe_nara(self, samples: np.ndarray, model_dir: Path) -> tuple[str, float, bool]:
        load_ms, did_load = self._ensure_nara(model_dir)
        if len(samples) < 4000:
            return "", load_ms, did_load

        parts: list[str] = []
        for start, end in _split_quiet_chunks(samples, max_samples=160000):
            chunk = samples[start:end]
            if len(chunk) < 1600:
                continue
            values = self._nara_normalize(chunk)
            if len(values) > 168000:
                raise ValueError("Audio chunk exceeds Nara SAR model bounds")
            if np.any(np.abs(values) > 1e-5):
                logits = self._nara_session.run(None, {"audio": values[None]})[0][0]
                if logits.ndim != 2 or logits.shape[1] != 9865 or not np.isfinite(logits).all():
                    raise ValueError("Nara SAR returned invalid acoustic output")
                text = self._nara_decoder.decode(self._nara_top_rows(logits)).strip()
                if text:
                    parts.append(text)
        return " ".join(parts).strip(), load_ms, did_load

    # ---- Raj-0.6B MLX ----

    def _ensure_raj(self, model_dir: Path) -> tuple[float, bool]:
        if self.active_engine == "raj" and self._raj_session is not None and self._raj_dir == model_dir:
            return 0.0, False

        self._ensure_exclusive("raj")
        t0 = time.perf_counter()
        if not model_dir.is_dir():
            raise FileNotFoundError(f"Raj-0.6B MLX model directory not found: {model_dir}")

        from mlx_qwen3_asr import Session

        session = Session(model=str(model_dir))
        # Compile Metal shaders once with a tiny 0.5s buffer
        session.transcribe((np.zeros(8000, dtype=np.float32), 16000), max_new_tokens=8)

        self._raj_session = session
        self._raj_dir = model_dir
        self.active_engine = "raj"
        return round((time.perf_counter() - t0) * 1000.0, 1), True

    @staticmethod
    def _clean_raj_text(text: str) -> str:
        cleaned = _ASR_PREFIX_RE.sub("", text or "")
        return cleaned.strip()

    def _transcribe_raj(
        self,
        samples: np.ndarray,
        model_dir: Path,
        language: str | None = None,
    ) -> tuple[str, float, bool]:
        load_ms, did_load = self._ensure_raj(model_dir)
        if len(samples) < 4000:
            return "", load_ms, did_load

        # Qwen3-ASR handles up to ~30s chunks well; split cleanly for long recordings
        parts: list[str] = []
        for start, end in _split_quiet_chunks(
            samples,
            max_samples=448000,  # 28s at 16 kHz
            search_back=48000,
            min_chunk=320000,
            tail_merge=8000,
        ):
            chunk = samples[start:end]
            if len(chunk) < 4000:
                continue
            kwargs: dict[str, Any] = {}
            if language:
                kwargs["language"] = language
            result = self._raj_session.transcribe((chunk, 16000), **kwargs)
            text = self._clean_raj_text(getattr(result, "text", ""))
            if text:
                parts.append(text)
        return " ".join(parts).strip(), load_ms, did_load

    # ---- Freococo (MBoard Original, Burmese-only) ----

    def _ensure_freococo(self, model_path: Path, vocab_path: Path) -> tuple[float, bool]:
        if (
            self.active_engine == "freococo"
            and self._freococo_session is not None
            and self._freococo_path == model_path
        ):
            return 0.0, False

        self._ensure_exclusive("freococo")
        t0 = time.perf_counter()
        if not model_path.is_file():
            raise FileNotFoundError(f"Freococo ONNX model not found: {model_path}")
        if not vocab_path.is_file():
            raise FileNotFoundError(f"Freococo vocab.json not found: {vocab_path}")

        mapping = json.loads(vocab_path.read_text(encoding="utf-8"))
        vocab = {int(v): str(k) for k, v in mapping.items()}

        import onnxruntime as ort

        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 2
        opts.inter_op_num_threads = 1
        session = ort.InferenceSession(str(model_path), opts, providers=["CPUExecutionProvider"])

        inputs = session.get_inputs()
        outputs = session.get_outputs()
        self._freococo_input_name = inputs[0].name if inputs else "audio"
        self._freococo_output_name = outputs[0].name if outputs else "ids"

        # Warmup with 0.5s buffer
        session.run(
            [self._freococo_output_name],
            {self._freococo_input_name: np.zeros((1, 8000), dtype=np.float32)},
        )

        self._freococo_session = session
        self._freococo_vocab = vocab
        self._freococo_path = model_path
        self.active_engine = "freococo"
        return round((time.perf_counter() - t0) * 1000.0, 1), True

    def _transcribe_freococo(
        self,
        samples: np.ndarray,
        model_path: Path,
        vocab_path: Path,
    ) -> tuple[str, float, bool]:
        load_ms, did_load = self._ensure_freococo(model_path, vocab_path)
        if len(samples) < 7200:  # matches MBoard's 0.45s minimum
            return "", load_ms, did_load

        syllables: list[str] = []
        for start, end in _split_quiet_chunks(
            samples,
            max_samples=320000,  # 20s ceiling matching upstream freococo
            search_back=32000,
            min_chunk=240000,
            tail_merge=7200,
        ):
            chunk = samples[start:end]
            if len(chunk) < 7200:
                continue
            out = self._freococo_session.run(
                [self._freococo_output_name],
                {self._freococo_input_name: chunk[None]},
            )[0]
            arr = np.asarray(out)
            if arr.ndim >= 2 and arr.shape[-1] == len(self._freococo_vocab):
                # Logits fallback if model ever exports logits instead of argmax ids
                frame_ids = np.argmax(arr.reshape(-1, arr.shape[-1]), axis=-1).tolist()
            else:
                frame_ids = arr.reshape(-1).astype(np.int64).tolist()

            prev = -1
            for fid in frame_ids:
                if fid != prev and fid != 0:
                    if fid == 1:
                        syllables.append("\uFFFD")
                    else:
                        tok = self._freococo_vocab.get(fid)
                        if tok is not None:
                            syllables.append(tok)
                prev = fid

        return "".join(syllables).strip(), load_ms, did_load

    # ---- Dispatch ----

    def handle(self, req: dict[str, Any]) -> dict[str, Any]:
        req_id = req.get("id", "")
        cmd = req.get("cmd")
        engine = (req.get("engine") or "nara").lower()
        models_root = Path(req.get("models_root") or _default_models_root())

        if cmd == "ping":
            return {
                "id": req_id,
                "ok": True,
                "active_engine": self.active_engine,
                "loaded": self.active_engine is not None,
                "rss_mb": _rss_mb(),
            }

        if cmd == "unload":
            target_engine = req.get("engine")
            res = self.unload(target_engine.lower() if isinstance(target_engine, str) else None)
            return {"id": req_id, "ok": True, **res}

        if cmd == "warmup":
            if engine == "nara":
                model_dir = Path(req.get("model_dir") or (models_root / "nara-sar"))
                load_ms, did_load = self._ensure_nara(model_dir)
            elif engine == "raj":
                model_dir = Path(req.get("model_dir") or (models_root / "raj-0.6b-mlx"))
                load_ms, did_load = self._ensure_raj(model_dir)
            elif engine == "freococo":
                model_path = Path(req.get("model_path") or (models_root / "freococo" / "freococo.onnx"))
                vocab_path = Path(
                    req.get("vocab_path")
                    or (Path(__file__).resolve().parent / "freococo_vocab.json")
                )
                load_ms, did_load = self._ensure_freococo(model_path, vocab_path)
            else:
                raise ValueError(f"Unknown engine: {engine}")

            return {
                "id": req_id,
                "ok": True,
                "engine": engine,
                "loaded": True,
                "did_load": did_load,
                "load_ms": load_ms,
                "rss_mb": _rss_mb(),
            }

        if cmd == "transcribe":
            wav_path = Path(req["wav_path"])
            t_start = time.perf_counter()
            samples = _read_wav_16k_mono(wav_path)
            audio_sec = round(len(samples) / 16000.0, 3)

            if engine == "nara":
                model_dir = Path(req.get("model_dir") or (models_root / "nara-sar"))
                text, load_ms, did_load = self._transcribe_nara(samples, model_dir)
            elif engine == "raj":
                model_dir = Path(req.get("model_dir") or (models_root / "raj-0.6b-mlx"))
                text, load_ms, did_load = self._transcribe_raj(
                    samples, model_dir, language=req.get("language")
                )
            elif engine == "freococo":
                model_path = Path(req.get("model_path") or (models_root / "freococo" / "freococo.onnx"))
                vocab_path = Path(
                    req.get("vocab_path")
                    or (Path(__file__).resolve().parent / "freococo_vocab.json")
                )
                text, load_ms, did_load = self._transcribe_freococo(samples, model_path, vocab_path)
            else:
                raise ValueError(f"Unknown engine: {engine}")

            total_ms = round((time.perf_counter() - t_start) * 1000.0, 1)
            infer_ms = round(max(0.0, total_ms - load_ms), 1)
            return {
                "id": req_id,
                "ok": True,
                "engine": engine,
                "text": text,
                "audio_sec": audio_sec,
                "load_ms": load_ms,
                "did_load": did_load,
                "infer_ms": infer_ms,
                "elapsed_ms": total_ms,
                "rss_mb": _rss_mb(),
            }

        if cmd == "shutdown":
            self.unload(None)
            return {"id": req_id, "ok": True, "shutdown": True}

        raise ValueError(f"Unknown command: {cmd}")


def main() -> int:
    _start_parent_watchdog()
    manager = _EngineManager()
    _log(f"Started (pid={os.getpid()}, ppid={_INITIAL_PPID}, rss={_rss_mb()} MB)")

    for raw_line in sys.stdin:
        line = raw_line.strip()
        if not line:
            continue
        req_id = ""
        try:
            req = json.loads(line)
            req_id = req.get("id", "")
            with _WORKER_LOCK:
                resp = manager.handle(req)
            _emit(resp)
            if req.get("cmd") == "shutdown":
                return 0
        except Exception as exc:
            _log(f"Error handling request {req_id!r}: {exc!r}")
            _emit({"id": req_id, "ok": False, "error": str(exc)})

    manager.unload(None)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
