#!/usr/bin/env bash
set -euo pipefail

# Implicit selection stays in the requested checkout, including through
# symlinks. An external build is allowed only through the explicit argument.
# Selection records paths; it does not establish the binary's source SHA.
harness_find_server_exe() {
  local repo_root="$1"
  local explicit="${2:-}"
  if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 is required to resolve harness executable ownership" >&2
    return 1
  fi
  python3 - "$repo_root" "$explicit" "${DUNE_BUILD_DIR:-_build}" <<'PY_RESOLVE'
import os
import pathlib
import sys

repo = pathlib.Path(sys.argv[1]).resolve()
explicit, build_dir = sys.argv[2:]

def executable(path):
    return path.is_file() and os.access(path, os.X_OK)

def select(path, source):
    print(f"harness executable: source={source} repo={repo} path={path}", file=sys.stderr)
    print(path)

if explicit:
    path = pathlib.Path(explicit).resolve()
    if not executable(path):
        print(f"explicit server executable is missing or not executable: {path}", file=sys.stderr)
        sys.exit(1)
    select(path, "explicit")
    sys.exit(0)

candidates = [repo / build_dir / "default/bin/main_eio.exe",
              repo / "_build/default/bin/main_eio.exe", repo / "bin/main_eio.exe"]
for candidate in candidates:
    path = candidate.resolve()
    if not path.is_relative_to(repo):
        continue
    if executable(path):
        select(path, "requested_checkout")
        sys.exit(0)
print(f"server executable not found in requested checkout: {repo}; "
      "supply an explicit executable to use an external build", file=sys.stderr)
sys.exit(1)
PY_RESOLVE
}

harness_pick_free_port() {
  local seed start port attempts=2048
  local tmp_root reservation_file
  seed="${HARNESS_PORT_SEED:-$$}"
  if [[ ! "$seed" =~ ^[0-9]+$ ]]; then
    seed="$$"
  fi
  tmp_root="$(harness_tmp_root)"
  reservation_file="${tmp_root%/}/masc-harness-ports.${seed}.txt"
  start=$((9200 + (seed % 1000)))
  port="$start"

  while (( attempts > 0 )); do
    if ! lsof -iTCP:"$port" -sTCP:LISTEN -t >/dev/null 2>&1 \
      && ! grep -qx "$port" "$reservation_file" 2>/dev/null; then
      printf '%s\n' "$port" >>"$reservation_file"
      printf '%s\n' "$port"
      return 0
    fi
    port=$((port + 1))
    if (( port > 65535 )); then
      port=9200
    fi
    attempts=$((attempts - 1))
  done

  echo "unable to find a free TCP port for harness startup" >&2
  return 1
}

harness_tmp_root() {
  printf '%s\n' "${TMPDIR:-/tmp}"
}

harness_mktemp_dir() {
  local prefix="$1"
  local tmp_root
  tmp_root="$(harness_tmp_root)"
  mktemp -d "${tmp_root%/}/${prefix}.XXXXXX"
}

harness_mktemp_file() {
  local prefix="$1"
  local suffix="${2:-}"
  local tmp_root
  local path
  tmp_root="$(harness_tmp_root)"
  path="$(mktemp "${tmp_root%/}/${prefix}.XXXXXX")" || return 1
  if [[ -n "$suffix" ]]; then
    local target="${path}${suffix}"
    mv "$path" "$target"
    path="$target"
  fi
  printf '%s\n' "$path"
}

