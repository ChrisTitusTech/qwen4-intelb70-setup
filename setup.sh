#!/usr/bin/env bash
set -euo pipefail

if [[ "$EUID" -eq 0 ]]; then
  echo "ERROR: Run ./setup.sh as your normal user (not via sudo)." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGET_USER="${USER:-$(id -un)}"
BACKEND="${BACKEND:-sycl}"
VERIFY_ONLY=0
SKIP_MODEL=0
ENABLE_SERVICE=0
ENABLE_WEBUI=0
AUTO_YES=0

EXPLICIT_ONEAPI_SETVARS="${ONEAPI_SETVARS+1}"
EXPLICIT_LLAMA_CPP_DIR="${LLAMA_CPP_DIR+1}"
EXPLICIT_MODEL_DIR="${MODEL_DIR+1}"
EXPLICIT_QUANT="${QUANT+1}"
EXPLICIT_PORT="${PORT+1}"
EXPLICIT_API_KEY="${API_KEY+1}"

ONEAPI_SETVARS="${ONEAPI_SETVARS:-/opt/intel/oneapi/setvars.sh}"
LLAMA_CPP_DIR="${LLAMA_CPP_DIR:-$HOME/llama.cpp}"
MODEL_DIR="${MODEL_DIR:-$HOME/models/qwen4-35b-a3b}"
QUANT="${QUANT:-UD-Q4_K_XL}"
PORT="${PORT:-11434}"
MODEL_FILE="$MODEL_DIR/$QUANT/Qwen4-35B-A3B-$QUANT-00001-of-00002.gguf"
MODEL_SPLIT2="$MODEL_DIR/$QUANT/Qwen4-35B-A3B-$QUANT-00002-of-00002.gguf"
MMPROJ_FILE="$MODEL_DIR/mmproj-BF16.gguf"
API_URL="${API_URL:-http://127.0.0.1:${PORT}}"
API_URL="${API_URL%/}"
API_KEY="${API_KEY:-}"
WEBUI_URL="${WEBUI_URL:-http://127.0.0.1:3000}"
WEBUI_URL="${WEBUI_URL%/}"
SEARXNG_URL="${SEARXNG_URL:-http://127.0.0.1:8080}"
SEARXNG_URL="${SEARXNG_URL%/}"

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
  --enable-webui          Install and start Podman Open WebUI + SearXNG (ports 3000/8080)
  --skip-model            Skip Hugging Face model download
  --verify-only           Run checks and live API verification only
  --yes                   Non-interactive package installation
  -h, --help              Show this help message

Environment overrides:
  QUANT=UD-Q4_K_XL        2-split Unsloth GGUF quant directory (default: UD-Q4_K_XL)
  LLAMA_CPP_DIR=~/llama.cpp
  MODEL_DIR=~/models/qwen4-35b-a3b
  ONEAPI_SETVARS=/opt/intel/oneapi/setvars.sh
  API_URL=http://127.0.0.1:11434
  API_KEY=                Optional Bearer token if --api-key is configured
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
    --enable-webui)
      ENABLE_WEBUI=1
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

detect_distro_family() {
  if [[ ! -r /etc/os-release ]]; then
    echo "unknown"
    return
  fi
  local id="" id_like=""
  # shellcheck disable=SC1091
  source /etc/os-release
  id="${ID:-}"
  id_like="${ID_LIKE:-}"

  case "$id" in
    fedora) echo "fedora"; return ;;
    arch|cachyos|endeavouros|manjaro|garuda) echo "arch"; return ;;
    ubuntu|debian|pop|linuxmint|zorin) echo "debian"; return ;;
  esac

  if [[ " $id_like " == *" fedora "* ]]; then
    echo "fedora"
  elif [[ " $id_like " == *" arch "* ]]; then
    echo "arch"
  elif [[ " $id_like " == *" debian "* || " $id_like " == *" ubuntu "* ]]; then
    echo "debian"
  else
    echo "${id:-unknown}"
  fi
}

