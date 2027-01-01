#!/usr/bin/env bash
# build-shim.sh
#
# Build masc-exec-shim as a statically linked Linux binary for one or both
# architectures. Static musl linking (Alpine toolchain) removes the glibc
# version dependency, so the same binary runs on any Linux distribution a
# vendor hands out (Debian, Ubuntu, Amazon Linux, RHEL, Alpine, ...).
#
# The build runs inside ocaml/opam containers; nothing is installed on the
# host. A Mac runs them in Apple Container and Linux runs them in Docker. The
# first run per architecture installs dune, yojson, base64 and uuidm
# at the versions masc.opam.locked pins (opam resolves their build-only
# dependencies) into the container and caches it by architecture, compiler,
# those four versions and builder recipe so matching runs skip the opam step.
#
# Usage:
#   scripts/remote-ssh/build-shim.sh [--arch amd64|arm64|all] [--out DIR] [--dns IP] [--notices]
#   scripts/remote-ssh/build-shim.sh --arch amd64|arm64 --print-builder-config
#     Print tag/compiler/packages key-value lines without an engine or filesystem writes.
#   scripts/remote-ssh/build-shim.sh --check-engine
#     Exit 0 when the engine this host builds in answers, and say what to start
#     when it does not. Builds nothing.
#
#   --dns IP is the nameserver of the VM in which Apple Container prepares the
#   builder image. Without it that VM asks the Mac. Docker does not use it.
#
# Output:
#   <out>/masc-exec-shim-linux-<arch>   (default out: dist/remote-ssh)
#   A sha256 line per binary, and a hard failure if the result is not
#   statically linked.
#   With --notices, also <out>/masc-exec-shim-licenses-linux-<arch>.tar.gz:
#   the license notices of what the binary links (masc#39934), the release
#   asset scripts/package-exec-shim-notices.py describes. The release build
#   asks for it; it needs network access, and a refused collection fails the
#   build.
set -euo pipefail

ARCHES="amd64 arm64"
OUT_DIR="dist/remote-ssh"
PRINT_BUILDER_CONFIG=false
NOTICES=false
DNS=""
CHECK_ENGINE=false

while [ $# -gt 0 ]; do
  case "$1" in
    --print-builder-config)
      PRINT_BUILDER_CONFIG=true
      ;;
    --notices)
      NOTICES=true
      ;;
    --check-engine)
      CHECK_ENGINE=true
      ;;
    --arch)
      shift
      case "${1:-}" in
        amd64 | arm64) ARCHES="$1" ;;
        all) ARCHES="amd64 arm64" ;;
        *)
          echo "unknown --arch value: ${1:-}" >&2
          exit 2
          ;;
      esac
      ;;
    --out)
      shift
      OUT_DIR="${1:?--out needs a directory}"
      ;;
    --dns)
      shift
      DNS="${1:?--dns needs an address}"
      ;;
    *)
      echo "unknown argument: $1" >&2
      exit 2
      ;;
  esac
  shift
done

repo_root="$(git rev-parse --show-toplevel)"
compiler_version="$(sed -n 's/^  (ocaml (= \([0-9.]*\)))$/\1/p' "$repo_root/dune-project")"
case "$compiler_version" in
  '' | *[!0-9.]*) echo "build-shim: expected one exact OCaml version in dune-project" >&2; exit 1 ;;
esac
# The opam packages the shim links, at the exact versions masc.opam.locked
# pins for the server build. The builder installs these versions and its key
# names them, so a release bump, which rewrites dune-project's version line,
# reuses the prepared compiler image, and a lock change that moves one of
# these packages prepares a new one.
shim_packages=()
for package in dune yojson base64 uuidm; do
  version="$(sed -n "s/^  \"$package\" {= \"\([^\"]*\)\"}$/\1/p" "$repo_root/masc.opam.locked")"
  case "$version" in
    '' | *[!0-9A-Za-z.~+-]*) echo "build-shim: expected one exact $package version in masc.opam.locked" >&2; exit 1 ;;
  esac
  shim_packages+=("$package.$version")