harness_seed_server_config() {
  local repo_root="$1"
  local base_path="$2"
  local config_dir="${base_path%/}/.masc/config"

  # The boot-path config lives in files rather than heredocs so
  # [test_runtime_config_validity] discovers it and checks the lane ids against
  # [Standalone_lane.required_ids]. A heredoc is
  # invisible to that test, which is how a harness fixture can name a lane the
  # server no longer accepts and only fail when the harness runs (#25726,
  # #25727). Missing fixtures fail here rather than seeding an empty config.
  local TRANSPORT_HARNESS_FIXTURE_DIR="$repo_root/scripts/fixtures/transport-harness"
  local fixture
  for fixture in runtime.toml; do
    if [[ ! -f "$TRANSPORT_HARNESS_FIXTURE_DIR/$fixture" ]]; then
      echo "harness: fixture missing: scripts/fixtures/transport-harness/$fixture" >&2
      return 1
    fi
  done

  mkdir -p \
    "$config_dir" \
    "$config_dir/keepers" \
    "$config_dir/prompts"

  if [[ ! -f "$config_dir/runtime.toml" ]]; then
    cp "$TRANSPORT_HARNESS_FIXTURE_DIR/runtime.toml" "$config_dir/runtime.toml"
  fi
}

# Historical function name; callers need an initialized owner before route checks.
harness_wait_for_health() {
  local port="$1"
  local timeout_sec="${2:-20}"
  local deadline=$(( $(date +%s) + timeout_sec ))
  while [[ "$(date +%s)" -lt "$deadline" ]]; do
    if curl -fsS --max-time 2 "http://127.0.0.1:${port}/health/ready" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

# Issues a scoped PAT for the workspace's local operator with `masc mcp-config`
# and prints it. Before the server starts, the command bootstraps the
# workspace offline; while the server runs, it asks the server. The PAT carries
# Read_state, Invoke_model, Use_tool and Manage_own_keeper. It never gets
# CanAdmin: an Admin route needs the operator session (`masc login`).
harness_issue_operator_pat() {
  local server_exe="$1"
  local port="$2"
  local base_path="$3"
  local env_name="MASC_HARNESS_PAT"
  local config token

  if [[ ! -x "$server_exe" ]]; then
    echo "server executable missing for the operator PAT: $server_exe" >&2
    return 1
  fi

  if ! config="$(
    env -u MCP_TOKEN -u MASC_ADMIN_TOKEN -u MASC_TOKEN \
      MASC_BASE_PATH="$base_path" \
      "$server_exe" mcp-config \
      --base-path "$base_path" \
      --host 127.0.0.1 \
      --port "$port" \
      --client env \
      --client-env "$env_name"
  )"; then
    echo "masc mcp-config failed for base_path=$base_path" >&2
    return 1
  fi

  token="$(printf '%s\n' "$config" | sed -n "s/^export ${env_name}='\(mpat_[^']*\)'\$/\1/p")"
  if [[ -z "$token" ]]; then
    echo "masc mcp-config printed no PAT for base_path=$base_path" >&2
    return 1
  fi
  printf '%s\n' "$token"
}

# Signs the local operator in before the server starts. Offline, `masc login`
# bootstraps the workspace and saves the operator session; the server accepts
# that session once it is up. Unlike a PAT, the session reaches the Admin and
# Init tools and routes.
harness_login_operator() {
  local server_exe="$1"
  local port="$2"
  local base_path="$3"

  if [[ ! -x "$server_exe" ]]; then
    echo "server executable missing for the operator login: $server_exe" >&2
    return 1
  fi
  if ! env -u MCP_TOKEN -u MASC_ADMIN_TOKEN -u MASC_TOKEN \
      MASC_BASE_PATH="$base_path" \
      "$server_exe" login --base-path "$base_path" --port "$port" >/dev/null; then
    echo "masc login failed for base_path=$base_path" >&2
    return 1
  fi
  if [[ ! -s "$base_path/.masc/auth/local-operator.session" ]]; then
    echo "masc login saved no operator session for base_path=$base_path" >&2
    return 1
  fi
}

