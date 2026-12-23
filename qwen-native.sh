#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -x build-native/qwen ]]; then ./build-native.sh; fi
exec ./build-native/qwen "$@"
