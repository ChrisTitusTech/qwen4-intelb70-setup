#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BACKEND="${BACKEND:-sycl}"
VERIFY_ONLY=0
SKIP_MODEL=0
ENABLE_SERVICE=0
AUTO_YES=0

LLAMA_CPP_DIR="${LLAMA_CPP_DIR:-$HOME/llama.cpp}"
MODEL_DIR="${MODEL_DIR:-$HOME/models/qwen4-35b-a3b}"
QUANT="${QUANT:-UD-Q4_K_XL}"
MODEL_FILE="$MODEL_DIR/$QUANT/Qwen4-35B-A3B-$QUANT-00001-of-00002.gguf"
MMPROJ_FILE="$MODEL_DIR/mmproj-BF16.gguf"
API_URL="${API_URL:-http://127.0.0.1:11434}"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
BLUE='\033[0;34m'
NC='\033[0m'

PASS=0
WARN=0
FAIL=0

pass() { PASS=$((PASS + 1)); echo -e "${GREEN}[PASS]${NC} $*"; }
warn() { WARN=$((WARN + 1)); echo -e "${YELLOW}[WARN]${NC} $*"; }
fail() { FAIL=$((FAIL + 1)); echo -e "${RED}[FAIL]${NC} $*"; }
info() { echo -e "${BLUE}[INFO]${NC} $*"; }

usage() {
  cat <<'EOF'
Usage: ./setup.sh [options]

Install, build, download, and verify Qwen4-35B-A3B on Intel Arc Pro B70 (Linux).

Options:
  --backend sycl|vulkan   Backend to build and configure (default: sycl)
  --enable-service        Install and start systemd service (port 11434)
  --skip-model            Skip Hugging Face model download
  --verify-only           Run checks and live API verification only
  --yes                   Non-interactive package installation
  -h, --help              Show this help message

Environment overrides:
  QUANT=UD-Q4_K_XL        Unsloth GGUF quant directory (default: UD-Q4_K_XL)
  LLAMA_CPP_DIR=~/llama.cpp
  MODEL_DIR=~/models/qwen4-35b-a3b
  API_URL=http://127.0.0.1:11434
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --backend)
      BACKEND="${2:?Missing value for --backend}"
      shift 2
      ;;
    --enable-service)
      ENABLE_SERVICE=1
      shift
      ;;
    --skip-model)
      SKIP_MODEL=1
      shift
      ;;
    --verify-only)
      VERIFY_ONLY=1
      shift
      ;;
    --yes)
      AUTO_YES=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage
      exit 1
      ;;
  esac
done

if [[ "$BACKEND" != "sycl" && "$BACKEND" != "vulkan" ]]; then
  echo "Invalid --backend '$BACKEND'. Use 'sycl' or 'vulkan'." >&2
  exit 1
fi

detect_distro() {
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    echo "${ID:-unknown}"
  else
    echo "unknown"
  fi
}

check_gpu() {
  local gpu
  gpu="$(lspci | grep -Ei 'vga|3d|display' | grep -Ei 'intel|arc|battlemage' || true)"
  if [[ -n "$gpu" ]]; then
    pass "Detected Intel GPU: $gpu"
  else
    warn "No Intel Arc/Battlemage GPU detected via lspci"
  fi

  if id -nG "$USER" | grep -qw render; then
    pass "User '$USER' is in the render group"
  else
    warn "User '$USER' is not in the render group"
    if [[ "$VERIFY_ONLY" == "0" ]]; then
      info "Adding '$USER' to render and video groups (re-login required if newly added)"
      sudo usermod -aG render,video "$USER"
    fi
  fi
}

