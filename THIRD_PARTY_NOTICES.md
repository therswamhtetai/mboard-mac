# Third-Party Notices

MBoard for macOS is original and adapted code distributed under the [MIT License](LICENSE). It builds on the upstream project and integrates third-party speech models and runtimes under their respective licenses.

## Upstream Project

| Material | Source & Attribution | License |
| --- | --- | --- |
| **MBoard (`eimg/mboard`)** | Created by **Ei Maung ([@eimg](https://github.com/eimg))**. Original iPhone/iPad offline Burmese & English keyboard, brand identity (`m` double-arch mark), and Freococo ONNX integration design. | [MIT License](LICENSE) |
| **MSpeech (`eimg/mspeech`)** | Created by **Ei Maung ([@eimg](https://github.com/eimg))**. Inspiration for Burmese speech dictation integration and history/audio workflow. | MIT License |

## Optional In-App Speech & Translation Models

Model weights are **not** bundled inside `MBoard.app` or the `.dmg` release. When downloaded by the user in-app, `Scripts/setup-asr-runtime.sh` verifies pinned HuggingFace commits, SHA-256 digests, and upstream license/notice files directly into `~/Library/Application Support/MBoard/models/`:

| Model | Source & Revision | Upstream Notices |
| --- | --- | --- |
| **Nara SAR** | [`YeeNyunn/nara-sar`](https://huggingface.co/YeeNyunn/nara-sar) (`d3c838894d9be4f4e8195a7abccaf00ebeb407ef`) — Mixed Burmese + English INT8 ONNX acoustic model + bilingual 6-gram LM. | `LICENSE`, `NOTICE`, `ATTRIBUTION.md`, `THIRD_PARTY.md`, `BRANDING.md`, `LICENSES/fairseq2-MIT.txt`, `LICENSES/Meta-omniASR-LICENSE.txt` (downloaded with the model) |
| **Raj-0.6B (MLX)** | [`aungzaythant/Raj-0.6B`](https://huggingface.co/aungzaythant/Raj-0.6B) (`92b89bafb8b48fe47857665ca834390b7303c7d8`) — Mixed Burmese + English MLX 8-bit Qwen3-ASR. | `LICENSE`, `NOTICE`, `UPSTREAM-LICENSE.txt` (downloaded with the model) |
| **MBoard Original (`freococo`)** | [`freococo/myanmar_asr`](https://huggingface.co/freococo/myanmar_asr) via ONNX export [`thura2/freococo-myanmar-asr-onnx`](https://huggingface.co/thura2/freococo-myanmar-asr-onnx) (`e5041e673745d9fcd62872710820c22d8ccb9307`) and bundled `Worker/freococo_vocab.json`. | Apache License 2.0 |
| **MyanmarTranslator-210M-Pro (MLX)** | [`freococo/MyanmarTranslator-210M-Pro`](https://huggingface.co/freococo/MyanmarTranslator-210M-Pro) (`a54829110fb5e663fadd427c13270fde8636060c`) — Offline bidirectional Burmese ↔ English MLX translator (`bfloat16` safetensors + SentencePiece tokenizer). | Apache License 2.0 |

## Inference & Runtime Dependencies

When setting up local on-device models, `Scripts/setup-asr-runtime.sh` creates a hash-verified Python 3.12 environment pinned in [`Scripts/asr-requirements.lock`](Scripts/asr-requirements.lock) via [`uv`](https://docs.astral.sh/uv/):

- **ONNX Runtime** (Microsoft) — MIT License
- **MLX & `mlx-qwen3-asr`** (Apple & contributors) — MIT / Apache-2.0 Licenses
- **NumPy, SentencePiece, HuggingFace Hub, KenLM / Python bindings** — subject to their respective open-source licenses pinned in `Scripts/asr-requirements.lock`

## Optional Cloud Services

- **OpenRouter API (`openrouter.ai`)** — Used only when the user opts into OpenRouter Cloud STT or OpenRouter transcript enhancement with their own API key.
