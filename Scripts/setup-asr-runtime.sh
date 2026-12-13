#!/usr/bin/env bash
# Sets up the isolated MBoard local ASR runtime & verified model weights in:
#   ~/Library/Application Support/MBoard/
# Downloads from pinned immutable HuggingFace revisions with pinned SHA-256 verification
# and atomic staged publishing:
#   1. YeeNyunn/nara-sar @ d3c838894d9be4f4e8195a7abccaf00ebeb407ef (~429 MB)
#   2. aungzaythant/Raj-0.6B @ 92b89bafb8b48fe47857665ca834390b7303c7d8 (~970 MB)
#   3. thura2/freococo-myanmar-asr-onnx @ e5041e673745d9fcd62872710820c22d8ccb9307 (~78 MB)
#
# Usage:
#   bash Scripts/setup-asr-runtime.sh [--only-nara | --only-raj | --only-freococo | --runtime-only | --nara-only | --skip-raj | --skip-freococo | --skip-nara | --fast-runtime-check]

set -euo pipefail
list_descendants() {
  local parent="$1"
  local child
  for child in $(pgrep -P "$parent" 2>/dev/null || true); do
    list_descendants "$child"
    printf '%s\n' "$child"
  done
}
cleanup_on_signal() {
  local code="$1"
  set +e
  trap '' INT TERM
  local descendants pid any_alive waited=0
  descendants=$(list_descendants "$$")
  for pid in $descendants; do
    kill -TERM "$pid" 2>/dev/null || true
  done
  while [ "$waited" -lt 15 ]; do
    any_alive=0
    for pid in $descendants; do
      if kill -0 "$pid" 2>/dev/null; then
        any_alive=1
        break
      fi
    done
    [ "$any_alive" -eq 0 ] && break
    sleep 0.1
    waited=$((waited + 1))
  done
  for pid in $descendants; do
    if kill -0 "$pid" 2>/dev/null; then
      kill -KILL "$pid" 2>/dev/null || true
    fi
  done
  wait 2>/dev/null || true
  exit "$code"
}
trap 'cleanup_on_signal 130' INT
trap 'cleanup_on_signal 143' TERM

run_interruptible() {
  "$@" &
  wait $!
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LOCK_FILE="$SCRIPT_DIR/asr-requirements.lock"
SUPPORT_DIR="$HOME/Library/Application Support/MBoard"
VENV_DIR="$SUPPORT_DIR/asr-venv"
MODELS_DIR="$SUPPORT_DIR/models"
NARA_DIR="$MODELS_DIR/nara-sar"
RAJ_DIR="$MODELS_DIR/raj-0.6b-mlx"
FREOCOCO_DIR="$MODELS_DIR/freococo"

INSTALL_NARA=1
INSTALL_RAJ=1
INSTALL_FREOCOCO=1
FAST_RUNTIME_CHECK=0

for arg in "$@"; do
  case "$arg" in
    --nara-only|--only-nara)
      INSTALL_NARA=1
      INSTALL_RAJ=0
      INSTALL_FREOCOCO=0
      ;;
    --only-raj)
      INSTALL_NARA=0
      INSTALL_RAJ=1
      INSTALL_FREOCOCO=0
      ;;
    --only-freococo)
      INSTALL_NARA=0
      INSTALL_RAJ=0
      INSTALL_FREOCOCO=1
      ;;
    --runtime-only)
      INSTALL_NARA=0
      INSTALL_RAJ=0
      INSTALL_FREOCOCO=0
      ;;
    --fast-runtime-check)
      FAST_RUNTIME_CHECK=1
      ;;
    --skip-nara) INSTALL_NARA=0 ;;
    --skip-raj) INSTALL_RAJ=0 ;;
    --skip-freococo) INSTALL_FREOCOCO=0 ;;
    *)
      echo "Unknown option: $arg" >&2
      exit 2
      ;;
  esac
done

