#!/bin/bash
# Local Qwen4-35B-A3B + PLE. Use the API or terminal, one model at a time.
set -euo pipefail
cd "$(dirname "$0")"
mode=${1:-chat}
profile=${2:-short}
usage() {
    echo "Usage: $0 [chat|server|ppl] [short|code|edit|preserve|dense|mtp|base] [optional chat prompt]"
    echo "short and code use 2048 tokens. Other presets use 4096. Set CTX to change this."
    echo "Use preserve for code edits with the original IQ3 weights, or base for plain IQ3."
}
if [[ "$mode" == --help || "$mode" == -h ]]; then usage; exit 0; fi
core=models/Qwen4-35B-A3B-experts-IQ3XXS-IQ3S-core.gguf
ple=models/ple-iq4nl-from-ggml-org.gguf
dense=models/Qwen4-dense-q4_0.gguf
mtp=models/mtp-Qwen4-35B-A3B-Q4_0.gguf
args=(-m "$core" --ple "$ple" -ngl 99 --load-mode mmap --lazy-mode on
      --offline --fit off -ub 128)
case "$profile" in
    base|preserve) ;;
    dense|edit|mtp|short|code) args+=(--shard "$dense") ;;
    *) usage >&2; exit 2 ;;
esac
if [[ ! -x build-m4/bin/llama-cli ]]; then
    echo "Run ./build-m4.sh before launching." >&2
    exit 1
fi
if [[ "$mode" == chat || "$mode" == server ]]; then
    if pgrep -x llama-server >/dev/null; then
        echo "Another llama-server is running. On 24 GB, keep only one model active to avoid swap." >&2
    fi
fi
if [[ "$mode" == ppl ]]; then
    exec build-m4/bin/llama-perplexity "${args[@]}" -c 512 -f eval-text.txt --chunks 8 -b 512
fi
if [[ "$profile" == short || "$profile" == code ]]; then
    export QWEN4_DRAFT_SHORTLIST="${QWEN4_DRAFT_SHORTLIST:-65536}"
    CTX=${CTX:-2048}
    if [[ "$profile" == code ]]; then DRAFT=${DRAFT:-3}; fi
    args+=(--samplers temperature --backend-sampling)
fi
args+=(-c "${CTX:-4096}" -b 256)
case "$profile" in
    edit|preserve) args+=(--spec-type ngram-simple --spec-ngram-simple-size-n 8 --spec-ngram-simple-size-m "${DRAFT:-96}") ;;
    mtp|short|code) args+=(--spec-type draft-mtp -md "$mtp" -ngld 99 --spec-draft-n-max "${DRAFT:-2}") ;;
esac
args+=(--jinja --reasoning off --temp 0 --ctx-checkpoints 0 --cache-ram 0)
case "$mode" in
    chat)
        if [[ $# -ge 3 ]]; then
            args+=(--single-turn --simple-io --no-display-prompt -n "${TOKENS:-512}" -p "$3")
        fi
        exec build-m4/bin/llama-cli "${args[@]}" --log-verbosity 2 ;;
    server)
        if [[ ! -s server-api-key ]]; then
            (umask 077; set -C; openssl rand -hex 32 > server-api-key)
        fi
        exec build-m4/bin/llama-server "${args[@]}" -np 1 --no-cache-idle-slots --no-ui --host 127.0.0.1 \
            --port "${PORT:-8082}" --api-key-file server-api-key --cors-origins localhost ;;
    bench)
        [[ "${3:-}" == /*.sock ]] || exit 2
        exec build-m4/bin/llama-server "${args[@]}" -np 1 --no-cache-idle-slots --no-ui --host "$3" ;;
    *) usage >&2; exit 2 ;;
esac