check_gpu() {
  if command -v lspci >/dev/null 2>&1; then
    local gpu
    gpu="$(lspci | grep -Ei 'vga|3d|display' | grep -Ei 'intel|arc|battlemage' || true)"
    if [[ -n "$gpu" ]]; then
      pass "Detected Intel GPU: $gpu"
    else
      warn "No Intel Arc/Battlemage GPU detected via lspci"
    fi
  else
    warn "lspci not installed; skipping PCI GPU detection"
  fi

  local missing_groups=()
  local grp
  for grp in render video; do
    if ! id -nG "$TARGET_USER" | grep -qw "$grp"; then
      missing_groups+=("$grp")
    fi
  done

  if [[ "${#missing_groups[@]}" -eq 0 ]]; then
    pass "User '$TARGET_USER' is in render and video groups"
    if ! id -nG | grep -qw render; then
      warn "Current shell session does not yet have active 'render' group (log out and back in if GPU detection fails)"
    fi
  else
    warn "User '$TARGET_USER' is missing group(s): ${missing_groups[*]}"
    if [[ "$VERIFY_ONLY" == "0" ]]; then
      info "Adding '$TARGET_USER' to render and video groups (re-login required for interactive shells)"
      sudo usermod -aG render,video "$TARGET_USER"
    fi
  fi
}

install_deps() {
  local family
  family="$(detect_distro_family)"
  info "Installing dependencies for distro_family=$family backend=$BACKEND"

  case "$family" in
    fedora)
      local dflags=()
      [[ "$AUTO_YES" == "1" ]] && dflags=(-y)
      sudo dnf install "${dflags[@]}" git cmake ninja-build gcc gcc-c++ curl \
        libcurl-devel pkgconf-pkg-config python3 podman openssl \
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
        sudo dnf install "${dflags[@]}" intel-oneapi-compiler-dpcpp-cpp \
          intel-oneapi-mkl-sycl-devel intel-oneapi-dnnl-devel
      fi
      ;;
    arch)
      local pflags=(--needed)
      [[ "$AUTO_YES" == "1" ]] && pflags+=(--noconfirm)
      sudo pacman -S "${pflags[@]}" base-devel git cmake ninja curl python podman openssl \
        intel-compute-runtime level-zero-loader level-zero-headers \
        vulkan-intel vulkan-headers shaderc spirv-headers clinfo nvtop
      if [[ "$BACKEND" == "sycl" ]]; then
        # Note: Arch extra/onednn is CPU-only; build_llama_cpp auto-detects GPU oneDNN.
        sudo pacman -S "${pflags[@]}" intel-oneapi-dpcpp-cpp \
          intel-oneapi-mkl intel-oneapi-mkl-sycl
      fi
      ;;
    debian)
      local aflags=()
      [[ "$AUTO_YES" == "1" ]] && aflags=(-y)
      sudo apt-get update
      sudo apt-get install "${aflags[@]}" build-essential git cmake ninja-build curl \
        ca-certificates gnupg libcurl4-openssl-dev pkg-config python3 python3-venv \
        podman openssl clinfo nvtop \
        mesa-vulkan-drivers libvulkan-dev glslc spirv-headers \
        intel-opencl-icd libze1 libze-dev
      if [[ "$BACKEND" == "sycl" ]]; then
        if apt-cache show libze-intel-gpu1 >/dev/null 2>&1; then
          sudo apt-get install "${aflags[@]}" libze-intel-gpu1
        else
          warn "Package libze-intel-gpu1 is not in current apt repos (e.g. Debian 12); install Intel's compute-runtime repo for SYCL Level Zero GPU support"
        fi
        if [[ ! -f /etc/apt/sources.list.d/oneAPI.list || ! -f /usr/share/keyrings/oneapi-archive-keyring.gpg ]]; then
          info "Adding Intel oneAPI APT repository"
          curl -fsSL https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
            | gpg --batch --yes --dearmor \
            | sudo install -m 0644 /dev/stdin /usr/share/keyrings/oneapi-archive-keyring.gpg
          echo "deb [signed-by=/usr/share/keyrings/oneapi-archive-keyring.gpg] https://apt.repos.intel.com/oneapi all main" \
            | sudo tee /etc/apt/sources.list.d/oneAPI.list >/dev/null
          sudo apt-get update
        fi
        sudo apt-get install "${aflags[@]}" intel-oneapi-compiler-dpcpp-cpp \
          intel-oneapi-mkl-sycl-devel intel-oneapi-dnnl-devel
      fi
      ;;
    *)
      warn "Unsupported distro '$family' for automatic package install; ensure dependencies are installed manually."
      ;;
  esac
  pass "Dependency setup finished"
}

