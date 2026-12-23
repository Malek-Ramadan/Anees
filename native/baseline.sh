#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build-native
clang++ -O3 -std=c++17 native/baseline.cpp -I llama.cpp/include -I llama.cpp/ggml/include \
    -L build-m4/bin -lllama -Wl,-rpath,"$PWD/build-m4/bin" -o build-native/baseline
output=build-native/reference.tsv
if [[ "${1:-}" == --batch8 ]]; then output=build-native/reference-small.tsv; fi
python3 native/guard.py ./build-native/baseline "$@"
mv build-native/ref.tmp "$output"
