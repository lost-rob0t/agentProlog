#!/usr/bin/env bash
# Restart the DSH Web GUI + AgentProlog Prolog sidecar stack.
#
# Usage:
#   ./scripts/restart-dsh-stack.sh [options]
#
# Options:
#   --build              Rebuild the sidecar from this worktree's flake first
#                        (nix build .#agentprolog-sidecar) and point the patch
#                        at the fresh store path.
#   --stop               Only stop the stack.
#   --no-build           Skip the rebuild (default: reuse the existing store
#                        path already in the patch file).
#   -h, --help           Show this help.
#
# Environment:
#   DSH_BIN             DSH launcher (default: /tmp/opencode/dsh-web/.../bin.js)
#   DSH_PATCH           Patch file (default: /tmp/opencode/agentprolog-gui.patch.yml)
#   DSH_HOST            Listen host (default: 127.0.0.1)
#   DSH_PORT            Listen port (default: 8765)
#   WORKTREE            AgentProlog worktree for the flake build
#                       (default: this script's repository root)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

DSH_BIN="${DSH_BIN:-/tmp/opencode/dsh-web/node_modules/@deepseek-ai/dsh/lib/bin.js}"
DSH_PATCH="${DSH_PATCH:-/tmp/opencode/agentprolog-gui.patch.yml}"
DSH_HOST="${DSH_HOST:-127.0.0.1}"
DSH_PORT="${DSH_PORT:-8765}"
WORKTREE="${WORKTREE:-$REPO_ROOT}"

DO_BUILD=0
DO_STOP_ONLY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --build) DO_BUILD=1; shift ;;
    --no-build) DO_BUILD=0; shift ;;
    --stop) DO_STOP_ONLY=1; shift ;;
    -h|--help) sed -n '2,/^set -euo/p' "$0" | sed 's/^# \?//;s/^set -euo.*//' ; exit 0 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

stop_stack() {
  local stopped=0
  for pid in $(pgrep -f "$DSH_BIN" 2>/dev/null || true); do
    kill "$pid" 2>/dev/null || true; stopped=1
  done
  for pid in $(pgrep -f "agentprolog_dsh_sidecar" 2>/dev/null || true); do
    kill "$pid" 2>/dev/null || true; stopped=1
  done
  if [[ $stopped -eq 1 ]]; then
    echo "-> stopped DSH stack (node + sidecar)"
  else
    echo "-> stack was already stopped"
  fi
  # Give transports a moment to exit so the port is free.
  sleep 2
}

patch_sidecar_path() {
  local store_path="$1"
  local sidecar_bin="$store_path/bin/agentprolog-sidecar"
  if [[ ! -x "$sidecar_bin" ]]; then
    echo "error: sidecar not executable: $sidecar_bin" >&2; exit 1
  fi
  if [[ ! -f "$DSH_PATCH" ]]; then
    echo "error: patch file not found: $DSH_PATCH" >&2; exit 1
  fi
  # Point the patch's sidecar command at the freshly built binary.
  cp "$DSH_PATCH" "$DSH_PATCH.bak"
  sed -i -E "s|command: /nix/store/[^ ]+/bin/agentprolog-sidecar|command: $sidecar_bin|" "$DSH_PATCH"
  echo "-> patch command -> $sidecar_bin"
}

start_stack() {
  if [[ ! -f "$DSH_BIN" ]]; then
    echo "error: DSH launcher not found: $DSH_BIN" >&2; exit 1
  fi
  echo "-> starting DSH: $DSH_BIN"
  echo "   patch: $DSH_PATCH (host $DSH_HOST:$DSH_PORT)"
  nohup node --expose-internals "$DSH_BIN" \
    --profile web --patch "$DSH_PATCH" \
    --host "$DSH_HOST" --port "$DSH_PORT" --no-open \
    >/tmp/dsh-stack.log 2>&1 &
  local pid=$!
  echo "-> DSH pid $pid (log: /tmp/dsh-stack.log)"
  sleep 6
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' "http://$DSH_HOST:$DSH_PORT/" --max-time 5 || echo 000)"
  echo "-> HTTP $code on $DSH_HOST:$DSH_PORT (401 needs the ?token= URL from the log)"
  grep -o 'http://[^ ]*' /tmp/dsh-stack.log | head -1 || true
}

stop_stack
if [[ $DO_STOP_ONLY -eq 1 ]]; then exit 0; fi

if [[ $DO_BUILD -eq 1 ]]; then
  echo "-> building agentprolog-sidecar in $WORKTREE"
  store_path="$(cd "$WORKTREE" && nix build .#agentprolog-sidecar --print-out-paths --no-link)"
  patch_sidecar_path "$store_path"
fi

start_stack
