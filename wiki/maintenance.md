# Maintaining the wiki

## How Anees knows about itself

The system message in a new Mac chat identifies Anees and its selected language model. It explains how to use any saved facts the app supplies and how to wrap requested downloadable files for local generation. For a question about Anees, including Voice mode, the app looks up relevant sections in the bundled wiki and supplies the current app version, model, quantization and loading mode. It refreshes these details on each wiki turn. The visible prompt stays as typed. The links beneath the reply identify the sections supplied. Opening a link or searching Help does not call the model.

The documentation is independent of personal memories and works with Memory Off. A wiki turn skips new saved-memory retrieval and web requests. Previous chat tokens still provide conversation context. The CLI and MCP tools use their own prompts.

## How wiki search and follow-ups work

`native/anees-wiki.h` recognizes common English and Arabic questions in Auto web and Offline. It matches topic words against headings and body text. Model questions use the current selection unless you name a different model. For example, ask “How do I switch to Muse Glimmer 1.5?” while using Qwen4 to retrieve Model Settings instructions. For Mac Voice questions, try “Does Anees support live desktop vision?”, “What are your Outlook commands?” or “How do I use desktop control in Anees?”. Short follow-ups can reuse a previous topic. Use `/wiki` before a question to request this path explicitly. Search web and Deep Research otherwise keep their normal behavior.

The app includes at most two whole sections in a 460-token excerpt budget. It leaves at least 256 tokens for the answer and any reasoning. A nearly full chat may need a new conversation. Accepted input tokens, including documentation excerpts, can stay in that chat’s saved context. Opening a source link shows the current packaged article. New builds can change it. Earlier answers remain as originally written.

## Update documentation with the code

Edit the Markdown chapter for each changed behavior while editing the code. Review affected examples, limits, privacy claims, related chapters and tests. Each chapter starts with one `#` title. Each `##` heading must be unique across the wiki. Keep each topic self-contained and short enough to use as evidence. Put a new chapter in `CHAPTERS` in `tools/anees_wiki.py`.

Run the following in the project folder.

```sh
python3 tools/anees_wiki.py --update
python3 tools/anees_wiki.py --check
python3 tools/test_anees_wiki.py
```

The update regenerates `wiki/README.md`, `wiki/reference.md` and `wiki/review.json`. Keep them with the code and chapter changes. The source map in the reference lists the primary review chapter for each tracked file.

## How the build detects outdated chapters

The generator compares file contents against the last review record. A source addition, deletion or edit requires a change to its assigned chapter before packaging. The generator reads limits, versions, flags and file names from the source tree. A developer still verifies the prose. A changed document alone cannot prove its accuracy. The check also flags renamed headings used by search hints. If an older chat links to a retired heading, the reader offers a search instead of opening an unrelated page.

If a review confirms that a change has no documentation impact, record why. For instance, after renaming a private variable in the engine without changing behavior, run the following command.

```sh
python3 tools/anees_wiki.py --update --review engine --reason "Renamed a local variable only"
```

Use the actual affected chapter name and reason. The check covers first-party code under `native`, `tools` and `mcp`, top-level shell scripts and the Voice sources below.

## Review Voice sources and shared build settings

Review `wiki/voice.md` for changes in `voice/`, `voice-service/`, `native/voice/` and `AneesVoice.xcodeproj/`. It also covers the speaking voice files `native/speak.mm`, `native/build-voice.sh` and `download-voice.sh`. This includes shared schemes, project settings, entitlements, privacy manifests and supported CMake and package files. Check the generated source map for new paths. Add new file types to the generator and its tests when needed.

Identify the app and platform in each Voice topic. Document only features available in that build. Keep credentials, personal data, model assets, logs, dependencies and build products outside the source folders. The generator skips personal Xcode state and common build and dependency directories.

## Package and verify a wiki change

Build each edition from the project root. The build refreshes the wiki and includes `AneesWiki.json` in the signed app. Only the chapter text and topic metadata go into the wiki resource. Restart the app after rebuilding so the new process reads the updated resource.

```sh
./build-native.sh --q4
./build-native.sh
./Anees.app/Contents/MacOS/Anees --check-wiki
./Anees.app/Contents/MacOS/Anees --check-wiki-live
./Anees.app/Contents/MacOS/Anees --check-memory
./Anees.app/Contents/MacOS/Anees --check-history
"Anees IQ3.app/Contents/MacOS/Anees" --check-wiki
```

The first wiki check exercises routing, retrieval, rendering and prompt details for all three models and their formats. It can check Muse and Gemma settings without their weights. The live check also generates answers with the edition’s default Qwen4 model. Run the live, memory and history checks in each edition after routing or prompt changes. These tests use isolated chats. For manual verification, open Help, search for a changed topic, ask about it in a fresh Offline chat, then follow the source link.
