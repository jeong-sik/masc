#!/usr/bin/env bash
# Common helpers for transport E2E harness scripts.
# Source this from each verify_*.sh script.

set -euo pipefail

COMMON_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${COMMON_DIR}/../../.." && pwd)"
source "${ROOT_DIR}/scripts/harness/lib/server_bootstrap.sh"

MASC_HTTP_PORT="${MASC_HTTP_PORT:-$(harness_pick_free_port)}"
# The TLS listener of the shipped runtime.toml is on 8938. The harness server
# gets a free port in its own runtime.toml, so it stays off an operator's
# listener instead of skipping with bind_failed.
TRANSPORT_HTTPS_PORT="$(harness_pick_free_port)"
# Issue #8423: `MASC_HTTP_BASE_URL` is the documented name the OCaml
# server reads (server_bootstrap_http.ml, env_config_core.ml). Transport
# harness scripts use that same name directly so the probed endpoint matches
# the configured server endpoint.
MASC_HTTP_BASE_URL="${MASC_HTTP_BASE_URL:-http://127.0.0.1:${MASC_HTTP_PORT}}"

export ROOT_DIR
export MASC_HTTP_PORT
export MASC_HTTP_BASE_URL

PASS=0
FAIL=0
SKIP=0
AUTH_BLOCKED=0

TRANSPORT_SERVER_PID=""
TRANSPORT_SERVER_BASE_PATH=""
TRANSPORT_SERVER_LOG_FILE=""
MASC_TRANSPORT_AUTH_TOKEN="${MASC_TRANSPORT_AUTH_TOKEN:-${MASC_TOKEN:-}}"

pass() {
  PASS=$((PASS + 1))
  printf '  \033[32mPASS\033[0m %s\n' "$1"
}

fail() {
  FAIL=$((FAIL + 1))
  printf '  \033[31mFAIL\033[0m %s: %s\n' "$1" "${2:-}"
}

skip() {
  SKIP=$((SKIP + 1))
  printf '  \033[33mSKIP\033[0m %s: %s\n' "$1" "${2:-}"
}

auth_blocked() {
  AUTH_BLOCKED=$((AUTH_BLOCKED + 1))
  printf '  \033[36mAUTH-BLOCKED\033[0m %s: %s\n' "$1" "${2:-}"
}

summary() {
  echo ""
  printf '=== %s: %d passed, %d failed, %d skipped, %d auth-blocked ===\n' \
    "${HARNESS_NAME:-transport}" "$PASS" "$FAIL" "$SKIP" "$AUTH_BLOCKED"
  [ "$FAIL" -eq 0 ]
}

cleanup_transport_server() {
  harness_stop_server "$TRANSPORT_SERVER_PID" "${STOP_WAIT_SEC:-10}"
  if [[ -n "$TRANSPORT_SERVER_BASE_PATH" ]]; then
    rm -rf "$TRANSPORT_SERVER_BASE_PATH"
  fi
  if [[ -n "$TRANSPORT_SERVER_LOG_FILE" ]]; then
    rm -f "$TRANSPORT_SERVER_LOG_FILE"
  fi
}

