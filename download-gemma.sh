#!/bin/bash
# Install Gemma 4 E4B, its vision projector and its draft head.
# Run in the directory containing the Anees apps. Also used by Model Settings.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
repo=https://huggingface.co/unsloth/gemma-4-E4B-it-qat-GGUF/resolve/8c5a9e4fd5482e2be20fe0bf013b4c262a8f4265
# Installed name, name in the repository, bytes, SHA-256. The language model
# comes last, so its presence means that the companion files are complete.
files=(
    "mtp-gemma-4-E4B-it-qat-Q4_0.gguf mtp-gemma-4-E4B-it.gguf 59678016 423074e537504b4f9ec5eafed5c639fac82c96631626efccacdd3c4039b20605"
    "mmproj-gemma-4-E4B-it-qat-BF16.gguf mmproj-BF16.gguf 991552320 7c9bafa27f82d658eda805c1d82ef62bb0368e1ff75f64f77de58ad318beaaf9"
    "gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf 4215695776 df0fd4ee07072c607c29a0a1cb4f98918426cca12f45a2776bdd6ee6d09a4de3"
)
main=gemma-4-E4B-it-qat-UD-Q4_K_XL.gguf
[[ $# -eq 0 ]] || { echo "Usage: ./download-gemma.sh" >&2; exit 2; }
mkdir -p models
cd models
shlock -f "$main.lock" -p $$ || { echo "Another download is running." >&2; exit 3; }
trap 'rm -f "$main.lock"' EXIT
valid() {
    [[ -f "$1" && ! -L "$1" && "$(stat -f%z "$1")" == "$2" ]] &&
        echo "$3  $1" | shasum -a 256 -c -
}
install() {
    local file=$1 source=$2 size=$3 sha=$4 part="$1.part" have available attempt
    if [[ -e "$file" || -L "$file" ]]; then
        valid "$file" "$size" "$sha" && return 0
        echo "Check the existing models/$file. It was left untouched." >&2
        exit 6
    fi
    if [[ -L "$part" || ( -e "$part" && ! -f "$part" ) ]]; then exit 6; fi
    have=$(stat -f%z "$part" 2>/dev/null || echo 0)
    available=$(df -kP . | awk 'END {print $4}')
    if ((available*1024 < size-have+5*1024*1024*1024)); then
        echo "Not enough disk space to download $file and leave 5 GiB free." >&2
        exit 4
    fi
    echo "Installing $file from Hugging Face ($have / $size bytes)"
    for attempt in {1..12}; do
        if ((have >= size)); then break; fi
        curl -q -fLsS --proto '=https' --connect-timeout 30 --speed-limit 1024 --speed-time 90 \
            -C - -o "$part" "$repo/$source" && break
        have=$(stat -f%z "$part" 2>/dev/null || echo 0)
        if ((attempt == 12)); then echo "Transfer interrupted. Run again to resume." >&2; exit 1; fi
        sleep 10
    done
    echo "Verifying SHA-256…"
    if ! valid "$part" "$size" "$sha"; then
        echo "Verification failed. The model was not installed." >&2
        if [[ -f "$part" && $(stat -f%z "$part") -ge $size ]]; then
            mv -n "$part" "$part.invalid.$$"
        fi
        exit 5
    fi
    mv -n "$part" "$file"
    [[ ! -e "$part" ]] || exit 6
    echo "Installed models/$file"
}
for entry in "${files[@]}"; do
    read -r file source size sha <<<"$entry"
    install "$file" "$source" "$size" "$sha"
done
