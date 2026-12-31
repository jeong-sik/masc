#!/usr/bin/env bash
# masc installer — download prebuilt binary, seed runtime config/catalog, smoke-check.
#
# Usage:
#   TAG=vX.Y.Z
#   curl -fsSL "https://github.com/jeong-sik/masc/releases/download/$TAG/install.sh" -o ~/masc-install.sh
#   bash ~/masc-install.sh --version "$TAG"
#
# Flags:
#   --version vX.Y.Z   Pin a specific release (default: latest; X.Y.Z gets the v)
#   --prefix DIR       Install dir for the binary (default: $HOME/.local/bin)
#   --base-path DIR    Workspace containing .masc (asked in a terminal;
#                      noninteractive default: $PWD)
#   --no-seed          Skip writing default config files
#   --force            Refresh existing binaries; preserve workspace config
#   --reset-config     Overwrite seeded config and selected team preset files
#   --dry-run          Print what would happen, do not write
#   --uninstall        Remove installed executables/releases; stop MASC first
#   --purge-data       Also remove <base-path>/.masc and what masc keeps for that
#                      workspace in ~/.config/masc; requires --uninstall and
#                      an explicit --base-path. External runtime installations remain.
#   --allow-unverified Continue if SHA256SUMS cannot be fetched (unsafe)
#   --wizard           Open the setup screens, also in an existing workspace
#   --no-wizard        Skip interactive setup and shell PATH prompts
#   --shell-path SHELL Enable PATH in zsh or bash startup files (or none);
#                      default: ask in an interactive wizard
#   --no-guest-shim    Do not place the guest exec shim (masc-exec-shim) and its
#                      sha256 sidecar under <base-path>/.masc/microvm/shim; a
#                      host that boots no microvm keeper needs neither
#   --workspace-pool MODE  auto (default) prepares an offline Firecracker worker
#                      on a supported Apple Silicon Mac with Lima 2 installed.
#                      firecracker requires success. off remembers your choice
#                      across upgrades and preserves existing workspaces.
#   --provider SERVICE Connect this model service without a screen, with the
#                      login or key this computer has, also in an existing
#                      workspace (e.g. claude-code, deepseek; incompatible
#                      with --no-wizard)
#   --team PRESET      Seed a keeper team preset (e.g. classic) into the config
#   --sandbox PROFILE  Set the seeded team keepers' sandbox_profile
#                        (docker|microvm|remote_ssh; use with --team)
#                      root so the named keepers autoboot on the default model.
#                      Requires a release/branch that ships presets/<PRESET>/.
#
# Env:
#   MASC_VERSION   Same as --version
#   MASC_PREFIX    Same as --prefix
#   MASC_REPO      Override repo (default: jeong-sik/masc)
#   MASC_HTTP_PORT Port of the workspace's server. When unset, the port saved
#                  for the workspace, then 8935
#   MASC_ALLOW_UNVERIFIED=1  Same as --allow-unverified
#   MASC_RELEASE_BASE_URL  Override the release asset base URL (mirror or
#                  air-gapped install; file:// works). Defaults to
#                  https://github.com/<repo>/releases/download
#   MASC_PRESETS_BASE_URL  Override where --team fetches presets/<PRESET>/ from
#                  (mirror or air-gapped install). Defaults to
#                  https://raw.githubusercontent.com/<repo>/<version>/presets
#   MASC_RUNTIME_EVENTS=0/1  Override OCaml Runtime_events. When unset, the
#                  generated server command keeps the binary's default.
#   MASC_WIZARD=0/1  Same as --no-wizard / --wizard
#   MASC_INSTALL_NO_PING=1  Do not ask the model that --provider connects a
#                  first question (offline installs). Its answer is only
#                  reported; none fails the install.
#   <SERVICE_API_KEY>  The variable a service's own tools read its key from,
#                  such as DEEPSEEK_API_KEY. The settings keep the name of the
#                  variable; this script writes no secret to disk.

set -euo pipefail

REPO="${MASC_REPO:-jeong-sik/masc}"
RELEASE_BASE_URL="${MASC_RELEASE_BASE_URL:-https://github.com/$REPO/releases/download}"
VERSION="${MASC_VERSION:-}"
PREFIX="${MASC_PREFIX:-$HOME/.local/bin}"
# Passed on only when it was chosen here: --port comes before the port that the
# workspace saved, and setup saves the one it is given.
MASC_HTTP_PORT="${MASC_HTTP_PORT:-}"
BASE_PATH=""
SEED_CONFIG=1
FORCE=0
RESET_CONFIG=0
DRY_RUN=0
UNINSTALL=0
PURGE_DATA=0
BASE_PATH_EXPLICIT=0
INSTALL_ACTION_FLAGS=()
GUEST_SHIM=1
WORKSPACE_POOL=auto
ALLOW_UNVERIFIED="${MASC_ALLOW_UNVERIFIED:-0}"
WIZARD="${MASC_WIZARD:-auto}"
WIZARD_PROVIDER=""
SHELL_PATH_MODE=auto
# What is left to do about models once the bundle is committed: `screens` opens
# setup in the terminal, `connect` connects one service without a screen, and
# `connected` leaves nothing to do.
MODEL_STEP=none
# Whether the config root was already here before this run. This is what makes
# setup a first-time step rather than one that runs on every install.
CONFIG_PREEXISTING=0
TEAM="${MASC_TEAM_PRESET:-}"
WIZARD_SANDBOX="${MASC_SANDBOX_PROFILE:-}"

# Installer network budgets are script-local SSOTs. Keep them explicit instead
# of scattering bare curl numbers across release lookup and config seeding.
readonly MASC_INSTALL_RELEASE_METADATA_TIMEOUT_S=30
readonly MASC_INSTALL_CONFIG_FETCH_TIMEOUT_S=60
readonly MASC_INSTALL_BINARY_DOWNLOAD_TIMEOUT_S=300
readonly MASC_INSTALL_CURL_RETRIES=3
# The exit status of `masc setup --connect` when the service is connected and no
# model answered.
readonly MASC_SETUP_NO_ANSWER=3

PARTIAL_FILES=()
GUEST_SHIM_STAGED=""
COMPANION_ARGS=()
BUNDLE_HELPER=""
BUNDLE_TRANSACTION_ACTIVE=0
DASHBOARD_ASSETS_DIR=""

print_workspace_command() {
  # Quote whole argv words for Bash/zsh, including env assignments. A custom
  # prefix or workspace may contain spaces, quotes or literal shell syntax.
  printf 'env'
  printf ' %q' "MASC_ASSETS_DIR=$DASHBOARD_ASSETS_DIR"
  if [ "${MASC_RUNTIME_EVENTS+x}" = x ]; then
    printf ' %q' "MASC_RUNTIME_EVENTS=$MASC_RUNTIME_EVENTS"
  fi
  printf ' %q' "$DEST" "$@" --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"}
  printf '\n'
}

print_install_summary() {
  printf '\n%smasc %s installed.%s\n' "$c_grn" "$VERSION" "$c_off"
  printf 'Installed: server, TUI, dashboard and preflight tools\n'
  printf 'Workspace: %s\n\n' "$BASE_PATH"
  if [ "$MODEL_STEP" = screens ]; then
    printf 'Open this workspace or continue setup:\n  '
    print_workspace_command
  else
    printf 'Next: choose a %ssandbox, then open the Patchbay:\n  ' "$([ "$MODEL_STEP" = connected ] || echo 'model and ')"
    print_workspace_command setup
  fi
  printf '\nSetup guides CLI sign-in or API credentials and sandbox preparation.\n'
  printf 'Install, upgrade and optional MCP/browser setup:\n  https://github.com/%s/blob/%s/docs/INSTALL.md\n\n' "$REPO" "$VERSION"
}

# A workspace that was here before keeps the models its Keepers call, unless
# this run asks for one.
plan_model_step() {
  [ "$WIZARD" != 0 ] || return 0
  local asked=0
  if [ "$WIZARD" = 1 ] || [ -n "$WIZARD_PROVIDER" ]; then asked=1; fi
  if [ "$SEED_CONFIG" -eq 0 ] && [ ! -e "$BASE_PATH/.masc/config/runtime.toml" ]; then
    [ "$asked" -eq 0 ] || die "$BASE_PATH has no settings to connect a model in; leave out --no-seed"
    log "$BASE_PATH has no settings; leaving out the models"
  elif [ "$asked" -eq 0 ] && [ "$CONFIG_PREEXISTING" -eq 1 ] && [ "$RESET_CONFIG" -eq 0 ]; then
    log "the workspace was here before; its Keepers call the models they called"
    log "run with --wizard to open the setup screens"
  elif [ -z "$WIZARD_PROVIDER" ] && is_tty; then
    MODEL_STEP=screens
  else
    MODEL_STEP=connect
  fi
  [ "$DRY_RUN" -eq 1 ] || return 0
  case "$MODEL_STEP" in
    none) ;;
    screens) log "[dry-run] would open the setup screens" ;;
    connect) log "[dry-run] would connect ${WIZARD_PROVIDER:-the login or key this computer has, if it is the only one}" ;;
  esac
}

