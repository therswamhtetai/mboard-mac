# Contributing to MBoard for macOS

Thank you for helping improve **MBoard for macOS**!

## Core Guiding Idea

MBoard for macOS is forked from [`eimg/mboard`](https://github.com/eimg/mboard) by Ei Maung (`@eimg`) and focuses **exclusively on macOS voice dictation** powered by Burmese and mixed Burmese/English speech models.

Contributors are welcome to improve models, audio capture, transcript enhancement, accessibility pasting, and native macOS UI/UX, **as long as changes preserve the core objective**:
- Prioritize **macOS** (do not re-introduce iPhone/iPad keyboard targets).
- Respect **Burmese typography, Unicode normalization, and mixed Burmese + English speech**.
- Keep core dictation usable **offline and free** (optional cloud APIs must remain opt-in and user-keyed).
- Preserve the **MIT License** and upstream attributions in [`LICENSE`](LICENSE) and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

## Project Layout

```text
MBoardApp/                  macOS SwiftUI + AppKit application target
  App/                      App entry point, window & menu bar integration
  HUD/                      Floating waveform capsule, idle bar & live preview
  HotKeys/                  Carbon global chords, single-modifier listener, Esc cancel
  Paste/                    Focus tracking & focus-safe auto-paste
  Resources/Sounds/         48 kHz mono PCM droplet cues (cue_start.wav, cue_stop.wav)
  Services/                 Permissions, runtime setup runner, sound feedback
  Theme/                    Notion Light/Dark monochrome design system & menu bar icon
  Views/                    Sidebar desktop window, Models, Enhancement, Guided Onboarding
MBoardAppTests/             App target tests & visual snapshot tests
Package/
  Sources/MBoardCore/       Swift 6 core library (Audio, Coordinator, Enhancement, Models, Security, Speech, Storage)
  Tests/MBoardCoreTests/    Core unit tests
Worker/                     Managed Python stdio JSON-lines ASR worker & freococo vocab
Scripts/                    Icon/sound generators, hash-locked setup script, build & DMG packaging scripts
assets/                     Light & Dark Notion-monochrome MBoard logo assets
docs/images/macos/          macOS screenshots used in README
project.yml                 XcodeGen project specification
```

## Development Setup

1. Install prerequisites on Apple Silicon macOS 15+:
   ```bash
   brew install xcodegen uv
   ```
2. Optional: create a persistent local dev signing certificate so macOS permissions survive local rebuilds:
   ```bash
   bash Scripts/create-local-cert.sh
   ```

## Testing & Packaging

Run the Swift package tests cleanly before any PR:

```bash
swift test --package-path Package
```

Run the full app + core test suite, regenerate the Xcode project/icon, and build `/Applications/MBoard.app`:

```bash
bash Scripts/build-and-install.sh
```

Build and verify the distributable DMG installer (`dist/MBoard-<version>-arm64.dmg`):

```bash
bash Scripts/build-dmg.sh
```

## Guidelines

- Keep `Package/` free of AppKit/UI dependencies (`MBoardCore` tests run via `swift test --package-path Package`).
- Pin any external model downloads by immutable Git commit hash and SHA-256 file checksums in `Scripts/setup-asr-runtime.sh`.
- Never commit personal API keys, local machine paths, or downloaded model weights (`models/`, `dist/`, `.build/`, `DerivedData/`).
