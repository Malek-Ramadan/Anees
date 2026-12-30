# Inside the Anees inference engine

## How Anees works

Anees is a native macOS chat app. Its AppKit interface sends your question to an Objective-C++ engine running on your Mac. The selected model predicts tokens one at a time. Qwen4-35B-A3B routes work to a subset of experts. Muse Glimmer 1.5 30B and Gemma 4 E4B run dense networks through llama.cpp. The CPU reads local weights and can run some or all Muse layers. The Apple GPU runs Metal kernels. The app streams the answer back to the window. The default Hybrid mode releases active weights after the reply. Inference works offline. Web retrieval is a separate feature.

## Muse Glimmer 1.5 architecture and loading

Anees runs Muse Glimmer 1.5 30B locally through llama.cpp and Metal. Its 52 dense transformer blocks use attention and feed-forward layers. Choose Q4_K_M (4-bit), IQ3_S (3-bit) or IQ2_XS (2-bit). Each format has a separate GGUF file.

Hybrid maps the file and releases weights and context buffers after the reply. The next turn replays accepted tokens. Core in RAM preloads the 52 blocks while mapping token embeddings, final normalization and output weights. Full model in RAM preloads all weights. Both preload modes keep weights for follow-ups. Muse reads text and documents. It has no Qwen expert cache, Engram table or draft head.

## How Muse shares work between the GPU and CPU

Metal can hold mapped weights in memory even in Hybrid. When loading Muse, Anees subtracts current Metal allocations and a 2.3 GiB allowance for caches, temporary buffers and other GPU work from the recommended working set. It estimates how many layers fit from the selected GGUF file. The CPU runs any layers that do not fit using the Mac’s performance cores, keeping large CPU offloads file-backed while allowing ARM repacking when only a few layers spill to CPU. The model and quantization stay the same.

Muse keeps a 32,768-token context with a Q8_0 KV cache and Flash Attention. Its 13 global attention layers cache the full context. The other 39 use a 2,048-token sliding window with extra cache space for processing batches of up to 256 tokens. During generation, Muse also checks for recent n-gram matches in the conversation to verify multiple repeated tokens in one batch and rolls back any mismatched suffix. See `MuseSession::resume` and `MuseSession::generate` in `native/muse.h`.

## Gemma 4 E4B architecture and loading

Gemma 4 E4B is the smallest and quickest model in Anees. Its 42 dense transformer layers run through llama.cpp on Metal, using Google’s quantization-aware training (QAT) weights in a 4-bit GGUF. Eighteen layers share key and value caches with earlier layers. The others use global attention or a 512-token sliding window. A chat has the usual 32,768-token context.

About 1.6 GB of the 4.2 GB file is a table of per-layer token embeddings. Only the rows for current tokens are needed. **Core in RAM** preloads everything else and leaves that table on SSD, which suits most Macs. **Full model in RAM** preloads the table too. **Hybrid** maps the file and releases it after each text reply.

Gemma reads text and documents in chat. In Mac Voice it also uses a separate vision projector for screens and screenshots. There is one Gemma format. See `native/gemma.h`.

## How Gemma reads and writes tokens quickly

- Reading. Gemma processes prompts in batches of 512 tokens on the GPU with Flash Attention. A follow-up reuses the cached conversation. Voice also reuses the longest matching start of the previous prompt, such as fixed desktop instructions.
- Writing. A small multi-token prediction (MTP) draft head proposes up to five tokens while it is confident. Anees also looks for repeated phrases in the conversation. The main model checks all proposals in one pass and keeps those that match its own sampled choice, so drafting does not change the answer’s distribution.
- Screens. A visual token covers 48 × 48 pixels. Voice uses about 280 visual tokens per view, or 560 when a step needs fine detail, and reuses features of an unchanged frame.

Speed varies with the text, since predictable replies such as code or JSON accept more proposals. If the draft head is missing, reinstall Gemma. See `GemmaSession` in `native/gemma.h`.

## Qwen4 model architecture

