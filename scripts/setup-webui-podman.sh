#!/usr/bin/env bash
set -euo pipefail

# Install and start rootless Podman Quadlets for Open WebUI + SearXNG
# Wired directly to the local Qwen4 llama-server.

if [[ "$EUID" -eq 0 ]]; then
  echo "ERROR: Run setup-webui-podman.sh as your normal user (not via sudo)." >&2
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_USER="${USER:-$(id -un)}"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"

QUADLET_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/containers/systemd"
CONFIG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/qwen4"
SEARXNG_DIR="$CONFIG_DIR/searxng"
SEARXNG_ENV="$CONFIG_DIR/searxng.env"
WEBUI_ENV="$CONFIG_DIR/open-webui.env"

LLAMA_PORT="${LLAMA_PORT:-${PORT:-11434}}"
EXPLICIT_API_KEY="${API_KEY:-}"
EXPLICIT_FIRECRAWL_KEY="${FIRECRAWL_API_KEY:-}"
FIRECRAWL_MCP_URL="${FIRECRAWL_MCP_URL:-https://mcp.firecrawl.dev/v2/mcp}"

for cmd in podman curl openssl systemctl; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "ERROR: Required command '$cmd' is not installed." >&2
    exit 1
  fi
done

if ! systemctl --user show-environment >/dev/null 2>&1; then
  echo "ERROR: systemd user session bus is unavailable (check XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR or log in via systemd-logind)." >&2
  exit 1
fi

mkdir -p "$QUADLET_DIR" "$SEARXNG_DIR"
install -m 0644 "$REPO_DIR/podman/searxng/settings.yml" "$SEARXNG_DIR/settings.yml"

if [[ ! -f "$SEARXNG_ENV" ]]; then
  secret="$(openssl rand -hex 32)"
  (
    umask 077
    printf 'SEARXNG_SECRET=%s\n' "$secret" > "$SEARXNG_ENV"
  )
fi
chmod 600 "$SEARXNG_ENV"

webui_api_key="local"
if [[ -n "$EXPLICIT_API_KEY" ]]; then
  webui_api_key="$EXPLICIT_API_KEY"
elif [[ -f "$WEBUI_ENV" ]]; then
  existing_key="$(sed -n 's/^OPENAI_API_KEY=//p' "$WEBUI_ENV" | head -n 1)"
  [[ -n "$existing_key" ]] && webui_api_key="$existing_key"
fi

tool_servers_json=""
if [[ -z "$EXPLICIT_FIRECRAWL_KEY" && -f "$WEBUI_ENV" ]]; then
  tool_servers_json="$(sed -n 's/^TOOL_SERVER_CONNECTIONS=//p' "$WEBUI_ENV" | head -n 1)"
fi
if [[ -z "$tool_servers_json" ]]; then
  tool_servers_json="$(printf '%s' "$EXPLICIT_FIRECRAWL_KEY" | python3 -c '
import json, sys
url = sys.argv[1]
key = sys.stdin.read()
conn = {
    "url": url,
    "path": "",
    "type": "mcp",
    "auth_type": "bearer" if key else "none",
    "headers": None,
    "key": key,
    "config": {"enable": True},
    "info": {
        "id": "firecrawl",
        "name": "Firecrawl",
        "description": "Firecrawl MCP server for web search, page scraping, and document parsing",
    },
}
print(json.dumps([conn], separators=(",", ":")))
' "$FIRECRAWL_MCP_URL")"
fi

(
  umask 077
  cat > "$WEBUI_ENV" <<EOF
OPENAI_API_BASE_URL=http://host.containers.internal:${LLAMA_PORT}/v1
OPENAI_API_KEY=${webui_api_key}
TOOL_SERVER_CONNECTIONS=${tool_servers_json}
EOF
)
chmod 600 "$WEBUI_ENV"

install -m 0644 "$REPO_DIR/podman/quadlet/qwen4.network" "$QUADLET_DIR/qwen4.network"
install -m 0644 "$REPO_DIR/podman/quadlet/qwen4-open-webui-data.volume" "$QUADLET_DIR/qwen4-open-webui-data.volume"
install -m 0644 "$REPO_DIR/podman/quadlet/qwen4-searxng.container" "$QUADLET_DIR/qwen4-searxng.container"
install -m 0644 "$REPO_DIR/podman/quadlet/qwen4-open-webui.container" "$QUADLET_DIR/qwen4-open-webui.container"

# Ensure user services start at boot without needing an interactive login
if command -v loginctl >/dev/null 2>&1; then
  linger="$(loginctl show-user "$TARGET_USER" -p Linger --value 2>/dev/null || echo no)"
  if [[ "$linger" != "yes" ]]; then
    loginctl enable-linger "$TARGET_USER" 2>/dev/null || sudo loginctl enable-linger "$TARGET_USER"
  fi
fi

echo "Pulling Podman images (searxng + open-webui)..."
podman pull docker.io/searxng/searxng:latest
podman pull ghcr.io/open-webui/open-webui:main

systemctl --user daemon-reload
systemctl --user restart qwen4-searxng.service
systemctl --user restart qwen4-open-webui.service

echo "Waiting for SearXNG and Open WebUI..."
ready=0
for _ in $(seq 1 90); do
  if systemctl --user is-failed --quiet qwen4-searxng.service \
     || systemctl --user is-failed --quiet qwen4-open-webui.service; then
    echo "ERROR: A Podman service entered failed state (check: journalctl --user -u qwen4-searxng -u qwen4-open-webui -n 50)" >&2
    exit 1
  fi
  if curl -fsS --max-time 2 "http://127.0.0.1:8080/healthz" >/dev/null 2>&1 \
     && curl -fsS --max-time 2 "http://127.0.0.1:3000/api/version" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done

systemctl --user --no-pager status qwen4-searxng.service qwen4-open-webui.service | grep -E '(\.service - |Loaded:|Active:)' || true

if [[ "$ready" != "1" ]]; then
  echo "ERROR: SearXNG or Open WebUI did not become ready within 180s (check: journalctl --user -u qwen4-searxng -u qwen4-open-webui -n 50)" >&2
  exit 1
fi
