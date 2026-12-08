# shellcheck shell=bash
# Sourced by install-local-build.sh. The local server and the prefix Dashboard
# are selected together, using the exact staged binary's source declaration.
# The release installer has its own manifest-bound publication path.
# A replaced Dashboard is moved aside only for the swap's two renames and is
# deleted once the pair is committed. The server keeps no earlier binary
# either, and an earlier Dashboard beside a newer server is the pair this
# transaction exists to prevent.

# The Vite marker is issued from the checkout's own source identity
# (<commit>/clean or <commit>/modified:<digest>) via lib/build_commit/probe-commit.sh.
# Do not treat a directory that belongs to some parent worktree as the source root.
dashboard_checkout_source_identity() {
  local root=$1 canonical_root top probe raw line commit="" state="" digest="" status
  canonical_root=$(CDPATH='' cd -- "$root" >/dev/null 2>&1 && pwd -P) || return 1
  top=$(git -C "$canonical_root" rev-parse --show-toplevel 2>/dev/null) || return 1
  top=$(CDPATH='' cd -- "$top" >/dev/null 2>&1 && pwd -P) || return 1
  [ "$top" = "$canonical_root" ] || return 1
  probe="$canonical_root/lib/build_commit/probe-commit.sh"
  if [ -f "$probe" ]; then
    raw=$(
      CDPATH='' cd -- "$canonical_root" >/dev/null &&
        unset MASC_BUILD_COMMIT MASC_BUILD_COMMIT_UNIX_TS MASC_BUILD_SOURCE_STATE &&
        sh "$probe" --print-env 2>/dev/null
    ) || return 1
    while IFS= read -r line; do
      case "$line" in
        MASC_BUILD_COMMIT=*) commit=${line#MASC_BUILD_COMMIT=} ;;
        MASC_BUILD_SOURCE_STATE=*) state=${line#MASC_BUILD_SOURCE_STATE=} ;;
      esac
    done <<< "$raw"
    case "$commit" in
      ''|*[!0123456789abcdef]*) return 1 ;;
    esac
    [ "${#commit}" -eq 40 ] || [ "${#commit}" -eq 64 ] || return 1
    case "$state" in
      clean) ;;
      modified:*)
        digest=${state#modified:}
        case "$digest" in
          ''|*[!0123456789abcdef]*) return 1 ;;
        esac
        [ "${#digest}" -eq 40 ] || [ "${#digest}" -eq 64 ] || return 1
        ;;
      *) return 1 ;;
    esac
    printf '%s/%s\n' "$commit" "$state"
    return 0
  fi
  status=$(git -C "$canonical_root" status --porcelain --untracked-files=normal 2>/dev/null) || return 1
  [ -z "$status" ] || return 1
  commit=$(git -C "$canonical_root" rev-parse --verify HEAD 2>/dev/null) || return 1
  printf '%s/clean\n' "$commit"
}

