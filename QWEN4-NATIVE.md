# Anees IQ3 for this M4 Pro

Open **Help → Anees Wiki** to search the [offline documentation](wiki/README.md). In Auto web or Offline, ask “How do you work?” or use `/wiki` followed by a topic in any mode. See [Maintaining the wiki](wiki/maintenance.md) before changing code.

**[Anees.app](Anees.app) defaults to 4-bit Q4_K_M.** Either app can switch between IQ3, Q4_K_M and [mixed 2-bit IQ2](wiki/engine.md#iq2-and-mixed-2-bit-quantization) when installed and built. See [4-bit setup and measurements](QWEN4-4BIT.md) for the comparison with IQ3 and Strata-Metal. The IQ3 app and integrations below retain their separate launch paths.

For the IQ3 build, open **Anees IQ3.app** in the project folder. Keep it alongside the existing `models` folder. It uses AppKit and Metal directly, opens no listening port and runs inference locally. The Mac app can retrieve public web sources. Select **Offline** to keep requests on this Mac. Claude Code and Codex can also call the native engine directly. The browser server remains separate.

- Use **⌘ Return** to send. Return inserts a newline. Paste code or documents right into the input.
- Select **Think** before the first message for longer reasoning. During reasoning, **Answer now** asks Anees to write the final answer using its work so far. **Stop** cancels generation.
- **Copy reply** copies the formatted answer. **New chat** starts a blank conversation and releases the model. Open **History** (⇧⌘H) to return to earlier chats.
- By default, Anees IQ3 uses the original local Qwen4 IQ3 model, including all eight selected experts per layer, shared experts, Q8/BF16 dense matrices and the original Engram table. No additional target quantization is applied. This IQ3 checkpoint already differs from the initial Q4_K_M download.
- Click **IQ3 · Hybrid** above the token counter or press ⌘, for [Model Settings](wiki/guide.md#choose-quantization-and-loading-in-model-settings). Hybrid streams weights from SSD. Core in RAM leaves Engram on SSD. Full model in RAM includes Engram. All three use Metal. The terminal accepts `--quant iq3|q4_k_m|iq2` and `--load hybrid|core|full`. A window opened before the update keeps its original behavior. The separate server on port 8080 is unchanged.

### Attachments in the Mac app

Click **Attach** or press **⌘O** to select up to four downloaded files per message. You can also drag files from Finder into the message field, copy and paste files, or paste a screenshot with **⌘V**. Use **×** beside a name to remove it. Enter your question and press **⌘ Return**. If you send files alone, Anees describes and summarizes them.

| Input | What Qwen receives |
| --- | --- |
| Photos and screenshots | One resized image and any text recognized locally in time. Common formats include JPEG, PNG, HEIC, WebP, TIFF, BMP, AVIF and the first frame of a GIF. Up to 96 MiB, 64 megapixels and 24,000 pixels per side. |
| Local videos | Up to four evenly spaced frames for clips under five seconds, otherwise up to six. Qwen receives timestamped frames and an automatic transcript of speech in the first enabled audio track. Brief visual events may be missed. Use a short clip or attach a still for details. MP4, MOV, M4V and 3GP require a video track macOS can decode. |
| PDF | Selectable text with page numbers, up to 1,000 pages. For scans and diagrams, attach a screenshot of the relevant page. |
| DOCX, PPTX and XLSX | Main document text, slide text or cell addresses and stored values. The app skips embedded pictures and never runs macros or calculates formulas. |
| Text and source code | UTF-8 or UTF-16 with a byte order mark for UTF-16. Examples include TXT, Markdown, CSV, JSON, HTML, Python, Swift, JavaScript, C++, SQL, logs and subtitles. |

- **Privacy.** A message with files always skips web requests. Your usual web selection returns after sending or removing all attachments. Select **Offline** if follow-up messages should also stay local. Chat history stores the displayed names, extracted content as tokens and visual features so Anees can answer later without rereading the files. It does not copy original files into the database. Use version 2.3 or later for video chats. Older windows can lose transcript controls or visual context when saving.
- **Reading limits.** Each document is limited to 32 MiB. The app extracts up to 80,000 UTF-16 units per document, then splits a text budget of up to 3,072 tokens across the attachments. The label **text excerpt** means some content may be missing. For a precise review, attach the relevant section separately. Images use up to 144 visual tokens, video frames up to 48 each, with a total of 4,096 visual tokens per chat. These count toward the 32,768-token context. Large inputs and reopened chats take longer to process.
- **Local vision.** The matching [Qwen4 Q8 vision encoder](https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF/tree/3491e7cd686ae33d406931faf76db98fc6cb9c06) adds 614 MB on disk. The app maps it on demand and releases it before language generation. Run `./download-vision.sh` from the project folder to verify the installed file or restore a missing copy with a pinned SHA-256 check. Normal startup does not download models. Text and document prompts work without the encoder.

### Video sound in 2.1

Attach a video and send a question such as “Summarize what the speaker says and compare it to what appears on screen.” If you previously sent the video in 2.0, attach it again. A saved 2.0 turn contains only frames and any recognized onscreen text.

- **Show transcript** displays the time-stamped words supplied to Qwen. **Copy transcript** copies the same text. These controls appear when transcription succeeds, even while Anees is reading the message. Your local chat keeps this text for follow-ups. The app does not store the soundtrack or a separate transcript file.
- Speech recognition works locally, including automatic language detection. Timestamps are approximate. Background noise, mixed languages and accents can cause mistakes. Qwen receives text and pictures, so it cannot directly analyze music, vocal tone or other sounds. If the app detects sound but cannot identify speech, it says so. Silent tracks, missing tracks and processing errors have different labels.
- **Speech transcript excerpt** means some words or sections did not fit. Long recordings are processed in blocks of up to 90 seconds, with a limit of 80,000 UTF-16 units before the shared attachment text budget applies. For a specific passage, use a shorter clip. The helper releases its model before Qwen starts encoding the frames. **Stop** cancels transcription.
- The app uses [whisper.cpp](https://github.com/ggml-org/whisper.cpp/tree/v1.9.6) for speech only, with [Whisper large-v3-turbo Q5](https://huggingface.co/ggerganov/whisper.cpp/blob/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-large-v3-turbo-q5_0.bin) and [Silero VAD](https://huggingface.co/ggml-org/whisper-vad/tree/9ffd54a1e1ee413ddf265af9913beaf518d1639b). Run `./download-speech.sh` to verify the two local files or restore missing copies. Together they use about 575 MB on disk. Nothing is downloaded at chat time.

### Web access

Use the menu beside **Think**. The selection applies across chats and is remembered on this Mac. Before sending, read the preview below the editor. Hover over a truncated preview for the full query or URLs. Typing and opening saved chats perform no lookups.

| Mode | Behavior | Example |
| --- | --- | --- |
| **Auto web** (default) | Detects short English and Arabic requests for timely facts, public software information, explicit searches and public links. Other messages stay local. | Tell me about Magnitude, the open-source LLM tool. |
| **Search web** | Requests a lookup for a short public topic. Reads up to three pages. | How do solar panels work? |
| **Deep Research** | Tries up to five pages, prioritizes different domains and asks Anees to compare the evidence. | Compare the advantages of solar and wind power. |
| **Offline** | Skips all automatic searches and page downloads, including pasted links. | Review the following private code. |

- Paste up to four public HTTPS URLs to read those pages directly. For example, send `Summarize https://www.python.org/downloads/`. The app requests the supplied URLs, follows public HTTPS redirects and extracts text without running page scripts. It cannot sign in, bypass a paywall, render a JavaScript app or read a PDF. A page can be too large to retrieve.
- Web search sends the **displayed terms** to DuckDuckGo. For explicit news requests it asks for results from the past week. If DuckDuckGo returns no usable results or is unavailable, the app tries Yahoo News. Sites receive requests for pages, including your network address. Only the current message is used to construct the search. Chat history, files, model output and browser cookies are excluded. A short query can still reveal private information. Filters for code, credentials and personal details are imperfect. Use **Offline** for sensitive conversations. Explicitly clicking a link opens the browser even in Offline mode.
- **Search on send** shows the query that will go out. For questions about software, include a clue such as “open source”, “GitHub” or “LLM tool”. **Local answer · No web request** means the app will skip retrieval. To request a lookup, choose **Search web** and give a short, self-contained public topic. A second message such as “What about it?” does not send the previous discussion. For a failed lookup, change the search, paste a direct link or choose **Offline**. **Stop** cancels a lookup or a reply.
- Read the numbered source links below a web reply. **Search snippet** means only the search preview was available. The date is the lookup date. Check source dates and claims yourself. A clickable citation shows which page Anees used and cannot guarantee that its conclusion is correct. Pages may be outdated, incomplete or misleading.
- Selected excerpts enter the local 32,768-token context and can slow the first token. The app caps extra input at 420 tokens for simple Auto lookups, 680 for a standard search, 980 for direct reading and 1,650 for Deep Research. Full pages are discarded. Source titles, links and the exact context tokens, including selected excerpts, remain in local chat history. Switching to Offline keeps that history. Start a new chat for a clean context.
- This feature is specific to the Mac app. The native terminal command, Codex bridge and separate server keep their existing behavior. There is no additional model, persistent browser or search daemon.

### Saved memories

Type **“Remember that my favorite tea is jasmine.”** in chat. Look for **Save to memory on send** below the editor, then press **⌘ Return**. The app saves the fact locally in the General category and confirms it in chat. Start a **New chat** and ask “What’s my favorite tea?” The status line says **Used saved memories** when Qwen receives matching notes.

Use a separate text message for each fact. The app recognizes direct requests such as “Please remember…”, “Save this to memory…” and “افتكر إن لوني المفضل أزرق”. You can also send **“Remember this”** to review and edit your previous text message before saving. Recognized requests skip model generation and web searches, even in Search web mode. Remove attachments first. If you don’t see the memory preview, rephrase the request or choose **Remember…** to enter the fact and category manually.

Click **Memory On** or **Memory Off** at the top of the window, or open the **Memory** menu in the macOS menu bar.

- **Enable Memory** is checked by default. Uncheck it to pause both saving and recall. Your existing memories stay on disk. The setting persists across launches and applies to both updated Mac apps.
- **Forget Category…** removes one category. **Forget All Memories…** removes every saved fact after confirmation, even with memory off.
- Chat history is separate. Previous messages, answers and context tokens may still contain saved facts. Use **New chat** for a fresh context and **History** to delete any chats you no longer want.

Both Mac builds share `~/Library/Application Support/Qwen4 Local/memories.sqlite3`. The file is owner-only and has no separate encryption.

Plain local messages use case-insensitive keyword matching. Up to five matches can add at most 512 tokens, and the app skips recall if fewer than 1,024 tokens would remain for the reply. Web lookups and messages with attachments skip retrieval. The app never adds stored facts to a web query.

#### Objective-C++ example

Use [MemoryStore](native/memory-store.h) from a `.mm` file with C++17, ARC, Foundation and SQLite. Pass a dedicated, private directory.

```objective-c++
#include "memory-store.h"

void example(NSURL *directory) {
    q4::MemoryStore memory(directory);
    memory.store(@"My favorite tea is jasmine.", @"Preferences");
    for (const auto &hit : memory.recall(@"favorite tea", 3))
        NSLog(@"%@", hit.content);
    memory.forget_all(@"Preferences");
}
```

The optional second constructor argument is a function that takes an `NSString *` and returns a `std::vector<float>`. Use the same embedding model when reopening the store. Recall ranks compatible vectors by cosine similarity and falls back to word overlap for missing, invalid or incompatible vectors. Results contain the ID, Unix timestamp in seconds, category, content and score. Use `forget_all()` to clear the entire store.

Above 500 rows, a write automatically compacts older entries in same-category batches of up to eight. The local summaries deduplicate short facts and extract passages from longer ones, so details can be lost. Recent entries stay intact whenever possible. Categories with no other eligible entries remain separate even if the count stays above 500. Summaries get fresh embeddings if a function is available. You can also call `summarize_and_compact()` directly. It returns the number of rows eliminated.

### Local chat history

The Mac app saves each chat automatically. A normal launch returns to the last selected chat. If you left a blank chat selected or launched with `--think` or `--prefill`, you start with a fresh editor. Version 1.7 can reopen chats saved by 1.6. Chats from versions before 1.6 exist only in their original windows. Copy any text you want to keep before closing those windows.

- Click **History** or press **⇧⌘H** to browse newest first and search titles. The first prompt supplies a title. Click a chat to resume it. Use **…** to rename a chat or delete it after confirmation. In the search field, Return opens the first match. From the list, Right Arrow opens actions.
- Each chat keeps its original prompts, Markdown, reasoning, interruption notices, Think mode, last used reasoning budget and exact committed token IDs. Opening history loads only summaries. Opening a chat loads its transcript. Sending a follow-up replays that chat alone, which can take time for long conversations. The original 32,768-token limit applies per conversation.
- Unsent drafts stay in the current window when switching chats and disappear on quit. **Stop** during generation saves the accepted partial response. During a long reply the app periodically saves an incomplete transcript. After an unexpected exit, an interrupted turn may be missing its last few seconds. The app marks an incomplete turn that was excluded from the model context. Later messages resume from the last committed turn.
- The database lives at `~/Library/Application Support/Qwen4 Local/history.sqlite3`. The directory and file have owner-only permissions. There is no separate app-level encryption. Your account and system backups may have access to this data. Deleting a conversation removes it from the active database. Changes from a second open copy of the same chat are saved separately to avoid overwriting an intervening edit.
- Terminal sessions and the separate server keep their existing behavior. The Mac history database is independent of the model files. Saving chats does not train or change the model.

### Dynamic replies

Both normal and Think replies can use **all remaining space in the 32,768-token conversation**. The app subtracts earlier messages and the fully formatted prompt, including instructions and control tokens, before every reply. Qwen can finish sooner. The top counter shows total context use. During generation the bottom counter shows the current phase and its maximum size.

- Check **Think** before the first message. The menu beside it sets a maximum for reasoning only. Choose 256, 512, 1,024, **2,048** (default), 4,096 or 8,192 tokens, or **Half available** for the largest allowance. Change it between replies in the same chat. A new app session defaults to 2,048 unless restoring a saved chat.
- The app saves one token to close reasoning and leaves at least as much space for the answer as for reasoning. **Half available** splits the space left after that token. Smaller budgets leave more room for the answer. **Answer now** makes the switch early and gives the answer the unused space.
- With 89 prompt tokens in a new chat, a reply can use up to 32,679 tokens. If Qwen uses all 2,048 default reasoning tokens and one closing token, it still has room for **30,630 answer tokens**.
- **Stop** cancels generation. If you need room for follow-ups, stop before the context fills. When full, use **New chat** and copy over any context you want Anees to keep using. Older messages are never silently removed.
- The app loads weights as needed and grows the context cache as tokens arrive. Long replies can consume more memory, increase SSD reads and slow down. The memory pressure safeguards still apply. Reasoning length can affect accuracy. This update uses the same weights and sampling settings.

In the terminal, `--think` uses the same defaults. `--think-budget N` enables Think and sets the reasoning ceiling. Optionally specify `--tokens N` to cap the entire reply, including reasoning, for that session. The terminal reports the computed reply capacity for every turn.

```bash
./qwen-native.sh --think-budget 4096 --prompt "Explain how to prove that a sorting algorithm is stable."
./qwen-native.sh --think-budget 256 --tokens 2048 --prompt "Why does the sky look blue?"
```

### Formatted replies

The Mac app renders Markdown as text arrives. Headings, standalone bold titles, nested lists, tables, quotes, links, inline code and fenced code use native macOS text styles. Prompts stay literal. Code blocks keep indentation and have a **Copy code** action. The renderer does not fetch remote images or execute HTML. The terminal keeps the original text for scripts.

- **Copy reply** puts rich text and plain text on the clipboard. **Edit → Copy Markdown** (⇧⌘C) copies the original answer for pasting into a Markdown editor.
- In **Think** mode, click **Thinking…** or **Show reasoning** to expand the separate working section. The answer is displayed and copied separately. If a run stops during reasoning, a notice explains that no final answer arrived and **Copy reasoning** is available instead.

### Speed on the 24 GB M4 Pro

**Memory Saver 2.3.** The prediction head can propose a second token when the first prediction is confident. Qwen verifies both using the original target model. When the expert cache changes size, the engine now keeps the highest-scoring weights that fit. Losing temporary calculations alone no longer forces a full chat replay.

| Test | Output tokens | 2.2 decode | 2.3 decode | Second guesses accepted in 2.3 |
| --- | ---: | ---: | ---: | ---: |
| Python CSV function, greedy | 96 | 10.30 t/s | 10.37 t/s | 17 of 18 |
| Photosynthesis, seed 1 | 96 | 10.13 t/s | 12.53 t/s | 17 of 21 |
| Roman history, seed 123 | 96 | 10.42 t/s | 8.85 t/s | 9 of 10 |
| Technical guide to LLMs, seed 73 | 512 | 10.35 t/s | 9.53 t/s | 62 of 69 |
| Combined | 800 | **10.32 t/s** | **9.82 t/s** | 105 of 118 |

On December 16, 2026, the final 2.3 build needed 410 target passes versus 476 in 2.2, but **generation was 4.9% slower overall** in this comparison. The 796 decode steps took 81.09 seconds versus 77.10. Process reads including startup and prompt processing rose from 222.40 to 247.47 GB. All four pairs matched byte for byte. The first token of each answer is excluded from the decode rate. A separate short reply in the 2.3 Mac app left 77.9 MiB of process footprint after 2.5 seconds idle.

Each prompt ran in its own command-line process, with one result per version. The three shorter 2.2 runs preceded the final build. The longer pair ran back to back with 2.3 first. Memory pressure and swap activity differed. In particular, the 512-token 2.3 run saw 84.9 MiB of system swap-outs and retained 640 expert entries across three resizes, counting entries again if kept through another resize. The 2.2 run saw no swap-outs. Peak process footprint was 885 MiB for 2.3 and 909 MiB for 2.2 in that pair. Both reported 3,406 MiB of peak model buffers. The measured results do not isolate the effect of the code or predict speed at 8,135 tokens. Run `python3 build-native/speed23/results.py` to compare the output pairs and summarize the logs.

A test with the local model forced the loss of disposable buffers immediately after two predicted rows were rejected. The next 562,176 target and draft scores matched the uninterrupted run bit for bit. Another 48 synthetic cases checked the Metal projections at every cache size and batch size. A separate test checked that surviving buffers kept their original identities and that discarded buffers released their storage. None of these tests measures task accuracy across all prompts.

### Earlier 2.2 measurements

**Memory Saver 2.2 under memory pressure.** Smaller attention and recurrent buffers leave more room for frequently reused weights. The Metal cache now responds to the volume of swap traffic and can partly refill during a reply. The original model, expert selection, sampling settings and 32,768-token limit stay the same.

| 96 output tokens per run | 2.1 decode | 2.2 decode | 2.2 prompt time |
| --- | ---: | ---: | ---: |
| Python CSV function, greedy | 8.87 t/s | 9.41 t/s | 5.49 s |
| Photosynthesis, seed 1 | 7.07 t/s | 9.37 t/s | 5.25 s |
| Roman history, seed 123 | 6.80 t/s | 9.97 t/s | 4.88 s |
| Combined | **7.47 t/s** | **9.58 t/s** | |

On December 16, 2026, 285 decode steps took 38.13 seconds in 2.1 and 29.76 seconds in 2.2, a **28.1% throughput increase**. Process reads including startup and prompt processing fell 23.1%, from 116.82 to 89.83 GB. During generation, loads of target experts fell from 61,966 to 41,896. Peak model buffers in these runs went from 3,416 to 3,406 MiB. Neither version used the optional CPU cache. The 2.2 app measured 78.9 MiB of process footprint 2.5 seconds after a separate short reply.

Each prompt ran once per version in a fresh command-line process with the same settings. The order was 2.1 then 2.2 for Python, reversed for photosynthesis, then 2.1 first for history. Both binaries loaded the same shader library containing the original and updated entry points. All three pairs of outputs matched byte for byte. The speed calculation excludes the first token and prompt processing. Other apps stayed open. All six runs reached a macOS memory warning, and system-wide swap activity varied. The largest gains came on prompts where 2.1 had released its retained experts. Results will vary with memory pressure, context length and other disk activity. Measurements and output are in `build-native/speed22/` under `old{3,1,5}` and `new{3,1,5}`. Run `python3 build-native/speed22/compare.py` to check the output pairs and summarize the logs.

**Longer reply and combined result.** On the 25-horse puzzle, the first 256 generated tokens matched byte for byte. Each version used its own command-line executable and matching shaders with greedy decoding, with 2.2 running first. Neither run saw new system swap-outs. Speed rose from 9.63 to 10.18 t/s, a 5.7% gain. The 256-token cutoff was for measurement only. The test did not grade the proof. See `old-long` and `new-long` in the same folder.

Across all four prompts, 540 decode steps took 64.60 seconds in 2.1 and 54.81 seconds in 2.2. **Combined generation rose from 8.36 to 9.85 t/s, up 17.9%.** Process reads fell 16.5%, from 187.12 to 156.16 GB. These figures cover one paired run per prompt on this Mac.

### Earlier tests under memory pressure

**Memory Saver 1.8 under memory pressure.** The previous version dropped all retained expert weights when macOS first reported a warning. The updated engine keeps a smaller set while swap traffic is quiet. It also reuses intact Q8 draft weights in the existing scratch buffers. This saves reads while preserving the same target, draft model, sampling and 32,768-token limit.

| 96 output tokens per run | 1.7 decode | 1.8 decode | 1.8 prompt time |
| --- | ---: | ---: | ---: |
| Python CSV function, greedy | 6.24 t/s | 9.58 t/s | 5.88 s |
| Photosynthesis, seed 1 | 6.83 t/s | 9.27 t/s | 5.73 s |
| Roman history, seed 123 | 6.33 t/s | 9.02 t/s | 4.89 s |
| Combined | **6.45 t/s** | **9.28 t/s** | |

On December 15, 2026, 285 decode steps took 44.17 seconds in 1.7 and 30.70 seconds in 1.8. That gives a **43.9% throughput increase** for these runs. Process reads including startup and prompt processing fell from 143.21 to 92.54 GB. The three pairs of answers matched byte for byte. Each run started a fresh terminal process and excluded time through the first token from the decode rate. These short tests measure identical outputs on specific inputs only. Other tasks, sampling seeds and system loads can give different results.

A separate 256-token Python run sustained **9.40 tokens/s** after the first token and matched the shorter answer prefix. The timing and memory logs are under `shipping3`. After adding backwards-compatible Metal entry points for open windows, the old and new engines generated the same 40-token answer with the shared shader file.

All six comparison runs reached a macOS memory warning. Initial memory and swap activity varied as the other apps continued to run. The three updated runs showed zero new system swap-outs, used 3,416 MiB of model buffers, and used no additional reclaimable expert cache. The app separately measured a 77.8 MiB footprint 2.5 seconds after a short reply. Other test runs saw swap activity. Results are in `build-native/speed18/` under `base{3,1,5}` and `reuse{3,1,5}`, with timing logs, memory measurements and answer text.

**What limits further gains.** In these 1.8 runs the engine requested about 206 MB of expert data per decode step after accounting for reuse. At this rate 80 tokens/s would take 16.4 GB/s of useful reads, compared with about 3.0–3.4 GB/s in the local parallel read test. A faster engine would need to reduce transfers or generate more verified tokens per read.

[Magnitude's Qwen4 benchmark](https://magnitude.dev/benchmarks) reports 96 tokens/s using a 48 GB M4 Pro Mac mini, a 44 GB NVFP4 checkpoint, DFlash 2 and a 4K coding prompt. For a separate local comparison, Magnitude 0.3.33 recognized temporary APFS clones of this IQ3 checkpoint and its Engram table packaged as a split GGUF. At 32K context its planner estimated 12.5 tokens/s with a 6 GiB limit and 48.0 with an 18 GiB limit. Estimated memory use was 5.33 and 16.06 GB respectively. Neither estimate included a loaded DFlash drafter. These are planning estimates only. No Magnitude inference run was made under the current memory pressure. The temporary service and clones were removed. The planner reports are saved as `pred6.json` and `pred18.json` in the same results directory.

### Earlier tests under normal memory pressure

Memory Saver 1.2 measured **12.48 generated tokens/s**, up from **8.57** in 1.1 on three short prompts. The 45.6% improvement applies to the combined time after the first token. Both versions used the original IQ3 files, a 32,768-token context limit and the same sampling settings. Runs used the terminal binary that shares the app's inference loop. Each started a new process and generated 96 tokens. The other applications remained open.

| Prompt | Memory Saver 1.1 | 1.2 with reclaimable cache off | 1.2 default | Default prompt time |
| --- | ---: | ---: | ---: | ---: |
| Python CSV function, greedy | 8.35 t/s | 10.95 t/s | 11.84 t/s | 4.28 s |
| Photosynthesis, seed 1 | 9.02 t/s | 11.43 t/s | 12.73 t/s | 3.83 s |
| Roman history, seed 123 | 8.38 t/s | — | 12.92 t/s | 3.12 s |

The pooled result divides 285 decode steps by 33.24 seconds for 1.1 and 22.84 seconds for 1.2. Process disk reads including loading and prompt processing fell from 81.41 GiB to 50.58 GiB across the three runs. The two releases produced byte-identical text on all three prompts. The two cache-off runs also matched. These are small samples, and identical answers on these prompts cannot establish equal accuracy across all tasks. The history prompt was held out of tuning. Speeds vary with SSD contention, model routing, conversation length, and draft acceptance.

**80 tokens/s remains out of reach in these tests.** During decoding, generation requested about 99–120 MB of uncached expert slices per step including the prediction head. At that read volume, 80 tokens/s would require about 7.9–9.6 GB/s of useful reads before accounting for compute. The local parallel read test with the same slice sizes achieved roughly 3.0–3.4 GB/s. This explains the current bottleneck. A faster solution would have to cut read traffic further or reuse substantially more weights in memory.

### Running alongside other apps

In IQ3 Hybrid, the app releases the model weights after every reply, including on Stop. The remaining GPU buffers become reclaimable by macOS. The chat keeps token IDs so it can reconstruct past turns if macOS discards required GPU state. Losing temporary buffers alone no longer triggers a replay. Reopened chats and chats that lose their attention keys, recurrent state or other required data still replay their tokens. This can make the next response take longer, especially for long conversations. The app saves text and token IDs locally. It rebuilds the GPU cache on demand.

- **Use Reclaimable Cache** in the application menu is on at launch. It lets the CPU keep up to 1,148 MiB (1.12 GiB) of additional expert data during a reply. This uses real RAM. macOS may discard it between layers. Only the layer currently copying weights, at most about 29 MiB, needs this cache to be nonvolatile. Switching this off applies to the next message. The terminal equivalent is `--no-spare`.
- After the prompt, the engine estimates headroom from free and file-backed memory. It sets the extra cache budget from the excess over 3.5 GiB, caps it at 24 experts per layer, and backs off if headroom falls or swap-outs increase. It never regrows this cache within the reply. When context exceeds 8,192 positions or macOS reports elevated pressure, the extra cache is disabled. It is released in full at the end of the reply.
- The Metal cache holds retained weights in five independently releasable buffers. The buffers add four, four, three, one and four slots per layer. The other 64 temporary slots are shared. When shrinking, the engine copies only the higher-scoring weights from retiring buffers into lower-scoring slots it can keep. It then discards the retiring buffers. Every retained weight keeps the original gate, up and down bytes. Borrowed slots and the Q8 prediction head keep their addresses. If allocation fails while growing, the engine keeps the buffers already available. Reuse ends with the reply.
- The regular Metal pool holds up to 16 retained experts per layer and 64 shared slots. A warning or less than 5 GiB of estimated starting headroom limits it to 12 retained experts per layer through position 512, then 11 during a warning. Contexts above 8,192, 16,384 and 24,576 positions further cap retention at eight, four and zero respectively.
- The engine tracks the volume of new system swap-outs across batches, up to 256 MiB. A batch with no new swap-outs subtracts 4 MiB from this estimate. At 8, 48 and 192 MiB the cache shrinks to at most eight, four and zero retained experts per layer. After at least 16 quiet checks with at least 2,688 MiB of headroom and the estimate back at zero, the pool may regain four slots at a time, up to eight. Short bursts from another app no longer disable caching for the rest of the reply.
- Critical pressure or headroom below 2 GiB releases the regular retained slots. Persistent critical pressure or less than 5 GiB free on disk interrupts a turn and preserves earlier messages for retry. The process uses utility priority for disk reads. No macOS settings change.

| Earlier short-run measurement in 1.2 | Result |
| --- | ---: |
| App footprint 2.5 seconds after a reply in version 1.2 | 64.5 MiB |
| Terminal footprint 2.1 seconds after each of two replies | 44.0 MiB |
| Peak model buffers including mapped weights | 3,702 MiB |
| Maximum additional CPU cache budget during generation | 1,148 MiB |
| Largest sampled increase in system wired memory during the three default runs | 3.85 GiB |
| Highest sampled macOS pressure level, new swap-outs in those runs | Normal, zero |

The buffer count and extra cache budget are separate. Neither includes all macOS overhead. Process footprint can exclude file-backed Metal mappings and volatile pages. Wired-memory changes include other applications and can overlap these figures. The Mac was already using swap before testing. There is no guarantee of zero memory pressure, compression or swap under different workloads. The full 32K window has not been stress-tested.

### Qwen alongside Claude Code in VS Code

Open the solution folder in VS Code and start a fresh Claude Code conversation. **Claude handles ordinary requests**, including editing files and running tests with your usual permissions. Start a message with `/qwen` to ask the local model for help with that request. The next message goes back to Claude automatically. Mentioning Qwen in a sentence does not enable it. If a session predates the change, save your work and use **Developer: Reload Window** from the command palette (⇧⌘P). If prompted, review the permission for the specific Qwen tool.

| Try this in Claude Code | What it does |
| --- | --- |
| `Fix the failing tests and show the diff.` | Claude handles the work directly. |
| `/qwen status` | Checks the engine and model files without loading weights. |
| `/qwen What is 17 times 23? Reply with the number only.` | Runs a small native inference. Expect 391. |
| `/qwen Review the selected function and its callers for edge cases. Do not edit files.` | Claude selects relevant code and asks Qwen for a review. |
| `/qwen Investigate the failing test. Verify Qwen’s suggestion, apply the smallest correct fix and run the affected tests.` | Claude uses the solution’s usual permissions to check and apply changes. |

The [Claude Code MCP registration](https://code.claude.com/docs/en/mcp) named `qwen-local` is user-scoped, so the same command works across solutions. The [custom command](https://code.claude.com/docs/en/skills) is installed at `~/.claude/commands/qwen.md` from `mcp/qwen.md`. It calls `ask_local_qwen` or `local_qwen_status` in `mcp/qwen_native_mcp.py`. The previous HTTP connector remains at `mcp/qwen_local_mcp.py`. The native integration needs no running GUI or HTTP server.

The command has `disable-model-invocation: true`. Two [Claude Code hooks](https://code.claude.com/docs/en/hooks#userpromptexpansion) in `~/.claude/settings.json` also restrict direct calls to the Qwen tools. The first runs when you type the personal `/qwen` command. The second checks the session and prompt IDs before either Qwen tool runs. The guard in `mcp/claude_qwen_gate.py` stores only hashed IDs under `~/Library/Caches/Qwen4 Local/claude-commands/`. Neither hook matches Claude's ordinary read, edit or shell tools. This setting applies to the Claude Code connector. The standalone app, terminal and Codex remain independent.

Claude remains the main assistant. Its configured provider may receive prompts, code and Qwen's answers, and normal Claude usage applies. Qwen only sees the prompt and excerpts Claude passes to it. It cannot read or edit files by path, issue shell commands, browse the web or use the Mac app’s chat history. Explicitly request Think for extra reasoning. Input and output share 32,768 tokens per request. For large solutions ask Claude to review one component at a time. The bridge allows one native request across Claude and Codex at a time and releases the engine after each request.

Run the following in the project directory. The smoke test checks the installed hooks, command and registration. It uses VS Code’s bundled Claude Code in a temporary home with scripted Claude responses on loopback. It verifies that unsolicited tool calls are blocked before and after `/qwen`, that Qwen proposes a fix, and that Claude Code can edit a sample file on a normal turn. No cloud chat turn is needed for the test.

```bash
claude mcp get qwen-local
mcp/.venv/bin/python -I -B mcp/test_claude.py --installed
```

### Qwen alongside Codex in VS Code

The `qwen_native` MCP server is registered in the Mac account’s `~/.codex/config.toml`. The [Codex MCP guide](https://developers.openai.com/codex/mcp/) explains how the IDE and CLI share this setting. Claude Code has its own registration for the same native bridge.

1. Open the folder containing the entire solution in VS Code. Keep the normal permissions appropriate to that solution. There is no need to grant access to the whole Mac.
2. In an existing window, refresh the Codex extension from its MCP settings or use **⌘⇧P → Developer: Reload Window** after saving your work. Start a new Codex conversation.
3. Ask **“Call local_qwen_status and tell me whether my local Qwen model is installed.”** For a real test, ask **“Read the implementation and tests for this feature. Use ask_local_qwen for a second opinion, then independently verify the suggestion, edit the solution and run the relevant tests. Show the diff and any remaining failures.”**

Codex uses its existing workspace permissions to search, read, edit and test. The local tool only receives a question and any filename labels and excerpts Codex includes. Each request starts the native engine on demand, uses greedy decoding, and releases the weights on exit. One Codex inference runs at a time. You can request Think mode. Each request shares 32,768 tokens between input and output, so review a large solution in focused groups of files. Prompt text and model output are passed over standard input and output. No HTTP server, separate model API key or open Anees app is needed.

Qwen inference runs on this Mac. Codex still uses its configured provider, which can receive project context, tool arguments and results. Keep credentials out of prompts. This mode does not load or write the Mac app’s conversation history.

Run these checks from the Qwen project in a terminal where `codex` is on PATH. The smoke test uses a temporary home, a synthetic two-file solution, and a fresh Codex app-server process. It does not send a chat turn to a hosted model.

```bash
codex mcp get qwen_native
mcp/.venv/bin/python -I -B mcp/test_codex.py
```

To disconnect this integration, run `codex mcp remove qwen_native` and refresh the extension. The native app and Claude connector stay installed.

### Terminal

From the project directory, these commands open the app, start an interactive terminal session, or answer one prompt. Both use the same streaming engine.

```bash
open "Anees IQ3.app"
./qwen-native.sh
./qwen-native.sh --prompt "Explain how a hash table handles collisions."
```

To open a fresh window with Think selected and a prompt ready to edit, run the following command. Nothing is sent until you press **⌘ Return**. Command arguments can be visible in shell history, so enter confidential prompts in the app directly.

```bash
open -n "Anees IQ3.app" --args --think --prefill "Why do leap years skip some centuries?"
```

The terminal accepts `/paste` followed by text and a line containing `/end`. Use `/clear` to discard history, and `/exit` to release it. `--stdin` reads a single multiline prompt. The command line exposes testing controls via `--help`.

### Engine design

The native app and terminal share one Objective-C++ inference loop. The Mac work borrowed the idea of specializing every stage for one device and one checkpoint from the phone example. The Apple GPU executes the kernels. The phone's Hexagon code and on-chip memory layout do not transfer to an M4 Pro.

- The CPU reads the original input embedding rows and hashes two- and three-token Engram keys. Each token requests sixteen 72-byte rows through a read-only mapping of the PLE file. macOS can cache whole pages in RAM. The app avoids copying the full table and skips its unused file tail.
- Metal kernels combine expert routing, gate and up projections, SiLU, and weighted expert reduction in a fixed sequence. Dense projections reuse weights across up to eight consecutive inputs. The hyper-connection path maintains four residual streams.
- Each Gated DeltaNet layer keeps one recurrent state after the first input in a batch. It reconstructs the remaining accepted steps from the preceding batch's saved inputs, saving 60 MiB across 30 layers. Rejected predictions never enter the next state.
- The attention cache starts at 512 positions, grows to 2,048 and continues in 2,048-position increments, subject to the context limit. The indexer keeps a rolling 32-row buffer plus up to seven overflow rows for unpooled keys. Completed four-token blocks keep their original pooled keys. This saves about 176 MiB at 32,768 tokens with the prediction head enabled. Above 2,051 positions, the indexer picks 512 blocks of four and retains the unfinished tail.
- The cache prioritizes recently selected, high-ranking experts. It pins every hit for the whole batch. Batches of one to three tokens need at most 24 temporary slots, leaving 40 for one more cached expert per layer. Longer batches reclaim those slots. The CPU checks whether macOS has discarded any spare copies before using them and reloads missing slices from the original file.
- The SSD reads the gate and up matrices first. Metal begins their projections while the down matrices arrive in a separate buffer. The engine waits for all reads before using those matrices and joins the workers on errors.
- The Q8 prediction head uses the end of the final 24 shared slots. It reloads only missing experts after checking how far the target wrote into scratch across every intervening layer. Metal reads the weights through a slot map and still returns the results in router order. The head proposes from the first 65,536 token IDs. By default it skips a first guess if the top two draft logits differ by less than one. A gap of at least five allows a second guess. That guess needs its own gap of at least three. If fewer than eight of twelve submitted second guesses are accepted, the engine pauses these extensions for 32 eligible checks. The terminal option `--draft N` overrides adaptive depth for diagnostics, including the previous single-step behavior at `--draft 1`. The target still scores all 248,320 IDs. Only a target draw can emit answer text, and mismatches discard the speculative suffix. A forced end-of-thinking token takes the same verification and cache path as a natural one. While answering in Think mode, the engine masks reasoning markers and suppresses end-of-turn tokens until non-whitespace text begins. If fewer than one quarter of at least 24 submitted head guesses are accepted, the engine pauses those guesses for 32 passes. Eight-token matches in the existing text can propose up to seven following tokens, also verified by the target.
- The app uses the earlier chat sampling settings and a random seed. Normal chat uses temperature 0.7, top-k 20, top-p 0.8 and presence penalty 1.5. Thinking uses temperature 1.0, top-k 20 and top-p 0.95. Generation can vary between runs.

### Earlier quality comparison with llama.cpp

The reference reads the original IQ3 and PLE with the earlier private llama.cpp build, with no dense overlay. Each engine received the same token IDs from eight independent 512-token chunks of `eval-text.txt`. Perplexity scores the last 255 predictions per chunk. Top-token agreement checks all 511 predictions per chunk. Smaller perplexity values are preferable.

| Engine | Batch size inside the engine | Perplexity | Native top-token agreement |
| --- | ---: | ---: | ---: |
| IQ3 llama.cpp | 128 | 4.84469 | 3,853 / 4,088 |
| IQ3 llama.cpp | 8 | 4.79430 | 4,051 / 4,088 |
| Native IQ3 | 8 | 4.78617 | — |

The two reference runs also differ from each other. Using the same weights preserves their precision, though arithmetic order can change routing and token choices. This limited evaluation cannot guarantee equal accuracy on all tasks. It covers only short contexts. The separate edit and follow-up reached 2,256 tokens. The full 32K window has not been stress-tested.

### Historical speed with resident weights

These rates describe the previous high-memory build. See the Memory Saver results above for the current app.

One request at a time on the 24 GB M4 Pro, with a 32,768-token limit. The four short prompts used the same 256-output-token cap and greedy selection as the prior test. Each turn began from a fresh conversation. Rates exclude prompt processing and loading. The pooled rate divides total decode steps by total time after the first token.

| Test | Native, no proposals | Native, automatic proposals |
| --- | ---: | ---: |
| Photosynthesis | 55.69 | 57.12 |
| Python CSV code | 56.71 | 67.56 |
| Western Roman Empire | 56.27 | 55.07 |
| Kyoto itinerary | 55.98 | 56.91 |
| Pooled tokens/s | 56.16 | 58.79 |

The outputs matched byte for byte between these two native tests. With normal chat sampling and seed 1, the native engine also produced identical replies with proposals on and off. That second test measured 58.32 tokens/s with proposals and 55.61 without. Python generation measured 65.40 tokens/s with proposals. The GUI uses a fresh random seed per chat.

The earlier IQ3 llama.cpp run measured 43.49 tokens/s on these prompts, using a 4,096-token setting. These numbers are separate runs and include differences in software, context capacity, power state and memory pressure. They do not isolate one optimization. The open-ended tests measure speed and can stop partway through code.

The rename test generated the exact expected 2,929-character file at 128.56 tokens/s. Of the 918 visible output tokens, 790 were accepted proposals. The first turn spent 15.66 seconds loading and reading input, then 7.13 seconds generating. A follow-up retrieved both class names at 2,256 tokens. Most of the edited text came from the supplied code. The earlier llama.cpp preserve preset was faster on this particular edit at 180.55 tokens/s.

### Rebuild and reproduce

Building the app requires Apple developer tools, CMake, Python 3 and the matching model files. The first build downloads the pinned whisper.cpp source archive and checks its SHA-256. Later builds use the local archive. The build checks GGUF header hashes and sizes. It imports only the local GGUF header reader from `tools/make_ple_only.py`. The format codebooks in `native/iq-tables.metal` are adapted from ggml under the included MIT license. Only the optional reference checks need the earlier llama.cpp build.

```bash
./build-native.sh
"Anees IQ3.app/Contents/MacOS/Anees" --check-ui
"Anees IQ3.app/Contents/MacOS/Anees" --check-markdown
"Anees IQ3.app/Contents/MacOS/Anees" --check-chat
"Anees IQ3.app/Contents/MacOS/Anees" --check-history
"Anees IQ3.app/Contents/MacOS/Anees" --check-memory
"Anees IQ3.app/Contents/MacOS/Anees" --check-files
"Anees IQ3.app/Contents/MacOS/Anees" --check-web
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation -lcurl native/test-web-plan.mm -o build-native/test-web-plan
./build-native/test-web-plan
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation -lcurl native/test-web-fetch.mm -o build-native/test-web-fetch
./build-native/test-web-fetch
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation -lcurl -lxml2 -I"$(xcrun --show-sdk-path)/usr/include/libxml2" native/test-web-search.mm -o build-native/test-web-search
./build-native/test-web-search
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation native/test-history.mm -lsqlite3 -o build-native/test-history
./build-native/test-history
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation native/test-memory-store.mm -lsqlite3 -o build-native/test-memory-store
./build-native/test-memory-store
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation native/test-memory-request.mm -o build-native/test-memory-request
./build-native/test-memory-request
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -framework Foundation native/test-reply.mm -o build-native/test-reply
./build-native/test-reply
clang++ -std=c++17 -O2 -Wall -Wextra -fobjc-arc -Ibuild-native -framework Metal -framework Foundation native/test-context.mm -o build-native/test-context
./build-native/test-context
for test in ring gdn resume paged; do
    clang++ -std=c++17 -O3 -Wall -Wextra -fobjc-arc -Ibuild-native -framework Metal -framework Foundation "native/test-$test.mm" -o "build-native/test-$test"
    "./build-native/test-$test"
done
python3 native/test-memory.py
clang++ -std=c++17 -O3 -Wall -Wextra -fobjc-arc -Ibuild-native -framework Metal -framework Foundation native/test-experts.mm -o build-native/test-experts
./build-native/test-experts
```

The attachment check uses synthetic files in `native/fixtures/`, a private pasteboard, a disposable database and the actual local model. It verifies the video file handling controls, sends a pasted picture and three documents in one request, reopens the conversation and checks visual recall, cancellation and draft recovery. The test preview goes to `build-native/attachments-preview.png`. For a video check, attach `native/fixtures/clip.mp4` and ask “Which shapes appear in order, and what colors are they?” The red square precedes the blue circle.

With the speech models installed, `native/test-speech.sh` uses ffmpeg to assemble isolated test clips from the local sample files. It checks missing audio, silence, a tone, cancellation, transcription, a real Qwen answer based on the speech and the transcript controls. Normal use does not require ffmpeg.

The history tests use temporary local databases. The app test writes a real model reply in a separate process and checks recall after reopening, title search, switching, Markdown, reasoning, rename, deletion and conflicting edits. The standalone store test checks read/write validation, access permissions and stale records.

`--check-memory` uses disposable databases and preferences to check saving in chat, the off switch, local model recall after re-enabling memory, context limits and forgetting. The standalone memory tests check English and Arabic requests, keyword matching and synthetic vectors without loading the model.

The reply budget test runs simulated turns through the full conversation length and checks short contexts, explicit caps, switches and early stops. The context test compares the Metal sparse attention selector against a CPU reference through position 32,768. Neither loads model weights. The chat test runs the local model, changes the reasoning menu between replies and checks natural, automatic and manual transitions in the Mac app.

The ring test checks that growing the cache past 512 and 2,048 positions preserves data in every attention layer, including the draft layer. It compares the rolling and full raw key buffers on 2,787 synthetic text and image batches, including rollback and wraparound. The Gated DeltaNet test compares the output and first checkpoint with the original two-checkpoint implementation across 300 synthetic batches, including every possible accepted prefix of a batch of one to eight tokens. Both comparisons require bit-identical results.

The resume test discards temporary and persistent Metal buffers separately and checks when the chat must replay. The optional `./build-native/test-resume --model` compares target and draft scores with and without losing scratch buffers after a partial batch. The paged expert test checks both Metal projections against the original kernels. The expert staging test exercises retention and verifies the number of new expert loads through a series of cache sizes, including zero.

The Markdown test checks formatting across streamed pieces, code and table copy content, links, and disclosure controls. It saves test screenshots in `build-native/`. Passing an optional sample text file to `--check-markdown` also writes `reply-preview.png` and `reply-preview.rtf` there. Normal chat does not save these files.

The offline web checks exercise privacy routing, HTML extraction, token budgets, cancellation and citation restoration using fixtures. To test the network and local model together, run `"Anees IQ3.app/Contents/MacOS/Anees" --check-web-live`. It visits a public example page, researches solar panels, searches for Python releases and generates a reply. These tests do not open your chat database.

The expert test checks original GGUF bytes, borrowed slots, draft hits in a different order, partial overwrites, budget changes, a forced eviction of its own cache and worker errors. The short performance comparison used the prompts from `tools/m4/bench.py` in the following order in `build-native/prompts.txt`. Repeat with `--no-spare` to disable the extra cache.

```bash
./qwen-native.sh --greedy --tokens 96 --prompt "$(sed -n '3p' build-native/prompts.txt)"
./qwen-native.sh --seed 1 --tokens 96 --prompt "$(sed -n '1p' build-native/prompts.txt)"
./qwen-native.sh --seed 123 --tokens 96 --prompt "$(sed -n '5p' build-native/prompts.txt)"
```

The longer regression runs below read large amounts from the SSD and overwrite their own earlier benchmark responses.

```bash
python3 native/regression.py greedy
python3 native/regression.py sampled
python3 native/regression.py edit
```

The following checks are optional. Full evaluations do substantial SSD reads in streaming mode. The reference scripts run the older high-memory backend. For the quality comparison, generate the two reference files and the native predictions, then compare them.

```bash
native/baseline.sh
native/baseline.sh --batch8
./build-native/qwen --eval 8
python3 native/regression.py scores
```

The evaluation reports, token lists, and benchmark responses stay in `build-native/`. The standalone chat app does not log your messages to those files.

### Memory measurements

The macOS sampler in `native/measure.py` monitors the child and system counters. Give each run a fresh output path. The 1.2 comparison logs are in `build-native/speed/` under `release11-*`, `release12-*`, `nospare-*`, `gui.*` and `idle.log`. Run `python3 build-native/speed/summarize.py` to check saved outputs and recalculate rates. The previous streaming binary and its matching shaders are in `build-native/before-speed/`.

```bash
python3 native/measure.py --output build-native/measurement.json -- ./build-native/qwen --tokens 64 --seed 1 --prompt "Explain how plants turn sunlight into sugar."
```