The main Qwen4-35B-A3B network has 40 layers arranged in ten groups of four. In each group, three Gated DeltaNet layers update a running numerical summary of the sequence. The fourth layer uses attention to look back at specific positions. That gives 30 recurrent layers and 10 attention layers. Each layer’s mixture-of-experts network uses eight of 256 routed experts plus one shared expert per token.

Four parallel streams of 2,048 values carry information from layer to layer. Learned gates mix these streams before each operation and distribute the result back into them. The final projection produces a score for each of 248,320 token IDs. A separate prediction head can accelerate decoding. See `Engine::forward` and `Engine::block` in `native/engine.h`, and the mixing operations in `native/ops.metal`.

## Mixture of experts and routing

A Qwen4 expert is a small neural network within a layer. For every input token, the router scores 256 experts and selects the eight highest scores. It normalizes those eight scores into weights. A shared expert also contributes through its own gate. Each expert projects 2,048 input values into a 512-value intermediate representation and projects the gated result back to 2,048 values. Anees combines the nine results before processing the next layer.

An expert can be selected even when its weights are absent from RAM. The cache determines which bytes must be read from storage. The router determines which experts run. Hybrid checks expert IDs on the CPU. For preloaded weights, `moe_top8_direct` in `native/moe.metal` guards the indices on the GPU and flags invalid routes so the engine can reject the batch before sampling.

## Q4_K_M and IQ3 quantization

Quantization stores weights in compact blocks to reduce storage and memory traffic. Either Mac app can run Qwen4-35B-A3B with any of three formats installed and included at build time.

- **Q4_K_M** reads three GGUF files. The first holds tokenizer data and metadata. The other two contain the weights, with all routed expert matrices in Q4_K format.
- **IQ3** uses a smaller core and a separate Engram file. Expert gate and up projections use IQ3_XXS. Down projections use IQ3_S.
- **IQ2** uses the smallest core, mixing IQ2_XS and IQ3_XXS expert weights.

All three keep Q8_0 and BF16 weights for dense operations. Answers can differ between quantizations. See `native/layout.py`, `native/moe-q4.metal`, `native/moe.metal` and `native/iq-tables.metal`.

## IQ2 and mixed 2-bit quantization

In **Model Settings** (⌘,), choose **Qwen4-35B-A3B** and **IQ2 · 2-bit**, choose a loading mode and click **Apply**. Start with Hybrid on a 24 GiB Mac. Core in RAM uses about 13.5 GiB for weights including the prediction head. Full model in RAM needs at least 29 GiB installed.

Across 40 layers, IQ2 uses IQ2_XS for the 80 expert gate and up tensors and IQ3_XXS for the 40 down tensors. Dense weights retain their original precision. This reduces the bytes read per expert and can change the answers. IQ2 shares the Engram file and Q8 prediction head with IQ3. See `make-iq2.sh` and the streaming and direct Metal kernels in `native/moe-iq2.metal`.

## CPU, GPU and Metal

The CPU prepares each batch, reads token embeddings and samples output tokens. In Qwen4 Hybrid it also schedules expert reads. Muse uses llama.cpp with embedded Metal shaders. The Apple GPU runs the matrix operations, attention, recurrent updates and expert routing through Metal. Shared buffers let both processors access data.

`build-native.sh` combines the Metal sources into `qwen.metal`. At runtime, `Device` in `native/runtime.h` compiles that resource, creates a compute pipeline for each kernel, caches hot pipeline handles and resolves per-layer weight views once at load. During decoding, coalesced multi-row dense kernels in `native/ops.metal` reuse activations across output rows and weights across up to eight positions, while batched shared-expert kernels in `native/moe.metal` read Q8 shared expert weights once across up to eight tokens. During prompt prefill of 32 or more tokens, `simdgroup_float8x8` SGEMM kernels (`q8_sgemm`, `bf_sgemm`, `moe_router_sgemm`, `moe_shared_*_sgemm`, and multi-token `moe_span_*` expert spans across Q4_K, IQ3 and IQ2) process 64-token dense tiles and up to 32-token expert spans on Apple GPU matrix units. The Mac app calls this engine directly in its own process. It needs no local inference server. The command-line programs share the same engine through `native/chat.h`.

