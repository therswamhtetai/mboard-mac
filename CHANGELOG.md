# Changelog

## v0.2.0 — Offline Translation (`MyanmarTranslator-210M-Pro`) & `+ Add Model`

### Added
- **Offline Bidirectional Translation (`freococo/MyanmarTranslator-210M-Pro`):**
  - Native Apple Silicon MLX inference engine (`_MyanmarTranslatorMLX`) inside `Worker/asr_worker.py` with `sentencepiece==0.2.3` added to `Scripts/asr-requirements.lock` (bfloat16 safetensors, strided-split + half-concat RoPE, QK-norm, KV-cached beam search, Burmese Unicode normalization, auto-direction detection, and long-paragraph chunking — zero PyTorch).
  - Pinned HuggingFace commit `a54829110fb5e663fadd427c13270fde8636060c` with per-file SHA-256 verification via `Scripts/setup-asr-runtime.sh --only-translator`.
  - **Auto-translate dictated text offline** pipeline integrated into `DictationCoordinator`, the floating HUD pill, **Models → Translation Models**, and the Liquid Glass menu bar popover (**Burmese → English**, **English → Burmese**, **Auto-Detect**).
  - **Quick Translate** sheet (`QuickTranslateSheetView`) accessible from **Home**, **Models**, and the globe button on any saved dictation card.
- **Easy `+ Add Model` Loader (`AddModelSheetView` & `CustomModelInspector`):**
  - **HuggingFace tab:** Inspect any HuggingFace URL or `owner/repo` (plus quick presets for `freococo/MyanmarTranslator-210M-Pro`, `aungzaythant/Raj-0.6B`, and `mlx-community/Qwen3-ASR-0.6B-8bit`) for layout compatibility, size, and license, then download with live progress & cancellation.
  - **Local Folder tab:** Load compatible local MLX (`MyanmarTranslator`, `Qwen3-ASR`) or ONNX (`Nara SAR`, `Burmese CTC`) model directories via `NSOpenPanel` without copying files.
  - **OpenRouter tab:** Register custom OpenRouter Speech-to-Text or Enhancement model slugs.

### Improved & Tested
- Updated `Worker/asr_worker.py` with multi-slot `unload()` handling and MLX cache clearing across model switches.
- Expanded automated test coverage to **46 `MBoardCoreTests`** (including `CustomModelInspectorTests` and offline translation/recovery tests in `DictationCoordinatorTests`) and **22 `MBoardAppTests`**.
- Fixed `.gitignore` (`models/` → `/models/`) so `Package/Sources/MBoardCore/Models/` (`AppSettings.swift`, `CustomModel.swift`, `DictationModels.swift`) is tracked for clean source builds on macOS.

## v0.1.0 — MBoard for macOS (Initial macOS-Exclusive Release)

Forked from [`eimg/mboard`](https://github.com/eimg/mboard) by Ei Maung (`@eimg`) and re-architected exclusively as a native macOS voice dictation app.

### Major Changes
- **macOS-Exclusive Architecture:** Removed all iOS/iPadOS keyboard targets, views, dictionaries, and App Store packaging files; built a native macOS 15+ SwiftUI + AppKit app (`MBoardApp`) backed by a Swift 6 `MBoardCore` package and managed Python worker (`Worker/asr_worker.py`).
- **Notion-Monochrome Brand & UI Redesign:**
  - Updated MBoard's original double-arch `m` logo to an adaptive Light/Dark Notion black-and-white Icon Composer icon (`AppIcon.icon`) and matching monochrome SVG/PNG assets (`assets/`).
  - Built a dedicated desktop sidebar window (**Home**, **Models**, **Enhancement**, **Shortcuts & Audio**, **Permissions**) and a native translucent Liquid Glass menu bar popover.
  - Added an optional subtle bottom idle home indicator bar and an enlarged monochrome 9-bar waveform HUD whose live preview clears immediately on stop.
  - Replaced system beeps with custom 48 kHz mono creamy droplet start/stop audio cues (`cue_start.wav`, `cue_stop.wav`) with automatic Bluetooth HFP/SCO start-cue suppression.
- **Self-Service Model Downloads & 4 Swappable Engines:**
  - Lightweight ~2.9 MB `.dmg` distribution without bundled weights.
  - In-app download, progress tracking, cancellation, SHA-256 verification, warm-up, and removal for **Nara SAR (~429 MB, default)**, **MBoard Original / `freococo` (~78 MB smallest starter)**, and **Raj-0.6B MLX (~970 MB)**, plus zero-download **OpenRouter Cloud STT**.
- **Transcript Enhancement & Custom Instructions:**
  - Independent toggles for **OpenRouter enhancement** and **Local rule cleanup fallback**.
  - Keychain-stored OpenRouter API key (`com.mboard.mac`), custom model selection, **Cleanup / Paragraphs / Custom** instruction presets, editable prompt instructions, and custom vocabulary glossary.
- **Global Shortcuts, `Esc` Cancel & Guided Setup:**
  - Customizable global hotkeys (`⌥ Space` default, Toggle or Push-to-Talk, optional solo modifier triggers) and dynamic global `Esc` cancellation while recording.
  - Focus-safe auto-paste with clipboard preservation, password-field guard, and terminal multiline Copy-only protection.
  - 4-step **Guided Setup** onboarding (**Check Mac → Allow Access → Choose Starter Model → Live Scratchpad Test**) plus improved System Settings Privacy deep-links and Accessibility troubleshooting.
