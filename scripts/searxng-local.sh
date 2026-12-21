#!/usr/bin/env bash
# Local SearXNG helper for the MASC-owned WebSearch backend.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

IMAGE="${MASC_SEARXNG_IMAGE:-}"
CONTAINER="${MASC_SEARXNG_CONTAINER:-masc-searxng}"
HOST="${MASC_SEARXNG_HOST:-127.0.0.1}"
case "$HOST" in
  \[*\]) HOST="${HOST#\[}"; HOST="${HOST%\]}" ;;
  localhost) HOST=127.0.0.1 ;;
esac
PORT="${MASC_SEARXNG_PORT:-8888}"
CONTAINER_PORT="${MASC_SEARXNG_CONTAINER_PORT:-8080}"
TIMEOUT_SEC="${MASC_SEARXNG_SMOKE_TIMEOUT_SEC:-10}"

usage() {
  cat >&2 <<'EOF'
Usage: scripts/searxng-local.sh <start|status|smoke|logs|stop> [args]

Commands:
  start          Create settings.yml if needed and start the Docker container.
                 Needs a config directory; see MASC_SEARXNG_CONFIG_DIR below.
  status         Print container status and probe /healthz when running.
  smoke [query]  Run a JSON search request. Defaults to "Tortoise Glass Museum".
  logs [lines]   Show recent container logs. Defaults to 80 lines.
  stop           Stop the container without removing it.

Environment:
  MASC_SEARXNG_CONFIG_DIR   Config directory. Defaults to $XDG_DATA_HOME/masc-searxng,
                            else $HOME/.local/share/masc-searxng. Host-global on
                            purpose: the container name and published port are
                            global, so a per-workspace directory would leave a
                            second workspace starting the first one's container.
  MASC_SEARXNG_PORT         Host port. Defaults to 8888.
  MASC_SEARXNG_HOST         Docker bind address. Defaults to 127.0.0.1.
  MASC_SEARXNG_CONTAINER    Container name. Defaults to masc-searxng.
  MASC_SEARXNG_IMAGE        Docker image. Defaults to web_search.searxng_image in config/runtime.toml.
EOF
}

die() {
  echo "error: $*" >&2
  exit 1
}

# Only `start` reads the config directory. It is host-global (XDG data
# home): the container name and published port are global, so a
# per-workspace directory would leave a second workspace starting the first
# one's container (#43181 item 6).
config_dir() {
  local named="${MASC_SEARXNG_CONFIG_DIR:-}" xdg="${XDG_DATA_HOME:-}" home="${HOME:-}"
  # A value of only spaces names nothing.
  if [ -n "${named//[[:space:]]/}" ]; then
    printf '%s\n' "$named"
  elif [ -n "${xdg//[[:space:]]/}" ]; then
    printf '%s\n' "$xdg/masc-searxng"
  elif [ -n "${home//[[:space:]]/}" ]; then
    printf '%s\n' "$home/.local/share/masc-searxng"
  else
    die "MASC_SEARXNG_CONFIG_DIR is required (no XDG_DATA_HOME or HOME to default from)"
  fi
}

require_docker() {
  command -v docker >/dev/null 2>&1 || die "docker is required"
}

format_host() {
  case "$1" in
    *:*) printf '[%s]' "$1" ;;
    *) printf '%s' "$1" ;;
  esac
}

same_host() {
  [[ "$1" == "$2" ]] && return 0
  [[ "$1" == *:* || "$2" == *:* ]] || return 1
  command -v python3 >/dev/null 2>&1 || return 1
  # Docker can compress IPv6 or report an IPv4-mapped address as IPv4.
  python3 -I - "$1" "$2" <<'PY'
from ipaddress import ip_address
import sys

def address(text):
    value = ip_address(text)
    mapped = getattr(value, "ipv4_mapped", None)
    return value if mapped is None else mapped

try:
    sys.exit(0 if address(sys.argv[1]) == address(sys.argv[2]) else 1)
except ValueError:
    sys.exit(1)
PY
}

