# Anees folder structure

Snapshot of the `/Users/ramadan-macbook/qwen4-ipad-test` workspace: a local-first native AI assistant ("Anees") for Apple silicon Macs, with an iPhone/iPad companion app. Sizes were measured on 2026-12-26.

## Tracked source (in Git)

| Path | Size | Purpose |
| --- | --- | --- |
| `native/` | 1.3 MB / 96 files | The core macOS app. Objective-C++ AppKit UI (`mac.mm`, 1,287 lines), CLI entry point (`main.mm`), custom Metal MoE inference engine (`moe.metal`, `moe-q4.metal`, `moe-iq2.metal`, `iq-tables.metal`, `ops.metal`, `attention.metal`, `qsa.metal`), expert streaming (`experts.h`, 1,063 lines), embedded Muse runtime glue (`muse.h`, `muse.cmake`), SQLite history/memory, attachments, web research, speech helper, plus ~25 `test-*.{h,mm}` files |
| `native/voice/` | 80 KB | Mac Voice native bridge (`mac-voice.h`, `stream-speech.h`) and Outlook automation (`outlook.swift`) |
| `native/fixtures/` | 52 KB | Test media: `clip.mp4`, `picture.png`, `document.docx`, `report.pdf`, `note.txt` |
| `voice/` | 512 KB / 23 files | Shared SwiftUI `AneesVoiceKit` framework. `Shared/` (14 files: session, audio, screen, desktop agent/input/stream/review, overlay, cloud, spoken commands), `iPad/` (`AneesVoicePadApp.swift`, `ActionCanvas.swift`, `ActionIntents.swift`, local-model and Whisper probe bridges), `Tests/` |
| `voice-service/` | 88 KB | Optional HTTPS text gateway — `server.py`, `test_server.py`, README |
| `AneesVoice.xcodeproj/` | — | Shared Xcode project with the `AneesVoiceKit` and `AneesVoicePad` schemes |
| `tools/` | 204 KB / 14 files | Offline wiki generator/verifier (`anees_wiki.py`, `test_anees_wiki.py`), PLE/Omni utilities, and `tools/m4/` build patches |
| `mcp/` | ~5 KB source | stdio MCP servers for Codex/Claude Code (`qwen_native_mcp.py`, `qwen_local_mcp.py`, `claude_qwen_gate.py`) plus smoke tests. A 49 MB `.venv/` lives here (gitignored) |
| `wiki/` | 152 KB / 12 files | Offline documentation chapters, generated index (`README.md`), source map (`reference.md`), review record (`review.json`) |
| Root `*.sh` | — | ~20 launchers: builds (`build-native.sh`, `build-m4.sh`), model downloads (`download-model.sh`, `-muse`, `-vision`, `-speech`), quantization (`make-iq2.sh`, `make-iq3.sh`), CLI (`qwen-4bit.sh`, `qwen-native.sh`), servers (`server*.sh`), benchmarks |
| Root `*.md` | — | `README.md`, `AGENTS.md`, and design/progress docs (`ANEES-VOICE-PLAN.md`, `ANEES-VOICE-PROGRESS.md`, `QWEN4-NATIVE.md`, `QWEN4-M4.md`, `QWEN4-4BIT.md`) |

## Generated / untracked (all gitignored)

| Path | Size | Contents |
| --- | --- | --- |
| `models/` | **125 GB** (20 entries) | Qwen4-35B-A3B shards, Muse Glimmer 1.5 30B variants, MTP prediction heads, vision encoder (`mmproj-*`), Whisper + Silero speech models, checksums |
| `llama.cpp/` | 2.1 GB | Upstream checkout pinned at revision `1579b02`, needed to compile the embedded Muse runtime |
| `build-voice/` | 5.5 GB | Per-platform voice outputs: `mac/`, `iphone/`, `ipad/`, `ios-sim/`, `device/`, `omni/` plus build logs |
| `build-native/` | 531 MB | Compiled Mac engine + packaged bundles (`q4/` subdir for the Q4 edition) |
| `build-m4/` | 146 MB | Older M4-targeted llama.cpp build tree |
| App bundles | 8–29 MB each | `Anees.app`, `Anees IQ3.app`, `Anees Voice Test.app`, `Anees IQ3 Voice Test.app`, `Qwen4 Draft.app` |
| `Early Versions/` | — | Historical app releases (v1.0–1.5) with comparison scripts |
| Root `*.log` | — | ~25 build/benchmark/eval logs |

## How it fits together

`build-native.sh` is the central build entry point: it bundles the wiki into JSON, concatenates the seven `.metal` shader sources into a single `qwen.metal`, compiles `native/main.mm` with `clang++ -std=c++17`, builds the llama.cpp static lib for Muse, then assembles and codesigns either `Anees.app` (Q4 edition) or `Anees IQ3.app`. The app expects `models/` to sit beside the bundle since it sets its working directory to the bundle's parent folder.

The two largest things by far are `models/` (125 GB of weights) and `llama.cpp/` (2.1 GB upstream source) — both intentionally excluded from Git, so a fresh clone needs the setup steps in the README before anything builds.