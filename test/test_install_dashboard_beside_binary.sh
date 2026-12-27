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

make_modified_bundle() {
    mkdir -p "$1/assets"
    printf '%s\n' "$2" >"$1/index.html"
    printf '%s\n' "$2" >"$1/assets/app.js"
    printf '{"schema":"masc.dashboard-build.v1","source_commit":null,"source_identity":"%s"}\n' "$3" >"$1/.build-identity.json"
    touch -t "$4" "$1/.build-stamp"
}

make_server() {
    printf '#!/usr/bin/env bash\n# MASC_SOURCE_IDENTITY=%s;\nexit 0\n' "$2" >"$1"
    chmod +x "$1"
}

# Stand-in reader for the unit-level transaction. CLI fixtures below exercise
# the production decoder against the same declared identities.
source_identity_of() { sed -n 's/^# MASC_SOURCE_IDENTITY=\(.*\);$/\1/p' "$1"; }

# Nothing of a replaced Dashboard stays beside a committed pair: neither a
# kept copy nor a staging directory.
assert_no_leftovers() {
    local left
    left=$(find "$1/assets" -maxdepth 1 \
        \( -name 'dashboard-backup-*' -o -name '.dashboard.previous.*' -o -name '.dashboard.partial.*' \))
    [ -z "$left" ] || fail "a replaced or staged Dashboard was left behind: $left"
}

run_pair() (
    lock_local_install_prefix "$2"
    install_server_and_dashboard "$1" "$2" "$3" "${4:-:}"
)

assert_server_source() {
    [ "$(source_identity_of "$1/masc")" = "$2" ] || fail "wrong server identity at $1"
}

assert_server() {
    assert_server_source "$1" "$2/clean"
}

assert_bundle_source() {
    [ "$(dashboard_bundle_source_identity "$1/assets/dashboard")" = "$2" ] ||
        fail "wrong Dashboard identity at $1"
    [ "$(cat "$1/assets/dashboard/index.html")" = "$3" ] || fail "wrong Dashboard bytes at $1"
}

assert_bundle() {
    assert_bundle_source "$1" "$2/clean" "$3"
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
assert_no_leftovers "$prefix"
[ -z "$(find "$prefix" -name '*.partial.*')" ] || fail "staging was left behind"

# A matching installed bundle stays in place even when this checkout has not
# built its Dashboard or built a different source in the meantime.
run_pair "$FIXTURE_DIR/absent" "$prefix" "$new_binary" >"$OUT" 2>"$ERR"
make_bundle "$checkout" unrelated "$old_commit" 202612011722
run_pair "$checkout" "$prefix" "$new_binary" >"$OUT" 2>"$ERR"
assert_bundle "$prefix" "$new_commit" selected
assert_no_leftovers "$prefix"

# A Dashboard of another source does not keep the server back. Each case
# runs on a copy of the pair, which stays as it is.
copy_pair() {
    rm -rf "$2"
    mkdir -p "$2/assets"
    cp -Rp "$1/assets/dashboard" "$2/assets/"
    cp "$1/masc" "$2/masc"
}

# With no checkout bundle, the installed Dashboard stays beside the new server.
kept="$FIXTURE_DIR/kept"
copy_pair "$prefix" "$kept"
run_pair "$FIXTURE_DIR/absent" "$kept" "$old_binary" >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "a missing checkout bundle kept the server back"; }
assert_server "$kept" "$old_commit"
assert_bundle "$kept" "$new_commit" selected
grep -qF "kept the Dashboard at $kept/assets/dashboard ($new_commit/clean) beside server source $old_commit/clean" "$ERR" ||
    fail "missing kept-Dashboard warning: $(cat "$ERR")"
assert_no_leftovers "$kept"

