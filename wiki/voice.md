# Anees Voice

## Start a private voice session

In either Mac app, open Voice and select an installed local model. Click Start conversation and allow microphone access. Speak, then pause. Anees replies and listens again without a Send step. Say “Stop listening” (standalone or as a trailing clause such as “Thank you. Please stop listening.”) while listening, click Stop conversation or click the Anees menu bar indicator to finish. End session clears the temporary conversation and restores text chat. The iPhone and iPad companion opens Voice in a simulated preview. The separate Actions tab works without model downloads.

## Record and speak on the Mac

Speech defaults to English for conversation. Arabic is also available. Voice uses Whisper large-v3, which mishears far fewer Arabic commands than the smaller turbo model but takes longer and uses about 1.6 GB of memory while listening instead of about 0.85 GB. Without its file, Voice uses turbo. Both languages use Whisper’s full 30-second encoder window with utterance-bounded token limits, entropy fallback and repetition collapse to prevent garbled or duplicated phrases, and show provisional captions only during live preview decodes on longer turns (never right before final emission). Auto detects the language and can take longer. The Mac streams microphone samples to a local worker every 25 ms. Silero detects about 0.38 seconds of quiet. Only a final transcript can start a turn. Keep questions under 29 seconds. Silent windows restart automatically. Anees pre-warms the selected local model when a session starts, disables thinking completely for instant responses, and speaks complete sentences or long opening clauses during generation. Use Interrupt and listen or Mute. Listening pauses during replies. Talking over the spoken reply does not interrupt it automatically.

For editable text, use Dictate, Finish recording, correct the words and click Send. Dictate uses automatic language detection. A stalled final transcription resets the worker after 15 seconds.

## Ignore commands that nobody said

Speech recognition can write a fluent command for background talk or noise. If Whisper is less than 50% sure of the words, or 60% when it wrote one phrase several times, Anees does nothing, shows “Not sure I heard …” on the bar and keeps listening. Saying it again within 15 seconds goes ahead.

The check adds no wait and works the same with every model. It leans towards acting, so noise and nearby talk can still get through. Use Push to talk or Mic off in a noisy room.

## Send the transcript straight to the model

Whisper writes down what you said, and only that text goes to Gemma or Qwen4. Neither model listens to your recording or rewrites the transcript first. Whisper may write English words in Arabic letters, such as “بلانك ورك بوك” for “blank workbook”. The model works out the meaning while it handles the request.

## Watch the live desktop on Mac

In local Voice, enable Live desktop. Choose Start with keyboard or Start conversation. Allow Screen & System Audio Recording in macOS if prompted, or use the Permission Onboarding checklist to inspect Screen Recording, Accessibility and Microphone status. Switch to the window you want to discuss on the main display. Ask “What changed?” or “Where is the search box?” Anees excludes its own windows. Other apps, notifications and private information may be visible. Stop sharing before opening confidential material.

ScreenCaptureKit streams continuously with adaptive cadence (2 fps idle, ramping to 6 fps while speaking, acting or during UI transitions) at up to 1,600 pixels on the long edge, keeping all frames and audio strictly in memory (zero disk retention, dropping oldest buffered system-audio chunks under brief main-thread stalls, ignoring transient blank/suspended frames during window animations, and ignoring benign screen-parameter notifications during app launches while still stopping sharing if the main display switches, resizes, sleeps or changes user session) with a LIVE badge and frame-rate counter. While listening or typing (never after endpointing during final transcription), Anees speculatively pre-warms the local model and screen context, reusing an unchanged frame’s projection and Accessibility snapshot. Gemma projects views of about 280 visual tokens, or 560 for fine detail. Qwen4 projects sampled views into visual tokens (up to 49,152 px in standard agent steps, or up to 98,304 px for visual-attribute queries and paint/canvas drawing or erasing tasks), paired with bounded macOS Accessibility (`AXUIElement`) reads that walk `AXWebArea` main content first, prioritize main-content controls, capture `AXSelected`/active states on toolbar buttons, tabs and toggles, trim at clean line boundaries, and never read password fields. On-demand Vision OCR (with wrapped-title merging) runs only when Accessibility is sparse or misses a requested visible label. Qwen and Gemma answer with greedy decoding and thinking disabled over up to two recent views; the last view is current and live turns never replay earlier questions.

## Type or speak while working in another Mac app

Press the customizable global hotkey (default **⌃ Space**) from any Space or app to summon or minimize Anees Voice and the always-on-top floating pill, or to immediately halt active actions and listening. The compact floating pill shows the active state badge (**Idle**, **Listening**, **Acting**, **Paused**, **Reviewing**), an inline text field that supports mid-task redirection even while acting or paused, **Push-to-Talk (PTT)** and **Live** continuous voice toggles, a prominent red **Stop** button, and a **Settings (⚙)** popover for action speed, custom instructions, global hotkey, overlay card colors and permissions. Sending a typed request while listening cancels unfinished microphone input. Turning the mic off does not end display or system sound sharing. Stop ends all three.

