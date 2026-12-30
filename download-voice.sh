#!/bin/bash
# Install Supertonic 3, the voice Anees speaks with on the Mac. About 400 MB.
# The weights use the OpenRAIL-M license, which restricts some uses. It is saved beside them.
set -euo pipefail
cd "$(dirname "$0")"
folder=models/supertonic-3
source=https://huggingface.co/Supertone/supertonic-3/resolve/3cadd1ee6394adea1bd021217a0e650ede09a323
mkdir -p "$folder/onnx" "$folder/voice_styles"
partial=""
trap '[[ -z "$partial" ]] || rm -f "$partial"' EXIT
trap 'exit 1' HUP INT TERM
verify_file() {
    [[ -f "$1" && ! -L "$1" ]] && [[ $(wc -c < "$1") -eq $2 ]] &&
        printf '%s  %s\n' "$3" "$1" | shasum -a 256 -c - >/dev/null
}
while read -r name bytes sha; do
    target="$folder/$name"
    if [[ -e "$target" || -L "$target" ]]; then
        if ! verify_file "$target" "$bytes" "$sha"; then
            echo "Could not verify $target. Leaving it unchanged." >&2
            exit 1
        fi
        echo "Verified existing $target"
        continue
    fi
    partial=$(mktemp "$folder/.partial.XXXXXXXX")
    curl --disable --fail --location --proto '=https' --proto-redir '=https' \
        --retry 3 --connect-timeout 20 --speed-limit 1024 --speed-time 60 \
        --max-filesize "$bytes" --output "$partial" "$source/$name" </dev/null
    if ! verify_file "$partial" "$bytes" "$sha"; then
        echo "The size or checksum of $name is wrong. Download discarded." >&2
        exit 1
    fi
    chmod 644 "$partial"
    link "$partial" "$target"
    rm -f "$partial"
    partial=""
    echo "Installed and verified $target"
done <<'FILES'
LICENSE 15007 0d944a9110fed9a9602d60e0423a272903e7bd21ab060490774efc77c2275e9f
voice_styles/F1.json 292046 bbdec6ee00231c2c742ad05483df5334cab3b52fda3ba38e6a07059c4563dbc2
voice_styles/F2.json 292423 7c722c6a72707b1a77f035d67f0d1351ba187738e06f7683e8c72b1df3477fc6
voice_styles/F3.json 290794 12f6ef2573baa2defa1128069cb59f203e3ab67c92af77b42df8a0e3a2f7c6ab
voice_styles/F4.json 291808 c2fa764c1225a76dfc3e2c73e8aa4f70d9ee48793860eb34c295fff01c2e032b
voice_styles/F5.json 291479 45966e73316415626cf41a7d1c6f3b4c70dbc1ba2bee5c1978ef0ce33244fc8d
voice_styles/M1.json 291748 e35604687f5d23694b8e91593a93eec0e4eca6c0b02bb8ed69139ab2ea6b0a5b
voice_styles/M2.json 292055 b76cbf62bac707c710cf0ae5aba5e31eea1a6339a9734bfae33ab98499534a50
voice_styles/M3.json 290198 ea1ac35ccb91b0d7ecad533a2fbd0eec10c91513d8951e3b25fbba99954e159b
voice_styles/M4.json 291522 ca8eefad4fcd989c9379032ff3e50738adc547eeb5e221b82593a6d7b3bac303
voice_styles/M5.json 291469 dd22b92740314321f8ae11c5e87f8dd60d060f15dd3a632b5adf77f471f77af2
onnx/tts.json 8253 42078d3aef1cd43ab43021f3c54f47d2d75ceb4e75f627f118890128b06a0d09
onnx/unicode_indexer.json 277676 9bf7346e43883a81f8645c81224f786d43c5b57f3641f6e7671a7d6c493cb24f
onnx/duration_predictor.onnx 3700147 c3eb91414d5ff8a7a239b7fe9e34e7e2bf8a8140d8375ffb14718b1c639325db
onnx/text_encoder.onnx 36416150 c7befd5ea8c3119769e8a6c1486c4edc6a3bc8365c67621c881bbb774b9902ff
onnx/vocoder.onnx 101424195 085de76dd8e8d5836d6ca66826601f615939218f90e519f70ee8a36ed2a4c4ba
onnx/vector_estimator.onnx 256534781 883ac868ea0275ef0e991524dc64f16b3c0376efd7c320af6b53f5b780d7c61c
FILES
