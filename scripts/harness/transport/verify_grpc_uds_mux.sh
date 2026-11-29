#!/usr/bin/env bash
# E2E: Verify the gRPC workspace service binds its unix-domain socket.
#
# Tests:
#   1. The socket file exists at <base-path>/.masc/grpc.sock when
#      MASC_GRPC_UDS=1.
#   2. The socket file is 0600 and its .masc directory is 0700.
#   3. A raw unix-socket connect reaches the listener.
#   4. An h2/gRPC RPC over the socket: skipped until an h2-over-uds client
#      exists (grpc-direct 0.2.6 is TCP-only).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/harness/transport/common.sh
source "${SCRIPT_DIR}/common.sh"
# shellcheck disable=SC2034
HARNESS_NAME="gRPC-UDS-Mux"

export MASC_GRPC_UDS="1"

require_server

echo "--- gRPC UDS mux E2E ---"

UDS_PATH="${TRANSPORT_SERVER_BASE_PATH}/.masc/grpc.sock"
UDS_DIR="${TRANSPORT_SERVER_BASE_PATH}/.masc"

# 1. Socket file exists.
deadline=$((SECONDS + 20))
while [[ ! -S "$UDS_PATH" && "$SECONDS" -lt "$deadline" ]]; do
  sleep 0.2
done
if [[ -S "$UDS_PATH" ]]; then
  pass "socket file exists at .masc/grpc.sock"
else
  fail "socket file exists at .masc/grpc.sock" "path: ${UDS_PATH}"
fi

# 2. Permissions: 0600 socket, 0700 directory.
if [[ -S "$UDS_PATH" ]]; then
  socket_mode="$(stat -c '%a' "$UDS_PATH" 2>/dev/null || stat -f '%OLp' "$UDS_PATH" 2>/dev/null || echo unknown)"
  if [[ "$socket_mode" == "600" ]]; then
    pass "socket perms are 0600"
  else
    fail "socket perms are 0600" "observed: ${socket_mode}"
  fi
  dir_mode="$(stat -c '%a' "$UDS_DIR" 2>/dev/null || stat -f '%OLp' "$UDS_DIR" 2>/dev/null || echo unknown)"
  if [[ "$dir_mode" == "700" ]]; then
    pass ".masc directory perms are 0700"
  else
    fail ".masc directory perms are 0700" "observed: ${dir_mode}"
  fi
fi

# 3. Raw connect reaches the listener.
if [[ -S "$UDS_PATH" ]] && command -v python3 >/dev/null 2>&1; then
  if python3 -c "import socket,sys; s=socket.socket(socket.AF_UNIX); s.settimeout(2); s.connect(sys.argv[1]); s.close()" "$UDS_PATH"; then
    pass "raw unix connect reaches listener"
  else
    fail "raw unix connect reaches listener" "connect refused on ${UDS_PATH}"
  fi
elif [[ -S "$UDS_PATH" ]]; then
  skip "raw unix connect reaches listener" "python3 not available for a raw connect probe"
fi

# 4. h2/gRPC RPC over the socket: the client gap (grpc-direct is TCP-only).
skip "h2 RPC over UDS" "no h2-over-uds gRPC client yet (grpc-direct 0.2.6 is TCP-only)"

summary
