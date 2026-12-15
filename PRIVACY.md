# Privacy & Data Handling

MBoard for macOS is designed around on-device dictation first. Network requests only occur when you explicitly download models or enable an optional OpenRouter cloud feature.

## What Stays on Your Mac

- **Local speech & translation models (`Nara SAR`, `MBoard Original / freococo`, `Raj-0.6B MLX`, `MyanmarTranslator-210M-Pro`, and Local Folder custom models):**
  All audio capture, speech recognition, and Burmese ↔ English translation runs locally inside an isolated Python worker (`~/Library/Application Support/MBoard/asr-venv`) against SHA-256 verified weights stored in `~/Library/Application Support/MBoard/models/` (or your chosen local folder, which makes zero network calls). **Your voice audio and translated text never leave your Mac.**
- **Local rule cleanup fallback:**
  Runs purely offline in Swift inside `RuleBasedTextEnhancer` without any network calls.
- **Dictation history & settings:**
  - Recent transcripts are saved locally in `~/Library/Application Support/MBoard/history.json` (capped at 500 records and clearable at any time in the app).
  - App preferences are stored in `UserDefaults` under `com.mboard.mac.settings.v1`.
- **API keys:**
  If you save an OpenRouter API key, MBoard stores it in your **macOS login Keychain** (`KeychainStore`, service `com.mboard.mac`, account `openrouter_api_key`). It is never written to plain-text settings files or logs.

## Optional Cloud Features (Opt-In Only)

- **OpenRouter Cloud STT:**
  Only active when you explicitly select **OpenRouter Cloud STT** in **Models** and provide an API key. Audio for that recording is encoded and sent to `https://openrouter.ai/api/v1/audio/transcriptions`.
- **OpenRouter Transcript Enhancement:**
  Only active when **Enhance transcripts with OpenRouter** is toggled on in **Enhancement** with a saved API key. Only the transcribed text (not raw audio), your optional custom vocabulary glossary, and your selected enhancement instructions are sent to `https://openrouter.ai/api/v1/chat/completions`.
- **Model downloads:**
  Clicking **Download** in **Models** or **Guided Setup** fetches pinned model revisions from HuggingFace (`huggingface.co`) and Python dependencies pinned in `Scripts/asr-requirements.lock` via `uv`. Inspecting or downloading a custom HuggingFace repository in **+ Add Model** queries `huggingface.co` only when initiated by you.

## macOS Permissions Requested

- **Microphone:** Required to capture voice audio during active dictation sessions.
- **Accessibility:** Used to detect focused input fields (including blocking auto-paste into secure password fields) and send `⌘V` into the target application after dictation finishes.
- **Input Monitoring (optional):** Only requested if you enable a single-modifier trigger (such as Right `⌥`, Right `⌘`, or `Fn / Globe`). Standard global hotkeys (such as `⌥ Space`) and `Esc` cancellation use Carbon `RegisterEventHotKey` and do not require Input Monitoring.
