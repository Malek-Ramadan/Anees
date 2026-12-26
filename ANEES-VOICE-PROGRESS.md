# Anees Voice implementation ledger

## Real-Time Multimodal Desktop Co-Pilot upgrade · 26 December 2026

Rebuilt **Anees.app** (2.9, Q4_K_M default) and **Anees IQ3.app** (2.7, IQ3 default) with the Real-Time Multimodal Desktop Co-Pilot architecture inside `AneesVoiceKit` and `LocalChat`:

### What changed

- **Core Co-Pilot modules & canonical tool schema (`voice/Shared/DesktopCopilot.swift`, `AneesVoice.xcodeproj/project.pbxproj`):**
  - Added `CopilotActionSpeed` (`deliberate`, `balanced`, `fast`), `CopilotVoiceMode` (`continuous`, `pushToTalk`), `CopilotHotkey` + Carbon `GlobalHotkeyManager` + `AneesGlobalHotkeyBridge` (customizable global shortcut, default `⌃ Space`), `OverlayStyleSettings` (customizable card background/text/accent colors + natural voice/text color command parser), persistent `CopilotSettings` (`UserDefaults`-backed custom instructions, speed, hotkey, overlay styling, safety toggle), `CopilotPermissionState` onboarding diagnostics, `DoubleEscapeDetector` + `GlobalSafetyMonitor` (double-tap `Esc` within 500 ms kill switch + User Input Priority takeover detector), `SafetyInterceptor` (real-time pre-action risk check across sending emails/messages, deleting files/data, payments/purchases, and system modifications), `CopilotToolSchema` JSON definitions, and `RealtimeMultimodalClient` streaming protocol.
- **Adaptive-FPS zero-retention streaming (`voice/Shared/DesktopStream.swift`, `voice/Shared/LiveDesktop.swift`):**
  - Added `AdaptiveCaptureCadence` (2 FPS idle, dynamically ramping up to 6 FPS via `SCStream.updateConfiguration` during UI motion, speech onset, typing, or active agent execution) with in-memory frame fingerprinting and speculative pre-warming (`prepareSpeculatively()`) and zero disk persistence.
- **Transparent full-screen vector overlay, On-Screen Text Cards & Minimal Floating Pill UI (`voice/Shared/DesktopOverlay.swift`):**
  - Replaced single-marker overlay with layered click-through `DesktopAnnotationCanvas` supporting `draw_circle`, `draw_box`, `draw_arrow`, `draw_spotlight` (dimmed screen scrim with bright rounded cutout), and customizable `show_text` On-Screen Text Cards.
  - Upgraded the floating bar to a compact **Floating Pill UI** with color-coded active state badge (`Idle`, `Listening`, `Acting`, `Paused`, `Reviewing`), always-editable mid-task redirect text field, Push-to-Talk (`PTT`) + continuous `Live` voice toggles, `Resume` button, prominent red `Stop` button, and an inline Settings (`⚙`) popover (`CopilotPillSettingsView` + `CopilotPermissionChecklistView`).
- **Action speed profiles, safety interception, global hotkey & mid-task control (`voice/Shared/DesktopAgent.swift`, `DesktopReview.swift`, `VoiceSession.swift`, `VoiceView.swift`, `native/mac.mm`):**
  - Wired `CopilotActionSpeed` and synthetic event tagging into `AgentExecutor`, injected persistent `customInstructions` and inferred default browser into `AgentPromptBuilder` / `AgentFastPath`, enforced `SafetyInterceptor` even when Auto-run is enabled, added `.paused` takeover/resume and seamless mid-task voice/text redirection, added Permission Onboarding checklist to `VoiceView`, and registered the global hotkey (`⌃ Space`) in `LocalChat` (`native/mac.mm`).
- **Offline wiki & tests (`wiki/voice.md`, `wiki/overview.md`, `wiki/reference.md`, `wiki/review.json`, `voice/Tests/VoiceSessionTests.swift`):**
  - Added unit tests for double-`Esc` kill switch, User Input Priority synthetic vs manual detection, `SafetyInterceptor` (all 4 risk categories + Auto-run override), full tool schema & overlay primitives, voice overlay color commands, Action Speed profiles, and persistent custom instructions.