build_llama_cpp() {
  if [[ -d "$LLAMA_CPP_DIR/.git" ]]; then
    local branch dirty
    branch="$(git -C "$LLAMA_CPP_DIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")"
    dirty="$(git -C "$LLAMA_CPP_DIR" status --porcelain 2>/dev/null || true)"
    if [[ "$branch" == "master" && -z "$dirty" ]]; then
      info "Updating existing llama.cpp repo in $LLAMA_CPP_DIR"
      git -C "$LLAMA_CPP_DIR" pull --ff-only origin master
    else
      warn "Skipping git pull in $LLAMA_CPP_DIR (branch='${branch:-detached}', dirty=$([[ -n "$dirty" ]] && echo yes || echo no))"
    fi
  else
    info "Cloning ggml-org/llama.cpp into $LLAMA_CPP_DIR"
    git clone https://github.com/ggml-org/llama.cpp.git "$LLAMA_CPP_DIR"
  fi

  if [[ "$BACKEND" == "sycl" ]]; then
    if [[ ! -f "$ONEAPI_SETVARS" ]]; then
      fail "Intel oneAPI setvars.sh not found at $ONEAPI_SETVARS"
      return 1
    fi

    local oneapi_root sycl_dnn="OFF"
    oneapi_root="$(dirname "$ONEAPI_SETVARS")"
    if [[ -f "$oneapi_root/dnnl/latest/lib/cmake/dnnl/dnnl-config.cmake" ]]; then
      sycl_dnn="ON"
    else
      warn "Intel GPU oneDNN not found under $oneapi_root/dnnl; building SYCL with -DGGML_SYCL_DNN=OFF"
    fi

    info "Building llama.cpp with Intel SYCL (FP16, GGML_SYCL_DNN=$sycl_dnn)"
    # shellcheck disable=SC2016
    env -i HOME="$HOME" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
      bash --norc --noprofile -c '
        set -eo pipefail
        set +u
        source "$1" --force
        set -u
        cd "$2"
        rm -rf build-sycl
        cmake -S . -B build-sycl -G Ninja \
          -DCMAKE_BUILD_TYPE=Release \
          -DGGML_SYCL=ON \
          -DGGML_SYCL_F16=ON \
          -DGGML_SYCL_DNN="$3" \
          -DGGML_NATIVE=ON \
          -DCMAKE_C_COMPILER=icx \
          -DCMAKE_CXX_COMPILER=icpx
        cmake --build build-sycl -j --target llama-server llama-cli llama-bench
      ' _ "$ONEAPI_SETVARS" "$LLAMA_CPP_DIR" "$sycl_dnn"
    pass "Built SYCL llama.cpp in $LLAMA_CPP_DIR/build-sycl"
  else
    info "Building llama.cpp with Vulkan"
    rm -rf "$LLAMA_CPP_DIR/build"
    cmake -S "$LLAMA_CPP_DIR" -B "$LLAMA_CPP_DIR/build" -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DGGML_VULKAN=ON \
      -DGGML_NATIVE=ON
    cmake --build "$LLAMA_CPP_DIR/build" -j --target llama-server llama-cli llama-bench
    pass "Built Vulkan llama.cpp in $LLAMA_CPP_DIR/build"
  fi
}

download_model() {
  mkdir -p "$MODEL_DIR"
  if [[ -f "$MODEL_FILE" && -f "$MODEL_SPLIT2" && -f "$MMPROJ_FILE" ]]; then
    pass "Qwen4-35B-A3B ($QUANT + mmproj) already present in $MODEL_DIR"
    return 0
  fi

  local hf_cmd=()
  if command -v hf >/dev/null 2>&1 && hf download --help >/dev/null 2>&1; then
    hf_cmd=(hf)
  elif command -v uvx >/dev/null 2>&1; then
    hf_cmd=(uvx --from "huggingface_hub[hf_xet]" hf)
  elif command -v uv >/dev/null 2>&1; then
    hf_cmd=(uv tool run --from "huggingface_hub[hf_xet]" hf)
  else
    local venv_dir="${XDG_CACHE_HOME:-$HOME/.cache}/qwen4-hf-venv"
    info "Creating isolated venv at $venv_dir for huggingface_hub[hf_xet]"
    python3 -m venv "$venv_dir"
    "$venv_dir/bin/pip" install --quiet --upgrade "huggingface_hub[hf_xet]"
    hf_cmd=("$venv_dir/bin/hf")
  fi

  info "Downloading unsloth/Qwen4-35B-A3B-GGUF ($QUANT + mmproj-BF16.gguf)..."
  "${hf_cmd[@]}" download unsloth/Qwen4-35B-A3B-GGUF \
    "$QUANT/Qwen4-35B-A3B-$QUANT-00001-of-00002.gguf" \
    "$QUANT/Qwen4-35B-A3B-$QUANT-00002-of-00002.gguf" \
    "mmproj-BF16.gguf" \
    --local-dir "$MODEL_DIR"
  pass "Downloaded Qwen4-35B-A3B ($QUANT)"
}

