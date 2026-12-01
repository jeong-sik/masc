#!/usr/bin/env bash
# E2E: Verify SSE transport (baseline transport, must always work).
#
# Tests:
#   1. Readiness endpoint responds 200
#   2. Observer GET returns event stream headers

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/harness/transport/common.sh
source "${SCRIPT_DIR}/common.sh"
# shellcheck disable=SC2034
HARNESS_NAME="SSE"

require_server

# Test 1: Health check
echo "--- SSE Transport E2E ---"
if curl -sf "${MASC_HTTP_BASE_URL}/health/ready" >/dev/null 2>&1; then
  pass "readiness endpoint responds"
else
  fail "readiness endpoint" "no response"
fi

if probe_observer_sse; then
  pass "observer GET returns 200 text/event-stream"
else
  fail "observer SSE" "GET did not open the event stream"
fi

summary
