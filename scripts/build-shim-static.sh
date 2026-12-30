#!/usr/bin/env bash
# build-shim-static.sh — build a statically linked Linux masc-exec-shim.
#
# The shim ships to remote Linux hosts as a single static ELF.
# Host (macOS) builds of bin/masc_exec_shim.exe stay dynamic; this script
# produces the Linux artifact on demand inside an ocaml/opam:alpine
# container (musl → true static linking without glibc's NSS caveats).
#
# Usage:
#   scripts/build-shim-static.sh [output-path]
#     default output: <repo>/artifacts/masc-exec-shim
#
# Env overrides:
#   SHIM_BUILD_IMAGE     container image (default: ocaml/opam:alpine-3.24-ocaml-5.5,
#                        matching the repo switch's OCaml 5.5).  Pinned by
#                        tag, NOT digest — once the produced artifact is
#                        confirmed good in the Task 10 fixture, digest-pinning
#                        the image is a deliberate follow-up.
#   SHIM_BUILD_PLATFORM  docker --platform (default: native; use
#                        linux/amd64 to cross-build x86_64 from arm64 via
#                        qemu — slow but works)
#
# Portability note: the /out bind-mount relies on Docker Desktop's
# ownership mapping (files created by the container's unprivileged opam
# user land writable on the macOS host).  On a Linux docker host the
# container uid may not match the host user — adjust the artifact copy
# (e.g. docker --user $(id -u)) there.
#
# The script vendors ONLY the shim's own sources (lib/exec_ssh_protocol,
# lib/exec_shim_config, lib/exec_shim, bin/masc_exec_shim.ml and the small
# libraries they use) into a scratch dune project, so the
# container never needs the full masc dependency set: dune + yojson +
# base64 and uuidm only, pinned to the repo switch's versions. The committed dune
# files are never modified; the static link flag (-ccopt -static) exists
# only in the scratch project's dune file.
#
# After the build, `file` must confirm a fully static ELF — modern
# musl/gcc toolchains report `-static` output as "static-pie linked"
# (still no interpreter, no shared libs), older ones as "statically
# linked" — or the script fails.  The artifact is exercised end-to-end by
# the Task 10 integration fixture and provisioned by the Task 9 bootstrap.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Every file the scratch project is built from, repo-relative. One list, so
# that a caller deciding whether the artifact is stale asks rather than
# repeats: scripts/test-ssh-fixture.sh kept its own copy naming four of
# these eight, so a change to observe_stub.c, to either .mli, or to
# shim_build_id.mli left the fixture exercising the previous binary and
# reporting it as this one's behaviour.
shim_sources=(
  lib/build_commit/source_identity.ml
  lib/build_commit/source_identity.mli
  lib/build_commit/probe-commit.sh
  lib/json_encode/json_encode.ml
  lib/json_encode/json_encode.mli
  lib/exec_ssh_protocol/exec_ssh_protocol.ml
  lib/exec_ssh_protocol/exec_ssh_protocol.mli
  lib/exec_shim_config/exec_shim_config.ml
  lib/exec_shim_config/exec_shim_config.mli
  lib/exec_shim/exec_shim.ml
  lib/exec_shim/exec_shim.mli
  lib/exec_shim/prctl_stub.c
  lib/exec_shim/observe_stub.c
  lib/exec_shim/stream_stub.c
  lib/exec_shim/shim_stream.ml
  lib/exec_shim/shim_stream.mli
  lib/exec_shim/monotonic_stub.c
  lib/exec_shim/shim_clock.ml
  lib/exec_shim/shim_clock.mli
  lib/exec_shim/shim_build_id.mli
  lib/exec_shim/fdpass_stub.c
  lib/exec_shim/shim_fdpass.ml
  lib/exec_shim/agent_stub.c
  lib/exec_shim/shim_policy_relay.ml
  lib/exec_shim/shim_policy_relay.mli
  lib/exec_shim/shim_agent.ml
  lib/exec_shim/shim_agent.mli
  lib/exec_shim/shim_live_paths.ml
  lib/exec_shim/shim_live_paths.mli
  lib/exec_shim/shim_libraries.inc
  bin/masc_exec_shim.ml
)

# --print-sources answers with absolute paths and builds nothing. Answered
# before the docker checks below, because a caller asking what the artifact
# depends on does not need a daemon.
if [ "${1:-}" = "--print-sources" ]; then
  for source in "${shim_sources[@]}"; do
    printf '%s/%s\n' "$repo_root" "$source"
  done
  exit 0
fi

out_path="${1:-"$repo_root/artifacts/masc-exec-shim"}"
image="${SHIM_BUILD_IMAGE:-ocaml/opam:alpine-3.24-ocaml-5.5@sha256:26fd4d0f59645826da3865d6546f71c5c7ceb6f340223bbc3391a24648e0decf}"

# Dep versions pinned to the repo opam switch.
dune_version=3.24.1
yojson_version=3.0.0
base64_version=3.5.2
uuidm_version=0.9.10

if ! command -v docker >/dev/null 2>&1; then
  echo "build-shim-static: docker is not installed or not on PATH" >&2
  exit 1
fi
if ! docker version >/dev/null 2>&1; then
  echo "build-shim-static: docker daemon is not reachable" >&2
  exit 1
fi

