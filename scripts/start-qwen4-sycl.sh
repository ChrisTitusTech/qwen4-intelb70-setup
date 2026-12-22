#!/usr/bin/env bash
set -eo pipefail

# Qwen4-35B-A3B launcher using llama.cpp SYCL (Intel Arc Pro B70 - max tok/s)
# Override any variable via environment or /etc/default/qwen4-llama-server.

ONEAPI_SETVARS="${ONEAPI_SETVARS:-/opt/intel/oneapi/setvars.sh}"
LLAMA_SERVER_BIN="${LLAMA_SERVER_BIN:-$HOME/llama.cpp/build-sycl/bin/llama-server}"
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
SPEC_DRAFT_MAX="${SPEC_DRAFT_MAX:-4}"
ALIAS="${ALIAS:-qwen4-35b-a3b}"

if [[ ! -f "$ONEAPI_SETVARS" ]]; then
  echo "ERROR: Intel oneAPI setvars.sh not found at $ONEAPI_SETVARS" >&2
  exit 1
fi
if [[ ! -x "$LLAMA_SERVER_BIN" ]]; then
  echo "ERROR: SYCL llama-server binary not found at $LLAMA_SERVER_BIN" >&2
  exit 1
fi
if [[ ! -f "$MODEL_PATH" ]]; then
  echo "ERROR: Model file not found at $MODEL_PATH" >&2
  exit 1
fi

# Source oneAPI cleanly (unset shell wrappers that break setvars.sh)
unset -f cd 2>/dev/null || true
unalias ps grep ls 2>/dev/null || true
set +u
# shellcheck disable=SC1090
source "$ONEAPI_SETVARS" --force >/dev/null

# Intel Arc Pro B70 (Battlemage G31) SYCL tuning
export ONEAPI_DEVICE_SELECTOR="${ONEAPI_DEVICE_SELECTOR:-level_zero:0}"
export SYCL_CACHE_PERSISTENT="${SYCL_CACHE_PERSISTENT:-1}"
export GGML_SYCL_ENABLE_GRAPH="${GGML_SYCL_ENABLE_GRAPH:-1}"
export GGML_SYCL_SPARSE_FA="${GGML_SYCL_SPARSE_FA:-1}"
export GGML_SYCL_LIGHTNING_INDEXER="${GGML_SYCL_LIGHTNING_INDEXER:-1}"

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

# Keep vision projector on CPU so VRAM stays free for KV cache and max decode speed
if [[ "$ENABLE_VISION" == "1" && -f "$MMPROJ_PATH" ]]; then
  args+=(--mmproj "$MMPROJ_PATH" --no-mmproj-offload)
fi

exec "$LLAMA_SERVER_BIN" "${args[@]}" "$@"
