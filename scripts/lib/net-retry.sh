# shellcheck shell=bash
# Sourced by the release build and its workflow. Only the network fetches of a
# release leg retry here: an image pull from Docker Hub and the apt install of
# a container. A build, a test or an assertion is never retried by this file.
#
# NET_RETRY_ATTEMPTS bounds every loop (default 3); the wait between attempts
# grows by NET_RETRY_WAIT_SEC each time (default 20, so 20s then 40s).

net_retry_attempts() { printf '%s\n' "${NET_RETRY_ATTEMPTS:-3}"; }
net_retry_wait() { printf '%s\n' "$(( ${NET_RETRY_WAIT_SEC:-20} * $1 ))"; }

# Names, never values: whether the runner carries a Docker client config, its
# top-level keys, the registries under auths, and any credential store or
# helper. A pull answered "incorrect username or password" while no step logs
# in means the client sent credentials it found here.
docker_credential_report() {
  local dir="${DOCKER_CONFIG:-$HOME/.docker}" file
  file="$dir/config.json"
  if [ ! -f "$file" ]; then
    echo "== docker client config: none at $file"
    return 0
  fi
  echo "== docker client config: $file"
  python3 - "$file" <<'PY' || echo "   (config.json is not readable JSON)"
import json, sys
with open(sys.argv[1]) as handle:
    config = json.load(handle)
print("   keys:", sorted(config))
print("   auths:", sorted(config.get("auths") or {}))
print("   credsStore:", config.get("credsStore"))
print("   credHelpers:", sorted(config.get("credHelpers") or {}))
PY
}

# A public image needs no login. Each attempt pulls with an empty client
# config, so no stored or helper credential reaches the registry and a stale
# one cannot turn into "unauthorized" or a failed-login lockout.
docker_pull_anonymous() {
  local image=$1 attempts attempt anonymous
  attempts=$(net_retry_attempts)
  for attempt in $(seq 1 "$attempts"); do
    anonymous=$(mktemp -d)
    if DOCKER_CONFIG="$anonymous" docker pull "$image"; then
      rm -rf "$anonymous"
      return 0
    fi
    rm -rf "$anonymous"
    if [ "$attempt" -lt "$attempts" ]; then
      echo "== docker pull $image failed (attempt $attempt of $attempts); retrying in $(net_retry_wait "$attempt")s" >&2
      sleep "$(net_retry_wait "$attempt")"
    fi
  done
  echo "== docker pull $image failed after $attempts attempts" >&2
  return 1
}

# Runs inside a container, passed in with `declare -f`. A mirror can publish
# an index before the packages it names, so a 404 is answered by reading the
# index again, not by installing the same stale names once more.
apt_install_retry() {
  local attempts=${NET_RETRY_ATTEMPTS:-3} wait=${NET_RETRY_WAIT_SEC:-20} attempt
  export DEBIAN_FRONTEND=noninteractive
  for attempt in $(seq 1 "$attempts"); do
    if apt-get update -qq \
      && apt-get install -y -qq --no-install-recommends --fix-missing "$@"; then
      return 0
    fi
    if [ "$attempt" -lt "$attempts" ]; then
      echo "== apt-get install failed (attempt $attempt of $attempts); retrying in $((wait * attempt))s" >&2
      sleep "$((wait * attempt))"
    fi
  done
  echo "== apt-get install failed after $attempts attempts" >&2
  return 1
}
