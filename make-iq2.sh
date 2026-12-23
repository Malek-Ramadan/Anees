#!/bin/bash
# Build a ~12.6 GiB "fits in GPU memory" variant of Qwen4-35B-A3B from the downloaded Q4_K_M,
# with no download: only the routed experts are requantized (gate/up -> IQ2_XS, down -> IQ3_XXS)
# using the published importance matrix (pcuenq/qwen4-imatrix). Every other tensor keeps its
# original type (Q8_0 stays Q8_0, BF16 stays BF16, F32 stays F32).
# The 20B n-gram (PLE) table is NOT copied (patched llama-quantize, LLAMA_QUANTIZE_SKIP_PLE):
# at run time it comes from models/ple-iq4nl-from-ggml-org.gguf via --ple (copy-on-write clone).
set -eu
cd "$(dirname "$0")"
IN=models/Qwen4-35B-A3B-Q4_K_M-00001-of-00003.gguf
OUT=models/Qwen4-35B-A3B-experts-IQ2XS-IQ3XXS-core.gguf
[ -e "$OUT" ] && { echo "$OUT exists"; exit 1; }

LLAMA_QUANTIZE_SKIP_PLE=1 llama.cpp/build-mac/bin/llama-quantize --allow-requantize \
  --imatrix models/imatrix-Qwen4-35B-A3B.gguf \
  --tensor-type ffn_gate_exps=iq2_xs --tensor-type ffn_up_exps=iq2_xs --tensor-type ffn_down_exps=iq3_xxs \
  --tensor-type hc_ffn_down_inject=bf16 --tensor-type hc_ffn_up=bf16 \
  --tensor-type 'indexer\.q_proj=bf16' --tensor-type 'indexer\.k_proj=bf16' \
  --tensor-type ssm_beta_alpha=bf16 --tensor-type output_hc_down=bf16 --tensor-type output_hc_up=bf16 \
  --tensor-type ple_conv1d=bf16 \
  "$IN" "$OUT" Q8_0 8
