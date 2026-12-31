# Files, images, video and web access

## Attach files and keep follow-ups local

Click Attach or press ⌘ O to choose up to four downloaded local files per message. All models accept text and supported documents dragged from Finder. Select Qwen4 before attaching images or videos or pasting screenshots. Click the × next to a filename to remove it. Ask a specific question or send the files alone for a description and summary.

The web menu disappears while files are attached. Anees processes those files locally and returns to the previous web setting afterward. Choose Offline for private follow-ups. History retains displayed names, text supplied as tokens, visual features and any transcript shown in the chat. It does not keep copies of the original files or soundtrack.

## Which documents and source files can Anees read?

- PDFKit extracts selectable text with page numbers from unlocked PDFs that allow copying, up to 1,000 pages. For scanned pages or diagrams, attach a screenshot with Qwen4.
- DOCX provides main document text, PPTX provides slide text and XLSX provides cell addresses and stored values. Anees skips embedded images, never runs macros and does not recalculate formulas. Cached spreadsheet values may be stale.
- Text, Markdown, CSV, JSON, HTML, subtitles, logs and many source code formats work as UTF-8 or UTF-16 with a byte order mark for UTF-16. Anees reads code as text.

Each document can be up to 32 MiB. Large or encrypted Office archives may fail additional checks.

## Generate and export files

Ask Anees in English or Arabic to create, generate, convert or export a file—for example “Generate a PDF of this tutorial”, “Make an Excel spreadsheet (.xlsx) of my monthly budget” or “اعملي ملف PDF”. Qwen4, Muse Glimmer and Gemma build real files natively on this Mac without running Python or external scripts.

Supported output formats include `PDF`, `DOCX`, `DOC`, `XLSX`, `XLS`, `PPTX`, `MD`, `CSV`, `TSV`, `HTML`, `RTF`, `TXT`, `JSON`, `XML`, `YAML`, `SVG` and other plain-text or source code extensions. Spreadsheets support multiple sheets (using `##` headings) and standard formulas in `XLSX`. Up to eight files can be generated in one reply. Each generated file appears as a card below the reply with **Save As…**, **Open**, **Reveal in Finder** and **Preview**. Direct **Open** is disabled for script and macOS launcher extensions; use **Save As…** or **Reveal in Finder** instead.

You can also export any finished reply manually at any time using **File → Export Reply…** (⇧⌘E) or the export button beside **Copy reply**. Generated files are stored locally under `~/Library/Application Support/Qwen4 Local/Exports/` with owner-only, non-executable permissions and can be recreated from saved chats.

## Why does an attachment say text excerpt?

Anees extracts up to 80,000 UTF-16 units per document. The text allowance for documents and speech transcripts is at most 3,072 tokens divided among all files in the message. Less space is available in a nearly full conversation. The app can keep the beginning and end of the extracted text while omitting the middle. A text excerpt label warns that material may be missing.

For a detailed answer about page 53, attach just that page or paste the relevant paragraphs. Sending one file at a time gives each file more room. If the app reports too little context, start a new chat.

## How does Anees see images and read screenshots?

Choose Qwen4 for images. In chat, Muse and Gemma accept text and documents only. Anees accepts images up to 96 MiB, 64 megapixels and 24,000 pixels per side. Common formats include JPEG, PNG, HEIC, HEIF, WebP, AVIF, TIFF, BMP and the first frame of a GIF. macOS Vision attempts local optical character recognition (OCR). Small text can be missed, and Anees can proceed if OCR times out.

Anees fits the image into a smaller frame while preserving proportions. The local Qwen4 Q8 vision encoder transforms image patches into features the language model can use. A still image uses at most 144 visual tokens. Crop to the important area or paste exact text for a more precise answer.

## How much of a video can Anees see?

Choose Qwen4 to use video frames and local transcription. Attach a self-contained MP4, M4V, MOV, 3GP or 3G2 movie with a video track macOS can decode. Anees samples up to four evenly spaced frames from clips shorter than five seconds and up to six from longer clips. Each frame has a timestamp. The app may miss quick actions, scene changes or text between frames. Trim to a short passage or attach a still image of the exact moment.

Each video frame uses up to 48 visual tokens. All images and frames together can use up to 4,096 visual tokens per chat, counted inside the 32,768-token context. Start a new chat to reset the visual allowance.

## How does local speech transcription work?

