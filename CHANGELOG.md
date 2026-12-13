# Changelog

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