## Highlight a control on the Mac desktop

In the live pill, type or say “Highlight Search”, “Circle Settings”, “Point out Save” or “Show me where Search is” (and Arabic “حدد”, “حوط” or “أشر إلى”). The transparent, click-through full-screen overlay supports layered vector graphics (`draw_circle`, `draw_box`, `draw_arrow`, `draw_spotlight`) and concise **On-Screen Text Cards** (`show_text`) rendered directly over any app with user-customizable background and text colors (changeable in Co-Pilot Settings or by voice/text, e.g. “Change overlay card to dark blue with gold text”). Anees tries one exact visible Accessibility element match using its bounding box first, and Mac Qwen or Gemma can supply visual coordinates when needed. Annotations auto-fade and clear on step changes, app switches (for teaching markers), display or window changes, scrolled target content, “Clear overlay” / “Clear highlight” or Stop. Cursor and keyboard permission is unnecessary for overlays. “Point to Search” requests a real pointer move instead.

## Run a two-step Mac request

From the live bar try “Open Safari then highlight Search”, “Open Notes then type Hello” or “Open Outlook then filter by unread messages”. Only the first launch and one supported follow-up are allowed. Review each app action or input separately within 20 seconds. Declining the second step leaves the first in place. For typing, enable Cursor and keyboard first and ensure an ordinary editable field has focus. No message is sent automatically. Multi-step requests always require review, even with spoken Outlook permission.

## Move selected text between Mac apps

With Live desktop and Cursor and keyboard enabled, select a short line in a normal text field. Say or type “Copy selection to Notes” or “Copy selection to TextEdit”. First review reading the selection and opening the destination. Then review the exact text and the focused destination before approving typing. The transfer uses Accessibility and typed input without the clipboard. The selection is data only. Choose non-sensitive text up to 80 UTF-16 units. Protected fields, unsupported characters and missing focus can block a transfer. Prepare an editable destination first and verify where text will go.

## Which apps the live bar can open

Use “Open” followed by Outlook, TextEdit, Calculator, Notes, Safari, Mail, Calendar, Finder, Preview, Pages, Numbers, Keynote, Chrome, Word, Excel, PowerPoint, Edge or Firefox. The app must be installed and match the expected identity. Review the proposal in the floating panel. Switching apps manually between separate requests also works. The desktop view follows the shared display. The assistant cannot execute arbitrary instructions, scripts or long sequences.

## Include sound from Mac apps

Enable System audio with Live desktop before starting. Anees requests mono audio from other apps, excluding its own process. A separate Whisper worker transcribes local speech in short windows. Recent transcript excerpts accompany desktop questions as untrusted evidence. This audio stream cannot issue commands. Use headphones because the microphone can also hear speakers. No speaker identity check is performed.

For sound from Mac apps, both models receive only text from speech recognition. Gemma 4 has an audio encoder, but Anees does not use it. Music, timing and other nonverbal sounds can be lost. Video and sound are processed independently. The optional cloud and paired routes do not receive these live streams.

## Control the Mac cursor and keyboard

Turn on Live desktop and Cursor and keyboard, then choose Start conversation or Start with keyboard. Allow Accessibility for the running Anees edition in System Settings → Privacy & Security. If an ad-hoc rebuild invalidated an existing toggle, remove the old Anees entry (−), add the running app copy (+), then quit (⌘Q) and reopen Anees; the Voice window surfaces **Reveal App** and **Open Settings** buttons when Accessibility or event posting requires attention or a restart. Bring the intended browser or native app to the front. Try “Point to Search”, “Click the Search button”, “Scroll down”, “Press Tab” or “Type hello”. Check the app, text and red target marker where applicable. Choose Approve once in the floating panel within 20 seconds. Cancel or Stop discards the request.

One approval authorizes one input. Anees checks the target app, window, focus and display before dispatch. A changed view can cancel the action. After dispatch, Anees runs a bounded read-only Accessibility or live-frame check and reports **Verified**, **Sent (unverified)**, **Cancelled** or **Failed** without automatically retrying a dispatched input. Clicking can have real effects. Verify the destination before approving and check the result afterward.

## Run autonomous Qwen desktop tasks

Enable **Live desktop**, **Cursor and keyboard** and **Qwen desktop agent** in Mac Voice before starting. Co-Pilot Settings configures **Action speed** (**Deliberate**, **Balanced**, **Fast**) and persistent **Custom instructions** (such as default browser or tone). **Auto-run steps** executes continuously with smooth cursor motion and overlays, while the **Pre-Action Safety Interceptor** always pauses for confirmation before sending emails/messages, deleting data, payments or system changes. **User Input Priority** pauses immediately on manual mouse/keyboard input, and **Stop**, **Esc×2** or **⌃ Space** halts execution anytime.

