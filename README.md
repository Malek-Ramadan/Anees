# Anees (أنيس)

Anees is a local-first native AI assistant for Apple silicon Macs, accompanied by **Anees Voice** for macOS and an iPhone/iPad companion app (`AneesVoicePad`).

It runs **Qwen4-35B-A3B** on a custom Metal/C++ inference engine with SSD expert streaming and **Muse Glimmer 1.5 30B** via an embedded `llama.cpp` runtime—directly on your Mac with no required cloud account or background server.

## Highlights

- **Two Native Mac Editions**
  - `Anees.app` (2.9) — defaults to Qwen4-35B-A3B `Q4_K_M`
  - `Anees IQ3.app` (2.7) — defaults to Qwen4-35B-A3B `IQ3`
  - Both editions can switch in **Model Settings (`⌘,`)** between **Qwen4-35B-A3B** (`Q4_K_M`, `IQ3`, `IQ2`) and **Muse Glimmer 1.5 30B** (`Q4_K_M`, `IQ3_S`, `IQ2_XS`), with **Hybrid**, **Core in RAM**, and **Full model in RAM** loading modes.
- **Native Metal MoE Engine (`native/`)**
  - Custom Metal kernels (`Q4_K`, `IQ3`, `IQ2`), 32,768-token context, configurable reasoning (`Think`), speculative/MTP prediction head, and adaptive memory management.
- **Privacy-First Local Storage & Optional Web**
  - Owner-only local SQLite stores for conversation history and optional explicit saved memories.
  - Offline mode keeps chat, attachments, transcription, memory, and wiki lookup entirely local; optional **Auto web**, **Search web**, and **Deep Research** retrieve public web evidence with citations.
- **Multimodal Attachments**
  - Up to 4 files per message: documents, code, audio, plus images and short video clips on Qwen4 (with optional local visual encoder and Whisper speech helper).
- **Anees Voice (`voice/`, `native/voice/`, `voice-service/`)**
  - Local spoken conversation on Mac with Whisper + Silero VAD, live desktop viewing via ScreenCaptureKit, optional system audio transcription, on-screen highlights, approval-gated cursor/keyboard actions, autonomous Qwen desktop agent mode, and Outlook commands.
  - iPhone/iPad companion (`AneesVoicePad`) with Actions canvas, App Intents/Shortcuts, experimental local model/speech probes, and optional HTTPS gateway (`voice-service/`) for Paired Mac or remote text modes.
- **Bundled Offline Wiki (`wiki/`)**
  - Searchable offline documentation (**Help → Anees Wiki**) and in-chat self-help via `/wiki <topic>`, kept synchronized with code via `tools/anees_wiki.py`.
- **CLI & Coding Assistant Integrations (`mcp/`)**
  - Terminal launchers (`./qwen-4bit.sh`, `./qwen-native.sh`) and a local stdio MCP server (`mcp/qwen_native_mcp.py`) for Codex and Claude Code.

## Requirements

- **Hardware:** Apple silicon Mac (developed on a 24 GB M4 Pro; Metal GPU with 32-thread SIMD width; fast local SSD recommended)
- **OS:** macOS 15.0 or later
- **Build Tools:** Xcode with macOS SDK (`clang++`), Python 3, CMake 3.19+
- **Upstream `llama.cpp` Checkout:** Place a local `llama.cpp` checkout at revision `1579b02` alongside `native/` (required to compile the embedded Muse Glimmer 1.5 runtime; ignored by Git).

Verify your build environment:

```bash
xcrun --show-sdk-path
clang++ --version
python3 --version
cmake --version
```

## Getting Started

Model weights (`models/`), build artifacts (`build-native/`, `build-m4/`, `build-voice/`), packaged `.app` bundles, `llama.cpp/`, and local secrets (`server-api-key`) are excluded from this repository.

### 1. Prepare `llama.cpp`

```bash
git clone https://github.com/ggml-org/llama.cpp.git
git -C llama.cpp checkout 1579b02545274244eb159d204218d8dfab37baf0
```

### 2. Install Model Weights

Download the models you plan to use into `models/`:

