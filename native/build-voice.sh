#!/bin/bash
# Build the helper that speaks replies with Supertonic on the CPU.
# ONNX Runtime 1.28.3 is pinned on purpose. Mac builds from later releases, such as 1.32,
# send usage data to Microsoft. Check Privacy.md and the network symbols before updating it.
set -euo pipefail
cd "$(dirname "$0")/.."
bundle="${1:?Expected Contents folder}"
version=1.28.3
src=build-native/onnxruntime-osx-arm64-$version
archive="$src.tgz"
hash=c436bd9f47dbce6f6311ccc21de97f829b3c862c09d24aa321958cb72f0a1d32
if [[ ! -f "$archive" ]]; then
    part=$(mktemp build-native/onnxruntime.XXXXXXXX)
    trap 'rm -f "$part"' EXIT
    curl --disable -fsSL --proto '=https' --proto-redir '=https' --retry 3 \
        "https://github.com/microsoft/onnxruntime/releases/download/v$version/onnxruntime-osx-arm64-$version.tgz" -o "$part"
    printf '%s  %s\n' "$hash" "$part" | shasum -a 256 -c -
    mv "$part" "$archive"
fi
printf '%s  %s\n' "$hash" "$archive" | shasum -a 256 -c -
if [[ ! -d "$src" ]]; then tar -xzf "$archive" -C build-native; fi
library="$src/lib/libonnxruntime.$version.dylib"
symbols=$(nm -u "$library")
if grep -qE 'NSURLSession|CFNetwork|_getaddrinfo$|_connect$' <<<"$symbols"; then
    echo "This ONNX Runtime can use the network. Anees must not ship it." >&2
    exit 1
fi
mkdir -p "$bundle/Helpers" "$bundle/Frameworks" "$bundle/Resources"
cp "$library" "$bundle/Frameworks/libonnxruntime.1.dylib"
clang++ -std=c++17 -O3 -Wall -Wextra -fobjc-arc -I"$src/include" -framework Foundation native/speak.mm \
    "$bundle/Frameworks/libonnxruntime.1.dylib" -Wl,-rpath,@executable_path/../Frameworks -o "$bundle/Helpers/AneesSpeak"
cp "$src/LICENSE" "$bundle/Resources/LICENSE-onnxruntime"
cp "$src/ThirdPartyNotices.txt" "$bundle/Resources/NOTICES-onnxruntime.txt"
codesign --force --sign "${ANEES_CODESIGN_IDENTITY:--}" "$bundle/Frameworks/libonnxruntime.1.dylib"
codesign --force --sign "${ANEES_CODESIGN_IDENTITY:--}" "$bundle/Helpers/AneesSpeak"