Common English and Arabic (including Egyptian dialect) commands run locally without model latency: active-browser and active-site web search (preserving Safari or another frontmost browser unless overridden, searching inside an open site like YouTube, and matching compound phrases like “Open YouTube again and search for … inside YouTube”), site/app launches (indexing `/Applications`, `/System/Applications`, `~/Applications` and their first-level subfolders with CamelCase-split, punctuation/space-insensitive and post-AX phonetic/typo fallback matching so speech splits or mishearings like “its paint” or “its bent” resolve to installed apps such as `ItsPaint` while literal on-screen labels win first and blocked apps stay rejected; verifying an on-screen window appears and automatically unhiding, unminimizing Dock windows, triggering LaunchServices reopen, or opening `File → New` / `⌘N` for windowless document apps, plus post-open visibility follow-ups like “I can’t see it on the screen”), standard Finder folders, instant Finder file categorization (grouping regular files by type and aliases/symlinks as `Shortcuts` without creating empty folders) and filtered file moves (e.g. “Move all screenshots into Images”, normalizing macOS Unicode spaces like `U+202F`), Accessibility window controls (with compact and phonetic running-app matching), Outlook/Mail compose, direct mouse/drag/scroll/keys/typing, visible Accessibility/OCR item and ordinal result/Shorts clicks (skipping literal lookups for visual-attribute descriptions), named-field writing with leading/trailing spoken email normalization (e.g. `ramadan.a@adapt.ai`), field-to-field copy/paste, dimensioned tables, blank Excel workbooks, native Office suite commands and retry follow-ups (Excel, Word, PowerPoint, Numbers, Pages and Keynote), editor clear plans, and paint-canvas clear plans (`⌘A` + `⌫` with live ink-pixel verification, one fallback retry, and automatic drawing-tool restoration in auto-run mode so apps like `ItsPaint` do not remain on the Select tool) plus deterministic layouts for counted shape requests (e.g. “Draw 3 pyramids from the left”).

Multi-step and visual tasks run the selected Qwen or Gemma model with thinking disabled over projected live frames (up to 49,152 px, or 98,304 px for visual-attribute queries and paint/canvas drawing or erasing tasks) and compact Accessibility UI lists (up to 25 steps), keeping weights, expert cache and system-prompt KV/GDN snapshots warm. Structured one-turn actions cover custom semantic `organize_folder` (e.g. grouping by project without deleting, overwriting, creating empty folders, or touching hidden files or `.app` bundles), `draw_diagram` (offline draw.io or browser), `create_spreadsheet` (styled `.xlsx` with live formulas), `clear_spreadsheet`, `office_action`, `office_query`, `system_control`, `system_query`, `tile_windows`, `open_system_setting`, and paint-app `canvas_shapes` (rendering arbitrary SVG `paths` with `M/L/H/V/Q/T/C/S/A/Z` curves and inline `<svg>` auto-scaling alongside geometric and organic primitives—pyramids, polygons, arcs, curves, petals, leaves, hearts, clouds, crescents, stars, radial repeats and rotations—in canvas-relative 0–1000 coordinates via continuous Pencil/Brush polyline strokes or Line-tool segments clamped inside the paint app’s actual window bounds, with live pixel-change verification, optional pre-clear, and word-boundary Accessibility `select_tool` switching that always activates a valid drawing tool before stroking instead of trusting stale in-memory or pre-clear tool state). Paint turns also carry compact canvas memory (bounds, blank status, active tool and drawn shapes across a 6-step history window), auto-clear before compound erase-and-draw goals, and request a new standalone picture as one `<svg>` element through a separate illustrator prompt without a screenshot (up to 1,024 tokens), on blank and used canvases alike. Action batching with truncated-JSON step/shape/path salvage, repair of object keys missing their opening quote, a question instead of an Office write that only repeats the spoken request (such as “Okay now please”), post-scroll/wait/drag and selection-only (`click`/`⌘A`) plan guards (stripping pre-bundled `done` when a mutating or delete goal has not actually edited or deleted anything yet), zero-change click and drag-corridor pixel checks, chrome-click guards, generalized multi-step A→B→A→B / A→B→C→A→B→C action cycle and wait loop guards, and downgrading `done` emitted immediately after a loop-guard block to **Sent (unverified)** prevent stalls and false **Verified** reports while recording blocked steps in telemetry. Password fields, Terminal, Passwords, Keychain, SecurityAgent authentication dialogs, OS erase/reset, Anees itself and quit shortcuts remain blocked.

## How the desktop agent checks each step

After each model step, Anees compares the live screen before and after it. It tells the model whether the screen changed, a small part changed or nothing changed. Scrolling and list keys may repeat while the screen keeps changing, up to 12 times in a row. A click is never repeated on the same spot straight after it worked, because that spot can now hold something else, such as the next tab’s close button. A menu or dialog that swallowed the click is the exception.

