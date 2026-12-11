#!/bin/bash
# Share Gautam with ChatGPT for as long as this runs: a private tunnel to this Mac + Gautam in web mode.
#   1. once:  brew install cloudflared
#   2. each time: activate your Python environment (e.g. mypy313), then  bash scripts/chatgpt.sh
#   3. paste the printed URL into ChatGPT (Settings > Apps & Connectors > Advanced > Developer mode; Create).
# Ctrl-C stops both. The quick-tunnel address changes every run, so update the connector each time.
# The secret in the URL is the only lock: anyone with the full URL can search your library. Keep it private.
set -euo pipefail
G="$(cd "$(dirname "$0")/.." && pwd)"
PORT="${PORT:-8765}"
export GAUTAM_CONFIG="${GAUTAM_CONFIG:-$G/gautam.toml}"
command -v cloudflared >/dev/null || { echo "Install the tunnel tool first:  brew install cloudflared"; exit 1; }
MCP="$(command -v gautam-mcp || true)"
[ -n "$MCP" ] || { echo "gautam-mcp not found: activate the Python environment Gautam is installed in."; exit 1; }
PY="$(dirname "$MCP")/python"

LOG="$(mktemp)"
cloudflared tunnel --url "http://127.0.0.1:$PORT" --no-autoupdate >"$LOG" 2>&1 &
TUN=$!
trap 'kill $TUN 2>/dev/null || true' EXIT
URL=""
for _ in $(seq 1 40); do
  URL="$(grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' "$LOG" | head -1 || true)"
  [ -n "$URL" ] && break
  sleep 1
done
[ -n "$URL" ] || { echo "The tunnel did not start; its log: $LOG"; exit 1; }

TOKEN_FILE="$("$PY" -c 'from gautam.config import load_config; print(load_config().data_dir / "server_token.txt")')"
if [ ! -s "$TOKEN_FILE" ]; then
  "$PY" -c 'import secrets; print(secrets.token_urlsafe(24))' > "$TOKEN_FILE"
  chmod 600 "$TOKEN_FILE"
fi
echo
echo "  ChatGPT connector URL (keep private):"
echo "  $URL/$(tr -d '[:space:]' < "$TOKEN_FILE")/mcp"
echo "  Authentication: none (the secret is in the URL).  Ctrl-C here to stop sharing."
echo
"$MCP" --http --port "$PORT" --public-host "${URL#https://}"
