#!/bin/bash
# Build the disposable, offline speech recognizer separately from Qwen.
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="${1:?Expected Contents folder}"
src=build-native/whisper.cpp-1.9.6
archive="$src.tar.gz"
hash=7ab15dc88022d2425ad94dcffd8abbf1b6d7018089b4e48d6b40780738e0b445
build=build-native/speech-1.9.6
if [[ ! -f "$archive" ]]; then
    part=$(mktemp build-native/whisper.XXXXXXXX)
    trap 'rm -f "$part"' EXIT
    curl --disable -fsSL --proto '=https' --proto-redir '=https' --retry 3 \
        https://codeload.github.com/ggml-org/whisper.cpp/tar.gz/refs/tags/v1.9.6 -o "$part"
    printf '%s  %s\n' "$hash" "$part" | shasum -a 256 -c -
    mv "$part" "$archive"
fi
printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
if [[ ! -d "$src" ]]; then tar -xzf "$archive" -C build-native; fi
cmake -S "$src" -B "$build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=OFF -DWHISPER_BUILD_SERVER=OFF -DWHISPER_CURL=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_ACCELERATE=ON -DGGML_OPENMP=OFF
cmake --build "$build" --target whisper --parallel 4
ggml="$build/ggml/src"
mkdir -p "$bundle/Helpers" "$bundle/Resources"
clang++ -std=c++17 -O3 -Wall -Wextra -fobjc-arc -I"$src/include" -I"$src/ggml/include" \
    -framework Foundation -framework AVFoundation -framework CoreMedia -framework CoreGraphics \
    -framework Accelerate -framework Metal native/speech.mm "$build/src/libwhisper.a" \
    "$ggml/libggml.a" "$ggml/libggml-cpu.a" "$ggml/ggml-metal/libggml-metal.a" \
    "$ggml/ggml-blas/libggml-blas.a" "$ggml/libggml-base.a" -o "$bundle/Helpers/QwenSpeech"
cp "$src/LICENSE" "$bundle/Resources/LICENSE-whisper.cpp"
codesign --force --sign "${ANEES_CODESIGN_IDENTITY:--}" "$bundle/Helpers/QwenSpeech"