When you ask to open a video, result or article and the model chooses where to click, Anees reports **Verified** only after the window title changes, and names the page that opened. Check that name, because Anees cannot tell whether it is the item you meant. If the title stays the same, the model tries again. When Accessibility gives no window title, Anees can only check that the screen changed. A video playing on the page also counts as a change.

A shortcut that closes a tab, opens one or moves between pages runs once, unless you ask for several. When the model is about to repeat an action, Anees asks it once to do the rest of your request instead. If the model says it is done but never opened, typed or scrolled as you asked, Anees asks it once to finish that part.

## Ask Anees to explain the screen with text, flowcharts or drawings

With Live desktop and the desktop agent on, ask “Explain what you see on the screen”, “What is this page about?” or “اشرح اللي على الشاشة”. The selected Qwen or Gemma model looks at the current screen and answers in a few sentences. Anees speaks the answer and shows it on a card at the top right. It does not click or type while answering. The card fades by itself, and “Clear overlay” removes it sooner.

- “Explain this with a flowchart” adds a flowchart of up to 12 steps. It shows the process being explained, not the layout of the page. Questions about how something works can get one without asking.
- “Explain how a bicycle works with a drawing” adds a simple line drawing. If the drawing fails, the text answer stays.
- Turning off on-screen cards hides the text card. A flowchart or drawing you ask for still appears.
- A follow-up question can refer to the previous answer.

The request to explain can come later in the sentence, as in “I speak Arabic, so عاوزك تشرح لي ازاي الموتور بيشتغل”. A question that does not mention the screen, a page or something on it gets a general answer. Anees answers an Arabic question in Arabic and allows for words that speech recognition got wrong. If the desktop agent has no action for a request and asks a question back, Anees tries a plain answer instead.

A request that also asks for an action, such as “explain this and then open the first link”, goes to the desktop agent. In a paint app, “draw” means drawing on the canvas. The model can misread small text or describe something wrongly, so check details that matter.

## Choose a natural speaking voice on the Mac

Anees speaks replies on the Mac with Supertonic 3 when it is installed. It is a small speech model that runs on the processor, so it leaves the graphics memory to the language model. Speech is created on the Mac and nothing is sent anywhere.

To install it, run `./download-voice.sh` in the Anees project folder. It downloads about 400 MB. Then start a new conversation.

To change the voice, open the pill’s **Settings (⚙)** and use **Speaking voice**. There are five male and five female voices, set separately for English and Arabic. **Play** gives a sample. **Automatic** uses Supertonic M1. Without Supertonic, Anees uses the best Mac voice installed, which can sound robotic.

## Which languages can Anees speak aloud?

Supertonic speaks 31 languages: Arabic, Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hindi, Hungarian, Indonesian, Italian, Japanese, Korean, Latvian, Lithuanian, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish, Turkish, Ukrainian and Vietnamese. Replies in other languages, such as Hebrew, Urdu, Persian or Chinese, use a Mac voice if one is installed.

With **Speech** set to Arabic, every reply is spoken in Arabic, as described in “Get every reply in Arabic”. Otherwise Anees picks the language from the text of each reply. Numbers in Arabic replies are read with the words used in Egypt, for example “خمسة وعشرين” for 25.

## Get every reply in Arabic

Before **Start conversation**, set **Speech** to Arabic. Results, questions, errors, permission messages, progress, on-screen cards and approval cards then appear in Egyptian Arabic, and spoken replies use the Arabic voice. An Arabic request gets an Arabic reply with the other settings too. Names and titles from the screen keep their own script, for example “فتحت «How to brew coffee»”. Button labels, menus, settings and the diagnostic log stay in English.

Fixed messages have Arabic wording built in. If the model still writes English, or a long result has no built-in wording, the selected local model translates it, which takes a moment. If that fails, Anees says in Arabic whether the step worked. An error without its own wording gets a general Arabic message, and the log keeps the original. In a normal chat, Anees asks the model to answer in Egyptian Arabic but does not translate the reply afterwards.

## Common Arabic voice commands

These run without waiting for the model. Words such as “تمام”, “طيب” or “عاوزك” before a command are ignored, and so are some common mishearings.

- “افتح يوتيوب”, or “ارجع للصفحة الرئيسية بتاعة يوتيوب”
- “افتح تاني فيديو”, “شغل الفيديو التالت من اليمين” or “افتح الفيديو اللي في النص”
- “اقفل التاب”, “افتح تاب جديد”, “ارجع تاني” or “حدث الصفحة”
- “انزل تحت”, “اطلع فوق”, “نزل لآخر الصفحة” or “حرك الماوس شوية لليمين”
- “ده مش الفيديو التاني” after a wrong pick. Ads count as items on the page.

With **Speech** set to Arabic, hands-free recognition is primed with short commands like these, including “افتح إكسل” and “اطلع فوق”, so it hears them more reliably. “افتح ItsPaint” also works when it is heard as “افتح اتبنت”. Names and unusual words can still be misheard.

