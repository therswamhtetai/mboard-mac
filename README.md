<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/mboard-logo-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="assets/mboard-logo-light.png">
    <img src="assets/mboard-logo-light.png" alt="MBoard for macOS icon" width="88" height="88">
  </picture>
</p>

<h1 align="center">MBoard for macOS</h1>

<p align="center">
  <strong>Free, open-source, offline-first mixed Burmese (မြန်မာ) &amp; English voice dictation for macOS.</strong>
</p>

<p align="center">
  <a href="https://github.com/therswamhtetai/mboard-mac/releases/latest"><strong>Download MBoard-0.1.0-arm64.dmg</strong></a> · Requires macOS 15 (Sequoia) or later on Apple Silicon
</p>

<p align="center">
  <img src="assets/mboard-logo-light.png" alt="MBoard Light Mode monochrome logo" width="44" height="44">&nbsp;&nbsp;
  <img src="assets/mboard-logo-dark.png" alt="MBoard Dark Mode monochrome logo" width="44" height="44">
  <br>
  <sub>Recolored Light &amp; Dark Notion-style monochrome brand mark preserving MBoard's original double-arch <code>m</code> logo.</sub>
</p>

---

## Huge Shout-Out to OP (`@eimg`)

This project is forked from **[`eimg/mboard`](https://github.com/eimg/mboard)** and inspired by **[`eimg/mspeech`](https://github.com/eimg/mspeech)** by **Ei Maung ([@eimg](https://github.com/eimg))**.

Huge gratitude to Ei Maung for creating MBoard, open-sourcing it under the MIT License, and pushing Burmese language tooling forward with real care for typography, Unicode accuracy, and on-device privacy.

While the upstream `eimg/mboard` repository was built as an offline Burmese and English keyboard for iPhone and iPad, **this fork pivots exclusively to macOS**:
- All mobile/phone keyboard code and iOS/iPadOS targets have been removed.
- The keyboard-for-phones approach is replaced by a **dedicated native macOS voice dictation app** with system-wide global shortcuts, a floating waveform HUD, and focus-safe auto-paste into any Mac app.
- The original vision—making reliable, privacy-respecting Burmese & English input accessible to everyone—and MBoard's signature double-arch **`m`** mark remain at the heart of the project.

---

## Why This Exists (The Story)

Voice dictation tools on macOS are often **expensive subscription apps**, and even paid tools frequently break **Burmese text formatting**, drop medial/stacked characters, or struggle when a speaker switches naturally between Burmese and English mid-sentence.

The primary objective of **MBoard for macOS** is simple:

> Build a **high-quality, free, native macOS voice dictation app** powered by dedicated Burmese speech models so anyone can dictate naturally in Burmese and mixed Burmese/English every day—without paywalls or mangled Myanmar script.

---

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <a href="docs/images/macos/home-dark.png"><img src="docs/images/macos/home-dark.png" alt="MBoard Home window in Dark Mode"></a>
      <br><sub><b>Dedicated macOS App Window</b> — Notion-monochrome sidebar &amp; dictation history</sub>
    </td>
    <td align="center" width="50%">
      <a href="docs/images/macos/models-dark.png"><img src="docs/images/macos/models-dark.png" alt="MBoard Models view in Dark Mode"></a>
      <br><sub><b>Self-Service Model Manager</b> — Local on-device models &amp; OpenRouter Cloud STT</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="docs/images/macos/enhancement-dark.png"><img src="docs/images/macos/enhancement-dark.png" alt="MBoard Enhancement settings"></a>
      <br><sub><b>Transcript Enhancement</b> — Toggles, Keychain API key &amp; custom instructions</sub>
    </td>
    <td align="center" width="50%">
      <a href="docs/images/macos/onboarding-models-dark.png"><img src="docs/images/macos/onboarding-models-dark.png" alt="MBoard 4-step Guided Setup"></a>
      <br><sub><b>4-Step Guided Onboarding</b> — System check, permissions, starter model &amp; scratchpad</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <a href="docs/images/macos/menubar-dark.png"><img src="docs/images/macos/menubar-dark.png" alt="MBoard Liquid Glass menu bar dropdown"></a>
      <br><sub><b>Native Liquid Glass Menu Bar</b> — Clean quick controls &amp; model switcher</sub>
    </td>
    <td align="center" width="50%">
      <a href="docs/images/macos/hud-and-icon.png"><img src="docs/images/macos/hud-and-icon.png" alt="MBoard floating HUD, idle indicator, and status bar icon"></a>
      <br><sub><b>Floating HUD &amp; Idle Bar</b> — Minimal bottom indicator, 9-bar waveform &amp; Burmese preview</sub>
    </td>
  </tr>
</table>

---

## Features

### 1. Four Swappable Speech Engines (Download Models In-App)
The DMG installer stays lightweight (~2.9 MB) because models are **not** bundled inside the app. Choose and download the engine you want directly inside **Models** (or during **Guided Setup**), with pinned HuggingFace revisions and SHA-256 verification:

| Engine | Languages | Download Size | Where Audio Runs |
|---|---|---|---|
| **Nara SAR (Recommended default)** | Mixed Burmese + English | ~429 MB | On-device (`YeeNyunn/nara-sar`, INT8 ONNX + bilingual LM) |
| **MBoard Original (`freococo`)** | Burmese script only | ~78 MB | On-device (`thura2/freococo-myanmar-asr-onnx`, smallest starter download) |
| **Raj-0.6B (Local MLX)** | Mixed Burmese + English | ~970 MB | On-device Apple Silicon Metal GPU (`aungzaythant/Raj-0.6B`) |
| **OpenRouter Cloud STT** | Mixed Burmese + English | 0 MB | Cloud via your own OpenRouter API key (`elevenlabs/scribe-v2`, `google/gemini-3.5-transcribe`, etc.) |

### 2. Transcript Enhancement & Custom Instructions
- **Toggleable enhancement:** Enable or disable **OpenRouter enhancement** and **Local rule cleanup fallback** independently.
- **Custom instructions:** Choose **Cleanup**, **Paragraphs**, or **Custom** and write your own enhancement instructions right in **Enhancement**, plus an optional custom vocabulary glossary.
- **Script & numeral preservation:** Built-in prompt guardrails and validation preserve Burmese script and both ASCII and Myanmar numerals (`၀-၉`) without unwanted translation.
- **Keychain storage:** Your OpenRouter API key is stored in the macOS Keychain (`com.mboard.mac`).

### 3. Notion-Monochrome Native macOS UX
- **Dedicated desktop window:** Clean SwiftUI sidebar workspace (**Home**, **Models**, **Enhancement**, **Shortcuts & Audio**, **Permissions**) styled in a Light/Dark Notion black-and-white palette.
- **Liquid Glass menu bar popover:** Translucent native menu bar dropdown with quick dictation trigger, mode toggle, model picker, **Open MBoard**, **Settings**, and **Quit**.
- **Subtle idle bar & floating HUD:** Optional iPhone-style bottom home indicator bar that expands into a crisp monochrome 9-bar waveform pill while recording, with live preview that clears immediately when you stop.
- **Creamy audio cues:** Custom 48 kHz mono PCM droplet cues on start and stop (automatically suppresses the start cue when capturing over Bluetooth HFP/SCO headsets).

### 4. Global Shortcuts, `Esc` Cancel & Focus-Safe Auto-Paste
- **Flexible triggers:** Default `⌥ Space` shortcut with **Toggle** or **Push-to-Talk** modes, customizable global key chords (Carbon `RegisterEventHotKey`), and optional solo modifier keys (Right `⌥`, Right `⌘`, `Fn / Globe`).
- **Instant `Esc` cancel:** Pressing `Esc` while recording cancels the active dictation session from any app without affecting `Esc` behavior when idle.
- **Focus-safe delivery:** Targets the originating app PID with clipboard preservation, verifies Accessibility insertion, blocks pasting into secure password fields, and offers terminal multiline Copy-only safety.

### 5. 4-Step Guided Onboarding
- **Check Mac** → **Allow Access** (Microphone & Accessibility with exact System Settings deep-links and troubleshooting help) → **Choose Starter Model** (starting from the 78 MB `freococo` download or 429 MB `Nara SAR`) → **Live Scratchpad Test** to try dictation before leaving setup.

---

## Installation & First-Run

1. Download **`MBoard-0.1.0-arm64.dmg`** from the [**Latest Release**](https://github.com/therswamhtetai/mboard-mac/releases/latest).
2. Open the DMG and drag **MBoard** into **Applications**.
3. **First launch (ad-hoc signed open-source build):** Because community releases are not notarized with a paid Apple Developer ID yet, macOS Gatekeeper may show a warning on first open. Right-click `/Applications/MBoard.app` and choose **Open** (or run `xattr -cr /Applications/MBoard.app` in Terminal).
4. **Prerequisite for local on-device models:** Local models use [`uv`](https://docs.astral.sh/uv/) to create an isolated, hash-verified Python 3.12 runtime under `~/Library/Application Support/MBoard/asr-venv`:
   ```bash
   brew install uv
   ```
   *(If you only plan to use **OpenRouter Cloud STT**, `uv` is not required.)*
5. Launch **MBoard** and complete **Guided Setup**:
   - Grant **Microphone** and **Accessibility** access (if an older build lingers in Accessibility, remove it with `-` or click `+` and add `/Applications/MBoard.app`).
   - Download your preferred starter model and test dictation in the scratchpad.

---

## Build from Source

### Requirements
- macOS 15.0+ on Apple Silicon (`arm64`)
- Xcode 16+
- [`xcodegen`](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)
- Python 3
- [`uv`](https://docs.astral.sh/uv/) (`brew install uv`) for local ASR models

### Commands

```bash
# Run core Swift package tests (MBoardCoreTests)
swift test --package-path Package

# Run all tests (MBoardCoreTests + MBoardAppTests), build Release, and install /Applications/MBoard.app
bash Scripts/build-and-install.sh

# Package a distributable DMG into dist/MBoard-<version>-arm64.dmg
bash Scripts/build-dmg.sh
```

> [!TIP]
> Running `bash Scripts/create-local-cert.sh` creates a persistent local `"MBoard Local Dev"` code-signing certificate so macOS Microphone, Accessibility, and Keychain permissions survive future source rebuilds instead of re-prompting on every ad-hoc build.

---

## Contributing

Contributors are warmly welcome! Whether you want to improve Burmese speech accuracy, support additional offline models, refine the macOS UI, or fix edge cases, feel free to open an issue or submit a pull request—**as long as modifications preserve the original core idea**: keeping MBoard a high-quality, privacy-respecting, macOS-exclusive Burmese & English voice dictation application.

See [CONTRIBUTING.md](CONTRIBUTING.md) for project layout, testing guidelines, and conventions.

---

## Credits & License

- **Upstream Author:** Huge shout-out to **Ei Maung ([@eimg](https://github.com/eimg))** for [`eimg/mboard`](https://github.com/eimg/mboard) and [`eimg/mspeech`](https://github.com/eimg/mspeech).
- **Speech Models:**
  - **Nara SAR:** [`YeeNyunn/nara-sar`](https://huggingface.co/YeeNyunn/nara-sar)
  - **Raj-0.6B (MLX):** [`aungzaythant/Raj-0.6B`](https://huggingface.co/aungzaythant/Raj-0.6B)
  - **MBoard Original (`freococo`):** [`freococo/myanmar_asr`](https://huggingface.co/freococo/myanmar_asr) & ONNX export [`thura2/freococo-myanmar-asr-onnx`](https://huggingface.co/thura2/freococo-myanmar-asr-onnx)
- **Additional Docs:** [CHANGELOG.md](CHANGELOG.md) · [PRIVACY.md](PRIVACY.md) · [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)
- **License:** Distributed under the [MIT License](LICENSE).
