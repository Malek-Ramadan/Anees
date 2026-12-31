# Build reference

## Versions and model limits

The default model in both apps is Qwen4-35B-A3B. Anees.app 2.9 defaults to `Q4_K_M`. Anees IQ3.app 2.7 defaults to `IQ3`. Qwen4 also supports `IQ2` (2-bit). In Model Settings, either app can switch to Muse Glimmer 1.5 30B with `Q4_K_M`, `IQ3_S` or `IQ2_XS`, or to Gemma 4 E4B with `QAT Q4_K_XL`. All three models offer Hybrid, Core in RAM and Full model in RAM, subject to available files and memory. Both apps require macOS 15.0 or later.

- The native session defaults to 32,768 tokens. Think defaults to 2,048 reasoning tokens.
- Qwen4 has 40 layers, 8 routed experts per token per layer, 248,320 vocabulary entries and a maximum batch of 8 tokens.
- Qwen4’s 4-bit Hybrid adaptive buffer budget targets 5 GB and has a ceiling of 7.6 GB. This only covers model buffers.
- Muse Glimmer runs its dense network in llama.cpp without an expert cache.
- Gemma 4 E4B also runs in llama.cpp, with a draft head and a vision projector for Voice.
- A message accepts up to 4 files.

## App diagnostics

Invoke one flag at a time on the executable inside the app bundle. The live web test makes network requests. Some checks require the local models or extra fixtures.

`--check-chat`, `--check-export`, `--check-export-live`, `--check-files`, `--check-gemma`, `--check-history`, `--check-markdown`, `--check-memory`, `--check-models`, `--check-muse`, `--check-speech`, `--check-ui`, `--check-voice`, `--check-voice-live`, `--check-voice-vision`, `--check-web`, `--check-web-live`, `--check-wiki`, `--check-wiki-live`.

## Command line flags

The native terminal executable accepts the following long options. Run `./qwen-4bit.sh --help` for argument syntax.

`--api-key-file`, `--batch`, `--check`, `--ctx`, `--draft`, `--eval`, `--final-only`, `--full-draft`, `--greedy`, `--help`, `--load`, `--model-name`, `--no-lookup`, `--no-spare`, `--port`, `--prompt`, `--quant`, `--seed`, `--serve`, `--stdin`, `--think`, `--think-budget`, `--tokens`.

## Source files for overview

Review `wiki/overview.md` when these files change.

- `native/mac.mm`

## Source files for guide

Review `wiki/guide.md` when these files change.

- `native/markdown.h`
- `native/model-panel.h`
- `native/reply.h`
- `native/test-markdown.h`
- `native/test-models.h`
- `native/test-reply.mm`
- `native/transcript.h`

## Source files for engine

Review `wiki/engine.md` when these files change.

- `native/attention.metal`
- `native/chat.h`
- `native/engine.h`
- `native/eval.h`
- `native/experts.h`
- `native/gemma.h`
- `native/iq-tables.metal`
- `native/layout.py`
- `native/moe-iq2.metal`
- `native/moe-q4.metal`
- `native/moe.metal`
- `native/muse.h`
- `native/ops.metal`
- `native/pack-q4.py`
- `native/qsa.metal`
- `native/reclaim.h`
- `native/runtime.h`
- `native/test-context.mm`
- `native/test-experts.mm`
- `native/test-gdn.mm`
- `native/test-iq2-kernel.mm`
- `native/test-loading.mm`
- `native/test-memory.py`
- `native/test-paged.mm`
- `native/test-q4-kernel.mm`
- `native/test-resume.mm`
- `native/test-ring.mm`
- `native/test-tokenizer.mm`
- `native/tokenizer.h`

## Source files for memory

Review `wiki/memory.md` when these files change.

- `native/chat-history.h`
- `native/chat-memory.h`
- `native/history-panel.h`
- `native/history.h`
- `native/memory-request.h`
- `native/memory-store.h`
- `native/private-db.h`
- `native/test-chat-history.h`
- `native/test-history.mm`
- `native/test-memory-request.mm`
- `native/test-memory-store.mm`

## Source files for inputs

Review `wiki/inputs.md` when these files change.

- `download-speech.sh`
- `download-vision.sh`
- `native/attachment-audio.h`
- `native/attachment-docs.h`
- `native/attachment-media.h`
- `native/attachment-ui.h`
- `native/attachments.h`
- `native/build-speech.sh`
- `native/file-export.h`
- `native/speech-client.h`
- `native/speech.mm`
- `native/test-attachments.h`
- `native/test-export.h`
- `native/test-speech.sh`
- `native/test-web-fetch.mm`
- `native/test-web-plan.mm`
- `native/test-web-search.mm`
- `native/test-web.h`
- `native/vision-encoder.h`
- `native/web-citations.h`
- `native/web-fetch.h`
- `native/web-plan.h`
- `native/web-reader.h`
- `native/web-research.h`
- `native/web-search.h`

## Source files for voice

Review `wiki/voice.md` when these files change.

