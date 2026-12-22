# Qwen4-35B-A3B on Linux with Intel Arc Pro B70

Fast, local setup for **Qwen4-35B-A3B** (35B MoE, 3B active, vision + 1M native context) on an **Intel Arc Pro B70 (32 GB VRAM)** using `llama.cpp` with **Intel SYCL (FP16 + oneDNN)** and **built-in MTP speculative decoding**.

Includes a zero-oneAPI **Vulkan** fallback if you prefer stock Mesa drivers over maximum throughput.

## Verified Hardware & Benchmarks

Tested on **Fedora Linux 45** (Kernel 7.3.6, Mesa 26.2.8, Intel oneAPI 2026.3, Xeon w5-3435X, 64 GB RAM, **Intel Arc Pro B70 32 GB**), running `unsloth/Qwen4-35B-A3B-GGUF` (`UD-Q4_K_XL`, 65K context, `f16` KV cache, engram on CPU, vision projector on CPU):

| Backend & Speculative Mode | `pp2048` (tok/s) | Code (tok/s) | Prose (tok/s) | Thinking (tok/s) |
| --- | ---: | ---: | ---: | ---: |
| **SYCL FP16 + Built-in MTP (`n-max=4`)** *(Recommended)* | **2,185** | **107.7** | **95.3** | **97.6** |
| SYCL FP16 Baseline (no MTP) | 2,185 | 77.4 | 80.9 | 80.7 |
| Vulkan + Built-in MTP (`n-max=3`) *(Easy fallback)* | 1,226 | 106.2 | 76.2 | 81.8 |
| Vulkan Baseline (no MTP) | 1,226 | 68.4 | 68.5 | 65.9 |

- **VRAM used:** ~26.0 GiB / 31.9 GiB (~5.9 GiB free headroom at 65K context)
- **Host RAM RSS:** ~1.5-2.3 GiB (including `mmproj-BF16.gguf` vision projector on CPU)
- **Warm startup time:** ~11-25 seconds (first SYCL run compiles and caches GPU kernels once)

## Quick Start (Automated)

Supports **Fedora**, **Arch Linux**, and **Ubuntu/Debian**:

```bash
git clone https://github.com/ChrisTitusTech/qwen4-intelb70-setup.git
cd qwen4-intelb70-setup

# Install dependencies, build llama.cpp (SYCL), download UD-Q4_K_XL + vision, and start service
./setup.sh --enable-service --yes
```

Prefer **Vulkan** (no Intel oneAPI toolkit download, stock Mesa drivers)?

```bash
./setup.sh --backend vulkan --enable-service --yes
```

Verify the live stack at any time:

```bash
./setup.sh --verify-only
```

> **Note:** If `setup.sh` adds your user to the `render`/`video` groups for the first time, log out and back in before starting the server.

## Manual Install (Step-by-Step)

### 1. Install Dependencies

Ensure your user has GPU access:

```bash
sudo usermod -aG render,video "$USER"
```

**Fedora:**

```bash
sudo dnf install -y git cmake ninja-build gcc gcc-c++ libcurl-devel \
  intel-compute-runtime intel-level-zero intel-opencl clinfo nvtop \
  mesa-vulkan-drivers vulkan-loader-devel vulkan-headers glslc spirv-headers-devel \
  oneapi-level-zero oneapi-level-zero-devel

# Intel oneAPI repository (for SYCL max throughput)
sudo tee /etc/yum.repos.d/oneAPI.repo >/dev/null <<'EOF'
[oneAPI]
name=Intel oneAPI repository
baseurl=https://yum.repos.intel.com/oneapi
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=https://yum.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB
EOF

sudo dnf install -y intel-oneapi-compiler-dpcpp-cpp intel-oneapi-mkl-sycl-devel intel-oneapi-dnnl-devel
```

**Arch Linux:**

```bash
sudo pacman -S --needed base-devel git cmake ninja curl \
  intel-compute-runtime level-zero-loader level-zero-headers \
  vulkan-intel vulkan-headers shaderc spirv-headers clinfo nvtop \
  intel-oneapi-dpcpp-cpp intel-oneapi-mkl intel-oneapi-mkl-sycl onednn
```

**Ubuntu / Debian:**

```bash
sudo apt-get update
sudo apt-get install -y build-essential git cmake ninja-build curl \
  libcurl4-openssl-dev pkg-config clinfo nvtop \
  mesa-vulkan-drivers libvulkan-dev glslc spirv-headers \
  intel-opencl-icd libze1 libze-dev

# Intel oneAPI repository (for SYCL max throughput)
curl -fsSL https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
  | sudo gpg --dearmor -o /usr/share/keyrings/oneapi-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/oneapi-archive-keyring.gpg] https://apt.repos.intel.com/oneapi all main" \
  | sudo tee /etc/apt/sources.list.d/oneAPI.list >/dev/null
sudo apt-get update
sudo apt-get install -y intel-oneapi-compiler-dpcpp-cpp intel-oneapi-mkl-sycl-devel intel-oneapi-dnnl-devel
```

### 2. Build `llama.cpp`

Qwen4-35B-A3B requires current `ggml-org/llama.cpp` `master`.

**SYCL (Max tokens/sec):**

