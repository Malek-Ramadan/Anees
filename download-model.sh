#!/bin/bash
# Resumable download of ggml-org/Qwen4-35B-A3B-GGUF (Q4_K_M, ~32.9 GB) with SHA-256 verification.
# Safe to re-run: curl -C - continues partial files. Stop with: pkill -f download-model.sh
set -u
REPO="https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF/resolve/main"
DIR="$(cd "$(dirname "$0")" && pwd)/models"
cd "$DIR" || exit 1

for f in $(awk '{print $2}' SHA256SUMS); do
  size=$(curl -sIL "$REPO/$f" | awk 'tolower($1)=="x-linked-size:" || tolower($1)=="content-length:" {s=$2} END {gsub("\r","",s); print s}')
  echo "$(date '+%F %T') $f expected ${size} bytes"
  until [ -f "$f" ] && [ "$(stat -f%z "$f")" = "$size" ]; do
    curl -fL -sS --retry 10 --retry-all-errors --speed-limit 1000 --speed-time 60 -C - -o "$f" "$REPO/$f" \
      || { echo "$(date '+%F %T') $f interrupted at $(stat -f%z "$f" 2>/dev/null) bytes, resuming in 10s"; sleep 10; }
  done
  echo "$(date '+%F %T') $f complete"
done

echo "$(date '+%F %T') verifying checksums..."
if shasum -a 256 -c SHA256SUMS; then echo "DOWNLOAD OK"; else echo "CHECKSUM FAILED"; exit 1; fi
