#!/usr/bin/env bash
# quickstart.sh — seed a local workspace, start MASC, issue an MCP client
# token, and open the dashboard signed in, on macOS or Linux.
#
# It seeds the runtime config (runtime.toml / prompts) BEFORE seeding a keeper
# team, because the server only backfills a config root it did not create —
# team-first would leave runtime.toml missing.
# An optional team inherits [runtime].default, so no model catalog is edited
# and config stays coherent with runtime.toml.
#
# Usage:
#   ./quickstart.sh                       # build+run workspace server, open dashboard signed in
#   ./quickstart.sh --base-path DIR       # isolated runtime state dir (default: ~/masc-quickstart)
#   ./quickstart.sh --team PRESET         # optional Keeper preset (for example: classic)
#   ./quickstart.sh --port N              # HTTP port (default: 8935)
#   ./quickstart.sh --no-open             # do not open the browser
#   ./quickstart.sh --no-start            # seed only; do not start the server
#
# Env:
#   MASC_QUICKSTART_HOME  Default base path when --base-path is omitted.

set -euo pipefail

c_grn=$(printf '\033[32m'); c_yel=$(printf '\033[33m'); c_red=$(printf '\033[31m')
c_cya=$(printf '\033[36m'); c_dim=$(printf '\033[2m'); c_off=$(printf '\033[0m')
[ -t 1 ] || { c_grn=""; c_yel=""; c_red=""; c_cya=""; c_dim=""; c_off=""; }
log()  { printf '%s==>%s %s\n' "$c_grn" "$c_off" "$*"; }
step() { printf '\n%s## %s%s\n' "$c_cya" "$*" "$c_off"; }
warn() { printf '%swarn:%s %s\n' "$c_yel" "$c_off" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$c_red" "$c_off" "$*" >&2; exit 1; }

CALLER_DIR="$PWD"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

BASE_PATH="${MASC_QUICKSTART_HOME:-$HOME/masc-quickstart}"
TEAM="none"
PORT="8935"
OPEN_BROWSER=1
START_SERVER=1

while [ $# -gt 0 ]; do
  case "$1" in
    --base-path)  BASE_PATH="${2:?}"; shift 2 ;;
    --team)       TEAM="${2:?}"; shift 2 ;;
    --port)       PORT="${2:?}"; shift 2 ;;
    --no-open)    OPEN_BROWSER=0; shift ;;
    --no-start)   START_SERVER=0; shift ;;
    -h|--help)    grep '^#' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
done