upsert_env_override() {
  local file="$1" key="$2" val="$3"
  sudo touch "$file"
  printf '%s' "$val" | sudo python3 -c '
import sys
path, key = sys.argv[1], sys.argv[2]
val = sys.stdin.read()
with open(path, "r", encoding="utf-8") as f:
    lines = f.readlines()
found = False
out = []
for line in lines:
    if line.startswith(f"{key}="):
        out.append(f"{key}={val}\n")
        found = True
    else:
        out.append(line)
if not found:
    if out and not out[-1].endswith("\n"):
        out[-1] += "\n"
    out.append(f"{key}={val}\n")
with open(path, "w", encoding="utf-8") as f:
    f.writelines(out)
' "$file" "$key"
}

install_service() {
  local launcher_dst="/usr/local/bin/start-qwen4-${BACKEND}.sh"
  local unit_dst="/etc/systemd/system/qwen4-llama-server@.service"
  local env_file="/etc/default/qwen4-llama-server"
  local unit_name="qwen4-llama-server@${TARGET_USER}.service"

  info "Installing launcher $launcher_dst and systemd unit $unit_dst"
  sudo install -m 0755 "$SCRIPT_DIR/scripts/start-qwen4-sycl.sh" /usr/local/bin/start-qwen4-sycl.sh
  sudo install -m 0755 "$SCRIPT_DIR/scripts/start-qwen4-vulkan.sh" /usr/local/bin/start-qwen4-vulkan.sh
  sudo install -m 0644 "$SCRIPT_DIR/systemd/qwen4-llama-server@.service" "$unit_dst"

  if [[ "$BACKEND" == "vulkan" ]]; then
    sudo sed -i 's|start-qwen4-sycl.sh|start-qwen4-vulkan.sh|' "$unit_dst"
  fi

  # Propagate explicitly supplied overrides into /etc/default/qwen4-llama-server
  [[ -n "$EXPLICIT_LLAMA_CPP_DIR" ]] && upsert_env_override "$env_file" "LLAMA_CPP_DIR" "$LLAMA_CPP_DIR"
  [[ -n "$EXPLICIT_MODEL_DIR" ]] && upsert_env_override "$env_file" "MODEL_DIR" "$MODEL_DIR"
  [[ -n "$EXPLICIT_QUANT" ]] && upsert_env_override "$env_file" "QUANT" "$QUANT"
  [[ -n "$EXPLICIT_ONEAPI_SETVARS" ]] && upsert_env_override "$env_file" "ONEAPI_SETVARS" "$ONEAPI_SETVARS"
  [[ -n "$EXPLICIT_PORT" ]] && upsert_env_override "$env_file" "PORT" "$PORT"
  if [[ -n "$EXPLICIT_API_KEY" ]]; then
    sudo touch "$env_file"
    sudo chmod 600 "$env_file"
    upsert_env_override "$env_file" "API_KEY" "$API_KEY"
  fi

  sudo systemctl daemon-reload
  sudo systemctl enable "$unit_name"
  sudo systemctl restart "$unit_name"

  info "Waiting for $unit_name health at $API_URL/health ..."
  local ready=0
  for _ in $(seq 1 180); do
    if systemctl is-failed --quiet "$unit_name"; then
      fail "$unit_name entered failed state (check: journalctl -u $unit_name -n 50)"
      return 1
    fi
    if systemctl is-active --quiet "$unit_name" \
       && curl -fsS --max-time 2 "$API_URL/health" >/dev/null 2>&1; then
      ready=1
      break
    fi
    sleep 1
  done

  if [[ "$ready" == "1" ]]; then
    pass "$unit_name is active and healthy"
  else
    fail "Service did not become healthy within 180s (check: journalctl -u $unit_name -n 50)"
  fi
}

