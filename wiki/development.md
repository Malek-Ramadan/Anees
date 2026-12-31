# Building and testing Anees

## What you need on a Mac

Anees targets Apple silicon and was developed on a 24 GB M4 Pro. The app declares macOS 15.0 as its minimum version and macOS permission descriptions (Microphone, Screen Capture, System Audio, Bluetooth and Apple Events Automation for Office Co-Pilot) in `native/Info.plist`. The Metal engine checks for a GPU with a 32-thread SIMD width. Qwen4 can stream a subset of experts. Muse and Gemma are dense and can use much of the file size in memory even in Hybrid. Keep them on a fast local disk and leave space for macOS swap.

Run commands from the project folder. For a rebuild, install Xcode with the macOS SDK, Python 3 and CMake. Keep the local `llama.cpp` source tree alongside `native`. Both Mac editions build the Muse and Gemma runtimes from it. Check the tools before downloading large files.

```bash
xcrun --show-sdk-path
clang++ --version
python3 --version
cmake --version
```

## Preparing the 4-bit model

The default format for Anees.app uses Qwen4-35B-A3B in three Q4_K_M GGUF shards. They total about 32.9 GB. `./download-model.sh` uses the filenames in `models/SHA256SUMS` to resume downloads from `ggml-org/Qwen4-35B-A3B-GGUF` and verify the complete files. The first shard contains the tokenizer and metadata. The second includes the Engram table.

Both native builds also require `models/mtp-Qwen4-35B-A3B-Q8_0.gguf`, a separate prediction head of about 2 GB. The shard downloader skips it. Restore the matching file from the model release or a verified local copy. To verify an existing set without downloading anything, run these checks.

```bash
(cd models && shasum -a 256 -c SHA256SUMS && shasum -a 256 -c SHA256SUMS.mtp)
```

## Preparing the IQ3 model

The IQ3 format reads `models/Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf`, `models/ple-iq4nl-from-ggml-org.gguf` and the same Q8_0 prediction head as the 4-bit app. The core is about 16.1 GB. Its routed experts use fewer bits than the original checkpoint. The separate PLE file supplies the Engram rows at runtime.

If these derived files are missing, `make-iq3.sh` requires the original shards, the project's patched `llama.cpp/build-mac/bin/llama-quantize` and the importance matrix identified by `models/SHA256SUMS.imatrix`. The PLE tool uses an APFS copy-on-write clone of the second shard. Each command refuses to replace an existing output. Run only the steps needed for missing files.

```bash
(cd models && shasum -a 256 -c SHA256SUMS.imatrix)
./make-iq3.sh
python3 tools/make_ple_only.py models/Qwen4-35B-A3B-Q4_K_M-00002-of-00003.gguf models/ple-iq4nl-from-ggml-org.gguf
```

## Preparing the IQ2 model

IQ2 uses `models/Qwen4-35B-A3B-experts-IQ2XS-IQ3XXS-core.gguf` (about 12.6 GiB), the same PLE file as IQ3 and the shared Q8_0 prediction head. To create a missing core locally, use the three original Q4_K_M shards, the project's patched `llama.cpp/build-mac/bin/llama-quantize` and the matching importance matrix.

```bash
(cd models && shasum -a 256 -c SHA256SUMS.imatrix) && ./make-iq2.sh
```

The script converts only routed expert weights and omits the Engram table. It makes no downloads and refuses to overwrite an existing core. Use the PLE command in the IQ3 instructions if the shared file is missing. Rebuild each app after installing the core.

## Installing Muse Glimmer 1.5 weights

Each Muse Glimmer 1.5 30B text format uses one file in `models`. Choose the format in Model Settings and start the download, or run the corresponding command from the project folder. The Mac apps share these files. A new Muse download needs no rebuild.

- `./download-muse.sh q4` installs Q4_K_M, about 16.94 GB.
- `./download-muse.sh iq3` installs IQ3_S, about 12.52 GB.
- `./download-muse.sh iq2` installs IQ2_XS, about 8.71 GB.
- `./download-muse.sh all` installs all three, about 38.17 GB.

