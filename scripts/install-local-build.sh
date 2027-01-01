#!/usr/bin/env bash
# Build this checkout's masc and masc-tui and install them into a prefix. The
# deployment preflight helper and gate are installed into the prefix too, so
# the preflight an operator runs there is the one this build produced
# (#39224).
#
# Before anything is replaced, the new build judges the runtime.toml of the
# workspace its server runs on (#39311). Stored-history audits are a separate
# deployment operation; local binary replacement does not read every store.
# A runtime.toml refusal leaves every binary and
# process as it was. An install that cannot run the check stops the same way,
# with exit status 2: no workspace found, no helper in --build-dir, or a helper
# that predates the check. A workspace that does not exist yet has no
# runtime.toml to judge (the server creates it on its first start), so the
# install says so and goes on. A non-directory path, a broken symlink or an
# unobservable path is not a new workspace and stops the install.
#
# The server runs only a guest exec shim built from its own source (#52968,
# RFC host-and-shim-share-one-build-identity), so the shim goes with the
# server (#53164). --guest-shim-artifact installs a trusted CI bundle after
# checking the staged binary's source identity, architecture and SHA-256.
# Without that option, when the workspace shim declares another source identity
# than this build's main_eio.exe, or none, scripts/remote-ssh/build-shim.sh
# builds a new one from this checkout for the guest architecture the old
# shim's ELF header names. That holds for a release shim too (one with a
# sha256 sidecar, #53296): the sidecar says where the bytes came from, and
# whether this build's server runs them is the identity they declare. The
# new shim must declare this build's identity. It replaces the old one in
# one rename, and the old one stays beside it as masc-exec-shim.previous,
# which holds only the shim the latest rebuild replaced. The sidecar of a
# replaced release shim is removed: it is the sha256 of the old bytes, and
# the server refuses a shim whose sidecar names other bytes. All of this happens
# before any binary is replaced. When the shim must be rebuilt, a checkout
# that is no longer the source of main_eio.exe stops the install with exit
# status 1 before the shim is built, and the refusal names the --from command that
# builds where other sessions do not pull.
# A failed build (build-shim.sh needs Apple Container on a Mac and Docker on
# Linux), an architecture
# this cannot build or a built shim of another source stops the install with
# exit status 1. Until the server is published, rollback restores the shim,
# its checksum sidecar and the previous-shim file. A build refusal gives
# the command that builds the shim by hand. A shim that declares this build's
# identity is kept, with its sidecar when that names the shim's sha256; a
# sidecar that names other bytes is removed, because the server refuses the
# pair. A workspace with no shim is given none.
#
# The server still running refuses the new shim from this install until
# masc restart, as the restarted server refused the old one before (#53164):
# its readiness check reads the shim again for every guest it has not
# verified. So restart right after installing. To go back before a restart,
# rename masc-exec-shim.previous to masc-exec-shim. A sidecar removed with
# the replaced shim does not come back that way, and the server runs the shim
# without one.
#
# scripts/install.sh places a release shim. This script only rebuilds a shim
# from the checkout.
#
# A Dashboard beside the installed server declares a source identity
# (<commit>/clean or <commit>/modified:<digest>), as the staged binary does.
# The install keeps a bundle of the binary's source, and otherwise replaces it
# with the checkout's built bundle and keeps no copy of the one it replaced.
# A bundle of another source is installed with a warning. With no checkout
# bundle whose identity can be read, or a Dashboard build that failed, the
# bundle in place stays, with a warning. If neither location has a built
# bundle, a binary-only install is allowed. A normal build prepares the
# Dashboard from its checkout. --skip-build uses the existing output of
# build-dashboard-if-needed.sh. A guest exec shim is different: the server
# refuses one of another source, so a checkout that no longer is the build's
# source stops the install before the Dashboard is built.
#
# Pele, the TUI's Mermaid and SVG renderer, goes with masc-tui (#47301). A
# prefix that holds masc-pele gets this checkout's tools/pele through
# scripts/install-pele.sh. A prefix with none is given none, because Pele needs
# Node.js 22 and pnpm. A failed Pele install is a warning, not a failed install.
#
# masc carries Music Studio (scripts/build-music-studio.sh) and the program that
# draws for Design Studio (scripts/build-design-studio.sh). The terminal's music
# programs, masc-alphatex, go with masc the same way as Pele (#57537): a prefix
# that holds them gets this checkout's tools/alphatex through
# scripts/install-alphatex.sh, a prefix with none is given none, and a failed
# install of them is a warning, not a failed install.
#
# The builtin Skills of the workspace go with masc too. Server start never
# replaces an installed Skill (docs/guides/builtin-skill-updates.md), so the
# masc just installed does it here. A Skill edited since its installation is
# kept, and a failure is a warning, not a failed install.
#
# A radio station that scripts/install-radio.py published into the workspace
# goes with masc as well, with the options, webhooks and cables it has. A
# station that cannot follow, for one because the checkout is not merged, stays
# as it is with a warning. Stations with another name are not looked for. A
# running server starts the new station at once, which pauses its programme for
# about half a minute, so install between presenter turns.
#
# The Docker image that turns documents and artifacts into Word, Excel, PDF and
# the other formats goes with masc as well: the server refuses an image of
# another build. An image that is already this build's is left as it is. Without
# Docker the install goes on with a warning.
#
# Usage: scripts/install-local-build.sh [--prefix DIR]
#                                       [--from REF]
#                                       [--skip-build] [--build-dir DIR] [--base-path DIR]
#                                       [--guest-shim-artifact DIR]
#                                       [--no-browser-addon]
#                                       [--machine-workers]
#                                       [--no-document-image]
#                                       [--verbose]
#                                       [--print-build-targets]
#   --prefix        where masc, masc-tui, the browser Add-on programs, the
#                   machine workers, SSH bootstrap and deployment preflight
#                   pair go (default ~/.local/bin). The workspace of
#                   --base-path is updated all the same, so a trial install
#                   names one of its own
#   --from          build and install the commit REF names from the deploy
#                   worktree <main checkout>/.worktrees/deploy instead of this
#                   checkout, e.g. `git fetch origin main &&
#                   scripts/install-local-build.sh --from origin/main`.
#                   A clean main checkout defaults to --from HEAD. Other
#                   branches and local edits build in place. The selected
#                   revision supplies its own installer. Not with
#                   --skip-build or --build-dir, which install another build
#   --skip-build    install what --build-dir already holds
#   --build-dir     directory holding main_eio.exe, masc_tui.exe,
#                   masc_native_addon_launcher.exe, masc_browser_addon_worker.exe,
#                   masc_addon_worker.exe, deployment_preflight_helper.exe,
#                   and masc_exec_ssh_bootstrap.exe; with --machine-workers,
#                   or a machine worker already in the prefix, also
#                   masc_dos_addon_worker.exe and masc_msx_addon_worker.exe.
#                   masc_result_filter.exe and masc_browser.exe are
#                   installed when they are there
#                   (default <repo>/_build/default/bin)
#   --base-path     workspace whose runtime.toml the new build must accept,
#                   whose builtin Skills it updates and whose browser Add-on
#                   it declares
#                   (default: the one masc would use -- a current directory
#                   holding .masc/config, then the recorded default)
#   --guest-shim-artifact use a downloaded exec-shim CI bundle with SHA256SUMS.
#                   The shim must match the server's source and guest CPU.
#                   This can also provision a workspace's first shim.
#   --workspace-pool auto (default), firecracker or off. On Apple Silicon with
#                   Lima, auto prepares an offline worker with the installed
#                   clean ARM64 shim. Supply --guest-shim-artifact for the first
#                   installation. firecracker requires a successful guest check.
#   --no-browser-addon do not build or install the browser Add-on programs, and
#                   leave the workspace's browser Add-on package and declaration
#                   as they are. Without the Add-on no browser route works.
#   --machine-workers also build and install masc-dos-addon-worker and
#                   masc-msx-addon-worker from this build, so a DOS or MSX
#                   machine whose package runs as a host process uses the
#                   worker of the server that reads its screens. A host
#                   process starts through masc-native-addon-launcher, so this
#                   cannot be combined with --no-browser-addon. A later
#                   install that finds either worker in the prefix builds
#                   and replaces both without the option, so the workers
#                   follow the server. With no worker installed and without
#                   the option neither is built, and --print-build-targets
#                   keeps listing the release inputs
#   --no-document-image leave the image that exports documents as it is. Every
#                   masc on this computer uses the same one, so a trial install
#                   beside a running server names this. The reserved deploy
#                   worktree also leaves the image alone unless the calling
#                   installer explicitly passes the image policy.
#   --verbose       print everything the build and each step print. A terminal
#                   with the Perl core modules otherwise shows the steps and
#                   keeps the full output in a log. A minimal system or a
#                   non-terminal gets the full output directly
#   --print-build-targets print the exact Dune inputs for this install and exit
#                   without locking, building, checking or changing a workspace
#
#   A workspace guest exec shim is rebuilt from this checkout
#   (scripts/remote-ssh/build-shim.sh, which needs Apple Container on a Mac and
#   Docker on Linux) when no CI artifact is supplied and the workspace shim
#   declares another source. The sha256 sidecar of a release shim replaced by a
#   local build is removed.
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
prefix="$HOME/.local/bin"
build_dir="$repo/_build/default/bin"
skip_build=false
# Every browser route runs in the browser Add-on, so its programs are installed with masc, from the same build, unless
# --no-browser-addon says the workspace needs no browser. The launcher starts every host Add-on, so it comes with it.
browser_addon=true
browser_addon_asset_names=(masc-native-addon-launcher masc-browser-addon-worker)
# Only an operator who runs a machine as a host process wants these, and a
# release artifact never carries them, so they are built on request, or when
# an earlier install left them in the prefix.
machine_workers=false
machine_worker_programs=(masc_dos_addon_worker masc_msx_addon_worker)
document_image=true
print_build_targets=false
from_ref=""
build_dir_given=false
base_path=""
workspace_root=""
workspace_kind=""
guest_shim_artifact=""
workspace_pool=auto
install_args=("$@")
platform=$(uname -s)
case "$platform" in
  Darwin)
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null || true)" != 1 ]; then
      echo "install-local-build: Intel Macs are not supported." >&2
      exit 2
    fi
    os_version=$(sw_vers -productVersion 2>/dev/null || true)
    major=${os_version%%.*}
    case "$major" in
      ''|*[!0-9]*) echo "install-local-build: cannot read macOS version" >&2; exit 2 ;;
    esac
    if [ "$major" -lt 26 ]; then
      echo "install-local-build: macOS 26.0 or later is required (found $os_version)." >&2
      exit 2
    fi
    ;;
  Linux) ;;
  *) echo "install-local-build: Apple Silicon Macs and Linux only" >&2; exit 2 ;;