install_deps() {
  local distro yflag
  distro="$(detect_distro)"
  info "Installing dependencies for distro=$distro backend=$BACKEND"

  case "$distro" in
    fedora|rhel|centos|rocky|almalinux)
      yflag=""
      [[ "$AUTO_YES" == "1" ]] && yflag="-y"
      sudo dnf install $yflag git cmake ninja-build gcc gcc-c++ libcurl-devel \
        intel-compute-runtime intel-level-zero intel-opencl clinfo nvtop \
        mesa-vulkan-drivers vulkan-loader-devel vulkan-headers glslc spirv-headers-devel \
        oneapi-level-zero oneapi-level-zero-devel

      if [[ "$BACKEND" == "sycl" ]]; then
        if [[ ! -f /etc/yum.repos.d/oneAPI.repo ]]; then
          info "Adding official Intel oneAPI DNF repository"
          sudo tee /etc/yum.repos.d/oneAPI.repo >/dev/null <<'EOF'
[oneAPI]
name=Intel oneAPI repository
baseurl=https://yum.repos.intel.com/oneapi
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=https://yum.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB
EOF
        fi
        sudo dnf install $yflag intel-oneapi-compiler-dpcpp-cpp \
          intel-oneapi-mkl-sycl-devel intel-oneapi-dnnl-devel
      fi
      ;;
    arch|cachyos|endeavouros|manjaro)
      local pflags=(--needed)
      [[ "$AUTO_YES" == "1" ]] && pflags+=(--noconfirm)
      sudo pacman -S "${pflags[@]}" base-devel git cmake ninja curl \
        intel-compute-runtime level-zero-loader level-zero-headers \
        vulkan-intel vulkan-headers shaderc spirv-headers clinfo nvtop
      if [[ "$BACKEND" == "sycl" ]]; then
        sudo pacman -S "${pflags[@]}" intel-oneapi-dpcpp-cpp \
          intel-oneapi-mkl intel-oneapi-mkl-sycl onednn
      fi
      ;;
    ubuntu|debian|pop|linuxmint)
      local aflags=()
      [[ "$AUTO_YES" == "1" ]] && aflags=(-y)
      sudo apt-get update
      sudo apt-get install "${aflags[@]}" build-essential git cmake ninja-build curl \
        libcurl4-openssl-dev pkg-config clinfo nvtop \
        mesa-vulkan-drivers libvulkan-dev glslc spirv-headers \
        intel-opencl-icd libze1 libze-dev
      if [[ "$BACKEND" == "sycl" && ! -f /opt/intel/oneapi/setvars.sh ]]; then
        info "Adding Intel oneAPI APT repository"
        curl -fsSL https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
          | sudo gpg --dearmor -o /usr/share/keyrings/oneapi-archive-keyring.gpg
        echo "deb [signed-by=/usr/share/keyrings/oneapi-archive-keyring.gpg] https://apt.repos.intel.com/oneapi all main" \
          | sudo tee /etc/apt/sources.list.d/oneAPI.list >/dev/null
        sudo apt-get update
        sudo apt-get install "${aflags[@]}" intel-oneapi-compiler-dpcpp-cpp \
          intel-oneapi-mkl-sycl-devel intel-oneapi-dnnl-devel
      fi
      ;;
    *)
      warn "Unsupported distro '$distro' for automatic package install; ensure dependencies are installed manually."
      ;;
  esac
  pass "Dependency setup finished"
}