# Connects the service of --provider. Without one, the only login or key of this
# computer needs no choice; with none or several the choice is a person's. A key
# that a client here runs on is found for its API too, and is one choice. Where
# Keepers call one of several already, nothing has to be connected: one account
# that answers is enough.
connect_model() {
  local service="$WIZARD_PROVIDER" status=0 found called here
  if [ -z "$service" ]; then
    # A refusal is JSON as well, and says why. A run that never got to look
    # prints none: its reason is on the screen already.
    found=$("$DEST" models found --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"}) \
      || [ -n "$found" ] || return 1
    found=$(printf '%s' "$found" | python3 -I -c '
import json, sys
answer = json.load(sys.stdin)
if "error" in answer:
    sys.exit("warn: " + answer["error"])
rows = [row for row in answer["found"] if row["source"] != "LOCAL_SERVER"]
accounts = {row["account"] for row in rows}
here = [row for row in rows if not row["sameKeyAs"] and not accounts.intersection(row["sameLoginAs"])]
labels = {row["name"]: row["label"] for row in answer["accounts"]}
calls = answer["default"]["calls"] if answer["default"] else []
called = dict.fromkeys(step["accounts"][0] for step in calls if step["accounts"][0] in accounts)
print(here[0]["service"] if len(here) == 1 else "")
print(", then ".join(labels[account] for account in called))
print(", ".join(row["label"] for row in here) or "no login and no key")') || return 1
    { IFS= read -r service; IFS= read -r called; IFS= read -r here; } <<<"$found"
    log "found here: $here"
    if [ -z "$service" ] && [ -n "$called" ]; then
      log "Keepers already call $called; connect another with --provider, or in a terminal with masc setup"
      if [ "${MASC_INSTALL_NO_PING:-}" != 1 ]; then
        "$DEST" models check-default --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"} </dev/null || return 1
      fi
      MODEL_STEP=connected
      return 0
    elif [ -z "$service" ]; then
      log "nothing was connected: name a service with --provider, or choose in a terminal with masc setup"
      return 1
    fi
  fi
  # An installer read from a pipe is this program's standard input.
  "$DEST" setup --connect "$service" --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"} </dev/null || status=$?
  if [ "$status" -eq "$MASC_SETUP_NO_ANSWER" ]; then
    warn "$service is connected and gave no answer yet; Keepers ask it again at their first turn"
    status=0
  fi
  [ "$status" -ne 0 ] || MODEL_STEP=connected
  return "$status"
}

finish_model_step() {
  case "$MODEL_STEP" in
    none) return 0 ;;
    # The screens need the terminal the workspace check already borrows: an
    # installer read from a pipe leaves this child reading the pipe, and setup
    # reports a cancellation nobody asked for.
    screens) if with_terminal_input "$DEST" setup --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"} >&2; then return 0; fi ;;
    connect)
      if connect_model; then return 0; fi
      # Nobody asked this run for a model. The summary names the command that
      # connects one.
      if [ "$WIZARD" != 1 ] && [ -z "$WIZARD_PROVIDER" ]; then return 0; fi
      ;;
  esac
  warn "MASC is installed; setup did not finish. Resume with:"
  printf '  ' >&2
  print_workspace_command setup >&2
  return 1
}

is_tty() { [ -t 2 ] && { [ -t 0 ] || ( : </dev/tty ) 2>/dev/null; }; }

read_terminal_line() {
  if [ -t 0 ]; then IFS= read -r "$1"; else IFS= read -r "$1" </dev/tty; fi
}

with_terminal_input() {
  if [ -t 0 ] || ! is_tty; then "$@"; else "$@" </dev/tty; fi
}

choose_install_base_path() {
  [ -z "$BASE_PATH" ] || return 0
  local suggested="$PWD" answer
  if [ "$WIZARD" != "0" ] && is_tty; then
    # The same new-workspace suggestion the setup journey makes. The home
    # directory itself would put the workspace in the .masc directory that
    # also holds user skills.
    [ -d "$PWD/.masc/config" ] || suggested="$HOME/MASC"
    printf '\nMASC stores configuration, Keepers and workspace data in <workspace>/.masc.\n' >&2
    printf '? Workspace directory [%s]: ' "$suggested" >&2
    read_terminal_line answer || die "workspace selection cancelled"
    BASE_PATH="${answer:-$suggested}"
  else
    BASE_PATH="$suggested"
  fi
}

# Bold labels as well as hue, so warn and error stay apart on a monochrome or
# low-contrast theme. NO_COLOR (https://no-color.org) turns color off.
c_red=$(printf '\033[1;31m'); c_yel=$(printf '\033[1;33m'); c_grn=$(printf '\033[1;32m')
c_dim=$(printf '\033[2m'); c_off=$(printf '\033[0m')
if [ ! -t 1 ] || [ ! -t 2 ] || [ -n "${NO_COLOR:-}" ] || [ "${TERM:-}" = dumb ]; then
  c_red=""; c_yel=""; c_grn=""; c_dim=""; c_off=""
fi

log()  { printf '%s==>%s %s\n' "$c_grn" "$c_off" "$*"; }
warn() { printf '%swarn:%s %s\n' "$c_yel" "$c_off" "$*" >&2; }
die()  { printf '%serror:%s %s\n' "$c_red" "$c_off" "$*" >&2; exit 1; }

usage() { sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }

# A value that begins with `-` is the next option: `--base-path --dry-run` would
# do for real what it was asked to list.
require_flag_value() {
  case "${2:-}" in ''|-*) die "$1 requires a value" ;; esac
}

configure_shell_path() {
  local mode="$SHELL_PATH_MODE" answer suggested
  if [ "$mode" = auto ]; then
    if [ "$WIZARD" = 0 ] || ! is_tty; then
      log "For new terminals, enable PATH with --shell-path zsh or --shell-path bash."
      return 0
    fi
    suggested=3
    case "${SHELL:-}" in */zsh|zsh) suggested=1 ;; */bash|bash) suggested=2 ;; esac
    printf '\nMake masc available in new terminals?\n  1) zsh\n  2) bash\n  3) Leave shell files unchanged\nChoice [%s]: ' "$suggested" >&2
    read_terminal_line answer || { warn "shell PATH setup deferred"; return 0; }
    case "${answer:-$suggested}" in 1) mode=zsh ;; 2) mode=bash ;; 3) mode=none ;; *) warn "shell PATH setup deferred: select zsh or bash with --shell-path"; return 0 ;; esac
  fi
  [ "$mode" != none ] || return 0
  [ "$DRY_RUN" -eq 0 ] || { log "[dry-run] would enable masc in $mode startup files"; return 0; }
  if python3 -I - "$HOME" "${ZDOTDIR:-}" "$PREFIX" "$mode" <<'PYSHELLPATH'
import fcntl, os, shlex, stat, sys, tempfile
from pathlib import Path
home, zdotdir, prefix, shell = sys.argv[1:]
start, end = b'# >>> MASC PATH >>>\n', b'# <<< MASC PATH <<<\n'

def owned_read(path):
    try:
        before = path.lstat()
    except FileNotFoundError:
        return None, b''
    if not stat.S_ISREG(before.st_mode) or before.st_uid != os.geteuid() or before.st_nlink != 1:
        raise ValueError('startup file must be an owned regular file, not a link')
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        observed = os.fstat(fd)
        if (observed.st_dev, observed.st_ino) != (before.st_dev, before.st_ino):
            raise ValueError('startup file changed')
        with os.fdopen(fd, 'rb', closefd=False) as handle:
            content = handle.read()
        after = os.fstat(fd)
        if (after.st_size, after.st_mtime_ns, after.st_ctime_ns) != (observed.st_size, observed.st_mtime_ns, observed.st_ctime_ns):
            raise ValueError('startup file changed')
        return after, content
    finally:
        os.close(fd)

def sync_parent(path):
    fd = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)

def temporary(path, content, mode, suffix):
    fd, name = tempfile.mkstemp(prefix='.' + path.name + suffix, dir=path.parent)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, 'wb') as handle:
            handle.write(content)
            handle.flush()
            os.fsync(handle.fileno())
    except BaseException:
        os.unlink(name)
        raise
    return Path(name)

