#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -x build-native/q4/qwen ]]; then ./build-native.sh --q4; fi
exec ./build-native/q4/qwen "$@"