resolve_uv() {
  if [ -n "${UV_BIN:-}" ] && [ -x "$UV_BIN" ]; then
    printf '%s\n' "$UV_BIN"
    return 0
  fi
  for candidate in \
    "$(command -v uv || true)" \
    "/opt/homebrew/bin/uv" \
    "/usr/local/bin/uv" \
    "$HOME/.local/bin/uv" \
    "$HOME/.cargo/bin/uv"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

UV_BIN="$(resolve_uv || true)"
if [ -z "$UV_BIN" ]; then
  echo "ERROR: 'uv' is required (https://docs.astral.sh/uv/). Checked PATH, /opt/homebrew/bin, /usr/local/bin, and ~/.local/bin." >&2
  exit 1
fi

mkdir -p "$SUPPORT_DIR" "$MODELS_DIR"

echo "MBOARD_PROGRESS|runtime|0.05|Checking local Python ASR runtime…"
RUNTIME_OK=0
if [ "$FAST_RUNTIME_CHECK" -eq 1 ] && [ -x "$VENV_DIR/bin/python" ]; then
  if "$VENV_DIR/bin/python" -c "import mlx.core, mlx_qwen3_asr, numpy, onnxruntime" >/dev/null 2>&1; then
    RUNTIME_OK=1
    echo "Local ASR runtime already verified — skipping package reinstall."
  fi
fi

if [ "$RUNTIME_OK" -eq 0 ]; then
  echo "==> [1/4] Setting up hash-verified Python 3.12 runtime in $VENV_DIR"
  echo "MBOARD_PROGRESS|runtime|0.12|Installing verified Python 3.12 ASR runtime…"
  if [ ! -f "$LOCK_FILE" ]; then
    echo "ERROR: Missing requirements lockfile at $LOCK_FILE" >&2
    exit 1
  fi
  run_interruptible "$UV_BIN" venv --python 3.12 --allow-existing "$VENV_DIR"
  run_interruptible "$UV_BIN" pip sync --require-hashes --reinstall --python "$VENV_DIR/bin/python" "$LOCK_FILE"

  "$VENV_DIR/bin/python" - <<'PY' &
import mlx.core as mx
import mlx_qwen3_asr
import numpy as np
import onnxruntime as ort

print(
    f"Runtime check OK: mlx={mx.__version__}, mlx_qwen3_asr={getattr(mlx_qwen3_asr, '__version__', '0.4.4')}, "
    f"onnxruntime={ort.__version__}, numpy={np.__version__}"
)
PY
  wait $!
fi
echo "MBOARD_PROGRESS|runtime|0.18|Local ASR runtime ready."

download_pinned_repo() {
  local engine_key="$1"
  local repo="$2"
  local revision="$3"
  local dest_dir="$4"
  local strip_prefix="$5"
  local expected_total_bytes="$6"
  local manifest_json="$7"

  "$VENV_DIR/bin/python" - "$engine_key" "$repo" "$revision" "$dest_dir" "$strip_prefix" "$expected_total_bytes" "$manifest_json" <<'PY' &
import hashlib, json, shutil, signal, subprocess, sys, time
from pathlib import Path

engine_key, repo, revision, dest_dir, strip_prefix, expected_total_bytes, manifest_json = (
    sys.argv[1],
    sys.argv[2],
    sys.argv[3],
    Path(sys.argv[4]),
    sys.argv[5],
    max(1, int(sys.argv[6])),
    json.loads(sys.argv[7]),
)

def file_sha256(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(1024 * 1024):
            h.update(chunk)
    return h.hexdigest().lower()

def emit_progress(fraction: float, message: str) -> None:
    clamped = max(0.0, min(0.99, fraction))
    print(f"MBOARD_PROGRESS|{engine_key}|{clamped:.3f}|{message}", flush=True)

stage_dir = dest_dir.with_name(dest_dir.name + ".staging")
backup_dir = dest_dir.with_name(dest_dir.name + ".old")

# Self-heal if a prior interrupted publish left backup_dir behind.
if not dest_dir.exists() and backup_dir.exists():
    backup_dir.rename(dest_dir)

shutil.rmtree(stage_dir, ignore_errors=True)
stage_dir.mkdir(parents=True, exist_ok=True)

total_files = max(1, len(manifest_json))
completed_bytes = 0

try:
    for idx, (rel, want) in enumerate(manifest_json.items(), start=1):
        want = want.lower()
        out_rel = rel[len(strip_prefix):] if (strip_prefix and rel.startswith(strip_prefix)) else rel
        existing_path = dest_dir / out_rel
        staged_path = stage_dir / out_rel
        staged_path.parent.mkdir(parents=True, exist_ok=True)

        if existing_path.is_file() and file_sha256(existing_path) == want:
            shutil.copy2(existing_path, staged_path)
            completed_bytes += staged_path.stat().st_size
            frac = 0.20 + 0.75 * min(1.0, completed_bytes / expected_total_bytes)
            emit_progress(frac, f"Verified cached {out_rel} ({idx}/{total_files})")
            print(f"  CACHED {out_rel} ({want[:12]}...)", flush=True)
            continue

        url = f"https://huggingface.co/{repo}/resolve/{revision}/{rel}"
        print(f"  DOWNLOADING {rel} @ {revision[:10]}...", flush=True)
        proc = subprocess.Popen(
            [
                "curl", "-fLsS", "--retry", "3", "--retry-delay", "2",
                "--connect-timeout", "20", "--speed-time", "30", "--speed-limit", "1024",
                url, "-o", str(staged_path),
            ]
        )
        while proc.poll() is None:
            cur_size = staged_path.stat().st_size if staged_path.exists() else 0
            overall = completed_bytes + cur_size
            frac = 0.20 + 0.74 * min(1.0, overall / expected_total_bytes)
            mb = overall / (1024 * 1024)
            total_mb = expected_total_bytes / (1024 * 1024)
            emit_progress(frac, f"Downloading {out_rel} ({mb:.0f} / {total_mb:.0f} MB)")
            time.sleep(0.25)

        if proc.returncode != 0:
            raise SystemExit(f"Download failed for {rel} (curl exit {proc.returncode})")

        emit_progress(0.95, f"Verifying SHA-256 for {out_rel}…")
        got = file_sha256(staged_path)
        if got != want:
            raise SystemExit(f"SHA256 mismatch for {rel}: got {got}, expected {want}")
        completed_bytes += staged_path.stat().st_size
        print(f"  OK {out_rel} ({got[:12]}...)", flush=True)

    # Atomic-swap publish: mask signals ONLY across the two rename syscalls.
    shutil.rmtree(backup_dir, ignore_errors=True)
    moved_live = False
    prev_int = signal.getsignal(signal.SIGINT)
    prev_term = signal.getsignal(signal.SIGTERM)
    signal.signal(signal.SIGINT, signal.SIG_IGN)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    try:
        if dest_dir.exists():
            dest_dir.rename(backup_dir)
            moved_live = True
        stage_dir.rename(dest_dir)
        moved_live = False
    except BaseException:
        if moved_live and backup_dir.exists() and not dest_dir.exists():
            backup_dir.rename(dest_dir)
        raise
    finally:
        signal.signal(signal.SIGINT, prev_int)
        signal.signal(signal.SIGTERM, prev_term)
    shutil.rmtree(backup_dir, ignore_errors=True)
    print(f"MBOARD_PROGRESS|{engine_key}|1.000|Verified and ready.", flush=True)
    print(f"Pinned SHA256 verification & publish passed for {repo}@{revision[:10]}", flush=True)
except BaseException:
    shutil.rmtree(stage_dir, ignore_errors=True)
    raise
PY
  wait $!
}

if [ "$INSTALL_NARA" -eq 1 ]; then
  echo "==> [2/4] Downloading & verifying YeeNyunn/nara-sar into $NARA_DIR"
  NARA_MANIFEST='{
    "onnx/acoustic.onnx": "f16c6e4bc3274699004bef99af18bb4be08add6ec7d8b0a036fa48210cdab058",
    "language.lm": "a3d35159009285b32973acbfea40ebc1dd03df71032b83119217f255d4ce3558",
    "sar.json": "2ccd3f72f3db378ec2a2749d99ed8e28e532a356d8ed0ab634c2962f75852571",
    "tokenizer.model": "41db3cb37ff5e55bd371b373bb3bdb3cf3daf676b3800afd4d086b611e1a0fef",
    "config.json": "67e2f696db391612a3e87db548dc00174371f529dc1b73618f576363c268d6b7",
    "sar_decoder.py": "34325facd721859501b32419aadb6b77f990ce4d7ef28f5ee33c7c4bb410a1b3",
    "sar_syllables.py": "09c3a770b1d2f3d2adc42a8c90124dafdb6346ceb093fa8965c79b6a9b267a94",
    "LICENSE": "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
    "NOTICE": "5608e30fea7207e29fdf6f5b8c9d071f74593fe8410af85df19af67597a12fb6",
    "ATTRIBUTION.md": "044693340f47e635504058a5a38244f5ef0dc0cbb05a400216776228767c11e0",
    "THIRD_PARTY.md": "03b47558b4fbe6ab539dcf77b3c9173efd07e8e37b303b788f38535d5c378246",
    "BRANDING.md": "d6e0ff55ea9dcd124022e7cd33b179284ed22b04e8763916f7b9ae8cfaac4ecf",
    "LICENSES/fairseq2-MIT.txt": "da6d3703ed11cbe42bd212c725957c98da23cbff1998c05fa4b3d976d1a58e93",
    "LICENSES/Meta-omniASR-LICENSE.txt": "a70a523bafbb595c2844104feb313d204904dac91c3d186c05f22a10a71c7a94"
  }'
  download_pinned_repo \
    "nara" \
    "YeeNyunn/nara-sar" \
    "d3c838894d9be4f4e8195a7abccaf00ebeb407ef" \
    "$NARA_DIR" \
    "" \
    "450000000" \
    "$NARA_MANIFEST"
fi

if [ "$INSTALL_RAJ" -eq 1 ]; then
  echo "==> [3/4] Downloading & verifying aungzaythant/Raj-0.6B (MLX) into $RAJ_DIR"
  RAJ_MANIFEST='{
    "mlx/added_tokens.json": "de40784677cbd1843cabe5fbee078c7e042cd0b62155f0810af5a13842e5722a",
    "mlx/chat_template.json": "75a8cfca24f00de72d796fbfed6858fc9614ef3dabd8696684cc3bc03a9c58ff",
    "mlx/config.json": "48aa674156f146f502f66f098986ed7aa3bae1d7a6b0985ee0e5df87310209aa",
    "mlx/generation_config.json": "1da527824d81e07118facff437e03f2e24a23311e3bdeb2368973fe77e5f275c",
    "mlx/merges.txt": "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5",
    "mlx/model.safetensors": "0be4cc7ebf085ebbce2e278d9dee8f62773a987b7270ed577aa61c5a42d27c30",
    "mlx/preprocessor_config.json": "45e120a4eda2c20c5d7f2ea9354e63536bf35e27aa573fb7cdf78017b378770d",
    "mlx/release.json": "37b340b3563169bf71584006c1af5622afa6d9c73f9dd238a8f35b700c578180",
    "mlx/special_tokens_map.json": "7b376c510ccf9d88bb9bbee41dfc5052122e16e0dec1124a8d8983c59259a9f3",
    "mlx/tokenizer.json": "765730b866a766806c9e61183cf3844357bec96a3b559eb466046316ed0029a4",
    "mlx/tokenizer_config.json": "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c",
    "mlx/vocab.json": "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910",
    "LICENSE": "7cebf122c97b5e097d4aea238382cb586e0fcb68822a79acb446bdb097d75dd1",
    "NOTICE": "7b0a84b206927d4fadc081d42cd9379bf5c2c98859171af297bc9f071463f9c4",
    "UPSTREAM-LICENSE.txt": "a44a6081c73ad75f0255bb2bb5cab74ef1829565a895a24e53a4f11290ab7655"
  }'
  download_pinned_repo \
    "raj" \
    "aungzaythant/Raj-0.6B" \
    "92b89bafb8b48fe47857665ca834390b7303c7d8" \
    "$RAJ_DIR" \
    "mlx/" \
    "1017000000" \
    "$RAJ_MANIFEST"
fi

if [ "$INSTALL_FREOCOCO" -eq 1 ]; then
  echo "==> [4/4] Downloading & verifying freococo.onnx into $FREOCOCO_DIR"
  FREOCOCO_MANIFEST='{
    "freococo.onnx": "07f445eb6fd7b558e3d59accd8bdbd579f4af13ef15cd2efb8d271eca0209a3c"
  }'
  download_pinned_repo \
    "freococo" \
    "thura2/freococo-myanmar-asr-onnx" \
    "e5041e673745d9fcd62872710820c22d8ccb9307" \
    "$FREOCOCO_DIR" \
    "" \
    "82000000" \
    "$FREOCOCO_MANIFEST"
fi

echo "==> Setup complete!"
du -sh "$VENV_DIR" "$MODELS_DIR"/* 2>/dev/null || true
