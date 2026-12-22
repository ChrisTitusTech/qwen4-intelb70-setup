# Qwen4-35B-A3B on Linux with Intel Arc Pro B70

Fast, local setup for **Qwen4-35B-A3B** (35B MoE, 3B active, vision + 1M native context) on an **Intel Arc Pro B70 (32 GB VRAM)** using `llama.cpp` with **Intel SYCL (FP16 + oneDNN)** and **built-in MTP speculative decoding**.

Includes:
- A zero-oneAPI **Vulkan** fallback if you prefer stock Mesa drivers.
- Rootless **Podman** Quadlets for **Open WebUI + SearXNG** so Qwen4 can search the live internet with zero API keys.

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
- **Warm startup time:** ~11-30 seconds (first SYCL run compiles and caches GPU kernels once)

## Quick Start (Automated)

Supports **Fedora**, **Arch Linux**, and **Ubuntu/Debian** (run as your normal user, not `sudo`):

```bash
git clone https://github.com/ChrisTitusTech/qwen4-intelb70-setup.git
cd qwen4-intelb70-setup

# Install deps, build llama.cpp (SYCL), download Qwen4 + vision, start systemd service + Open WebUI/SearXNG (Podman)
./setup.sh --enable-service --enable-webui --yes
```

Prefer **Vulkan** (no Intel oneAPI toolkit download, stock Mesa drivers)?

```bash
./setup.sh --backend vulkan --enable-service --enable-webui --yes
```

Verify the live stack at any time:

```bash
./setup.sh --verify-only                 # SYCL stack
./setup.sh --backend vulkan --verify-only # Vulkan stack
```

> **Notes:**
> - If `setup.sh` adds your user to the `render`/`video` groups for the first time, log out and back in for interactive CLI access (the systemd service already grants `render`/`video`).
> - Port `11434` is Ollama's default port. Stop/disable Ollama (`sudo systemctl disable --now ollama`) or pass `PORT=8081 ./setup.sh --enable-service --enable-webui` (which updates both `qwen4-llama-server` and Open WebUI's `~/.config/qwen4/open-webui.env`).

## Real-Time Internet Search (Open WebUI + SearXNG via Podman)

`llama-server` itself runs offline. To give Qwen4-35B-A3B live web search and real-time information with no API keys, run the included rootless **Podman Quadlets**:

```bash
./scripts/setup-webui-podman.sh
```

What this installs and auto-starts on boot (`systemd --user` + `loginctl enable-linger`):
- **SearXNG (`qwen4-searxng.service`):** Local metasearch engine with JSON API enabled and rate-limiter disabled for local calls, using a freshly generated secret in `~/.config/qwen4/searxng.env` (mode `600`).
- **Open WebUI (`qwen4-open-webui.service`):** Chat UI on **port 3000** (`http://127.0.0.1:3000` or `http://<host-ip>:3000`) pre-wired via `~/.config/qwen4/open-webui.env` to `http://host.containers.internal:11434/v1` and `http://qwen4-searxng:8080/search?q=<query>&format=json`.

> **First-run security note:** Open WebUI grants Admin rights to the first account registered. Open `http://127.0.0.1:3000` right after setup to create your Admin account. On untrusted networks, change `PublishPort=127.0.0.1:3000:8080` in `~/.config/containers/systemd/qwen4-open-webui.container` and run `systemctl --user daemon-reload && systemctl --user restart qwen4-open-webui`.

In Open WebUI, **Web Search** (SearXNG) and **Firecrawl MCP** (`https://mcp.firecrawl.dev/v2/mcp`, keyless tier exposing `firecrawl_search`, `firecrawl_scrape`, and `firecrawl_parse`) are pre-enabled by default for `qwen4-35b-a3b` via `DEFAULT_MODEL_METADATA` (`defaultFeatureIds: ["web_search"]`, `toolIds: ["server:mcp:firecrawl"]`). To unlock higher Firecrawl limits and additional tools, pass `FIRECRAWL_API_KEY=fc-... ./scripts/setup-webui-podman.sh` or set Auth to **Bearer** under **Admin Panel -> Settings -> Integrations -> Firecrawl**. You can toggle Web Search or Firecrawl per-chat using the **+** menu in the message bar.

Manage the Podman services:

```bash
systemctl --user status qwen4-searxng qwen4-open-webui
systemctl --user restart qwen4-searxng qwen4-open-webui
podman ps
```

## Adding MCP Servers (Open WebUI)

Open WebUI natively connects to **Streamable HTTP MCP** servers, and `llama-server` runs with `--jinja` so Qwen4-35B-A3B calls MCP tools natively.

**Firecrawl MCP** (`https://mcp.firecrawl.dev/v2/mcp`) is pre-configured out of the box (keyless tier: `firecrawl_search`, `firecrawl_scrape`, `firecrawl_parse`). To add a Firecrawl API key for higher limits and extra tools, edit **Firecrawl** under **Admin Panel -> Settings -> Integrations** (set Auth to **Bearer** and paste your `fc-...` key) or run `FIRECRAWL_API_KEY=fc-... ./scripts/setup-webui-podman.sh`.

