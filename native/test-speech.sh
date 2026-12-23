#!/bin/bash
# Optional integration test. Only this test needs ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=build-native/test-speech
mkdir -p "$dir"
ffmpeg -v error -nostdin -y -stream_loop -1 -i native/fixtures/clip.mp4 \
    -i build-native/whisper.cpp-1.9.6/samples/jfk.wav -map 0:v:0 -map 1:a:0 \
    -c:v copy -c:a aac -b:a 96k -shortest -movflags +faststart "$dir/voice.mp4"
for kind in silent tone; do
    filter=anullsrc=r=44100:cl=stereo
    if [[ "$kind" == tone ]]; then filter=sine=frequency=440:sample_rate=44100;fi
    ffmpeg -v error -nostdin -y -i native/fixtures/clip.mp4 -f lavfi -i "$filter" \
        -map 0:v:0 -map 1:a:0 -c:v copy -c:a aac -shortest "$dir/$kind.mp4"
done
"${QWEN_APP_PATH:-Anees IQ3.app}/Contents/MacOS/Anees" --check-speech
