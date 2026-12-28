# Anees Voice

## Start a private voice session

In either Mac app, open Voice and select an installed local model. Click Start conversation and allow microphone access. Speak, then pause. Anees replies and listens again without a Send step. Say “Stop listening” (standalone or as a trailing clause such as “Thank you. Please stop listening.”) while listening, click Stop conversation or click the Anees menu bar indicator to finish. End session clears the temporary conversation and restores text chat. The iPhone and iPad companion opens Voice in a simulated preview. The separate Actions tab works without model downloads.

## Record and speak on the Mac

Speech defaults to English for conversation. Arabic is also available. Both use Whisper’s full 30-second encoder window with utterance-bounded token limits, entropy fallback and repetition collapse to prevent garbled or duplicated phrases, and show provisional captions only during live preview decodes on longer turns (never right before final emission). Auto detects the language and can take longer. The Mac streams microphone samples to a local worker every 25 ms. Silero detects about 0.38 seconds of quiet. Only a final transcript can start a turn. Keep questions under 29 seconds. Silent windows restart automatically. Anees pre-warms the selected local model when a session starts, disables thinking completely for instant responses, and speaks complete sentences or long opening clauses during generation. Use Interrupt and listen or Mute. Listening pauses during replies. Talking over the system voice does not interrupt it automatically.

For editable text, use Dictate, Finish recording, correct the words and click Send. Dictate uses automatic language detection. A stalled final transcription resets the worker after 15 seconds.

## Watch the live desktop on Mac

In local Voice, enable Live desktop. Choose Start with keyboard or Start conversation. Allow Screen & System Audio Recording in macOS if prompted, or use the Permission Onboarding checklist to inspect Screen Recording, Accessibility and Microphone status. Switch to the window you want to discuss on the main display. Ask “What changed?” or “Where is the search box?” Anees excludes its own windows. Other apps, notifications and private information may be visible. Stop sharing before opening confidential material.

ScreenCaptureKit streams continuously with adaptive cadence (2 fps idle, ramping to 6 fps while speaking, acting or during UI transitions) at up to 1,600 pixels on the long edge, keeping all frames and audio strictly in memory (zero disk retention, dropping oldest buffered system-audio chunks under brief main-thread stalls and ignoring transient blank/suspended frames during window animations) with a LIVE badge and frame-rate counter. While listening or typing (never after endpointing during final transcription), Anees speculatively pre-warms the local model and screen context, reusing an unchanged frame’s projection and Accessibility snapshot. Qwen4 projects sampled views into visual tokens (up to 49,152 px in standard agent steps, or up to 98,304 px for visual-attribute queries and paint/canvas drawing or erasing tasks), paired with bounded macOS Accessibility (`AXUIElement`) reads that walk `AXWebArea` main content first, prioritize main-content controls, trim at clean line boundaries, and never read password fields. On-demand Vision OCR (with wrapped-title merging) runs only when Accessibility is sparse or misses a requested visible label. Qwen answers with greedy decoding and thinking disabled over up to two recent views; the last view is current and live turns never replay earlier questions.

## Type or speak while working in another Mac app

Press the customizable global hotkey (default **⌃ Space**) from any Space or app to summon or minimize Anees Voice and the always-on-top floating pill, or to immediately halt active actions and listening. The compact floating pill shows the active state badge (**Idle**, **Listening**, **Acting**, **Paused**, **Reviewing**), an inline text field that supports mid-task redirection even while acting or paused, **Push-to-Talk (PTT)** and **Live** continuous voice toggles, a prominent red **Stop** button, and a **Settings (⚙)** popover for action speed, custom instructions, global hotkey, overlay card colors and permissions. Sending a typed request while listening cancels unfinished microphone input. Turning the mic off does not end display or system sound sharing. Stop ends all three.

## Highlight a control on the Mac desktop

In the live pill, type or say “Highlight Search”, “Circle Settings”, “Point out Save” or “Show me where Search is” (and Arabic “حدد”, “حوط” or “أشر إلى”). The transparent, click-through full-screen overlay supports layered vector graphics (`draw_circle`, `draw_box`, `draw_arrow`, `draw_spotlight`) and concise **On-Screen Text Cards** (`show_text`) rendered directly over any app with user-customizable background and text colors (changeable in Co-Pilot Settings or by voice/text, e.g. “Change overlay card to dark blue with gold text”). Anees tries one exact visible Accessibility element match using its bounding box first, and Mac Qwen can supply visual coordinates when needed. Annotations auto-fade and clear on step changes, app switches (for teaching markers), display or window changes, scrolled target content, “Clear overlay” / “Clear highlight” or Stop. Cursor and keyboard permission is unnecessary for overlays. “Point to Search” requests a real pointer move instead.