### Verification on 26 December 2026

- `python3 tools/anees_wiki.py --check` & `python3 tools/test_anees_wiki.py`: passed (10 chapters, 138 topics, 162 tracked files, 5/5 tests).
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoiceKit -destination 'platform=macOS,arch=arm64' test`: passed (**35/35 tests, 0 failures**).
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoicePad -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED**.
- `Anees.app` (2.9) and `Anees IQ3.app` (2.7): both rebuilt and signed with `Anees Local Dev`, passing `codesign --verify --deep --strict`, `--check-wiki`, and `--check-voice`.

## Current installed builds · 23 December 2026, afternoon (L7 Autonomous Qwen Desktop Agent)

Rebuilt **Anees.app** (2.9, Q4_K_M default) and **Anees IQ3.app** (2.7, IQ3 default) with the real-time **Qwen Autonomous Desktop Agent** so spoken or typed requests can drive live multi-step Mac workflows directly from the ScreenCaptureKit display stream (for example, opening `https://app.diagrams.net/?splash=0` in Chrome and dragging/labeling architecture diagram shapes).

### What changed in L7

- **Warm Qwen engine, fast prefill & agent generation (`native/voice/mac-voice.h`):**
  - `AVMacVoiceProvider` now keeps the loaded Qwen `Engine` warm across consecutive Voice and Agent steps (clearing KV and visual state before every turn and releasing cleanly on `drain:`, model switch, or error) to avoid cold-reloading weights on every action step.
  - Raised `voiceFrameLifetime` to 180 s so Hybrid SSD-streaming turns never expire mid-prefill.
  - Added `generateLiveAgent` (single latest compact frame, 240-token OCR cap, 512-token output budget) and `generateAgentText` (text-only fast start for structured actions like `draw_diagram`).
- **Full desktop action primitives & native draw.io builder (`voice/Shared/DesktopAgent.swift`, `voice/Shared/VoiceScreen.swift`, `AneesVoice.xcodeproj`):**
  - Implemented `AgentAction`, `AgentStep.parse`, `AgentPromptBuilder`, `DrawIOBuilder`, and `AgentExecutor` supporting `draw_diagram` (auto-laid-out color-coded `mxfile` XML compressed with raw DEFLATE + Base64 into an editable `https://app.diagrams.net/?splash=0#R...` URL opened directly in Chrome), `open_url`, `open_app`, `click`, `double_click`, `right_click`, smooth 14-step interpolated `drag`, `type`, `key`, safe `hotkey`, `scroll`, `wait`, `annotate`, `ask_user`, and `done`.
  - Preserved hard guardrails: instant Stop kill switch, blocks Secure Event Input (password fields), blocks Terminal/iTerm/Passwords/Keychain/System Settings/Anees, blocks `javascript:`/`file:`/non-localhost `http:` URLs, and blocks `cmd+q` / force-quit hotkeys.
- **On-demand compact vision, permission helpers & floating bar reliability (`voice/Shared/DesktopOverlay.swift`, `DesktopStream.swift`, `LiveDesktop.swift`, `VoiceSession.swift`, `VoiceView.swift`):**
  - Disabled redundant 700 ms background `VisionEncoder` projection during agent mode and reduced agent visual area to 49,152 px (~40–48 visual tokens) on demand, cutting agent step prefill by ~4x–5x.
  - Added live drag trajectories (`showDragPath`), live streaming token progress in the floating bar, `allowAnyFrontApp` so agent bar submissions aren't dropped when Anees is frontmost, preserved Voice checkboxes across start/stop, and added `CGRequestScreenCaptureAccess`, Accessibility prompt registration, and **Reveal App** / **Open Settings** buttons.