# Writes the operator session's request headers to header_file (mode 600), one
# per line for `curl -H @file`: the session cookie, the server's Origin, and
# the CSRF token from GET /auth/session that an unsafe request must echo.
# Run it once the server is ready.
harness_write_operator_session_headers() {
  local port="$1"
  local base_path="$2"
  local header_file="$3"
  local origin="http://127.0.0.1:${port}"
  local session csrf

  session="$(<"$base_path/.masc/auth/local-operator.session")" || return 1
  (umask 077 && printf 'Cookie: __Host-masc_session=%s\n' "$session" >"$header_file") || return 1
  if ! csrf="$(curl -fsS --max-time 5 -H "@$header_file" "${origin}/auth/session" \
      | jq -r '.csrf_token // empty')" || [[ -z "$csrf" ]]; then
    echo "GET /auth/session gave no CSRF token on port $port" >&2
    rm -f "$header_file"
    return 1
  fi
  printf 'Origin: %s\nx-masc-csrf-token: %s\n' "$origin" "$csrf" >>"$header_file"
}

harness_start_server() {
  local server_exe="$1"
  local port="$2"
  local base_path="$3"
  local log_file="$4"
  local repo_root="${MASC_HARNESS_REPO_ROOT:-${ROOT_DIR:-${REPO_ROOT:-}}}"

  if [[ -z "$repo_root" ]]; then
    repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
  fi

  mkdir -p "$base_path"
  harness_seed_server_config "$repo_root" "$base_path"
  (
    export MASC_BASE_PATH="$base_path"
    unset MCP_TOKEN
    unset MASC_ADMIN_TOKEN
    unset MASC_TOKEN
    # Connector credentials stay out too: a harness server joining the real
    # Slack/Discord workspaces is an isolation hole, not a feature (#28807).
    # Base-path isolation does not cover these unprefixed env reads.
    unset SLACK_BOT_TOKEN SLACK_APP_TOKEN DISCORD_BOT_TOKEN
    export MASC_KEEPER_AUTONOMOUS_ENABLED="${MASC_HARNESS_KEEPER_AUTONOMOUS_ENABLED:-0}"
    export MASC_OTEL_ENABLED="0"
    exec "$server_exe" --port "$port" --base-path "$base_path"
  ) >"$log_file" 2>&1 &
  printf '%s\n' "$!"
}

harness_stop_server() {
  local pid="${1:-}"
  local wait_sec="${2:-10}"
  if [[ -z "$pid" ]]; then
    return 0
  fi

  if kill -0 "$pid" >/dev/null 2>&1; then
    kill "$pid" >/dev/null 2>&1 || true
    local deadline=$(( $(date +%s) + wait_sec ))
    while kill -0 "$pid" >/dev/null 2>&1; do
      if [[ "$(date +%s)" -ge "$deadline" ]]; then
        kill -9 "$pid" >/dev/null 2>&1 || true
        break
      fi
      sleep 1
    done
  fi
}

harness_print_log_tail() {
  local log_file="$1"
  local lines="${2:-120}"
  if [[ -f "$log_file" ]]; then
    echo "---- tail -n ${lines} ${log_file} ----" >&2
    tail -n "$lines" "$log_file" >&2 || true
  fi
}

# Writes the operator session's request headers to header_file (mode 600), one
# per line for `curl -H @file`: the session cookie, the server's Origin, and
# the CSRF token from GET /auth/session that an unsafe request must echo.
# Run it once the server is ready.
harness_write_operator_session_headers() {
  local port="$1"
  local base_path="$2"
  local header_file="$3"
  local origin="http://127.0.0.1:${port}"
  local session csrf

  session="$(<"$base_path/.masc/auth/local-operator.session")" && [[ -n "$session" ]] || return 1
  (umask 077 && printf 'Cookie: __Host-masc_session=%s\n' "$session" >"$header_file") || return 1
  if ! csrf="$(curl -fsS --max-time 5 -H "@$header_file" "${origin}/auth/session" \
      | jq -er '.csrf_token | strings | select(length > 0)')" || [[ -z "$csrf" ]]; then
    echo "GET /auth/session gave no CSRF token on port $port" >&2
    rm -f "$header_file"
    return 1
  fi
  printf 'Origin: %s\nx-masc-csrf-token: %s\n' "$origin" "$csrf" >>"$header_file"
}