The downloader requests the selected files from `AtomicChat/Muse-Glimmer-1.5-30B-GGUF` on Hugging Face at a fixed revision. It sends no chat text or saved memories. It checks for space to leave 5 GiB free, resumes partial downloads and verifies the file size and SHA-256 before installation. To resume an interrupted transfer, run the same command again. Existing mismatched models are left untouched.

## Installing Gemma 4 E4B weights

Run `./download-gemma.sh`, or choose Gemma in Model Settings and click Download. It installs three files in `models`, about 5.27 GB in total. No rebuild is needed.

- `gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf` is the language model (4.22 GB).
- `mmproj-gemma-4-E4B-it-qat-BF16.gguf` is the vision projector (0.99 GB).
- `mtp-gemma-4-E4B-it-qat-Q4_0.gguf` is the draft head (0.06 GB).

The files come from `unsloth/gemma-4-E4B-it-qat-GGUF` on Hugging Face at a fixed revision, under the Apache 2.0 license. The script leaves 5 GiB free, resumes partial downloads and verifies sizes and SHA-256 digests. It installs the language model last and leaves existing mismatched files untouched.

## Installing vision and speech support

Text chat and document extraction work without the optional media weights. The following visual encoder is for Qwen4. Run `./download-vision.sh` to install or verify the Q8_0 visual encoder for photos, screenshots and video frames. Run `./download-speech.sh` to install or verify the Whisper large-v3-turbo Q5 recognizer for video sound, the larger large-v3 Q5 recognizer for Voice, and the Silero voice activity detector. Both scripts check file sizes and SHA-256 digests, and leave an existing mismatched file untouched.

The speech helper itself is built by `native/build-speech.sh`. The first build fetches the pinned whisper.cpp 1.9.6 source archive unless a local copy exists in `build-native`. It verifies the archive and builds static libraries with CMake. An offline rebuild needs the archive available in advance.

Run `./download-voice.sh` for Supertonic 3, the voice that speaks replies. `native/build-voice.sh` compiles its helper, AneesSpeak, from `native/speak.mm`. The first build fetches the pinned ONNX Runtime 1.28.3 and verifies it. The script stops if the library contains network code, because later Mac releases include usage reporting.

## Building and launching each edition

Build the main 4-bit app with the following commands. Save drafts and quit an earlier copy before replacing its bundle. Open the rebuilt copy to run the new code.

```bash
./build-native.sh --q4
open "Anees.app"
```

To build the app that defaults to IQ3, use these commands instead.

```bash
./build-native.sh
open "Anees IQ3.app"
```

Each build also creates the Qwen-only terminal program `qwen` in `build-native/q4` or `build-native` respectively. The build refreshes the wiki and checks affected chapters before compiling. See the maintenance chapter if the build reports a stale page. The two builds share the llama.cpp and speech build directories, so run them sequentially. To stage a separate test app alongside the originals, use `QWEN_APP_PATH="Anees Test.app" ./build-native.sh --q4`. A new filename alone does not isolate the app’s preferences or databases.

## Building the local Muse and Gemma runtime

`build-native.sh` uses CMake 3.19 or newer to compile static llama.cpp and ggml libraries in `build-native/llama` with Accelerate and embedded Metal shaders. This leaves the separate Qwen quantizer build in `llama.cpp/build-mac` untouched. The project uses llama.cpp revision `1579b02` with the `muse-glimmer` architecture.

`native/muse.cmake` applies `native/muse.patch` to a generated copy of `muse-glimmer.cpp` in the build directory. The patch lets Core in RAM keep the token embeddings, final normalization and output projection file-backed while it preloads the 52 transformer blocks. The checked-out source stays unchanged.

The libraries link directly into each Mac app. Muse and Gemma inference needs no server or external llama.cpp library. The build also links llama.cpp’s `mtmd` library for Gemma’s vision projector, with video and subprocess support disabled. It copies the llama.cpp license, `download-muse.sh` and `download-gemma.sh` into the app resources and leaves model weights outside the bundle.

## What the build packages