“افتح” with nothing after it gets a question instead of a guess. A question such as “عرفت إزاي؟” gets an answer and no click.

## How much memory does the speaking voice use?

The voice runs in a helper program called AneesSpeak, which uses roughly 520 MB while it is working. It starts when a reply is on its way and quits after a minute without speech, which returns all of that memory. If the helper fails or takes longer than 20 seconds, a Mac voice reads the sentence instead.

The helper opens no network connection. It uses ONNX Runtime 1.28.3 because newer Mac builds, such as 1.32, send usage data to Microsoft. Supertonic’s OpenRAIL-M license allows commercial use but forbids some harmful uses. The full text is in `models/supertonic-3/LICENSE`.

## Correct a wrong video or search result by voice

“Open the second video” counts tiles on a page of thumbnails from left to right, then row by row. A promoted tile counts unless its link is labelled as sponsored. Anees then names the page that opened. If the window title stays the same, it reports **Sent (unverified)**.

If the wrong item opened, say so in your next request, with **Auto-run steps** on and a browser in front.

- “This is not the second video” goes back and opens the next item. If the page has nothing to go back to because it opened in its own tab, Anees closes that tab.
- “This is the first video, so close the current tab and open the second video” closes one tab, then counts from the item you named.

For other corrections, such as “you missed the last part”, the model gets your previous request and its result, and compares them with the screen.

## Skip an ad by voice

Say “Skip the ad”, “Click on Skip” or “تخطي الإعلان” while a browser is in front. Anees looks for a button named Skip for about eight seconds, because it often appears late. It clicks only that button. If there is none, it says so and clicks nothing. Words after the request are ignored, since the microphone can hear the ad. Headphones avoid this.

## Close tabs, reach the page top and nudge the pointer by voice

These requests run on the Mac without the model.

- “Close the current tab” presses Command+W in the front app. Anees also accepts the mishearing “close the current tape” while a browser is in front. If you name a browser that is not in front, the model handles the request instead.
- “Scroll up till the beginning of the page” and “scroll to the bottom” jump to that end of the page.
- “Open the first video on the right” picks from the outermost column on that side.
- “Go to the home of YouTube” opens the site’s home page. This also works for Google, Gmail, GitHub, LinkedIn and Reddit.
- “Go back” reports **Sent (unverified)** if nothing on the screen changed, because the page may have opened in its own tab.
- “Move the mouse a little to the right” moves the pointer from its current position. “A little” is 6% of the screen width or height, no amount is 12% and “a lot” is 25%.

If “close” is followed by a name that matches no app, the model reads the request in case it was misheard. If the app is installed but not running, Anees says so.

## Draw anything in a paint app

Open a paint app such as ItsPaint, then say or type what you want: “Draw a ship”, “Draw a cat on the left”, “Draw a house with a tree and a sun” or “ارسم ولد على اليمين”. Anees asks the selected Qwen4 or Gemma model for one small outline picture of that subject. It then scales the picture without distortion and draws it with the Pencil in free space on the canvas. One picture usually takes about 7 to 20 seconds with Qwen4 and less with Gemma.

Name parts that matter with “and don’t forget the head and the tail”, “make sure it has a flag” or “وما تنساش الديل”. Anees passes them to the model as required parts of the same picture. Gemma gets its own drawing instructions, which ask for separate named parts and describe the layout of common subjects such as a butterfly, car, ship, flower, tree, fish or bird.

Add a place at the end of the request, such as “on the top”, “in the bottom right corner” or “in the middle”. “Beside it” or “to the left of the car” refers to pictures Anees drew earlier on this canvas. “Small” makes the picture smaller. If the requested spot is full, Anees overlaps as little as possible. Counted basic shapes such as “Draw 3 circles” use a fixed layout without the model.

Arabic requests accept Egyptian phrasing and places before or after the subject, such as “ارسم بيت في أعلى يمين الشاشة” or “ارسم على الشمال شجرة”. “امسح الشاشة” clears the canvas, and “امسح الشاشة وارسم ولد من جديد” clears it before drawing when Auto-run steps is on. Anees also recognizes some common mishearings of these words, such as “نضع الشاشة”.

While a paint app is in use, spoken “raise the canvas”, “I raised the board” or “This is a canvas” means “erase the canvas”, and “Throw banana again” means “Draw banana again”. A longer sentence that asks only to erase the canvas clears it at once. Typed text is not changed.

Pictures are simple outlines in the current color, and an unusual subject may look rough. Gemma is quicker, while Qwen4 usually gives better proportions, for example for a bicycle or an airplane. Undo in the paint app removes strokes. Speech recognition can write “ship” as “shape”, so a spoken “Draw a shape” draws a ship and the reply says so. Typed text is taken literally. Requests that change an existing drawing, choose a tool or contain a further step use the step-by-step desktop agent instead.

## Recover when a menu or dialog is in the way

