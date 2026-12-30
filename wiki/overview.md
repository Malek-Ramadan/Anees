# Meet Anees

## Who is Anees?

Anees (أنيس) is a personal AI assistant for macOS. You talk to Anees in a native Mac window. Both editions run Qwen4-35B-A3B, Muse Glimmer 1.5 30B or the smaller, faster Gemma 4 E4B locally. Click the model at the top left or press ⌘, to choose a model, its weights and how much to preload into RAM.

Ask a question, paste code, or attach a document. Choose Qwen4 for images or short videos. You can return to earlier conversations and explicitly save facts for other chats. Open **Help → Anees Wiki** for the documentation, even when the model is unavailable. The window title shows the current model, format and loading mode. You can leave the wiki open beside the chat. Closing the chat window closes the reader too.

## Application architecture

Anees has three main parts.

- The AppKit interface in `native/mac.mm` handles typing, files, web choices, menus and the transcript on the main thread.
- A serial background queue prepares the message and runs either the native Qwen4 engine or the built-in llama.cpp engine for Muse and Gemma. Both read local GGUF model files. The CPU handles tokenization and coordinates reads. Metal kernels run on the Apple GPU. Muse can also run layers on the CPU when GPU memory is limited.
- Local SQLite databases hold history and saved memories. A separate bundled wiki explains this build. Optional web retrieval gathers public evidence before local generation.

The Mac app calls either engine directly for local inference. Voice uses a shared SwiftUI sheet, a customizable global hotkey (default **⌃ Space**) registered while the Mac app is running, and the same serial inference queue. Its conversation is separate from the text chat and can use different temporary model settings. The Voice sheet closes on sleep or user-session changes. Offline inference needs no server or account. Voice also offers manually configured remote modes.

## What happens when I send a message?

Anees checks for a memory command first. For a normal message, it chooses inputs such as an attachment, documentation, web excerpts or relevant saved facts. The preview above Send shows the intended route. The app converts the prompt into tokens and checks how much of the 32,768-token context remains.

The engine processes the prompt in batches, then predicts and checks new tokens. The app joins text fragments, updates the answer on screen and saves checkpoints. When the turn finishes, it saves the accepted context. Hybrid releases active weights. RAM modes can keep them for the next reply in this chat. A memory warning during preparation or generation can cause Anees to release them when the request finishes. Restoring a saved chat can require processing its previous tokens again.

## Capabilities and limits

Anees can explain concepts, draft and translate text, analyze pasted code, summarize supported files, compare public sources and generate downloadable files (`PDF`, `DOCX`, `DOC`, `XLSX`, `XLS`, `PPTX`, `MD`, `CSV`, `HTML`, `RTF`, `TXT` and code or data formats) natively on this Mac with any of the models. Only Qwen4 accepts image and video attachments in chat. You control which material to share. Click Voice to open a separate local spoken conversation on the Mac. Voice can take typed or spoken prompts while watching the main display, use recent system speech, highlight controls, open apps and request approved cursor and keyboard actions in supported apps. Qwen and Gemma accept projected views and Muse uses OCR. A separate permission enables two Outlook commands until Stop. Ordinary chat has no live screen feed or general shell. A coding assistant calling a separate connector has its own permissions.

Generated answers can be wrong. The wiki describes the packaged build. It cannot tell you what another app is doing, which files changed after the build, or how much memory this Mac is using right now. For performance, use the status line and Activity Monitor. For implementation details, follow the source paths in the documentation.

## Privacy and offline use

Select Offline in the web menu to keep a conversation local. Model computation, chat history, saved memories, attachment extraction, local file generation, transcription and wiki lookup run on this Mac. Auto web can access the internet for some questions. Search web and Deep Research request public sources. Check the preview before sending. Opening an external link yourself can still contact a website.

Each app saves its choice of model and loading mode in local preferences. Selecting a model is local. Clicking Download or Resume download for Muse or Gemma contacts Hugging Face and its file hosting service, even in Offline mode. These requests disclose the selected file and your network address. They omit conversation content. Anees saves conversations on disk. Files in a message can leave extracted text or visual features in that conversation. Saved memories are separate and optional. The app uses owner-only database permissions and does not add its own database encryption. Other software running as your user may have access.

## Asking about Anees

Try “How do you work?”, “What is your model architecture?”, “Where do you store my chats?” or “يا أنيس، إزاي بتشتغل؟”. In Auto web or Offline, the preview shows **Anees Wiki** for recognized questions. Open a topic under the answer to read the local source.

To request the wiki directly, type `/wiki` followed by a topic, for example `/wiki SSD streaming`. This works even with Search web or Deep Research selected. Use a text-only message. An attachment takes its own local path. If a question is ambiguous, include the feature name. The app retrieves a few sections at a time, so a focused question gives a better result.