try:
    if any(c in prefix for c in ('\n', '\r', ':')) or not os.path.isabs(prefix):
        raise ValueError('installation directory cannot be represented as one PATH entry')
    root = Path(zdotdir or home) if shell == 'zsh' else Path(home)
    if not root.is_absolute() or not root.is_dir():
        raise ValueError('shell configuration directory must already exist')
    root = root.resolve(strict=True)
    parent_stat = root.stat()
    if parent_stat.st_uid != os.geteuid() or parent_stat.st_mode & 0o022:
        raise ValueError('shell configuration directory must be privately writable')
    if shell == 'zsh':
        targets = [root/'.zshrc']
    else:
        login = next((root/name for name in ('.bash_profile', '.bash_login', '.profile')
                      if os.path.lexists(root/name)), root/'.bash_profile')
        targets = [root/'.bashrc', login]
    # Quote the entire literal PATH entry; never expand $(), backticks or quotes
    # from an operator-selected installation directory when the shell starts.
    literal = shlex.quote(prefix)
    block = start + ('case ":$PATH:" in\n  *:' + literal + ':*) ;;\n  *) export PATH=' + literal + ':"$PATH" ;;\nesac\n').encode() + end
    for path in targets:
        lock_path = str(path) + '.masc-path.lock'
        lock = os.open(lock_path, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
        try:
            lock_stat = os.fstat(lock)
            if not stat.S_ISREG(lock_stat.st_mode) or lock_stat.st_uid != os.geteuid() or lock_stat.st_nlink != 1:
                raise ValueError('untrusted shell configuration lock')
            fcntl.flock(lock, fcntl.LOCK_EX)
            before, old = owned_read(path)
            if start in old or end in old:
                if old.count(start) != 1 or old.count(end) != 1 or old.index(end) < old.index(start):
                    raise ValueError('ambiguous existing MASC PATH block; existing file preserved')
                first, last = old.index(start), old.index(end) + len(end)
                new = old[:first] + block + old[last:]
            else:
                new = old + (b'\n' if old and not old.endswith(b'\n') else b'') + block
            if new == old:
                continue
            backup = temporary(path, old, 0o600, '.masc-path-backup-') if before else None
            if backup:
                sync_parent(backup)
            staged = temporary(path, new, stat.S_IMODE(before.st_mode) if before else 0o600, '.masc-path-stage-')
            try:
                after, observed = owned_read(path)
                identity = lambda s: None if s is None else (s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns, s.st_mode, s.st_uid, s.st_nlink)
                if identity(after) != identity(before) or observed != old:
                    raise ValueError('startup file changed; backup retained')
                os.replace(staged, path)
                sync_parent(path)
            finally:
                if staged.exists():
                    staged.unlink()
            print('Enabled masc PATH in ' + str(path))
            if backup:
                print('Original shell file backup: ' + str(backup))
        finally:
            os.close(lock)
except (OSError, ValueError):
    print('Shell PATH setup did not finish. Existing backups were retained; inspect shell files before retrying.', file=sys.stderr)
    sys.exit(1)
PYSHELLPATH
  then log "Open a new terminal to use masc."; else warn "MASC is installed; shell PATH setup needs attention."; fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    --uninstall|--purge-data|--prefix|--base-path|--dry-run|-h|--help) ;;
    *) INSTALL_ACTION_FLAGS+=("$1") ;;
  esac
  case "$1" in
    --version) require_flag_value "$1" "${2-}"; VERSION="$2"; shift 2 ;;
    --prefix)  require_flag_value "$1" "${2-}"; PREFIX="$2";  shift 2 ;;
    --base-path) require_flag_value "$1" "${2-}"; BASE_PATH="$2"; BASE_PATH_EXPLICIT=1; shift 2 ;;
    --no-seed) SEED_CONFIG=0; shift ;;
    --force)   FORCE=1; shift ;;
    --reset-config) RESET_CONFIG=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --uninstall) UNINSTALL=1; shift ;;
    --purge-data) PURGE_DATA=1; shift ;;
    --allow-unverified) ALLOW_UNVERIFIED=1; shift ;;
    --wizard)      WIZARD=1; shift ;;
    --no-wizard)   WIZARD=0; shift ;;
    --shell-path)
      require_flag_value "$1" "${2-}"
      case "$2" in zsh|bash|none) SHELL_PATH_MODE="$2" ;; *) die "--shell-path must be zsh, bash, or none" ;; esac
      shift 2 ;;
    --no-guest-shim) GUEST_SHIM=0; shift ;;
    --workspace-pool) require_flag_value "$1" "${2-}"; WORKSPACE_POOL="$2"; shift 2 ;;
    --provider)    require_flag_value "$1" "${2-}"; WIZARD_PROVIDER="$2"; shift 2 ;;
    --team)        require_flag_value "$1" "${2-}"; TEAM="$2"; shift 2 ;;
    --sandbox)     require_flag_value "$1" "${2-}"; WIZARD_SANDBOX="$2"; shift 2 ;;
    -h|--help) usage ;;
    *) die "unknown flag: $1 (try --help)" ;;
  esac
done

# The system's own `realpath` comes first: on macOS it answers the letter case
# that is on the disk, as masc reads it, while a GNU one found in PATH and
# bash's `pwd -P` keep what was typed. There is no answer for a folder that is
# not there, where GNU's gives one, and none for a name that ends in a blank or
# holds a newline: masc drops a blank there and `$(...)` a newline, and what is
# left is the name of the folder beside it.
real_path() {
  local realpath=/bin/realpath out nl=$'\n'
  [ -e "$1" ] || return 1
  [ -x "$realpath" ] || realpath=realpath
  out=$("$realpath" "$1" 2>/dev/null && printf x) || return 1
  out="${out%"$nl"x}"
  case "$out" in *"$nl"*|*[$' \t\r\f']) return 1 ;; esac
  printf '%s' "$out"
}

# macOS shows a folder of its data volume under a second, longer name. masc goes
# by the short one (lib/config/workspace_root.ml).
readonly DATA_VOLUME=/System/Volumes/Data

canonical_path() {
  local canonical short
  canonical=$(real_path "$1") || return 1
  case "$canonical" in
    "$DATA_VOLUME"/*)
      short="${canonical#"$DATA_VOLUME"}"
      if [ "$short" -ef "$canonical" ] && [ "$(real_path "$short")" = "$short" ]; then
        canonical="$short"
      fi
      ;;
  esac
  printf '%s' "$canonical"
}

# An absolute path without its empty, `.` and `..` segments. They go out of the
# text and no link is followed, as masc reads a path (normalize_path_lexically
# in lib/config/env_config_core.ml).
lexical_path() {
  local rest="${1#/}/" segment out=""
  while [ -n "$rest" ]; do
    segment="${rest%%/*}"; rest="${rest#*/}"
    case "$segment" in
      ''|.) ;;
      ..) out="${out%/*}" ;;
      *) out="$out/$segment" ;;
    esac
  done
  printf '%s' "${out:-/}"
}