## SSD streaming and loading weights

Qwen4 can run a checkpoint larger than available RAM because each step uses only part of the model. Muse uses every dense block on each step and can require substantial memory even with file mapping. `native/layout.py` validates local model sizes and header digests and generates tensor offsets. In Hybrid, Anees maps model files read-only and exposes dense ranges to Metal without another full copy. It fetches selected expert weights into smaller buffers.

On the default path, `ExpertCache::Work` in `native/experts.h` runs the shared expert and cache-hit routed experts on Metal while worker threads fetch missing gate, up and down slices in ascending expert order from storage. As soon as gate and up reads finish, Metal starts their projections asynchronously while down reads complete. `Weights::load` also advises macOS with `MADV_WILLNEED` on mapped Hybrid dense-weight ranges to reduce cold page-fault stalls. For prompts longer than eight tokens, `Engine::prefill` and `ExpertCache::prefillLayer` process one layer at a time across adaptive chunks of up to 2,048 tokens (stepping down to 1,024, 512 or 128 under lower headroom or memory pressure), reading each active expert at most once per chunk via coalesced sequential SSD reads double-buffered across the scratch pool while overlapping Metal SGEMM execution and promoting hot experts into retained slots. Reused experts skip disk reads. A slow drive, many cache misses or other apps using storage can add noticeable latency.

## How much memory does preloading require?

Qwen4 Core includes the prediction head and Full adds the 10.7 GiB Engram table. Muse Core includes all transformer blocks and Full adds the remaining tensors. Gemma Core includes everything except the per-layer embedding table. These sizes cover preloaded weights only.

| Format | Core in RAM | Full model in RAM |
| --- | --- | --- |
| Qwen4 IQ2 | 13.5 GiB | 24.2 GiB |
| Qwen4 IQ3 | 15.8 GiB | 26.6 GiB |
| Qwen4 Q4_K_M | 20.8 GiB | 31.5 GiB |
| Muse IQ2_XS | 6.8 GiB | 8.1 GiB |
| Muse IQ3_S | 10.1 GiB | 11.7 GiB |
| Muse Q4_K_M | 14.0 GiB | 15.8 GiB |
| Gemma QAT Q4_K_XL | 2.4 GiB | 3.9 GiB |

## Available memory and preload safety checks

Qwen4 IQ2 Core in RAM needs about 15.5 GiB available before loading. Anees requires an extra 4 GiB of installed memory and checks for normal pressure and at least 2 GiB beyond the weights in free and file-backed pages before loading. Context, attachments and other apps also use RAM. While loading, Anees stops if pressure rises or estimated headroom falls below 1 GiB. After loading it checks for normal pressure and at least 512 MiB of headroom between target batches.

For Qwen4, `Mapping::preload` reads selected ranges into memory in chunks of up to 16 MiB. Metal uses those same pages to address all experts directly. The CPU and GPU share unified memory. There is no separate VRAM allocation slider. macOS can page memory out. If the load would exceed the limits, close other apps or select Hybrid.

## Engram and token patterns

Qwen4’s Engram is a read-only table of learned patterns in the model. For each token, the CPU combines its ID with up to two previous IDs. It looks up eight rows for two-token patterns and eight for three-token patterns. Each row occupies 72 bytes in IQ4_NL format. When file-backed, Anees overlaps those page faults with Layer 0 on Metal before gating and combining the features at Layer 1.

The table stays fixed when you chat. User facts saved through Memory live separately in SQLite. Clearing saved facts leaves the model weights unchanged. See `Engram::rows` in `native/runtime.h` and `Engine::engram` in `native/engine.h`.

## Tokenizer and prompt processing

Tokens are pieces of text. A single token can represent a word, punctuation, whitespace or part of a character. The Qwen4 byte-pair encoder in `native/tokenizer.h` loads the vocabulary and merge rules from GGUF metadata. It splits text into chunks and merges smaller byte sequences according to the model’s rules, keeping user text separate from special control tokens (including turn, reasoning and `<tool_call>` delimiters). The chat template adds role boundaries and control tokens. On the Mac, a new conversation also gets a short identity message. A self-question can include matching wiki sections as additional context.