`build-native.sh` runs `native/layout.py`, which uses the GGUF reader in `tools/make_ple_only.py`. After checking file sizes and header hashes, it writes all available Qwen layouts into `layout.inc`. The `QWEN_Q4` definition selects the initial format. The default layout and shared Q8 prediction head are required. A missing or invalid alternate layout is skipped with a warning. Install it and rebuild to enable it. Both editions include the IQ2, IQ3 and Q4_K Metal kernels. The script assembles `qwen.metal` from native shaders, compiles the command line program and exercises its Metal pipelines before packaging the Mac app.

The app contains `Contents/MacOS/Anees`, `Contents/Helpers/QwenSpeech`, `Contents/Helpers/AneesSpeak` with its ONNX Runtime library in `Contents/Frameworks`, the offline wiki in `Contents/Resources/AneesWiki.json`, shader source, licenses and bundle metadata. The helpers, shared AneesVoiceKit framework in `Contents/Frameworks`, and app are signed with `CODESIGN_IDENTITY` when set, with a local `Anees Local Dev` Code Signing certificate in Keychain Access when available, or with local ad hoc signatures otherwise. Using a stable local Code Signing certificate prevents macOS from invalidating Accessibility and Screen Recording permissions on rebuilds. Keep the app beside the external `models` directory. At startup `native/mac.mm` makes the bundle’s parent the working directory, so moving the app alone can break model loading.

## Where to change the code

- `native/mac.mm` owns the AppKit window, menus, draft controls and submission queue. `native/model-panel.h` handles Model Settings. `native/main.mm` handles terminal arguments.
- `native/runtime.h` defines all three model families, their file requirements and memory estimates. `native/muse.h` handles Muse tokenization, loading and generation. `download-muse.sh` installs the supported Muse checkpoints. `native/gemma.h` and `download-gemma.sh` do the same for Gemma, including vision and draft decoding.
- `native/chat.h` manages Qwen generation. `native/tokenizer.h` formats Qwen turns and `native/reply.h` budgets reasoning and answers.
- `native/engine.h` runs Qwen. `native/experts.h` and `native/reclaim.h` coordinate weight reads and memory reuse.
- `native/chat-history.h` and `native/chat-memory.h` connect the interface to local storage. `native/transcript.h` and `native/markdown.h` render replies.
- `native/attachments.h` prepares files. `native/web-plan.h` and `native/web-research.h` select and retrieve web evidence. `native/speech.mm` runs in the separate speech recognition helper. `native/speak.mm` runs in the speaking voice helper, which `voice/Shared/NaturalVoice.swift` starts and stops.

## Checking a new build

Start with the following checks on the main app. The signature check verifies the finished bundle. The CLI check creates Metal pipelines. The UI and Markdown checks write example images in `build-native`. The web check uses local fixtures. None of these proves that the full model can generate a reply.

```bash
codesign --verify --deep --strict "Anees.app"
./qwen-4bit.sh --check
app="Anees.app/Contents/MacOS/Anees"
"$app" --check-ui
"$app" --check-markdown
"$app" --check-web
"$app" --check-wiki
```

For IQ3, use `./qwen-native.sh --check` and set `app="Anees IQ3.app/Contents/MacOS/Anees"`. A failed check returns a nonzero status. Run each test separately to identify the failing subsystem.

## Testing real replies, storage and media

Run a full generation test after changing the inference loop. The history and memory checks use temporary stores. The history test also starts a second process to verify that it can reopen and continue a conversation.

```bash
app="Anees.app/Contents/MacOS/Anees"
"$app" --check-wiki-live
"$app" --check-chat
"$app" --check-history
"$app" --check-memory
```

With Qwen Q4_K_M and IQ3 installed, run `"$app" --check-models` for live cross-format follow-ups, settings panel previews and preference checks. It also switches the isolated Qwen conversation to IQ2 when available. The Muse controls, download commands, RAM limits and GPU layer budgets are checked without starting downloads.

To test 4-bit Muse inference and memory use, run `"$app" --check-muse q4 hybrid` with the Q4_K_M file installed. Substitute `iq3` or `iq2` for a different file and `core` or `full` to exercise a preload. The check uses a temporary chat and verifies a reply, a switch to Qwen4 and a follow-up after reopening the Muse conversation. For Gemma, run `"$app" --check-gemma core`, or substitute `hybrid` or `full`.