esac

while [ $# -gt 0 ]; do
  case "$1" in
    --prefix) prefix=${2:?--prefix needs a directory}; shift 2 ;;
    --build-dir) build_dir=${2:?--build-dir needs a directory}; build_dir_given=true; shift 2 ;;
    --from) from_ref=${2:?--from needs a git ref}; shift 2 ;;
    --no-browser-addon) browser_addon=false; shift ;;
    --machine-workers) machine_workers=true; shift ;;
    --skip-build) skip_build=true; shift ;;
    --no-document-image) document_image=false; shift ;;
    --verbose) export MASC_INSTALL_VIEW=plain; shift ;;
    --print-build-targets) print_build_targets=true; shift ;;
    --base-path) base_path=${2:?--base-path needs a directory}; shift 2 ;;
    --guest-shim-artifact) guest_shim_artifact=${2:?--guest-shim-artifact needs a directory}; shift 2 ;;
    --workspace-pool) workspace_pool=${2:?--workspace-pool needs a mode}; shift 2 ;;
    -h|--help) sed -n '/^# Usage:/,/^set -euo pipefail/p' "$0" | sed '$d'; exit 0 ;;
    *) echo "install-local-build: unknown option: $1" >&2; exit 2 ;;
  esac
done

case "$workspace_pool" in
  auto|firecracker|off) ;;
  *) echo "install-local-build: --workspace-pool must be auto, firecracker or off" >&2; exit 2 ;;
esac
if [ -n "$guest_shim_artifact" ]; then
  if ! artifact_dir=$(cd -- "$guest_shim_artifact" >/dev/null && pwd -P) ||
     [ ! -f "$artifact_dir/SHA256SUMS" ] || [ ! -r "$artifact_dir/SHA256SUMS" ]; then
    echo "install-local-build: no readable SHA256SUMS in guest shim artifact $guest_shim_artifact; nothing installed" >&2
    exit 2
  fi
  guest_shim_artifact=$artifact_dir
fi

if [ "$machine_workers" = true ] && [ "$browser_addon" = false ]; then
  echo "install-local-build: --machine-workers needs masc-native-addon-launcher, which --no-browser-addon leaves out" >&2
  exit 2
fi

install_event() {
  if [ "${MASC_INSTALL_VIEW:-}" = events ]; then printf '\036%s\t%s\n' "$1" "$2"; fi
}

# Each step reports its wall-clock seconds, so a slow install names the step
# that took the time. Bash's SECONDS counts whole seconds from this process's
# start. With --from, that is the start of the installer the commit carries, so
# the deploy worktree checkout is not counted. A step that exits early prints no
# line.
step_name=""
step_started=$SECONDS
step() {
  step_name=$1
  step_started=$SECONDS
  install_event step "$step_name"
}
step_done() {
  if [ "${MASC_INSTALL_VIEW:-}" = events ]; then
    install_event done "$step_name"
  else
    echo "install-local-build: $step_name took $((SECONDS - step_started))s"
  fi
}
# Something the operator can do once the workspace is ready for it.
left_to_operator() {
  if [ "${MASC_INSTALL_VIEW:-}" = events ]; then
    install_event next "$1"
  else
    echo "install-local-build: $1"
  fi
}
# Something is left undone and the install goes on.
warn() {
  if [ "${MASC_INSTALL_VIEW:-}" = events ]; then
    install_event warn "$1"
  else
    echo "install-local-build: WARN $1" >&2
  fi
}

# Include new source files even when status.showUntrackedFiles hides them.
checkout_changes() {
  git --no-optional-locks -C "$1" status --porcelain --untracked-files=normal
}

# A pull in the shared checkout can change an .ml after Dune has already
# read its .mli. Use the detached deploy worktree for a clean main build.
# Keep local edits (including new files) and prebuilt inputs in place.
if [ -z "$from_ref" ] && [ "$skip_build" = false ] && [ "$build_dir_given" = false ] &&
   [ "$print_build_targets" = false ] && [ -d "$repo/.git" ]; then
  branch=$(git -C "$repo" branch --show-current)
  if [ "$branch" = main ]; then
    changes=$(checkout_changes "$repo")
    if [ -z "$changes" ]; then
      from_ref=HEAD
    fi
  fi
fi

# A machine worker an earlier install put beside masc is built and replaced
# from this build too. Left as it was, it would write screens in the format of
# its own build, which the new server can refuse to read. --print-build-targets
# lists the release inputs and does not look at the prefix, and with --from
# the copy of this script the selected commit carries decides.
machine_worker_left=""
if [ "$machine_workers" = false ] && [ "$print_build_targets" = false ] && [ "$browser_addon" = true ] && [ -z "$from_ref" ]; then
  for program in "${machine_worker_programs[@]}"; do
    if [ -e "$prefix/${program//_/-}" ] && [ -z "$machine_worker_left" ]; then
      machine_worker_left="$prefix/${program//_/-}"
      echo "install-local-build: $machine_worker_left is from an earlier install, so the machine workers are built and replaced from this build"
      machine_workers=true
    fi
  done
fi

# Read primary and companion executable definitions from
# scripts/release-companions.json so local installs stay aligned with the
# release manifest instead of carrying a second hand-maintained list.
primary_asset=""
primary_exe=""
preflight_helper_exe=""
preflight_gate=""
core_dune_targets=()
core_dune_companion_assets=()
core_dune_companion_exes=()
browser_addon_targets=()
browser_addon_assets=()
browser_addon_exes=()
cargo_companion_assets=()
cargo_companion_targets=()
cargo_companion_exes=()
node_companion_assets=()
node_companion_targets=()
script_companion_assets=()
script_companion_targets=()

is_browser_addon_asset() {
  local candidate=$1 expected
  for expected in "${browser_addon_asset_names[@]}"; do
    if [ "$candidate" = "$expected" ]; then
      return 0
    fi
  done
  return 1
}

load_release_companions() {
  local manifest="$repo/scripts/release-companions.json"
  if [ ! -f "$manifest" ]; then
    echo "install-local-build: missing release companion manifest $manifest; nothing installed" >&2
    exit 2
  fi
  if ! command -v jq >/dev/null 2>&1; then
    echo "install-local-build: jq is required to read $manifest; nothing installed" >&2
    exit 2
  fi
  local parsed
  # This also runs in a checkout with no build products. Read exactly one
  # manifest and validate the whole list before emitting any shell fields.
  # read -r below expects literal backslashes, including in a target path.
  if ! parsed=$(jq -ers '
    def field:
      type == "string" and length > 0
      and (explode | all(. != 0 and . != 9 and . != 10 and . != 13));
    def builder: . == "dune" or . == "cargo" or . == "node" or . == "script";
    def asset: field and . != "." and . != ".." and (test("[/ ]") | not);
    def target: field and (startswith("/") | not) and (split("/") | all(. != ".."));
    def executable:
      if type != "object" then error("malformed executable")
      elif (.kind != "primary" and .kind != "companion") or (.builder | builder | not)
        then error("invalid kind/builder")
      elif (.asset_name | asset | not) then error("invalid asset_name")
      elif (.build_target | target | not) then error("invalid build_target")
      elif .builder == "dune" and (.build_target | test("^bin/[^/]+\\.exe$") | not)
        then error("dune target must be bin/<name>.exe")
      elif .builder == "cargo" and (.build_target | contains("/target/release/") | not)
        then error("cargo target must contain /target/release/")
      elif .kind == "primary" and (.builder != "dune" or .asset_name != "masc")
        then error("primary executable must be masc built by dune")
      else . end;

    if length != 1 then error("expected one manifest") else .[0] end
    | if type != "object" or .schema != "masc.release-companions.v1" then error("unsupported schema")
      elif (.executables | type != "array" or length == 0) then error("missing executables list")
      else .executables | map(executable) end
    | if (unique_by(.asset_name) | length) != length or (unique_by(.build_target) | length) != length
        then error("duplicate asset or target")
      elif (map(select(.kind == "primary")) | length) != 1
        then error("expected exactly one primary executable")
      else .[] | [.kind, .builder, .asset_name, .build_target] | join("\t") end
  ' "$manifest"
  ); then
    echo "install-local-build: invalid release companion manifest $manifest; nothing installed" >&2
    exit 2
  fi
  local kind builder asset target exe expected found
  while IFS=$'\t' read -r kind builder asset target; do
    [ -n "$kind" ] || continue
    case "$builder" in
      dune)
        exe="${target#bin/}"
        if [ "$kind" = primary ]; then
          primary_asset="$asset"
          primary_exe="$exe"
          core_dune_targets+=("./$target")
        elif is_browser_addon_asset "$asset"; then
          browser_addon_assets+=("$asset")
          browser_addon_exes+=("$exe")
          browser_addon_targets+=("./$target")
        else
          core_dune_targets+=("./$target")
          core_dune_companion_assets+=("$asset")
          core_dune_companion_exes+=("$exe")
          if [ "$asset" = "masc-deployment-preflight-helper" ]; then
            preflight_helper_exe="$exe"
          fi
        fi
        ;;
      cargo)
        cargo_companion_assets+=("$asset")
        cargo_companion_targets+=("$target")
        cargo_companion_exes+=("${asset//-/_}.exe")
        ;;
      node)
        node_companion_assets+=("$asset")
        node_companion_targets+=("$target")
        ;;
      script)
        script_companion_assets+=("$asset")
        script_companion_targets+=("$target")
        if [ "$asset" = "masc-check-runtime-deployment-preflight" ]; then
          preflight_gate="$repo/$target"
        fi
        ;;
    esac
  done <<< "$parsed"
  if [ -z "$primary_exe" ] || [ -z "$preflight_helper_exe" ] || [ -z "$preflight_gate" ]; then
    echo "install-local-build: $manifest is missing the primary, deployment preflight helper or gate; nothing installed" >&2
    exit 2
  fi
  for expected in "${browser_addon_asset_names[@]}"; do
    found=false
    for asset in ${browser_addon_assets[@]+"${browser_addon_assets[@]}"}; do
      if [ "$asset" = "$expected" ]; then
        found=true
        break
      fi
    done
    if [ "$found" = false ]; then
      echo "install-local-build: $manifest is missing browser Add-on executable $expected; nothing installed" >&2
      exit 2
    fi
  done
}

