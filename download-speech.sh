#!/bin/bash
# Install the multilingual recognizer and the small speech activity detector.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p models
install_speech_data() (
    local name=$1 bytes=$2 sha=$3 location=$4
    local target="models/$name"
    verify_file() {
        [[ -f "$1" && ! -L "$1" ]] &&
            [[ $(wc -c < "$1") -eq $bytes ]] &&
            printf '%s  %s\n' "$sha" "$1" | shasum -a 256 -c - >/dev/null
    }
    if [[ -e "$target" || -L "$target" ]]; then
        if ! verify_file "$target"; then
            echo "Could not verify $target. Leaving it unchanged." >&2
            exit 1
        fi
        echo "Verified existing $target"
        exit 0
    fi
    partial=$(mktemp "models/.$name.XXXXXXXX")
    trap 'unlink "$partial"' EXIT
    trap 'exit 1' HUP INT TERM
    curl --disable --fail --location --proto '=https' --proto-redir '=https' \
        --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 \
        --max-filesize "$bytes" --output "$partial" "https://huggingface.co/$location/$name"
    if ! verify_file "$partial"; then
        echo "Speech model size or checksum failed. Download discarded." >&2
        exit 1
    fi
    link "$partial" "$target"
    echo "Installed and verified $target"
)
install_speech_data ggml-silero-v6.2.0.bin 885098 \
    2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987 \
    ggml-org/whisper-vad/resolve/9ffd54a1e1ee413ddf265af9913beaf518d1639b
install_speech_data ggml-large-v3-turbo-q5_0.bin 574041195 \
    394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2 \
    ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1
# Voice uses the larger model, which mishears far fewer Arabic commands. Movies keep the quicker one.
install_speech_data ggml-large-v3-q5_0.bin 1081140203 \
    d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1 \
    ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1
