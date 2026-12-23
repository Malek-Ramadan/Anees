#!/bin/bash
# Install the optional pinned Qwen4 vision projector for the native Mac app.
set -euo pipefail
cd "$(dirname "$0")"

name=mmproj-Qwen4-35B-A3B-Q8_0.gguf
target="models/$name"
url="https://huggingface.co/ggml-org/Qwen4-35B-A3B-GGUF/resolve/3491e7cd686ae33d406931faf76db98fc6cb9c06/$name"
bytes=614194208
sha256=a9a7a9f782a7865bf7df063814d0c7914d4c726979c397f9bcad7bd8a79cc491

verify_projector() {
    [[ -f "$1" && ! -L "$1" ]] &&
        [[ $(wc -c < "$1") -eq $bytes ]] &&
        printf '%s  %s\n' "$sha256" "$1" | shasum -a 256 -c - >/dev/null
}

if [[ -e "$target" || -L "$target" ]]; then
    if ! verify_projector "$target"; then
        echo "Could not verify $target. Leaving it unchanged." >&2
        exit 1
    fi
    echo "Verified existing $target"
    exit 0
fi

mkdir -p models
tmp=$(mktemp "models/.$name.XXXXXXXX")
trap 'unlink "$tmp"' EXIT
trap 'exit 1' HUP INT TERM
curl --disable --fail --location --proto '=https' --proto-redir '=https' \
    --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 \
    --max-filesize "$bytes" --output "$tmp" "$url"
if ! verify_projector "$tmp"; then
    echo "Vision projector size or checksum failed. Download discarded." >&2
    exit 1
fi
# A hard link atomically publishes the verified bytes and fails if a file
# appeared at the destination during the download.
link "$tmp" "$target"
echo "Installed and verified $target"
