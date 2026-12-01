# shellcheck shell=bash
# Sourced by install-local-build.sh. The local server and the prefix Dashboard
# are selected together, using the exact staged binary's source declaration.
# The release installer has its own manifest-bound publication path.

# The Vite marker is only issued from a clean source checkout. Do not treat
# a directory that belongs to some parent worktree as the source root.
dashboard_checkout_clean_commit() {
  local root=$1 top status
  top=$(git -C "$root" rev-parse --show-toplevel 2>/dev/null) || return 1
  [ "$top" = "$root" ] || return 1
  status=$(git -C "$root" status --porcelain --untracked-files=normal) || return 1
  [ -z "$status" ] || return 1
  git -C "$root" rev-parse --verify HEAD
}

# Print the declared source. Exit 2 means no bundle, and 1 means an existing
# or unobservable bundle cannot prove its source.
dashboard_bundle_commit() {
  python3 -I - "$1" "${2:-installed}" <<'PY'
import json
import pathlib
import stat
import sys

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
    commit = marker.get("source_commit") if isinstance(marker, dict) else None
    if (not isinstance(commit, str) or len(commit) != 40
            or not all(c in "0123456789abcdef" for c in commit)
            or marker.get("schema") != "masc.dashboard-build.v1"):
        sys.exit(1)
    print(commit)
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
  local staged_server="" staged_dashboard="" staged_assets="" backup=""
  local workspace_prepared=false made_prefix=false
  local source="" checkout_commit="" installed_commit="" install_bundle=false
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
      if [ -n "$backup" ] && [ -e "$backup" ]; then
        dashboard_install_replace "$backup" "$dest" ||
          printf '%s\n' "install-local-build: the previous Dashboard remains at $backup" >&2
      fi
      if [ "$workspace_prepared" = true ]; then "$workspace" rollback; fi
    elif [ "$workspace_prepared" = true ]; then
      "$workspace" finish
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

  installed_commit=$(dashboard_bundle_commit "$dest") || installed_status=$?
  checkout_commit=$(dashboard_bundle_commit "$bundle" checkout) || checkout_status=$?
  if [ "$installed_status" -eq 2 ] && [ "$checkout_status" -eq 2 ]; then
    printf '%s\n' "install-local-build: no built Dashboard; installing the server without a prefix bundle"
  else
    source=$(source_identity_of "$staged_server") ||
      refuse "the selected server has no unique source identity; the installed pair was not changed"
    if [ -n "$installed_commit" ] && [ "$installed_commit/clean" = "$source" ]; then
      printf '%s\n' "install-local-build: kept Dashboard at $dest for server source $source"
    else
      if [ -z "$checkout_commit" ] || [ "$checkout_commit/clean" != "$source" ]; then
        refuse "no Dashboard bundle matches server source $source; the installed pair was not changed. Run scripts/build-dashboard-if-needed.sh and build the server from the same clean checkout."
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
    [ "$(dashboard_bundle_commit "$staged_dashboard")" = "$checkout_commit" ] ||
      refuse "the staged Dashboard does not declare the selected server source"
    if [ -e "$dest" ]; then
      reservation=$(mktemp -d "$assets/dashboard-backup-$(date -u +%Y%m%dT%H%M%SZ).XXXXXX") ||
        refuse "could not reserve a Dashboard backup in $assets"
      rmdir "$reservation" || refuse "could not prepare the Dashboard backup at $reservation"
      backup="$reservation"
    fi
  fi

  workspace_prepared=true
  "$workspace" prepare "$staged_server" || exit "$?"
  if [ "$install_bundle" = true ]; then
    if [ -n "$backup" ]; then
      dashboard_install_replace "$dest" "$backup" ||
        refuse "could not back up the Dashboard at $dest"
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
    if [ -n "$backup" ]; then
      printf '%s\n' "install-local-build: the previous Dashboard is kept at $backup"
    fi
  fi
  cleanup_server_pair
  trap - EXIT HUP INT TERM
}