# Under the repo and not $TMPDIR or /tmp. The docker daemon resolves a bind
# mount on its own filesystem: on macOS it shares the Mac's /Users but hands
# out its own /tmp, and $TMPDIR is /var/folders, which it does not share at
# all. A source path it cannot see is not an error -- it arrives as an empty
# directory -- so the whole scratch project silently went missing and dune
# reported that it could not find a project root. dist/ is ignored by git.
mkdir -p "$repo_root/dist"
stage="$(mktemp -d "$repo_root/dist/shim-static.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/src" "$stage/out"
# The isolated artifact directory is written by the image user, whose uid
# can differ from the Linux CI host user. Sources remain read-only.
chmod a+rwx "$stage/out"

for source in "${shim_sources[@]}"; do
  cp "$repo_root/$source" "$stage/src/"
done

# Write the build identity this artifact reports through its probe. In the
# repo a dune rule generates this module (the release comes from
# dune-project); this scratch project has no package, so the script writes
# the same two values itself. git is a build dependency here the way dune is;
# a build outside a git tree falls back to the date, which still
# distinguishes two builds of the same day.
build_id="$(git -C "$repo_root" rev-parse --short=8 HEAD 2>/dev/null \
  || date -u +%Y%m%d)"
release="$(sed -n 's/^(version \(.*\))$/\1/p' "$repo_root/dune-project" | sed -n '1p')"
[ -n "$release" ] || { echo "no (version ...) in dune-project" >&2; exit 1; }
{
  printf 'let suffix = "+%s"\n' "$build_id"
  printf 'let release = "%s"\n' "$release"
} > "$stage/src/shim_build_id.ml"

# The source identity the shim declares (RFC
# host-and-shim-share-one-build-identity), from the probe the repo's dune rule
# runs, here on the checkout: the container sees only the copied sources. A
# checkout with no identity builds no shim, because no server would run it.
(cd "$repo_root" && sh lib/build_commit/probe-commit.sh --print-env) >/dev/null
(cd "$repo_root" && sh lib/build_commit/probe-commit.sh) > "$stage/src/build_commit_generated.ml"

cat > "$stage/src/dune-project" <<'EOF'
(lang dune 3.0)
EOF

# The shim's own libraries come from lib/exec_shim/shim_libraries.inc, the
# file lib/exec_shim/dune includes, so a library or stub added there reaches
# this build too. Only what differs is written here: the libraries that have
# a dune file of their own, without the repo's package name, and the
# executable with its static link flag.
cat > "$stage/src/dune" <<'EOF'
(library
 (name masc_build_commit)
 (wrapped false)
 (modules build_commit_generated source_identity))

(library
 (name masc_json_encode)
 (wrapped false)
 (modules json_encode))

(library
 (name exec_ssh_protocol)
 (modules exec_ssh_protocol)
 (libraries yojson base64 uuidm (re_export masc_build_commit) masc_json_encode))

(library
 (name exec_shim_config)
 (modules exec_shim_config)
 (libraries exec_ssh_protocol))

(include shim_libraries.inc)

(executable
 (name masc_exec_shim)
 (modules masc_exec_shim)
 (libraries exec_shim)
 (link_flags -ccopt -static))
EOF

platform_args=()
if [ -n "${SHIM_BUILD_PLATFORM:-}" ]; then
  platform_args=(--platform "$SHIM_BUILD_PLATFORM")
fi

# ${platform_args[@]+...} guard: bash 3.2 (macOS /bin/bash) treats
# "${empty_array[@]}" as unbound under set -u.
docker run --rm ${platform_args[@]+"${platform_args[@]}"} \
  -v "$stage/src:/src:ro" \
  -v "$stage/out:/out" \
  "$image" sh -euxc "
    command -v gcc >/dev/null 2>&1 || apk add --no-cache build-base
    opam install -y dune.$dune_version yojson.$yojson_version base64.$base64_version uuidm.$uuidm_version
    eval \$(opam env)
    # The image runs as the unprivileged opam user; / is not writable.
    cp -r /src \"\$HOME/work\"
    cd \"\$HOME/work\"
    # An unshared bind mount arrives as an empty directory. Say that, rather
    # than letting dune report that it cannot find the root of a project it
    # was never given.
    [ -f dune-project ] || {
      echo 'build-shim-static: the staged sources did not reach the container; check the docker daemon file sharing for /tmp' >&2
      exit 1
    }
    dune build ./masc_exec_shim.exe
    cp _build/default/masc_exec_shim.exe /out/masc-exec-shim
    strip /out/masc-exec-shim 2>/dev/null || true
  "

file_out="$(file "$stage/out/masc-exec-shim")"
echo "build-shim-static: $file_out"
case "$file_out" in
  *"statically linked"* | *"static-pie linked"*)
    case "$file_out" in
      *"dynamically linked"* | *"interpreter"*)
        echo "build-shim-static: FAIL — artifact has a dynamic interpreter" >&2
        exit 1 ;;
    esac ;;
  *)
    echo "build-shim-static: FAIL — artifact is not a statically linked ELF" >&2
    exit 1 ;;
esac

mkdir -p "$(dirname "$out_path")"
cp "$stage/out/masc-exec-shim" "$out_path"
chmod +x "$out_path"
echo "build-shim-static: wrote $out_path"