- `AneesVoice.xcodeproj/project.pbxproj`
- `AneesVoice.xcodeproj/xcshareddata/xcschemes/AneesVoiceKit.xcscheme`
- `AneesVoice.xcodeproj/xcshareddata/xcschemes/AneesVoicePad.xcscheme`
- `download-voice.sh`
- `native/build-voice.sh`
- `native/speak.mm`
- `native/voice/mac-voice.h`
- `native/voice/outlook.swift`
- `native/voice/stream-speech.h`
- `native/voice/test-speak.py`
- `native/voice/test-stream-speech.py`
- `native/voice/test-voice-pipe.sh`
- `native/voice/test-voice-pipe.swift`
- `voice-service/server.py`
- `voice-service/test_server.py`
- `voice/Shared/ArabicCommand.swift`
- `voice/Shared/ArabicReply.swift`
- `voice/Shared/DesktopAgent.swift`
- `voice/Shared/DesktopCopilot.swift`
- `voice/Shared/DesktopInput.swift`
- `voice/Shared/DesktopOverlay.swift`
- `voice/Shared/DesktopReview.swift`
- `voice/Shared/DesktopStream.swift`
- `voice/Shared/HeardSpeech.swift`
- `voice/Shared/LiveDesktop.swift`
- `voice/Shared/MacExcelUI.swift`
- `voice/Shared/MacOfficeBridge.swift`
- `voice/Shared/MacOfficeExcel.swift`
- `voice/Shared/MacOfficeIntents.swift`
- `voice/Shared/MacOfficeWordPowerPoint.swift`
- `voice/Shared/MacSystemControl.swift`
- `voice/Shared/MacSystemSettingsNavigator.swift`
- `voice/Shared/MacWindowTiler.swift`
- `voice/Shared/MacWorkflow.swift`
- `voice/Shared/NaturalVoice.swift`
- `voice/Shared/PaintDrawing.swift`
- `voice/Shared/ScreenAnswer.swift`
- `voice/Shared/ScreenBlockers.swift`
- `voice/Shared/SpeechOutput.swift`
- `voice/Shared/SpokenCommand.swift`
- `voice/Shared/VoiceAction.swift`
- `voice/Shared/VoiceAudio.swift`
- `voice/Shared/VoiceCloud.swift`
- `voice/Shared/VoiceScreen.swift`
- `voice/Shared/VoiceSession.swift`
- `voice/Shared/VoiceTelemetry.swift`
- `voice/Shared/VoiceView.swift`
- `voice/Tests/VoicePadUITests.swift`
- `voice/Tests/VoiceSessionTests.swift`
- `voice/iPad/ActionCanvas.swift`
- `voice/iPad/ActionIntents.swift`
- `voice/iPad/AneesVoicePadApp.swift`
- `voice/iPad/LocalModelProbe.swift`
- `voice/iPad/QwenPromptBridge.mm`
- `voice/iPad/WhisperProbeBridge.cpp`
- `voice/iPad/WhisperProbeBridge.h`

## Source files for development

Review `wiki/development.md` when these files change.

- `bench-cache.sh`
- `bench-server.sh`
- `build-m4.sh`
- `build-native.sh`
- `download-gemma.sh`
- `download-model.sh`
- `download-muse.sh`
- `mac-check.sh`
- `make-iq2.sh`
- `make-iq3.sh`
- `native/Info.plist`
- `native/baseline.cpp`
- `native/baseline.sh`
- `native/compare-q4.py`
- `native/compare-versions.py`
- `native/guard.py`
- `native/measure.py`
- `native/muse.cmake`
- `native/muse.patch`
- `native/regression.py`
- `tools/anees_omni.py`
- `tools/export_voice_ple.py`
- `tools/m4/bench.py`
- `tools/m4/cli.patch`
- `tools/m4/graph.patch`
- `tools/m4/iq3.patch`
- `tools/m4/loader.cmake`
- `tools/m4/loader.patch`
- `tools/make_ple_only.py`
- `tools/qwen4-dense.cpp`
- `tools/test_anees_omni.py`

## Source files for integrations

Review `wiki/integrations.md` when these files change.

- `chat-fast.sh`
- `chat.sh`
- `mcp/claude_qwen_gate.py`
- `mcp/qwen.md`
- `mcp/qwen_local_mcp.py`
- `mcp/qwen_native_mcp.py`
- `mcp/test_claude.py`
- `mcp/test_codex.py`
- `native/main.mm`
- `native/openai-server.h`
- `native/test-openai-server.mm`
- `qwen-4bit.sh`
- `qwen-m4.sh`
- `qwen-native.sh`
- `server-claude.sh`
- `server-fast.sh`
- `server-native.sh`
- `server.sh`
- `tools/print-api-key.sh`
- `use-local-model.sh`

## Source files for maintenance

Review `wiki/maintenance.md` when these files change.

- `native/anees-wiki.h`
- `native/test-wiki.h`
- `native/wiki-panel.h`
- `tools/anees_wiki.py`
- `tools/test_anees_wiki.py`