ensure_server() {
  if curl -fsS --max-time 2 "${MASC_HTTP_BASE_URL}/health/live" >/dev/null 2>&1; then
    local ready_deadline=$(( $(date +%s) + 25 ))
    while [[ "$(date +%s)" -lt "$ready_deadline" ]]; do
      if curl -fsS --max-time 2 "${MASC_HTTP_BASE_URL}/health/ready" >/dev/null 2>&1; then
        return 0
      fi
      sleep 1
    done
    echo "ERROR: MASC server did not become ready on ${MASC_HTTP_BASE_URL}" >&2
    exit 1
  fi
  if [[ "${MASC_TRANSPORT_AUTOSTART:-1}" != "1" ]]; then
    echo "ERROR: MASC server not running on ${MASC_HTTP_BASE_URL}" >&2
    echo "Set MASC_TRANSPORT_AUTOSTART=1 or start a server manually." >&2
    exit 2
  fi

  if [[ "$MASC_HTTP_BASE_URL" != "http://127.0.0.1:${MASC_HTTP_PORT}" ]]; then
    echo "ERROR: cannot autostart a local fixture for the configured MASC_HTTP_BASE_URL" >&2
    exit 2
  fi
  local server_exe
  server_exe="$(harness_find_server_exe "$ROOT_DIR" "${SERVER_EXE:-}")"
  TRANSPORT_SERVER_BASE_PATH="$(harness_mktemp_dir "masc-transport-workspace")"
  TRANSPORT_SERVER_LOG_FILE="$(harness_mktemp_file "masc-transport-server" ".log")"
  # The server reads the TLS port from runtime.toml only, so the file is
  # written before anything runs on the base path.
  harness_seed_server_config "$ROOT_DIR" "$TRANSPORT_SERVER_BASE_PATH"
  printf '\n[transport]\nhttps_port = %s\n' "$TRANSPORT_HTTPS_PORT" \
    >>"$TRANSPORT_SERVER_BASE_PATH/.masc/config/runtime.toml"

  # The isolated server is auth-required. A health probe does not prove MCP or
  # dashboard access. Issue the operator PAT before starting the server, as the
  # contract harness does; otherwise initialize returns 401 and
  # transport-health is an auth body whose listener_mode is null, which the
  # harness misreports as two unrelated transport failures.
  if [[ -z "${MASC_TRANSPORT_AUTH_TOKEN:-}" ]]; then
    if ! MASC_TRANSPORT_AUTH_TOKEN="$(
      harness_issue_operator_pat \
        "$server_exe" \
        "$MASC_HTTP_PORT" \
        "$TRANSPORT_SERVER_BASE_PATH"
    )"; then
      echo "ERROR: failed to issue the transport harness operator PAT" >&2
      exit 1
    fi
    export MASC_TRANSPORT_AUTH_TOKEN
  fi

  # shellcheck disable=SC2031
  export MASC_BASE_PATH="${TRANSPORT_SERVER_BASE_PATH}"
  export MASC_HOST="${MASC_HOST:-127.0.0.1}"
  export MASC_HTTP_PORT

  TRANSPORT_SERVER_PID="$(
    harness_start_server \
      "$server_exe" \
      "$MASC_HTTP_PORT" \
      "$TRANSPORT_SERVER_BASE_PATH" \
      "$TRANSPORT_SERVER_LOG_FILE"
  )"
  trap cleanup_transport_server EXIT

  if ! harness_wait_for_health "$MASC_HTTP_PORT" 25; then
    echo "ERROR: transport harness server failed to become healthy on ${MASC_HTTP_BASE_URL}" >&2
    harness_print_log_tail "$TRANSPORT_SERVER_LOG_FILE"
    exit 1
  fi
}

require_server() {
  ensure_server
}

# A server the harness did not start needs MASC_TRANSPORT_AUTH_TOKEN from the
# caller, for example a PAT from `masc mcp-config --client env`.
transport_auth_token() {
  if [[ -n "${MASC_TRANSPORT_AUTH_TOKEN:-}" ]]; then
    printf '%s\n' "$MASC_TRANSPORT_AUTH_TOKEN"
  fi
}

# A healthy observer may stay open until curl's sampling timeout (28).
probe_observer_sse() {
  local token metadata code received media rc=0
  local -a args=(-H "Accept: text/event-stream")
  token="$(transport_auth_token)"
  if [[ -n "$token" ]]; then
    args+=(-H "Authorization: Bearer ${token}")
  fi
  metadata="$(curl -sN --max-time 2 "$@" "${args[@]}" -o /dev/null \
    -w '%{http_code} %{size_download} %{content_type}' "${MASC_HTTP_BASE_URL}/mcp?sse_kind=observer")" || rc=$?
  [[ "$rc" = 0 || "$rc" = 28 ]] || return 1
  read -r code received media <<<"$metadata"
  case "$code" in
    200) [[ "$received" -gt 0 && "$(printf '%s' "${media%%;*}" | tr '[:upper:]' '[:lower:]')" = text/event-stream ]] ;;
    401|403) return 2 ;;
    *) return 1 ;;
  esac
}

# Check if a CLI tool is available.
require_tool() {
  local tool="$1"
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "WARN: $tool not found, some tests will be skipped"
    return 1
  fi
  return 0
}
