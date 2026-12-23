#!/bin/bash
# Chat with Qwen4-35B-A3B in the Terminal (fully local, no network).
#   ./chat-fast.sh           fast answers, thinking off (~39 tok/s)
#   ./chat-fast.sh --think   thinking on (much slower: it reasons before answering)
# Type /exit or press Ctrl+C to quit.
#
# FAST variant: routed experts requantized to ~3-3.4 bits (make-iq3.sh), so the whole model core (15.0 GiB)
# fits in GPU memory: ~39 tok/s on the M4 Pro 24 GB, vs ~9 tok/s for the 4-bit ./chat.sh.
# Quality cost (measured vs the 4-bit model on 4k tokens of docs/code): perplexity +23%, same top token 79%.
# (The older 2-bit build from make-iq2.sh was both slower, ~36 tok/s, and worse: +52%, 73%.)
# Needs ~16 GB free RAM: quit Docker and other heavy apps first; first load reads 16 GB from the SSD.
set -u
cd "$(dirname "$0")"
M=models/Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf
PLE=models/ple-iq4nl-from-ggml-org.gguf  # 20B n-gram table (copy-on-write clone, see tools/make_ple_only.py)
[ -f "$M" ] || { echo "$M not found: rebuild it with ./make-iq3.sh (about 18 min, needs ~16 GB free disk)"; exit 1; }

if [ "${1:-}" = "--think" ]; then
  # Qwen4 model-card settings for thinking mode
  SAMPLING=(--reasoning on --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0)
else
  # Qwen4 model-card settings for non-thinking mode
  SAMPLING=(--reasoning off --temp 0.7 --top-p 0.8 --top-k 20 --min-p 0 --presence-penalty 1.5)
fi

exec llama-cli -m "$M" -c 32768 --ple "$PLE" -ngl 99 \
  --load-mode mmap --lazy-mode auto --jinja "${SAMPLING[@]}" --log-verbosity 1