For an attached video in Qwen4, a temporary helper decodes one audio track, preferring the first enabled track. It converts the audio to 16 kHz mono, uses Silero to find speech and runs Whisper large-v3-turbo Q5 with automatic language detection. The helper processes blocks of up to 90 seconds and exits before Anees encodes the video frames.

Show transcript reveals the time-stamped words supplied to the model. Copy transcript copies that text. Timestamps are approximate. The model receives words and pictures, so it cannot directly judge music, pitch or tone of voice. A speech transcript excerpt means part of the recording was omitted. Try a shorter clip for a specific passage.

## Fix missing speech or vision models

A video can have no audio track, a silent track, or audio with no clear speech detected. Check the label beside the filename. For noisy recordings or overlapping speakers, try a clearer clip. If speech recognition fails, a reply may still use the sampled frames.

For a missing speech model, run `./download-speech.sh` from the project folder to verify or install the speech files, about 1.7 GB together. Video sound needs the two smaller ones, about 575 MB. For a missing image encoder, run `./download-vision.sh` for the 614 MB projector. Both scripts check file sizes and hashes and leave mismatched existing files unchanged. Missing files require a download. Normal chat startup does not download these models.

## Choose Auto web, Search web, Deep Research or Offline

Select a mode beside Think. The choice persists across chats in that build. Typing a message only prepares a preview.

- Auto web is the default. It recognizes some short English and Arabic requests for current facts, public software information, explicit searches and links.
- Search web requests a lookup for a short public topic and tries up to three result pages.
- Deep Research tries up to five result pages, favors different domains and asks Anees to compare evidence and dates.
- Offline skips automatic searches and link retrieval. Clicking a link or choosing to download Muse or Gemma weights can still access the internet.

Check the preview before sending. Hover to read truncated terms or links. An Anees Wiki preview means the app will use built-in documentation locally. In any web mode, type `/wiki` before a topic to request that path.

## What leaves my Mac during a web search?

Search on send displays the terms that Anees will send to DuckDuckGo. If the service fails or returns no usable results, Anees can try Yahoo News. The app requests selected result pages automatically. The search provider sees the search terms, and contacted sites can see your network address.

The query comes from the current message. The app excludes earlier chats, saved notes, files, model output and browser cookies from query construction. A brief query can still disclose sensitive information. Filters for private details, code and credentials can miss things. Choose Offline for sensitive work. Stop cancels ongoing work but cannot recall requests already sent.

## Read public links and troubleshoot blocked searches

Paste up to four public HTTPS links. Read on send means Anees will request those addresses directly. The reader checks public destinations and redirects, then extracts text from HTML, plain text, Markdown or JSON. It cannot sign in, run page scripts or extract a PDF from a URL. For a PDF, download it yourself and use Attach.

If you see Web blocked, use a single short public topic with no personal details, code or credentials. A text search request must fit within 180 characters, and the extracted query must fit within 12 terms and 100 characters. If a page times out or is too large, try a simpler public source.

## How are web excerpts and citations chosen?

Anees ranks passages by their relevance to the question. The extra context allowance is up to 420 tokens for certain brief Auto lookups, 680 for standard searches, 980 for ordinary direct reading and 1,650 for Deep Research. Full pages are discarded. The chat keeps the supplied excerpts as tokens and records source titles and links.

Follow a numbered citation to check the original source. Search snippet marks a preview used when the full page could not be read. The displayed date is the lookup date. Check the publication date and verify important claims yourself. A linked source can be incomplete, outdated or misinterpreted.

## Capture voice questions on this Mac

Voice mode records microphone audio after you grant permission. The recording is converted to 16 kHz mono PCM and transcribed locally by the speech helper. You can edit its text before sending in manual mode. Start conversation enables local hands-free turn-taking. Silero detects pauses and automatically submits final recognized speech. The worker stays open across turns. Use Dictate for manual review. Voice and movie transcription share the verified Whisper and Silero assets. The recording stays in memory.

## Share text from a screen in Voice

The Voice window picker and screenshot importer read text with local Vision OCR. Review and edit the OCR text before sending your question. Mac Qwen and Gemma can also analyze a bounded image through their installed projectors. Other Voice profiles receive only recognized text. Live desktop streams the main display locally. Start with keyboard accepts typed prompts without the mic. Start conversation also enables spoken prompts. Only submitted user text and final microphone turns can request desktop actions. Qwen and Gemma use up to two projected frames per live question and Muse uses OCR. System audio is separately enabled and contributes recent local transcript excerpts. Stop clears the shared buffers.