## Run a two-step Mac request

From the live bar try “Open Safari then highlight Search”, “Open Notes then type Hello” or “Open Outlook then filter by unread messages”. Only the first launch and one supported follow-up are allowed. Review each app action or input separately within 20 seconds. Declining the second step leaves the first in place. For typing, enable Cursor and keyboard first and ensure an ordinary editable field has focus. No message is sent automatically. Multi-step requests always require review, even with spoken Outlook permission.

## Move selected text between Mac apps

With Live desktop and Cursor and keyboard enabled, select a short line in a normal text field. Say or type “Copy selection to Notes” or “Copy selection to TextEdit”. First review reading the selection and opening the destination. Then review the exact text and the focused destination before approving typing. The transfer uses Accessibility and typed input without the clipboard. The selection is data only. Choose non-sensitive text up to 80 UTF-16 units. Protected fields, unsupported characters and missing focus can block a transfer. Prepare an editable destination first and verify where text will go.

## Which apps the live bar can open

Use “Open” followed by Outlook, TextEdit, Calculator, Notes, Safari, Mail, Calendar, Finder, Preview, Pages, Numbers, Keynote, Chrome, Word, Excel, PowerPoint, Edge or Firefox. The app must be installed and match the expected identity. Review the proposal in the floating panel. Switching apps manually between separate requests also works. The desktop view follows the shared display. The assistant cannot execute arbitrary instructions, scripts or long sequences.

## Include sound from Mac apps

Enable System audio with Live desktop before starting. Anees requests mono audio from other apps, excluding its own process. A separate Whisper worker transcribes local speech in short windows. Recent transcript excerpts accompany desktop questions as untrusted evidence. This audio stream cannot issue commands. Use headphones because the microphone can also hear speakers. No speaker identity check is performed.

Neither installed model has a native audio encoder. The models receive text tokens from speech recognition. They do not receive raw audio tokens. Music, timing and other nonverbal sounds can be lost. Video and sound are processed independently. The optional cloud and paired routes do not receive these live streams.

## Control the Mac cursor and keyboard

Turn on Live desktop and Cursor and keyboard, then choose Start conversation or Start with keyboard. Allow Accessibility for the running Anees edition in System Settings → Privacy & Security. If an ad-hoc rebuild invalidated an existing toggle, remove the old Anees entry (−), add the running app copy (+), then quit (⌘Q) and reopen Anees; the Voice window surfaces **Reveal App** and **Open Settings** buttons when Accessibility or event posting requires attention or a restart. Bring the intended browser or native app to the front. Try “Point to Search”, “Click the Search button”, “Scroll down”, “Press Tab” or “Type hello”. Check the app, text and red target marker where applicable. Choose Approve once in the floating panel within 20 seconds. Cancel or Stop discards the request.

One approval authorizes one input. Anees checks the target app, window, focus and display before dispatch. A changed view can cancel the action. After dispatch, Anees runs a bounded read-only Accessibility or live-frame check and reports **Verified**, **Sent (unverified)**, **Cancelled** or **Failed** without automatically retrying a dispatched input. Clicking can have real effects. Verify the destination before approving and check the result afterward.

## Run autonomous Qwen desktop tasks

Enable **Live desktop**, **Cursor and keyboard** and **Qwen desktop agent** in Mac Voice before starting. Co-Pilot Settings configures **Action speed** (**Deliberate**, **Balanced**, **Fast**) and persistent **Custom instructions** (such as default browser or tone). **Auto-run steps** executes continuously with smooth cursor motion and overlays, while the **Pre-Action Safety Interceptor** always pauses for confirmation before sending emails/messages, deleting data, payments or system changes. **User Input Priority** pauses immediately on manual mouse/keyboard input, and **Stop**, **Esc×2** or **⌃ Space** halts execution anytime.