# CI artifacts carry the programs installed in the prefix. The radio
# publisher takes its own programs directly from a local source build.
# Keep this read-only query before the lock and every workspace operation.
# When --from re-execs into a deploy worktree, that revision reads its own
# release-companions.json.
build_targets=()
if [ "$print_build_targets" = true ] || [ -z "$from_ref" ]; then
  load_release_companions
  build_targets=(${core_dune_targets[@]+"${core_dune_targets[@]}"})
  if [ "$print_build_targets" = false ]; then
    build_targets+=(./bin/masc_radio_decide.exe ./bin/masc_radio_recording.exe)
  fi
  if [ "$browser_addon" = true ]; then
    build_targets+=(${browser_addon_targets[@]+"${browser_addon_targets[@]}"})
  fi
  if [ "$machine_workers" = true ]; then
    for program in "${machine_worker_programs[@]}"; do
      build_targets+=("./bin/$program.exe")
    done
  fi
fi
if [ "$print_build_targets" = true ]; then
  printf '%s\n' "${build_targets[@]}"
  exit 0
fi

# Resolve the ref before waiting for the lock. Another session can move
# the branch while the previous install finishes.
# --from installs from the deploy worktree, so it takes that checkout's lock:
# the same one the deploy worktree's own copy of this script and its
# dune-local.sh take, inherited below through MASC_DUNE_LOCK_HELD. The
# worktree is created or moved only while that lock is held, so two --from
# installs cannot move it under each other's build.
lock_repo=$repo
deploy=""
primary_checkout() {
  local first
  first=$(git -C "$repo" worktree list --porcelain | sed -n '1s/^worktree //p') &&
    [ -n "$first" ] && (cd "$first" && pwd -P)
}
if [ -n "$from_ref" ]; then
  if [ "$skip_build" = true ] || [ "$build_dir_given" = true ]; then
    echo "install-local-build: --from builds the commit it names; --skip-build and --build-dir install another build; nothing installed" >&2
    exit 2
  fi
  if ! commit=$(git -C "$repo" rev-parse --verify --quiet "$from_ref^{commit}"); then
    echo "install-local-build: --from $from_ref names no commit in $repo; nothing installed" >&2
    exit 2
  fi
  if ! main_checkout=$(primary_checkout); then
    echo "install-local-build: --from needs a git checkout, and $repo names no main worktree; nothing installed" >&2
    exit 2
  fi
  deploy="$main_checkout/.worktrees/deploy"
  lock_repo=$deploy
elif [ -f "$repo/.git" ] && [ "$document_image" = true ] && [ "$print_build_targets" = false ]; then
  # The deploy worktree is shared by installer versions. A legacy caller
  # can drop --no-document-image on the way here. Only a positive handoff
  # may replace a machine-wide image in this worktree. Ordinary linked
  # checkouts, including one merely named deploy, keep their own defaults.
  main_checkout=$(primary_checkout) || {
    echo "install-local-build: cannot locate the deploy worktree; nothing installed" >&2
    exit 2
  }
  if [ "$repo" -ef "$main_checkout/.worktrees/deploy" ] && [ "${MASC_DEPLOY_DOCUMENT_IMAGE:-}" != true ]; then
    document_image=false
    echo "install-local-build: no request to update the shared document image in the deploy worktree; leaving it as it is"
  fi
fi
unset MASC_DEPLOY_DOCUMENT_IMAGE

# The selected revision may have the same event protocol with its earlier
# display, or predate both the protocol and --no-document-image.
installer_reports_steps() {
  git -C "$repo" cat-file -e "$commit:scripts/lib/install_progress.pl" 2>/dev/null ||
    git -C "$repo" cat-file -e "$commit:scripts/lib/install_progress.py" 2>/dev/null
}

# Only the terminal display needs these Perl modules. A minimal Linux
# installation can still run the installer in full with plain output.
# Re-execute with the pinned commit even if the selected branch moves.
if [ -z "${MASC_INSTALL_VIEW:-}" ] && [ "$print_build_targets" = false ] &&
   [ -t 1 ] && [ -t 2 ] && [ "${TERM:-dumb}" != dumb ]; then
  progress="$repo/scripts/lib/install_progress.pl"
  progress_perl=(env -u PERL5OPT -u PERL5LIB -u PERLLIB -u PERL_UNICODE perl)
  if [ -n "$from_ref" ] && ! installer_reports_steps; then
    export MASC_INSTALL_VIEW=plain
  elif ! "${progress_perl[@]}" -c "$progress" >/dev/null 2>&1; then
    echo "install-local-build: terminal progress needs Perl and its core modules. Using --verbose output." >&2
    export MASC_INSTALL_VIEW=plain
  else
    if [ -n "$from_ref" ]; then install_args+=(--from "$commit"); fi
    exec "${progress_perl[@]}" "$progress" bash "$repo/scripts/install-local-build.sh" ${install_args[@]+"${install_args[@]}"}
  fi
fi

# The shell owns fd 7 across the deploy exec and every rollback trap. Only
# lock that descriptor. Opening the path again would lose the lock as soon
# as this helper exits. The system Perl on macOS supplies flock(2) directly.
lock_install_descriptor() {
  if [ "$platform" = Linux ] && command -v flock >/dev/null 2>&1; then
    if [ "$1" = try ]; then
      flock -n -E "$lock_is_held" 7
    else
      flock 7
    fi
  elif [ -x /usr/bin/perl ]; then
    /usr/bin/perl -T -MFcntl=:flock -e '
      open(my $lock, ">>&=", 7) or exit 1;
      my $try = $ARGV[0] eq "try";
      until (flock($lock, LOCK_EX | ($try ? LOCK_NB : 0))) {
        next if $!{EINTR};
        exit($try && ($!{EWOULDBLOCK} || $!{EAGAIN}) ? $ARGV[1] : 1);
      }
    ' "$1" "$lock_is_held"
  else
    echo "install-local-build: need flock or the system Perl to take the shared build lock" >&2
    return 1
  fi
}

# Use the same lock as dune-local.sh for the complete installation transaction.
# Releasing it after build permits a concurrent wrapper clean to remove our input
# while preflight, binary copies or browser refresh are still using it.
if [ "${MASC_DUNE_LOCK_HELD:-0}" != 1 ] && [ "${MASC_DUNE_DRY_RUN:-0}" != 1 ]; then
  repo_lock_key=$(printf '%s' "$lock_repo" | cksum | awk '{print $1}')
  install_lock="${DUNE_LOCAL_LOCK:-${TMPDIR:-/tmp}/masc-dune-${UID:-$(id -u)}-${repo_lock_key}.lock}"
  if ! exec 7>>"$install_lock"; then
    echo "install-local-build: could not take the shared build lock $install_lock" >&2
    exit 1
  fi
  lock_status=0
  lock_is_held=3
  lock_install_descriptor try || lock_status=$?
  if [ "$lock_status" -eq "$lock_is_held" ]; then
    echo "install-local-build: another build or install holds $install_lock; waiting for it to finish"
    step "waiting for another build or install"
    lock_status=0
    lock_install_descriptor wait || lock_status=$?
    [ "$lock_status" -ne 0 ] || step_done
  fi
  if [ "$lock_status" -ne 0 ]; then
    echo "install-local-build: could not take the shared build lock $install_lock" >&2
    exit 1
  fi
  export MASC_DUNE_LOCK_HELD=1
fi