# A checkout bundle of another source replaces the installed one with a
# warning: a clean Dashboard beside a modified server at the same commit, and
# a modified Dashboard with another change-set digest.
make_server "$FIXTURE_DIR/dirty-server" "$old_commit/modified:$new_commit"
for other in clean modified; do
    if [ "$other" = clean ]; then
        make_bundle "$checkout" other-source "$old_commit" 202612011722
        other_identity="$old_commit/clean"
    else
        rm -rf "$checkout"
        make_modified_bundle "$checkout" other-source "$old_commit/modified:$old_commit" 202612011723
        other_identity="$old_commit/modified:$old_commit"
    fi
    replaced="$FIXTURE_DIR/replaced-$other"
    copy_pair "$prefix" "$replaced"
    run_pair "$checkout" "$replaced" "$FIXTURE_DIR/dirty-server" >"$OUT" 2>"$ERR" ||
        { cat "$ERR" >&2; fail "a $other Dashboard of another source kept the server back"; }
    assert_server_source "$replaced" "$old_commit/modified:$new_commit"
    assert_bundle_source "$replaced" "$other_identity" other-source
    grep -qF "installed the Dashboard built from $other_identity at $replaced/assets/dashboard beside server source $old_commit/modified:$new_commit" "$ERR" ||
        fail "missing other-source warning: $(cat "$ERR")"
    assert_no_leftovers "$replaced"
done
rm -rf "$checkout"
make_bundle "$checkout" unrelated "$old_commit" 202612011722

# A malformed or inconsistent marker gives no build identity, so the
# installed Dashboard stays.
for bad_marker in \
    '{"schema":"masc.dashboard-build.v1","source_commit":null}' \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":\"$old_commit\",\"source_identity\":\"$old_commit/modified:$new_commit\"}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":\"$old_commit\",\"source_identity\":\"$new_commit/clean\"}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":null,\"source_identity\":\"$old_commit/clean\"}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":\"$old_commit\",\"source_identity\":null}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":null,\"source_identity\":null}"; do
    printf '%s\n' "$bad_marker" >"$checkout/.build-identity.json"
    for server in "$FIXTURE_DIR/dirty-server" "$old_binary"; do
        marked="$FIXTURE_DIR/marked"
        copy_pair "$prefix" "$marked"
        run_pair "$checkout" "$marked" "$server" >"$OUT" 2>"$ERR" ||
            { cat "$ERR" >&2; fail "an inconsistent marker kept the server back: $bad_marker"; }
        assert_server_source "$marked" "$(source_identity_of "$server")"
        assert_bundle "$marked" "$new_commit" selected
        grep -q 'no Dashboard with a readable build identity to install; kept the Dashboard' "$ERR" ||
            fail "inconsistent marker accepted: $bad_marker"
        assert_no_leftovers "$marked"
    done
done
# With no Dashboard installed either, the server goes in alone.
bare="$FIXTURE_DIR/bare"
run_pair "$checkout" "$bare" "$old_binary" >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "an unreadable checkout bundle kept a first server back"; }
assert_server "$bare" "$old_commit"
[ ! -e "$bare/assets" ] || fail "an unreadable checkout bundle created an assets root"
grep -q 'installed the server without a prefix bundle' "$ERR" || fail "missing bare-server warning: $(cat "$ERR")"
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected

# A modified server and modified Dashboard built from the exact same checkout
# state install together and leave nothing of the bundle they replace.
modified_prefix="$FIXTURE_DIR/modified-pair"
make_bundle "$modified_prefix/assets/dashboard" before-edit "$new_commit" 202611071722
cp "$new_binary" "$modified_prefix/masc"
make_modified_bundle "$checkout" dirty-ui "$old_commit/modified:$new_commit" 202612011724
run_pair "$checkout" "$modified_prefix" "$FIXTURE_DIR/dirty-server" >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "matching modified pair did not install"; }
assert_server_source "$modified_prefix" "$old_commit/modified:$new_commit"
assert_bundle_source "$modified_prefix" "$old_commit/modified:$new_commit" dirty-ui
assert_no_leftovers "$modified_prefix"
# Restore clean checkout fixture for the rollback/symlink cases below.
make_bundle "$checkout" unrelated "$old_commit" 202612011722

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

# No copy failure can publish a server or leave a new assets root in the
# prefix.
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
assert_no_leftovers "$prefix"

