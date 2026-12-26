#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/../../.." && pwd)"
source "${ROOT_DIR}/scripts/harness/lib/server_bootstrap.sh"

SERVER_EXE_HINT="${SERVER_EXE:-}"
if ! SERVER_EXE="$(harness_find_server_exe "$ROOT_DIR" "${SERVER_EXE_HINT}")"; then
  SERVER_EXE=""
fi
PORT="${PORT:-$(harness_pick_free_port)}"
if [[ ! "$PORT" =~ ^[0-9]{1,5}$ ]] || (( 10#$PORT < 1 || 10#$PORT > 65535 )); then
  echo "FAIL: the contract harness needs a local TCP port from 1 through 65535" >&2
  exit 2
fi
# The operator session below is minted for the server this script starts, so
# the contracts reach only that server. Another MCP_URL would carry the
# session's cookie and CSRF header elsewhere; refuse it before creating files.
LOCAL_MCP_URL="http://127.0.0.1:${PORT}/mcp"
if [[ -n "${MCP_URL:-}" && "${MCP_URL}" != "${LOCAL_MCP_URL}" ]]; then
  echo "FAIL: MCP_URL must match the contract harness's local MCP endpoint" >&2
  exit 2
fi
# `make install` and `make run` read BASE_PATH for a real workspace. cleanup
# deletes only a MADE_ path, so what the caller named stays.
MADE_BASE_PATH=""
if [[ -z "${BASE_PATH:-}" ]]; then
  MADE_BASE_PATH="$(harness_mktemp_dir "masc-contract-workspace")"
  BASE_PATH="$MADE_BASE_PATH"
fi
# The contracts write tasks, posts and schedules, so refuse a workspace that is
# not a temporary one before anything signs in to it.
WORKSPACE="$(cd "$BASE_PATH" && pwd -P)"
TMP_ROOT="$(cd "$(harness_tmp_root)" && pwd -P)"
if [[ "$WORKSPACE" != "$TMP_ROOT"/* && "${CONTRACT_ALLOW_PERSISTENT_BASE:-0}" != "1" ]]; then
  echo "FAIL: the contract harness writes in BASE_PATH, and ${WORKSPACE} is not below ${TMP_ROOT}" >&2
  echo "Set CONTRACT_ALLOW_PERSISTENT_BASE=1 to run it in that workspace." >&2
  exit 2
fi
MADE_LOG_FILE=""
if [[ -z "${LOG_FILE:-}" ]]; then
  MADE_LOG_FILE="$(harness_mktemp_file "masc-contract-server" ".log")"
  LOG_FILE="$MADE_LOG_FILE"
fi
# The contracts call Init and Admin tools (masc_start), which a PAT never
# reaches, so the harness signs in as the local operator.
MCP_SESSION_HEADER_FILE="$(harness_mktemp_file "masc-contract-operator" ".headers")"
export MCP_SESSION_HEADER_FILE
KEEP_BASE_PATH="${KEEP_BASE_PATH:-0}"
KEEP_LOG_FILE="${KEEP_LOG_FILE:-0}"
STOP_WAIT_SEC="${STOP_WAIT_SEC:-10}"

export MCP_URL="${LOCAL_MCP_URL}"
export CURL_RETRY_COUNT="${CURL_RETRY_COUNT:-12}"
export CURL_RETRY_DELAY_SEC="${CURL_RETRY_DELAY_SEC:-1}"
export CURL_TIMEOUT_SEC="${CURL_TIMEOUT_SEC:-80}"
export HARNESS_LOG_FILE="${HARNESS_LOG_FILE:-$LOG_FILE}"
# shellcheck source=scripts/harness/lib/mcp_jsonrpc.sh
source "${ROOT_DIR}/scripts/harness/lib/mcp_jsonrpc.sh"

SERVER_PID=""

cleanup() {
  harness_stop_server "$SERVER_PID" "$STOP_WAIT_SEC"
  rm -f "$MCP_SESSION_HEADER_FILE"
  if [[ -n "$MADE_BASE_PATH" && "$KEEP_BASE_PATH" != "1" ]]; then
    rm -rf "$MADE_BASE_PATH"
  fi
  if [[ -n "$MADE_LOG_FILE" && "$KEEP_LOG_FILE" != "1" ]]; then
    rm -f "$MADE_LOG_FILE"
  fi
}
trap cleanup EXIT

build_server_exe() {
  if [[ -x "$SERVER_EXE" ]]; then
    return 0
  fi
  echo "[bootstrap] server executable missing; building"
  (
    cd "$ROOT_DIR"
    if command -v opam >/dev/null 2>&1; then
      opam exec -- dune build --root . ./bin/main_eio.exe
    elif [[ -x "$ROOT_DIR/scripts/dune-local.sh" ]]; then
      "$ROOT_DIR/scripts/dune-local.sh" build ./bin/main_eio.exe
    else
      dune build --root . ./bin/main_eio.exe
    fi
  )
  if ! SERVER_EXE="$(harness_find_server_exe "$ROOT_DIR" "${SERVER_EXE_HINT}")"; then
    echo "FAIL: server executable still not found after build step" >&2
    return 1
  fi
  return 0
}

wait_for_mcp_initialize_ready() {
  local mcp_url="$1"
  local timeout_sec="${2:-25}"
  local deadline=$(( $(date +%s) + timeout_sec ))
  local body='{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"contract-bootstrap","version":"1.0"},"capabilities":{}}}'
  local last_status="000"
  local auth_header_file curl_command
  auth_header_file="$(_mcp_auth_header_file "" "$mcp_url")" || auth_header_file=""
  if [[ -z "$auth_header_file" ]]; then
    echo "FAIL: MCP initialize readiness requires the operator session" >&2
    return 1
  fi
  curl_command="$(mcp_curl_command)"

  while [[ "$(date +%s)" -lt "$deadline" ]]; do
    local status normalized
    local body_file stderr_file
    body_file="$(mcp_mktemp_file "masc-contract-init-ready-${RANDOM:-0}-$$" ".json")"
    stderr_file="$(mcp_mktemp_file "masc-contract-ready-stderr" ".log")"
    local -a headers=(
      -H 'Content-Type: application/json'
      -H 'Accept: application/json, text/event-stream'
    )
    if [[ -n "$auth_header_file" ]]; then
      headers+=( -H "@$auth_header_file" )
    fi
    local header_file
    header_file="$(mcp_mktemp_file "masc-contract-ready-headers")"
    status="$(
      "$curl_command" -sS -D "$header_file" -o "$body_file" -w '%{http_code}' --max-time 2 \
        -X POST "$mcp_url" \
        "${headers[@]}" \
        -d "$body" 2>"$stderr_file" || true
    )"
    last_status="$status"
    if [[ "$status" == "200" ]]; then
      normalized="$(python3 "$ROOT_DIR/scripts/lib/mcp_http_wire.py" 0 --headers "$header_file" <"$body_file" 2>/dev/null || true)"
      if printf '%s' "$normalized" | jq -e '.result != null and .error == null' >/dev/null 2>&1; then
        rm -f "$body_file" "$stderr_file" "$header_file" "$auth_header_file"
        return 0
      fi
      last_status="200-jsonrpc-error"
    fi
    rm -f "$body_file" "$stderr_file" "$header_file"
    sleep 1
  done

  rm -f "$auth_header_file"
  echo "MCP initialize readiness failed; last_http_status=${last_status}" >&2
  return 1
}

run_contract() {
  local step="$1"
  local total="$2"
  local script_name="$3"
  echo "[${step}/${total}] ${script_name}"
  if ! (
    cd "$ROOT_DIR"
    MCP_URL="$MCP_URL" \
      MCP_AGENT_NAME="$MCP_AGENT_NAME" \
      BASE_PATH="$BASE_PATH" \
      bash "scripts/harness/contract/${script_name}"
  ); then
    echo "FAIL: ${script_name}" >&2
    harness_print_log_tail "$LOG_FILE"
    exit 1
  fi
}

echo "[bootstrap] server_exe=${SERVER_EXE}"
echo "[bootstrap] port=${PORT}"
echo "[bootstrap] base_path=${BASE_PATH}"
echo "[bootstrap] log_file=${LOG_FILE}"
echo "[bootstrap] mcp_url=${MCP_URL}"

if ! build_server_exe; then
  exit 1
fi
echo "[bootstrap] server_exe=${SERVER_EXE}"

unset MCP_TOKEN
if ! harness_login_operator "$SERVER_EXE" "$PORT" "$BASE_PATH"; then
  echo "FAIL: the contract harness could not sign in as the local operator" >&2
  exit 1
fi
echo "[bootstrap] auth=local operator session"

SERVER_PID="$(harness_start_server "$SERVER_EXE" "$PORT" "$BASE_PATH" "$LOG_FILE")"
if ! harness_wait_for_health "$PORT" 25; then
  echo "FAIL: server did not become healthy on port ${PORT}" >&2
  harness_print_log_tail "$LOG_FILE"
  exit 1
fi
if ! harness_write_operator_session_headers "$PORT" "$BASE_PATH" "$MCP_SESSION_HEADER_FILE"; then
  echo "FAIL: the operator session was refused on port ${PORT}" >&2
  harness_print_log_tail "$LOG_FILE"
  exit 1
fi
# The server credits tasks and posts to the session's user, not to a name the
# caller picks, so the contracts look for that user id.
if ! MCP_AGENT_NAME="$(harness_operator_curl -fsS --max-time 5 -H "@$MCP_SESSION_HEADER_FILE" \
    "http://127.0.0.1:${PORT}/auth/session" | jq -er '.user_id')"; then
  echo "FAIL: GET /auth/session gave no user_id on port ${PORT}" >&2
  exit 1
fi
export MCP_AGENT_NAME
if ! wait_for_mcp_initialize_ready "$MCP_URL" 25; then
  echo "FAIL: MCP endpoint did not become initialize-ready at ${MCP_URL}" >&2
  harness_print_log_tail "$LOG_FILE"
  exit 1
fi

run_contract 1 5 "streamable_http_contract.sh"
run_contract 2 5 "golden_path_1_contract.sh"
run_contract 3 5 "public_tool_live_sweep.sh"
run_contract 4 5 "scheduler_live_supported_contract.sh"
run_contract 5 5 "graphql_transport_auth_parity_contract.sh"

echo "PASS: contract harness suite"