# The lock is held. Put the deploy worktree on the commit and hand the install
# to the copy of this script that commit carries; it builds, checks and
# installs from there and never sees --from. A deploy worktree with changes is
# not a copy of any commit, so it is refused rather than overwritten.
if [ -n "$from_ref" ]; then
  common_dir=$(git -C "$repo" rev-parse --path-format=absolute --git-common-dir)
  if [ -e "$deploy" ] || [ -L "$deploy" ]; then
    if [ "$(git -C "$deploy" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)" != "$common_dir" ] ||
       [ "$(git -C "$deploy" rev-parse --show-toplevel 2>/dev/null || true)" != "$deploy" ]; then
      echo "install-local-build: $deploy is not a worktree of $main_checkout; nothing installed" >&2
      exit 2
    fi
    changes=$(checkout_changes "$deploy")
    if [ -n "$changes" ]; then
      echo "install-local-build: $deploy has changes, so it is no copy of a commit; nothing installed. git -C $deploy status shows them" >&2
      exit 2
    fi
    git -C "$deploy" checkout --quiet --detach "$commit"
  else
    mkdir -p "$main_checkout/.worktrees"
    git -C "$repo" worktree add --quiet --detach "$deploy" "$commit"
  fi
  forward=()
  set -- ${install_args[@]+"${install_args[@]}"}
  while [ $# -gt 0 ]; do
    case "$1" in
      --from) shift 2 ;;
      --verbose) shift ;;
      --no-document-image)
        # Earlier installers only supported the flag in the generation
        # that shipped this display. New installers read the policy below.
        if git -C "$repo" cat-file -e "$commit:scripts/lib/install_progress.py" 2>/dev/null; then
          forward+=("$1")
        fi
        shift ;;
      --prefix|--base-path|--guest-shim-artifact|--workspace-pool) forward+=("$1" "$2"); shift 2 ;;
      *) forward+=("$1"); shift ;;
    esac
  done
  echo "install-local-build: installing $commit from $deploy"
  install_event source "$(git -C "$deploy" log -1 --format='%h %s')"
  # make install exports the caller's absolute _build path. The selected
  # installer reads binaries under its own checkout, so Dune must write there.
  unset DUNE_BUILD_DIR
  export MASC_DEPLOY_DOCUMENT_IMAGE="$document_image"
  exec bash "$deploy/scripts/install-local-build.sh" ${forward[@]+"${forward[@]}"}
fi

# Prints the guest exec shim of the workspace this install goes to when it
# declares another source than this checkout, so that checkout_guest_shim has to
# build a new one, and fails otherwise. There is no build to ask yet, so the
# helper the last install left in the prefix answers. Where it is missing, or
# predates a question, checkout_guest_shim decides after the build.
shim_to_rebuild() (
  # source_identity_of asks the helper this names.
  preflight_helper="$prefix/masc-deployment-preflight-helper"
  [ -z "$guest_shim_artifact" ] && [ -x "$preflight_helper" ] || exit 1
  # shellcheck source=lib/install-dashboard-beside-binary.sh
  . "$repo/scripts/lib/install-dashboard-beside-binary.sh"
  resolve=(resolve-workspace)
  if [ -n "$base_path" ]; then resolve+=(--base-path "$base_path"); fi
  root=$("$preflight_helper" "${resolve[@]}" 2>/dev/null | sed -n 's/^root=//p') || exit 1
  shim="$root/.masc/microvm/shim/masc-exec-shim"
  [ -n "$root" ] && [ -e "$shim" ] || exit 1
  checkout_source=$(dashboard_checkout_source_identity "$repo") || exit 1
  # A shim that declares no source is answered with a word, and a helper that
  # does not know the question with nothing.
  declared=$(source_identity_of "$shim" 2>/dev/null) || [ -n "$declared" ] || exit 1
  [ "$declared" != "$checkout_source" ] && printf '%s\n' "$shim"
)

if [ "$skip_build" = false ]; then
  # The shim is built after everything else, so an engine that was not running
  # stopped the install only once the long build was over.
  if due_shim=$(shim_to_rebuild); then
    step "container engine check"
    if ! (cd "$repo" && scripts/remote-ssh/build-shim.sh --check-engine); then
      echo "install-local-build: this install has to build guest exec shim $due_shim again, and the lines above say what that needs; nothing built or installed. Install again once it runs. A workspace that runs no microVM Keeper needs no shim: remove $due_shim and install again." >&2
      exit 1
    fi
    step_done
  fi
  # The installer also builds Rust and frontend tools outside dune-local.sh.
  # Honor explicit operator settings without changing the login shell.
  if [ -f "${HOME:-}/.local/bin/agent-check" ] && [ -x "${HOME:-}/.local/bin/agent-check" ] &&
     [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
    export CARGO_BUILD_JOBS="${CARGO_BUILD_JOBS:-2}"
    export RAYON_NUM_THREADS="${RAYON_NUM_THREADS:-2}"
    export GOMAXPROCS="${GOMAXPROCS:-2}"
  fi
  # dune carries the page and the programs of Music Studio and the program that
  # draws for Design Studio, so they come first. Without Node.js or pnpm the
  # install goes on, and masc says what this build does not have.
  step "Music Studio build"
  if "$repo/scripts/build-music-studio.sh"; then
    step_done
  else
    warn "Music Studio was not built; it needs Node.js 22 and pnpm"
  fi
  step "Design Studio build"
  if "$repo/scripts/build-design-studio.sh"; then
    step_done
  else
    warn "Design Studio was built without the program that draws; that needs Node.js 22.18 and pnpm"
  fi
  # Built through dune-local.sh, which stops before Dune runs when the active
  # switch's OCaml is not the one dune-project names, when an external pin
  # differs from scripts/opam-pin-external-deps.sh, or when a findlib library
  # is missing. A plain `dune build` linked whatever the switch held: installs
  # went out on OCaml 5.5.0 after the repo moved to 5.5.1, and with an ocaml-dos
  # older than the pin. --root: a worktree under .worktrees sits inside the
  # parent checkout's dune project, which excludes that directory.
  step "server and terminal build"
  (cd "$repo" && MASC_DUNE_OPERATIONAL_BUILD=1 scripts/dune-local.sh build --root "$repo" "${build_targets[@]}")
  step_done
  # Build each cargo companion listed in scripts/release-companions.json (e.g.
  # masc-result-filter). Without a cargo that can build it the install goes on,
  # and a filter call says the program is missing. An earlier build's copy is
  # not installed in its place.
  for i in ${cargo_companion_assets[@]+"${!cargo_companion_assets[@]}"}; do
    cargo_asset="${cargo_companion_assets[$i]}"
    cargo_target="${cargo_companion_targets[$i]}"
    cargo_exe="${cargo_companion_exes[$i]}"
    cargo_crate_dir="${cargo_target%%/target/release/*}"
    if [ "$cargo_asset" = "masc-result-filter" ]; then
      step "result filter build"
    else
      step "$cargo_asset build"
    fi
    rm -f "$build_dir/$cargo_exe"
    if command -v cargo >/dev/null 2>&1 &&
       (cd "$repo/$cargo_crate_dir" && cargo build --release --locked --target-dir target) &&
       install -m 755 "$repo/$cargo_target" "$build_dir/$cargo_exe"; then
      step_done
    else
      warn "$cargo_asset was not built; it needs cargo and the toolchain $cargo_crate_dir/rust-toolchain.toml names"
    fi
  done
  # The programs that Node.js runs, each from its scripts/build-<name>.sh.
  for i in ${node_companion_assets[@]+"${!node_companion_assets[@]}"}; do
    node_asset="${node_companion_assets[$i]}"
    node_exe="${node_asset//-/_}.exe"
    step "$node_asset build"
    rm -f "$build_dir/$node_exe"
    if "$repo/scripts/build-$node_asset.sh" &&
       install -m 755 "$repo/${node_companion_targets[$i]}" "$build_dir/$node_exe"; then
      step_done
    else
      warn "$node_asset was not built; it needs Node.js 22.18 and pnpm"
    fi
  done
fi

step "preflight checks"
# Validate the browser Add-on programs before preflight, guest-shim replacement
# or any installed binary changes. --skip-build needs the same complete inputs.
if [ "$browser_addon" = true ]; then
  for exe in ${browser_addon_exes[@]+"${browser_addon_exes[@]}"}; do
    if [ ! -f "$build_dir/$exe" ] || [ ! -x "$build_dir/$exe" ]; then
      echo "install-local-build: the browser Add-on needs executable $build_dir/$exe; nothing installed (--no-browser-addon skips it)" >&2
      exit 1
    fi
  done
fi

if [ "$machine_workers" = true ]; then
  for program in "${machine_worker_programs[@]}"; do
    if [ ! -f "$build_dir/$program.exe" ] || [ ! -x "$build_dir/$program.exe" ]; then
      if [ -n "$machine_worker_left" ]; then
        # The server would be replaced and the worker left at its earlier
        # build, the pair whose screens did not reach the Dashboard.
        echo "install-local-build: $machine_worker_left is from an earlier install and $build_dir has no executable $program.exe to replace it; nothing installed (build without --skip-build and --build-dir, or remove the installed machine workers)" >&2
      else
        echo "install-local-build: --machine-workers needs executable $build_dir/$program.exe; nothing installed (build without --skip-build and --build-dir)" >&2
      fi
      exit 1
    fi
  done
fi

# A running server can still read runtime.toml on the next SSH call.
# The incoming helper can preview a separate file for an incompatible
# change. The install gate always checks the actual workspace file.
preflight_helper="$build_dir/$preflight_helper_exe"
for exe in ${core_dune_companion_exes[@]+"${core_dune_companion_exes[@]}"}; do
  if [ "$exe" = "$preflight_helper_exe" ]; then
    continue
  fi
  if [ ! -f "$build_dir/$exe" ] || [ ! -x "$build_dir/$exe" ]; then
    echo "install-local-build: missing executable $build_dir/$exe; nothing installed" >&2
    exit 1
  fi
done
if [ "$skip_build" = true ]; then
  build_hint="Build it, or drop --skip-build."
else
  build_hint="Build it into $build_dir."
fi
if [ ! -f "$preflight_helper" ] || [ ! -x "$preflight_helper" ]; then
  echo "install-local-build: runtime.toml not checked: $preflight_helper is missing; nothing installed. $build_hint" >&2
  exit 2
else
  resolve_args=(resolve-workspace)
  if [ -n "$base_path" ]; then
    resolve_args+=(--base-path "$base_path")
  fi
  # The helper's stderr is kept apart from its key=value answer and shown only
  # when the lookup fails or its answer is refused. An old helper's "unknown
  # command" is expected noise, but a helper that dies at start is not a
  # missing workspace: every main build exited at start on an undecodable tool
  # TOML (#44049), and this branch reported only that the workspace was not
  # resolved. A tracked child and wait keep the public installer shell
  # interruptible while the helper resolves the workspace.
  resolve_capture=""
  resolve_pid=""
  cleanup_workspace_resolution() {
    trap '' HUP INT TERM
    if [ -n "$resolve_pid" ]; then
      kill -TERM "$resolve_pid" 2>/dev/null || true
      wait "$resolve_pid" 2>/dev/null || true
    fi
    if [ -n "$resolve_capture" ]; then rm -rf "$resolve_capture"; fi
  }
  trap cleanup_workspace_resolution EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  resolve_capture=$(mktemp -d "${TMPDIR:-/tmp}/masc-resolve-workspace.XXXXXX")
  "$preflight_helper" "${resolve_args[@]}" >"$resolve_capture/output" 2>"$resolve_capture/errors" &
  resolve_pid=$!
  resolve_status=0
  wait "$resolve_pid" || resolve_status=$?
  resolve_pid=""
  resolution=$(cat "$resolve_capture/output")
  resolve_errors=$(cat "$resolve_capture/errors")
  cleanup_workspace_resolution
  trap - EXIT HUP INT TERM
  if [ "$resolve_status" -eq 0 ]; then
    :
  elif "$preflight_helper" build-commit >/dev/null 2>&1 \
       && ! "$preflight_helper" resolve-workspace --help >/dev/null 2>&1; then
    # A runnable helper without the validation command predates this check.
    # A newer helper that fails to resolve must not silently skip validation.
    resolution="workspace=old_helper"
  else
    echo "install-local-build: runtime.toml not checked: $preflight_helper resolve-workspace exited with status $resolve_status; nothing installed. Its error output:" >&2
    printf '%s\n' "${resolve_errors:-(none)}" >&2
    exit 1
  fi
  workspace_state=""
  workspace_source=""
  while IFS='=' read -r key value; do
    case "$key" in
      workspace) workspace_state=$value ;;
      root) workspace_root=$value ;;
      source) workspace_source=$value ;;
    esac
  done <<< "$resolution"
  case "$workspace_state" in
    resolved)
      if [ -z "$workspace_root" ]; then
        echo "install-local-build: runtime.toml not checked: $preflight_helper resolved the workspace but returned no root; nothing installed. Its error output:" >&2
        printf '%s\n' "${resolve_errors:-(none)}" >&2
        exit 1
      fi
      # A failed shell directory test also means ENOTDIR, EACCES or a broken
      # symlink. Only actual absence below an existing directory permits a
      # new workspace; every other failed observation stops before replacement.
      if ! workspace_kind=$(MASC_LOG_MCP_LEVEL="${MASC_LOG_MCP_LEVEL:-warn}" "$preflight_helper" install-workspace-kind -- "$workspace_root") ||
         { [ "$workspace_kind" != directory ] && [ "$workspace_kind" != absent ]; }; then
        if ! "$preflight_helper" install-workspace-kind --help=plain >/dev/null 2>&1; then
          echo "install-local-build: $preflight_helper cannot provide install-workspace-kind. $build_hint" >&2
        fi
        echo "install-local-build: workspace $workspace_root could not be checked; nothing installed." >&2
        exit 2
      fi
      # A new workspace skips the runtime check but installs every script.
      # Refuse an incomplete checkout before replacing the server or any worker.
      for target in "${script_companion_targets[@]}"; do
        if [ ! -f "$repo/$target" ] || [ ! -r "$repo/$target" ]; then
          echo "install-local-build: missing or unreadable script $repo/$target; nothing installed" >&2
          exit 1
        fi
      done
      if [ "$workspace_kind" = directory ]; then
        echo "install-local-build: checking runtime.toml of $workspace_root (workspace from $workspace_source)"
        MASC_DEPLOYMENT_PREFLIGHT_HELPER="$preflight_helper" \
          "$preflight_gate" \
          --base-path "$workspace_root" \
          --runtime-config-only
      else
        echo "install-local-build: runtime.toml not checked: workspace $workspace_root (from $workspace_source) does not exist yet"
      fi
      ;;
    none)
      if [ -n "$base_path" ]; then
        echo "install-local-build: runtime.toml not checked: $preflight_helper could not resolve --base-path $base_path to a workspace; nothing installed." >&2
      else
        echo "install-local-build: runtime.toml not checked: no workspace found; nothing installed. Pass --base-path DIR." >&2
      fi
      exit 2
      ;;
    old_helper)
      echo "install-local-build: runtime.toml not checked: $preflight_helper predates the check (no resolve-workspace); nothing installed. $build_hint" >&2
      exit 2
      ;;
    *)
      echo "install-local-build: runtime.toml not checked: $preflight_helper returned an invalid workspace answer; nothing installed. Its error output:" >&2
      printf '%s\n' "${resolve_errors:-(none)}" >&2
      exit 1
      ;;
  esac
