#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ "${1:-}" == --help ]]; then
  echo "Usage: scripts/harness_dashboard_tool_series_e2e.sh [recording.json ...]"
  echo "Run one Chromium with a fresh context for each 24h tool series recording."
  echo "Paths are relative to the caller. Omit files for a generated sample or set TOOL_SERIES_RECORDED_JSON for a single recording."
  exit 0
fi

# Admit the whole batch before starting pnpm, Vite or a browser.
gate="${HOME:-}/.local/bin/agent-check"
script="$ROOT_DIR/scripts/harness_dashboard_tool_series_e2e.sh"
if [[ "${RUNNER_ENVIRONMENT:-}" != github-hosted && ( -e "$gate" || -L "$gate" ) ]]; then
  if [[ ! -f "$gate" || ! -x "$gate" ]]; then
    echo "agent-check unavailable, deferring browser checks" >&2
    exit 75
  fi
  if [[ "${_MASC_TOOL_SERIES_CHILD:-}" != "$script" ]]; then
    export _MASC_TOOL_SERIES_CHILD="$script"
    exec "$gate" -- "$script" "$@"
  fi
fi
unset _MASC_TOOL_SERIES_CHILD

# pnpm --dir changes the working directory. Resolve the caller's filenames first.
if [[ "${1:-}" == -- ]]; then shift; fi
if [[ -n "${TOOL_SERIES_RECORDED_JSON:-}" ]]; then
  if [[ $# -gt 0 ]]; then
    echo "Choose either recording files or TOOL_SERIES_RECORDED_JSON" >&2
    exit 64
  fi
  set -- "$TOOL_SERIES_RECORDED_JSON"
  unset TOOL_SERIES_RECORDED_JSON
fi
recordings=()
for file in "$@"; do
  if [[ ! -f "$file" || ! -r "$file" ]]; then
    echo "Cannot read a tool series recording" >&2
    exit 66
  fi
  if [[ "$file" != /* ]]; then file="$PWD/$file"; fi
  recordings+=("$file")
done

# shellcheck source=scripts/harness/lib/dashboard_dev_server.sh
source "${ROOT_DIR}/scripts/harness/lib/dashboard_dev_server.sh"
DASHBOARD_DIR="${ROOT_DIR}/dashboard"
HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-5194}"
# Playwright routes boot, observer and metrics requests to its loopback fixture.
PROXY_TARGET="${MASC_DASHBOARD_PROXY_TARGET:-http://127.0.0.1:9}"
APP_URL="http://${HOST}:${PORT}/dashboard/"
SERVER_LOG="${TMPDIR:-/tmp}/masc-dashboard-tool-series-vite-${PORT}.log"
ARTIFACT_DIR="${TOOL_SERIES_ARTIFACT_DIR:-${TMPDIR:-/tmp}}"
if [[ "$ARTIFACT_DIR" != /* ]]; then ARTIFACT_DIR="$PWD/$ARTIFACT_DIR"; fi

mkdir -p "${ARTIFACT_DIR}"

trap harness_dashboard_dev_server_stop_on_exit EXIT

pnpm --dir "${DASHBOARD_DIR}" exec playwright --version >/dev/null
MASC_DASHBOARD_PROXY_TARGET="${PROXY_TARGET}" \
  harness_dashboard_dev_server_start "${DASHBOARD_DIR}" "${HOST}" "${PORT}" "${APP_URL}" "${SERVER_LOG}"
TOOL_SERIES_APP_URL="${APP_URL}" \
TOOL_SERIES_ARTIFACT_DIR="${ARTIFACT_DIR}" \
  pnpm --dir "${DASHBOARD_DIR}" exec node e2e/tool-series.mjs ${recordings[@]+"${recordings[@]}"}

printf 'tool series panel Playwright E2E passed\n'
