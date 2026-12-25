#!/usr/bin/env bash
# Verify a release-shaped binary handles --help without a workspace and boots
# cleanly to the listening state.
#
# Usage:
#   scripts/release-binary-smoke.sh [PATH_TO_BINARY]
#
# Default binary path: _build/default/bin/main_eio.exe
#
# Env:
#   SMOKE_PORT (default 18935), BOOT_WAIT_SEC (default 5),
#   SMOKE_BOOT_LOG_OUT (default unset): when set, a failing run copies the
#   full boot.log there before exiting.
#
# Exit codes:
#   0  smoke OK
#   2  binary printed FATAL during boot
#   3  binary did not reach `MASC MCP Server listening` within timeout
#   5  argument / setup error
#   6  --help resolved a workspace before parsing argv

set -euo pipefail

readonly EXIT_FATAL=2
readonly EXIT_TIMEOUT=3
readonly EXIT_SETUP=5
readonly EXIT_ARGV=6

BINARY="${1:-_build/default/bin/main_eio.exe}"
PORT="${SMOKE_PORT:-18935}"
BOOT_WAIT_SEC="${BOOT_WAIT_SEC:-5}"

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

[ -x "$BINARY" ] || { echo "smoke: binary not executable: $BINARY" >&2; exit "$EXIT_SETUP"; }
[ -f config/runtime.toml ] || { echo "smoke: config/runtime.toml missing" >&2; exit "$EXIT_SETUP"; }

tmp=$(mktemp -d -t masc-smoke.XXXXXX)
trap 'rm -rf "$tmp"; [ -n "${PID:-}" ] && kill "$PID" 2>/dev/null || true' EXIT

mkdir -p "$tmp/.masc/config"
cp config/runtime.toml "$tmp/.masc/config/runtime.toml"

# --- --help must not need a workspace -----------------------------------------
# Cmdliner builds every term before it reads argv, so a term default that
# resolves the workspace root runs on every invocation — --help included.
# masc#27347: the binary logged another base path than the one a command had
# chosen with the flag, and with no workspace to find it exited 1 before the
# flag was ever parsed. Both entry points now accept --base-path as an option
# and look for a workspace only when it is absent.
argv_help="$tmp/argv-help.txt"
argv_status=0
MASC_OTEL_ENABLED=0 TERM=dumb \
  "$BINARY" --help=plain >"$argv_help" 2>&1 || argv_status=$?
if [ "$argv_status" -ne 0 ]; then
  echo "smoke: --help exited $argv_status" >&2
  tail -5 "$argv_help" >&2
  exit "$EXIT_ARGV"
fi
if grep -q 'MASC base:' "$argv_help"; then
  echo "smoke: --help resolved a workspace root before parsing argv" >&2
  grep 'MASC base:' "$argv_help" >&2
  exit "$EXIT_ARGV"
fi
echo "smoke: --help needs no workspace OK"

log="$tmp/boot.log"
echo "smoke: booting $BINARY on :$PORT under $tmp"
# Release smoke validates boot/listening; CI has no OTLP collector.
MASC_OTEL_ENABLED=0 \
  "$BINARY" --base-path "$tmp" --port "$PORT" >"$log" 2>&1 &
PID=$!

# On failure the EXIT trap removes $tmp with the full boot log inside. When
# SMOKE_BOOT_LOG_OUT names a path, keep a copy there so a slow-boot timeout
# (or FATAL) can be told apart from a boot regression after the fact.
preserve_boot_log() {
  if [ -n "${SMOKE_BOOT_LOG_OUT:-}" ]; then
    if cp "$log" "$SMOKE_BOOT_LOG_OUT" 2>/dev/null; then
      echo "smoke: full boot log preserved at $SMOKE_BOOT_LOG_OUT" >&2
    else
      echo "smoke: cannot preserve boot log at $SMOKE_BOOT_LOG_OUT" >&2
    fi
  fi
}

# Poll for either a FATAL line or the listening line. Bound by BOOT_WAIT_SEC.
deadline=$(( $(date +%s) + BOOT_WAIT_SEC ))
state=pending
while [ "$(date +%s)" -lt "$deadline" ]; do
  if grep -q '\[FATAL\]\|Fatal ' "$log"; then state=fatal; break; fi
  if grep -q 'MASC MCP Server listening' "$log"; then state=listening; break; fi
  sleep 0.2
done
# Take the boot process down, but first record how it was doing: a boot that
# never reached the listening line has two very different causes — the
# process still working (slow boot) or already dead (crash) — and only the
# process state and the wait status tell them apart. v0.35.21's linux-x64
# publish timed out with the log frozen after "[ServerBootstrap] resolved"
# and no FATAL line, and the only proof the process was still alive came
# from its SIGTERM shutdown log, which this script discards on every
# success. Report both before the log tail, so the verdict sits next to the
# timeout line instead of hiding under thirty log lines.
kill -0 "$PID" 2>/dev/null && boot_alive=1 || boot_alive=0
kill "$PID" 2>/dev/null || true
boot_status=0
wait "$PID" 2>/dev/null || boot_status=$?
PID=""

case "$state" in
  fatal)
    echo "smoke: FATAL during boot:" >&2
    grep -B2 -A2 -E 'FATAL|Fatal ' "$log" >&2 || true
    preserve_boot_log
    exit "$EXIT_FATAL"
    ;;
  pending)
    echo "smoke: did not reach listening within ${BOOT_WAIT_SEC}s" >&2
    if [ "$boot_alive" -eq 1 ]; then
      echo "smoke: boot process still alive at timeout — slow boot, not a crash" >&2
    else
      echo "smoke: boot process exited on its own before the deadline (exit status $boot_status) — crash, not a slow boot" >&2
    fi
    preserve_boot_log
    tail -30 "$log" >&2
    exit "$EXIT_TIMEOUT"
    ;;
  listening) echo "smoke: boot OK" ;;
esac

echo "smoke: release binary contract upheld"