Muse and Gemma use their GGUF vocabularies through llama.cpp, with literal control markers escaped. In `native/muse.h`, Anees escapes literal control markers and formats messages with the Muse recipient headers. Before the first reply token, Qwen4 prefills prompts longer than eight tokens layer by layer in adaptive chunks of up to 2,048 tokens (using 64-token SGEMM dense, single-pass Gated DeltaNet and dense attention tiles for chunks of 32 or more tokens with zero recurrent replay via `gdn_step_prefill`, grouping routed MoE tokens into up to 32-token SGEMM spans per expert and batching draft-head KV catch-up), while short prompts of up to eight tokens use the single-pass path and Muse processes up to 256 tokens per batch. This step is called prefill. Long documents and restored conversations can make prefill take longer. During output, `native/mac.mm` joins partial UTF-8 bytes before displaying text in the chat.

## Context window and reply length

Each Mac chat has a 32,768-token context window. The total includes accepted conversation tokens, the formatted new prompt, additional context such as attachment features, reasoning and the answer. For example, if the conversation and prepared prompt occupy 30,000 tokens, at most 2,768 tokens remain for this reply.

`ReplyBudget::capacity` in `native/reply.h` checks the actual formatted token count. If the prompt fills the window, Anees asks you to shorten it or start a new chat. To continue a long conversation, summarize the essential details while room remains and put that summary in a new chat. Older chats remain available in History.

## Attention and the KV cache

Qwen4 attention uses 16 query heads sharing two sets of keys and values. The key-value cache, or KV cache, keeps those vectors for earlier positions. Up to 2,051 positions, attention can use the whole prefix. For longer prefixes, an indexer scores groups of four tokens. Attention uses 512 selected groups plus any unfinished group at the end. The selected positions can change with each query.

The KV cache begins with room for 512 positions in the Mac app and grows to 2,048, then in 2,048-position steps. Stateless Qwen4 voice and desktop-agent turns can also snapshot and restore the KV, Gated DeltaNet and Engram history of their static system prompt via `Session::PrefixSnapshot` in `native/chat.h` so consecutive steps only prefill the new screen and user tokens. The attention selection limit and the total chat capacity serve different purposes. See `native/attention.metal`, `native/qsa.metal` and `Engine::reserve` in `native/engine.h`.

## Adaptive Memory Cache and RAM usage

Qwen4 Hybrid keeps up to 16 frequently selected experts per layer in base Metal banks. With adaptive caching enabled, up to 112 additional slots per layer (128 total across the ten banks) live in per-layer Metal banks populated upfront during prefill and kept non-volatile during active turns so macOS does not discard hot experts mid-reply, plus a dedicated Q8 draft-head cache of up to 64 slots for Q4_K_M or 128 slots for IQ2 and IQ3. Keep-warm sessions mark those extended banks and the draft cache volatile while idle between turns so macOS can reclaim them cleanly.

Combined model buffers target 5 GB and can grow up to a 7.6 GB ceiling when headroom is ample while reserving at least 3 GiB of free and file-backed headroom for macOS. Longer contexts, memory warnings, swap activity or OS purges step the cache down cleanly by one bank tier with cooldown instead of oscillating; if trimmed back to 16 Metal slots, Q4_K_M and IQ2/IQ3 can still fall back to their discardable CPU cache. Turning off the optional cache (`--no-spare`) caps Hybrid to the base Metal banks and can increase SSD reads. These controls leave saved memories alone. See `native/reclaim.h` and `native/experts.h`.

## Memory pressure and low disk space

The Qwen4 engine samples macOS memory pressure, available pages and changes in system-wide swap activity. Under pressure, it can release optional copies and reduce the number of retained experts. A warning can slow replies because the engine has to read more weights from disk.

The checks in `native/runtime.h` can stop generation if critical pressure persists or less than 5 GiB remains on the working volume. Free disk space or close memory-heavy apps and retry the message. On a failed turn both engines discard uncommitted tokens and release active weights. Qwen4 also rolls back new visual inputs.

