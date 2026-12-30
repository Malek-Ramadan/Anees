# Chat history and saved memories

## What does Anees remember between chats?

An open chat gives Anees the accepted turns from that conversation. History lets you reopen earlier conversations one at a time. Saved memories are facts you explicitly ask Anees to use across chats. The wiki works even if you disable memory, and its topic links are saved with the chat. Starting a new chat clears the current model context, but matching saved facts can still appear in later local replies.

For a fresh start without recalled facts, turn off Enable Memory and choose New chat. Offline controls web access independently. Both Mac builds and both language models share the same history and saved facts. Saving a chat or a fact leaves the model weights unchanged.

## Save a fact or choose a category

With Memory On, type “Remember that my favorite tea is jasmine.” Look for Save to memory on send, then press ⌘ Return. Anees saves the fact under General and displays a confirmation. Recognized save requests run locally, skipping both generation and web search. Remove attachments first. Arabic commands such as “افتكر إن لوني المفضل أزرق” also work.

Send “Remember this” to review your previous text prompt before saving. You can edit the fact and choose a category. To enter a fact directly, choose Memory → Remember… and fill in the form. Choose a specific category if you might want to clear those facts separately later.

## How does memory recall find relevant facts?

Try asking “What is my favorite tea?” in a new local chat. The status line shows Used saved memories when Anees supplies matching notes to the model. The Mac app compares keywords in the current question with the text of saved facts, ignoring case, diacritics and some common words. More matches rank higher. Newer facts win ties. Reusing a specific keyword helps when a synonym misses.

Anees can add up to five matches within a shared 512-token allowance. It skips recall when fewer than 1,024 tokens would remain for the reply. Web lookups, wiki answers and attachment messages skip new memory retrieval. The app keeps saved notes out of search queries.

## Pause memory or forget saved facts

Open Memory On or Memory Off at the top of the window, or use the Memory menu. Uncheck Enable Memory to pause both saving and recall across both Mac builds. This preference persists after quitting. Re-enable it to use existing notes again.

Forget Category… removes all facts in one category. Forget All Memories… clears the entire saved memory store. Both require confirmation and work even with memory disabled. Forgetting cannot remove text already present in saved chats or their model context. Delete affected conversations separately through History. Deleting a chat by itself leaves saved memories intact.

## Find, rename or delete a chat

Open History with ⇧⌘ H. Anees lists recently updated chats first and searches titles as you type. The title starts with the first prompt. Try a word from that prompt if a search for something said later returns no results.

Click a row to reopen it. Return in the search field opens the first match. Down Arrow moves to the list, where Return or Space opens the selected chat. Right Arrow or the ellipsis button opens Rename… and Delete…. Confirming Delete removes the chat from the shared history on this Mac. There is no undo in the app.

## What gets restored after quitting?

A normal launch restores that app’s model and loading preferences and its last selected conversation. Switching quantization or loading mode preserves the open chat. Switching between Qwen4, Muse and Gemma starts a fresh conversation. You can reopen the earlier one in History. A blank selection or a launch with `--think` or `--prefill` starts with a fresh editor. Unsent text and pending attachments stay with their chat while you switch conversations in the same window. They disappear on quit.

## Which model reopens a saved conversation?

History restores the original model family because Qwen4, Muse and Gemma use different token IDs. Existing chats without a Muse or Gemma marker open with Qwen4. A family change through History selects Hybrid with the edition’s Qwen4 default or the saved Muse format. If that Muse file is missing, Anees looks for another installed Muse format. Gemma chats reopen with Gemma in Core in RAM if it fits. Older app versions cannot open records from models they do not support.

History loads summaries first. Opening a conversation restores messages, Markdown, reasoning, notices, Think mode and its last budget. The next request rebuilds the model state from the committed token IDs and any saved visual features. Transcripts, source details and generated file cards remain available when saved with the chat; saved exports are recreated on demand without embedding large binary files in SQLite. Reopening a chat does not repeat the original web lookup.

## Interrupted replies, autosave and conflicting edits

Anees saves a checkpoint when a model turn begins and periodically as output arrives, about every 15 seconds during continuous generation. An unexpected exit can lose recent text. If a notice says a partial turn was excluded from context, you can still read it, but the next reply continues from the last committed tokens. Paste any missing information you want to keep.

If two windows edit the same conversation, a revision check prevents a stale save from overwriting the newer version. Anees may save your work as a separate copy. For a save error, keep the window open, check available disk space and hover over the status line for details before quitting.

## Where are chats and memories stored? Are they encrypted?

Both Mac builds keep SQLite files in `~/Library/Application Support/Qwen4 Local/`. The original folder name preserves access to data from before the rename. `history.sqlite3` contains saved chats, including content the model received from files, websites and recalled notes. `memories.sqlite3` holds saved facts, categories and timestamps. Generated files are materialized under `Exports/` inside that folder with owner-only, non-executable permissions. These files are separate from the model downloads.

The app checks ownership, sets owner-only file and directory permissions and enables SQLite secure deletion. It adds no separate database encryption. Anyone with access through your account or a backup may still see the data. Clearing a database entry cannot erase independent copies.

## Do older saved facts change over time?

When a write brings the memory store above 500 rows, Anees tries to combine older facts in batches of up to eight from the same category. It removes duplicate lines and shortens longer facts to extracts. Details may be lost. The newest 400 rows usually stay intact, but sparse categories can require a wider search. The count can remain above 500 if there are too few facts in each category to combine.

Keep each fact short and self-contained. For an exact quotation or a long document, keep the original and attach the relevant section when needed.

## Where Voice conversations go

Mac Voice mode keeps its own temporary conversation and accepted context in memory. Ending the session clears both. Voice does not write to the shared text history or saved-memory store, and the text chat draft remains available when Voice closes.