build_llama_cpp() {
  if [[ -d "$LLAMA_CPP_DIR/.git" ]]; then
    info "Updating existing llama.cpp repo in $LLAMA_CPP_DIR"
    git -C "$LLAMA_CPP_DIR" pull --ff-only origin master
  else
    info "Cloning ggml-org/llama.cpp into $LLAMA_CPP_DIR"
    git clone https://github.com/ggml-org/llama.cpp.git "$LLAMA_CPP_DIR"
  fi

  if [[ "$BACKEND" == "sycl" ]]; then
    info "Building llama.cpp with Intel SYCL (FP16 + oneDNN + Level Zero)"
    env -i HOME="$HOME" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      bash --norc --noprofile -c "
        set -eo pipefail
        source /opt/intel/oneapi/setvars.sh --force
        cd '$LLAMA_CPP_DIR'
        rm -rf build-sycl
        cmake -S . -B build-sycl -G Ninja \
          -DCMAKE_BUILD_TYPE=Release \
          -DGGML_SYCL=ON \
          -DGGML_SYCL_F16=ON \
          -DGGML_SYCL_DNN=ON \
          -DGGML_NATIVE=ON \
          -DCMAKE_C_COMPILER=icx \
          -DCMAKE_CXX_COMPILER=icpx
        cmake --build build-sycl -j --target llama-server llama-cli llama-bench
      "
    pass "Built SYCL llama.cpp in $LLAMA_CPP_DIR/build-sycl"
  else
    info "Building llama.cpp with Vulkan"
    cd "$LLAMA_CPP_DIR"
    rm -rf build
    cmake -S . -B build -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DGGML_VULKAN=ON \
      -DGGML_NATIVE=ON
    cmake --build build -j --target llama-server llama-cli llama-bench
    pass "Built Vulkan llama.cpp in $LLAMA_CPP_DIR/build"
  fi
}

download_model() {
  mkdir -p "$MODEL_DIR"
  if [[ -f "$MODEL_FILE" && -f "$MODEL_DIR/$QUANT/Qwen4-35B-A3B-$QUANT-00002-of-00002.gguf" ]]; then
    pass "Qwen4-35B-A3B ($QUANT) already present in $MODEL_DIR"
    return 0
  fi

  local hf_cmd=()
  if command -v hf >/dev/null 2>&1 && hf --help >/dev/null 2>&1; then
    hf_cmd=(hf)
  elif command -v uv >/dev/null 2>&1; then
    hf_cmd=(uvx --from "huggingface_hub[hf_xet]" hf)
  else
    info "Installing huggingface_hub[hf_xet] via pip"
    python3 -m pip install --user -U "huggingface_hub[hf_xet]"
    hf_cmd=("$HOME/.local/bin/hf")
  fi

  info "Downloading unsloth/Qwen4-35B-A3B-GGUF ($QUANT + mmproj-BF16.gguf)..."
  "${hf_cmd[@]}" download unsloth/Qwen4-35B-A3B-GGUF \
    "$QUANT/Qwen4-35B-A3B-$QUANT-00001-of-00002.gguf" \
    "$QUANT/Qwen4-35B-A3B-$QUANT-00002-of-00002.gguf" \
    "mmproj-BF16.gguf" \
    --local-dir "$MODEL_DIR"
  pass "Downloaded Qwen4-35B-A3B ($QUANT)"
}

install_service() {
  local launcher_src="$SCRIPT_DIR/scripts/start-qwen4-${BACKEND}.sh"
  local launcher_dst="/usr/local/bin/start-qwen4-${BACKEND}.sh"
  local unit_dst="/etc/systemd/system/qwen4-llama-server@.service"

  info "Installing launcher $launcher_dst and systemd unit $unit_dst"
  sudo install -m 0755 "$SCRIPT_DIR/scripts/start-qwen4-sycl.sh" /usr/local/bin/start-qwen4-sycl.sh
  sudo install -m 0755 "$SCRIPT_DIR/scripts/start-qwen4-vulkan.sh" /usr/local/bin/start-qwen4-vulkan.sh
  sudo install -m 0644 "$SCRIPT_DIR/systemd/qwen4-llama-server@.service" "$unit_dst"

  if [[ "$BACKEND" == "vulkan" ]]; then
    sudo sed -i 's|start-qwen4-sycl.sh|start-qwen4-vulkan.sh|' "$unit_dst"
  fi

  sudo systemctl daemon-reload
  sudo systemctl enable --now "qwen4-llama-server@${USER}.service"

  info "Waiting for server health at $API_URL/health ..."
  local ready=0
  for _ in $(seq 1 180); do
    if curl -fsS --max-time 2 "$API_URL/health" >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done

  if [[ "$ready" == "1" ]]; then
    pass "qwen4-llama-server@${USER}.service is active and healthy"
  else
    fail "Service did not become healthy within 180s (check: journalctl -u qwen4-llama-server@${USER} -n 50)"
  fi
}