# Print the declared source identity (<commit>/clean or <commit>/modified:<digest>).
# Exit 2 means no bundle, and 1 means an existing or unobservable bundle cannot
# prove its source.
dashboard_bundle_source_identity() {
  python3 -I - "$1" "${2:-installed}" <<'PY'
import json
import pathlib
import re
import stat
import sys

OBJECT_ID = r"(?:[0-9a-f]{40}|[0-9a-f]{64})"
IDENTITY_RE = re.compile(r"(" + OBJECT_ID + r")/(clean|modified:" + OBJECT_ID + r")")
COMMIT_RE = re.compile(OBJECT_ID)

def unique_keys(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate build identity field")
    return result

root = pathlib.Path(sys.argv[1])
try:
    try:
        mode = root.lstat().st_mode
    except FileNotFoundError:
        sys.exit(2)
    if not stat.S_ISDIR(mode):
        sys.exit(1)
    markers = []
    for name in ("index.html", ".build-stamp", ".build-identity.json"):
        try:
            markers.append((root / name).lstat().st_mode)
        except FileNotFoundError:
            markers.append(None)
    if sys.argv[2] == "checkout" and all(mode is None for mode in markers):
        sys.exit(2)
    if not all(mode is not None and stat.S_ISREG(mode) for mode in markers):
        sys.exit(1)
    marker = json.loads((root / ".build-identity.json").read_text(encoding="utf-8"),
                        object_pairs_hook=unique_keys)
    if not isinstance(marker, dict) or marker.get("schema") != "masc.dashboard-build.v1":
        sys.exit(1)
    commit = marker.get("source_commit")
    if "source_identity" in marker:
        identity = marker.get("source_identity")
        if not isinstance(identity, str):
            sys.exit(1)
        matched = IDENTITY_RE.fullmatch(identity)
        if not matched:
            sys.exit(1)
        id_commit, id_state = matched.group(1), matched.group(2)
        if id_state == "clean":
            if commit != id_commit:
                sys.exit(1)
        else:
            if commit is not None:
                sys.exit(1)
        print(identity)
    else:
        if not isinstance(commit, str) or not COMMIT_RE.fullmatch(commit):
            sys.exit(1)
        print(commit + "/clean")
except (OSError, ValueError):
    sys.exit(1)
PY
}

dashboard_install_replace() {
  # A destination directory or a symlink to one must never turn into a
  # request to move the source *into* that directory (as with portable mv).
  python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$1" "$2"
}

# Hold the containing directory open so the lock survives even if an
# unsuccessful first install removes its own empty prefix. The inherited
# descriptor keeps the lock after Python exits.
lock_local_install_prefix() {
  local location=$1 parent
  if [ -d "$location" ]; then
    location=$(cd "$location" && pwd -P) || return 1
  fi
  parent=$(dirname "$location") || return 1
  mkdir -p "$parent" &&
    local_install_lock_dir=$(cd "$parent" && pwd -P) &&
    exec 9<"$local_install_lock_dir" &&
    python3 -I -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX)'
}