install_webui() {
  info "Setting up Podman Open WebUI + SearXNG stack"
  PORT="$PORT" API_KEY="$API_KEY" "$SCRIPT_DIR/scripts/setup-webui-podman.sh"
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
    if [[ ! -f "$ONEAPI_SETVARS" ]]; then
      fail "Intel oneAPI setvars.sh not found at $ONEAPI_SETVARS"
    else
      local dev_out
      # shellcheck disable=SC2016
      dev_out="$(env -i HOME="$HOME" \
        XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}" \
        ONEAPI_DEVICE_SELECTOR="${ONEAPI_DEVICE_SELECTOR:-level_zero:0}" \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        bash --norc --noprofile -c '
          set +euo pipefail
          source "$1" --force >/dev/null 2>&1
          "$2" --list-devices
        ' _ "$ONEAPI_SETVARS" "$build_dir/bin/llama-cli" 2>&1 || true)"
      if echo "$dev_out" | grep -qi "SYCL0"; then
        pass "SYCL device detected: $(echo "$dev_out" | grep -i SYCL0 | head -n 1)"
      else
        fail "SYCL0 device not detected by llama-cli --list-devices"
        echo "$dev_out" | tail -n 10
      fi
    fi
  else
    local dev_out
    dev_out="$("$build_dir/bin/llama-cli" --list-devices 2>&1 || true)"
    if echo "$dev_out" | grep -qi "Vulkan0"; then
      pass "Vulkan device detected: $(echo "$dev_out" | grep -i Vulkan0 | head -n 1)"
    else
      fail "Vulkan0 device not detected by llama-cli --list-devices"
      echo "$dev_out" | tail -n 10
    fi
  fi

  if [[ -f "$MODEL_FILE" && -f "$MODEL_SPLIT2" ]]; then
    pass "Model files present: $MODEL_FILE (+ split 2 engram)"
  else
    fail "Model split(s) missing in $MODEL_DIR/$QUANT"
  fi

  if [[ -f "$MMPROJ_FILE" ]]; then
    pass "Vision projector present: $MMPROJ_FILE"
  else
    warn "Vision projector missing: $MMPROJ_FILE (text-only mode)"
  fi

  if curl -fsS --max-time 5 "$API_URL/health" >/dev/null 2>&1; then
    pass "API health endpoint reachable: $API_URL/health"
    if ! command -v python3 >/dev/null 2>&1; then
      warn "python3 not installed; skipping JSON inference stats parse"
    else
      local curl_headers=(-H 'Content-Type: application/json')
      if [[ -n "$API_KEY" ]]; then
        curl_headers+=(-H "Authorization: Bearer $API_KEY")
      fi
      local resp
      resp="$(curl -fsS --max-time 60 "$API_URL/v1/chat/completions" \
        "${curl_headers[@]}" \
        -d '{"model":"qwen4-35b-a3b","messages":[{"role":"user","content":"Write a 10-line Python quicksort function."}],"temperature":0,"max_tokens":128,"chat_template_kwargs":{"enable_thinking":false}}' || true)"
      if [[ -n "$resp" ]]; then
        local stats
        stats="$(printf '%s' "$resp" | python3 -c '
import json, sys
d = json.load(sys.stdin)
choices = d.get("choices") or []
msg = choices[0].get("message", {}) if choices else {}
if not (msg.get("content") or msg.get("reasoning_content")):
    sys.exit(1)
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
          fail "Inference response missing choices/content or invalid JSON"
        fi
      else
        fail "Live inference request failed"
      fi
    fi
  else
    warn "Server is not currently running at $API_URL (start via ./scripts/start-qwen4-${BACKEND}.sh or --enable-service)"
  fi

  # Verify Podman Open WebUI + SearXNG if enabled or already active
  if [[ "$ENABLE_WEBUI" == "1" ]] || systemctl --user is-active --quiet qwen4-open-webui.service 2>/dev/null; then
    local searx_resp
    searx_resp="$(curl -fsS --max-time 10 "$SEARXNG_URL/search?q=linux+kernel&format=json" 2>/dev/null || true)"
    if [[ "$searx_resp" == *'"results"'* ]]; then
      pass "SearXNG JSON web search verified: $SEARXNG_URL"
    else
      fail "SearXNG JSON search failed at $SEARXNG_URL"
    fi
    if curl -fsS --max-time 10 "$WEBUI_URL/api/version" >/dev/null 2>&1; then
      pass "Open WebUI reachable: $WEBUI_URL"
    else
      fail "Open WebUI not reachable at $WEBUI_URL"
    fi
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
    if [[ "$ENABLE_WEBUI" == "1" ]]; then
      install_webui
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
