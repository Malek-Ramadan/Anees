#!/bin/bash
# Benchmark through llama-server (needed for speculative decoding): 2 x 256-token greedy requests
# on the same prompt; the 2nd shows warm-cache speed. Server is local-only and requires the API key.
# usage: LABEL=name ./bench-server.sh [extra llama-server args...]
set -u
cd "$(dirname "$0")"
M="${MODEL:-models/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf}"
KEY=$(cat server-api-key)
PORT=18080
PROMPTS=(
  "Write a detailed explanation of how photosynthesis works, covering the light-dependent reactions, the Calvin cycle, and why plants are green."
  "Write a Python function that parses a CSV file of transactions, groups them by month, and returns the total per category. Explain each step."
  "Describe the causes and consequences of the fall of the Western Roman Empire in a few paragraphs."
  "Plan a three-day trip to Kyoto for a first-time visitor, with morning, afternoon and evening suggestions."
)

llama-server -m "$M" -c 4096 -ngl 99 --no-repack --load-mode mmap --lazy-mode auto \
  --host 127.0.0.1 --port $PORT --api-key-file server-api-key "$@" > bench-server.last.log 2>&1 &
SRV=$!
trap 'kill $SRV 2>/dev/null; wait $SRV 2>/dev/null' EXIT
for i in $(seq 1 180); do
  curl -s -o /dev/null -w "%{http_code}" http://127.0.0.1:$PORT/health | grep -q 200 && break
  kill -0 $SRV 2>/dev/null || { echo "server exited:"; tail -5 bench-server.last.log; exit 1; }
  sleep 1
done

for run in $(seq 1 ${RUNS:-2}); do
  PROMPT="${PROMPTS[$(( (run-1) % ${#PROMPTS[@]} ))]}"
  curl -s http://127.0.0.1:$PORT/completion -H "Authorization: Bearer $KEY" -H "Content-Type: application/json" \
    -d "{\"prompt\": \"$PROMPT\", \"n_predict\": 256, \"ignore_eos\": true, \"temperature\": 0, \"cache_prompt\": false}" \
  | python3 -I -c "
import sys, json
t = json.load(sys.stdin)['timings']
acc = ''
if t.get('draft_n'):
    acc = f\"  draft accepted {t['draft_n_accepted']}/{t['draft_n']} ({100*t['draft_n_accepted']/t['draft_n']:.0f}%)\"
print(f\"run $run: prompt {t['prompt_per_second']:.1f} t/s, decode {t['predicted_per_second']:.2f} t/s ({t['predicted_n']} tokens){acc}\")
" | sed "s/^/$(date '+%T') ${LABEL:-?} /" | tee -a bench-cache.log
done
grep -E "hit rate" bench-server.last.log | tail -2
echo "swap: $(sysctl -n vm.swapusage | awk '{print $6}')"