`native/test-iq2-kernel.mm` compares both Qwen Metal paths against CPU calculations using real IQ2 weights. `native/test-loading.mm` exercises Qwen RAM and Hybrid paths with small synthetic fixtures. Compile it using the command at the top of the file.

The wiki checks run offline. `--check-wiki-live` also exercises the local model. With the media files installed, use `--check-files` for mixed documents, visual recall and cancellation. `QWEN_APP_PATH="Anees.app" native/test-speech.sh` uses FFmpeg to prepare a spoken clip and silent and tone controls before testing transcription. The script defaults to IQ3 without the override. `--check-web-live` makes real public network requests. Use `--check-web` when testing offline.

## Measuring performance and memory release

Run `python3 native/test-memory.py --q4` for a short interactive test of idle memory release and follow-up recall. Omit `--q4` for IQ3. This measures process footprint and system memory statistics. It tests a different feature from `--check-memory`, which exercises saved facts.

Use `./qwen-4bit.sh --seed 1 --tokens 64 --prompt "Explain how a bicycle works."` for a repeatable short workload. Match context, seed, prompt, token limit and Think settings when comparing runs. Separate time spent reading the prompt from output speed. For kernel checks, reference comparisons and longer regressions, see `QWEN4-NATIVE.md` and `QWEN4-4BIT.md`. Some comparisons require archived engines or a separate llama.cpp build.

## Diagnosing build and startup failures

- For an unexpected file size or incompatible GGUF header, check filenames and full checksums against the expected release. A different quantization requires its own compatible layout and kernels.
- If the app opens but cannot load the model, inspect the adjacent `models` directory. Only Qwen IQ2 and IQ3 require the shared PLE file when inference starts.
- If the compiler cannot find the SDK, check `xcrun --show-sdk-path`. For a Metal error, run the matching CLI with `--check`.
- If generation pauses, reduce other workloads and check disk space. `native/runtime.h` can pause when less than 5 GiB remains or memory pressure stays critical.
- After changing source, rebuild explicitly. The CLI wrappers only trigger a build when their executable is missing.

## Build and test the Voice interface

Anees 2.9 and Anees IQ3 2.7 compile AneesVoiceKit through the shared Xcode scheme and package it within the existing app. Run each app with `--check-voice` to exercise opening the Voice sheet, preserving a draft and ending a session. Use `--check-voice-vision` (or `--check-voice-vision gemma`) to test projection with synthetic colors, chronological live frames and stale-frame rejection. Use `--check-voice-live` to test local generation with the default Qwen format or pass a selected format such as `muse.iq2` or `qwen.iq2`. The iPhone and iPad companion is built with the AneesVoicePad scheme. Its simulator preview does not require model weights. Device builds use the existing llama.xcframework under llama.cpp/build-apple and the verified whisper.cpp 1.9.6 source under build-native. Both link to one ggml runtime. The Model test tab is an experimental hardware test. Its results require a physical iPad and downloaded model files.

## Inspect the experimental MiniCPM assets

Run `python3 tools/anees_omni.py --quant Q4_K_M` to inventory the optional MiniCPM-o 4.5 files offline. Use `--download` only for an intentional Hugging Face download, then `--verify` for local hash checks. Q4_K_M needs about 8.9 GB on disk, Q8_0 about 12.6 GB and both share components for a total of about 17.6 GB. These are separate research files. Neither Mac app uses them as a live provider. File verification alone cannot qualify speed, speech or video.

## Export a smaller Qwen Engram file for experiments

Use `python3 tools/export_voice_ple.py --output /path/to/new-prefix.gguf` to export exactly the 11,822,289,472-byte prefix required by the Qwen IQ2 and IQ3 table reader. The command compares the table with the original Q4 shard, checks free disk space, streams a SHA-256 digest and refuses to replace an existing file. `--test` exercises publication with small synthetic data. The compact export is accepted by the experimental iPad Qwen split-file probe. Its digest is pinned from this workspace. Physical device qualification is pending.
