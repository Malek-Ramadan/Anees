#!/bin/bash
# Local OpenAI-compatible API server powered by the custom native Metal Qwen4-35B-A3B engine.
# Connects directly to VS Code coding agents such as Cline, Roo Code, and Continue.
#
# Usage:
#   ./server-native.sh                                # IQ3 Hybrid on http://127.0.0.1:8083/v1
#   ./server-native.sh --q4                           # Q4_K_M Hybrid
#   ./server-native.sh --quant iq2 --load core        # IQ2 Core in RAM
#   ./server-native.sh --think --port 8083            # Enable reasoning (streamed as reasoning_content)
#
# Security: binds to 127.0.0.1 only and requires the API key from ./server-api-key.
set -euo pipefail
cd "$(dirname "$0")"

PORT="${PORT:-8083}"
MODEL_NAME="${MODEL_NAME:-qwen4-35b-a3b}"
KEYFILE="server-api-key"
USE_Q4=0
EXTRA_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        --q4)
            USE_Q4=1
            shift
            ;;
        --port)
            PORT="${2:?Expected a value after --port}"
            shift 2
            ;;
        --model-name)
            MODEL_NAME="${2:?Expected a value after --model-name}"
            shift 2
            ;;
        --no-auth)
            KEYFILE=""
            shift
            ;;
        *)
            EXTRA_ARGS+=("$1")
            shift
            ;;
    esac
done

if [[ "$USE_Q4" -eq 1 ]]; then
    BIN="build-native/q4/qwen"
    if [[ ! -x "$BIN" ]]; then ./build-native.sh --q4; fi
else
    BIN="build-native/qwen"
    if [[ ! -x "$BIN" ]]; then ./build-native.sh; fi
fi

CMD=("./$BIN" --serve --port "$PORT" --model-name "$MODEL_NAME")
if [[ -n "$KEYFILE" ]]; then
    if [[ ! -s "$KEYFILE" ]]; then
        (umask 077; openssl rand -hex 32 > "$KEYFILE")
    fi
    chmod 600 "$KEYFILE"
    CMD+=(--api-key-file "$KEYFILE")
fi
if [[ ${#EXTRA_ARGS[@]} -gt 0 ]]; then
    CMD+=("${EXTRA_ARGS[@]}")
fi

echo "Native Metal Qwen4 OpenAI API -> http://127.0.0.1:$PORT/v1"
echo "Cline settings:"
echo "  API Provider:    OpenAI Compatible"
echo "  Base URL:        http://127.0.0.1:$PORT/v1"
echo "  Model ID:        $MODEL_NAME"
echo "  Context Window:  32768"
if [[ -n "$KEYFILE" ]]; then
    echo "  API Key:         stored in $(pwd)/$KEYFILE (copy with: pbcopy < server-api-key)"
else
    echo "  API Key:         disabled (--no-auth; enter any placeholder in Cline)"
fi
echo "Press Ctrl+C to stop."

exec "${CMD[@]}"