# Fails rather than print anything but a whole digest, so no name is built from
# a part.
sha256_hex() {
  local digest
  if command -v sha256sum >/dev/null 2>&1; then
    digest=$(printf '%s' "$1" | sha256sum) || return 1
  else
    digest=$(printf '%s' "$1" | shasum -a 256 2>/dev/null) || return 1
  fi
  digest="${digest%% *}"
  [[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "$digest"
}

# Uninstall runs before platform/dependency checks and all downloads. Only the
# installation's named entries are owned; neither the prefix nor its parent is.
uninstall_masc() {
  [ "${#INSTALL_ACTION_FLAGS[@]}" -eq 0 ] ||
    die "--uninstall cannot be combined with install options: ${INSTALL_ACTION_FLAGS[*]}"
  if [ "$PURGE_DATA" -eq 1 ] && [ "$BASE_PATH_EXPLICIT" -ne 1 ]; then
    die "--purge-data requires an explicit --base-path"
  fi
  # masc drops a blank at either end of a workspace path, so to it this would be
  # another folder.
  case "$BASE_PATH" in
    [$' \t\r\f']*|*[$' \t\r\f']|*$'\n'*) die "--base-path begins or ends with a blank, or holds a newline: '$BASE_PATH'" ;;
  esac
  local uninstall_prefix="$PREFIX" uninstall_base="$BASE_PATH" target name record recorded_base config_dir digest real lexical browser_home
  case "$uninstall_prefix" in '~') uninstall_prefix="$HOME" ;; '~/'*) uninstall_prefix="$HOME/${uninstall_prefix#\~/}" ;; esac
  case "$uninstall_base" in '~') uninstall_base="$HOME" ;; '~/'*) uninstall_base="$HOME/${uninstall_base#\~/}" ;; esac
  case "$uninstall_prefix" in /*) ;; *) uninstall_prefix="$PWD/$uninstall_prefix" ;; esac
  if [ -e "$uninstall_prefix/.masc-install-transaction" ] || [ -L "$uninstall_prefix/.masc-install-transaction" ]; then
    die "unfinished installation transaction at $uninstall_prefix/.masc-install-transaction; recover or roll back that installation before uninstalling"
  fi
  local targets=()
  for name in masc masc-tui masc-deployment-preflight-helper masc-check-runtime-deployment-preflight masc-exec-ssh-bootstrap masc-native-addon-launcher masc-browser-addon-worker masc-addon-worker masc-result-filter masc-browser; do
    target="$uninstall_prefix/$name"
    [ ! -d "$target" ] || [ -L "$target" ] || die "refusing to remove unexpected executable directory: $target"
    targets+=("$target")
  done
  targets+=("$uninstall_prefix/.masc-releases")
  # What the installers of a source checkout add: install-local-build.sh,
  # install-pele.sh and install-alphatex.sh. Every folder beside this prefix
  # shares ../share/masc, so a runtime goes only when its launcher is in this
  # prefix, and before the launcher, so that a run that stops can be repeated.
  if [ -e "$uninstall_prefix/masc-pele" ]; then
    targets+=("$uninstall_prefix/../share/masc/pele")
  fi
  if [ -e "$uninstall_prefix/masc-alphatex" ] || [ -L "$uninstall_prefix/masc-alphatex" ]; then
    targets+=("$uninstall_prefix/../share/masc/alphatex" "$uninstall_prefix/../share/masc/vst-env")
  fi
  for name in masc-dos-addon-worker masc-msx-addon-worker masc-pele masc-alphatex; do
    target="$uninstall_prefix/$name"
    [ ! -d "$target" ] || [ -L "$target" ] || die "refusing to remove unexpected executable directory: $target"
    targets+=("$target")
  done
  # The source installer writes no Dashboard through a linked assets folder,
  # and every Dashboard it writes says which build made it.
  target="$uninstall_prefix/assets/dashboard"
  if [ ! -L "$uninstall_prefix/assets" ] &&
     grep -qsF '"masc.dashboard-build.v1"' "$target/.build-identity.json"; then
    targets+=("$target")
  elif [ -e "$target" ]; then
    log "left in place, not an installed Dashboard: $target"
  fi
  if [ "$PURGE_DATA" -eq 1 ]; then
    # A relative path starts at the real path of the current folder, as masc and
    # the install read it. $PWD can be a link to that folder, and `..` leads
    # elsewhere from there.
    case "$uninstall_base" in
      /*) ;;
      *)
        { cd -P . && [ "$PWD" != . ]; } ||
          die "--base-path $uninstall_base starts at the current folder, and that folder is gone"
        uninstall_base="$PWD/$uninstall_base"
        ;;
    esac
    # masc takes `..` out of the text, and the system follows a link first. Where
    # the two lead to different folders, the path names neither of them.
    case "$uninstall_base/" in
      */../*)
        lexical=$(lexical_path "$uninstall_base")
        [ "$lexical" -ef "$uninstall_base" ] ||
          die "--base-path $uninstall_base is $lexical once '..' is taken out of it, and the two are not one folder; give the path without '..'"
        uninstall_base="$lexical"
        ;;
    esac
    # Given the `.masc` folder itself, or a link that leads to one, masc works in
    # the folder that holds it (lib/config/workspace_root.ml). The purge names the
    # same workspace.
    while :; do
      case "$uninstall_base" in
        */.masc) uninstall_base="${uninstall_base%.masc}" ;;
        ?*/) uninstall_base="${uninstall_base%/}" ;;
        *)
          real=$(canonical_path "$uninstall_base") || real=""
          case "$real" in */.masc) uninstall_base="$real" ;; *) break ;; esac
          ;;
      esac
    done
    local worker_record="$uninstall_base/.masc/ssh/firecracker/worker.json" worker_name
    if [ ! -L "$uninstall_base/.masc" ] && { [ -f "$worker_record" ] || [ -L "$worker_record" ]; }; then
      warn "Purging this workspace leaves its Lima worker and Keeper disks intact. Save the worker name before removing the record."
      if [ ! -L "$worker_record" ] && command -v python3 >/dev/null 2>&1 &&
        worker_name=$(python3 -I -c '
import json, os, re, sys
try:
    with open(sys.argv[1]) as stream:
        record = json.load(stream)
    if record["base"] == os.path.realpath(sys.argv[2]) and re.fullmatch(r"masc-fc-[0-9a-f]{12}", record["name"]):
        print(record["name"])
except (OSError, ValueError, KeyError, TypeError):
    pass
' "$worker_record" "$uninstall_base") && [ -n "$worker_name" ]; then
        warn "After backing up Keeper disks, run limactl stop $worker_name. Running limactl delete $worker_name permanently removes the worker and all its disks. See the Firecracker guide."
      fi
    fi
    targets+=("$uninstall_base/.masc")
    # Like masc, read XDG_CONFIG_HOME only when it is an absolute path.
    case "${XDG_CONFIG_HOME:-}" in /*) config_dir="$XDG_CONFIG_HOME/masc" ;; *) config_dir="$HOME/.config/masc" ;; esac
    # `masc init` records this workspace as the default for later commands.
    # Leaving the record behind after purging the workspace it names would
    # point the next install at a directory that is gone.
    record="$config_dir/default-base-path"
    if [ -f "$record" ]; then
      # Compare existing directory identities too: init records the canonical
      # path, while purge may name the same workspace through a symlink or ./.
      if recorded_base=$(head -n 1 "$record" 2>/dev/null); then
        if [ "$recorded_base" = "$uninstall_base" ] || [ "$recorded_base" -ef "$uninstall_base" ]; then
          targets+=("$record")
        fi
      else
        log "default workspace record could not be read; leaving it in place: $record"
      fi
    fi
    # masc keeps the install record and the authorization store of a workspace
    # outside it, so that an older copy of `.masc` cannot pass for the present
    # one. Left behind, they would make a new workspace in this folder look like
    # such a copy, and it would never start. They are named after the SHA-256 of
    # the folder's real path: 16 digits in lib/auth/authz_install_record.ml, all
    # 64 in lib/keeper/keeper_native_cwd.ml. A store has random digits after them,
    # and `masc auth recover` leaves the earlier store beside the one it makes. A
    # workspace that was set up under the longer macOS name has them under that
    # one.
    if [ -n "$real" ]; then
      local kept=()
      for name in "$real" "$DATA_VOLUME$real"; do
        [ "$name" -ef "$real" ] || continue
        digest=$(sha256_hex "$name") ||
          die "nothing was removed: it takes sha256sum or shasum to find what masc keeps for $uninstall_base in $config_dir"
        for target in "$config_dir/authz-install-${digest:0:16}.json" \
          "$config_dir/authz-stores/authz-hw-${digest:0:16}"*.jsonl \
          "$config_dir/authz-stores/authz-hw-${digest:0:16}"*.jsonl.lock \
          "$config_dir/official-clients/$digest"; do
          if [ -e "$target" ] || [ -L "$target" ]; then kept+=("$target"); fi
        done
      done
      if [ "${#kept[@]}" -eq 0 ]; then
        log "nothing of $uninstall_base in $config_dir; if its server ran as another user or with another XDG_CONFIG_HOME, run this command the same way"
      elif [ -L "$uninstall_base/.masc" ]; then
        # Only the link goes. Its data stays, and so does what belongs to that data.
        for target in "${kept[@]}"; do
          log "left in place for the data behind the link $uninstall_base/.masc: $target"
        done
        log "once the link is gone, this command removes those too; masc does not start on that data any more then"
      else
        targets+=("${kept[@]}")
      fi
    elif [ -e "$uninstall_base" ]; then
      die "nothing was removed: masc names what it keeps for $uninstall_base in $config_dir after the real path of that folder, and this command cannot tell it. It takes realpath, and a folder whose name ends in no blank and holds no newline"
    else
      warn "there is no folder $uninstall_base. If there was one, its install record, authorization store and client folders are still in $config_dir: make an empty folder at the same path and run this command again"
    fi
    [ ! -d "$config_dir/credentials" ] || log "API keys saved in setup stay in $config_dir/credentials; another workspace may use them"
  fi
  log "stop running MASC servers and TUI sessions before uninstalling; no processes will be killed"
  # tools/browser/cli.ts names the same folder.
  case "$(uname -s)" in
    Darwin) browser_home="$HOME/Library/Application Support/masc-browser" ;;
    *) browser_home="${XDG_DATA_HOME:-$HOME/.local/share}/masc-browser" ;;
  esac
  if [ -d "$browser_home" ]; then
    log "masc's own browser goes on when its program is removed: close its windows, or run '$uninstall_prefix/masc-browser quit' first. Its pages and sign-ins stay in $browser_home; delete that folder to forget them."
  fi
  for target in "${targets[@]}"; do
    if [ "$DRY_RUN" -eq 1 ]; then
      log "[dry-run] would remove: $target"
    else
      # No trailing slash: rm removes a symlink itself, never its target tree.
      rm -rf -- "$target" || die "could not remove: $target"
      log "removed: $target"
    fi
  done
  for target in "${ZDOTDIR:-$HOME}/.zshrc" "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.bash_login" "$HOME/.profile"; do
    if [ -f "$target" ] && [ -r "$target" ] && grep -qF '# >>> MASC PATH >>>' "$target"; then
      log "PATH lines left in $target: other programs in the same folder may need them. To drop them, delete the lines from '# >>> MASC PATH >>>' to '# <<< MASC PATH <<<'."
    fi
  done
  [ "$PURGE_DATA" -eq 1 ] || log "workspace .masc data preserved (use --purge-data --base-path PATH to remove it)"
  log "external runtime installations preserved"
}

if [ "$UNINSTALL" -eq 1 ]; then
  uninstall_masc
  exit 0
fi
[ "$PURGE_DATA" -eq 0 ] || die "--purge-data is only valid with --uninstall"

case "$ALLOW_UNVERIFIED" in
  0|1) ;;
  *) die "MASC_ALLOW_UNVERIFIED must be 0 or 1" ;;
esac

case "$WIZARD" in
  auto|0|1) ;;
  *) die "MASC_WIZARD must be auto, 0, or 1" ;;
esac

case "$WORKSPACE_POOL" in
  auto|off) ;;
  firecracker)
    [ "$GUEST_SHIM" -eq 1 ] && [ "$SEED_CONFIG" -eq 1 ] ||
      die "--workspace-pool firecracker requires config seeding and the guest shim" ;;
  *) die "--workspace-pool must be auto, firecracker or off" ;;
esac
# Only the three real per-keeper profiles can be written. "local" is a
# flag-gated in-process lane, not a loadable sandbox_profile value, so it is
# rejected here rather than seeded into a keeper that would then fail to load.
case "$WIZARD_SANDBOX" in
  ''|docker|microvm|remote_ssh) ;;
  local) die "--sandbox local is not a loadable profile; use docker, microvm, or remote_ssh (or omit to keep the preset's own)" ;;
  *) die "--sandbox must be docker, microvm, or remote_ssh" ;;
esac

if [ "$WIZARD" = "0" ] && [ -n "$WIZARD_PROVIDER" ]; then
  die "--provider requires the setup wizard; omit --no-wizard (or MASC_WIZARD=0)"
fi
if [ -n "$WIZARD_SANDBOX" ] && [ -z "$TEAM" ]; then
  die "--sandbox requires --team; existing keepers use their own sandbox_profile"
fi

# Releases use a checksummed private runtime before invoking Python (the
# system python3 may be a Command Line Tools installer stub). -I, here and
# below: Python would take a module from the folder this script was started in.
installer_python_ready() {
  "$1" -I -c 'import json, tarfile, sys; sys.exit(0 if sys.version_info >= (3, 8) else "Python 3.8 or newer is required")'
}
require() { command -v "$1" >/dev/null 2>&1 || die "missing required tool: $1"; }
require curl
require uname
require chmod
require mkdir
require mktemp
RUNTIME_STAGE=""
RUNTIME_ARCHIVE=""
RUNTIME_ARGS=()
DRY_RUN_WITHOUT_PYTHON=0
# A Rosetta 2 shell reports x86_64 from `uname -m` on Apple Silicon.
# Use the host architecture to select the native release.
host_arch() {
  local arch
  arch=$(uname -m)
  if [ "$(uname -s)" = Darwin ] && [ "$arch" = x86_64 ] \
    && [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || true)" = 1 ]; then
    arch=arm64
  fi
  echo "$arch"
}

if [ "$(uname -s)" = Darwin ]; then
  case "$(host_arch)" in
    arm64) ;;
    x86_64) die "Intel Macs are not supported." ;;
    *) die "unsupported macOS architecture" ;;
  esac
  os_version=$(sw_vers -productVersion) || die "cannot read macOS version"
  major=${os_version%%.*}
  case "$major" in ''|*[!0-9]*) die "invalid macOS version: $os_version" ;; esac
  [ "$major" -ge 26 ] || die "macOS $os_version is below the released binary minimum macOS 26.0. The last release for macOS 15 is v0.90.0; use the installer attached to it: https://github.com/$REPO/releases/tag/v0.90.0"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would verify and install bundled macOS libraries and Python; no Homebrew or Command Line Tools required"
    # A prefix symlink has not been verified yet, so do not execute a private
    # interpreter beside its target. Probe only an explicit PATH interpreter,
    # and never Apple's python3/CLT shim.
    dry_python=""
    candidate=$(command -v python3 || true)
    case "$candidate" in
      ''|/usr/bin/python3|/Library/Developer/*|/Applications/Xcode.app/*) ;;
      *) if installer_python_ready "$candidate" >/dev/null 2>&1; then dry_python="$candidate"; fi ;;
    esac
    if [ -n "$dry_python" ]; then
      PATH="$(dirname "$dry_python"):$PATH"; export PATH; hash -r
    else
      DRY_RUN_WITHOUT_PYTHON=1
    fi
  fi
fi

if [ "$(uname -s)" = Linux ] && [ "$DRY_RUN" -eq 1 ]; then
  log "[dry-run] would verify and install bundled Linux Python; no package-manager installation required"
  candidate=$(command -v python3 || true)
  if [ -z "$candidate" ] || ! installer_python_ready "$candidate" >/dev/null 2>&1; then
    DRY_RUN_WITHOUT_PYTHON=1
  fi
fi

# --- checksum helpers ---------------------------------------------------------
has_sha256sum() { command -v sha256sum >/dev/null 2>&1; }
has_shasum()    { command -v shasum    >/dev/null 2>&1; }

sha256_file() {
  if has_sha256sum; then
    sha256sum "$1" | awk '{print $1}'
  elif has_shasum; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo ""
  fi
}

expected_hash() {
  local file="$1"
  printf '%s\n' "$CHECKSUMS" | awk -v f="$file" '$2 == f && !found++ {print $1}'
}

verify_checksum() {
  local file="$1" name="$2"
  [ "$CHECKSUMS_FETCHED" -eq 1 ] || fetch_release_checksums
  if [ "$CHECKSUMS_AVAILABLE" -ne 1 ]; then
    [ "$ALLOW_UNVERIFIED" = "1" ] \
      || die "release checksums unavailable; refusing to install unverified $name (pass --allow-unverified or set MASC_ALLOW_UNVERIFIED=1 to override)"
    warn "skipping checksum for $name because unverified install override is enabled"
    return 0
  fi
  local expected actual
  expected=$(expected_hash "$name")
  if [ -z "$expected" ]; then
    die "no checksum entry for $name in SHA256SUMS"
  fi
  actual=$(sha256_file "$file")
  if [ -z "$actual" ]; then
    die "cannot compute sha256 for $name (missing sha256sum/shasum)"
  fi
  if [ "$actual" != "$expected" ]; then
    die "checksum mismatch for $name (expected $expected, got $actual)"
  fi
  log "verified $name checksum"
}

# --- 1. detect platform -------------------------------------------------------
detect_asset() {
  local os arch
  os=$(uname -s); arch=$(host_arch)
  case "$os/$arch" in
    Darwin/arm64)  echo "masc-macos-arm64" ;;
    Linux/x86_64)  echo "masc-linux-x64"   ;;
    Linux/aarch64) echo "masc-linux-arm64" ;;
    *) die "unsupported platform: $os/$arch" ;;
  esac
}

ASSET=$(detect_asset)
PLATFORM_SUFFIX="${ASSET#masc-}"
TUI_ASSET="masc-tui-$PLATFORM_SUFFIX"
PREFLIGHT_HELPER_ASSET="masc-deployment-preflight-helper-$PLATFORM_SUFFIX"
PREFLIGHT_GATE_ASSET="masc-check-runtime-deployment-preflight-$PLATFORM_SUFFIX"
SSH_BOOTSTRAP_ASSET="masc-exec-ssh-bootstrap-$PLATFORM_SUFFIX"
ADDON_LAUNCHER_ASSET="masc-native-addon-launcher-$PLATFORM_SUFFIX"
BROWSER_ADDON_WORKER_ASSET="masc-browser-addon-worker-$PLATFORM_SUFFIX"
ADDON_WORKER_ASSET="masc-addon-worker-$PLATFORM_SUFFIX"
RESULT_FILTER_ASSET="masc-result-filter-$PLATFORM_SUFFIX"
BROWSER_ASSET="masc-browser-$PLATFORM_SUFFIX"
DASHBOARD_ASSET="masc-dashboard-$PLATFORM_SUFFIX.tar.gz"
BUNDLE_HELPER_ASSET="masc-release-dashboard-bundle-$PLATFORM_SUFFIX.py"
log "platform: $ASSET"
choose_install_base_path


# --- 2. resolve version -------------------------------------------------------
# The web page /releases/latest redirects to the tag GitHub calls the latest
# release (published, not a draft or prerelease), the same one the API names.
# It is not an api.github.com call, so the anonymous API limit of 60 requests
# an hour per IP does not apply.
resolve_version() {
  if [ -n "$VERSION" ]; then echo "$VERSION"; return; fi
  log "resolving latest release from github.com/$REPO ..." >&2
  local latest_url="https://github.com/$REPO/releases/latest"
  local tag_prefix="https://github.com/$REPO/releases/tag/"
  local answer
  answer=$(curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' \
      --max-time "$MASC_INSTALL_RELEASE_METADATA_TIMEOUT_S" \
      --retry "$MASC_INSTALL_CURL_RETRIES" \
      "$latest_url") \
    || die "could not reach $latest_url to find the latest release; check the network or pass --version vX.Y.Z"
  local status="${answer%% *}"
  local target="${answer#* }"
  case "$status:$target" in
    3[0-9][0-9]:"$tag_prefix"?*) echo "${target#"$tag_prefix"}" ;;
    *) die "$latest_url answered HTTP $status (redirect: ${target:-none}), which names no release; check MASC_REPO or pass --version vX.Y.Z" ;;
  esac
}

VERSION=$(resolve_version)
# Release tags carry a leading v. `--version 0.37.0` would otherwise miss
# SHA256SUMS and end on a checksum error that points at --allow-unverified.
case "$VERSION" in [0-9]*) VERSION="v$VERSION" ;; esac
log "version: $VERSION"

# --- 2b. fetch release checksums ----------------------------------------------
CHECKSUMS=""
cleanup_install_temp_files() {
  if [ "$BUNDLE_TRANSACTION_ACTIVE" -eq 1 ]; then
    python3 "$BUNDLE_HELPER" rollback --prefix "$PREFIX" \
      || printf '%s\n' "binary/dashboard rollback failed; inspect $PREFIX/.masc-install-transaction" >&2
  fi
  [ -z "$RUNTIME_STAGE" ] || rm -rf "$RUNTIME_STAGE"
  local partial
  if [ "${#PARTIAL_FILES[@]}" -gt 0 ]; then
    for partial in "${PARTIAL_FILES[@]}"; do
      [ -z "$partial" ] || rm -f "$partial"
    done
  fi
}
trap cleanup_install_temp_files EXIT
CHECKSUMS_AVAILABLE=0
CHECKSUMS_FETCHED=0
CHECKSUMS_URL="$RELEASE_BASE_URL/$VERSION/SHA256SUMS"
fetch_release_checksums() {
  [ "$CHECKSUMS_FETCHED" -eq 0 ] || return 0
  CHECKSUMS_FETCHED=1
  # In unverified/dry-run mode, suppress curl network chatter so it does not
  # pollute the structured install log or the test ratchet.
  local curl_stderr="/dev/stderr"
  if [ "$ALLOW_UNVERIFIED" = "1" ] || [ "$DRY_RUN" -eq 1 ]; then
    curl_stderr="/dev/null"
  fi
  if CHECKSUMS=$(curl -fsSL \
    --max-time "$MASC_INSTALL_RELEASE_METADATA_TIMEOUT_S" \
    --retry "$MASC_INSTALL_CURL_RETRIES" \
    "$CHECKSUMS_URL" 2>"$curl_stderr"); then
    CHECKSUMS_AVAILABLE=1
  elif [ "${1:-}" = "identity" ]; then
    return 1
  elif [ "$ALLOW_UNVERIFIED" = "1" ]; then
    warn "could not fetch release checksums ($CHECKSUMS_URL); continuing because unverified install override is enabled"
  else
    die "could not fetch release checksums ($CHECKSUMS_URL); refusing unverified install (pass --allow-unverified or set MASC_ALLOW_UNVERIFIED=1 to override)"
  fi
}

# Bootstrap only release-checksummed regular files into a fresh private tree.
# Even --allow-unverified never authorizes executing an unchecked interpreter.
# The tree lies below the prefix. The commands of a Keeper may write in the
# temporary folder, and some may be at work while this script upgrades MASC.
if [ "$DRY_RUN" -eq 0 ]; then
  require tar
  fetch_release_checksums
  [ "$CHECKSUMS_AVAILABLE" -eq 1 ] || die "bundled Python requires release checksums"
  runtime_asset="masc-runtime-$PLATFORM_SUFFIX.tar.gz"
  runtime_expected=$(expected_hash "$runtime_asset")
  [ -n "$runtime_expected" ] || die "bundled Python checksum missing: $runtime_asset"
  case "$PREFIX" in
    '~/'*) stage_parent="$HOME/${PREFIX#\~/}" ;;
    '~'*) stage_parent="$HOME" ;;
    /*) stage_parent="$PREFIX" ;;
    *) stage_parent="$PWD/$PREFIX" ;;
  esac
  mkdir -p "$stage_parent"
  RUNTIME_STAGE=$(mktemp -d "$stage_parent/.masc-stage.XXXXXX")
  RUNTIME_ARCHIVE="$RUNTIME_STAGE/runtime.tar.gz"
  curl -fL --max-time "$MASC_INSTALL_BINARY_DOWNLOAD_TIMEOUT_S" --retry "$MASC_INSTALL_CURL_RETRIES" \
    -o "$RUNTIME_ARCHIVE" "$RELEASE_BASE_URL/$VERSION/$runtime_asset" || die "could not download bundled runtime"
  [ "$(sha256_file "$RUNTIME_ARCHIVE")" = "$runtime_expected" ] || die "bundled Python checksum differs"
  tar -tzf "$RUNTIME_ARCHIVE" > "$RUNTIME_STAGE/members" || die "invalid runtime archive"
  tar -tvzf "$RUNTIME_ARCHIVE" > "$RUNTIME_STAGE/types" || die "invalid runtime archive types"
  LC_ALL=C awk 'substr($0,1,1) != "-" {exit 1}' "$RUNTIME_STAGE/types" || die "runtime archive contains non-regular members"
  LC_ALL=C awk '
    !/^(lib\/|python\/|licenses\/|runtime-provenance\.json$)/ {exit 1}
    /[^A-Za-z0-9_.+\/-]/ || /(^|\/)\.\.?($|\/)/ || /\/\// {exit 1}
    seen[$0]++ {exit 1}
  ' "$RUNTIME_STAGE/members" || die "unsafe runtime archive paths"
  mkdir "$RUNTIME_STAGE/root"
  tar -xzf "$RUNTIME_ARCHIVE" -C "$RUNTIME_STAGE/root" || die "could not extract bundled runtime"
  [ -x "$RUNTIME_STAGE/root/python/bin/python3" ] || die "bundled Python missing"
  # A function, not an entry of PATH: a server that setup starts keeps its PATH
  # after the stage is gone.
  python3() { "$RUNTIME_STAGE/root/python/bin/python3" "$@"; }
  unset PYTHONHOME PYTHONPATH
  installer_python_ready python3 || die "bundled Python cannot start"
  RUNTIME_ARGS=(--runtime-archive "$RUNTIME_ARCHIVE")
fi
if [ "$DRY_RUN_WITHOUT_PYTHON" -eq 1 ]; then
  case "$PREFIX" in '~') PREFIX="$HOME" ;; '~/'*) PREFIX="$HOME/${PREFIX#\~/}" ;; esac
  case "$BASE_PATH" in '~') BASE_PATH="$HOME" ;; '~/'*) BASE_PATH="$HOME/${BASE_PATH#\~/}" ;; esac
  case "$PREFIX" in /*) ;; *) PREFIX="$PWD/$PREFIX" ;; esac
  case "$BASE_PATH" in /*) ;; *) BASE_PATH="$PWD/$BASE_PATH" ;; esac
else
require python3
PREFIX="$(python3 -I -c 'import os, sys; print(os.path.abspath(os.path.expanduser(sys.argv[1])))' "$PREFIX")"
BASE_PATH="$(python3 -I -c 'import os, sys; print(os.path.abspath(os.path.expanduser(sys.argv[1])))' "$BASE_PATH")"
fi
log "workspace: $BASE_PATH"
log "configuration and data: $BASE_PATH/.masc"

# --- 3. download binary -------------------------------------------------------
URL="$RELEASE_BASE_URL/$VERSION/$ASSET"
DEST="$PREFIX/masc"
TUI_DEST="$PREFIX/masc-tui"
PREFLIGHT_HELPER_DEST="$PREFIX/masc-deployment-preflight-helper"
PREFLIGHT_GATE_DEST="$PREFIX/masc-check-runtime-deployment-preflight"
SSH_BOOTSTRAP_DEST="$PREFIX/masc-exec-ssh-bootstrap"
ADDON_LAUNCHER_DEST="$PREFIX/masc-native-addon-launcher"
BROWSER_ADDON_WORKER_DEST="$PREFIX/masc-browser-addon-worker"
ADDON_WORKER_DEST="$PREFIX/masc-addon-worker"
RESULT_FILTER_DEST="$PREFIX/masc-result-filter"
BROWSER_DEST="$PREFIX/masc-browser"

run_masc_with_install_env() {
  MASC_RUNTIME_EVENTS="${MASC_RUNTIME_EVENTS:-0}" "$@"
}

masc_responds_to_version() {
  local bin="$1"
  run_masc_with_install_env "$bin" --version >/dev/null 2>&1
}

masc_reported_version() {
  local bin="$1"
  run_masc_with_install_env "$bin" --version 2>/dev/null | tail -n1
}

SKIP_DL=0
if [ -e "$DEST" ] || [ -L "$DEST" ]; then
  if [ "$FORCE" -eq 1 ]; then
    warn "$DEST already exists; overwriting because --force is set"
  else
    # Do not execute an unknown file to decide whether it belongs to MASC.
    # Only the requested release's exact bytes qualify for the no-force
    # same-version path. Any other version requires an explicit replacement.
    if [ ! -f "$DEST" ] || [ ! -x "$DEST" ]; then
      warn "$DEST is not an executable file; pass --force to replace it"
      exit 1
    fi
    # A verified same-release installation is an immutable release pointer.
    # A regular file or an arbitrary link would need to be replaced to bind
    # the executable and its runtime, which requires explicit force.
    canonical_prefix=$(cd "$PREFIX" && pwd -P)
    existing_link=$(readlink "$DEST" 2>/dev/null || true)
    case "$existing_link" in
      "$canonical_prefix"/.masc-releases/*/masc)
        release_identity=${existing_link#"$canonical_prefix"/.masc-releases/}
        release_identity=${release_identity%/masc}
        [[ "$release_identity" =~ ^[0-9a-f]{64}$ ]] || {
          warn "$DEST is not a managed release pointer; pass --force to replace it"
          exit 1
        } ;;
      *) warn "$DEST is not a managed release pointer; pass --force to replace it"; exit 1 ;;
    esac
    if ! fetch_release_checksums identity || [ "$CHECKSUMS_AVAILABLE" -ne 1 ]; then
      warn "cannot verify the existing $DEST against $VERSION; pass --force to replace it"
      exit 1
    fi
    expected_existing=$(expected_hash "$ASSET")
    actual_existing=$(sha256_file "$DEST")
    if [ -z "$expected_existing" ] || [ -z "$actual_existing" ] || [ "$actual_existing" != "$expected_existing" ]; then
      warn "$DEST does not match the $VERSION release; pass --force to replace it"
      exit 1
    fi
    log "already at $VERSION ($DEST), verified release checksum; skipping download"
    SKIP_DL=1
  fi
