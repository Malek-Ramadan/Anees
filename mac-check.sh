#!/bin/bash
# Step 1: check the downloaded GGUF on the Mac before copying it to the iPad.
# Uses the same settings as the iPad app (experts on CPU via mmap, no repack, lazy n-gram table).
# Output: mac-check.log
set -u
cd "$(dirname "$0")"
M=models/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf
LOG=mac-check.log
[ -f "$M" ] || { echo "model not downloaded yet"; exit 1; }

{
echo "=== $(date '+%F %T') llama.cpp $(llama-completion --version 2>&1 | head -1)"

echo "=== 1. Load + short generation (verbose load log: look for per_layer / PLE n-gram tensors)"
llama-completion -m "$M" -v -c 2048 -n 96 -no-cnv --temp 0 --seed 1 \
  --load-mode mmap --lazy-mode auto --cpu-moe --no-repack -ngl 99 \
  -p "The three primary colors of light are" 2>&1 \
  | grep -i -E "per_layer|ple|n-gram|ngram|lazy|arch|n_expert|model type|file size|load time|prompt eval|eval time|error|fail" | head -60

echo "=== 2. llama-bench, experts on CPU (iPad-like) — 40 MoE layers"
llama-bench -m "$M" -p 512 -n 128 -r 3 -ngl 99 -ncmoe 40 --repack 0 -lm mmap -lzm auto 2>&1 | tail -8

echo "=== done $(date '+%F %T')"
} 2>&1 | tee "$LOG"
