# shellcheck shell=bash
# Sourced by install-local-build.sh. The local server and the prefix Dashboard
# are published together. The installed Dashboard stays when it declares the
# staged binary's source; otherwise the checkout's built Dashboard replaces
# it, and with no checkout Dashboard whose identity can be read the installed
# one stays. A Dashboard of another source is a warning, as the Dashboard
# connection popover also shows the two sources: a local server serves any
# prefix bundle, and refusing would keep the server back too. The release
# installer has its own manifest-bound publication path.
# A replaced Dashboard is moved aside only for the swap's two renames and is
# deleted once the pair is committed. The server keeps no earlier binary
# either.

# The Vite marker is issued from the checkout's own source identity
# (<commit>/clean or <commit>/modified:<digest>) via lib/build_commit/probe-commit.sh.
# Do not treat a directory that belongs to some parent worktree as the source root.
dashboard_checkout_source_identity() {
  local root=$1 canonical_root top probe raw line commit="" state="" digest=""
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
  return 1
}

# The caller selects the preflight helper from the same build as the server.
source_identity_of() { "$preflight_helper" binary-source-identity -- "$1"; }

# Exit 2 means no bundle. Exit 1 means a bundle cannot prove its source.
dashboard_bundle_source_identity() {
  case "${2:-installed}" in
    installed) "$preflight_helper" dashboard-source-identity -- "$1" ;;
    checkout) "$preflight_helper" dashboard-source-identity --checkout -- "$1" ;;
    *) return 1 ;;
  esac
}

dashboard_identity_result_valid() {
  case "$1" in
    0) [ -n "$2" ] ;;
    1|2) [ -z "$2" ] ;;
    *) return 1 ;;
  esac
}

dashboard_install_replace() {
  # A destination directory or a symlink to one must never turn into a
  # request to move the source *into* that directory (as with portable mv).
  "$preflight_helper" install-replace -- "$1" "$2"
}

# Keep the containing directory open across the transaction, including a
# rollback that removes a newly-created prefix. The helper locks the same
# open file description via stdin. Only the last close releases that lock.
lock_local_install_prefix() {
  local location=$1 parent
  case "$location" in /*) ;; *) location="$PWD/$location" ;; esac
  if [ -d "$location" ]; then
    parent="$location/.."
  else
    while [ "${location%/}" != "$location" ]; do location=${location%/}; done
    parent=${location%/*}
    parent=${parent:-/}
    mkdir -p "$parent" || return 1
  fi
  # Preserve any trailing newlines in the directory name through shell
  # command substitution. Resolve symlinks before walking up from a prefix.
  local_install_lock_dir=$(CDPATH='' cd -P -- "$parent" && printf '%s/' "$PWD") || return 1
  exec 9<"$local_install_lock_dir" &&
    "$preflight_helper" install-lock <&9
}

# install_server_and_dashboard CHECKOUT_BUNDLE_DIR PREFIX BUILT_SERVER WORKSPACE
# CHECKOUT_BUNDLE_DIR is empty when the checkout has no Dashboard to offer.
# The prefix lock must be held. WORKSPACE prepares dependencies after staging,
# then receives either rollback or finish when the transaction ends.
install_server_and_dashboard() {
  local bundle=$1 prefix=$2 binary=$3 workspace=$4
  local assets="$prefix/assets" dest="$prefix/assets/dashboard"
  local staged_server="" staged_dashboard="" staged_assets="" previous="" helper_dir=""
  local workspace_prepared=false made_prefix=false
  local source="" checkout_identity="" installed_identity="" install_bundle=false mismatch=""
  local checkout_status=0 installed_status=0 reservation staged_identity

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
    if [ -n "$helper_dir" ] && ! rm -rf -- "$helper_dir"; then
      printf '%s\n' "install-local-build: could not remove $helper_dir" >&2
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

  # A separate --build-dir can disappear during publication. Keep a private
  # copy beside the paths being replaced. Bash scopes it to this transaction,
  # including the workspace callback and the EXIT trap that restores the pair.
  helper_dir=$(mktemp -d "$prefix/.masc-helper.partial.XXXXXX") ||
    refuse "could not reserve a directory for the install helper in $prefix"
  install -m 500 "$preflight_helper" "$helper_dir/deployment_preflight_helper.exe" ||
    refuse "could not stage the install helper from $preflight_helper"
  local preflight_helper="$helper_dir/deployment_preflight_helper.exe"

  staged_server=$(mktemp "$prefix/.masc.partial.XXXXXX") ||
    refuse "could not stage the server in $prefix"
  install -m 755 "$binary" "$staged_server" ||
    refuse "could not stage the server from $binary"

  installed_identity=$(dashboard_bundle_source_identity "$dest") || installed_status=$?
  if [ -n "$bundle" ]; then
    checkout_identity=$(dashboard_bundle_source_identity "$bundle" checkout) || checkout_status=$?
  else
    checkout_status=2
  fi
  if ! dashboard_identity_result_valid "$installed_status" "$installed_identity" ||
     ! dashboard_identity_result_valid "$checkout_status" "$checkout_identity"; then
    refuse "could not inspect the Dashboard with $preflight_helper; the installed pair was not changed"
  fi
  if [ "$installed_status" -eq 2 ] && [ "$checkout_status" -eq 2 ]; then
    printf '%s\n' "install-local-build: no built Dashboard; installing the server without a prefix bundle"
  else
    source=$(source_identity_of "$staged_server") ||
      refuse "the selected server has no unique source identity; the installed pair was not changed"
    if [ -n "$installed_identity" ] && [ "$installed_identity" = "$source" ]; then
      printf '%s\n' "install-local-build: kept Dashboard at $dest for server source $source"
    elif [ "$checkout_status" -eq 0 ]; then
      install_bundle=true
      if [ "$checkout_identity" != "$source" ]; then
        mismatch="installed the Dashboard built from $checkout_identity at $dest beside server source $source; build both from one checkout state, or pass --from REF, to pair them"
      fi
    elif [ "$installed_status" -eq 2 ]; then
      mismatch="no Dashboard with a readable build identity to install; installed the server without a prefix bundle"
    else
      mismatch="no Dashboard with a readable build identity to install; kept the Dashboard at $dest (${installed_identity:-no readable build identity}) beside server source $source"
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
    if ! staged_identity=$(dashboard_bundle_source_identity "$staged_dashboard") ||
       [ "$staged_identity" != "$checkout_identity" ]; then
      refuse "the staged Dashboard does not declare the source of $bundle"
    fi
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

  if [ -n "$mismatch" ]; then
    printf '%s\n' "install-local-build: WARN $mismatch" >&2
  elif [ "$install_bundle" = true ]; then
    printf '%s\n' "install-local-build: installed the Dashboard at $dest for server source $source"
  fi
  cleanup_server_pair
  trap - EXIT HUP INT TERM
}