Common English and Arabic (including Egyptian dialect) commands run locally without model latency: active-browser and active-site web search (preserving Safari or another frontmost browser unless overridden, searching inside an open site like YouTube, and matching compound phrases like “Open YouTube again and search for … inside YouTube”), site/app launches (indexing `/Applications`, `/System/Applications`, `~/Applications` and their first-level subfolders with CamelCase-split, punctuation/space-insensitive and post-AX phonetic/typo fallback matching so speech splits or mishearings like “its paint” or “its bent” resolve to installed apps such as `ItsPaint` while literal on-screen labels win first and blocked apps stay rejected; verifying an on-screen window appears and automatically unhiding, unminimizing Dock windows, triggering LaunchServices reopen, or opening `File → New` / `⌘N` for windowless document apps, plus post-open visibility follow-ups like “I can’t see it on the screen”), standard Finder folders, instant Finder file categorization (grouping regular files by type and aliases/symlinks as `Shortcuts` without creating empty folders) and filtered file moves (e.g. “Move all screenshots into Images”, normalizing macOS Unicode spaces like `U+202F`), Accessibility window controls (with compact and phonetic running-app matching), Outlook/Mail compose, direct mouse/drag/scroll/keys/typing, visible Accessibility/OCR item and ordinal result/Shorts clicks (skipping literal lookups for visual-attribute descriptions), named-field writing with leading/trailing spoken email normalization (e.g. `ramadan.a@adapt.ai`), field-to-field copy/paste, dimensioned tables, editor clear plans, and paint-canvas clear plans (`⌘A` + `⌫` with live ink-pixel verification and one fallback retry) plus deterministic layouts for counted shape requests (e.g. “Draw 3 pyramids from the left”).

Multi-step and visual tasks run Qwen with thinking disabled over projected live frames (up to 49,152 px, or 98,304 px for visual-attribute queries and paint/canvas drawing or erasing tasks) and compact Accessibility UI lists (up to 25 steps), keeping weights, expert cache and system-prompt KV/GDN snapshots warm. Structured one-turn actions cover custom semantic `organize_folder` (e.g. grouping by project without deleting, overwriting, creating empty folders, or touching hidden files or `.app` bundles), `draw_diagram` (offline draw.io or browser), `create_spreadsheet` (styled `.xlsx` with live formulas), and paint-app `canvas_shapes` (rendering arbitrary SVG `paths` with `M/L/H/V/Q/T/C/S/A/Z` curves and inline `<svg>` auto-scaling alongside geometric and organic primitives—pyramids, polygons, arcs, curves, petals, leaves, hearts, clouds, crescents, stars, radial repeats and rotations—in canvas-relative 0–1000 coordinates via continuous Pencil/Brush polyline strokes or Line-tool segments clamped inside the paint app’s actual window bounds, with live pixel-change verification, optional pre-clear and Accessibility `select_tool` switching). Paint turns also carry compact canvas memory (bounds, blank status, active tool and drawn shapes across a 6-step history window), auto-clear before compound erase-and-draw goals, and use the fast text-only 1,024-token path when drawing on a verified blank canvas. Action batching with truncated-JSON step/shape/path salvage, post-scroll/wait/drag plan guards (stripping pre-bundled `done` after canvas drags so the result is re-observed), zero-change click and drag-corridor pixel checks, chrome-click guards, generalized multi-step A→B→A→B / A→B→C→A→B→C action cycle and wait loop guards, and downgrading `done` emitted immediately after a loop-guard block to **Sent (unverified)** prevent stalls and false **Verified** reports while recording blocked steps in telemetry. Password fields, Terminal, Passwords, Keychain, System Settings, Anees itself and quit shortcuts remain blocked.

## Supported Mac desktop input

The Mac uses direct Quartz events and Accessibility checks. It can move, click once, scroll three lines, press arrows, Tab, Escape, Page Up or Page Down, or type up to 80 UTF-16 units in a supported editable field. For explicit positions, say “Move to 400 300” or “Click at 400 300” on a 0–1000 grid from the top left. For visible names, a unique Accessibility element match supplies the position. Qwen can propose a position from the live frame when there is no exact match. Secure input, system dialogs, shell commands and automatic submission are excluded. Use short English requests for these controls.

## Desktop app compatibility

Supported identities include Safari, Chrome, Edge, Firefox, Brave, Arc, Vivaldi, Outlook, Mail, TextEdit, Notes, Preview, Pages, Keynote, Word, PowerPoint, Finder, Calendar, Calculator, Excel and Numbers. Typing is unavailable in the last five. Signing, standard window and Accessibility checks can limit individual apps or pages. Other apps can still be visible in the shared display. No browser driver or browser extension is used.

## Open Outlook and filter unread mail

In Mac Voice, select Allow Outlook commands before Start conversation. Say “Open Outlook”. Wait for the reply and keep a mail folder visible. Say “Filter by unread messages”. Anees checks View → Filter By → Unread using Accessibility and tries to verify the checkmark. Allow Accessibility in System Settings if prompted and ask again. English and Arabic menu labels are supported. Anees checks menus without reading messages for this command. Live desktop, if separately enabled, can include visible messages.

