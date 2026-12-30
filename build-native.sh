#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
out=build-native
app_name="Anees IQ3"
parts=(iq-tables ops moe attention qsa moe-q4 moe-iq2)
if [[ "${1:-}" == --q4 ]]; then
    out=build-native/q4
    app_name="Anees"
fi
mkdir -p "$out"
python3 tools/anees_wiki.py --bundle "$out/AneesWiki.json"
python3 native/layout.py "$@" >"$out/layout.inc"
# The only imported code in the shaders is GGUF's quantized block definitions and lookup tables.
{
    echo '#include <metal_stdlib>'
    echo 'using namespace metal;'
    for part in "${parts[@]}"; do
        echo
        echo "#line 1 \"$part.metal\""
        cat "native/$part.metal"
    done
} >"$out/qwen.metal"
clang++ -std=c++17 -O3 -Wall -Wextra -fobjc-arc -I"$out" -framework Metal \
    -framework Foundation native/main.mm -o "$out/qwen"
"./$out/qwen" --check

# Both Mac editions run Muse and Gemma in the same in-process runtime. Gemma's
# vision projector uses mtmd. Build them separately from the quantizer and the
# speech helper, which have their own ggml builds.
muse=build-native/llama
cmake -S llama.cpp -B "$muse" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_PROJECT_INCLUDE="$PWD/native/muse.cmake" \
    -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_SERVER=OFF \
    -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_APP=OFF \
    -DLLAMA_BUILD_MTMD=ON -DLLAMA_SUBPROCESS=OFF -DMTMD_VIDEO=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_ACCELERATE=ON -DGGML_OPENMP=OFF
cmake --build "$muse" --target llama mtmd --parallel 6
ggml="$muse/ggml/src"

app="${QWEN_APP_PATH:-$app_name.app}"
bundle="$app/Contents"
mkdir -p "$bundle/MacOS" "$bundle/Resources"
cp native/Info.plist "$bundle/Info.plist"
plutil -replace CFBundleName -string "$app_name" "$bundle/Info.plist"
plutil -replace CFBundleDisplayName -string "$app_name" "$bundle/Info.plist"
if [[ "${1:-}" == --q4 ]]; then
    plutil -replace CFBundleIdentifier -string local.qwen4.m4.chat.q4km "$bundle/Info.plist"
    plutil -replace CFBundleShortVersionString -string 2.9 "$bundle/Info.plist"
    plutil -replace CFBundleVersion -string 20 "$bundle/Info.plist"
fi
sign_id="${CODESIGN_IDENTITY:-}"
if [[ -z "$sign_id" ]]; then
    if security find-identity -v -p codesigning 2>/dev/null | grep -Fq '"Anees Local Dev"'; then
        sign_id="Anees Local Dev"
    else
        sign_id="-"
    fi
fi
export ANEES_CODESIGN_IDENTITY="$sign_id"
if [[ "$sign_id" == "-" ]]; then
    echo "Signing ad-hoc (create a local 'Anees Local Dev' Code Signing certificate in Keychain Access to keep Accessibility permissions across rebuilds)."
else
    echo "Signing with identity: $sign_id"
fi
native/build-speech.sh "$bundle"
native/build-voice.sh "$bundle"
# Build the small shared Swift UI for the existing AppKit host.
voice_build="$PWD/build-voice/mac"
xcodebuild -project AneesVoice.xcodeproj -scheme AneesVoiceKit -configuration Release \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath "$voice_build" \
    CODE_SIGNING_ALLOWED=NO build
voice_framework="$voice_build/Build/Products/Release/AneesVoiceKit.framework"
mkdir -p "$bundle/Frameworks"
ditto "$voice_framework" "$bundle/Frameworks/AneesVoiceKit.framework"
codesign --force --sign "$sign_id" "$bundle/Frameworks/AneesVoiceKit.framework"

cp native/LICENSE-ggml "$out/qwen.metal" "$out/AneesWiki.json" download-muse.sh download-gemma.sh "$bundle/Resources/"
cp llama.cpp/LICENSE "$bundle/Resources/LICENSE-llama.cpp"
clang++ -std=c++17 -O3 -Wall -Wextra -fobjc-arc -I"$out" -framework Metal \
    -Illama.cpp/include -Illama.cpp/ggml/include -Illama.cpp/tools/mtmd -framework MetalKit \
    -framework Cocoa -F"$voice_build/Build/Products/Release" -framework AneesVoiceKit \
    -Wl,-rpath,@executable_path/../Frameworks -DACCELERATE_NEW_LAPACK -framework Accelerate -framework AVFoundation \
    -framework CoreMedia -framework ImageIO -framework CoreGraphics -framework Vision \
    -framework PDFKit -larchive -lsqlite3 -I"$(xcrun --show-sdk-path)/usr/include/libxml2" \
    -lcurl -lxml2 native/mac.mm "$muse/tools/mtmd/libmtmd.a" "$muse/src/libllama.a" "$ggml/libggml.a" \
    "$ggml/libggml-cpu.a" "$ggml/ggml-metal/libggml-metal.a" "$ggml/ggml-blas/libggml-blas.a" \
    "$ggml/libggml-base.a" -o "$bundle/MacOS/Anees"
codesign --force --sign "$sign_id" "$app"
touch "$app"