done
packages="${shim_packages[*]}"
# Local builds and Actions use the same recipe, compiler and package versions.
# Source changes rebuild the shim, but do not invalidate its prepared toolchain.
builder_recipe="$repo_root/scripts/remote-ssh/Dockerfile.shim-builder"
recipe_hash="$(shasum -a 256 "$builder_recipe" | cut -d ' ' -f 1)"
builder_key="$(printf '%s\n' "$compiler_version" "$recipe_hash" "$packages" | shasum -a 256 | cut -d ' ' -f 1)"

if [ "$PRINT_BUILDER_CONFIG" = true ]; then
  case "$ARCHES" in
    amd64|arm64) ;;
    *) echo "--print-builder-config requires one --arch" >&2; exit 2 ;;
  esac
  printf 'tag=masc-shim-build:%s-%s\ncompiler=%s\npackages=%s\n' "$ARCHES" "$builder_key" "$compiler_version" "$packages"
  exit 0
fi

case "$(uname -s)" in
  Darwin)
    engine=container
    engine_answers=(container system status)
    engine_missing="install Apple Container (https://github.com/apple/container)"
    engine_start="start Apple Container: container system start"
    # A container is a VM of its own there, with 1 GB unless a size is named,
    # and the one that prepares images has 2 GB. The first runs Dune with a
    # compiler per CPU, the second builds the OCaml compiler.
    vm_memory=4g
    run_options=(--memory "$vm_memory")
    ;;
  *)
    engine=docker
    engine_answers=(docker version)
    engine_missing="install Docker Engine"
    engine_start="start the Docker daemon"
    run_options=()
    ;;
esac
if ! command -v "$engine" >/dev/null 2>&1; then
  echo "build-shim: $engine is not on PATH; $engine_missing" >&2
  exit 1
fi
if ! "${engine_answers[@]}" >/dev/null; then
  echo "build-shim: $engine does not answer; $engine_start" >&2
  exit 1
fi
if [ "$CHECK_ENGINE" = true ]; then
  exit 0
fi

# RFC host-and-shim-share-one-build-identity. The shim declares the source
# identity lib/build_commit/probe-commit.sh computes, and a server runs only a
# shim whose identity equals its own. Inside the container the dune rule sees
# no checkout (the build directory is outside /src), so the same probe runs
# here on the checkout and its values go in through the environment the rule
# falls back to. A checkout with no identity builds no shim.
identity_env="$(cd "$repo_root" && sh lib/build_commit/probe-commit.sh --print-env)"
identity_args=()
while IFS= read -r assignment; do
  identity_args+=(-e "$assignment")
done <<<"$identity_env"

mkdir -p "$repo_root/$OUT_DIR"
# The unprivileged image user must be able to write to the Linux bind mount.
chmod a+rwx "$repo_root/$OUT_DIR"

prepare_builder() {
  arch="$1"
  tag="masc-shim-build:$arch-$builder_key"
  if "$engine" image inspect "$tag" >/dev/null 2>&1; then
    return 0
  fi
  echo "[build-shim] preparing $tag" >&2
  build=("$engine" build --platform "linux/$arch" --tag "$tag"
    --build-arg "OCAML_COMPILER=$compiler_version"
    --build-arg "SHIM_PACKAGES=$packages")
  if [ "$engine" = docker ]; then
    "${build[@]}" - < "$builder_recipe"
    return
  fi
  build+=(--memory "$vm_memory")
  if [ -n "$DNS" ]; then build+=(--dns "$DNS"); fi
  # Apple Container takes a directory. The recipe copies nothing from it, so
  # it holds the recipe alone.
  context="$(mktemp -d)"
  cp "$builder_recipe" "$context/Dockerfile"
  status=0
  "${build[@]}" "$context" || status=$?
  rm -rf "$context"
  return "$status"
}