An open menu, pop-up, alert, sheet or dialog catches clicks meant for the window underneath. While an Excel menu is open, Excel also stops answering workbook reads. Before every step that works in an app, such as an Office action, opening an app or drawing, Anees closes open menus and pop-ups. This covers the front app and macOS’s own menu-bar extras and Control Center. Before each click, scroll, drag, shortcut or typed text, Anees checks the front app with Accessibility. A click aimed outside an open menu or dialog would be swallowed, so Anees first closes what is in the way. A click inside an open menu or dialog, or on the menu bar, goes through unchanged.

If a click, scroll, shortcut or Office step still fails, Anees clears what is open and tries that step once more. The step result names what it closed. A repeated click is not treated as a loop when a menu or dialog swallowed the first one. Typing and drawing are never repeated automatically. If something stays open, the next model step sees it along with its buttons and is told to deal with it first.

Anees closes menus and pop-ups with Escape. For a dialog, it presses a cancelling button (Cancel, Not Now, Close) or the only button of a notice (OK, Done, Got it), and otherwise uses Escape. It never presses buttons such as Delete, Replace, Save, Don’t Save or Continue. The Escape keys Anees sends never count toward the **Esc×2** emergency stop, which still responds to your own key presses. The `recovery.blocker` and `recovery.retry` telemetry stages record what was found and cleared.

## Automate Microsoft Office and iWork apps

With **Live desktop**, **Cursor and keyboard** and **Qwen desktop agent** enabled in Mac Voice, Anees controls **Microsoft Excel, Word, PowerPoint** and **Apple Numbers, Pages, Keynote** through `office_action` and `office_query`. Word, PowerPoint and the iWork apps use an injection-safe JXA and AppleScript Automation bridge (`NSAppleEventsUsageDescription`) with an Accessibility (`AXMenuBar`) fallback. Excel changes go through Excel’s own interface instead, as described in “Work in Excel with the visible pointer”. When an Office app is active, Anees adds a compact in-memory state snapshot to the prompt: document name, active sheet or slide, used range, selection, table count and header preview, never full private document bodies. It checks each change afterwards.

Supported operations include clearing Excel tables, formatting, merges and `ListObject` tables (`clear_all`, `delete_table`, including spoken phrasings and corrective retries like “It still exists, it’s not deleted yet”), creating blank workbooks/documents/decks, managing worksheets, writing cells and live formulas, inserting or deleting rows/columns, formatting ranges and number formats (currency, percent, date), auto-fitting columns, freezing panes, sorting, find & replace, creating Excel tables and charts, adding Word headings/tables/page breaks, managing PowerPoint/Keynote slides, speaker notes and slideshows, and exporting to PDF. Destructive actions (`clear_all`, `delete_table`, `delete_sheet`, `delete_rows`, `delete_columns`, `delete_slide`, `replace_all`) pause for one upfront confirmation in `SafetyInterceptor`, while running VBA macros or changing Office security settings stays blocked.

## Work in Excel with the visible pointer

Anees edits Excel the way a person does. The pointer glides to the Name Box, menu bar, sheet tabs and dialog fields, then clicks and types. Values arrive through Edit → Paste, and the clipboard is restored afterwards. Clearing uses Edit → Clear. Clearing the whole active sheet also deletes its charts, because Edit → Clear leaves them behind. A clear limited to a range keeps the charts. Formatting uses the Format Cells dialog, and sorting, find & replace, rows, columns, sheets, tables and charts use Excel’s own menus. Each change therefore joins Excel’s Undo history. Reading the workbook still uses Automation, which leaves that history untouched. Exporting to PDF is still scripted.

Allow Accessibility for Anees and keep Excel in front while it works. Moving Excel to the background, secure text entry or **Stop** ends the action before the next click. Anees uses English menu titles. Before it starts, it closes any open Excel menu or notice. If a dialog doesn’t open on the first try, it clears what is in the way and tries once more. A dialog it can’t close safely stops the action. Colours map to the nearest standard swatch, and new charts have no title. Excel can’t undo a deleted sheet.

## Create Excel tables and linked charts

Say “Add a table with some random values and link it to a chart” to fill an empty area with six months of sample revenue, expenses and a live profit formula. Anees then uses Insert → Table and Insert → Chart. While Excel is in front, tables and charts go into the open workbook. “Draw a table” turns the data around the active cell into a table, or adds a sample table if that area is empty. “Draw a table of 4 columns and 5 rows” adds that grid, and with no workbook open Anees first uses File → New. Only a request for a new workbook, spreadsheet or template makes a separate file. “Create a pie chart from A1:D7”, “Add a chart” or “I can’t see any chart, link it to the table” charts an explicit range, a named table, the active cell’s data or the newest table on the sheet. The model can pass `create_table` rows (first row as headers), `sample:true` and `chart` (column, bar, line, pie, area or scatter; doughnut becomes pie). Requests to fill an existing table, such as “Add random values to the table”, go to the desktop agent instead. Without a start cell, new data goes below any existing data. Anees never writes over filled cells, and it reports when a range is already a table or has no data. Find & replace changes only the matching cells, ignoring case unless `match_case` is set.