# install_server_and_dashboard CHECKOUT_BUNDLE_DIR PREFIX BUILT_SERVER WORKSPACE
# The caller supplies source_identity_of, which reads the binary declaration.
# The prefix lock must be held. WORKSPACE prepares dependencies after staging,
# then receives either rollback or finish when the transaction ends.
install_server_and_dashboard() {
  local bundle=$1 prefix=$2 binary=$3 workspace=$4
  local assets="$prefix/assets" dest="$prefix/assets/dashboard"
  local staged_server="" staged_dashboard="" staged_assets="" previous=""
  local workspace_prepared=false made_prefix=false
  local source="" checkout_identity="" installed_identity="" install_bundle=false
  local checkout_status=0 installed_status=0 reservation

  refuse() {
    printf '%s\n' "install-local-build: $*" >&2
    exit 1
  }

  cleanup_server_pair() {
    trap '' HUP INT TERM
    # The binary rename commits the pair. If it didn't happen, put the old
    # Dashboard back even when a signal arrived just after an asset rename.
    if [ -n "$staged_server" ] && [ -e "$staged_server" ]; then
      if [ -n "$staged_assets" ] && [ ! -e "$staged_assets" ]; then
        dashboard_install_replace "$assets" "$staged_assets" ||
          printf '%s\n' "install-local-build: could not remove the staged assets from $assets" >&2
      elif [ -z "$staged_assets" ] && [ -n "$staged_dashboard" ] && [ ! -e "$staged_dashboard" ]; then
        dashboard_install_replace "$dest" "$staged_dashboard" ||
          printf '%s\n' "install-local-build: could not remove the staged Dashboard from $dest" >&2
      fi
      if [ -n "$previous" ] && [ -e "$previous" ]; then
        dashboard_install_replace "$previous" "$dest" ||
          printf '%s\n' "install-local-build: the previous Dashboard remains at $previous" >&2
      fi
      # Cleanup runs under errexit. A callback that fails must not stop it
      # before the staged files are gone.
      if [ "$workspace_prepared" = true ]; then
        "$workspace" rollback ||
          printf '%s\n' "install-local-build: the workspace rollback failed; what it left is named above" >&2
      fi
    else
      if [ -n "$previous" ] && ! rm -rf -- "$previous"; then
        printf '%s\n' "install-local-build: could not remove $previous; delete it by hand" >&2
      fi
      if [ "$workspace_prepared" = true ]; then
        "$workspace" finish ||
          printf '%s\n' "install-local-build: the workspace could not finish its part of the install" >&2
      fi
    fi
    if [ -n "$staged_server" ]; then rm -f "$staged_server" || true; fi
    if [ -n "$staged_assets" ]; then
      rm -rf "$staged_assets" || true
    elif [ -n "$staged_dashboard" ]; then
      rm -rf "$staged_dashboard" || true
    fi
    if [ "$made_prefix" = true ]; then rmdir "$prefix" 2>/dev/null || true; fi
  }
  trap cleanup_server_pair EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM

  if [ ! -d "$prefix" ]; then
    made_prefix=true
    mkdir "$prefix" || refuse "could not prepare $prefix"
  fi

  if [ -L "$assets" ] || [ -L "$dest" ]; then
    refuse "Dashboard path $dest is a symlink; the installed pair was not changed"
  fi
  if { [ -e "$assets" ] && [ ! -d "$assets" ]; } ||
     { [ -e "$dest" ] && [ ! -d "$dest" ]; } ||
     { [ -d "$prefix/masc" ] && [ ! -L "$prefix/masc" ]; }; then
    refuse "the server or Dashboard destination in $prefix has an unexpected type"
  fi

  staged_server=$(mktemp "$prefix/.masc.partial.XXXXXX") ||
    refuse "could not stage the server in $prefix"
  install -m 755 "$binary" "$staged_server" ||
    refuse "could not stage the server from $binary"

  installed_identity=$(dashboard_bundle_source_identity "$dest") || installed_status=$?
  checkout_identity=$(dashboard_bundle_source_identity "$bundle" checkout) || checkout_status=$?
  if [ "$installed_status" -eq 2 ] && [ "$checkout_status" -eq 2 ]; then
    printf '%s\n' "install-local-build: no built Dashboard; installing the server without a prefix bundle"
  else
    source=$(source_identity_of "$staged_server") ||
      refuse "the selected server has no unique source identity; the installed pair was not changed"
    if [ -n "$installed_identity" ] && [ "$installed_identity" = "$source" ]; then
      printf '%s\n' "install-local-build: kept Dashboard at $dest for server source $source"
    else
      if [ -z "$checkout_identity" ] || [ "$checkout_identity" != "$source" ]; then
        refuse "no Dashboard bundle matches server source $source; the installed pair was not changed. Build the server and Dashboard from the same checkout state (scripts/build-dashboard-if-needed.sh), or pass --from REF for an isolated clean commit."
      fi
      install_bundle=true
    fi
  fi

  if [ "$install_bundle" = true ]; then
    if [ -d "$assets" ]; then
      staged_dashboard=$(mktemp -d "$assets/.dashboard.partial.XXXXXX") ||
        refuse "could not stage the Dashboard in $assets"
    else
      staged_assets=$(mktemp -d "$prefix/.assets.partial.XXXXXX") ||
        refuse "could not stage the assets in $prefix"
      staged_dashboard="$staged_assets/dashboard"
      if ! chmod 755 "$staged_assets" || ! mkdir "$staged_dashboard"; then
        refuse "could not prepare the staged assets"
      fi
    fi
    if ! chmod 755 "$staged_dashboard" || ! cp -Rp "$bundle/." "$staged_dashboard/"; then
      refuse "could not copy the Dashboard from $bundle"
    fi
    [ "$(dashboard_bundle_source_identity "$staged_dashboard")" = "$checkout_identity" ] ||
      refuse "the staged Dashboard does not declare the selected server source"
    if [ -e "$dest" ]; then
      reservation=$(mktemp -d "$assets/.dashboard.previous.XXXXXX") ||
        refuse "could not reserve a name for the previous Dashboard in $assets"
      if ! rmdir "$reservation"; then
        rm -rf -- "$reservation"
        refuse "could not prepare the previous Dashboard name at $reservation"
      fi
      previous="$reservation"
    fi
  fi

  workspace_prepared=true
  "$workspace" prepare "$staged_server" || exit "$?"
  if [ "$install_bundle" = true ]; then
    if [ -n "$previous" ]; then
      dashboard_install_replace "$dest" "$previous" ||
        refuse "could not move the previous Dashboard aside at $dest"
    fi
    if [ -n "$staged_assets" ]; then
      dashboard_install_replace "$staged_assets" "$assets" ||
        refuse "could not publish the assets at $assets"
    else
      dashboard_install_replace "$staged_dashboard" "$dest" ||
        refuse "could not publish the Dashboard at $dest"
    fi
  fi
  dashboard_install_replace "$staged_server" "$prefix/masc" ||
    refuse "could not publish the server at $prefix/masc"

  if [ "$install_bundle" = true ]; then
    printf '%s\n' "install-local-build: installed the Dashboard at $dest for server source $source"
  fi
  cleanup_server_pair
  trap - EXIT HUP INT TERM
}

