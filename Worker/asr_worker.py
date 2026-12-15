#!/usr/bin/env python3
"""Managed local ASR & offline translation stdio JSON-lines worker for MBoard macOS.

Supports swappable local engines:
  - "nara":               YeeNyunn/nara-sar (INT8 ONNX acoustic + bilingual 6-gram LM)
  - "raj":                aungzaythant/Raj-0.6B (MLX 8-bit Qwen3-ASR)
  - "freococo":           MBoard original thura2/freococo-myanmar-asr-onnx (Burmese-only CTC)
  - "myanmar_translator": freococo/MyanmarTranslator-210M-Pro (MLX bidirectional en<->my)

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
_MY_WS_RE = re.compile(r"[ \t]+")
_MYANMAR_CHAR_RE = re.compile(r"[\u1000-\u109F\uAA60-\uAA7F]")
_LATIN_CHAR_RE = re.compile(r"[A-Za-z]")
_SENTENCE_SPLIT_RE = re.compile(r"(?<=[။.?!])\s*")
_INITIAL_PPID = os.getppid()
_WORKER_LOCK = threading.Lock()


def _clear_mlx_cache() -> None:
    try:
        import mlx.core as mx

        if hasattr(mx, "clear_cache"):
            mx.clear_cache()
        elif hasattr(mx, "metal") and hasattr(mx.metal, "clear_cache"):
            mx.metal.clear_cache()
    except Exception:
        pass


def _normalize_myanmar_text(text: str) -> str:
    return _MY_WS_RE.sub(
        " ", text.replace("\u103a\u1037", "\u1037\u103a").replace("\u1036\u102f", "\u102f\u1036")
    ).strip()


def _resolve_translation_direction(text: str, direction: str | None) -> str:
    d = (direction or "my2en").strip().lower()
    if d in ("my2en", "en2my"):
        return d
    my_count = len(_MYANMAR_CHAR_RE.findall(text))
    en_count = len(_LATIN_CHAR_RE.findall(text))
    if my_count > 0 and (en_count == 0 or my_count >= en_count * 0.35):
        return "my2en"
    return "en2my"


class _MyanmarTranslatorMLX:
    """Native Apple Silicon MLX inference for freococo/MyanmarTranslator-210M-Pro."""

    def __init__(self, model_dir: Path) -> None:
        import mlx.core as mx
        import mlx.nn as nn
        import sentencepiece as spm

        if not model_dir.is_dir():
            raise FileNotFoundError(f"Translator model directory not found: {model_dir}")
        weights_path = model_dir / "model.safetensors"
        tok_path = model_dir / "tokenizer.model"
        cfg_path = model_dir / "config.json"
        if not weights_path.is_file():
            raise FileNotFoundError(f"Missing model.safetensors in {model_dir}")
        if not tok_path.is_file():
            raise FileNotFoundError(f"Missing tokenizer.model in {model_dir}")

        cfg: dict[str, Any] = {}
        if cfg_path.is_file():
            cfg = json.loads(cfg_path.read_text(encoding="utf-8"))

        self.mx = mx
        self.nn = nn
        self.vocab_size = int(cfg.get("vocab_size", 65664))
        self.d_model = int(cfg.get("d_model", 768))
        self.n_heads = int(cfg.get("n_heads", 12))
        self.head_dim = self.d_model // self.n_heads
        self.enc_layers = int(cfg.get("enc_layers", 8))
        self.dec_layers = int(cfg.get("dec_layers", 8))
        self.max_seq_len = int(cfg.get("max_seq_len", 1024))
        self.unk_id = int(cfg.get("unk_token_id", 0))
        self.bos_id = int(cfg.get("bos_token_id", 1))
        self.eos_id = int(cfg.get("eos_token_id", 2))
        self.pad_id = int(cfg.get("pad_token_id", 3))
        self.tok_2my = int(cfg.get("2my_token_id", 65536))
        self.tok_2en = int(cfg.get("2en_token_id", 65537))
        self.out_vocab_limit = min(self.vocab_size, self.tok_2my, self.tok_2en)
        self.embed_scale = math.sqrt(self.d_model)
        self.attn_scale = self.head_dim ** -0.5

        self.sp = spm.SentencePieceProcessor(model_file=str(tok_path))

        raw_weights = mx.load(str(weights_path))
        self.w: dict[str, Any] = {
            k: (v.astype(mx.bfloat16) if v.dtype != mx.bfloat16 else v)
            for k, v in raw_weights.items()
        }
        self.embed_w = self.w["embed_tokens.weight"]
        self.lm_head_w = self.embed_w[: self.out_vocab_limit]

        inv_freq = 1.0 / (
            10000.0 ** (np.arange(0, self.head_dim, 2, dtype=np.float32) / self.head_dim)
        )
        t = np.arange(self.max_seq_len, dtype=np.float32)
        freqs = np.outer(t, inv_freq)
        self.cos_cached = mx.array(np.cos(freqs)[None, None, :, :]).astype(mx.bfloat16)
        self.sin_cached = mx.array(np.sin(freqs)[None, None, :, :]).astype(mx.bfloat16)

        # Warm up Metal kernels with a 1-token encode/decode pass
        self._translate_segment_ids([self.bos_id], direction="my2en", num_beams=1, max_new_tokens=2)

    def _apply_rope(self, x: Any, cos_slice: Any, sin_slice: Any) -> Any:
        # Exact strided-split + half-concat matching modeling_myanmartranslator.py
        x1 = x[..., 0::2]
        x2 = x[..., 1::2]
        return self.mx.concatenate(
            [x1 * cos_slice - x2 * sin_slice, x1 * sin_slice + x2 * cos_slice], axis=-1
        )

    def _encode(self, src_ids: list[int]) -> Any:
        mx = self.mx
        nn = self.nn
        w = self.w
        S = len(src_ids)
        src_t = mx.array([src_ids], dtype=mx.int32)
        x = self.embed_w[src_t] * self.embed_scale
        cos_s = self.cos_cached[:, :, :S, :]
        sin_s = self.sin_cached[:, :, :S, :]

        for i in range(self.enc_layers):
            h = mx.fast.rms_norm(x, w[f"encoder.{i}.norm1.weight"], 1e-6)
            qkv = h @ w[f"encoder.{i}.self_attn.qkv.weight"].T
            q, k, v = mx.split(qkv, 3, axis=-1)
            q = q.reshape(1, S, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            k = k.reshape(1, S, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            v = v.reshape(1, S, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            q = self._apply_rope(
                mx.fast.rms_norm(q, w[f"encoder.{i}.self_attn.q_norm.weight"], 1e-6),
                cos_s,
                sin_s,
            )
            k = self._apply_rope(
                mx.fast.rms_norm(k, w[f"encoder.{i}.self_attn.k_norm.weight"], 1e-6),
                cos_s,
                sin_s,
            )
            y = mx.fast.scaled_dot_product_attention(q, k, v, scale=self.attn_scale)
            y = y.transpose(0, 2, 1, 3).reshape(1, S, self.d_model)
            x = x + (y @ w[f"encoder.{i}.self_attn.out.weight"].T)

            h2 = mx.fast.rms_norm(x, w[f"encoder.{i}.norm2.weight"], 1e-6)
            gate, up = mx.split(h2 @ w[f"encoder.{i}.mlp.gate_up.weight"].T, 2, axis=-1)
            x = x + ((nn.silu(gate) * up) @ w[f"encoder.{i}.mlp.down.weight"].T)

        return mx.fast.rms_norm(x, w["enc_norm.weight"], 1e-6)

    def _precompute_cross_kv(self, enc_out: Any) -> list[tuple[Any, Any]]:
        mx = self.mx
        w = self.w
        S = enc_out.shape[1]
        cross_kv: list[tuple[Any, Any]] = []
        for i in range(self.dec_layers):
            kc, vc = mx.split(enc_out @ w[f"decoder.{i}.cross_attn.kv_proj.weight"].T, 2, axis=-1)
            kc = kc.reshape(1, S, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            vc = vc.reshape(1, S, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            kc = mx.fast.rms_norm(kc, w[f"decoder.{i}.cross_attn.k_norm.weight"], 1e-6)
            cross_kv.append((kc, vc))
        return cross_kv

    def _decode_step(
        self,
        cur_tok_ids: list[int],
        pos: int,
        k_caches: list[Any],
        v_caches: list[Any],
        cross_kv: list[tuple[Any, Any]],
        enc_seq_len: int,
    ) -> np.ndarray:
        mx = self.mx
        nn = self.nn
        w = self.w
        B = len(cur_tok_ids)
        cur_t = mx.array(cur_tok_ids, dtype=mx.int32)[:, None]
        x = self.embed_w[cur_t] * self.embed_scale
        cos_p = self.cos_cached[:, :, pos : pos + 1, :]
        sin_p = self.sin_cached[:, :, pos : pos + 1, :]

        for i in range(self.dec_layers):
            h1 = mx.fast.rms_norm(x, w[f"decoder.{i}.norm1.weight"], 1e-6)
            q, k_new, v_new = mx.split(h1 @ w[f"decoder.{i}.self_attn.qkv.weight"].T, 3, axis=-1)
            q = q.reshape(B, 1, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            k_new = k_new.reshape(B, 1, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            v_new = v_new.reshape(B, 1, self.n_heads, self.head_dim).transpose(0, 2, 1, 3)
            q = self._apply_rope(
                mx.fast.rms_norm(q, w[f"decoder.{i}.self_attn.q_norm.weight"], 1e-6),
                cos_p,
                sin_p,
            )
            k_new = self._apply_rope(
                mx.fast.rms_norm(k_new, w[f"decoder.{i}.self_attn.k_norm.weight"], 1e-6),
                cos_p,
                sin_p,
            )
            if pos == 0:
                k_all, v_all = k_new, v_new
            else:
                k_all = mx.concatenate([k_caches[i], k_new], axis=2)
                v_all = mx.concatenate([v_caches[i], v_new], axis=2)
            k_caches[i] = k_all
            v_caches[i] = v_all

            y_self = mx.fast.scaled_dot_product_attention(q, k_all, v_all, scale=self.attn_scale)
            y_self = y_self.transpose(0, 2, 1, 3).reshape(B, 1, self.d_model)
            x = x + (y_self @ w[f"decoder.{i}.self_attn.out.weight"].T)

            h2 = mx.fast.rms_norm(x, w[f"decoder.{i}.norm2.weight"], 1e-6)
            qc = (h2 @ w[f"decoder.{i}.cross_attn.q_proj.weight"].T).reshape(
                B, 1, self.n_heads, self.head_dim
            ).transpose(0, 2, 1, 3)
            qc = mx.fast.rms_norm(qc, w[f"decoder.{i}.cross_attn.q_norm.weight"], 1e-6)
            kc_1, vc_1 = cross_kv[i]
            kc_b = mx.broadcast_to(kc_1, (B, self.n_heads, enc_seq_len, self.head_dim))
            vc_b = mx.broadcast_to(vc_1, (B, self.n_heads, enc_seq_len, self.head_dim))
            y_cross = mx.fast.scaled_dot_product_attention(qc, kc_b, vc_b, scale=self.attn_scale)
            y_cross = y_cross.transpose(0, 2, 1, 3).reshape(B, 1, self.d_model)
            x = x + (y_cross @ w[f"decoder.{i}.cross_attn.out.weight"].T)

            h3 = mx.fast.rms_norm(x, w[f"decoder.{i}.norm3.weight"], 1e-6)
            gate, up = mx.split(h3 @ w[f"decoder.{i}.mlp.gate_up.weight"].T, 2, axis=-1)
            x = x + ((nn.silu(gate) * up) @ w[f"decoder.{i}.mlp.down.weight"].T)

        dec_out = mx.fast.rms_norm(x, w["dec_norm.weight"], 1e-6)[:, 0, :]
        logits = (dec_out @ self.lm_head_w.T).astype(mx.float32)
        mx.eval(logits)
        return np.array(logits, copy=False)

    def _translate_segment_ids(
        self,
        piece_ids: list[int],
        direction: str,
        num_beams: int = 2,
        max_new_tokens: int = 192,
        length_penalty: float = 0.85,
        rep_penalty: float = 1.12,
    ) -> list[int]:
        mx = self.mx
        dir_tok = self.tok_2my if direction == "en2my" else self.tok_2en
        max_src_toks = max(1, min(510, self.max_seq_len - 2))
        src_ids = [dir_tok] + piece_ids[:max_src_toks] + [self.eos_id]

        enc_out = self._encode(src_ids)
        cross_kv = self._precompute_cross_kv(enc_out)
        mx.eval(enc_out, *[kv for pair in cross_kv for kv in pair])

        k_caches: list[Any] = [None] * self.dec_layers
        v_caches: list[Any] = [None] * self.dec_layers
        # Each beam: (raw_score, token_seq_without_bos, is_finished, cache_row_idx)
        beams: list[tuple[float, list[int], bool, int]] = [(0.0, [], False, 0)]
        num_beams = max(1, min(4, int(num_beams)))
        max_new_tokens = max(1, min(self.max_seq_len - 2, int(max_new_tokens)))

        for pos in range(max_new_tokens):
            active = [(b_idx, sc, seq, cache_row) for b_idx, (sc, seq, done, cache_row) in enumerate(beams) if not done]
            if not active:
                break

            cur_toks = [seq[-1] if seq else self.bos_id for _, _, seq, _ in active]
            if pos > 0:
                needed_rows = [cache_row for _, _, _, cache_row in active]
                if len(needed_rows) != k_caches[0].shape[0] or needed_rows != list(range(len(needed_rows))):
                    idx_mx = mx.array(needed_rows, dtype=mx.int32)
                    k_caches = [mx.take(k_c, idx_mx, axis=0) for k_c in k_caches]
                    v_caches = [mx.take(v_c, idx_mx, axis=0) for v_c in v_caches]

            logits_np = self._decode_step(cur_toks, pos, k_caches, v_caches, cross_kv, len(src_ids))
            logits_np[:, [self.unk_id, self.pad_id, self.bos_id]] = -1e9

            candidates: list[tuple[float, list[int], bool, int]] = [
                (sc, seq, True, -1) for sc, seq, done, _ in beams if done
            ]

            k_top = min(logits_np.shape[1], max(2, num_beams * 2))
            for local_i, (_, sc, seq, _) in enumerate(active):
                row = logits_np[local_i].copy()
                if rep_penalty != 1.0 and seq:
                    seen = list(set(seq))
                    vals = row[seen]
                    row[seen] = np.where(vals > 0, vals / rep_penalty, vals * rep_penalty)
                max_val = float(np.max(row))
                log_probs = row - max_val - float(np.log(np.sum(np.exp(row - max_val))))
                top_idx = np.argpartition(log_probs, -k_top)[-k_top:]
                for tok_id_np in top_idx:
                    tok_id = int(tok_id_np)
                    new_sc = sc + float(log_probs[tok_id])
                    if tok_id == self.eos_id:
                        candidates.append((new_sc, seq, True, -1))
                    else:
                        candidates.append((new_sc, seq + [tok_id], False, local_i))

            candidates.sort(
                key=lambda item: item[0] / (max(1, len(item[1])) ** length_penalty),
                reverse=True,
            )
            beams = candidates[:num_beams]

            # Compact active cache rows for next step
            surviving_active = [item for item in beams if not item[2]]
            if not surviving_active:
                break
            gather_rows = [item[3] for item in surviving_active]
            idx_mx = mx.array(gather_rows, dtype=mx.int32)
            k_caches = [mx.take(k_c, idx_mx, axis=0) for k_c in k_caches]
            v_caches = [mx.take(v_c, idx_mx, axis=0) for v_c in v_caches]
            remapped: list[tuple[float, list[int], bool, int]] = []
            next_row = 0
            for sc, seq, done, _ in beams:
                if done:
                    remapped.append((sc, seq, True, -1))
                else:
                    remapped.append((sc, seq, False, next_row))
                    next_row += 1
            beams = remapped

        best = max(
            beams,
            key=lambda item: item[0] / (max(1, len(item[1])) ** length_penalty),
        )
        return [tok for tok in best[1] if tok < self.out_vocab_limit]

    def _chunk_paragraph(self, paragraph: str, max_tokens: int = 360) -> list[list[int]]:
        pieces = self.sp.encode_as_ids(paragraph)
        if not pieces:
            return []
        if len(pieces) <= max_tokens:
            return [pieces]

        segments = [seg.strip() for seg in _SENTENCE_SPLIT_RE.split(paragraph) if seg.strip()]
        if len(segments) <= 1:
            return [pieces[i : i + max_tokens] for i in range(0, len(pieces), max_tokens)]

        batches: list[list[int]] = []
        cur_ids: list[int] = []
        for seg in segments:
            seg_ids = self.sp.encode_as_ids(seg)
            if len(seg_ids) > max_tokens:
                if cur_ids:
                    batches.append(cur_ids)
                    cur_ids = []
                batches.extend(seg_ids[i : i + max_tokens] for i in range(0, len(seg_ids), max_tokens))
            elif len(cur_ids) + len(seg_ids) > max_tokens:
                if cur_ids:
                    batches.append(cur_ids)
                cur_ids = list(seg_ids)
            else:
                cur_ids.extend(seg_ids)
        if cur_ids:
            batches.append(cur_ids)
        return batches

    def translate(self, text: str, direction: str = "my2en", num_beams: int = 2) -> tuple[str, str]:
        resolved_dir = _resolve_translation_direction(text, direction)
        raw_lines = text.replace("\r\n", "\n").split("\n")
        out_lines: list[str] = []
        for line in raw_lines:
            cleaned = _normalize_myanmar_text(line) if resolved_dir == "my2en" else _MY_WS_RE.sub(" ", line).strip()
            if not cleaned:
                out_lines.append("")
                continue
            translated_chunks: list[str] = []
            for chunk_ids in self._chunk_paragraph(cleaned):
                max_new = min(320, max(48, int(len(chunk_ids) * 1.45) + 16))
                out_ids = self._translate_segment_ids(
                    chunk_ids,
                    direction=resolved_dir,
                    num_beams=num_beams,
                    max_new_tokens=max_new,
                )
                decoded = self.sp.decode_ids(out_ids).strip()
                if decoded:
                    translated_chunks.append(decoded)
            out_lines.append(" ".join(translated_chunks).strip())
        return "\n".join(out_lines).strip(), resolved_dir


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
        # Translator state (lives alongside active ASR engine to prevent model thrashing)
        self._translator: _MyanmarTranslatorMLX | None = None
        self._translator_dir: Path | None = None

    def unload(self, engine: str | None = None) -> dict[str, Any]:
        unload_all = engine is None
        target = engine
        cleared_mlx = False

        if unload_all or target == "nara":
            if self._nara_decoder is not None:
                try:
                    self._nara_decoder.close()
                except Exception:
                    pass
                self._nara_decoder = None
            self._nara_session = None
            self._nara_dir = None

        if unload_all or target == "raj":
            if self._raj_session is not None:
                self._raj_session = None
                self._raj_dir = None
                cleared_mlx = True

        if unload_all or target == "freococo":
            self._freococo_session = None
            self._freococo_vocab = None
            self._freococo_path = None

        if unload_all or target == "myanmar_translator":
            if self._translator is not None:
                self._translator = None
                self._translator_dir = None
                cleared_mlx = True

        if cleared_mlx:
            _clear_mlx_cache()

        if unload_all or target == self.active_engine:
            self.active_engine = None

        gc.collect()
        return {"loaded": False, "active_engine": self.active_engine, "rss_mb": _rss_mb()}

    def _ensure_exclusive(self, engine: str) -> None:
        if self.active_engine is not None and self.active_engine != engine:
            self.unload(self.active_engine)
        elif self.active_engine == engine:
            # Reloading the same engine slot with a different model directory must unload first.
            self.unload(engine)

    # ---- MyanmarTranslator (MLX) ----

    def _ensure_translator(self, model_dir: Path) -> tuple[float, bool]:
        if self._translator is not None and self._translator_dir == model_dir:
            return 0.0, False
        if self._translator is not None:
            self.unload("myanmar_translator")
        t0 = time.perf_counter()
        translator = _MyanmarTranslatorMLX(model_dir)
        self._translator = translator
        self._translator_dir = model_dir
        return round((time.perf_counter() - t0) * 1000.0, 1), True

    def _translate_text(
        self,
        text: str,
        model_dir: Path,
        direction: str = "my2en",
        num_beams: int = 2,
    ) -> tuple[str, str, float, bool]:
        load_ms, did_load = self._ensure_translator(model_dir)
        cleaned = (text or "").strip()
        if not cleaned:
            return "", _resolve_translation_direction("", direction), load_ms, did_load
        translated, resolved_dir = self._translator.translate(
            cleaned,
            direction=direction,
            num_beams=num_beams,
        )
        return translated, resolved_dir, load_ms, did_load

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
                model_path, vocab_path = self._resolve_freococo_paths(req, models_root)
                load_ms, did_load = self._ensure_freococo(model_path, vocab_path)
            elif engine == "myanmar_translator":
                model_dir = Path(req.get("model_dir") or (models_root / "myanmar-translator-210m-pro"))
                load_ms, did_load = self._ensure_translator(model_dir)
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

        if cmd == "translate":
            t_start = time.perf_counter()
            model_dir = Path(req.get("model_dir") or (models_root / "myanmar-translator-210m-pro"))
            text_in = str(req.get("text") or "")
            direction = str(req.get("direction") or "my2en")
            num_beams = int(req.get("num_beams") or 2)
            translated, resolved_dir, load_ms, did_load = self._translate_text(
                text_in,
                model_dir=model_dir,
                direction=direction,
                num_beams=num_beams,
            )
            total_ms = round((time.perf_counter() - t_start) * 1000.0, 1)
            infer_ms = round(max(0.0, total_ms - load_ms), 1)
            return {
                "id": req_id,
                "ok": True,
                "engine": "myanmar_translator",
                "text": translated,
                "direction": resolved_dir,
                "load_ms": load_ms,
                "did_load": did_load,
                "infer_ms": infer_ms,
                "elapsed_ms": total_ms,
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
                model_path, vocab_path = self._resolve_freococo_paths(req, models_root)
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

    @staticmethod
    def _resolve_freococo_paths(req: dict[str, Any], models_root: Path) -> tuple[Path, Path]:
        default_vocab = Path(
            req.get("vocab_path")
            or (Path(__file__).resolve().parent / "freococo_vocab.json")
        )
        if req.get("model_path"):
            return Path(req["model_path"]), default_vocab

        if req.get("model_dir"):
            custom_dir = Path(req["model_dir"])
            preferred_onnx = custom_dir / "freococo.onnx"
            if preferred_onnx.is_file():
                model_path = preferred_onnx
            else:
                onnx_files = sorted(custom_dir.glob("*.onnx"))
                model_path = onnx_files[0] if onnx_files else preferred_onnx

            vocab_files = sorted(custom_dir.glob("*vocab*.json"))
            vocab_path = vocab_files[0] if vocab_files else default_vocab
            return model_path, vocab_path

        return models_root / "freococo" / "freococo.onnx", default_vocab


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