### Add Another MCP Server in the UI

1. Open **Admin Panel -> Settings -> Integrations** and click **`+`** to add a connector.
2. Set **Type** to **MCP (Streamable HTTP)**, enter the server **URL**, pick **Auth** (`None`, `Bearer`, or `OAuth 2.1`), set an **ID** (for example `my-mcp`) and **Name**, then click **Verify** and **Save**.
3. Hard-refresh the page (`Ctrl+Shift+R`) so the browser loads the new tool list.
4. Enable it per chat from the **`+`** menu in the message bar, or make it default for every new chat under **Workspace -> Models -> Qwen4-35B-A3B -> Tools**.

### Add MCP Servers Declaratively (Fresh Installs)

Pre-seed additional MCP servers via `TOOL_SERVER_CONNECTIONS` in `~/.config/qwen4/open-webui.env`:

```json
[
  {
    "url": "https://mcp.firecrawl.dev/v2/mcp",
    "path": "",
    "type": "mcp",
    "auth_type": "none",
    "headers": null,
    "key": "",
    "config": {"enable": true},
    "info": {"id": "firecrawl", "name": "Firecrawl"}
  }
]
```

Attach them by default to new chats by listing `"server:mcp:<id>"` inside `DEFAULT_MODEL_METADATA`'s `toolIds` array in [qwen4-open-webui.container](podman/quadlet/qwen4-open-webui.container).

Quick test prompt in a new chat:
> `Use firecrawl_search to find the latest llama.cpp release on GitHub.`

## Manual Install (Step-by-Step)

### 1. Install Dependencies

Ensure your user has GPU access:

```bash
sudo usermod -aG render,video "$USER"
```

**Fedora:**

```bash
sudo dnf install -y git cmake ninja-build gcc gcc-c++ curl libcurl-devel \
  pkgconf-pkg-config python3 podman openssl \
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
sudo pacman -S --needed base-devel git cmake ninja curl python podman openssl \
  intel-compute-runtime level-zero-loader level-zero-headers \
  vulkan-intel vulkan-headers shaderc spirv-headers clinfo nvtop \
  intel-oneapi-dpcpp-cpp intel-oneapi-mkl intel-oneapi-mkl-sycl
```

*(Note: Arch `extra/onednn` is CPU-only. On Arch, pass `-DGGML_SYCL_DNN=OFF` in Step 2 unless you install Intel's GPU-enabled oneDNN.)*

**Ubuntu / Debian:**

```bash
sudo apt-get update
sudo apt-get install -y build-essential git cmake ninja-build curl ca-certificates gnupg \
  libcurl4-openssl-dev pkg-config python3 python3-venv podman openssl clinfo nvtop \
  mesa-vulkan-drivers libvulkan-dev glslc spirv-headers \
  intel-opencl-icd libze1 libze-dev libze-intel-gpu1

# Intel oneAPI repository (for SYCL max throughput)
curl -fsSL https://apt.repos.intel.com/intel-gpg-keys/GPG-PUB-KEY-INTEL-SW-PRODUCTS.PUB \
  | gpg --batch --yes --dearmor \
  | sudo install -m 0644 /dev/stdin /usr/share/keyrings/oneapi-archive-keyring.gpg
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
# On Arch without Intel GPU oneDNN, set -DGGML_SYCL_DNN=OFF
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
cmake -S ~/llama.cpp -B ~/llama.cpp/build -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DGGML_VULKAN=ON -DGGML_NATIVE=ON
cmake --build ~/llama.cpp/build -j --target llama-server llama-cli llama-bench
```

### 3. Download Qwen4-35B-A3B (`UD-Q4_K_XL`)

```bash
mkdir -p ~/models/qwen4-35b-a3b
python3 -m venv ~/.cache/qwen4-hf-venv
~/.cache/qwen4-hf-venv/bin/pip install -U "huggingface_hub[hf_xet]"

~/.cache/qwen4-hf-venv/bin/hf download unsloth/Qwen4-35B-A3B-GGUF \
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
sudo install -m 0755 scripts/start-qwen4-vulkan.sh /usr/local/bin/start-qwen4-vulkan.sh
sudo install -m 0644 systemd/qwen4-llama-server@.service /etc/systemd/system/qwen4-llama-server@.service
# If using Vulkan instead of SYCL, switch the launcher:
# sudo sed -i 's|start-qwen4-sycl.sh|start-qwen4-vulkan.sh|' /etc/systemd/system/qwen4-llama-server@.service
sudo systemctl daemon-reload
sudo systemctl enable "qwen4-llama-server@${USER}.service"
sudo systemctl restart "qwen4-llama-server@${USER}.service"
```

Override defaults (`HOST`, `PORT`, `API_KEY`, `QUANT`, `MODEL_DIR`, `CTX_SIZE`, `KV_TYPE`, `ENABLE_VISION`, `ONEAPI_DEVICE_SELECTOR`) in `/etc/default/qwen4-llama-server`:
- **Security note:** The default `HOST=0.0.0.0` exposes `llama-server` on your LAN with no authentication. On untrusted networks, set `API_KEY=<secret>` (and `sudo chmod 600 /etc/default/qwen4-llama-server`) plus firewall rules; if using Open WebUI, put the matching `OPENAI_API_KEY` and `OPENAI_API_BASE_URL` in `~/.config/qwen4/open-webui.env` (and update Admin Settings -> Connections in Open WebUI if already initialized). Note that setting `HOST=127.0.0.1` restricts `llama-server` to host loopback and blocks containerized Open WebUI access via `host.containers.internal`.
- **Paths & `PrivateTmp`:** Store models and builds under your home directory or persistent storage (not `/tmp` or `/var/tmp`, which are isolated by `PrivateTmp=true` in the systemd unit).
- **Dual Intel GPU (iGPU + Arc B70):** Run `llama-cli --list-devices` and set `ONEAPI_DEVICE_SELECTOR=level_zero:1` if your iGPU is device 0.

## Using the Model

- **Open WebUI (with live SearXNG web search):** `http://127.0.0.1:3000` or `http://<host-ip>:3000`
- **Built-in `llama.cpp` Web Chat UI (offline, zero overhead):** `http://127.0.0.1:11434` or `http://<host-ip>:11434`
- **OpenAI-Compatible API:** Point Continue (VS Code), OpenCode, Zed, or any OpenAI client to:
  - **Base URL:** `http://127.0.0.1:11434/v1` (or `http://<host-ip>:11434/v1` over LAN)
  - **Model:** `qwen4-35b-a3b`
  - **API Key:** `local` (or your configured `API_KEY`)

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
  }' | python3 -c 'import json,sys; print(json.load(sys.stdin)["choices"][0]["message"]["content"])'