build_one() {
  arch="$1"
  out="$repo_root/$OUT_DIR/masc-exec-shim-linux-$arch"
  # The container writes the bytes under this name, and the host installs
  # them as $out with the mode. The container sets no mode through the bind
  # mount: Docker Desktop on macOS mounts the directory as type `fakeowner`,
  # which shows every file as the container user's, and there `install -m 755`
  # on a file the container has just made ends now and then with "setting
  # permissions for ...: Operation not permitted". The host copies the file
  # because it cannot always set the mode in place: on a Linux host whose
  # user is not the image user, a CI runner for one, the file belongs to the
  # image user. The umask keeps that file readable to the host user.
  written="$out.partial"
  rm -f "$written"
  # A new binary leaves an earlier notice archive describing other bytes.
  rm -f "$repo_root/$OUT_DIR/masc-exec-shim-licenses-linux-$arch.tar.gz"
  prepare_builder "$arch"
  echo "[build-shim] building $arch" >&2
  # OCAMLPARAM ccopt makes the final link fully static on musl; the repo's
  # dune files stay untouched and macOS builds are unaffected. -no-pie picks
  # the classic non-PIE static form: Alpine's default static-pie segfaults
  # under x86_64 emulation (Docker on Apple Silicon), and the non-PIE form
  # runs everywhere we can test.
  "$engine" run --rm --platform "linux/$arch" ${run_options[@]+"${run_options[@]}"} \
    -v "$repo_root:/src:ro" \
    -v "$repo_root/$OUT_DIR:/out" \
    -e OCAMLPARAM="_,ccopt=-static,ccopt=-no-pie" \
    "${identity_args[@]}" \
    "$tag" \
    sh -lc 'cd /tmp && opam exec --switch=masc-shim -- dune build --root /src --build-dir /tmp/shimbuild bin/masc_exec_shim.exe \
      && umask 022 \
      && cat /tmp/shimbuild/default/bin/masc_exec_shim.exe > /out/masc-exec-shim-linux-'"$arch"'.partial'
  install -m 755 "$written" "$out"
  rm -f "$written"
  # Non-PIE static reports exactly "statically linked". A dynamic binary
  # would resurrect the glibc-version dependency this script exists to
  # remove, and static-pie is rejected on purpose (see the link flags above).
  if ! grep -q "statically linked" <<<"$(file "$out")"; then
    echo "[build-shim] $out is not statically linked:" >&2
    file "$out" >&2
    exit 1
  fi
  shasum -a 256 "$out"
}

# --notices (masc#39934): the notices are read in the builder that linked the
# shim, from its opam switch and its musl, the way
# scripts/build-linux-release.sh reads the runtime's in its own builder.
# scripts/collect-ocaml-notices.py reads dune's release-profile link rule after
# a release build of the same target, so that build runs here in a build
# directory of its own; the shim installed above is not rebuilt. OPAMSWITCH
# points the collector's own opam calls at the switch that linked the shim.
collect_notices() {
  arch="$1"
  echo "[build-shim] collecting the $arch license notices" >&2
  "$engine" run --rm --platform "linux/$arch" ${run_options[@]+"${run_options[@]}"} \
    -v "$repo_root:/src:ro" \
    -v "$repo_root/$OUT_DIR:/out" \
    -e OCAMLPARAM="_,ccopt=-static,ccopt=-no-pie" \
    -e DUNE_BUILD_DIR=/tmp/shimnotices \
    -e OPAMSWITCH=masc-shim \
    -e SHIM_ARCH="$arch" \
    "${identity_args[@]}" \
    "$tag" \
    sh -lc 'set -e
      cd /src
      opam exec -- dune build --release bin/masc_exec_shim.exe
      opam exec -- python3 scripts/collect-ocaml-notices.py --out /tmp/shim-ocaml-notices bin/masc_exec_shim.exe
      python3 scripts/package-exec-shim-notices.py package --arch "$SHIM_ARCH" \
        --shim "/out/masc-exec-shim-linux-$SHIM_ARCH" --ocaml-notices /tmp/shim-ocaml-notices \
        --output "/out/masc-exec-shim-licenses-linux-$SHIM_ARCH.tar.gz"'
}

for arch in $ARCHES; do
  build_one "$arch"
  if [ "$NOTICES" = true ]; then
    collect_notices "$arch"
  fi
done
