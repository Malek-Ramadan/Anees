# Using Anees on a Mac

## Open Anees and start a chat

Open `Anees.app` or `Anees IQ3.app`. Keep the app beside the `models` folder. Both apps start with Qwen4-35B-A3B by default, using Q4_K_M and IQ3 respectively. Either app can also run Muse Glimmer 1.5 30B or Gemma 4 E4B locally. The apps share saved chats and memories. Neither needs a browser server.

Choose Offline for a private first test. Type “Explain how a solar panel works in three sentences” and press ⌘ Return. The first response can take a little longer while Anees loads the model. Ask a follow-up in the same chat to keep the context, or choose New chat to change topics.

## Choose quantization and loading in Model Settings

Between replies, click the model above the token counter or press ⌘, to open **Model Settings**. Choose **Qwen4-35B-A3B**, **Muse Glimmer 1.5 30B** or **Gemma 4 E4B**. Qwen4 offers Q4_K_M, IQ3 and IQ2. Muse offers Q4_K_M, IQ3_S and IQ2_XS. Gemma has one 4-bit format. Pick Gemma with Core in RAM for the fastest replies.

- **Hybrid** reads weights as needed and releases them after each reply. Start here if RAM is limited.
- **Core in RAM** preloads the main network. Qwen4 reads its Engram table from SSD. Muse reads its embeddings and output weights as needed. Gemma leaves its per-layer embedding table on SSD.
- **Full model in RAM** preloads all weights. Check the memory estimate for the selected model and format. Anees disables modes that exceed the installed RAM limit.

Click **Apply**. Each app remembers its own selection. Switching between Qwen4, Muse and Gemma starts a new chat because they use different tokenizers. Earlier chats stay in History. Changing just the quantization or loading mode keeps the current chat. **Cancel** leaves settings unchanged.

## Install Muse Glimmer 1.5 on a Mac

In **Model Settings** (⌘,), choose **Muse Glimmer 1.5 30B** and a quantization. If the file is missing, click **Download** to get it from Hugging Face. This requires internet access even if chat is set to Offline. Allow about 8.7 GB for IQ2_XS, 12.5 GB for IQ3_S or 16.9 GB for Q4_K_M, plus 5 GiB of free disk space. Install only the formats you plan to use.

You can close settings and keep chatting during a download. Reopen the same model and format to see progress. Click **Resume download** if a transfer stopped partway through. After file verification, choose a loading mode and click **Apply**. Muse reads text and documents. Use Qwen4 for images and videos, including speech in videos.

To install from Terminal, run `./download-muse.sh iq3` in the project folder. Substitute `q4` or `iq2` for the other formats. Each download saves a separate GGUF file in `models`.

## Install Gemma 4 E4B on a Mac

In **Model Settings** (⌘,), choose **Gemma 4 E4B** and click **Download**. This requires internet access even if chat is set to Offline. It installs three files totaling about 5.3 GB: the model, a vision projector for Voice and a draft head that speeds up replies. Leave another 5 GiB of disk space free.

You can close settings during the transfer and click **Resume download** if it stops. After verification, keep **Core in RAM** selected and click **Apply**. Voice and the desktop agent then open with Gemma too. You can pick another model in the Voice sheet.

To install from Terminal, run `./download-gemma.sh` in the project folder. In chat, Gemma reads text and documents. Use Qwen4 to attach images and videos.

## Keyboard shortcuts and chat controls

- ⌘ Return sends the message. Return alone adds a line break.
- Click Voice, choose any Live desktop options and click Start conversation. Speak and pause for a reply. With Live desktop, Start with keyboard opens a floating bar without enabling the mic. Try “Highlight Search”. Use Dictate if you want to edit before sending. End session returns to the text chat and preserves its draft.
- ⌘ O opens the attachment picker. ⌘ V pastes text, files or a screenshot into the editor.
- ⌘ N starts a new chat. ⇧⌘ H opens History.
- ⌘ C copies selected text. ⇧⌘ C copies the latest reply as Markdown. ⇧⌘ E exports the latest reply to PDF, DOCX, DOC, XLSX, XLS, PPTX, MD, HTML, RTF, CSV or TXT.
- Open Help → Anees Wiki to search by topic or phrase. Expand a chapter in the sidebar, or use the arrows to move between matches. Follow a topic link below a wiki answer to open the article directly.
- ⌘ Q quits the app. Save any unsent drafts elsewhere first.