```

### Recommended Qwen4 Sampling Presets

- **Thinking / Agentic / Coding (default):** `temperature=1.0`, `top_p=0.95`, `top_k=20`, `min_p=0.0`
- **Non-thinking (fast replies):** pass `"chat_template_kwargs": {"enable_thinking": false}` with `temperature=0.7`, `top_p=0.80`, `top_k=20`, `presence_penalty=1.5`

## Why These Flags Matter

- **`--load-mode none --lazy-mode on -ot per_layer_token_embd=CPU`**: Qwen4 stores a 20.5B-parameter per-layer n-gram table ("engram") in split 2 (`-00002-of-00002.gguf`). Keeping it on CPU/NVMe saves ~11 GB of VRAM, while `--load-mode none` streams the 23 GiB weights straight into VRAM without locking 24 GB of host RAM page cache (keeping host RSS under ~2.3 GB and startup under 30s even on busy workstations).
- **`--spec-type draft-mtp --spec-draft-n-max 4`**: Activates Qwen4's embedded Multi-Token Prediction head (zero extra download), boosting decode speed from ~77-81 tok/s to **95-108 tok/s** losslessly.
- **SYCL Tuning Env Vars**: `SYCL_CACHE_PERSISTENT=1` caches compiled GPU kernels across restarts; `GGML_SYCL_ENABLE_GRAPH=1`, `GGML_SYCL_SPARSE_FA=1`, and `GGML_SYCL_LIGHTNING_INDEXER=1` reduce launch overhead and accelerate Qwen4's sparse attention layers.
- **`--mmproj ... --no-mmproj-offload`**: Enables multimodal image understanding on CPU so all 32 GB of VRAM stays dedicated to model weights and KV cache.

## Monitoring & Logs

```bash
nvtop                                                       # Live Arc Pro B70 GPU & VRAM usage
systemctl status "qwen4-llama-server@${USER}"               # Model server status
journalctl -u "qwen4-llama-server@${USER}" -f               # Live model logs & tok/s timings
systemctl --user status qwen4-searxng qwen4-open-webui      # Podman web UI & SearXNG status
```

## Repository Layout

```text
.
|-- README.md
|-- setup.sh                                # Distro-aware installer, builder, downloader, and verifier
|-- podman/
|   |-- quadlet/
|   |   |-- qwen4.network                   # Dedicated rootless Podman network
|   |   |-- qwen4-open-webui-data.volume    # Persistent Open WebUI database volume
|   |   |-- qwen4-searxng.container         # SearXNG Quadlet (autostarts on boot)
|   |   `-- qwen4-open-webui.container      # Open WebUI Quadlet pre-wired to llama-server + SearXNG
|   `-- searxng/
|       `-- settings.yml                    # SearXNG config (HTML + JSON enabled, local limiter off)
|-- scripts/
|   |-- setup-webui-podman.sh               # Installs & starts the Podman Open WebUI + SearXNG Quadlets
|   |-- start-qwen4-sycl.sh                 # Max-throughput SYCL FP16 + MTP launcher
|   `-- start-qwen4-vulkan.sh               # Zero-oneAPI Vulkan + MTP fallback launcher
`-- systemd/
    `-- qwen4-llama-server@.service         # Hardened persistent systemd template service
```