fi

install_release_companion() {
  local asset="$1" dest="$2"
  local url="$RELEASE_BASE_URL/$VERSION/$asset"
  if [ "$SKIP_DL" -eq 1 ] && [ -x "$dest" ]; then
    COMPANION_ARGS+=(--companion "${dest##*/}" "$dest")
    log "release companion already present: $dest"
    return 0
  fi
  log "downloading $url"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would download to $dest"
    return 0
  fi
  mkdir -p "$PREFIX"
  local tmp
  tmp=$(mktemp "$PREFIX/.masc-companion.XXXXXX")
  PARTIAL_FILES+=("$tmp")
  fetch_release_checksums
  curl -fL \
    --max-time "$MASC_INSTALL_BINARY_DOWNLOAD_TIMEOUT_S" \
    --retry "$MASC_INSTALL_CURL_RETRIES" \
    --progress-bar \
    -o "$tmp" \
    "$url" \
    || die "download failed (asset missing for $VERSION?): $asset"
  verify_checksum "$tmp" "$asset"
  chmod +x "$tmp"
  COMPANION_ARGS+=(--companion "${dest##*/}" "$tmp")
  log "staged: $dest"
}

# Stage and verify every companion before publishing any executable.
# The bundle helper journals companions with the main binary for rollback.
#
# A missing asset stops the install rather than skipping the companion. That is
# the same rule the two preflight companions already follow, and it is why the
# README tells you to take the installer and the assets from one tag: an
# installer that quietly delivers less than it was built to deliver is worse
# than one that stops and says which asset was absent.
install_release_companion "$TUI_ASSET" "$TUI_DEST"
install_release_companion "$PREFLIGHT_HELPER_ASSET" "$PREFLIGHT_HELPER_DEST"
install_release_companion "$PREFLIGHT_GATE_ASSET" "$PREFLIGHT_GATE_DEST"
install_release_companion "$SSH_BOOTSTRAP_ASSET" "$SSH_BOOTSTRAP_DEST"
# Every browser route runs in the browser Add-on. The server finds the worker
# on its PATH and the launcher beside masc or on PATH, so both land in the
# prefix with masc. `masc browser-lane-setup` declares the Add-on.
install_release_companion "$ADDON_LAUNCHER_ASSET" "$ADDON_LAUNCHER_DEST"
install_release_companion "$BROWSER_ADDON_WORKER_ASSET" "$BROWSER_ADDON_WORKER_DEST"
# The worker of the host packages masc carries (webhook first). The server
# finds it only beside the real masc, never on PATH, so it lands in the
# release directory with masc.
install_release_companion "$ADDON_WORKER_ASSET" "$ADDON_WORKER_DEST"
# The program keeper_artifact_read's filter runs in, found the same way.
install_release_companion "$RESULT_FILTER_ASSET" "$RESULT_FILTER_DEST"
# masc's own browser, which Node.js runs. `masc browser-lane-setup --mode masc`
# finds it on PATH, and a person signs in with it from a shell.
install_release_companion "$BROWSER_ASSET" "$BROWSER_DEST"