fi
step_done

# The deployment preflight pair goes with the server, not behind it. The gate
# resolves its helper beside itself first (check-runtime-deployment-preflight.sh
# L95), so a prefix that holds only the server leaves the operator running
# whatever helper was installed last: on 2026-09-26 the installed helper was
# from 09-07 and its older decoder refused 23,767 rows the running server read
# fine (#39224). Release install.sh already ships both (L1083, L1415-L1416);
# this keeps a local build install on the same footing. The pair is installed
# together or not at all: a gate without its helper would fall back to whatever
# it finds next, which is the mismatch this fixes. The helper is required above,
# so every install replaces the pair together with the server.

# Use the same source and sidecar readers as the server. A guest executable
# may be for another architecture, so inspect its bytes without running it.
sha256_of() { "$preflight_helper" install-sha256 -- "$1"; }
sidecar_digest_of() { "$preflight_helper" install-shim-sidecar -- "$1"; }
guest_arch_of() { "$preflight_helper" install-guest-arch -- "$1"; }

# Stops the install when the guest exec shim $1, which declares $2, must be
# rebuilt to declare $3, the source of the server binary, and $repo is
# not that source: a shim built from it would be refused too. Runs in the
# subshell that calls it.
require_guest_shim_buildable() {
  local shim=$1 installed_source=$2 required_source=$3
  local from_command skip_value arg from_hint remove_hint checkout_source
  # The new shim declares the identity of $repo as it is when build-shim.sh
  # starts, so a checkout that no longer is the source of the server can only
  # build a shim this server refuses. That happens when another session pulls
  # the shared checkout during the Dune build, or when --build-dir holds
  # another checkout's build. Stop here, before an image is prepared and
  # a shim is built that the check below refuses.
  # The --from command keeps the operator's other options, as the --from
  # re-exec forwards them; --skip-build and --build-dir name another build.
  from_command=("$repo/scripts/install-local-build.sh" --from origin/main)
  skip_value=false
  for arg in ${install_args[@]+"${install_args[@]}"}; do
    if [ "$skip_value" = true ]; then
      skip_value=false
      continue
    fi
    case "$arg" in
      --skip-build) ;;
      --build-dir|--from) skip_value=true ;;
      *) from_command+=("$arg") ;;
    esac
  done
  from_hint=$(printf 'git -C %q fetch origin main &&' "$repo"; printf ' %q' "${from_command[@]}")
  remove_hint="A workspace that runs no microVM Keeper needs no shim: remove $shim and install again."
  if ! checkout_source=$(dashboard_checkout_source_identity "$repo"); then
    echo "install-local-build: guest exec shim $shim declares $installed_source, and a shim built from $repo cannot declare $required_source, the source of $build_dir/$primary_exe, because $repo declares no source identity; nothing installed. $remove_hint" >&2
    exit 1
  fi
  if [ "$checkout_source" != "$required_source" ]; then
    echo "install-local-build: guest exec shim $shim declares $installed_source and must be rebuilt to declare $required_source, the source of $build_dir/$primary_exe, but $repo is now $checkout_source, so a shim built from it would be refused too; nothing installed. The checkout changed after $primary_exe was built, or that build comes from another checkout. $remove_hint Otherwise install from the deploy worktree, which only --from moves: $from_hint" >&2
    exit 1
  fi
}

