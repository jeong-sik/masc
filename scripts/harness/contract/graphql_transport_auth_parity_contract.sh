#!/usr/bin/env bash
# /graphql must apply the same read gate on HTTP/1.1 and on HTTP/2.
#
# Both transports are served on one port: serve_auto sniffs the connection
# preface and hands h2c connections to Server_h2_gateway and everything else to
# the HTTP/1 router (server_bootstrap_http.ml). The two route tables are
# maintained by hand, so an auth wrapper present on one side and absent on the
# other turns the client's protocol choice into an authorization decision.
#
# That is what this contract exists to catch: POST /graphql executed
# unauthenticated over h2c while the same request was rejected with 401 over
# HTTP/1.
set -euo pipefail

: "${MCP_URL:=http://127.0.0.1:8935/mcp}"
: "${BASE_PATH:?BASE_PATH must be set by run_all.sh}"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/harness/lib/test_framework.sh
source "${SCRIPT_DIR}/../lib/test_framework.sh"

BASE_URL="${MCP_URL%/mcp}"
GRAPHQL_URL="${BASE_URL}/graphql"
QUERY='{"query":"{ __typename }"}'
GET_QUERY_URL="${GRAPHQL_URL}?query=%7B__typename%7D"
CURL_COMMAND="$(mcp_curl_command)"

if ! grep -qi 'HTTP2' <<<"$(curl --version)"; then
  echo "FAIL: curl lacks HTTP/2 support; this contract cannot prove transport parity" >&2
  exit 1
fi

# Issues exactly one unauthenticated POST on the named transport and echoes
# the HTTP status code. Kept self-contained because
# scripts/tests/test_coding_eval_boundary.py extracts `unauthenticated_post()`.
unauthenticated_post() {
  local transport="$1"
  local body_file="$2"
  local -a curl_args=( --http1.1 )
  if [[ "$transport" == "h2" ]]; then
    curl_args=( --http2-prior-knowledge )
  fi
  local status attempt
  # A transport error is a distinct outcome from "the server answered", and it
  # is not evidence about the authorization gate this contract tests. Retry the
  # connection once so a dropped socket does not read as an auth verdict; never
  # retry on an HTTP status, which IS the signal. Report loudly if both
  # attempts fail rather than letting `set -e` kill the run with no diagnosis.
  for attempt in 1 2; do
    if status="$("$CURL_COMMAND" -s -o "$body_file" -w '%{http_code}' \
        --max-time "${CURL_TIMEOUT_SEC:-25}" "${curl_args[@]}" \
        -X POST -H 'content-type: application/json' -d "$QUERY" "$GRAPHQL_URL")"; then
      echo "$status"
      return 0
    fi
    if [[ "$attempt" == 1 ]]; then
      echo "  note: POST /graphql over ${transport} failed to connect; retrying once" >&2
      sleep 1
    fi
  done
  echo "FAIL: POST /graphql over ${transport} did not complete (curl error, 2 attempts)" >&2
  exit 1
}

unauthenticated_get() {
  local transport="$1"
  local body_file="$2"
  local -a curl_args=( --http1.1 )
  if [[ "$transport" == "h2" ]]; then
    curl_args=( --http2-prior-knowledge )
  fi
  local status attempt
  for attempt in 1 2; do
    if status="$("$CURL_COMMAND" -s -o "$body_file" -w '%{http_code}' \
        --max-time "${CURL_TIMEOUT_SEC:-25}" "${curl_args[@]}" \
        -X GET "$GET_QUERY_URL")"; then
      echo "$status"
      return 0
    fi
    if [[ "$attempt" == 1 ]]; then
      echo "  note: GET /graphql over ${transport} failed to connect; retrying once" >&2
      sleep 1
    fi
  done
  echo "FAIL: GET /graphql over ${transport} did not complete (curl error, 2 attempts)" >&2
  exit 1
}

check_method_parity() {
  local method="$1"
  local h1_body="$2"
  local h2_body="$3"
  local h1_status h2_status transport status body_file

  echo "  HTTP/1.1 unauthenticated ${method} /graphql"
  if [[ "$method" == "GET" ]]; then
    h1_status="$(unauthenticated_get h1 "$h1_body")"
  else
    h1_status="$(unauthenticated_post h1 "$h1_body")"
  fi
  echo "    h1 status=${h1_status}"

  echo "  HTTP/2 unauthenticated ${method} /graphql"
  if [[ "$method" == "GET" ]]; then
    h2_status="$(unauthenticated_get h2 "$h2_body")"
  else
    h2_status="$(unauthenticated_post h2 "$h2_body")"
  fi
  echo "    h2 status=${h2_status}"

  for probe in "h1 ${h1_status} ${h1_body}" "h2 ${h2_status} ${h2_body}"; do
    read -r transport status body_file <<<"$probe"
    # 2xx means the query ran for a caller that presented no credential.
    if [[ "$status" == 2* ]]; then
      mcp_fail_with_context \
        "unauthenticated ${method} /graphql was accepted over ${transport}" \
        "$(jq -cn --arg method "$method" --arg transport "$transport" --arg status "$status" \
          --arg body "$(head -c 400 "$body_file")" \
          '{method:$method,transport:$transport,status:$status,body:$body}')"
    fi
  done

  # Parity, not merely "both non-2xx": a transport that 404s while the other 401s
  # would clear the loop above while proving nothing about the gate.
  if [[ "$h1_status" != "$h2_status" ]]; then
    mcp_fail_with_context \
      "${method} /graphql answered unauthenticated callers differently per transport" \
      "$(jq -cn --arg method "$method" --arg h1 "$h1_status" --arg h2 "$h2_status" '{method:$method,h1:$h1,h2:$h2}')"
  fi

  echo "  parity ok (${method}: h1=${h1_status} h2=${h2_status})"
}

H1_POST_BODY="$(mcp_mktemp_file "masc-graphql-parity-post-h1" ".json")"
H2_POST_BODY="$(mcp_mktemp_file "masc-graphql-parity-post-h2" ".json")"
H1_GET_BODY="$(mcp_mktemp_file "masc-graphql-parity-get-h1" ".json")"
H2_GET_BODY="$(mcp_mktemp_file "masc-graphql-parity-get-h2" ".json")"

echo "[1/2] POST /graphql transport auth parity"
check_method_parity POST "$H1_POST_BODY" "$H2_POST_BODY"

echo "[2/2] GET /graphql?query=... transport auth parity"
check_method_parity GET "$H1_GET_BODY" "$H2_GET_BODY"

echo "PASS: graphql transport auth parity (POST and GET)"