searxng_url() {
  local peer="$HOST"
  case "$HOST" in
    0.0.0.0) peer=127.0.0.1 ;;
    ::) peer=::1 ;;
    *:*)
      if [[ "$HOST" != *[!0:]* ]] && same_host "$HOST" "::"; then
        peer=::1
      elif [[ "$HOST" == *:[fF][fF][fF][fF]:* ]] && same_host "$HOST" "0.0.0.0"; then
        peer=127.0.0.1
      fi
      ;;
  esac
  printf 'http://%s:%s\n' "$(format_host "$peer")" "$PORT"
}

fixed_port() {
  local text="$1"
  case "$text" in
    ''|*[!0-9]*) return 1 ;;
  esac
  [ "${#text}" -le 5 ] && [ "$((10#$text))" -gt 0 ] && [ "$((10#$text))" -le 65535 ] || return 1
  printf '%d\n' "$((10#$text))"
}

resolve_ports() {
  PORT="$(fixed_port "$PORT")" || die "MASC_SEARXNG_PORT must specify a fixed TCP port (1–65535)"
  CONTAINER_PORT="$(fixed_port "$CONTAINER_PORT")" || die "MASC_SEARXNG_CONTAINER_PORT must specify a TCP port (1–65535)"
}

generate_secret() {
  if [ -n "${MASC_SEARXNG_SECRET_KEY:-}" ]; then
    printf '%s\n' "$MASC_SEARXNG_SECRET_KEY"
  elif command -v openssl >/dev/null 2>&1; then
    openssl rand -hex 32
  elif command -v uuidgen >/dev/null 2>&1; then
    uuidgen
  else
    printf 'masc-local-searxng-%s\n' "$(date +%s)"
  fi
}

ensure_settings() {
  local settings="$CONFIG_DIR/settings.yml"
  if [ -f "$settings" ]; then
    return 0
  fi

  mkdir -p "$CONFIG_DIR"
  local secret
  secret="$(generate_secret)"
  # This body must stay byte-equal to Sandbox_prerequisites.searxng_settings
  # for the same key. No server.bind_address/port: the image execs granian,
  # which binds from GRANIAN_HOST/GRANIAN_PORT, and those two settings only
  # apply to a direct `python searx/webapp.py` run (#43181).
  cat >"$settings" <<EOF
use_default_settings: true

search:
  formats:
    - html
    - json

server:
  limiter: false
  secret_key: "$secret"
EOF
  echo "[searxng-local] wrote $settings" >&2
}

container_exists() {
  docker inspect "$CONTAINER" >/dev/null 2>&1
}

container_running() {
  [ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER" 2>/dev/null || true)" = "true" ]
}

require_binding() {
  local field="$1" format inspection bind_host bind_port container_id matched=false
  format="{{println .Id}}{{with $field}}{{range (index . \"$CONTAINER_PORT/tcp\")}}{{.HostIp}}|{{.HostPort}}{{println}}{{end}}{{end}}"
  inspection="$(docker inspect --type container --format "$format" "$CONTAINER")" ||
    die "could not inspect the Docker binding for $CONTAINER"
  {
    IFS= read -r container_id
    case "$container_id" in ''|*[!a-f0-9]*) die "could not identify Docker container $CONTAINER" ;; esac
    [ "${#container_id}" -eq 64 ] || die "could not identify Docker container $CONTAINER"

    # Starting a container activates every configured binding for this port.
    while IFS='|' read -r bind_host bind_port; do
      if [[ "$bind_port" == "$PORT" ]] && same_host "$bind_host" "$HOST"; then
        matched=true
        if [[ "$field" == ".NetworkSettings.Ports" ]]; then
          break
        fi
      elif [[ "$field" == ".HostConfig.PortBindings" ]]; then
        die "$CONTAINER is configured to publish $CONTAINER_PORT/tcp at $(format_host "${bind_host:-Docker default host}"):${bind_port:-Docker-selected port}." \
            "Start requires only $(format_host "$HOST"):$PORT. Check docker inspect $CONTAINER."
      fi
    done
  } <<<"$inspection"
  if [[ "$matched" == true ]]; then
    printf '%s\n' "$container_id"
    return 0
  fi
  die "$CONTAINER does not map $(format_host "$HOST"):$PORT to $CONTAINER_PORT/tcp. Check docker inspect $CONTAINER and set MASC_SEARXNG_HOST and MASC_SEARXNG_PORT to its binding."
}

