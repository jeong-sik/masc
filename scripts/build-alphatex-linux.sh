#!/usr/bin/env bash
# Builds the archive of Linux music programs that a release carries:
# build-alphatex-linux.sh DIRECTORY puts masc-alphatex-programs-linux-ARCH.tar.gz
# there, for the architecture of this machine.
#
# The programs are compiled in a container whose glibc is the oldest one that
# MASC supports, for the reason in build-linux-release.sh, and the archive
# carries the Swift libraries of that container.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
. "$repo_root/scripts/lib/net-retry.sh"
image=swift:6.4.4-jammy

[ "$#" -eq 1 ] || { echo "usage: scripts/build-alphatex-linux.sh DIRECTORY" >&2; exit 2; }
mkdir -p "$1"
out="$(cd "$1" && pwd)"
case "$(uname -m)" in
  x86_64) arch=x64 ;;
  aarch64|arm64) arch=arm64 ;;
  *) echo "build-alphatex-linux: unsupported architecture $(uname -m)" >&2; exit 2 ;;
esac
asset="masc-alphatex-programs-linux-$arch.tar.gz"
# The image has no Node.js. The official build of the host runs in it as is.
node="$(node -p 'require("node:fs").realpathSync(process.execPath)')"

docker_pull_anonymous "$image"
docker run --rm -v "$repo_root:$repo_root:ro" -v "$node:/usr/local/bin/node:ro" -v "$out:/out" -w "$repo_root" \
  "$image" bash -euc '
    export DEBIAN_FRONTEND=noninteractive
    apt-get -o Acquire::Retries=5 update -q
    apt-get -o Acquire::Retries=5 install -yq --no-install-recommends libasound2-dev
    node tools/alphatex/native-release.mjs pack "/out/$1"
    chown "$2" "/out/$1"
  ' build "$asset" "$(id -u):$(id -g)"

unpacked="$(mktemp -d)"
trap 'rm -rf "$unpacked"' EXIT
tar -xzf "$out/$asset" -C "$unpacked"
bash "$repo_root/scripts/check-glibc-floor.sh" "$(bash "$repo_root/scripts/build-linux-release.sh" --print-floor)" \
  "$unpacked"/music-* "$unpacked"/lib/*.so