# The guest exec shim. The release ships one static Linux
# binary per guest architecture; the guest is arm64 on an Apple Silicon host
# (Apple's container) and the host's own architecture on Linux. It lands where
# the server's microvm boot mounts it, with the release's own sha256 beside it
# so the boot can refuse a shim the release did not ship. The same rule as the
# companions above: a missing asset stops the install.
guest_shim_asset() {
  case "$PLATFORM_SUFFIX" in
    macos-arm64|linux-arm64) echo "masc-exec-shim-linux-arm64" ;;
    linux-x64) echo "masc-exec-shim-linux-amd64" ;;
    *) die "no guest exec shim asset for platform $PLATFORM_SUFFIX" ;;
  esac
}

install_guest_shim() {
  local asset dest_dir dest sidecar url tmp
  asset="$(guest_shim_asset)"
  dest_dir="$BASE_PATH/.masc/microvm/shim"
  dest="$dest_dir/masc-exec-shim"
  sidecar="$dest_dir/masc-exec-shim.sha256"
  url="$RELEASE_BASE_URL/$VERSION/$asset"
  if [ "$SKIP_DL" -eq 1 ] && [ -x "$dest" ] && [ -f "$sidecar" ]; then
    log "guest exec shim already present: $dest"
    return 0
  fi
  log "downloading $url"
  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would place $dest and $sidecar"
    return 0
  fi
  (umask go-w && mkdir -p "$dest_dir")
  tmp=$(mktemp "$dest_dir/.masc-exec-shim.XXXXXX")
  PARTIAL_FILES+=("$tmp")
  fetch_release_checksums
  curl -fL \
    --max-time "$MASC_INSTALL_BINARY_DOWNLOAD_TIMEOUT_S" \
    --retry "$MASC_INSTALL_CURL_RETRIES" \
    --progress-bar \
    -o "$tmp" \
    "$url" \
    || die "download failed (asset missing for $VERSION?): $asset"
  verify_checksum "$tmp" "$asset"
  chmod 755 "$tmp"
  GUEST_SHIM_STAGED="$tmp"
  log "staged: $dest"
}