# The shim this build's server accepts, supplied by CI or built from this checkout
# (#53164). Before this step, every checkout install followed by masc restart
# failed each microVM Keeper's Execute with microvm_shim_other_source until
# somebody rebuilt the shim by hand. It runs before any binary is replaced
# and in a subshell: its EXIT trap removes the build
# directory and the staged copy on every way out, and a non-zero status ends
# the install under set -e. One rename puts the new shim in place, so a guest
# never finds the name missing. The server does not remember a refused shim
# (keeper_microvm_shim_readiness.ml), so the next request boots with it.
checkout_guest_shim() (
  shim_dir="$workspace_root/.masc/microvm/shim"
  shim="$shim_dir/masc-exec-shim"
  sidecar="$shim.sha256"
  [ -n "$guest_shim_artifact" ] || [ -e "$shim" ] || exit 0
  # A release shim (one with a sidecar) is judged like any other: the sidecar
  # says where the bytes came from, and whether this build's server runs them
  # is the identity they declare, read below.
  if ! required_source=$(source_identity_of "$1"); then
    echo "install-local-build: $build_dir/$primary_exe does not declare exactly one source identity (found: $required_source), so its server refuses every guest exec shim, $shim too; nothing installed" >&2
    exit 1
  fi
  installed_source="none"
  if [ -e "$shim" ]; then
    installed_source=$(source_identity_of "$shim") || :
  fi
  if [ -z "$guest_shim_artifact" ] && [ "$installed_source" = "$required_source" ]; then
    # The server also refuses a shim whose sidecar does not begin with the
    # sha256 of its bytes (microvm_shim_hash_mismatch, _sidecar_invalid),
    # whatever left the two together: a shim copied over a release shim by
    # hand, or a swap that SIGKILL ended. The sidecar does not describe the
    # bytes in place, so it goes.
    if [ -f "$sidecar" ]; then
      if ! shim_sha256=$(sha256_of "$shim"); then
        echo "install-local-build: the sha256 of $shim could not be computed; nothing installed" >&2
        exit 1
      fi
      recorded=$(sidecar_digest_of "$sidecar" 2>/dev/null) || recorded=""
      if [ "$recorded" != "$shim_sha256" ]; then
        if ! rm -f "$sidecar"; then
          echo "install-local-build: guest exec shim $shim is $shim_sha256 and $sidecar names '$recorded', so this build's server refuses the pair, and the sidecar could not be removed; nothing installed" >&2
          exit 1
        fi
        echo "guest exec shim in $shim_dir already declares this build's source identity $required_source; removed $sidecar, which named '$recorded' while the shim is $shim_sha256 (the server refuses that pair)"
        exit 0
      fi
    fi
    echo "guest exec shim in $shim_dir already declares this build's source identity $required_source"
    exit 0
  fi
  if [ -z "$guest_shim_artifact" ]; then
    require_guest_shim_buildable "$shim" "$installed_source" "$required_source"
  fi
  guest_arch_status=0
  if [ -e "$shim" ]; then
    guest_arch=$(guest_arch_of "$shim") || guest_arch_status=$?
  else
    case "$(uname -s):$(uname -m)" in
      Darwin:*|Linux:aarch64|Linux:arm64) guest_arch=arm64 ;;
      Linux:x86_64|Linux:amd64) guest_arch=amd64 ;;
      *) guest_arch=$(uname -m); guest_arch_status=1 ;;
    esac
  fi
  if [ "$guest_arch_status" -eq 0 ]; then
    arch_arg=$guest_arch
  else
    arch_arg=ARCH
  fi
  # The command puts the shim in place with one rename, as this step does,
  # so a guest that boots meanwhile never reads a partial file.
  by_hand=$(printf 'cd %q && scripts/remote-ssh/build-shim.sh --arch %s && install -m 755 dist/remote-ssh/masc-exec-shim-linux-%s %q' \
    "$repo" "$arch_arg" "$arch_arg" "$shim.partial")
  # The sidecar holds the sha256 of the shim in place, and the server refuses
  # a shim whose sidecar names other bytes.
  if [ -f "$sidecar" ]; then
    by_hand+=$(printf ' && rm -f %q' "$sidecar")
  fi
  by_hand+=$(printf ' && mv %q %q' "$shim.partial" "$shim")
  refuse() {
    if [ -n "$guest_shim_artifact" ]; then
      echo "install-local-build: guest shim artifact $guest_shim_artifact for server source $required_source: $1; nothing installed" >&2
    else
      echo "install-local-build: guest exec shim $shim declares source identity $installed_source, but this build is $required_source and its server refuses that shim. $1; nothing installed. A workspace that runs no microVM Keeper needs no shim: remove $shim and install again. Otherwise build the shim by hand, then install again: $by_hand" >&2
    fi
    exit 1
  }
  [ "$guest_arch_status" -eq 0 ] ||
    refuse "Its ELF header names no guest architecture this install can build ($guest_arch); in the command below ARCH is arm64 or amd64"
  previous="$shim.previous"
  out=""
  staged=""
  staged_previous=""
  staged_sidecar=""
  set_aside=""
  # Cleanup that fails says so and does not change how the step ended: under
  # errexit a failing last command here would turn a finished swap into a
  # failed install after the shim was already replaced.
  remove_staged() {
    # A second signal does not cut the cleanup short.
    trap '' HUP INT TERM
    # A sidecar still set aside when the step ends goes back beside the shim
    # it describes. That shim is gone once the staged one was renamed over
    # it, which is when the staged file no longer exists: no rename is under
    # way while this runs (see the signal traps below).
    if [ -n "$set_aside" ] && [ -e "$set_aside" ]; then
      if [ -n "$staged" ] && [ -e "$staged" ]; then
        mv "$set_aside" "$sidecar" ||
          echo "install-local-build: the sha256 sidecar of $shim could not be put back; it is $set_aside" >&2
      else
        rm -f "$set_aside" || echo "install-local-build: could not remove $set_aside" >&2
      fi
    fi
    if [ -n "$out" ]; then rm -rf "$out" || echo "install-local-build: could not remove $out" >&2; fi
    if [ -n "$staged" ]; then rm -f "$staged" || echo "install-local-build: could not remove $staged" >&2; fi
    if [ -n "$staged_previous" ]; then
      rm -f "$staged_previous" || echo "install-local-build: could not remove $staged_previous" >&2
    fi
    if [ -n "$staged_sidecar" ]; then
      rm -f "$staged_sidecar" || echo "install-local-build: could not remove $staged_sidecar" >&2
    fi
  }
  # Each signal trap exits itself (128+n), and that exit runs remove_staged.
  # bash runs a signal trap when the command in the foreground has returned,
  # so the cleanup never runs beside a rename that is still to happen. With
  # the EXIT trap alone, bash 5 ran it the moment SIGTERM arrived and put the
  # old sidecar back just before the new shim was renamed into place, and
  # bash 3.2 ran no cleanup on SIGTERM and SIGHUP.
  trap remove_staged EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  asset="masc-exec-shim-linux-$guest_arch"
  if [ -n "$guest_shim_artifact" ]; then
    built="$guest_shim_artifact/$asset"
    origin="from artifact $guest_shim_artifact"
  else
    # An ignored path relative to the checkout keeps its source identity stable.
    if ! mkdir -p "$repo/dist/remote-ssh" ||
       ! out=$(mktemp -d "$repo/dist/remote-ssh/install-local-build.XXXXXX"); then
      out=""
      refuse "No build directory could be made in $repo/dist/remote-ssh"
    fi
    echo "install-local-build: building the $guest_arch guest exec shim from $repo, because the one in $shim_dir declares $installed_source"
    shim_build=(scripts/remote-ssh/build-shim.sh --arch "$guest_arch" --out "${out#"$repo"/}")
    dns_note=""
    if [ "$(uname -s)" = Darwin ]; then
      # Only a builder image that is not there yet needs a nameserver, so a
      # workspace without a usable one is told so when the build fails.
      if vm_dns=$("$preflight_helper" microvm-dns --base-path "$workspace_root" 2>"$out/microvm-dns"); then
        shim_build+=(--dns "$vm_dns")
      else
        dns_note="; the VM that prepares its builder image was given no nameserver, because $(cat "$out/microvm-dns")"
      fi
    fi
    if ! (cd "$repo" && "${shim_build[@]}"); then
      refuse "scripts/remote-ssh/build-shim.sh --arch $guest_arch failed (the lines above say why; it needs Apple Container on a Mac and Docker on Linux), so no shim was built for $shim$dns_note"
    fi
    built="$out/$asset"
    origin="built from $repo"
  fi
  [ -f "$built" ] || refuse "No $built was supplied"
  if ! staged=$(mktemp "$shim_dir/masc-exec-shim.partial.XXXXXX") ||
     ! cp "$built" "$staged" || ! chmod 755 "$staged"; then
    refuse "The built shim could not be staged in $shim_dir"
  fi
  # The identity is read from the staged copy, the bytes that are renamed
  # into place, not from the build directory, which build-shim.sh leaves
  # writable by everyone.
  if ! built_source=$(source_identity_of "$staged") || [ "$built_source" != "$required_source" ]; then
    if [ -n "$guest_shim_artifact" ]; then
      refuse "The supplied shim declares $built_source"
    fi
    refuse "The shim built from $repo declares $built_source instead: the checkout changed after $build_dir/$primary_exe was built, or that build comes from another checkout. Install again with --from origin/main, which builds in the deploy worktree that only --from moves"
  fi
  if [ -n "$guest_shim_artifact" ]; then
    if ! staged_arch=$(guest_arch_of "$staged") || [ "$staged_arch" != "$guest_arch" ]; then
      refuse "$asset has architecture $staged_arch, expected $guest_arch"
    fi
    if ! expected=$(awk -v asset="$asset" '$2 == asset {hash=$1; count++} END {if (count != 1) exit 1; print hash}' "$guest_shim_artifact/SHA256SUMS"); then
      refuse "Expected exactly one checksum for $asset in SHA256SUMS"
    fi
    if ! actual=$(sha256_of "$staged") || [ "$actual" != "$expected" ]; then
      refuse "SHA-256 mismatch for $asset"
    fi
    if ! staged_sidecar=$(mktemp "$sidecar.partial.XXXXXX") ||
       ! printf '%s  %s\n' "$actual" "$asset" >"$staged_sidecar" ||
       ! chmod 644 "$staged_sidecar"; then
      refuse "Could not stage the checksum for $asset"
    fi
    if [ "$installed_source" = "$required_source" ] && [ -x "$shim" ] &&
       [ "$(sha256_of "$shim")" = "$actual" ]; then
      dashboard_install_replace "$staged_sidecar" "$sidecar" || refuse "Could not publish the checksum for $asset"
      staged_sidecar=""
      echo "verified the existing $guest_arch guest exec shim against artifact $guest_shim_artifact"
      exit 0
    fi
  fi
  # One copy of the shim being replaced, so installs do not pile up copies.
  # Files that other hands left here are not this step's to remove.
  previous_note=""
  if [ -e "$shim" ]; then
    if ! staged_previous=$(mktemp "$shim_dir/masc-exec-shim.previous.partial.XXXXXX") ||
       ! cp -p "$shim" "$staged_previous" || ! mv "$staged_previous" "$previous"; then
      refuse "The shim in place could not be kept as $previous"
    fi
    staged_previous=""
    previous_note=" The previous shim is kept as $previous."
  fi
  # The sidecar is the sha256 of the shim being replaced, and the server
  # refuses a shim whose sidecar names other bytes. It is renamed aside before
  # the swap and removed after it, and remove_staged puts it back when the
  # swap did not happen. The name is set before the rename, so a step that a
  # failure or a signal ends anywhere from here leaves the old shim with its
  # sidecar or the new shim without one. SIGKILL runs no cleanup: between the
  # two renames it leaves the old shim and the sidecar as $set_aside.
  if [ -f "$sidecar" ]; then
    set_aside="$sidecar.replaced.$$"
    mv "$sidecar" "$set_aside" || refuse "Its sha256 sidecar $sidecar could not be set aside"
  fi
  # A failure here leaves the shim in place and $previous holding a copy of it.
  if ! mv "$staged" "$shim"; then
    refuse "The built shim could not be renamed to $shim"
  fi
  staged=""
  if [ -n "$staged_sidecar" ]; then
    dashboard_install_replace "$staged_sidecar" "$sidecar" || refuse "Could not publish the checksum for $asset"
    staged_sidecar=""
  fi
  sidecar_note=""
  if [ -n "$set_aside" ]; then
    if rm -f "$set_aside"; then
      if [ -z "$guest_shim_artifact" ]; then
        sidecar_note=" $sidecar described the replaced shim and was removed."
      fi
    else
      sidecar_note=" $sidecar described the replaced shim and is now $set_aside, which could not be removed."
    fi
    set_aside=""
  fi
  echo "installed the $guest_arch guest exec shim $origin into $shim_dir (source identity $required_source).$previous_note$sidecar_note Restart masc to use this install."
)

