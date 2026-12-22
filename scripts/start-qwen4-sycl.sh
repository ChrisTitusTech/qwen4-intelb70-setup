#!/usr/bin/env bash
set -euo pipefail

# Qwen4-35B-A3B launcher using llama.cpp SYCL (Intel Arc Pro B70 - max tok/s)
# Override any variable via environment or /etc/default/qwen4-llama-server.

ONEAPI_SETVARS="${ONEAPI_SETVARS:-/opt/intel/oneapi/setvars.sh}"
LLAMA_CPP_DIR="${LLAMA_CPP_DIR:-$HOME/llama.cpp}"
LLAMA_SERVER_BIN="${LLAMA_SERVER_BIN:-$LLAMA_CPP_DIR/build-sycl/bin/llama-server}"
MODEL_DIR="${MODEL_DIR:-$HOME/models/qwen4-35b-a3b}"
QUANT="${QUANT:-UD-Q4_K_XL}"
MODEL_PATH="${MODEL_PATH:-$MODEL_DIR/$QUANT/Qwen4-35B-A3B-$QUANT-00001-of-00002.gguf}"
MMPROJ_PATH="${MMPROJ_PATH:-$MODEL_DIR/mmproj-BF16.gguf}"
ENABLE_VISION="${ENABLE_VISION:-1}"

HOST="${HOST:-0.0.0.0}"
PORT="${PORT:-11434}"
API_KEY="${API_KEY:-}"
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

# Ensure persistent SYCL kernel cache resolves cleanly even on cold boot
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"

# Source oneAPI cleanly (unset shell wrappers and relax strict mode for Intel's scripts)
unset -f cd 2>/dev/null || true
unalias ps grep ls 2>/dev/null || true
set +euo pipefail
# shellcheck disable=SC1090
source "$ONEAPI_SETVARS" --force >/dev/null
set -euo pipefail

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

if [[ -n "$API_KEY" ]]; then
  export LLAMA_API_KEY="$API_KEY"
fi

# Keep vision projector on CPU so VRAM stays free for KV cache and max decode speed
if [[ "$ENABLE_VISION" == "1" && -f "$MMPROJ_PATH" ]]; then
  args+=(--mmproj "$MMPROJ_PATH" --no-mmproj-offload)
fi

exec "$LLAMA_SERVER_BIN" "${args[@]}" "$@"