# A server refuses a shim that was not built from its own source. The staged
# shim replaces the one in the workspace only after the new server is
# committed, so an install that rolls back leaves the old server its old shim.
publish_guest_shim() {
  [ -n "$GUEST_SHIM_STAGED" ] || return 0
  local asset dest sidecar expected=""
  asset="$(guest_shim_asset)"
  dest="$BASE_PATH/.masc/microvm/shim/masc-exec-shim"
  sidecar="$dest.sha256"
  if [ "$CHECKSUMS_AVAILABLE" -eq 1 ]; then
    expected="$(expected_hash "$asset")"
  fi
  mv "$GUEST_SHIM_STAGED" "$dest" \
    || die "binary/dashboard committed; the guest exec shim could not be placed at $dest; run this installer again with --force"
  if [ -n "$expected" ]; then
    printf '%s  %s\n' "$expected" "$asset" > "$sidecar"
    log "installed: $dest (sha256 sidecar written)"
  else
    rm -f "$sidecar"
    warn "installed: $dest without a sha256 sidecar (release checksums unavailable); the server will run it unverified"
  fi
}

# Fetch and verify both halves before publishing the new runtime. The helper
# installs an immutable release directory and one atomic executable pointer;
# EXIT rolls it back if later seeding/smoke fails.
fetch_bundle_asset() {
  local asset="$1" target="$2"
  fetch_release_checksums
  curl -fL --max-time "$MASC_INSTALL_BINARY_DOWNLOAD_TIMEOUT_S" \
    --retry "$MASC_INSTALL_CURL_RETRIES" --progress-bar \
    -o "$target" "$RELEASE_BASE_URL/$VERSION/$asset" \
    || die "download failed (asset missing for $VERSION?): $asset"
  verify_checksum "$target" "$asset"
}

if [ "$DRY_RUN" -eq 1 ]; then
  log "[dry-run] would install verified binary/dashboard bundle at $PREFIX"
else
  mkdir -p "$PREFIX"
  binary_input="$DEST"
  if [ "$SKIP_DL" -ne 1 ]; then
    binary_input="$(mktemp "$PREFIX/.masc-download.XXXXXX")"
    PARTIAL_FILES+=("$binary_input")
    fetch_bundle_asset "$ASSET" "$binary_input"
  fi
  # Diagnose the executable itself before fetching the dashboard. This also
  # exposes dyld/loader stderr when installing an older release bundle helper.
  if [ "$SKIP_DL" -ne 1 ]; then chmod +x "$binary_input"; fi
  if [ -z "$RUNTIME_ARCHIVE" ] && ! run_masc_with_install_env "$binary_input" build-commit; then
    die "downloaded executable cannot start; see loader stderr above (check OS/CPU and native runtime dependencies)"
  fi
  BUNDLE_HELPER="$RUNTIME_STAGE/bundle.py"
  bundle_archive="$RUNTIME_STAGE/dashboard.tar.gz"
  fetch_bundle_asset "$BUNDLE_HELPER_ASSET" "$BUNDLE_HELPER"
  fetch_bundle_asset "$DASHBOARD_ASSET" "$bundle_archive"
  PUBLICATION_ARGS=()
  if [ "$FORCE" -eq 0 ]; then PUBLICATION_ARGS=(--no-replace); fi
  DASHBOARD_ASSETS_DIR="$(python3 "$BUNDLE_HELPER" install \
    --binary "$binary_input" --archive "$bundle_archive" \
    --prefix "$PREFIX" --binary-asset "$ASSET" ${COMPANION_ARGS[@]+"${COMPANION_ARGS[@]}"} ${RUNTIME_ARGS[@]+"${RUNTIME_ARGS[@]}"} ${PUBLICATION_ARGS[@]+"${PUBLICATION_ARGS[@]}"})" \
    || die "binary/dashboard installation rejected"
  BUNDLE_TRANSACTION_ACTIVE=1
  log "installed verified binary/dashboard: $DEST"
fi

# Check persisted state before init or Skill seeding can touch an existing workspace.
if [ "$DRY_RUN" -eq 0 ] && [ "$SEED_CONFIG" -eq 1 ]; then
  workspace_helper="$RUNTIME_STAGE/setup.py"
  workspace_receipt="$RUNTIME_STAGE/workspace.json"
  fetch_bundle_asset install-runtime-setup.py "$workspace_helper"
  with_terminal_input python3 "$workspace_helper" --binary "$DEST" --base-path "$BASE_PATH" --workspace-check > "$workspace_receipt" \
    || die "workspace check stopped installation; existing workspace data was preserved"
  BASE_PATH=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["base_path"])' "$workspace_receipt")
fi

# The shim lives under the workspace, so it waits for the check above: choosing
# a new workspace there must not leave the shim in the old one.
if [ "$GUEST_SHIM" -eq 1 ]; then
  install_guest_shim
fi

# --- 4. seed minimum config ---------------------------------------------------
# Record existing workspaces even when config is missing or seeding is disabled.
[ ! -d "$BASE_PATH/.masc/config" ] || CONFIG_PREEXISTING=1
if [ "$SEED_CONFIG" -eq 1 ]; then
  CONFIG_DIR="$BASE_PATH/.masc/config"
  RUNTIME_FILE="$CONFIG_DIR/runtime.toml"

  # Package publication waits until the binary/dashboard transaction commits.
  if [ -e "$RUNTIME_FILE" ] && [ "$RESET_CONFIG" -eq 0 ]; then
    CONFIG_PREEXISTING=1
    log "preserving existing config at $CONFIG_DIR; builtin Skills refresh after bundle commit"
  elif [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would seed configs to $CONFIG_DIR from release"
  else
    # The binary carries the whole config/ tree it was built from, so the seed
    # is `masc init` rather than a fetch of the same files from the repo. Three
    # things follow: an offline or mirrored install works, the seed cannot drift
    # from the binary's contract the way a raw fetch at a different tag could,
    # and no checksum is needed for files that arrived inside a verified binary.
    # `init` writes what is missing and leaves the rest; --force overwrites.
    log "seeding configs to $CONFIG_DIR from the binary"
    (umask go-w && mkdir -p "$CONFIG_DIR")
    # --record-default only when a person runs the installer on a terminal:
    # that workspace is theirs, so later commands should find it without being
    # told again. A scripted install (release verification, CI, provisioning)
    # keeps its workspace to itself; one such run left a temp directory as a
    # developer machine's default (measured 2026-09-15).
    init_args=(init --config-only --base-path "$BASE_PATH")
    if is_tty; then init_args+=(--record-default); fi
    [ "$RESET_CONFIG" -eq 1 ] && init_args+=(--force)
    if ! init_output="$("$DEST" "${init_args[@]}" 2>&1)"; then
      die "config seed failed ($DEST ${init_args[*]}): $init_output"
    fi
    log "$init_output"
    [ -e "$RUNTIME_FILE" ] || die "config seed produced no $RUNTIME_FILE"
  fi
fi

case ":$PATH:" in *":$PREFIX:"*) ;; *) PATH="$PREFIX:$PATH"; export PATH; hash -r ;; esac

# --- 4b. models ----------------------------------------------------------------
plan_model_step

# --- 4c. keeper team preset ----------------------------------------------------
# Seeds presets/<preset>/keepers into the config root (verified via
# the release SHA256SUMS, like the config seed). The keepers inherit
# [runtime].default, so no catalog is edited. Runs after config seed so
# runtime.toml exists first.
# Rewrite a seeded keeper's sandbox_profile to the operator's --sandbox choice.
# Only a line that starts with `sandbox_profile` is touched, so a preset's
# commented rationale (`# sandbox_profile = ...`) is left alone, and a file that
# declares no profile (or is not a keeper TOML) is untouched. This overrides the
# preset's own choice on purpose; the caller has asked for it explicitly.
set_keeper_sandbox_profile() {
  local file="$1" profile="$2"
  grep -q '^sandbox_profile[[:space:]]*=' "$file" 2>/dev/null || return 0
  local tmp
  tmp="$(mktemp "${file}.sbtmp.XXXXXX")" || die "could not create temp file for $file"
  PARTIAL_FILES+=("$tmp")
  if sed 's/^sandbox_profile[[:space:]]*=.*/sandbox_profile = "'"$profile"'"/' "$file" > "$tmp" \
    && mv -f "$tmp" "$file"; then
    log "set sandbox_profile = \"$profile\" in $(basename "$file")"
  else
    rm -f "$tmp"
    die "could not set sandbox_profile in $file"
  fi
}