# Preparing the workspace can replace the live shim and invalidate its hash
# receipt. Keep those exact inputs until the staged prefix commits, including
# a previous-shim file that the preparation might replace.
workspace_shim_dir="$workspace_root/.masc/microvm/shim"
workspace_shim_backup=""
workspace_shim_captured=false
workspace_shim_locked=false
workspace_shim_files=(masc-exec-shim masc-exec-shim.sha256 masc-exec-shim.previous)
prepare_server_workspace() {
  local member saved live restore_failed=false
  case "$1" in
    prepare)
      if [ -n "$guest_shim_artifact" ]; then
        mkdir -p "$workspace_shim_dir" || return 1
      else
        [ -e "$workspace_shim_dir/masc-exec-shim" ] || return 0
      fi
      if [ ! "$workspace_shim_dir" -ef "$local_install_lock_dir" ]; then
        exec 8<"$workspace_shim_dir" || return 1
        workspace_shim_locked=true
        "$preflight_helper" install-lock <&8 || return 1
      fi
      workspace_shim_backup=$(mktemp -d "$workspace_shim_dir/.install-shim.partial.XXXXXX") || return 1
      for member in "${workspace_shim_files[@]}"; do
        live="$workspace_shim_dir/$member"
        if [ -e "$live" ] || [ -L "$live" ]; then
          cp -pP "$live" "$workspace_shim_backup/$member" || return 1
        fi
      done
      workspace_shim_captured=true
      checkout_guest_shim "$2"
      return
      ;;
    rollback)
      if [ "$workspace_shim_captured" = true ]; then
        for member in "${workspace_shim_files[@]}"; do
          saved="$workspace_shim_backup/$member"
          live="$workspace_shim_dir/$member"
          if [ -e "$saved" ] || [ -L "$saved" ]; then
            dashboard_install_replace "$saved" "$live" || restore_failed=true
          else
            rm -f "$live" || restore_failed=true
          fi
        done
      fi
      ;;
    finish) ;;
  esac
  if [ "$restore_failed" = true ]; then
    printf '%s\n' "install-local-build: the workspace shim could not be restored; recovery files remain at $workspace_shim_backup" >&2
  elif [ -n "$workspace_shim_backup" ]; then
    rm -rf "$workspace_shim_backup" ||
      printf '%s\n' "install-local-build: could not remove $workspace_shim_backup" >&2
  fi
  if [ "$workspace_shim_locked" = true ]; then exec 8<&-; fi
}

# shellcheck source=lib/install-dashboard-beside-binary.sh
. "$repo/scripts/lib/install-dashboard-beside-binary.sh"
if ! lock_local_install_prefix "$prefix"; then
  echo "install-local-build: could not lock $prefix; the installed programs were not changed" >&2
  exit 1
fi
# A guest exec shim that must be rebuilt from a checkout that no longer is
# the server's source stops the install in the transaction below. Stop here
# instead, before a Dashboard is built for an install that cannot finish.
require_guest_shim_buildable_early() (
  [ -z "$guest_shim_artifact" ] || exit 0
  shim="$workspace_root/.masc/microvm/shim/masc-exec-shim"
  [ -e "$shim" ] || exit 0
  required_source=$(source_identity_of "$1") || exit 0
  if installed_source=$(source_identity_of "$shim") && [ "$installed_source" = "$required_source" ]; then
    exit 0
  fi
  require_guest_shim_buildable "$shim" "$installed_source" "$required_source"
)
require_guest_shim_buildable_early "$build_dir/$primary_exe"
# A build we own can prepare its Dashboard in the same checkout, including
# modified local checkouts and the detached --from worktree. Reuse a matching
# prefix bundle under the same lock that protects its publication. When
# another session moved the checkout during the build, the Dashboard is built
# from the checkout as it is now and installed beside the server with a
# warning. A Dashboard build that fails is a warning too: the server is
# installed beside the Dashboard already in the prefix.
dashboard_bundle="$repo/assets/dashboard"
if [ "$skip_build" = false ] && [ "$build_dir_given" = false ] &&
   [ -f "$repo/dashboard/package.json" ] &&
   server_source=$(source_identity_of "$build_dir/$primary_exe" 2>/dev/null) &&
   [ "$(dashboard_bundle_source_identity "$prefix/assets/dashboard")" != "$server_source" ]; then
  step "Dashboard build"
  if ! checkout_source=$(dashboard_checkout_source_identity "$repo"); then
    warn "could not determine checkout source identity; the Dashboard is built from the checkout"
  elif [ "$checkout_source" != "$server_source" ]; then
    warn "checkout source changed during build (server: $server_source, checkout: $checkout_source); the Dashboard is built from the checkout"
  fi
  if "$repo/scripts/build-dashboard-if-needed.sh"; then
    step_done
  else
    warn "the Dashboard build failed; the server is installed beside the Dashboard already in $prefix, if any"
    dashboard_bundle=""
  fi
fi
step "server, Dashboard and exec shim"
# These operations share the preflight binary with the server. During
# rollback its MCP registry starts again after the final repair command.
# Preserve diagnostics without appending routine startup lines to it.
MASC_LOG_MCP_LEVEL="${MASC_LOG_MCP_LEVEL:-warn}" \
  install_server_and_dashboard "$dashboard_bundle" "$prefix" "$build_dir/$primary_exe" prepare_server_workspace
step_done
step "binary copy"
installed_names=("$primary_asset")
for i in ${core_dune_companion_assets[@]+"${!core_dune_companion_assets[@]}"}; do
  companion_asset="${core_dune_companion_assets[$i]}"
  companion_exe="${core_dune_companion_exes[$i]}"
  install -m 755 "$build_dir/$companion_exe" "$prefix/$companion_asset"
  installed_names+=("$companion_asset")
done
if [ "$browser_addon" = true ]; then
  for i in ${browser_addon_assets[@]+"${!browser_addon_assets[@]}"}; do
    companion_asset="${browser_addon_assets[$i]}"
    companion_exe="${browser_addon_exes[$i]}"
    install -m 755 "$build_dir/$companion_exe" "$prefix/$companion_asset"
    installed_names+=("$companion_asset")
  done
else
  # Programs an earlier install left would now run beside a masc of another
  # build. They are named, not removed: removing installed files is the
  # operator's call.
  for companion_asset in ${browser_addon_assets[@]+"${browser_addon_assets[@]}"}; do
    if [ -e "$prefix/$companion_asset" ]; then
      warn "$prefix/$companion_asset is from an earlier install, not from this build; remove it, or install without --no-browser-addon"
    fi
  done
fi
if [ "$machine_workers" = true ]; then
  for program in "${machine_worker_programs[@]}"; do
    install -m 755 "$build_dir/$program.exe" "$prefix/${program//_/-}"
  done
else
  # A worker is here when --no-browser-addon kept the workers out of this
  # build (a host process starts through the launcher it leaves out), or when
  # another install put it here while this one ran. It would run beside a
  # server of another build. Named, not removed, as the browser programs are.
  for program in "${machine_worker_programs[@]}"; do
    if [ -e "$prefix/${program//_/-}" ]; then
      if [ "$browser_addon" = false ]; then
        warn "$prefix/${program//_/-} is from an earlier install, not from this build; install without --no-browser-addon, or remove it"
      else
        warn "$prefix/${program//_/-} appeared while this install ran and is not from this build; install again to replace it, or remove it"
      fi
    fi
  done
fi
for i in ${cargo_companion_assets[@]+"${!cargo_companion_assets[@]}"}; do
  companion_asset="${cargo_companion_assets[$i]}"
  companion_exe="${cargo_companion_exes[$i]}"
  if [ -x "$build_dir/$companion_exe" ]; then
    install -m 755 "$build_dir/$companion_exe" "$prefix/$companion_asset"
    echo "installed $companion_asset into $prefix"
  elif [ "$companion_asset" = "masc-result-filter" ]; then
    warn "$build_dir has no $companion_exe, so keeper_artifact_read's filter is unavailable or stays at an earlier build"
  else
    warn "$build_dir has no $companion_exe, so $companion_asset is unavailable or stays at an earlier build"
  fi
done
for companion_asset in ${node_companion_assets[@]+"${node_companion_assets[@]}"}; do
  companion_exe="${companion_asset//-/_}.exe"
  if [ -x "$build_dir/$companion_exe" ]; then
    install -m 755 "$build_dir/$companion_exe" "$prefix/$companion_asset"
    echo "installed $companion_asset into $prefix"
  else
    warn "$build_dir has no $companion_exe, so $companion_asset is unavailable or stays at an earlier build"
  fi