case "$BASE_PATH" in
  # A quoted ~ arrives here as it was typed; the server expands it too.
  \~|\~/*) BASE_PATH="${HOME:?}${BASE_PATH#\~}" ;;
  /*) ;;
  *) BASE_PATH="$CALLER_DIR/$BASE_PATH" ;;
esac

DASHBOARD_URL="http://127.0.0.1:${PORT}/dashboard"
MASC_EXE="$SCRIPT_DIR/_build/default/bin/main_eio.exe"

# ---- default runtime ---------------------------------------------------------
# config/runtime.toml seeds [runtime.orders.main] over claude-code and codex.
# Official clients use their own sign-ins; connect another provider via
# `masc setup` or `masc models connect`.
report_default_runtime() {
  local found=()
  if command -v claude >/dev/null 2>&1; then found+=("claude"); fi
  if command -v codex >/dev/null 2>&1; then found+=("codex"); fi
  if [ "${#found[@]}" -gt 0 ]; then
    log "seeded [runtime.orders.main] uses claude-code / codex (found on PATH: ${found[*]})"
  else
    log "seeded [runtime.orders.main] uses claude-code / codex, neither found on PATH;"
    log "  sign in with Claude Code or Codex, or connect another provider via"
    log "  masc setup / masc models connect"
  fi
}

# ---- seed config + team (native) ---------------------------------------------
seed_catalogs() {
  local base="$1"
  local cfg="$base/.masc/config"
  mkdir -p "$cfg"
  # Copy-if-missing so re-runs never clobber operator edits. Order matters:
  # this config must exist before the team is seeded (see file header).
  local f
  for f in runtime.toml; do
    if [ ! -e "$cfg/$f" ]; then cp "config/$f" "$cfg/$f"; log "seeded config/$f"; fi
  done
  if [ ! -d "$cfg/prompts" ] && [ -d "config/prompts" ]; then
    cp -R "config/prompts" "$cfg/prompts"; log "seeded config/prompts/"
  fi
}

# The running server issues a personal access token to the local operator,
# and the env client prints the exports an MCP client sources.
write_mcp_client_env() {
  local env_file="$BASE_PATH/.masc/config/mcp-client.env"
  local tmp_file="$env_file.tmp.$$"
  local config_log="$BASE_PATH/.masc/quickstart-mcp-config.log"

  [ -x "$MASC_EXE" ] || die "built MASC binary not found at $MASC_EXE"
  mkdir -p "$(dirname "$env_file")"
  if ! (umask 077; "$MASC_EXE" mcp-config \
      --base-path "$BASE_PATH" \
      --port "$PORT" \
      --client env \
      --client-env MASC_TOKEN >"$tmp_file") 2>"$config_log"; then
    rm -f "$tmp_file"
    warn "could not issue the MCP client token; inspect $config_log"
    return 1
  fi
  mv "$tmp_file" "$env_file"
  chmod 600 "$env_file"
  log "wrote MCP client exports to $env_file"
}

# ---- readiness wait ----------------------------------------------------------
port_has_listener() {
  local port="$1"
  if command -v lsof >/dev/null 2>&1 && lsof -ti "tcp:${port}" -sTCP:LISTEN >/dev/null 2>&1; then
    return 0
  fi
  (: </dev/tcp/127.0.0.1/"${port}") >/dev/null 2>&1
}

wait_for_ready() {
  local port="$1" max="${2:-60}" pid="${3:-}" waited=0
  while [ "$waited" -lt "$max" ]; do
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      echo >&2
      return 1
    fi
    if curl -fsS --max-time 2 "http://127.0.0.1:${port}/health/ready" >/dev/null 2>&1; then
      if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
        echo >&2
        return 1
      fi
      return 0
    fi
    sleep 1; waited=$((waited + 1))
    printf '%s   waiting for server readiness... (%ds/%ds)%s\r' "$c_dim" "$waited" "$max" "$c_off" >&2
  done
  echo >&2
  return 1
}

# `masc dashboard` opens the dashboard signed in as the local operator.
open_browser() {
  [ "$OPEN_BROWSER" -eq 1 ] || return 0
  "$MASC_EXE" dashboard --base-path "$BASE_PATH" --port "$PORT" \
    || warn "could not open the dashboard signed in; run the Sign in command above"
}

print_success() {
  local team_summary="none (workspace server only)"
  if [ "$TEAM" != "none" ]; then
    team_summary="$TEAM keepers on the configured default runtime"
  fi
  cat <<EOF

${c_grn}MASC is up.${c_off}

  Dashboard:  ${c_cya}${DASHBOARD_URL}${c_off}
  Sign in:    "${MASC_EXE}" dashboard --base-path "${BASE_PATH}" --port ${PORT}
  Health:     http://127.0.0.1:${PORT}/health
  MCP:        http://127.0.0.1:${PORT}/mcp
  Keepers:    ${team_summary}
  State dir:  ${BASE_PATH}/.masc
  MCP auth:   source "${BASE_PATH}/.masc/config/mcp-client.env"

  ${c_dim}Stop (native): kill \$(lsof -ti tcp:${PORT} -sTCP:LISTEN)
  Client setup: docs/MCP-TEMPLATE.md${c_off}
EOF
}

# ---- run ---------------------------------------------------------------------
run_quickstart() {
  command -v dune >/dev/null 2>&1 || warn "dune not found; start-masc.sh will fail if no prebuilt binary exists"

  step "Seed runtime config catalogs"
  seed_catalogs "$BASE_PATH"

  if [ "$TEAM" != "none" ]; then
    report_default_runtime
    step "Seed Keeper team ('$TEAM')"
    bash scripts/seed-team.sh --preset "$TEAM" --base-path "$BASE_PATH"
  else
    log "no Keeper preset requested"
  fi

  if [ "$START_SERVER" -eq 0 ]; then
    log "seed complete; skipping server start (--no-start)"
    if [ "$TEAM" != "none" ]; then
      log "start later with: ./start-masc.sh --http --base-path '$BASE_PATH' --port $PORT"
    else
      log "start later with: ./start-masc.sh --http --base-path '$BASE_PATH' --port $PORT"
    fi
    return 0
  fi

  if port_has_listener "$PORT"; then
    die "port $PORT is already in use; pass --port N or stop the existing listener"
  fi

  # Built first, so that the readiness wait below counts only the start.
  step "Build the server and the dashboard (this can take a while on first build)"
  ./start-masc.sh --http --base-path "$BASE_PATH" --port "$PORT" --build-only \
    || die "the server was not built; the reason is above"

  step "Start the server"
  MASC_LOG_FILE="$BASE_PATH/.masc/quickstart-server.log"
  export MASC_LOG_FILE
  # start-masc.sh seeds nothing over our config root (it already exists), and
  # serves the SPA + MCP on $PORT.
  ( ./start-masc.sh --http --base-path "$BASE_PATH" --port "$PORT" ) &
  SERVER_PID=$!
  # Detach so the server keeps running after quickstart returns.
  disown "$SERVER_PID" 2>/dev/null || true
  log "server starting (pid $SERVER_PID, log: $MASC_LOG_FILE)"

  if wait_for_ready "$PORT" "${MASC_QUICKSTART_HEALTH_TIMEOUT:-180}" "$SERVER_PID"; then
    write_mcp_client_env
    print_success
    open_browser
  else
    warn "the server did not become ready"
    # The log starts with the server, so a start that ended earlier has none.
    if [ -f "$MASC_LOG_FILE" ]; then
      warn "  tail -n 40 '$MASC_LOG_FILE'"
    fi
    exit 1
  fi
}

# ---- main --------------------------------------------------------------------
printf '%sMASC quickstart%s  (team=%s, port=%s)\n' "$c_grn" "$c_off" "$TEAM" "$PORT"
run_quickstart