# install_playground_assets CHECKOUT_PLAYGROUND_DIR PREFIX
# GET /graphql answers with a page whose script and stylesheet the server reads
# from <prefix>/assets/playground/static on every request. A prefix without
# them gets the page and a 404 for both files, and the browser reports that
# GraphQLPlayground is not defined. The files declare no server source, so they
# are published after the server and Dashboard pair is committed, through a
# directory staged beside the destination. A replaced copy is moved aside only
# for the two renames and deleted afterwards. The prefix lock must be held.
# Returns 1 and leaves the earlier files in place when anything fails.
install_playground_assets() {
  local source=$1 prefix=$2
  local assets="$prefix/assets" dest="$prefix/assets/playground"
  local staged="" previous="" file

  for file in static/js/middleware.js static/css/middleware.css; do
    if [ ! -f "$source/$file" ]; then
      printf '%s\n' "install-local-build: $source/$file is missing; the GraphQL Playground files were not installed" >&2
      return 1
    fi
  done
  if [ -L "$assets" ] || [ -L "$dest" ] ||
     { [ -e "$assets" ] && [ ! -d "$assets" ]; } ||
     { [ -e "$dest" ] && [ ! -d "$dest" ]; }; then
    printf '%s\n' "install-local-build: $dest has an unexpected type; the GraphQL Playground files were not changed" >&2
    return 1
  fi
  if ! mkdir -p "$assets"; then
    printf '%s\n' "install-local-build: could not prepare $assets for the GraphQL Playground files" >&2
    return 1
  fi
  if ! staged=$(mktemp -d "$assets/.playground.partial.XXXXXX"); then
    printf '%s\n' "install-local-build: could not stage the GraphQL Playground files in $assets" >&2
    return 1
  fi
  if ! chmod 755 "$staged" || ! cp -Rp "$source/." "$staged/"; then
    rm -rf -- "$staged"
    printf '%s\n' "install-local-build: could not copy the GraphQL Playground files from $source" >&2
    return 1
  fi
  if [ -e "$dest" ]; then
    if ! previous=$(mktemp -d "$assets/.playground.previous.XXXXXX") || ! rmdir "$previous"; then
      rm -rf -- "$staged"
      printf '%s\n' "install-local-build: could not reserve a name for the previous GraphQL Playground files in $assets" >&2
      return 1
    fi
    if ! dashboard_install_replace "$dest" "$previous"; then
      rm -rf -- "$staged"
      printf '%s\n' "install-local-build: could not move the previous GraphQL Playground files aside at $dest" >&2
      return 1
    fi
  fi
  if ! dashboard_install_replace "$staged" "$dest"; then
    if [ -n "$previous" ] && ! dashboard_install_replace "$previous" "$dest"; then
      printf '%s\n' "install-local-build: the previous GraphQL Playground files remain at $previous" >&2
    fi
    rm -rf -- "$staged"
    printf '%s\n' "install-local-build: could not publish the GraphQL Playground files at $dest" >&2
    return 1
  fi
  if [ -n "$previous" ] && ! rm -rf -- "$previous"; then
    printf '%s\n' "install-local-build: could not remove $previous; delete it by hand" >&2
  fi
  printf '%s\n' "install-local-build: installed the GraphQL Playground files at $dest"
}