# A TERM that arrives after the new Dashboard is published and before the
# server is renamed reaches the same rollback as a failed rename.
signal_status=0
(
    dashboard_install_replace() {
        if [ "$2" = "$prefix/masc" ]; then kill -TERM "$(sh -c 'echo "$PPID"')"; fi
        python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$1" "$2"
    }
    lock_local_install_prefix "$prefix"
    install_server_and_dashboard "$checkout" "$prefix" "$old_binary" :
) >"$OUT" 2>"$ERR" || signal_status=$?
[ "$signal_status" = 143 ] || fail "TERM before the server rename exited $signal_status, not 143"
assert_server "$prefix" "$new_commit"
assert_bundle "$prefix" "$new_commit" selected
assert_no_leftovers "$prefix"

# A failed first Dashboard publication must also remove the assets root it
# created, so the prefix is as it was.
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
# The rollback callback refused as well. Cleanup still removes what it staged.
assert_no_leftovers "$prefix"
[ -z "$(find "$prefix" -maxdepth 1 -name '.masc.partial.*')" ] ||
    fail "staged server was left behind after a refusing workspace callback"
grep -q 'workspace rollback failed' "$ERR" || fail "missing rollback diagnostic"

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
    cp "$ROOT_DIR/scripts/check-runtime-deployment-preflight.sh" "$ROOT_DIR/scripts/install-local-build.sh" "$ROOT_DIR/scripts/release-companions.json" "$dir/repo/scripts/"
    cp "$ROOT_DIR/scripts/lib/install-dashboard-beside-binary.sh" "$dir/repo/scripts/lib/"
    for exe in masc_tui masc_native_addon_launcher masc_browser_addon_worker masc_addon_worker masc_exec_ssh_bootstrap; do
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
assert_no_leftovers "$dir/prefix"
[ "$(cat "$dir/runtime/assets/dashboard/index.html")" = workspace ] || fail "workspace bundle changed"

make_server "$dir/repo/_build/default/bin/main_eio.exe" "$old_commit/clean"
run_installer "$dir" >"$OUT" 2>"$ERR" || { cat "$ERR" >&2; fail "CLI kept a server of another source back"; }
assert_server "$dir/prefix" "$old_commit"
assert_bundle "$dir/prefix" "$new_commit" selected
grep -qF "installed the Dashboard built from $new_commit/clean at $dir/prefix/assets/dashboard beside server source $old_commit/clean" "$ERR" ||
    fail "CLI did not warn of the other source: $(cat "$ERR")"

# The caller's workspace is one literal argument, including quotes and dollar signs.
dir="$FIXTURE_DIR/make-workspace"
mkdir -p "$dir/scripts"
cat >"$dir/dune" <<'CAPTURE'
#!/bin/sh
while [ "$#" -gt 0 ] && [ "$1" != "--base-path" ]; do shift; done
[ "$#" -eq 2 ] && [ "$2" = "$EXPECTED_WORKSPACE" ]
CAPTURE
chmod +x "$dir/dune"
cp "$dir/dune" "$dir/scripts/install-local-build.sh"
workspace="$dir/Artist's \"Studio A\" \$5"
for target in run install; do
    (cd "$dir" && PATH="$dir:$PATH" EXPECTED_WORKSPACE="$workspace" \
        make -s -f "$ROOT_DIR/mk/build.mk" "$target" BASE_PATH="$workspace") ||
        fail "make $target changed the workspace path"
done

