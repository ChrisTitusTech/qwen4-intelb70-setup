#!/usr/bin/env bash
set -euo pipefail

# Qwen4-35B-A3B launcher using llama.cpp Vulkan (zero-oneAPI fallback)

LLAMA_SERVER_BIN="${LLAMA_SERVER_BIN:-$HOME/llama.cpp/build/bin/llama-server}"
MODEL_DIR="${MODEL_DIR:-$HOME/models/qwen4-35b-a3b}"
MODEL_PATH="${MODEL_PATH:-$MODEL_DIR/UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf}"
MMPROJ_PATH="${MMPROJ_PATH:-$MODEL_DIR/mmproj-BF16.gguf}"
ENABLE_VISION="${ENABLE_VISION:-1}"

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-11434}"
CTX_SIZE="${CTX_SIZE:-65536}"
KV_TYPE="${KV_TYPE:-f16}"
GPU_LAYERS="${GPU_LAYERS:-999}"
PARALLEL_SLOTS="${PARALLEL_SLOTS:-1}"
SPEC_DRAFT_MAX="${SPEC_DRAFT_MAX:-3}"
ALIAS="${ALIAS:-qwen4-35b-a3b}"

if [[ ! -x "$LLAMA_SERVER_BIN" ]]; then
  echo "ERROR: Vulkan llama-server binary not found at $LLAMA_SERVER_BIN" >&2
  exit 1
fi
if [[ ! -f "$MODEL_PATH" ]]; then
  echo "ERROR: Model file not found at $MODEL_PATH" >&2
  exit 1
fi

args=(
  -m "$MODEL_PATH"
  --alias "$ALIAS"
  --load-mode none
  --lazy-mode on
  -ot per_layer_token_embd=CPU
  -ngl "$GPU_LAYERS"
  -fa on
  -c "$CTX_SIZE"
  -ctk "$KV_TYPE"
  -ctv "$KV_TYPE"
  --spec-type draft-mtp
  --spec-draft-n-max "$SPEC_DRAFT_MAX"
  --temp 1.0
  --top-p 0.95
  --top-k 20
  --min-p 0.0
  --jinja
  -np "$PARALLEL_SLOTS"
  --host "$HOST"
  --port "$PORT"
)

if [[ "$ENABLE_VISION" == "1" && -f "$MMPROJ_PATH" ]]; then
  args+=(--mmproj "$MMPROJ_PATH" --no-mmproj-offload)
fi

exec "$LLAMA_SERVER_BIN" "${args[@]}" "$@"