## Undo Anees changes in Excel

Every Anees change is a normal step in Excel’s Undo history, next to your own edits. Use ⌘Z or Edit → Undo in Excel at any time, even with Anees closed. While Excel is active, say “Undo”, “Undo the changes” or “تراجع” and Anees opens the Edit menu and clicks Undo. Say “Redo” or “إعادة” to click Redo. Anees reports the step Excel names, such as “Paste”, “Create Table” or “Insert Chart”, and the model can request up to 20 steps at once.

Excel decides what one step covers. A table with a chart takes two steps, and clearing a sheet with charts takes one step for the cells plus one per chart. Anees keeps no copies of your data for undo. If Excel’s Undo is empty, Anees says there is nothing left to undo.

## Control macOS system settings and hardware

With **Live desktop**, **Cursor and keyboard** and **Qwen desktop agent** enabled in Mac Voice, Anees controls macOS settings in English and Arabic through structured native actions (`system_control`, `system_query`, `open_system_setting`) and injects an on-demand live system snapshot on system-related turns. Native APIs adjust screen brightness (DisplayServices/CoreDisplay with hardware brightness-key fallback for external displays), system volume, mute, audio output/input device switching, media playback, Dark/Light mode, Night Shift, Wi-Fi, Bluetooth, AirDrop, Focus/Do Not Disturb, keep-awake (`caffeinate`, stopped automatically on Stop/End), Lock Screen, display sleep, Dock, Stage Manager, Finder view options, keyboard backlight, input-source language switching, Trackpad options, printers and Time Machine, while live queries report battery, storage, displays, Wi-Fi, Bluetooth and open apps.

macOS asks for Bluetooth permission the first time you ask about Bluetooth status or say “toggle Bluetooth”. Other commands never ask for it, and the system snapshot leaves Bluetooth out until you allow it. If you declined, change it in System Settings → Privacy & Security → Bluetooth.

For UI-only settings such as per-app Notifications (for example, “Turn off notifications for Slack” or “أوقف إشعارات واتساب”), Anees opens the matching `x-apple.systempreferences:` pane (covering all major macOS System Settings categories plus a System Settings search fallback), locates the app or control via Accessibility, verifies its current on/off state and toggles it only when needed. Reversible controls run directly in Auto-run mode; disruptive or security-sensitive changes (restart, shut down, sleep Mac, empty Trash, turning Wi-Fi off, enabling Sharing or modifying Privacy/FileVault panes) always pause for confirmation in `SafetyInterceptor`, and Anees pauses immediately whenever macOS displays a Touch ID or administrator password dialog.

## Split the Mac screen into any number of panes

In Mac Voice, say or type commands such as “Split the screen into 4 sections”, “Split Downloads, Desktop, and Documents into 3”, “Tile the top 7 windows”, “Put Safari on the left and Notes on the right”, “Swap window 1 and 2” or “Undo screen split” (and Arabic equivalents such as “قسم الشاشة 6 أجزاء” or “رجع النوافذ”). The `tile_windows` engine computes balanced non-overlapping grids for any count (2, 3, 4, 5, 6, 7, 8 or more) inside the target display’s `visibleFrame` (avoiding the menu bar and Dock), supports explicit `columns`, `rows`, `grid`, `main_left` and `main_right` layouts across multiple displays, opens each requested Finder folder in its own window rather than a tab, reports when an app enforces a minimum window size, and keeps a 10-step undo history to restore previous window frames.

## Supported Mac desktop input

The Mac uses direct Quartz events and Accessibility checks. It can move, click once, scroll three lines, press arrows, Tab, Escape, Page Up or Page Down, or type up to 80 UTF-16 units in a supported editable field. For explicit positions, say “Move to 400 300” or “Click at 400 300” on a 0–1000 grid from the top left. For visible names, a unique Accessibility element match supplies the position. Qwen or Gemma can propose a position from the live frame when there is no exact match. Secure input, system dialogs, shell commands and automatic submission are excluded. Use short English requests for these controls.

## Desktop app compatibility

Supported identities include Safari, Chrome, Edge, Firefox, Brave, Arc, Vivaldi, Outlook, Mail, TextEdit, Notes, Preview, Pages, Keynote, Word, PowerPoint, Finder, Calendar, Calculator, Excel and Numbers. Typing is unavailable in the last five. Signing, standard window and Accessibility checks can limit individual apps or pages. Other apps can still be visible in the shared display. No browser driver or browser extension is used.

## Open Outlook and filter unread mail

