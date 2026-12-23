#!/bin/bash
# Chat with Qwen4-35B-A3B in the Terminal (fully local, no network).
#   ./chat.sh           fast answers, thinking off (recommended: ~9 tok/s)
#   ./chat.sh --think   thinking on (much slower: it reasons before answering)
# Type /exit or press Ctrl+C to quit.
#
# Tuned for an M4 Pro with 24 GB RAM (measured 2026-12-10, Docker closed): all routed experts stay in
# the mmapped file and a 7 GiB GPU cache keeps the most used ones (95%+ hit rate): ~9 tok/s.
# If RAM is tight (Docker running etc.), use a smaller cache: CACHE_MIB=4096 ./chat.sh
set -u
cd "$(dirname "$0")"
M=models/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf
CACHE_MIB="${CACHE_MIB:-7168}"

if [ "${1:-}" = "--think" ]; then
  # Qwen4 model-card settings for thinking mode
  SAMPLING=(--reasoning on --temp 1.0 --top-p 0.95 --top-k 20 --min-p 0)
else
  # Qwen4 model-card settings for non-thinking mode
  SAMPLING=(--reasoning off --temp 0.7 --top-p 0.8 --top-k 20 --min-p 0 --presence-penalty 1.5)
fi

exec llama-cli -m "$M" -c 8192 -ngl 99 -cmoe --moe-cache-mib "$CACHE_MIB" -ub 8 --no-repack \
  --load-mode mmap --lazy-mode auto --jinja "${SAMPLING[@]}" --log-verbosity 1
