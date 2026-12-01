#!/usr/bin/env bash
# E2E: Compare transport read-model truth with actual reachability probes.
#
# The transport dashboard can drift from the real listener state. This harness
# keeps `/health`, `/api/v1/dashboard/transport-health`,
# and live probes in one report so task-050 style fixes have a regression target.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/harness/transport/common.sh
source "${SCRIPT_DIR}/common.sh"
# shellcheck disable=SC2034
HARNESS_NAME="Transport-Truth"

require_server
auth_args=()
token="$(transport_auth_token)"
if [[ -n "$token" ]]; then auth_args=(-H "Authorization: Bearer ${token}"); fi

for tool in curl jq; do
  if ! require_tool "$tool"; then
    echo "ERROR: ${tool} required for transport truth harness" >&2
    exit 2
  fi
done

echo "--- Transport Truth Harness ---"

json_bool() {
  local json="$1"
  local filter="$2"
  jq -r "(${filter}) as \$value | if \$value == null then \"missing\" else \$value end" \
    <<<"$json" 2>/dev/null || printf 'missing\n'
}

fetch_transport_health_json() {
  local body=""
  for _ in {1..25}; do
    if body="$(curl -fsS --max-time 5 "${auth_args[@]}" \
      "${MASC_HTTP_BASE_URL}/api/v1/dashboard/transport-health" 2>/dev/null)" &&
      jq -e '.streamable_http and .http2' \
        <<<"$body" >/dev/null 2>&1; then
      printf '%s\n' "$body"
      return 0
    fi
    sleep 1
  done
  if [[ -n "$body" ]]; then
    printf '%s\n' "$body"
  else
    printf '{}\n'
  fi
  return 1
}

probe_h2c() {
  if ! grep -q "HTTP2" <<<"$(curl --version)"; then
    return 2
  fi
  local mcp_probe health_probe status version
  mcp_probe="$(curl --http2-prior-knowledge -sS --max-time 3 -o /dev/null \
    -w '%{http_code} %{http_version}' -X POST "${auth_args[@]}" \
    "${MASC_HTTP_BASE_URL}/mcp" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"transport-truth-h2","version":"1.0"}}}' \
    2>/dev/null || true)"
  health_probe="$(curl --http2-prior-knowledge -sS --max-time 3 -o /dev/null \
    -w '%{http_code} %{http_version}' "${MASC_HTTP_BASE_URL}/health" \
    2>/dev/null || true)"
  status="$(awk '{print $1}' <<<"$mcp_probe")"
  version="$(awk '{print $2}' <<<"$health_probe")"
  status="${status:-000}"
  version="${version:-0}"
  case "$status" in
    200)
      [[ "$version" = "2" || "$version" = "2.0" ]]
      ;;
    401|403)
      [[ "$version" = "2" || "$version" = "2.0" ]] && return 3
      return 1
      ;;
    *)
      return 1
      ;;
  esac
}

probe_mcp_post() {
  local status
  status="$(curl -sS --max-time 3 -o /dev/null -w '%{http_code}' -X POST "${auth_args[@]}" \
    "${MASC_HTTP_BASE_URL}/mcp" \
    -H "Content-Type: application/json" \
    -H "Accept: application/json, text/event-stream" \
    -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"transport-truth-http","version":"1.0"}}}' \
    2>/dev/null || true)"
  case "$status" in
    200) return 0 ;;
    401|403) return 2 ;;
    *) return 1 ;;
  esac
}

compare_truth() {
  local name="$1"
  local dashboard="$2"
  local health="$3"
  local actual="$4"
  local detail="$5"
  local mismatches=()

  if [[ "$actual" = "skip" ]]; then
    skip "${name} truth" "$detail"
    return
  fi
  if [[ "$actual" = "auth_blocked" ]]; then
    auth_blocked "${name} truth" "dashboard=${dashboard} health=${health} ${detail}"
    return
  fi
  if [[ "$dashboard" != "$actual" ]]; then
    mismatches+=("dashboard=${dashboard}")
  fi
  if [[ "$health" != "$actual" ]]; then
    mismatches+=("health=${health}")
  fi
  if [[ "${#mismatches[@]}" -gt 0 ]]; then
    fail "${name} truth mismatch" "${mismatches[*]} actual=${actual} ${detail}"
  else
    pass "${name} truth agrees (${detail})"
  fi
}

health_json="$(curl -fsS --max-time 5 "${auth_args[@]}" "${MASC_HTTP_BASE_URL}/health")"
if jq -e '.version and .paths and .startup' <<<"$health_json" >/dev/null; then
  pass "/health returns structured server health"
else
  fail "/health structure" "missing version, paths, or startup"
fi

if transport_health_json="$(fetch_transport_health_json)"; then
  pass "dashboard transport-health contains transport sections"
else
  fail "dashboard transport-health" "missing one of streamable_http/http2"
fi

transport_status_json="$(jq -c '.transport' <<<"$health_json")"

if probe_mcp_post; then
  actual_http="true"
else
  case "$?" in
    2) actual_http="auth_blocked" ;;
    *) actual_http="false" ;;
  esac
fi
dashboard_http="$(json_bool "$transport_health_json" '.streamable_http.supports_post')"
health_http="$(json_bool "$transport_status_json" '.http.enabled')"
compare_truth "streamable-http" "$dashboard_http" "$health_http" "$actual_http" \
  "path=/mcp"

if probe_observer_sse; then
  actual_sse="true"
else
  case "$?" in
    2) actual_sse="auth_blocked" ;;
    *) actual_sse="false" ;;
  esac
fi
dashboard_sse="$(json_bool "$transport_health_json" '.streamable_http.supports_sse_stream')"
health_sse="$(jq -r 'if (.http.sse_url // "") != "" then "true" else "missing" end' \
  <<<"$transport_status_json" 2>/dev/null || printf 'missing\n')"
compare_truth "observer-sse" "$dashboard_sse" "$health_sse" "$actual_sse" \
  "path=/mcp?sse_kind=observer"

dashboard_h2="$(json_bool "$transport_health_json" '.http2.multiplex_ready')"
health_h2="$(jq -r '.http_listener.mode | if . == "auto" or . == "h2" then "true" elif . == "h1" then "false" else "missing" end' <<<"$health_json")"
if [[ "$dashboard_h2" = "true" || "$health_h2" = "true" ]]; then
  if probe_h2c; then
    actual_h2="true"
  else
    case "$?" in
      2) actual_h2="skip" ;;
      3) actual_h2="auth_blocked" ;;
      *) actual_h2="false" ;;
    esac
  fi
else
  actual_h2="skip"
fi
compare_truth "http2-h2c" "$dashboard_h2" "$health_h2" "$actual_h2" \
  "listener_mode=$(json_bool "$transport_health_json" '.http2.listener_mode')"

summary