```bash
# Qwen4-35B-A3B Q4_K_M shards (~32.9 GB)
# Note: also place the matching models/mtp-Qwen4-35B-A3B-Q8_0.gguf (~2 GB) prediction head in models/
./download-model.sh

# Optional: Muse Glimmer 1.5 30B (q4, iq3, iq2, or all)
./download-muse.sh q4

# Optional: Qwen4 vision encoder and Whisper/Silero speech models
./download-vision.sh
./download-speech.sh
```

For deriving local **Qwen4 IQ3** or **IQ2** cores and the shared PLE file, see [`wiki/development.md`](wiki/development.md).

### 3. Build and Launch

```bash
# Build Anees.app (defaults to Qwen4 Q4_K_M)
./build-native.sh --q4
open "Anees.app"

# Build Anees IQ3.app (defaults to Qwen4 IQ3)
./build-native.sh
open "Anees IQ3.app"
```

Keep the built `.app` bundle beside the `models/` directory (the app sets its working directory to the bundle's parent folder at startup).

### 4. Terminal CLI

```bash
./qwen-4bit.sh --prompt "Explain recursion using a short example."
./qwen-native.sh --stdin --greedy --final-only < question.txt
```

## Verification & Tests

Run offline wiki and build diagnostics from the project root:

```bash
python3 tools/anees_wiki.py --check
python3 tools/test_anees_wiki.py

codesign --verify --deep --strict "Anees.app"
./qwen-4bit.sh --check
./Anees.app/Contents/MacOS/Anees --check-wiki
./Anees.app/Contents/MacOS/Anees --check-ui
./Anees.app/Contents/MacOS/Anees --check-markdown
./Anees.app/Contents/MacOS/Anees --check-web
./Anees.app/Contents/MacOS/Anees --check-voice
```

For full live generation, history, memory, Muse, media, and Voice tests (`--check-wiki-live`, `--check-chat`, `--check-history`, `--check-memory`, `--check-models`, `--check-muse`, `--check-voice-live`), see [`wiki/development.md`](wiki/development.md).

## Repository Layout

| Path | Description |
| --- | --- |
| `native/` | Native macOS AppKit app (`mac.mm`), CLI (`main.mm`), Qwen4 Metal/C++ engine, Muse integration, SQLite history/memory, attachments, web research, speech helper, and tests |
| `native/voice/` | Mac Voice native bridge, streaming speech worker, and Outlook automation |
| `voice/` | Shared SwiftUI `AneesVoiceKit` framework (Mac + iPad), desktop vision/input/agent modules, and `AneesVoicePad` iPhone/iPad app sources and tests |
| `voice-service/` | Optional HTTPS text gateway for Paired Mac and remote OpenAI Voice modes |
| `AneesVoice.xcodeproj/` | Shared Xcode project and schemes (`AneesVoiceKit`, `AneesVoicePad`) |
| `tools/` | Offline wiki generator/verifier (`anees_wiki.py`), PLE/Omni utilities, and M4 build patches |
| `mcp/` | Native stdio MCP server (`qwen_native_mcp.py`), Claude Code gate/command, and client smoke tests |
| `wiki/` | Offline documentation chapters, generated index (`README.md`), source map (`reference.md`), and review record (`review.json`) |
| `*.sh` | Build, model download, quantization, CLI, benchmark, and optional local server launchers |

## Documentation

- [`wiki/README.md`](wiki/README.md) — Complete offline documentation index
- [`wiki/overview.md`](wiki/overview.md) — Architecture, capabilities, and privacy model
- [`wiki/development.md`](wiki/development.md) — Detailed setup, model prep, build, and test guide
- [`wiki/voice.md`](wiki/voice.md) — Mac Voice, Live Desktop, Desktop Agent, iPad companion, and remote modes
- [`wiki/integrations.md`](wiki/integrations.md) — CLI flags, Codex/Claude Code MCP connectors, and local servers
- [`wiki/maintenance.md`](wiki/maintenance.md) & [`AGENTS.md`](AGENTS.md) — Development workflow and keeping the offline wiki in sync with code changes
