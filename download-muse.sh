#!/bin/bash
# Run in the directory containing the Anees apps. Also used by Model Settings.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
umask 077
repo=https://huggingface.co/AtomicChat/Muse-Glimmer-1.5-30B-GGUF/resolve/b9bf6175d25bc2cbdda2bb2965ea1f9acb428845
case "${1:-}" in
    iq2) format=IQ2_XS; size=8713868064; sha=f062439ec2f0f8e18610e9c56679248ec0d06b69db8d2c0beb8d7f4cf1b52d4f ;;
    iq3) format=IQ3_S; size=12524101920; sha=5431a57d341ec16fa2a53b8388a45ff741292be770d4913e3ddbbf3b93b227e3 ;;
    q4)  format=Q4_K_M; size=16935315776; sha=0e9c64737b4d660a0e7399714792e7a2f55d75fef205e7354e6deec5136feb5e ;;
    all) for key in iq2 iq3 q4; do /bin/bash "$0" "$key"; done; exit 0 ;;
    *) echo "Usage: ./download-muse.sh iq2|iq3|q4|all" >&2; exit 2 ;;
esac
mkdir -p models
cd models
file="Muse-Glimmer-1.5-30B-$format.gguf"
part="$file.part"
shlock -f "$file.lock" -p $$ || { echo "Another download is running." >&2; exit 3; }
trap 'rm -f "$file.lock"' EXIT
valid() {
    [[ -f "$1" && "$(stat -f%z "$1")" == "$size" ]] &&
        echo "$sha  $1" | shasum -a 256 -c -
}
if [[ -e "$file" || -L "$file" ]]; then
    valid "$file" && exit 0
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
        -C - -o "$part" "$repo/$file" && break
    have=$(stat -f%z "$part" 2>/dev/null || echo 0)
    if ((attempt == 12)); then echo "Transfer interrupted. Run again to resume." >&2; exit 1; fi
    sleep 10
done
echo "Verifying SHA-256…"
if ! valid "$part"; then
    echo "Verification failed. The model was not installed." >&2
    if [[ -f "$part" && $(stat -f%z "$part") -ge $size ]]; then
        mv -n "$part" "$part.invalid.$$"
    fi
    exit 5
fi
mv -n "$part" "$file"
[[ ! -e "$part" ]] || exit 6
echo "Installed models/$file"
