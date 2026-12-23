#!/bin/bash
# Browser chat UI + OpenAI-compatible API for Qwen4-35B-A3B, reachable from THIS Mac only.
#   ./server-fast.sh   then open http://127.0.0.1:8080 and paste the API key from ./server-api-key
#                 (web UI: Settings -> API Key)
# Security: binds to 127.0.0.1 only (not your Wi-Fi network) and requires an API key on
# every request. The key is generated once, stored with owner-only permissions; do not share it.
# Memory: one chat slot, few state snapshots and a 1 GiB prompt cache (server defaults are 4 slots,
# 32 snapshots each and up to 8 GiB of cache, which pushed this 24 GB Mac into swap: 40 -> 10 tok/s).
set -u
cd "$(dirname "$0")"
M=models/Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf
PLE=models/ple-iq4nl-from-ggml-org.gguf  # 20B n-gram table (copy-on-write clone, see tools/make_ple_only.py)
[ -f "$M" ] || { echo "$M not found: rebuild it with ./make-iq3.sh (about 18 min, needs ~16 GB free disk)"; exit 1; }
KEYFILE=server-api-key

if [ ! -s "$KEYFILE" ]; then
  (umask 077; openssl rand -hex 32 > "$KEYFILE")
fi
chmod 600 "$KEYFILE"
echo "Open http://127.0.0.1:8080  — API key is in $(pwd)/$KEYFILE"

exec llama-server -m "$M" -c 32768 --ple "$PLE" -ngl 99 \
  --load-mode mmap --lazy-mode auto --jinja \
  -np 1 --ctx-checkpoints 4 --cache-ram 1024 --reasoning off \
  --temp 0.7 --top-p 0.8 --top-k 20 --min-p 0 --presence-penalty 1.5 \
  --host 127.0.0.1 --port 8080 --api-key-file "$KEYFILE" --cors-origins localhost