verify_stack() {
  local build_dir="$LLAMA_CPP_DIR/build-sycl"
  [[ "$BACKEND" == "vulkan" ]] && build_dir="$LLAMA_CPP_DIR/build"

  if [[ -x "$build_dir/bin/llama-server" ]]; then
    pass "Found llama-server ($BACKEND): $build_dir/bin/llama-server"
  else
    fail "Missing llama-server binary at $build_dir/bin/llama-server"
  fi

  if [[ "$BACKEND" == "sycl" ]]; then
    local dev_out
    dev_out="$(env -i HOME="$HOME" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      bash --norc --noprofile -c "source /opt/intel/oneapi/setvars.sh --force >/dev/null 2>&1 && '$build_dir/bin/llama-cli' --list-devices" 2>&1 || true)"
    if echo "$dev_out" | grep -qi "SYCL0"; then
      pass "SYCL device detected: $(echo "$dev_out" | grep -i SYCL0 | head -n 1)"
    else
      fail "SYCL0 device not detected by llama-cli --list-devices"
    fi
  else
    local dev_out
    dev_out="$("$build_dir/bin/llama-cli" --list-devices 2>&1 || true)"
    if echo "$dev_out" | grep -qi "Vulkan0"; then
      pass "Vulkan device detected: $(echo "$dev_out" | grep -i Vulkan0 | head -n 1)"
    else
      fail "Vulkan0 device not detected by llama-cli --list-devices"
    fi
  fi

  if [[ -f "$MODEL_FILE" ]]; then
    pass "Model file present: $MODEL_FILE"
  else
    fail "Model file missing: $MODEL_FILE"
  fi

  if curl -fsS --max-time 5 "$API_URL/health" >/dev/null 2>&1; then
    pass "API health endpoint reachable: $API_URL/health"
    local resp
    resp="$(curl -fsS --max-time 60 "$API_URL/v1/chat/completions" \
      -H 'Content-Type: application/json' \
      -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Write a 10-line Python quicksort function."}],"temperature":0,"max_tokens":128,"chat_template_kwargs":{"enable_thinking":false}}' || true)"
    if [[ -n "$resp" ]]; then
      local stats
      stats="$(printf '%s' "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
t = d.get("timings", {})
pp = t.get("prompt_per_second", 0.0)
tg = t.get("predicted_per_second", 0.0)
da = t.get("draft_n_accepted", 0)
dn = t.get("draft_n", 0)
print(f"pp={pp:.1f} t/s | tg={tg:.2f} t/s | draft_acc={da}/{dn}")
' 2>/dev/null || true)"
      if [[ -n "$stats" ]]; then
        pass "Live inference verified: $stats"
      else
        fail "Inference response was not valid JSON"
      fi
    else
      fail "Live inference request failed"
    fi
  else
    warn "Server is not currently running at $API_URL (start via ./scripts/start-qwen4-${BACKEND}.sh or --enable-service)"
  fi
}

main() {
  check_gpu
  if [[ "$VERIFY_ONLY" == "0" ]]; then
    install_deps
    build_llama_cpp
    if [[ "$SKIP_MODEL" == "0" ]]; then
      download_model
    fi
    if [[ "$ENABLE_SERVICE" == "1" ]]; then
      install_service
    fi
  fi
  verify_stack

  echo
  echo "================ SUMMARY ================"
  echo "PASS: $PASS | WARN: $WARN | FAIL: $FAIL"
  echo "========================================="
  [[ "$FAIL" -eq 0 ]]
}

main
