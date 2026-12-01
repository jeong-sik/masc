#!/usr/bin/env bash
# Exercise selection and publication of the local server / Dashboard pair.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_DIR="$(mktemp -d)"
trap 'chmod -R u+rwx "$FIXTURE_DIR" 2>/dev/null || true; rm -rf "$FIXTURE_DIR"' EXIT

# shellcheck source=../scripts/lib/install-dashboard-beside-binary.sh
. "$ROOT_DIR/scripts/lib/install-dashboard-beside-binary.sh"

fail() { echo "FAIL: $*" >&2; exit 1; }
old_commit=1111111111111111111111111111111111111111
new_commit=2222222222222222222222222222222222222222
OUT="$FIXTURE_DIR/out"
ERR="$FIXTURE_DIR/err"

make_bundle() {
    mkdir -p "$1/assets"
    printf '%s\n' "$2" >"$1/index.html"
    printf '%s\n' "$2" >"$1/assets/app.js"
    printf '{"schema":"masc.dashboard-build.v1","source_commit":"%s"}\n' "$3" >"$1/.build-identity.json"
    touch -t "$4" "$1/.build-stamp"
}

make_server() {
    printf '#!/usr/bin/env bash\n# MASC_SOURCE_IDENTITY=%s;\nexit 0\n' "$2" >"$1"
    chmod +x "$1"
}

# Stand-in reader for the unit-level transaction. CLI fixtures below exercise
# the production decoder against the same declared identities.
source_identity_of() { sed -n 's/^# MASC_SOURCE_IDENTITY=\(.*\);$/\1/p' "$1"; }

count_backups() {
    find "$1/assets" -maxdepth 1 -type d -name 'dashboard-backup-*' | wc -l | tr -d ' '
}

run_pair() (
    lock_local_install_prefix "$2"
    install_server_and_dashboard "$1" "$2" "$3" "${4:-:}"
)

assert_server() {
    [ "$(source_identity_of "$1/masc")" = "$2/clean" ] || fail "wrong server identity at $1"
}

assert_bundle() {
    [ "$(dashboard_bundle_commit "$1/assets/dashboard")" = "$2" ] ||
        fail "wrong Dashboard identity at $1"
    [ "$(cat "$1/assets/dashboard/index.html")" = "$3" ] || fail "wrong Dashboard bytes at $1"
}

new_binary="$FIXTURE_DIR/new-server"
make_server "$new_binary" "$new_commit/clean"
old_binary="$FIXTURE_DIR/old-server"
make_server "$old_binary" "$old_commit/clean"

# An actually older build can be selected after a newer one was installed.
checkout="$FIXTURE_DIR/selected"
prefix="$FIXTURE_DIR/pair"
make_bundle "$checkout" selected "$new_commit" 202610271229
make_bundle "$prefix/assets/dashboard" previous "$old_commit" 202611071722
cp "$old_binary" "$prefix/masc"
run_pair "$checkout" "$prefix" "$new_binary" >"$OUT" 2>"$ERR"
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected
[ "$(cat "$prefix/assets/dashboard/assets/app.js")" = selected ] || fail "nested file missing"
[ "$(count_backups "$prefix")" = 1 ] || fail "previous Dashboard not backed up"
backup=$(find "$prefix/assets" -maxdepth 1 -type d -name 'dashboard-backup-*')
[ "$(cat "$backup/index.html")" = previous ] || fail "backup has the wrong bytes"
[ -z "$(find "$prefix" -name '*.partial.*')" ] || fail "staging was left behind"

# A matching installed bundle stays in place even when this checkout has not
# built its Dashboard or built a different source in the meantime.
run_pair "$FIXTURE_DIR/absent" "$prefix" "$new_binary" >"$OUT" 2>"$ERR"
make_bundle "$checkout" unrelated "$old_commit" 202612011722
run_pair "$checkout" "$prefix" "$new_binary" >"$OUT" 2>"$ERR"
assert_bundle "$prefix" "$new_commit" selected
[ "$(count_backups "$prefix")" = 1 ] || fail "matching bundle was backed up again"

if run_pair "$FIXTURE_DIR/absent" "$prefix" "$old_binary" >"$OUT" 2>"$ERR"; then
    fail "a missing checkout bundle allowed mismatched installed assets"