```bash
git clone https://github.com/ggml-org/llama.cpp.git ~/llama.cpp
cd ~/llama.cpp

# Run in a clean shell so custom ps/ls/cd aliases do not break setvars.sh
env -i HOME="$HOME" PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
  bash --norc --noprofile -c '
    source /opt/intel/oneapi/setvars.sh --force
    cmake -S . -B build-sycl -G Ninja \
      -DCMAKE_BUILD_TYPE=Release \
      -DGGML_SYCL=ON -DGGML_SYCL_F16=ON -DGGML_SYCL_DNN=ON -DGGML_NATIVE=ON \
      -DCMAKE_C_COMPILER=icx -DCMAKE_CXX_COMPILER=icpx
    cmake --build build-sycl -j --target llama-server llama-cli llama-bench
  '
```

**Vulkan (Alternative -- no oneAPI needed):**

```bash
git clone https://github.com/ggml-org/llama.cpp.git ~/llama.cpp
cd ~/llama.cpp
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DGGML_VULKAN=ON -DGGML_NATIVE=ON
cmake --build build -j --target llama-server llama-cli llama-bench
```

### 3. Download Qwen4-35B-A3B (`UD-Q4_K_XL`)

```bash
mkdir -p ~/models/qwen4-35b-a3b
uvx --from "huggingface_hub[hf_xet]" hf download unsloth/Qwen4-35B-A3B-GGUF \
  UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00001-of-00002.gguf \
  UD-Q4_K_XL/Qwen4-35B-A3B-UD-Q4_K_XL-00002-of-00002.gguf \
  mmproj-BF16.gguf \
  --local-dir ~/models/qwen4-35b-a3b
```

### 4. Start the Server

Run directly from this repo:

```bash
./scripts/start-qwen4-sycl.sh
# or for Vulkan:
# ./scripts/start-qwen4-vulkan.sh
```

Or install as a persistent `systemd` service (auto-starts on boot):

```bash
sudo install -m 0755 scripts/start-qwen4-sycl.sh /usr/local/bin/start-qwen4-sycl.sh
sudo install -m 0644 systemd/qwen4-llama-server@.service /etc/systemd/system/qwen4-llama-server@.service
sudo systemctl daemon-reload
sudo systemctl enable --now "qwen4-llama-server@${USER}.service"
```

Override defaults (`HOST`, `PORT`, `CTX_SIZE`, `KV_TYPE`, `ENABLE_VISION`, `MODEL_PATH`) via `/etc/default/qwen4-llama-server` (for example, set `HOST=127.0.0.1` to restrict access to localhost only).

## Using the Model

By default, the server binds to `0.0.0.0:11434` (reachable locally and over your LAN):

- **Built-in Web Chat UI:** Open `http://127.0.0.1:11434` locally or `http://<host-ip>:11434` from another device on your network.
- **OpenAI-Compatible API:** Point Open WebUI, Continue (VS Code), OpenCode, or any OpenAI client to:
  - **Base URL:** `http://127.0.0.1:11434/v1` (or `http://<host-ip>:11434/v1` over LAN)
  - **Model:** `qwen4-35b-a3b`
  - **API Key:** `local` (any non-empty string)

Quick API test:

```bash
curl -s http://127.0.0.1:11434/v1/chat/completions \
  -H 'Content-Type: application/json' \
  -d '{
    "model": "qwen4-35b-a3b",
    "messages": [{"role": "user", "content": "Write a 10-line Python quicksort function."}],
    "temperature": 1.0,
    "top_p": 0.95,
    "top_k": 20
  }' | jq -r '.choices[0].message.content'
```

### Recommended Qwen4 Sampling Presets

- **Thinking / Agentic / Coding (default):** `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`
- **Non-thinking (fast replies):** pass `"chat_template_kwargs": {"enable_thinking": false}` with `temperature=0.7`, `top_p=0.80`, `top_k=20`, `presence_penalty=1.5`

## Why These Flags Matter

- **`--load-mode none --lazy-mode on -ot per_layer_token_embd=CPU`**: Qwen4 stores a 20.5B-parameter per-layer n-gram table ("engram") in split 2 (`-00002-of-00002.gguf`). Keeping it on CPU/NVMe saves ~11 GB of VRAM, while `--load-mode none` streams the 23 GiB weights straight into VRAM without locking 24 GB of host RAM page cache (keeping host RSS under ~2.3 GB and startup under 25s even on busy workstations).
- **`--spec-type draft-mtp --spec-draft-n-max 4`**: Activates Qwen4's embedded Multi-Token Prediction head (zero extra download), boosting decode speed from ~77-81 tok/s to **95-108 tok/s** losslessly.
- **SYCL Tuning Env Vars**: `SYCL_CACHE_PERSISTENT=1` caches compiled GPU kernels across restarts; `GGML_SYCL_ENABLE_GRAPH=1`, `GGML_SYCL_SPARSE_FA=1`, and `GGML_SYCL_LIGHTNING_INDEXER=1` reduce launch overhead and accelerate Qwen4's sparse attention layers.
- **`--mmproj ... --no-mmproj-offload`**: Enables multimodal image understanding on CPU so all 32 GB of VRAM stays dedicated to model weights and KV cache.

## Monitoring & Logs

```bash
nvtop                                              # Live Arc Pro B70 GPU & VRAM usage
systemctl status "qwen4-llama-server@${USER}"      # Service status
journalctl -u "qwen4-llama-server@${USER}" -f      # Live server logs & tok/s timings
```

## Repository Layout

```text
.
|-- README.md
|-- setup.sh                           # Distro-aware installer, builder, downloader, and verifier
|-- scripts/
|   |-- start-qwen4-sycl.sh            # Max-throughput SYCL FP16 + MTP launcher
|   `-- start-qwen4-vulkan.sh          # Zero-oneAPI Vulkan + MTP fallback launcher
`-- systemd/
    `-- qwen4-llama-server@.service    # Persistent systemd template service
```
