# Anees with 4-bit Qwen4 on the 24 GB M4 Pro

Open **Help → Anees Wiki** to search the [offline documentation](wiki/README.md). In Auto web or Offline, ask “How do you work?” or use `/wiki` followed by a topic in any mode. See [Maintaining the wiki](wiki/maintenance.md) before changing code.

Open **Anees.app** in this folder. The default is **Q4_K_M · Hybrid**. Click the format above the token counter or press ⌘, to open Model Settings. Both apps support Q4_K_M, IQ3 and [mixed 2-bit IQ2](wiki/engine.md#iq2-and-mixed-2-bit-quantization), with independent loading preferences. See the [loading options](wiki/guide.md#choose-quantization-and-loading-in-model-settings). It shares saved conversations, memories and the memory switch with Anees IQ3. It keeps the 32,768-token context. The CLI accepts `--quant q4_k_m|iq3|iq2` and `--load hybrid|core|full`. Claude and Codex retain their existing defaults.

Send **“Remember that my favorite tea is jasmine.”** to save a fact for future local chats. Click **Memory On** at the top of the window to toggle **Enable Memory** or select **Forget All Memories…**. See [Saved memories](QWEN4-NATIVE.md#saved-memories) for examples and storage details.

For a repeatable speed check, open Terminal in this folder and run

```sh
./qwen-4bit.sh --seed 1 --tokens 64 --prompt 'Explain how the internet works in exactly 200 words, using simple English.'
```

The 64-token cap cuts off the response intentionally. Leave it out for the full answer. In the app, use a new chat with Think off and Offline selected to exclude reasoning and web retrieval from a speed check. The app uses a random seed and can recall saved memories. The CLI skips memory recall.

## Model and memory in Q4_K_M Hybrid

The native Metal engine uses the three local Q4_K_M GGUF shards directly. All three files passed SHA-256 verification against `models/SHA256SUMS`. All 120 routed expert matrices use Q4_K, with eight experts selected per token in each of the 40 layers. The remaining weights include Q8_0, BF16 and F32. The original IQ4_NL Engram table stays on the CPU side, read on demand. The Q8 prediction head proposes tokens and the target model verifies them.

**Adaptive Memory Cache** is enabled in the app menu. Toggle it before your next message, or pass `--no-spare` in Terminal to disable it. Hover over the status line after a reply to see the highest model buffer budget and the number of reads served by the extra cache.

The engine starts small and checks macOS memory pressure, the change in swap activity and estimated available memory between batches. After reading the prompt it aims for **5 GB** of combined model buffers. With sustained headroom it can grow in steps toward **8 GB**. These are decimal GB and include mapped Metal weights, workspace, chat context, active expert buffers and the discardable cache budget. Context growth reduces room for extra weights. The numbers exclude the rest of the app, file cache and CPU-side tables, so Activity Monitor may show a different amount.

macOS can discard the extra cache between layer visits. During a warning the engine releases it and keeps up to 12 active Metal slots per layer (810 MiB), dropping to eight or fewer when memory is tight or swap activity increases. The engine also backs off after repeated cache purges. A critical warning can reduce retained weights to zero and pause generation. Ending a reply releases active weights and makes the remaining conversation buffers reclaimable. System-wide swap can still increase during a run.

## Version 2.5 comparison on December 17, 2026

The same 64-token test was run twice per version, reversing order on the second pass. Speeds are simple means for the 63 steps after the first token. All paired outputs were byte-identical. No system swap-outs were recorded during these eight trials.

| Conditions | Version 2.4 | Version 2.5 | Peak budget in 2.5 |
|---|---:|---:|---:|
| [Memory warning](build-native/q4/compare-lh74haaj/results.json) | 8.13 tokens/s | 8.50 tokens/s | 3.57–3.85 GB |
| [Normal memory pressure](build-native/q4/compare-z208hu81/results.json) | 9.43 tokens/s | 9.63 tokens/s | 7.96 GB |

During the normal-pressure comparison, version 2.5 read 17.5–18.3 GB per run, including loading and prompt processing. Version 2.4 read 20.1–31.1 GB. The samples are small and varied enough that the speed difference between versions is inconclusive. An [additional 2.5 run](build-native/q4/adaptive-tests/after-closing-3.log) reached 10.80 tokens/s.

The two-reply CLI idle test records memory at 0.1, 0.6 and 2.1 seconds after each reply. Metal memory can still appear in the first reading. The Q4 test checks both later samples against 320 MiB of process footprint, half the measured peak, and 256 MiB wired. The UI and other apps have their own memory use.

## Version 2.4 baseline on December 17, 2026

The [paired runs](build-native/q4/compare-bwdt3s10/results.json) used two fresh CLI sessions per configuration in reverse order for the second round, with other apps open. The table shows generation after the first token. Each run generated 64 tokens. All six reached a macOS memory warning.

| Configuration | First run | Second run | Mean tokens/s |
|---|---:|---:|---:|
| IQ3 2.2 | 10.66 | 10.98 | 10.82 |
| Q4_K_M direct, selected | 8.41 | 6.96 | 7.69 |
| Q4_K_M experimental packed copy | 7.37 | 7.24 | 7.31 |

Q4 used about 3,402 MiB of model buffers in these short runs. The first exploratory Q4 test reached 5.48 tokens/s as the cache emptied and system-wide swap usage grew by about 2.5 GiB. Background workload matters. In the paired direct runs, the expert counters imply 323–382 MB of requested target and draft data per generated step. At that reuse rate, 80 tokens/s would require roughly 26–31 GB/s of expert reads alone.

All four paired Q4 outputs matched byte for byte. The single-read experiment stored each expert's three matrices together and used a vectored SSD read into the existing buffers. It had no consistent speed advantage, so the 16.88 GiB temporary file was removed. The direct path can run the first two projections while the third matrix is loading.

The [short quality check](build-native/q4/eval-1.log) used exactly the same first 512 input tokens as the [earlier native IQ3 run](build-native/eval-final.log). On the last 255 next-token predictions, perplexity fell from **2.64 to 1.86**. Lower perplexity means the model assigned greater probability to the observed continuation on this one sample. Broader reasoning and coding accuracy require separate evaluation.

## Comparing Strata

The [Strata-Metal M4 Pro results](https://raw.githubusercontent.com/qoder3/Strata/main/bench/results/m4-pro-24gb.json) report 78.7–80.3 tokens/s on three short math and code tasks with GSQ-RCO-IQ3_XXS, DFlash 2 drafting up to eight tokens and a 7.5 GB wired expert cache. Its [4-bit preset](https://github.com/qoder3/Strata/blob/feat/looped-v4-t3-metal/presets/qwen4-looped-metal/README.md) reports 20.8–24.7 tokens/s with a different quantization (UD-IQ4_XS), Looped adapter, 7.2 GB wired expert cache and 15.6 GB total footprint. Its engine can compute cached expert results while reads are in flight. Those are the authors' measurements. Strata was not installed or run here.

I also ran the [same short interval-merging task from the benchmark](https://github.com/qoder3/Strata/blob/main/bench/repro_metal.py#L204-L212) in the native Q4 app's CLI engine, using greedy decoding with thinking off. The [local log](build-native/q4/strata-code.log) shows 69 prompt tokens and 263 generated tokens at **8.11 tokens/s**. The [generated Python function](build-native/q4/strata-code.out) passed its four assertions and one additional case with unsorted, nested and touching intervals. This matches the prompt used by the fork, but the model quantization, draft model, memory budget and generated sequence differ.

## Rebuild and compare

- `./build-native.sh --q4` builds `Anees.app` and `build-native/q4/qwen`. Keep the app beside the models directory.
- `"Anees.app/Contents/MacOS/Anees" --check-ui` checks the 4-bit app’s interface.
- `python3 native/compare-q4.py --adaptive` runs two trials per version against the saved 2.4 engine and checks that Q4 replies match byte for byte.
- `python3 native/test-memory.py --q4` tests idle memory release and a follow-up reply.
- `python3 native/compare-q4.py --iq3` repeats the two-round comparison with the archived 2.2 engine and saves new logs.
- `./qwen-4bit.sh --eval 1` repeats the short prediction test. The included reference column is the earlier IQ3 llama.cpp run. The table above compares native builds.
- For an optional storage experiment, `python3 native/pack-q4.py` verifies the shards and creates `build-native/q4/experts.q4k`. The Q4 engine recognizes it on the next reply. Moving just that generated file out of the folder restores direct reads.