In Mac Voice, select Allow Outlook commands before Start conversation. Say “Open Outlook”. Wait for the reply and keep a mail folder visible. Say “Filter by unread messages”. Anees checks View → Filter By → Unread using Accessibility and tries to verify the checkmark. Allow Accessibility in System Settings if prompted and ask again. English and Arabic menu labels are supported. Anees checks menus without reading messages for this command. Live desktop, if separately enabled, can include visible messages.

This separate permission lets anyone heard by the microphone request either single operation until Stop or Mic off. With it off, a recognized Outlook command pauses for manual review. Typed requests also require approval. Anees does not send mail through these commands.

## Choose a model for Mac Voice

Mac Voice supports Gemma 4 E4B and the three Qwen4 formats (`Q4_K_M`, `IQ3`, `IQ2`), with loading modes subject to available files and RAM, so live vision projection is always available. Gemma with Core in RAM responds fastest and also drives Live desktop and the desktop agent. Qwen4 is larger and can be more reliable on long tasks. If text chat was using Muse, opening Mac Voice automatically selects an installed Qwen4 format. Switching between Qwen4 formats retains accepted tokens. Switching to or from Gemma starts a new Voice conversation. Voice choices leave text chat preferences alone. A local Mac Voice turn has a 4,096-token context and up to 192 generated tokens (420 for visual desktop agent steps, 1,024 for structured text-only agent JSON), always runs with thinking disabled and reasoning tokens masked for instant responses, and keeps the tokenizer, active weights, adaptive expert cache, conversation KV cache and static system-prompt prefix snapshot warm across turns (including after early JSON completion) until Voice ends or the model changes. Stopped or truncated replies are visible and excluded from subsequent model input.

## Ask about a window or screenshot

In local Voice, choose Import screenshot or, on Mac, Share window once. Use the system window picker to select a window you want to analyze. Review the image and extracted text. Remove the entire image if it contains content you do not want to share. Mac Qwen and Gemma use an installed visual projector to analyze one resized image and its OCR text. Muse and the experimental iPad profiles use OCR only. OCR may miss or misread text. Screen questions are independent turns. Hidden screen context is discarded before subsequent ordinary questions. These one-time controls are separate from Live desktop.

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

Anees instruments every stage of the Voice and Co-Pilot pipeline with monotonic millisecond timings, including the exact spoken or typed command (`turn.start`), per-step action/thought/result timelines with total step duration (`step.summary`), how much of the screen each step changed (`step.change`), microphone startup, VAD endpointing, recognition confidence (`audio.*`), repaired mishearings (`command.misheard`), ScreenCaptureKit capture and adaptive FPS switches (`stream.*`), Accessibility UI extraction and Metal frame projection (`evidence.ax`, `evidence.pixel_resize`, `evidence.vision_project`, `native.vision_project`), fast-path routing (`fast_path.parse`, `ax_resolve`, `route.dispatch`), native model warm-up, TTFT and tokens/sec (`native.model_warm`, `native.ttft`, `native.inference`, `model.ttft`, `model.generate`), safety checks and human review waits (`safety.check`, `review.wait`), action execution (`action.execute`), overlay rendering (`overlay.render`), TTS playback (`tts.*`), and end-to-end turn breakdowns (`turn.summary`).

On Mac, click the gauge icon in the Voice header or **Pipeline Timing & Debug Log** inside the floating pill Settings popover to view the last 40 commands, their ordered steps and per-step durations, live per-stage `p50`/`p95`/`last` latencies, copy a formatted diagnostic report, or toggle rotating owner-only JSONL logging at `~/Library/Logs/Anees/voice-pipeline.jsonl` (5 MiB max, `0600` permissions). After a crash or restart, the inspector reloads recent commands and events from that file, and marks a command that never finished as **Interrupted**. A command you replace with a new one is marked the same way. A failed action is listed as a step with its error, and an action cut short by a pause, stop or new command is listed as a cancelled step. Latency statistics cover only the current run. Events are also streamed to Apple Unified Logging under subsystem `local.anees.voice`. No raw screenshots, desktop frames or microphone PCM audio are ever written to logs. For an answer about the screen, the log keeps your question, the timing and the answer’s word count, without the answer text.

## Voice speech worker test

Run `python3 native/voice/test-stream-speech.py` after building the Mac app and installing speech assets. Specify an alternate executable path as an argument if testing a staged build. The test uses silence, cancellation and a public JFK sample. It needs FFmpeg and does not access the microphone.

## Test the speaking voice helper

Run `python3 native/voice/test-speak.py` after `./download-voice.sh` and a Mac build. Pass an app path to test another build. It creates speech in six languages without playing it, sends invalid requests, and checks that the helper keeps working, stays under 900 MB and opens no network connection.

## Test the Mac speech transport

Run `native/voice/test-voice-pipe.sh` from the project root. Pass an app path to select another build. The test uses a system voice to create two synthetic commands and a public speech sample. It exercises the Swift converter, the worker pipes, turn detection and recognition without launching Outlook or listening to a real microphone.