While Anees works, Send becomes Stop. Some controls, including New chat and History, are unavailable until the request ends. To interrupt a request, click Stop and wait for Send to reappear.

## Think mode, reasoning budgets and Answer now

Select Think before the first model reply. Once a chat has model tokens, start a new chat to change that mode. With Think on, use the adjacent menu to adjust the reasoning limit between messages. Options are 256, 512, 1,024, 2,048, 4,096 or 8,192 tokens and Half available. The initial default is 2,048.

Reasoning and the answer share the remaining context. Anees reserves space for the answer and the model's control tokens. Qwen4 needs one token to close reasoning. Muse and Gemma use several tokens to switch to the answer. Click Answer now during reasoning to move to the answer early. Stop ends the request and can leave a partial reply.

## What does the token counter mean?

Each conversation can hold 32,768 tokens. A token can represent a word, part of a word or punctuation. The top counter includes earlier turns, instructions, model formatting, any extra material supplied to the model, reasoning and answers. The bottom counter tracks progress in the current phase. A maximum is an allowance. Anees can finish sooner.

If the message is too large, shorten it or send fewer attachments. Anees keeps older turns in context. Before the chat fills up, ask for a short summary and paste it into a new chat. If the context is already full, copy the important passages yourself.

## Read and copy a formatted reply

Anees displays Markdown as the answer arrives. Scroll up to read earlier messages and return to the bottom to follow new text. Expand Thinking… or Show reasoning to inspect the separate reasoning section when available.

Use Copy reply for rich text and plain text, or Edit → Copy Markdown for the underlying answer. Use the export button beside Copy reply or File → Export Reply… (⇧⌘ E) to save the reply as a formatted document or spreadsheet. When a reply includes generated files, use the card below the answer to Save As…, Open, Reveal in Finder or toggle a content preview. Web replies include a list of source URLs when copied. Copy code takes just the contents of one code block. If generation ended during reasoning and there is no final answer, Copy reasoning may appear instead. The renderer displays code as text and does not execute it.

## Why is the first reply or a follow-up slow?

Read the status line to see what Anees is doing. Loading weights into RAM shows the progress of a preload. A long first load can be interrupted with Stop. Restoring context means Anees is processing saved tokens again. This can happen after reopening a long chat or when macOS reclaims cached data. Web searches, video transcription and large prompts also add time before the first answer token.

For a quick comparison, try a short question in a new chat with Offline selected and Think off. The tokens per second figure measures generation after the first token. It excludes the initial wait. Wording can vary between runs because the app samples replies with a random seed.

## Cache settings and memory pressure

In Qwen4 Hybrid, the app menu offers Adaptive Memory Cache for Q4_K_M and Use Reclaimable Cache for IQ2 and IQ3. Both start enabled. Changes apply to the next message. These caches keep frequently used experts in memory to reduce disk reads. Muse and Gemma have no expert cache. The separate Memory menu controls personal facts. With Qwen4 4-bit Hybrid, hover over the status line after a reply to see the peak model buffer budget and how many reads the extra cache served.

Muse automatically runs layers on the CPU when GPU memory is limited. This can slow replies, especially with 4-bit weights. If a turn fails, close memory-intensive apps and resend the message. You can also choose a smaller installed Muse format in Model Settings and continue the same chat. A turn marked as excluded stays visible but the model cannot use it as context.

For a RAM mode, Model Settings warns if the current memory estimate is too low or macOS reports elevated pressure. You can still save the choice before closing other apps. Available memory can change after applying the setting. Close other apps or select Hybrid if a preload cannot start. If macOS reports critical memory pressure or Metal cannot allocate buffers, close other memory-intensive apps and retry. The engine also stops when it detects less than 5 GiB of free disk space. Free space before retrying that request.

## Troubleshoot missing models and launch errors

The app declares macOS 15.0 as its minimum version and requires a compatible Metal device. If the window opens but a request reports “Cannot open”, check the path in the message. Moving just the app can separate it from its model files. Put the app back beside `models` and check that the relevant files are fully downloaded.

**Apply** is unavailable for missing or invalid files. Muse needs the GGUF file for the selected format. Gemma needs its model, projector and draft head. Qwen4 Q4_K_M expects three matching GGUF shards. Qwen4 IQ2 and IQ3 each have a separate core and share one Engram file. All three Qwen4 formats use the same Q8 prediction head. If a Qwen4 format was missing at build time, install it and rebuild the app. “Incompatible file” or “Unexpected GGUF header” suggests a size or metadata mismatch. Renaming an unrelated model cannot make it compatible.