default_searxng_image() {
  local toml="$REPO_ROOT/config/runtime.toml"
  if [ -f "$toml" ]; then
    awk '
      /^\[web_search\][[:space:]]*$/ { in_ws = 1; next }
      /^\[/ { in_ws = 0 }
      in_ws && /^searxng_image[[:space:]]*=/ {
        sub(/^[^"]*"/, "")
        sub(/".*$/, "")
        if ($0 != "") {
          print
          found = 1
          exit
        }
      }
      END { if (!found) exit 1 }
    ' "$toml" && return 0
  fi
  die "MASC_SEARXNG_IMAGE is required (could not read web_search.searxng_image from $toml)"
}

cmd_start() {
  local inspected_container_id image
  CONFIG_DIR="$(config_dir)"
  require_docker
  resolve_ports
  image="${IMAGE:-$(default_searxng_image)}"

  if container_exists; then
    if container_running; then
      require_binding .NetworkSettings.Ports >/dev/null
      ensure_settings
      echo "[searxng-local] container already running: $CONTAINER"
    else
      inspected_container_id="$(require_binding .HostConfig.PortBindings)"
      ensure_settings
      docker start "$inspected_container_id" >/dev/null
      echo "[searxng-local] started existing container: $CONTAINER"
    fi
  else
    ensure_settings
    # Hardening measured 2026-10-17 on the pinned image: boots, /healthz
    # 200, /search answers, with both flags. The entrypoint chowns its mounts
    # (ignored noise on this read-only one) and execs granian as the same uid.
    docker run \
      --name "$CONTAINER" \
      -d \
      --restart unless-stopped \
      --cap-drop ALL \
      --security-opt no-new-privileges:true \
      -p "$(format_host "$HOST"):$PORT:$CONTAINER_PORT" \
      -v "$CONFIG_DIR:/etc/searxng:ro" \
      "$image" >/dev/null
    echo "[searxng-local] started new container: $CONTAINER"
  fi

  printf '[searxng-local] save the address for masc: masc web-search-setup --searxng-url %q\n' "$(searxng_url)"
  echo "[searxng-local] run: $REPO_ROOT/scripts/searxng-local.sh smoke"
}

cmd_status() {
  require_docker
  resolve_ports

  if ! container_exists; then
    echo "[searxng-local] container missing: $CONTAINER"
    exit 1
  fi

  docker ps \
    --filter "name=^/${CONTAINER}$" \
    --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'

  if container_running; then
    require_binding .NetworkSettings.Ports >/dev/null
    curl -fsS --max-time "$TIMEOUT_SEC" "$(searxng_url)/healthz" >/dev/null
    echo "[searxng-local] healthz ok: $(searxng_url)"
  fi
}

cmd_smoke() {
  resolve_ports
  local query="${*:-Tortoise Glass Museum}"
  local payload
  payload="$(
    curl -fsS \
      --max-time "$TIMEOUT_SEC" \
      --get "$(searxng_url)/search" \
      --data-urlencode "q=$query" \
      --data "format=json"
  )"

  if command -v jq >/dev/null 2>&1; then
    local count
    count="$(printf '%s\n' "$payload" | jq '.results | length')"
    if [ "$count" -lt 1 ]; then
      die "search returned no results for query: $query"
    fi
    printf '%s\n' "$payload" \
      | jq -r '.results[:5][] | [.title, .url] | @tsv'
  else
    printf '%s\n' "$payload"
  fi
}

cmd_logs() {
  require_docker
  local lines="${1:-80}"
  docker logs --tail "$lines" "$CONTAINER"
}

cmd_stop() {
  require_docker
  if ! container_exists; then
    echo "[searxng-local] container missing: $CONTAINER"
    return 0
  fi
  docker stop "$CONTAINER" >/dev/null
  echo "[searxng-local] stopped: $CONTAINER"
}

case "${1:-}" in
  start)
    shift
    cmd_start "$@"
    ;;
  status)
    shift
    cmd_status "$@"
    ;;
  smoke)
    shift
    cmd_smoke "$@"
    ;;
  logs)
    shift
    cmd_logs "$@"
    ;;
  stop)
    shift
    cmd_stop "$@"
    ;;
  -h|--help|"")
    usage
    ;;
  *)
    usage
    die "unknown command: $1"
    ;;
esac