seed_team() {
  local preset="$1"
  local cfg="$BASE_PATH/.masc/config"

  if [ "$DRY_RUN" -eq 1 ]; then
    log "[dry-run] would seed team preset '$preset' into $cfg (presets/$preset/ at $VERSION)"
    [ -n "$WIZARD_SANDBOX" ] \
      && log "[dry-run] would set sandbox_profile = \"$WIZARD_SANDBOX\" on the team's keepers"
    return 0
  fi

  log "seeding keeper team preset '$preset' into $cfg"
  mkdir -p "$cfg"
  local presets_base="${MASC_PRESETS_BASE_URL:-https://raw.githubusercontent.com/$REPO/$VERSION/presets}"
  local manifest_url="$presets_base/$preset/manifest.txt"
  local manifest_tmp="$RUNTIME_STAGE/team-manifest.txt"
  curl -fsSL \
    --max-time "$MASC_INSTALL_CONFIG_FETCH_TIMEOUT_S" \
    --retry "$MASC_INSTALL_CURL_RETRIES" \
    -o "$manifest_tmp" "$manifest_url" \
    || die "team preset '$preset' manifest fetch failed ($manifest_url)"
  verify_checksum "$manifest_tmp" "presets/$preset/manifest.txt"

  local rel dest tmp raw creation_mask
  creation_mask=$(umask)
  while IFS= read -r rel || [ -n "$rel" ]; do
    case "$rel" in ''|'#'*) continue ;; esac
    # Nothing is created from a manifest path before it is known to stay inside
    # the config directory.
    case "$rel" in
      /*|..|../*|*/..|*/../*|*//*) die "team preset '$preset' manifest has an unsafe path: $rel" ;;
      *[!A-Za-z0-9_./-]*) die "team preset '$preset' manifest has an unsafe path: $rel" ;;
    esac
    # A clean string is not a clean destination: an existing symlink under the
    # config directory (keepers -> elsewhere) would carry mkdir, the partial
    # download and the final mv outside it. Refuse any link on the way down.
    local part="" rest="$rel" component
    while [ -n "$rest" ]; do
      component="${rest%%/*}"
      case "$rest" in */*) rest="${rest#*/}" ;; *) rest="" ;; esac
      part="${part:+$part/}$component"
      [ ! -L "$cfg/$part" ] || die "team preset '$preset' path crosses a symlink in $cfg: $part"
    done
    dest="$cfg/$rel"
    if [ -e "$dest" ] && [ "$RESET_CONFIG" -eq 0 ]; then
      log "team file present: $rel, skipping"
      continue
    fi
    raw="$presets_base/$preset/$rel"
    mkdir -p "$(dirname "$dest")"
    tmp=$(mktemp "$(dirname "$dest")/.masc-team.XXXXXX")
    # mktemp starts at 0600; preserve the old curl-created file's 0666/umask
    # mode when the verified preset becomes the final configuration file.
    chmod "$(printf '%03o' "$((0666 & ~creation_mask))")" "$tmp"
    PARTIAL_FILES+=("$tmp")
    curl -fsSL \
      --max-time "$MASC_INSTALL_CONFIG_FETCH_TIMEOUT_S" \
      --retry "$MASC_INSTALL_CURL_RETRIES" \
      -o "$tmp" "$raw" \
      || die "team preset file fetch failed ($raw)"
    verify_checksum "$tmp" "presets/$preset/$rel"
    mv "$tmp" "$dest"
    log "seeded team file: $rel"
    [ -n "$WIZARD_SANDBOX" ] && set_keeper_sandbox_profile "$dest" "$WIZARD_SANDBOX"
  done < "$manifest_tmp"
  rm -f "$manifest_tmp"
  log "team preset '$preset' seeded; its keepers autoboot on next server start"
}

if [ -n "$TEAM" ]; then
  if [ "$SEED_CONFIG" -eq 1 ]; then
    seed_team "$TEAM"
  else
    warn "--team '$TEAM' ignored because config seeding is disabled (--no-seed)"
  fi
fi

# --- 5. smoke check -----------------------------------------------------------
if [ "$DRY_RUN" -eq 0 ]; then
  if masc_responds_to_version "$DEST"; then
    reported=$(masc_reported_version "$DEST")
    [ "$reported" = "${VERSION#v}" ] \
      || warn "binary reports $reported, expected ${VERSION#v}"
  else
    # A prebuilt binary that will not start is almost always a missing system
    # shared library, and the loader says which one — so surface that instead
    # of the generic "no --version". Re-run capturing stderr (the smoke check
    # discarded it), and on Linux list the unresolved libraries by name.
    # [|| true]: the binary exits non-zero (127 on a missing library) and
    # [set -e] would otherwise kill the installer before it could explain why.
    boot_err="$(run_masc_with_install_env "$DEST" --version 2>&1 >/dev/null || true)"
    case "$boot_err" in
      *"shared librar"*)
        printf '%s\n' "$boot_err" >&2
        missing=""
        if command -v ldd >/dev/null 2>&1; then
          missing="$(ldd "$DEST" 2>/dev/null | awk '/not found/{print $1}' | tr '\n' ' ')"
          [ -n "$missing" ] && warn "missing system libraries: $missing"
        fi
        case "$boot_err $missing" in
          *sqlite3*)
            warn "install the SQLite runtime, e.g. on Debian/Ubuntu: sudo apt-get install -y libsqlite3-0" ;;
          *)
            warn "install the matching system library package, then re-run this installer" ;;
        esac
        ;;
    esac
    die "binary did not respond to --version"
  fi
fi

# --- 6. New-terminal PATH integration ----------------------------------------
if [ "$DRY_RUN" -eq 1 ]; then
  case "$SHELL_PATH_MODE" in zsh|bash) configure_shell_path ;; esac
  if [ "$SEED_CONFIG" -eq 1 ] && [ "$PLATFORM_SUFFIX" = macos-arm64 ] && [ "$GUEST_SHIM" -eq 1 ] && [ "$WORKSPACE_POOL" != off ]; then
    log "[dry-run] on supported Macs with Lima, workspace pool $WORKSPACE_POOL may start a persistent Linux VM with 2 CPUs, a 16 GiB disk and the memory set in sandbox.firecracker_worker_memory. Use --workspace-pool off to opt out."
  fi
  printf '\n%s[dry-run] no files written.%s\n\n' "$c_yel" "$c_off"
  exit 0
fi

python3 "$BUNDLE_HELPER" commit --prefix "$PREFIX"
BUNDLE_TRANSACTION_ACTIVE=0
publish_guest_shim
# --- committed builtin Skill refresh ----------------------------------------
# A later package error must not restore an older executable underneath newer
# instructions. The complete previous package remains in its own backup.
# Only standard output is captured: init waits for another Skill installation
# that holds its lock and says so on standard error, which has to reach the
# terminal while it waits rather than after it ends.
if [ "$SEED_CONFIG" -eq 1 ]; then
  if ! init_output="$("$DEST" init --skills-only --base-path "$BASE_PATH")"; then
    die "binary/dashboard committed; builtin Skill refresh failed: $init_output"
  fi
  log "$init_output"
fi
# --- end committed builtin Skill refresh ------------------------------------
configure_shell_path
# --- Lane Add-on packages the workspace declares -----------------------------
# A Lane declaration that names a package this masc carries with
# package = "<name>" reads it from the workspace. The packages the workspace's
# declarations name are written and built for this version. The packages
# masc-addon-worker runs are written whether or not a declaration names them,
# so a module made in the Dashboard finds its folder; the release carries that
# worker. On a Mac mac-apps is declared too when no declaration names it.
# A release carries no DOS or MSX worker, so their packages are left
# out and named. A package that cannot
# be installed, for one when Docker is absent, is reported and the install
# goes on: the server then reports that package as not installed.
if [ "$DRY_RUN" -eq 0 ] && [ "$SEED_CONFIG" -eq 1 ]; then
  "$DEST" carried-addon-setup --declared --base-path "$BASE_PATH" ||
    warn "a carried Add-on package of $BASE_PATH is not installed; the lines above say which, and masc carried-addon-setup --declared --base-path $BASE_PATH tries again"
fi
# Prepare the workspace pool before model setup, which can start the server
# and offer the default sandbox on its first screen.
pool_setup_failed=0
if [ "$SEED_CONFIG" -eq 1 ]; then
  case "${WORKSPACE_POOL:-auto}" in
    auto)
      if [ "${PLATFORM_SUFFIX:-}" = macos-arm64 ] && [ "${GUEST_SHIM:-0}" -eq 1 ]; then
        if command -v limactl >/dev/null 2>&1; then
          if ! "$DEST" setup --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"} --workspace-pool auto; then
            pool_setup_failed=1
          fi
        else
          log "No Lima installation found. To use a Firecracker workspace pool, install Lima 2 and run masc setup --workspace-pool firecracker."
        fi
      fi ;;
    firecracker|off)
      if ! "$DEST" setup --base-path "$BASE_PATH" ${MASC_HTTP_PORT:+--port "$MASC_HTTP_PORT"} --workspace-pool "$WORKSPACE_POOL"; then
        pool_setup_failed=1
      fi ;;
  esac
fi
model_status=0
finish_model_step || model_status=$?
if [ "$pool_setup_failed" -ne 0 ]; then
  warn "MASC is installed. Workspace pool setup is incomplete. Resume just this step without reinstalling:"
  printf '  ' >&2
  print_workspace_command setup --workspace-pool "${WORKSPACE_POOL:-auto}" >&2
  [ "${WORKSPACE_POOL:-auto}" = auto ] || die "The requested workspace pool setup failed."
fi
[ "$model_status" -eq 0 ] || exit "$model_status"
print_install_summary