fi
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected
grep -q 'no Dashboard bundle matches server source' "$ERR" || fail "missing mismatch diagnostic"

# A malformed or dirty build marker cannot establish a matching pair.
printf '{"schema":"masc.dashboard-build.v1","source_commit":null}\n' >"$checkout/.build-identity.json"
if run_pair "$checkout" "$prefix" "$old_binary" >"$OUT" 2>"$ERR"; then fail "a null marker matched"; fi
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected

make_server "$FIXTURE_DIR/dirty-server" "$old_commit/modified:$new_commit"
make_bundle "$checkout" unrelated "$old_commit" 202612011722
if run_pair "$checkout" "$prefix" "$FIXTURE_DIR/dirty-server" >"$OUT" 2>"$ERR"; then
    fail "clean Dashboard was paired with a modified server at the same Git commit"
fi
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected

# A binary-only install still works if neither side has a bundle.
headless="$FIXTURE_DIR/headless"
run_pair "$FIXTURE_DIR/absent" "$headless" "$old_binary" >"$OUT" 2>"$ERR"
assert_server "$headless" "$old_commit"
[ ! -e "$headless/assets" ] || fail "binary-only installation created an assets root"

# A symlink must never be overwritten or used to select an untrusted prefix.
symlink_prefix="$FIXTURE_DIR/symlink"
mkdir -p "$symlink_prefix"
ln -s "$prefix/assets" "$symlink_prefix/assets"
if run_pair "$checkout" "$symlink_prefix" "$old_binary" >"$OUT" 2>"$ERR"; then fail "symlink prefix assets accepted"; fi
grep -q 'is a symlink' "$ERR" || fail "missing symlink diagnostic"
[ ! -e "$symlink_prefix/masc" ] || fail "server changed on symlink refusal"
assert_bundle "$prefix" "$new_commit" selected

# No copy failure can publish a server or leave a fresh assets root blocking
# the assets a workspace already serves.
missing_prefix="$FIXTURE_DIR/copy-failure"
if (cp() { return 1; }; run_pair "$checkout" "$missing_prefix" "$old_binary") >"$OUT" 2>"$ERR"; then
    fail "copy failure was reported as a successful install"
fi
[ ! -e "$missing_prefix/masc" ] && [ ! -e "$missing_prefix/assets" ] ||
    fail "copy failure changed installed paths"
grep -q 'could not copy the Dashboard' "$ERR" || fail "missing copy diagnostic"

# After the old Dashboard has been moved and the new one installed, a
# failed server rename must put the original pair back.
if (
    dashboard_install_replace() {
        if [ "$2" = "$prefix/masc" ]; then return 1; fi
        python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$1" "$2"
    }
    run_pair "$checkout" "$prefix" "$old_binary"
) >"$OUT" 2>"$ERR"; then
    fail "commit failure was reported as success"
fi
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected
[ "$(count_backups "$prefix")" = 1 ] || fail "rollback left an extra backup"

# A failed first Dashboard publication must also restore an absent prefix
# assets root so the preceding server can still use its workspace assets.
if (
    dashboard_install_replace() {
        if [ "$2" = "$headless/masc" ]; then return 1; fi
        python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$1" "$2"
    }
    run_pair "$checkout" "$headless" "$old_binary"
) >"$OUT" 2>"$ERR"; then
    fail "a failed first Dashboard publication returned success"
fi
assert_server "$headless" "$old_commit"
[ ! -e "$headless/assets" ] || fail "rollback left newly created assets"

# Refused workspace preparation happens before either prepared path is visible.
deny() { return 1; }
if run_pair "$checkout" "$prefix" "$old_binary" deny >"$OUT" 2>"$ERR"; then
    fail "failed workspace preparation installed the pair"
fi
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected

# Terminate the installer shell itself during workspace preparation. The
# transaction must roll back in that shell before any prefix publication.
cancel_prefix="$FIXTURE_DIR/cancel"
ready="$FIXTURE_DIR/ready"
release="$FIXTURE_DIR/release"
rolled_back="$FIXTURE_DIR/rolled-back"
(
    cancel_workspace() {
        case "$1" in
            prepare)
                : >"$ready"
                while [ ! -e "$release" ]; do sleep 0.01; done
                ;;
            rollback) : >"$rolled_back" ;;
        esac
    }
    lock_local_install_prefix "$cancel_prefix"
    install_server_and_dashboard "$checkout" "$cancel_prefix" "$old_binary" cancel_workspace
) >"$OUT" 2>"$ERR" &
installer_pid=$!
for ((attempt=0; attempt<300; attempt++)); do
    if [ -e "$ready" ]; then break; fi
    sleep 0.01
done
[ -e "$ready" ] || { kill "$installer_pid" 2>/dev/null || true; fail "cancel fixture never prepared"; }
kill -TERM "$installer_pid"
: >"$release"
cancel_status=0
wait "$installer_pid" || cancel_status=$?
[ "$cancel_status" = 143 ] && [ -e "$rolled_back" ] || fail "installer did not roll back on TERM"
[ ! -e "$cancel_prefix" ] || fail "TERM left a new prefix or published its assets"

# Run the actual installer on a fixture checkout. Its server carries the same
# embedded declaration as a build while the deployment preflight accepts the
# temporary workspaces and other executable fixtures just return success.
configure_installer() {
    local dir=$1 exe
    mkdir -p "$dir/repo/scripts/lib" "$dir/repo/config" "$dir/repo/_build/default/bin" "$dir/runtime/.masc/logs"
    cp "$ROOT_DIR/scripts/check-runtime-deployment-preflight.sh" "$ROOT_DIR/scripts/install-local-build.sh" "$dir/repo/scripts/"
    cp "$ROOT_DIR/scripts/lib/install-dashboard-beside-binary.sh" "$dir/repo/scripts/lib/"
    for exe in masc_tui masc_native_addon_launcher masc_browser_addon_worker masc_exec_ssh_bootstrap masc_antigravity_path_hook; do
        printf '#!/usr/bin/env bash\nexit 0\n' >"$dir/repo/_build/default/bin/$exe.exe"
        chmod +x "$dir/repo/_build/default/bin/$exe.exe"
    done
    cat >"$dir/repo/_build/default/bin/deployment_preflight_helper.exe" <<'HELPER'
#!/usr/bin/env bash
case "$1" in
    build-commit) echo fixture-commit ;;
    durable-filenames) printf 'snapshot=fixture-snapshot.json\nwal=fixture-wal.jsonl\n' ;;
    resolve-workspace) printf 'workspace=resolved\nroot=%s\nsource=explicit_cli\n' "$3" ;;
    validate-runtime-config) exit 0 ;;
    *) echo "unexpected helper call: $*" >&2; exit 2 ;;
esac
HELPER
    chmod +x "$dir/repo/_build/default/bin/deployment_preflight_helper.exe"
}

run_installer() (
    cd "$1/repo"
    bash scripts/install-local-build.sh --skip-build --prefix "$1/prefix" --base-path "$1/runtime"
)

dir="$FIXTURE_DIR/cli"
configure_installer "$dir"
make_server "$dir/repo/_build/default/bin/main_eio.exe" "$new_commit/clean"
make_bundle "$dir/repo/assets/dashboard" selected "$new_commit" 202610271229
make_bundle "$dir/prefix/assets/dashboard" previous "$old_commit" 202611071722
make_bundle "$dir/runtime/assets/dashboard" workspace "$old_commit" 202611071722
cp "$old_binary" "$dir/prefix/masc"
run_installer "$dir" >"$OUT" 2>"$ERR" || { cat "$ERR" >&2; fail "CLI did not install the selected pair"; }
assert_server "$dir/prefix" "$new_commit"
assert_bundle "$dir/prefix" "$new_commit" selected
[ "$(cat "$dir/runtime/assets/dashboard/index.html")" = workspace ] || fail "workspace bundle changed"

make_server "$dir/repo/_build/default/bin/main_eio.exe" "$old_commit/clean"
if run_installer "$dir" >"$OUT" 2>"$ERR"; then fail "CLI installed a mismatched pair"; fi
assert_server "$dir/prefix" "$new_commit"
assert_bundle "$dir/prefix" "$new_commit" selected

echo "local installer publishes the selected server and matching Dashboard, or preserves the previous pair"