- **Plan & offline wiki (`ANEES-VOICE-PLAN.md`, `wiki/voice.md`, `wiki/README.md`, `wiki/reference.md`, `wiki/review.json`):** Updated L7 and `Run autonomous Qwen desktop tasks` (136 topics, 156 tracked files).

### Verification on 23 December 2026 (afternoon)

- `python3 tools/anees_wiki.py --check` & `python3 tools/test_anees_wiki.py`: passed (10 chapters, 136 topics, 156 tracked files, 5/5 tests).
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoiceKit -destination 'platform=macOS' test`: passed (**28/28 tests, 0 failures**), including `testAgentActionParserAndGuardrails` and `testAutonomousAgentMultiStepLoopAndStop`.
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoicePad -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED**.
- `Anees.app` (2.9) and `Anees IQ3.app` (2.7): both passed `codesign --verify --deep --strict`, `--check-wiki`, and `--check-voice`; `Anees.app` also passed `--check-voice-vision` (warm Qwen4 engine reuse + two-frame live vision identified latest frame color `blue`) and `native/voice/test-voice-pipe.sh`.

## Earlier staged builds · 23 December 2026 (Skydive live interface track: L2, L4, L5)

Staged Mac bundles **Anees Staged.app** (2.9, Q4 default) and **Anees IQ3 Staged.app** (2.7, IQ3 default) were built and verified without interrupting the running `Anees.app` (2.8) or `Anees Voice Test.app` processes. `ANEES-VOICE-PLAN.md` and `QWEN-VOICE-START.md` were updated to align on the ChatGPT Skydive-inspired real-time macOS desktop and iOS/iPadOS live interface track (L1–L8).

### What changed in L2, L4 and L5

- **L2 · Rich screen annotations and live invalidation (`LiveDesktop.swift`, `DesktopReview.swift`, `DesktopOverlay.swift`, `MacWorkflow.swift`, `VoiceSession.swift`):**
  - `DesktopLabel` now retains each OCR match's exact top-left normalized bounding box (`rect`) alongside its 0–1000 center coordinates.
  - Added three distinct click-through overlay styles (`AnnotationStyle`: `.highlight` rounded box, `.circle` ellipse, and `.arrow` directional callout) for English and Arabic commands (`Highlight`, `Mark`, `Circle`, `Show me where`, `Point out`, `Arrow`, `حدد`, `حوط`, `أشر إلى`). `Point to <label>` remains a reviewed pointer move.
  - `DesktopOverlay.highlight` now converts normalized OCR bounds into AppKit screen coordinates and invalidates markers automatically if the active app changes, display geometry changes, the target window moves or resizes (when Accessibility is granted), or the annotated target neighborhood changes on the live capture stream (scroll/disappearance).
- **L4 · Post-action verification and typed outcomes (`DesktopInput.swift`, `VoiceSession.swift`, `VoiceView.swift`):**
  - Added `DesktopActionOutcome` (`verified`, `sentUnverified`, `cancelled`, `failed`) and pure `DesktopVerifier` readback helpers, surfaced in the transcript, floating bar status and Voice sheet outcome indicator.
  - After one-use dispatch (never auto-retried), `DesktopTarget.verify` performs a bounded read-only check: Accessibility value/caret readback for typing, cursor location readback for pointer moves, and fresh Accessibility focus/value/window-frame or post-action live-frame change checks for clicks, scrolls and keys.
- **L5 · iPhone and iPad App Intents and arrow annotations (`voice/iPad/ActionIntents.swift`, `voice/iPad/AneesVoicePadApp.swift`, `voice/iPad/ActionCanvas.swift`, `AneesVoice.xcodeproj`):**
  - Added `OpenAneesActionsIntent`, `PrepareAneesDraftIntent`, `OpenAneesVoiceIntent` and `AneesShortcuts` (`AppShortcutsProvider`) backed by `PadRouter`. Intents open the app in the foreground with optional editable text or tab routing and never bypass foreground review or auto-start the microphone.
  - Added arrow/point-out annotation rendering (`Point out <label>`, `Arrow <label>`, `Show me where <label>`) to `ActionCanvas` alongside Highlight and Circle.
- **Offline wiki (`wiki/voice.md`, `wiki/README.md`, `wiki/reference.md`, `wiki/review.json`):** Updated to 135 topics across 155 tracked files including `voice/iPad/ActionIntents.swift`.

### Measured verification on 23 December 2026

- `python3 tools/anees_wiki.py --check` and `python3 tools/test_anees_wiki.py`: passed (5/5 tests, 10 chapters, 135 topics, 155 tracked files).
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoiceKit -destination 'platform=macOS' test`: passed (**26/26 tests, 0 failures**), including new tests for annotation styles/bounding boxes/geometry layout (`testHighlightIsDisplayOnly`), typed verification outcomes (`testActionVerificationOutcomes`), and live outcome transitions (`testLiveAppReviewAndRevocation`).
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoicePad -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build`: **BUILD SUCCEEDED** (arm64 device build, including `appintentsnltrainingprocessor` metadata extraction for all 3 App Intents).
- `xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoicePad -destination "platform=iOS Simulator,id=B3722D48-FD9B-4BE6-9317-6025C782E19D" test` (iPad Pro 13-inch M5 simulator): passed (**3/3 UI tests, 0 failures**), exercising sample highlight, `"Point out Save"` arrow annotation, copy review invalidation, insecure link rejection and Voice preview/end.
- `Anees Staged.app` (2.9) and `Anees IQ3 Staged.app` (2.7): both passed `codesign --verify --deep --strict`, `--check-wiki` and `--check-voice`; `Anees Staged.app` also passed `--check-memory` and `--check-history`.
- `native/voice/test-voice-pipe.sh "Anees Staged.app"`: passed (`openOutlook` 0.55 s end-of-clip to final, `showUnread` 0.56 s end-of-clip to final, manual speech passed).
- `python3 tools/test_anees_omni.py`: passed (7/7 tests). `python3 -m unittest discover -s voice-service`: passed (5/5 tests).

### Remaining open items

- Replace installed `Anees.app` / `Anees IQ3.app` with the staged 2.9 / 2.7 builds once the user closes running sessions.
- Physical desktop qualification (live ScreenCaptureKit, real microphone acoustics, real Safari/Notes/TextEdit/Outlook readback and Accessibility prompts).
- L5 Share extension for incoming images from other iOS/iPadOS apps + signed physical iPad qualification.
- L6 MiniCPM-o 4.5 duplex benchmark (when weights are downloaded), L7 multi-step (2–3 step) live task runner, and L8 authenticated paired iPad ↔ Mac live-action & annotation channel.

## Current Mac build · 22 December 2026, evening

Anees 2.8 and Anees IQ3 2.6 are installed under their existing names. Both user-approved Q4 copies quit normally. Anees.app was reopened and verified at the project path. Previous versions are in `build-voice/previous-bundles-20261222-222112`. Earlier milestones below describe the morning prototype.

### Try the current Mac version

1. Open **Voice**. Select Qwen4 to use visual features, or Muse for screen text. Use English for the examples below.
2. Enable **Live desktop** for the main display. Optionally include **System audio** or **Cursor and keyboard**. **Allow Outlook commands** is a separate opt-in for opening Outlook and filtering unread mail until Stop.
3. Click **Start conversation**. Allow Microphone and Screen & System Audio Recording as needed. For input or Outlook filtering, enable the running edition under **System Settings → Privacy & Security → Accessibility**. Reopen if macOS requests it.
4. Say “Open Outlook”. Wait for the reply. With a mail folder open, say “Filter by unread messages”. If either command lacks the session permission it pauses for review. Use headphones and a quiet room.
5. Bring a supported browser or native app forward. Try “What is on screen?”, “Point to Search”, “Scroll down”, or “Press Tab”. Check the target and action before choosing **Approve once**. Every generic input is reviewed separately. Say “Stop listening” while Anees is listening, or click the menu bar indicator at any time. **End session** clears the temporary transcript.

### What changed in M4, M6, M7 and M8

- The old Swift reader waited for a full 4,096-byte read on a persistent pipe. The public fixture's complete final reply was already in a shorter message. The new reader drains available bytes concurrently with writes and frames JSON by line. Local Whisper stays warm, Silero detects the end of speech, and short English or Arabic commands use a smaller encoder window. Conversation starts with one button. Editable Dictate is optional. Longer replies can begin speaking before generation finishes. Users can interrupt manually.
- ScreenCaptureKit now streams the main display continuously at up to 5 fps and a 1,600-pixel long edge. A bounded queue drops intermediate frames under load. The Qwen projector runs while listening. Each live request uses up to two recent visual feature grids in chronological order. Muse receives OCR only. Live analysis pauses during generation or review, while capture continues. Screen evidence is isolated from ordinary chat context.
- System sound has a separate local Whisper worker. Its output is untrusted contextual text. Only microphone turns reach the desktop command router. The models do not have raw audio encoders in this installation. Audio placeholders alone do not encode speech. A true joint audio/video token stream requires compatible trained assets and runtime support.
- Desktop control uses direct Quartz events, one-use review and Accessibility target checks, without browser drivers. Direct input is limited to supported apps, normal windows, reviewed clicks/moves, short literal typing, scrolling and selected keys. A single unambiguous OCR match can resolve a target. Qwen may propose coordinates when needed. Posting an event does not verify the resulting app state. The separate Outlook path checks the Unread menu checkmark and avoids toggling it off.
- These live desktop features are Mac-only. No remote stream is configured. The iPad builds retain their existing local and paired modes.

### Verification and remaining limits

- Both staged Mac apps passed signatures, UI, Voice sheet and draft isolation, local speech, movie recognition, live local model, two-frame vision, wiki, live wiki, memory and history checks. Both installed apps passed signature verification, Voice and wiki checks again. The final two-frame test identified blue after green, red and blue input and rejected stale frame IDs. The earlier stochastic test missed the newest color. Live visual generation now uses greedy decoding and explicit frame labels.
- The Swift worker tests measured roughly 0.52–0.55 seconds from the end of each synthetic command clip to its final transcript after warm-up. Cold worker readiness took about 1.2–4.5 seconds in these runs. The live model checks took seconds to tens of seconds. These measurements exclude human speech, actual app response and permission dialogs. No claim of full-duplex or video-rate language model inference is made.
- Nineteen framework tests and five wiki tests passed. An additional synthetic burst test with real Whisper and OCR, a simulated display and a test provider verified bounded processing, system audio isolation, microphone routing and clearing on Stop. The simulator UI suite and unsigned iPad device build passed. Both iPad resources match the updated 127-topic Mac wiki.
- Still unverified on a real desktop are microphone acoustics, permission prompts, live ScreenCaptureKit output, system sound routing, overlay focus, actual cursor and keyboard effects in each app, Outlook behavior and end-to-end latency. No live desktop content, personal audio or real mail was used in automated checks. Automatic speech interruption, signed physical iPad qualification and a jointly trained streaming audio/video model remain open.

## Earlier milestone record · morning builds

## M0 · Baseline, 22 December 2026

- Checked on an Apple M4 Pro MacBook Pro with 24 GB RAM, Xcode 27.2, macOS and iPhoneOS SDKs, and iOS 26.5 iPad simulators. No physical iPad was connected.
- Both installed Mac apps passed `--check-wiki` before development. The starting generator recognized 101 topics and 119 tracked sources. No root Git repository was present. Preserve installed bundles and do not interrupt open chats while staging updates.
- Both Qwen layouts contain IQ2, IQ3 and Q4_K_M. The corresponding model sets and Muse IQ2_XS and Q4_K_M were present by name and length. Muse IQ3_S was missing. File presence alone is not inference qualification.
- Dependencies include llama.cpp revision `1579b02`, the private Muse patch and pinned whisper.cpp 1.9.6. Existing speech, VAD and projector files are present.
- Test with synthetic prompts, isolated drafts and public test audio. Reserve real microphone, acoustic echo, device memory and offline cold-start claims for physical validation. Keep private data out of fixtures.

## Implementation through 22 December 2026

Local Qwen was invoked through the configured `qwen_native` connector for the AppKit lifecycle, SwiftUI controls, native inference contract, screenshot OCR, action parser, gateway request, and compact PLE exporter. The coding host integrated and corrected the suggestions against the actual interfaces, compiled the changes and ran tests.

### Delivered

- Voice is integrated in the existing AppKit builds, using AneesVoiceKit and an independent temporary session. The build retains the original bundle identifiers and SQLite locations. Versions are Anees 2.7 and Anees IQ3 2.5. The previous app bundles were backed up before replacement. The user authorized a normal quit of the original running Mac app.
- Mac Voice supports editable microphone transcription through the local speech helper, system TTS, Stop, mute, model and loading selection, typed follow-ups, and experimental half-duplex hands-free turn-taking. The shared audio buffer has a tested bounded silence endpoint. Mac audio recognition is verified with the public JFK fixture.
- Screen evidence is selected explicitly. A single Mac window or screenshot is analyzed with reviewed OCR, and Mac Qwen can consume a bounded image using the installed projector. Screen context is excluded from subsequent ordinary turns.
- The local model can propose opening TextEdit or Calculator or changing mute. A trusted review interface consumes one approval and expires requests. No broad desktop control or arbitrary action executor is available yet.
- The HTTPS gateway provides text-only OpenAI GPT-6.1 Terra or manually paired Mac inference. It authenticates with a separate application token, offers no desktop tools, limits requests, disables content logging, and keeps OpenAI credentials on the server. The client sends only the current text and recent remote turns. No API key was supplied or used.
- The native iPad companion has the simulated preview, offline Help and a Model test tab. The device build links Whisper and llama.cpp to the same ggml runtime and compiles the shared Qwen tokenizer. All six model formats have exact file-set checks for experimental native CPU tests. A successful small physical-device probe is required before selecting a local profile. Files are selected explicitly through Files. Whisper can be verified and selected for microphone input.
- The compact PLE exporter streams an exact prefix, compares its table against the original shard and refuses to overwrite. Full derived-core hashes and the compact prefix hash are pinned from the current workspace files.
- The offline wiki, source discovery, generated reference and review record include the implemented features and tests.

### Measured verification during development

- All five installed language variants completed live Mac Voice generation: Qwen Q4_K_M, IQ3 and IQ2, Muse Q4_K_M and IQ2_XS. Muse IQ3_S remains missing.
- Both editions passed existing live wiki, memory, history and movie-speech checks. The tests used isolated conversations and synthetic or public fixtures.
- Shared Swift framework tests passed for model selection, cancellation, approval invalidation, strict action parsing, synthetic OCR and the energy endpoint.
- The iPad simulator compiled and passed interaction tests. The arm64 device build compiled without signing. A simulator does not qualify inference on physical devices.
- The real local relay protocol generated the correct arithmetic answer through Qwen IQ3. Gateway tests exercise authorization, request limits and paired model validation with a synthetic upstream. Compact export tests use small temporary files.
- No live microphone access, physical iPad performance, OpenAI billable requests or real external app actions were exercised automatically.

### Remaining qualification and development

- Physical Apple silicon iPad installation, signing, cold offline model tests, on-device audio route and memory measurements, ASR/model alternation and sustained performance. The current iPad dependency uses the pre-existing pinned llama.xcframework and verified Whisper source. Rebuild that library from source in the isolated mobile build workflow before distribution.
- Install and test the missing Muse IQ3_S checkpoint when wanted. The new iPad file-set checks are present, with actual device qualification still open.
- True full-duplex local audio, echo-controlled automatic interruption, streaming spoken answer segments, and continuous live screen following.
- Broader approved Accessibility actions and supported iPad App Intents. Current actions are deliberately limited to app launch and local mute.
- Automatic authenticated device discovery and cancellation of an already-running remote request. The manual HTTPS gateway is implemented.
- GPT-Live WebRTC audio/video sessions and full public API smoke tests with the user's authorized server-side credentials.
- Distribution and per-device qualification matrix. No claim of Skydive-equivalent latency is made.

## Milestone handoff

| Milestone | Current status |
|---|---|
| M0 | Baseline and backups recorded. |
| M1 | Shared interface, installed Mac entry points, iPad simulator and state tests pass. |
| M2 | Device compilation and shared ggml linkage pass. Physical device and source-rebuilt dependency qualification are open. |
| M3 | Six selectable catalog entries, pinned iPad artifact checks, compact PLE export and Mac generation across the five installed variants. Muse IQ3_S is missing. General resumable mobile weight installation remains open. |
| M4 | Mac local turn pipeline implemented. Native generation and speech fixture tests pass. Actual microphone and audible latency tests need a real session. |
| M5 | All six experimental iPad file-set probes compile. The smallest profile to test first is Muse IQ2_XS. Signed physical runs are pending. |
| M6 | Half-duplex hands-free turn-taking and manual interruption are implemented. Route, echo, acoustic accuracy and automatic barge-in tests remain. |
| M7 | Mac single-window and imported screenshot paths, OCR and Qwen image projection are implemented. Synthetic OCR and red-image tests pass. Continuous capture and iPad visual projection remain. |
| M8 | Bounded model proposals, strict local schema and one-use approvals pass tests for the supported app launch and mute operations. Expand platform executors and verify interactive permissions. |
| M9 | Manual authenticated paired Mac gateway and real local relay verified. Two-device network qualification, discovery and cancellation remain. |
| M10 | Mock OpenAI and HTTPS gateway tests pass. The text API is optional and configured by the user. No paid request has been sent. |
| M11 | OpenAI Live media implementation is outstanding. |
| M12 | Updated signed Mac development bundles are installed. iPad signing, physical qualification and release packaging remain. |

The next hardware test should import Muse IQ2_XS and the verified Whisper model through the iPad Model test tab. Run the local arithmetic probe, enable the passing profile, disable all network interfaces, then exercise speech, two turns, stop and memory release. Repeat with the other sets as device headroom permits. The compact export utility can generate a new PLE file without modifying the original.

Latest checks after adding hands-free, the Qwen iPad split-file probe and Mac image projection:

- Both rebuilt Mac bundles passed signature verification, isolated Voice sheet/draft checks, offline wiki checks, and synthetic red-image Qwen vision checks. The Q4 and IQ3 live Voice checks passed again.
- Six shared framework unit tests passed, including approval, OCR and silence endpoint coverage. The iPad simulator UI test and unsigned arm64 device build passed. All three app bundles contain identical offline wiki text with 120 topics. The iPad bundle includes llama.cpp and whisper.cpp license notices.
- Five gateway tests pass, including simulated OpenAI response extraction and an ephemeral TLS certificate on loopback. No billable request was made.
- The actual Engram table in the PLE clone matched the original Q4 shard byte for byte. No large duplicate model was written. The compact prefix export has an exact SHA-256 pinned in the iPad profile.

Final installed app checks completed successfully. Both editions passed live wiki, history and saved-memory regressions after the last native prompt changes. Q4_K_M-to-IQ3-to-IQ2 chat continuation passed the existing Model Settings live test. An ephemeral trusted HTTPS loopback gateway successfully exercised real Qwen IQ2 via the installed Mac relay, including validation and authentication. The final iPad device build and simulator UI test passed. The gateway and wiki suites each pass five tests. The shared framework suite passes six tests. The original bundle backup is recorded in build-voice/installed-backup.txt.

No physical iPad was connected. No actual OpenAI account request or real screen capture/other-app permission grant was used. The prototype's local Mac features, bounded actions, manual pairing and optional text API route are implemented, and the remaining live media and broader action work above is open.
