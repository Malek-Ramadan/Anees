#!/bin/bash
# Local Qwen4-35B-A3B (fast 3-bit build) as a backend for Claude Code (VS Code extension or CLI).
#   ./server-claude.sh      then open a folder that has been switched on with ./use-local-model.sh
# Serves the Anthropic Messages API (/v1/messages) on http://127.0.0.1:8081, this Mac only.
#
# Why these settings:
#   -c 131072      Claude Code assumes at least a 100K-token window (it compacts the conversation near it)
#   -np 2 -kvu     two slots sharing one KV pool: Claude Code's small side requests (titles etc.) use the
#                  2nd slot instead of evicting the main conversation's cached prompt (a full re-read of
#                  ~20K tokens costs ~45 s; a cached turn costs well under a second)
#   --cache-ram    caps the RAM used to park prompt caches (default 8 GiB would push the Mac into swap)
# Security: binds to 127.0.0.1 only and requires the API key in ./server-api-key on every request.
# Needs ~17 GB free RAM: quit Docker and other heavy apps, and stop server.sh / server-fast.sh first.
set -u
cd "$(dirname "$0")"
M=models/Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf
PLE=models/ple-iq4nl-from-ggml-org.gguf  # 20B n-gram table (copy-on-write clone, see tools/make_ple_only.py)
[ -f "$M" ] || { echo "$M not found: rebuild it with ./make-iq3.sh (about 18 min, needs ~16 GB free disk)"; exit 1; }
KEYFILE=server-api-key
PORT="${PORT:-8081}"

if [ ! -s "$KEYFILE" ]; then
  (umask 077; openssl rand -hex 32 > "$KEYFILE")
fi
chmod 600 "$KEYFILE"
echo "Claude Code backend on http://127.0.0.1:$PORT (model name: qwen4-35b-a3b). Ctrl+C to stop."

exec llama-server -m "$M" --ple "$PLE" -ngl 99 --load-mode mmap --lazy-mode auto --jinja \
  -c 131072 -np 2 -kvu --ctx-checkpoints 4 --cache-ram 1024 -a qwen4-35b-a3b \
  --temp 0.7 --top-p 0.8 --top-k 20 --min-p 0 \
  --host 127.0.0.1 --port "$PORT" --api-key-file "$KEYFILE" --cors-origins localhost
