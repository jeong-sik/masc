#!/usr/bin/env bash
# Shared test framework for MCP contract harness scripts.
#
# Source this file after setting MCP_URL and other env vars.

: "${MCP_URL:=http://127.0.0.1:8935/mcp}"
: "${CURL_RETRY_COUNT:=4}"
: "${CURL_RETRY_DELAY_SEC:=1}"
: "${CURL_TIMEOUT_SEC:=25}"
: "${MCP_SESSION_ID:=}"
: "${MCP_TOKEN:=}"
export MCP_SESSION_ID

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "missing required command: $1" >&2
    exit 1
  }
}

_HARNESS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=scripts/harness/lib/mcp_jsonrpc.sh
source "${_HARNESS_DIR}/lib/mcp_jsonrpc.sh"

initialize_mcp_session() {
  local headers_file body_file auth_header_file=""
  headers_file="$(mcp_mktemp_file "masc-init-headers")"
  body_file="$(mcp_mktemp_file "masc-init-body")"
  local auth_token
  auth_token="$(mcp_default_auth_token)"
  if [ -n "$auth_token" ] && [[ -z "${MCP_WORKSPACE_SESSION_HEADERS:-}" ]]; then
    auth_header_file="$(_mcp_auth_header_file "$auth_token")" || auth_header_file=""
  fi
  # Self-clearing, same idiom as mcp_jsonrpc.sh: a RETURN trap set in a
  # function is global trap state, so without the clear it fires again on the
  # caller's next function return, expanding locals that no longer exist —
  # an unbound-variable abort under set -u.
  trap 'rm -f "${headers_file:-}" "${body_file:-}" "${auth_header_file:-}"; trap - RETURN' RETURN
  local -a init_headers=(
    -H 'Content-Type: application/json'
    -H 'Accept: application/json, text/event-stream'
  )
  if [[ -n "${MCP_WORKSPACE_SESSION_HEADERS:-}" ]]; then
    mcp_workspace_session_matches "$MCP_URL" || return 1
  fi
  local request_auth="${MCP_WORKSPACE_SESSION_HEADERS:-$auth_header_file}"
  if [[ -n "$request_auth" ]]; then
    [[ -r "$request_auth" && -s "$request_auth" ]] || return 1
    init_headers+=( -H "@$request_auth" )
  fi

  if curl -sS -m "$CURL_TIMEOUT_SEC" -D "$headers_file" -o "$body_file" -X POST "$MCP_URL" \
    "${init_headers[@]}" \
    -d '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"contract-harness","version":"1.0"},"capabilities":{}}}' \
    >/dev/null 2>&1; then
    MCP_SESSION_ID="$(
      awk '
        tolower($0) ~ /^mcp-session-id:/ {
          sub(/^[^:]+:[[:space:]]*/, "", $0)
          sub(/\r$/, "", $0)
          print $0
          exit
        }
      ' "$headers_file"
    )"
    export MCP_SESSION_ID
    if [ -n "$MCP_SESSION_ID" ]; then
      local -a initialized_headers=(
        -H 'Content-Type: application/json'
        -H 'Accept: application/json, text/event-stream'
        -H "mcp-session-id: $MCP_SESSION_ID"
      )
      if [ -n "$request_auth" ]; then
        initialized_headers+=( -H "@$request_auth" )
      fi
      curl -sS -m "$CURL_TIMEOUT_SEC" -X POST "$MCP_URL" \
        "${initialized_headers[@]}" \
        -d '{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}' \
        >/dev/null 2>&1 || true
    fi
  fi

  rm -f "$headers_file" "$body_file" "$auth_header_file"
  [ -n "$MCP_SESSION_ID" ]
}

ensure_mcp_session() {
  [ -n "$MCP_SESSION_ID" ] || initialize_mcp_session
}

# Call an MCP tool and normalize SSE/JSON response.
# Usage: call_tool <jsonrpc_id> <tool_name> <args_json>
call_tool() {
  local id="$1"
  local name="$2"
  local args_json="$3"
  ensure_mcp_session
  mcp_call_tool "$id" "$name" "$args_json"
}

extract_text() {
  jq -r 'if ._harness_error? then empty else try (.result.content[0].text) catch empty end'
}

# Extract .result from MCP tool response content.
# Usage: echo "$response" | extract_result
extract_result() {
  jq -c '
    if ._harness_error? then
      empty
    else
      try (
        .result.content[0].text
        | fromjson
        | if has("result") and .result != null then .result else . end
      ) catch empty
    end
  '
}

# Extract error message from MCP tool response.
# Usage: echo "$response" | extract_error
extract_error() {
  jq -r '
    if ._harness_error? then
      ._harness_error.message // ""
    else
      try (.result.content[0].text | fromjson | .message) catch (.error.message // "")
    end
  '
}

# Assert that a payload is valid JSON. Exits 1 on failure.
# Usage: require_ok "$response"
require_ok() {
  local payload="$1"
  mcp_require_tool_ok "$payload" "harness tool call"
}

# Print pass/fail summary line.
# Usage: test_summary <harness_name> <pass_count> <total_count>
test_summary() {
  local name="$1"
  local passed="$2"
  local total="$3"
  if [ "$passed" -eq "$total" ]; then
    echo "PASS: $name ($passed/$total)"
  else
    echo "FAIL: $name ($passed/$total)"
    return 1
  fi
}
