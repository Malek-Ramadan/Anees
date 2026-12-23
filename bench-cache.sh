#!/bin/bash
# Benchmark decode speed on real text for different MoE expert-cache sizes (MiB) and extra args.
# usage: ./bench-cache.sh "0 2048 4096" [extra llama args...]
# Output: one line per run in bench-cache.log
set -u
cd "$(dirname "$0")"
M=models/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf
SIZES="$1"; shift
PROMPT="Write a detailed explanation of how photosynthesis works, covering the light-dependent reactions, the Calvin cycle, and why plants are green."

for mib in $SIZES; do
  err=$(mktemp)
  llama-completion -m "$M" -c 2048 -n 256 --ignore-eos -no-cnv --temp 0 --seed 1 \
    -ngl 99 ${PLACEMENT:---cpu-moe} --no-repack --load-mode mmap --lazy-mode auto \
    --moe-cache-mib "$mib" "$@" -p "$PROMPT" > /dev/null 2> "$err"
  rc=$?
  pp=$(grep "prompt eval time" "$err" | sed -E 's/.*, +([0-9.]+) tokens per second.*/\1/')
  tg=$(grep -E "^.* eval time" "$err" | grep -v prompt | sed -E 's/.*, +([0-9.]+) tokens per second.*/\1/')
  swap=$(sysctl -n vm.swapusage | awk '{print $6}')
  line="$(date '+%T') cache=${mib}MiB args='$*' rc=$rc prompt=${pp:-?} t/s decode=${tg:-?} t/s swap_used=$swap"
  echo "$line" | tee -a bench-cache.log
  grep -iE "moe.cache|error|failed" "$err" | head -5
  rm -f "$err"
done