done
for i in ${script_companion_assets[@]+"${!script_companion_assets[@]}"}; do
  companion_asset="${script_companion_assets[$i]}"
  companion_target="${script_companion_targets[$i]}"
  install -m 755 "$repo/$companion_target" "$prefix/$companion_asset"
  installed_names+=("$companion_asset")
done
installed_summary=$(printf '%s, ' "${installed_names[@]}")
installed_summary="${installed_summary%, }"
if [ "$browser_addon" = true ]; then
  echo "installed $installed_summary into $prefix"
else
  echo "installed $installed_summary into $prefix (no browser Add-on)"
fi
if [ "$machine_workers" = true ]; then
  echo "installed masc-dos-addon-worker, masc-msx-addon-worker into $prefix"
fi
echo "install-local-build: a running server keeps its old build; masc restart replaces it with this one"
echo "install-local-build: stored history was not audited; for storage-format changes, follow docs/guides/DURABLE-STORE-HARD-CUT.md before restarting"
install_event installed "$prefix"
install_event next "masc restart: replaces a running server with this build"
install_event next "docs/guides/DURABLE-STORE-HARD-CUT.md: follow it before the restart when a storage format changed; stored history was not audited"
step_done

# The TUI draws graphs and charts with the masc-pele that PATH finds, and drops
# an answer without the protocol receipt it expects. An install that replaced
# masc-tui and kept an older helper broke every graph and chart until somebody
# ran scripts/install-pele.sh by hand (#47301). The step never fails the
# install: the binaries are in place by now.
if [ -e "$prefix/masc-pele" ]; then
  step Pele
  pele_status=0
  sh "$repo/scripts/install-pele.sh" --prefix "$prefix" || pele_status=$?
  if [ "$pele_status" -eq 0 ]; then
    echo "install-local-build: refreshed Pele in $prefix from $repo/tools/pele"
  else
    warn "Pele in $prefix was not refreshed: scripts/install-pele.sh exited with status $pele_status; run it again once the cause above is fixed"
  fi
  step_done
else
  echo "install-local-build: no Pele in $prefix; none installed (scripts/install-pele.sh installs it)"
fi

# The terminal edits, plays and records songs with the masc-alphatex that PATH
# finds, a bundle of tools/alphatex that scripts/install-alphatex.sh builds
# apart from masc. The terminal opens a song only when that bundle is of the
# server's revision, so an install that replaced masc and kept an older bundle
# would open none (#57537). A link whose bundle is gone still names an install
# to refresh. The step never fails the install: the binaries are in place by
# now.
if [ -L "$prefix/masc-alphatex" ] || [ -e "$prefix/masc-alphatex" ]; then
  step "terminal music programs"
  alphatex_status=0
  sh "$repo/scripts/install-alphatex.sh" --prefix "$prefix" || alphatex_status=$?
  if [ "$alphatex_status" -eq 0 ]; then
    echo "install-local-build: refreshed masc-alphatex in $prefix from $repo/tools/alphatex"
  else
    warn "the refresh of masc-alphatex in $prefix did not finish: scripts/install-alphatex.sh exited with status $alphatex_status; run it again once the cause above is fixed"
  fi
  step_done
else
  echo "install-local-build: no masc-alphatex in $prefix; none installed (scripts/install-alphatex.sh installs it)"
fi

# A build brings the Skills that describe its tools. The first server start of a
# workspace that does not exist yet installs them, so that one needs nothing here.
if [ "$workspace_kind" = directory ]; then
  step "builtin Skills"
  skills_update=("$prefix/masc" init --skills-only --base-path "$workspace_root")
  "${skills_update[@]}" ||
    warn "a builtin Skill of $workspace_root is not the one of this build; the lines above say why, and$(printf ' %q' "${skills_update[@]}") tries again"
  step_done
fi

# The masc just installed writes the browser Add-on package it carries into
# the workspace and declares it when the workspace has none, so the server
# attaches a package of this build. An existing declaration is left as it is
# and reported. A workspace that does not exist yet is not created here, and
# one without a config root yet (setup exits 3) is left for the first server
# start to create it.
addon_failed=false
addon_no_config_root_status=3
if [ "$browser_addon" = false ]; then
  echo "install-local-build: the browser Add-on is left as it is (--no-browser-addon)"
elif [ "$workspace_kind" = directory ]; then
  step "browser Add-on"
  addon_status=0
  "$prefix/masc" browser-lane-setup --mode addon --base-path "$workspace_root" || addon_status=$?
  if [ "$addon_status" -eq "$addon_no_config_root_status" ]; then
    left_to_operator "the browser Add-on is not declared yet: $workspace_root has no config root; the first server start writes one, then run masc browser-lane-setup --mode addon --base-path $workspace_root"
  elif [ "$addon_status" -ne 0 ]; then
    addon_failed=true
    install_event warn "the browser Add-on of $workspace_root is not set up"
  fi
  step_done
else
  left_to_operator "the browser Add-on is not declared: workspace $workspace_root does not exist yet; run masc browser-lane-setup --mode addon --base-path $workspace_root once it does"
fi

# The masc just installed writes the Lane Add-on packages it carries into the
# workspace and builds the images of those that run in a container, so a
# declaration that names one with package = "<name>" finds this build's copy.
# The DOS and MSX packages run on the host, and their workers are found beside
# masc: --host-packages writes them only when this run put those workers
# there, so a new package never meets a worker of an older build. The packages
# masc-addon-worker runs are written every time, as that worker is. On a Mac it
# declares mac-apps when no declaration names that package, and it writes no other
# declaration. A package it cannot install, for one when Docker is absent, is
# reported and does not fail the install: the server reports that package as
# not installed.
carried_setup=("$prefix/masc" carried-addon-setup --base-path "$workspace_root")
if [ "$machine_workers" = true ]; then
  carried_setup+=(--host-packages)
fi
if [ "$workspace_kind" = directory ]; then
  step "carried Add-on packages"
  "${carried_setup[@]}" ||
    warn "a carried Add-on package of $workspace_root is not installed; the lines above say which, and ${carried_setup[*]} tries again"
  step_done
else
  left_to_operator "the carried Add-on packages are not installed: workspace $workspace_root does not exist yet; run ${carried_setup[*]} once it does"
fi

# A running server starts the published station at once, so the station is
# replaced now and starts again with the server's own restart.
if [ -f "$repo/scripts/install-radio.py" ] && [ -f "$workspace_root/.masc/config/lane-addons/radio.toml" ]; then
  step "radio station"
  python3 "$repo/scripts/install-radio.py" upgrade --base-path "$workspace_root" \
    --patchbay-worker "$build_dir/masc_addon_worker.exe" \
    --decide "$build_dir/masc_radio_decide.exe" --recording "$build_dir/masc_radio_recording.exe" ||
    warn "the radio station of $workspace_root was not replaced by the one of this build; the lines above say why"
  step_done
fi

# The server exports documents only with an image of its own build. An image
# that is this build's is left as it is, so most installs only look at it.
if [ "$document_image" = true ]; then
  step "document export image"
  echo "install-local-build: checking the document export image; building a new one takes minutes"
  # The workspace names the engine. One without a config root has named none, and
  # the command refuses it, so the command finds a workspace by itself, and uses
  # the shipped settings when there is none.
  document_setup=("$prefix/masc" document-renderer-setup)
  if [ -d "$workspace_root/.masc/config" ]; then
    document_setup+=(--base-path "$workspace_root")
  fi
  if "${document_setup[@]}"; then
    left_to_operator "The document image is shared. A running server from a different build may be unable to export until it restarts with this build."
  else
    warn "documents cannot be exported yet; the lines above say why, and ${document_setup[*]} tries again. It needs the container engine that document_renderer_runtime in runtime.toml names, Docker unless it was changed"
  fi
  step_done
else
  echo "install-local-build: the document export image is left as it is"
fi

if [ "$addon_failed" = true ]; then
  echo "install-local-build: the browser Add-on of $workspace_root is not set up; the programs above are installed" >&2
  exit 1
fi

setup_workspace_pool() {
  step "workspace pool"
  if "$prefix/masc" setup --base-path "$workspace_root" --workspace-pool "$workspace_pool"; then
    step_done
    return 0
  fi
  printf 'install-local-build: MASC installed in %ss. Workspace pool setup is incomplete.\n' "$SECONDS" >&2
  printf 'Resume just this step without reinstalling MASC:\n ' >&2
  printf ' %q' "$prefix/masc" setup --base-path "$workspace_root" --workspace-pool "$workspace_pool" >&2
  printf '\n' >&2
  # The automatic offer is optional. Explicit choices must report failure.
  if [ "$workspace_pool" = auto ]; then
    install_event warn "the lines above say how to resume it"
    exit 0
  fi
  exit 1
}

case "$workspace_pool" in
  auto)
    if [ "$workspace_kind" = directory ] && [ "$(uname -s)" = Darwin ] && command -v limactl >/dev/null 2>&1; then
      if [ -x "$workspace_shim_dir/masc-exec-shim" ]; then
        setup_workspace_pool
      else
        left_to_operator "workspace pool skipped. Use --guest-shim-artifact with this build's clean Linux arm64 shim."
      fi
    fi ;;
  firecracker|off)
    if [ "$workspace_kind" != directory ]; then
      echo "install-local-build: workspace pool setup needs an initialized workspace" >&2
      exit 1
    fi
    setup_workspace_pool ;;
esac
echo "install-local-build: finished the steps above in ${SECONDS}s"

# Keep this checkout's incremental output for the next build. Installation
# already copied its executables; reclaiming build storage is an explicit
# operator action (docs/guides/LOCAL-BUILD-STORAGE.md).
