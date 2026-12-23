# Qwen4 on this 24 GB M4 Pro

Run `./qwen-m4.sh` from this directory for interactive chat. Use `/exit` to quit.
Only keep one model active. The existing server on port 8080 can compete for memory if a client starts using it.
The first load can take longer than later runs, especially with other apps open.

| Command | When to use it | Context |
| --- | --- | ---: |
| `./qwen-m4.sh chat short` | Default for short English answers, two draft tokens | 2,048 |
| `./qwen-m4.sh chat code` | Writing new code, three draft tokens | 2,048 |
| `./qwen-m4.sh chat preserve` | Edits with long unchanged passages, using the original IQ3 weights | 4,096 |
| `./qwen-m4.sh chat edit` | Same edit strategy with lower memory use and lower precision | 4,096 |
| `./qwen-m4.sh chat dense` | Lower memory use, no draft model | 4,096 |
| `./qwen-m4.sh chat mtp` | Full draft vocabulary for multilingual work | 4,096 |
| `./qwen-m4.sh chat base` | Original IQ3 weights, no drafting | 4,096 |

Pass one quoted prompt after the preset for a single response. The one-shot default is 512 tokens. Set `TOKENS` to change it. Context includes both input and output. Set `CTX` to increase it when needed. Longer contexts consume more memory and can be slower.

```bash
./qwen-m4.sh chat code "Write a Python function that parses a CSV file of transactions, groups them by month, and returns the total per category. Explain each step."
CTX=4096 TOKENS=900 ./qwen-m4.sh chat short "Explain how the Calvin cycle uses ATP."
```

For the OpenAI-compatible API use `./qwen-m4.sh server short`. Replace `short` with any preset above.
The API listens on `http://127.0.0.1:8082/v1` and reads the existing `server-api-key` file. Keep this key private.
The API build has no browser UI. The terminal client starts its own temporary loopback listener.
Use temperature zero for the measured greedy behavior. The short and code presets use only the temperature sampler, so custom sampling controls such as top-p need another preset.

## Measured generation speed

The first two columns use a 512-token limit on this 16-core GPU M4 Pro. The history answer ended after 507 tokens. All speeds are generated tokens per second for one request at a time.

| Test | short | code |
| --- | ---: | ---: |
| Photosynthesis explanation | 69.94 | 67.18 |
| Python transaction parser | 81.41 | 86.55 |
| Western Roman Empire | 57.73 | 52.88 |
| Kyoto itinerary | 57.86 | 53.71 |
| Pooled generation | **65.40** | **62.56** |

The terminal client also ran the Python prompt twice at 87.0 and 87.7 tokens/s. The server run took 6.13 seconds for 512 tokens including prompt evaluation, with the model already loaded. For an equal 256-token cap, the original IQ3 baseline measured 43.49 tokens/s pooled and the optimized short preset measured 66.40.

Draft acceptance explains much of the variation. On the 512-token code preset, Qwen accepted 356 of 463 draft tokens for Python and 256 of 750 for history. A steady 80 tokens/s across arbitrary prompts was not achieved.

**Editing existing code.** Both edit modes returned the exact expected 919-token result when renaming a Python class and its use in an excerpt from `tools/make_ple_only.py`. The original IQ3 preset `preserve` generated 180.55 tokens/s and took 7.55 seconds including prompt processing. The lower-precision preset `edit` generated 197.80 tokens/s and took 7.09 seconds. Both verified and accepted 882 draft tokens from the input. This test mainly measures copying unchanged text while making a small edit.

**Quality tradeoff.** On eight 512-token chunks of `eval-text.txt`, the final build measured perplexity of 4.8447 with the original IQ3 weights and 5.6635 with the overlay, an increase of 16.9%. Lower is better. This small sample measures next-token prediction, not a percentage drop in answer accuracy. Use `base` or `preserve` when the extra quantization costs too much quality. Drafting can change floating-point evaluation order, so greedy outputs need not match between presets.

**Memory pressure.** This Mac was on battery, with other apps open. The first baseline attempt stopped on the memory safeguard. Once macOS reclaimed space, a rerun completed. Swap use reached about 20 GiB and the disk had roughly 7 GiB free near the end of testing. Keep other large apps and model servers idle during inference. The speed figures describe model generation after loading, not overall system responsiveness.

## What changed

This is a private Metal build of the local llama.cpp checkout at 1579b0254, with Qwen4-specific changes.
The SwiftUI project, Homebrew installation, previous launchers and original GGUFs remain separate.
The two new GGUFs use about 2.34 GB of disk together.

* The 20B Engram table is read on demand from the existing PLE shard. Startup skips prefetch of its unused tail and the weight ranges replaced by the optional overlay.
* All presets except `base` and `preserve` substitute 383 dense matrices using a 1.27 GB Q4_0 shard. The generator uses the local calibration matrix for 380 of them. All routed IQ3 experts, routers and token embeddings stay in the original file. The estimated weight payload per single-token pass falls from 3.11 to 1.82 GB, before caches, state and other overhead. At 80 single-token passes per second, the original weights alone would need about 249 GB/s of [Apple's rated 273 GB/s](https://support.apple.com/en-il/121553).
* The Metal IQ3 kernels unpack four signed values together. The graph skips the sparse indexer when the entire context fits its 2,048-token selection budget.
* A 1.07 GB Q4_0 multi-token prediction head proposes continuations. The short and code presets score the first 65,536 vocabulary entries for draft proposals. The target still checks the full 248,320-token vocabulary. If proposals miss often, drafting slows down, particularly outside English and code. Set `QWEN4_DRAFT_SHORTLIST=0` for the full draft vocabulary.
* Both editing presets match eight-token spans and propose up to 96 following tokens from the supplied text. The target verifies proposals. Include the original text and ask for the whole revised text. For unrelated prose there is usually little to reuse.

## Reproduce the tests

```bash
./tools/m4/bench.py base short-2 short-3
./tools/m4/bench.py short code --tokens 512
./tools/m4/bench.py preserve edit --suite edit
./tools/m4/bench.py base dense --suite ppl
./tools/m4/bench.py code --suite cli --tokens 512
```

The benchmark uses one private local Unix socket, one server at a time, greedy generation, reasoning off, and no prompt reuse between requests. It stops its own child process if the reported free-memory percentage falls to 6% or available disk falls below 5 GiB. Run with Metal access. Timings and outputs append to `build-m4/results.jsonl`. Each preset and suite also has a log in `build-m4/`. The CLI and perplexity checks write logs only.

Generation rates exclude prompt processing and model startup. The pooled rate divides the total decode steps by total decode time. The first token of each answer comes from prompt processing. Open-ended tests cap the answer length and can end partway through a function. These speed tests do not assess whether the generated code runs.

To rebuild, run `./build-m4.sh`. It uses the checked-out sources, CMake, the Mac compiler and the existing IQ3, imatrix and Q8_0 MTP files. It creates missing derived files without replacing existing ones. The patches in `tools/m4/` apply to build copies. They may need updating if you switch upstream revisions.
