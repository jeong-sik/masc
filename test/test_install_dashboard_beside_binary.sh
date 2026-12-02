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

# A modified Dashboard with a different change-set digest or inconsistent
# clean/modified fields must also be refused.
make_modified_bundle "$checkout" other-edit "$old_commit/modified:$old_commit" 202612011723
if run_pair "$checkout" "$prefix" "$FIXTURE_DIR/dirty-server" >"$OUT" 2>"$ERR"; then
    fail "modified Dashboard with a different digest was paired with a modified server"
fi
for bad_marker in \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":\"$old_commit\",\"source_identity\":\"$old_commit/modified:$new_commit\"}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":\"$old_commit\",\"source_identity\":\"$new_commit/clean\"}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":null,\"source_identity\":\"$old_commit/clean\"}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":\"$old_commit\",\"source_identity\":null}" \
    "{\"schema\":\"masc.dashboard-build.v1\",\"source_commit\":null,\"source_identity\":null}"; do
    printf '%s\n' "$bad_marker" >"$checkout/.build-identity.json"
    if run_pair "$checkout" "$prefix" "$FIXTURE_DIR/dirty-server" >"$OUT" 2>"$ERR"; then
        fail "inconsistent marker accepted: $bad_marker"
    fi
    if run_pair "$checkout" "$prefix" "$old_binary" >"$OUT" 2>"$ERR"; then
        fail "inconsistent marker accepted for clean server: $bad_marker"
    fi
done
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
assert_no_leftovers "$dir/prefix"
[ "$(cat "$dir/runtime/assets/dashboard/index.html")" = workspace ] || fail "workspace bundle changed"

make_server "$dir/repo/_build/default/bin/main_eio.exe" "$old_commit/clean"
if run_installer "$dir" >"$OUT" 2>"$ERR"; then fail "CLI installed a mismatched pair"; fi
assert_server "$dir/prefix" "$new_commit"
assert_bundle "$dir/prefix" "$new_commit" selected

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
mkdir -p _build/default/bin
cp "$MASC_TEST_BUILD_OUTPUTS"/*.exe _build/default/bin/
commit=""
state=""
while IFS= read -r line; do
  case "$line" in
    MASC_BUILD_COMMIT=*) commit=${line#MASC_BUILD_COMMIT=} ;;
    MASC_BUILD_SOURCE_STATE=*) state=${line#MASC_BUILD_SOURCE_STATE=} ;;
  esac
done < <(sh lib/build_commit/probe-commit.sh --print-env)
printf '#!/usr/bin/env bash\n# MASC_SOURCE_IDENTITY=%s/%s;\nexit 0\n' \
  "$commit" "$state" >_build/default/bin/main_eio.exe
chmod +x _build/default/bin/main_eio.exe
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
    mkdir -p "$out/accounts"
    printf '%s\n' "$identity" >"$out/index.html"
    printf '%s\n' "$identity" >"$out/accounts/index.html"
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

# A modified local checkout (tracked edit + untracked file) builds and installs
# its matching server and Dashboard pair, and skips redundant rebuilds while
# the working tree is unchanged.
printf 'local wip edit\n' >>"$repo/core.ml"
printf 'untracked note\n' >"$repo/notes.tmp"
modified_one=$(dashboard_checkout_source_identity "$repo")
case "$modified_one" in
  "$third/modified:"*) ;;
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

# If another session mutates the checkout during the OCaml build of a new
# state, the installer skips a pointless Dashboard rebuild and refuses without
# altering the prefix.
printf 'third local edit before build\n' >>"$repo/core.ml"
builds_before_race=$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')
if (cd "$repo" && MASC_TEST_MUTATE_AFTER_BUILD="$repo/core.ml" bash scripts/install-local-build.sh \
    --prefix "$dir/prefix" --base-path "$dir/runtime") >"$OUT" 2>"$ERR"; then
    fail "concurrent edit during build should have refused mismatched pair"
fi
grep -q 'checkout source changed during build' "$ERR" ||
    fail "missing concurrent-edit diagnostic: $(cat "$ERR")"
[ "$(wc -l <"$MASC_TEST_DASHBOARD_BUILDS" | tr -d ' ')" = "$builds_before_race" ] ||
    fail "concurrent edit during build still triggered a Dashboard rebuild"
assert_server_source "$dir/prefix" "$modified_two"
assert_bundle_source "$dir/prefix" "$modified_two" "$modified_two"
assert_no_leftovers "$dir/prefix"

echo "local installer publishes the selected server and matching Dashboard, or preserves the previous pair"