## Speculative decoding and the Q8 draft head

With Qwen4, Anees can test several possible next tokens in one pass. If the last eight tokens match an earlier sequence (or six tokens in Hybrid with at least 32 retained expert slots per layer, and six or four tokens when preloaded in RAM), the engine can propose following tokens from that sequence. Otherwise, the separate Q8 multi-token prediction head proposes up to two tokens by default in Hybrid, scaling adaptively up to three or four confident tokens when the Hybrid expert cache holds at least 32 or 48 slots per layer (and up to four when preloaded in RAM), fusing deferred KV catch-up with the next proposal in a single batched pass. It normally searches the first 65,536 vocabulary entries and backs off when its predictions perform poorly.

The main Qwen4 network scores the full vocabulary. Each proposal survives only if it matches the main model’s choice. At a mismatch, the engine discards the remaining proposals and uses the main model’s choice. See `Session::generate` in `native/chat.h` and `Engine::draft` in `native/engine.h`.

## Why answers vary and how Think works

The app normally starts a session with a random seed. For standard Qwen4 replies, the sampler uses top-k 20, top-p 0.8, temperature 0.7 and a presence penalty of 1.5 for distinct tokens in the last 64 positions. Qwen4 Think mode uses top-k 20, top-p 0.95 and temperature 1.0. Muse and Gemma use top-k 64, top-p 0.95 and temperature 1.0 with either setting. Sampling can produce different replies to the same question.

With **Think** enabled, the default reasoning allowance is 2,048 tokens. Anees reserves space to close reasoning and at least as much room for the answer as for reasoning. Qwen4 uses one closing token. Muse uses a message boundary and the assistant’s answer header. Gemma closes its thought channel. **Answer now** ends reasoning early. In low-latency Voice sessions, `Options::forbidThinking` hard-masks Qwen4’s reasoning delimiter tokens so replies start directly without hidden thinking steps. See `Sampler` in `native/chat.h` and `ReplyBudget` in `native/reply.h`.

## Idle memory and restoring a chat

After a Qwen4 reply, `Engine::rest` in `native/engine.h` marks conversation buffers as reclaimable. Ordinary Hybrid text chats also release the active weights, while active Mac Voice sessions and the native `--serve` API opt into `Options::keepWarm` so Hybrid weights, tokenizer metadata, adaptive expert cache and conversation KV state stay ready between turns and are released when Voice closes, the server stops or models change. In `--serve` mode, `Session::completeTokens` in `native/chat.h` also supports per-request sampling overrides and stop callbacks, reusing the live KV and Gated DeltaNet state whenever a new request extends the exact accepted token prefix. Core and Full keep preloaded weights for follow-ups in the same chat. Changing model settings or chats, stopping generation or quitting releases them. A macOS memory warning can unload idle weights or interrupt preloaded generation. If macOS keeps the required state, the next message can reuse it. If macOS discards key state, Anees processes the accepted tokens again to restore it. Losing a temporary buffer that is always overwritten does not require a replay.

Reopening a saved chat starts a fresh session. The app can show the stored conversation immediately and rebuild the model state when you send a follow-up. That is why the first reply after reopening a long chat can take longer.

## Measuring speed and quality

The tokens-per-second figure measures decoding. Qwen4 starts timing after the first token. Muse counts the whole reply including any recipient transition. It excludes startup and prompt processing. To compare builds, run the same prompt with the same settings and repeat in reverse order. For example, run `./qwen-4bit.sh --seed 1 --tokens 64 --prompt 'Explain why ice floats.'` and repeat with `./qwen-native.sh`. The limit deliberately stops long replies. Storage activity, memory pressure and the generated text can all change the result.

`native/eval.h` measures how much probability the model assigns to known continuations. A lower perplexity on one sample supports a conclusion about that sample only. The project guides `QWEN4-4BIT.md` and `QWEN4-NATIVE.md` record earlier measurements on a 24 GB M4 Pro.
