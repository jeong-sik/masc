#!/usr/bin/env bash
# Run a command as the calling user in a network of its own.
#
# Only loopback exists there, so no request can leave the machine. The host
# names of the real model services point at loopback, and a certificate
# authority made for this run answers for them: an account connected on the
# screen keeps its real address and still reaches the stand-in.
#
# usage: isolated.sh <new work folder> <command> [argument...]
# The command gets the certificate as <work folder>/services.crt (key: .key).
set -euo pipefail

if [ "${GITHUB_ACTIONS:-}" != true ]; then
  echo "isolated.sh changes the trusted certificates and /etc/hosts; it runs on a CI runner only" >&2
  exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
work="$1"
shift
mkdir -p "$work"
mapfile -t hosts < <(grep -oE 'https://[^/"]+' "$here/../../config/model-services.toml" \
  | sed 's|https://||' | grep -v '^github\.com$' | sort -u)

names="$(printf 'DNS:%s,' "${hosts[@]}")"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
  -subj "/CN=models acceptance stand-in" -keyout "$work/authority.key" -out "$work/authority.crt" \
  -addext "keyUsage=critical,keyCertSign,cRLSign" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
  -subj "/CN=stand-in services" -keyout "$work/services.key" -out "$work/services.csr" 2>/dev/null
openssl x509 -req -in "$work/services.csr" -CA "$work/authority.crt" -CAkey "$work/authority.key" \
  -CAcreateserial -days 2 -extfile <(echo "subjectAltName=${names%,}") -out "$work/services.crt" 2>/dev/null
sudo cp "$work/authority.crt" /usr/local/share/ca-certificates/models-acceptance.crt
sudo update-ca-certificates >/dev/null
printf '127.0.0.1 %s\n' "${hosts[@]}" | sudo tee -a /etc/hosts >/dev/null
echo "stand-in names: ${hosts[*]}"

# shellcheck disable=SC2016 # expanded by the inner shell
exec sudo unshare --net -- /bin/bash -c '
  set -euo pipefail
  uid="$1" gid="$2" home="$3" path="$4" browsers="$5"
  shift 5
  ip link set lo up
  sysctl -q -w net.ipv4.ip_unprivileged_port_start=0
  exec setpriv --reuid="$uid" --regid="$gid" --init-groups \
    env -i HOME="$home" PATH="$path" LANG=C.UTF-8 PLAYWRIGHT_BROWSERS_PATH="$browsers" GITHUB_ACTIONS=true "$@"
' isolated "$(id -u)" "$(id -g)" "$HOME" "$PATH" "${PLAYWRIGHT_BROWSERS_PATH:-}" "$@"