This separate permission lets anyone heard by the microphone request either single operation until Stop or Mic off. With it off, a recognized Outlook command pauses for manual review. Typed requests also require approval. Anees does not send mail through these commands.

## Choose a model for Mac Voice

Mac Voice supports the three Qwen4 formats (`Q4_K_M`, `IQ3`, `IQ2`) and loading modes subject to available files and RAM, so live vision projection is always available. If text chat was using Muse, opening Mac Voice automatically selects an installed Qwen4 format. Switching between Qwen4 formats retains accepted tokens. Voice choices leave text chat preferences alone. A local Mac Voice turn has a 4,096-token context and up to 192 generated tokens (420 for visual desktop agent steps, 1,024 for structured text-only agent JSON), always runs with thinking disabled and reasoning tokens masked for instant responses, and keeps the tokenizer, active weights, adaptive expert cache, conversation KV cache and static system-prompt prefix snapshot warm across turns (including after early JSON completion) until Voice ends or the model changes. Stopped or truncated replies are visible and excluded from subsequent model input.

## Ask about a window or screenshot

In local Voice, choose Import screenshot or, on Mac, Share window once. Use the system window picker to select a window you want to analyze. Review the image and extracted text. Remove the entire image if it contains content you do not want to share. Mac Qwen uses the installed visual projector to analyze one resized image and its OCR text. Muse and the experimental iPad profiles use OCR only. OCR may miss or misread text. Screen questions are independent turns. Hidden screen context is discarded before subsequent ordinary questions. These one-time controls are separate from Live desktop.

## Propose and approve a Mac action

Type or record a clear request to open TextEdit, open Calculator, mute Voice or unmute Voice. Click Propose action. The model may return one supported proposal. The app shows the actual intended change for review. Approve once performs it and consumes the approval. Reject, Stop, editing the request, switching models and a 30-second timeout invalidate pending approvals. App opening is checked against the system result. Desktop input has a separate one-use review and requires Live desktop on the Mac.

## Annotate a picture on iPhone or iPad

Open Actions and choose Try sample, then Preview. Or choose your own screenshot from Photos or Files and enter “Highlight Search”, “Circle Save” or “Point out Save”. Preview uses local text recognition and needs one matching label. Choose Share annotated image and pick the destination yourself. The canvas edits a copy inside Anees. It cannot draw over or control other apps. Images are limited to 16 MiB and 20 megapixels and resized to a maximum edge of 2,400 pixels.

## Hand off a mobile action

In Actions on iPhone or iPad, type “Copy Hello”, “Share Hello” or “Open https://example.com”. Or tap Dictate and speak with on-device Apple speech recognition where available. Pause briefly or tap Finish. A successful final transcript opens a preview automatically. After a timeout check the editable text and tap Preview. Decide whether to copy, share or open it. Clipboard contents, opened links and shared material can leave Anees. An open or share request cannot verify completion in another app. Editing invalidates the review. Clear removes the request and picture. Backgrounding clears the Actions workspace.

App Intents and Shortcuts (**Open Anees Actions**, **Prepare Draft in Anees** and **Open Anees Voice**) open the app in the foreground with an optional editable draft or tab selection. Intents never run actions or start the microphone without foreground review.

## Try an experimental local model on iPad

The iPad app includes a Model test tab. On a real Apple silicon iPad, choose one Muse Q4_K_M, IQ3_S or IQ2_XS GGUF, three Qwen Q4_K_M shards, or a Qwen IQ2 or IQ3 core and its matching PLE file. Start with Muse IQ2_XS. The Qwen probe requires higher installed memory and accepts the full PLE clone or the verified compact export. The app verifies the exact file hash, checks available process memory and performs a small CPU test. If the test succeeds, explicitly choose Use tested model for Voice. The experimental profile uses Hybrid, a 2,048-token context and a 96-token answer limit. No physical iPad has passed qualification yet. Qwen uses the pinned llama.cpp split loader and calls the same native BPE tokenizer and prompt template as the Mac. The developer tools include a compact PLE export. These are experimental CPU profiles and no model has completed a physical iPad qualification run.

## Enable experimental iPad speech

In Model test, choose the pinned Whisper large-v3-turbo Q5_0 file. The app verifies it before enabling Dictate. You can also select that model and an under-30-second WAV clip for the speech probe. Whisper and the Muse probe link to a shared ggml runtime and avoid simultaneous native inference. The iPad microphone uses local CPU recognition and an editable transcript in manual mode. The optional hands-free mode uses a bounded energy endpoint on iPad. Live desktop and Mac input controls are unavailable on iPad. Physical microphone, audio route and echo tests remain pending. iPad model files are selected through Files for this app session. They are not copied into the app by the probe.