# Use the real Make target, probe-commit.sh, builder, and installer for a Git
# checkout. The tool stand-ins only provide the outputs of Dune and Vite.
dir="$FIXTURE_DIR/source-workflow"
configure_installer "$dir"
repo="$dir/repo"
mkdir -p "$repo/dashboard" "$repo/mk" "$repo/lib/build_commit" "$dir/tools"
cp "$ROOT_DIR/lib/build_commit/probe-commit.sh" "$repo/lib/build_commit/"
cp "$ROOT_DIR/scripts/build-dashboard-if-needed.sh" "$repo/scripts/"
cp "$ROOT_DIR/mk/build.mk" "$repo/mk/"
cp -R "$repo/_build/default/bin" "$dir/build-outputs"
export MASC_TEST_BUILD_OUTPUTS="$dir/build-outputs"
export MASC_TEST_DASHBOARD_BUILDS="$dir/dashboard-builds"
printf '%s\n' '/_build/' '/assets/' '/.worktrees/' '/dashboard/node_modules/' >"$repo/.gitignore"
printf '%s\n' '{"scripts":{"build":"vite build"}}' >"$repo/dashboard/package.json"
cat >"$repo/scripts/dune-local.sh" <<'DUNE'
#!/usr/bin/env bash
set -euo pipefail
bin="${DUNE_BUILD_DIR:-_build}/default/bin"
mkdir -p "$bin"
cp "$MASC_TEST_BUILD_OUTPUTS"/*.exe "$bin/"
commit=""
state=""
while IFS= read -r line; do
  case "$line" in
    MASC_BUILD_COMMIT=*) commit=${line#MASC_BUILD_COMMIT=} ;;
    MASC_BUILD_SOURCE_STATE=*) state=${line#MASC_BUILD_SOURCE_STATE=} ;;
  esac
done < <(sh lib/build_commit/probe-commit.sh --print-env)
printf '#!/usr/bin/env bash\n# MASC_SOURCE_IDENTITY=%s/%s;\nexit 0\n' \
  "$commit" "$state" >"$bin/main_eio.exe"
chmod +x "$bin/main_eio.exe"
if [ -n "${MASC_TEST_MUTATE_AFTER_BUILD:-}" ]; then
  printf 'concurrent-edit\n' >>"$MASC_TEST_MUTATE_AFTER_BUILD"
fi
DUNE
cat >"$dir/tools/pnpm" <<'PNPM'
#!/usr/bin/env bash
set -euo pipefail
[ "${MASC_TEST_FORBID_DASHBOARD_BUILD:-0}" != 1 ] || exit 1
case "$1" in
  install) mkdir -p node_modules ;;
  run)
    [ "$2" = build ]
    commit=""
    state=""
    while IFS= read -r line; do
      case "$line" in
        MASC_BUILD_COMMIT=*) commit=${line#MASC_BUILD_COMMIT=} ;;
        MASC_BUILD_SOURCE_STATE=*) state=${line#MASC_BUILD_SOURCE_STATE=} ;;
      esac
    done < <(cd .. && sh lib/build_commit/probe-commit.sh --print-env)
    identity="$commit/$state"
    out=../assets/dashboard
    mkdir -p "$out"
    printf '%s\n' "$identity" >"$out/index.html"
    if [ "$state" = clean ]; then
      printf '{"schema":"masc.dashboard-build.v1","source_commit":"%s","source_identity":"%s"}\n' \
        "$commit" "$identity" >"$out/.build-identity.json"
    else
      printf '{"schema":"masc.dashboard-build.v1","source_commit":null,"source_identity":"%s"}\n' \
        "$identity" >"$out/.build-identity.json"
    fi
    printf '%s\n' "$identity" >>"$MASC_TEST_DASHBOARD_BUILDS"
    ;;
  *) exit 2 ;;
esac
PNPM
chmod +x "$repo/scripts/dune-local.sh" "$dir/tools/pnpm"
git init -q -b fixture "$repo"
git -C "$repo" config core.hooksPath "$dir/no-hooks"
git -C "$repo" config user.name fixture
git -C "$repo" config user.email fixture@example.invalid
commit_fixture() {
    printf '%s\n' "$1" >"$repo/core.ml"
    git -C "$repo" add -- .gitignore core.ml lib scripts mk dashboard
    git -C "$repo" commit -qm "$1"
    git -C "$repo" rev-parse HEAD
}
export PATH="$dir/tools:$PATH"
# The top-level Makefile exports this path before calling mk/build.mk.
export DUNE_BUILD_DIR="$repo/_build"
first=$(commit_fixture first)
(cd "$repo" && make -f mk/build.mk build) >"$OUT" 2>"$ERR" || { cat "$ERR" >&2; fail "first make build failed"; }
run_installer "$dir" >"$OUT" 2>"$ERR" || { cat "$ERR" >&2; fail "first install failed"; }
assert_server "$dir/prefix" "$first"
assert_bundle "$dir/prefix" "$first" "$first/clean"
assert_no_leftovers "$dir/prefix"

second=$(commit_fixture second)
(cd "$repo" && make -f mk/build.mk build) >"$OUT" 2>"$ERR" || { cat "$ERR" >&2; fail "second make build failed"; }
run_installer "$dir" >"$OUT" 2>"$ERR" || { cat "$ERR" >&2; fail "server-only source change did not install"; }
assert_server "$dir/prefix" "$second"
assert_bundle "$dir/prefix" "$second" "$second/clean"
assert_no_leftovers "$dir/prefix"
(cd "$repo" && make -f mk/build.mk build) >"$OUT" 2>"$ERR" || fail "unchanged make build failed"
[ "$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')" = 2 ] ||
    fail "unchanged clean build rebuilt the Dashboard"

third=$(commit_fixture third)
(cd "$repo" && bash scripts/install-local-build.sh --from "$third" \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "selected worktree did not build and install its Dashboard"; }
assert_server "$dir/prefix" "$third"
assert_bundle "$dir/prefix" "$third" "$third/clean"
assert_no_leftovers "$dir/prefix"
[ "$(dashboard_bundle_source_identity "$repo/.worktrees/deploy/assets/dashboard" checkout)" = "$third/clean" ] ||
    fail "the deploy worktree did not build its own Dashboard"

# A prefix with the right Dashboard can reinstall offline even if this
# deploy worktree no longer holds the generated bundle.
mv "$repo/.worktrees/deploy/assets/dashboard" "$dir/removed-deploy-dashboard"
(cd "$repo" && MASC_TEST_FORBID_DASHBOARD_BUILD=1 bash scripts/install-local-build.sh --from "$third" \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "matching prefix bundle did not reinstall offline"; }
assert_server "$dir/prefix" "$third"
assert_bundle "$dir/prefix" "$third" "$third/clean"
assert_no_leftovers "$dir/prefix"

# The deploy worktree still holds the third server and the primary checkout
# holds the second. make install must replace the former and leave the latter.
git -C "$repo" branch -m main
fourth=$(commit_fixture fourth)
(cd "$repo" && make -f mk/build.mk install PREFIX="$dir/prefix" BASE_PATH="$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "make install from clean main failed"; }
assert_server "$dir/prefix" "$fourth"
assert_bundle "$dir/prefix" "$fourth" "$fourth/clean"
[ "$(source_identity_of "$repo/_build/default/bin/main_eio.exe")" = "$second/clean" ] ||
    fail "the deploy build overwrote the primary checkout's binary"

# A modified local checkout (tracked edit + untracked file) builds and installs
# its matching server and Dashboard pair, and skips redundant rebuilds while
# the working tree is unchanged.
printf 'local wip edit\n' >>"$repo/core.ml"
printf 'untracked note\n' >"$repo/notes.tmp"
modified_one=$(dashboard_checkout_source_identity "$repo")
case "$modified_one" in
  "$fourth/modified:"*) ;;
  *) fail "expected modified source identity for dirty checkout, got: $modified_one" ;;
esac
(cd "$repo" && bash scripts/install-local-build.sh \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "modified checkout did not build and install its matching pair"; }
assert_server_source "$dir/prefix" "$modified_one"
assert_bundle_source "$dir/prefix" "$modified_one" "$modified_one"
assert_no_leftovers "$dir/prefix"
builds_after_modified_one=$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')
(cd "$repo" && make -f mk/build.mk build) >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "unchanged modified make build failed"; }
[ "$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')" = "$builds_after_modified_one" ] ||
    fail "unchanged modified checkout rebuilt the Dashboard"
(cd "$repo" && MASC_TEST_FORBID_DASHBOARD_BUILD=1 bash scripts/install-local-build.sh \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "matching modified prefix bundle did not reinstall offline"; }

# A further local edit produces a new modified identity and replaces the pair.
printf 'second local edit\n' >>"$repo/core.ml"
modified_two=$(dashboard_checkout_source_identity "$repo")
[ "$modified_two" != "$modified_one" ] || fail "second edit did not change modified identity"
(cd "$repo" && bash scripts/install-local-build.sh \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "updated modified checkout did not install"; }
assert_server_source "$dir/prefix" "$modified_two"
assert_bundle_source "$dir/prefix" "$modified_two" "$modified_two"
assert_no_leftovers "$dir/prefix"

# If another session changes the checkout during the OCaml build, the server
# is still installed, beside a Dashboard built from the checkout as it is now,
# with warnings.
printf 'third local edit before build\n' >>"$repo/core.ml"
built_state=$(dashboard_checkout_source_identity "$repo")
builds_before_race=$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')
(cd "$repo" && MASC_TEST_MUTATE_AFTER_BUILD="$repo/core.ml" bash scripts/install-local-build.sh \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "a checkout changed during the build kept the server back"; }
moved_state=$(dashboard_checkout_source_identity "$repo")
[ "$moved_state" != "$built_state" ] || fail "the fixture did not change the checkout during the build"
grep -q 'checkout source changed during build' "$ERR" ||
    fail "missing concurrent-edit warning: $(cat "$ERR")"
grep -qF "installed the Dashboard built from $moved_state at $dir/prefix/assets/dashboard beside server source $built_state" "$ERR" ||
    fail "missing other-source warning: $(cat "$ERR")"
[ "$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')" = "$((builds_before_race + 1))" ] ||
    fail "the changed checkout did not build its Dashboard once"
assert_server_source "$dir/prefix" "$built_state"
assert_bundle_source "$dir/prefix" "$moved_state" "$moved_state"
assert_no_leftovers "$dir/prefix"

# A Dashboard build that fails in the changed checkout is a warning too: the
# server goes in beside the Dashboard already in the prefix.
printf 'fourth local edit before build\n' >>"$repo/core.ml"
failed_build_state=$(dashboard_checkout_source_identity "$repo")
(cd "$repo" && MASC_TEST_MUTATE_AFTER_BUILD="$repo/core.ml" MASC_TEST_FORBID_DASHBOARD_BUILD=1 \
    bash scripts/install-local-build.sh --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR" ||
    { cat "$ERR" >&2; fail "a failed Dashboard build kept the server back"; }
grep -q 'the Dashboard build failed' "$ERR" || fail "missing failed-build warning: $(cat "$ERR")"
grep -qF "kept the Dashboard at $dir/prefix/assets/dashboard ($moved_state) beside server source $failed_build_state" "$ERR" ||
    fail "missing kept-Dashboard warning: $(cat "$ERR")"
assert_server_source "$dir/prefix" "$failed_build_state"
assert_bundle_source "$dir/prefix" "$moved_state" "$moved_state"
assert_no_leftovers "$dir/prefix"

# A guest exec shim must be rebuilt from the server's own source, which a
# changed checkout no longer is, and the server refuses any other. That stops
# the install before the Dashboard is built, with the prefix unchanged.
shim_dir="$dir/runtime/.masc/microvm/shim"
mkdir -p "$shim_dir"
printf '# MASC_SOURCE_IDENTITY=%s;\n' "$old_commit/clean" >"$shim_dir/masc-exec-shim"
printf 'fifth local edit before build\n' >>"$repo/core.ml"
builds_before_shim=$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')
if (cd "$repo" && MASC_TEST_MUTATE_AFTER_BUILD="$repo/core.ml" bash scripts/install-local-build.sh \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR"; then
    fail "a shim that cannot be rebuilt from the changed checkout was let through"
fi
grep -q 'so a shim built from it would be refused too' "$ERR" || fail "missing shim refusal: $(cat "$ERR")"
[ "$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')" = "$builds_before_shim" ] ||
    fail "the Dashboard was built for an install the shim stops"
assert_server_source "$dir/prefix" "$failed_build_state"
assert_bundle_source "$dir/prefix" "$moved_state" "$moved_state"

echo "local installer publishes the selected server with a Dashboard, warning when their sources differ"