## Connect to a paired Mac

Start the HTTPS gateway in paired mode using a rebuilt Mac Anees executable. Choose Connect remote mode, then Paired Mac, and enter its trusted address and application token. Select one of the six formats. The gateway launches the Mac runtime in Hybrid with a temporary context, using the submitted text and recent remote turns. This route does not contact OpenAI. It uses manual authenticated setup. Automatic discovery and live remote cancellation are not yet implemented.

## Optional OpenAI text mode

Configure the HTTPS gateway and choose OpenAI in Connect remote mode. Sending a message shares its text and recent cloud conversation with the gateway and the GPT-6.1 Terra Responses API. The Mac or qualified iPad can transcribe and speak locally, including hands-free audio conversation without screen sharing or desktop actions. The OpenAI key belongs on the gateway server. The app's gateway token stays in memory. API charges and provider retention rules apply. Live OpenAI audio and video are not enabled.

## Optional Gemini API key mode

In Connect remote mode, choose **Gemini** to enter a Gemini API key and choose a preset (`gemini-2.5-flash`, `gemini-2.5-pro`, `gemini-2.5-flash-lite`, `gemini-2.0-flash`) or custom Gemini model ID at runtime without running a separate gateway. Requests go directly over HTTPS to `generativelanguage.googleapis.com` using the `x-goog-api-key` header (never in the URL). The API key stays strictly in memory until you return to local mode or end the session, and is never written to disk or logs. You can switch Gemini models or update the key at runtime from the Voice window. Local microphone transcription (Dictate or Start conversation) and spoken replies work in Gemini mode; screen sharing, Live desktop and Mac actions remain disabled. API charges and Google's terms apply.

## Voice retention and interruption

Voice conversations stay in memory and are cleared at session end. The app ends Voice on Mac sleep or user-session changes and when the iPad scene becomes inactive. Only one updated Mac edition can hold the voice lock. Voice never reads or writes the shared history or saved-memory store. Local audio, desktop frames and OCR are buffered in memory. Stop closes capture and clears the live frame and audio buffers. Spoken questions and answers remain visible until End session. Remote modes (Paired Mac, OpenAI gateway and direct Gemini API) transmit only the approved text conversation, and remote tokens or API keys are held only in memory. Stop cancels local playback and discards stale responses. A request already sent to a remote gateway or API may keep running until its timeout.

## Measure Voice and Co-Pilot latency

Anees instruments every stage of the Voice and Co-Pilot pipeline with monotonic millisecond timings, including the exact spoken or typed command (`turn.start`), per-step action/thought/result timelines with total step duration (`step.summary`), microphone startup and VAD endpointing (`audio.*`), ScreenCaptureKit capture and adaptive FPS switches (`stream.*`), Accessibility UI extraction and Metal frame projection (`evidence.ax`, `evidence.pixel_resize`, `evidence.vision_project`, `native.vision_project`), fast-path routing (`fast_path.parse`, `ax_resolve`, `route.dispatch`), native model warm-up, TTFT and tokens/sec (`native.model_warm`, `native.ttft`, `native.inference`, `model.ttft`, `model.generate`), safety checks and human review waits (`safety.check`, `review.wait`), action execution (`action.execute`), overlay rendering (`overlay.render`), TTS playback (`tts.*`), and end-to-end turn breakdowns (`turn.summary`).

On Mac, click the gauge icon in the Voice header or **Pipeline Timing & Debug Log** inside the floating pill Settings popover to view each asked command, its ordered steps and per-step durations, live per-stage `p50`/`p95`/`last` latencies, copy a formatted diagnostic report, or toggle rotating owner-only JSONL logging at `~/Library/Logs/Anees/voice-pipeline.jsonl` (5 MiB max, `0600` permissions). Events are also streamed to Apple Unified Logging under subsystem `local.anees.voice`. No raw screenshots, desktop frames or microphone PCM audio are ever written to logs.

## Voice speech worker test

Run `python3 native/voice/test-stream-speech.py` after building the Mac app and installing speech assets. Specify an alternate executable path as an argument if testing a staged build. The test uses silence, cancellation and a public JFK sample. It needs FFmpeg and does not access the microphone.

## Test the Mac speech transport

Run `native/voice/test-voice-pipe.sh` from the project root. Pass an app path to select another build. The test uses a system voice to create two synthetic commands and a public speech sample. It exercises the Swift converter, the worker pipes, turn detection and recognition without launching Outlook or listening to a real microphone.
