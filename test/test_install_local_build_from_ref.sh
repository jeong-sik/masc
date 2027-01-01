#!/usr/bin/env bash
# Check explicit --from installs with a stand-in installer, then run the
# real installer through its build step while the main checkout advances.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURE_DIR="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() { rm -rf "$FIXTURE_DIR"; }
trap cleanup EXIT
export TMPDIR="$FIXTURE_DIR/tmp"
mkdir -p "$TMPDIR"

fail() { echo "FAIL: $*" >&2; exit 1; }

REPO="$FIXTURE_DIR/repo"
DEPLOY="$REPO/.worktrees/deploy"
# The fixture's commits are not the operator's, so their hooks do not judge them.
git init -q -b fixture "$REPO"
mkdir -p "$FIXTURE_DIR/no-hooks" "$REPO/.git/info"
git -C "$REPO" config core.hooksPath "$FIXTURE_DIR/no-hooks"
git -C "$REPO" config user.email fixture@example.invalid
git -C "$REPO" config user.name fixture
printf '.worktrees/\n' >"$REPO/.gitignore"
mkdir -p "$REPO/scripts"

commit_stub() {
    cat >"$REPO/scripts/install-local-build.sh" <<'STUB'
#!/usr/bin/env bash
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
if [ -n "${EXPECT_IMAGE_POLICY:-}" ]; then
    [ "${MASC_DEPLOY_DOCUMENT_IMAGE:-}" = "$EXPECT_IMAGE_POLICY" ] || exit 29
fi
echo "stub repo=$here head=$(git -C "$here" rev-parse HEAD) held=${MASC_DUNE_LOCK_HELD:-0} args=$*"
STUB
    echo "$1" >"$REPO/marker"
    git -C "$REPO" add .gitignore marker scripts/install-local-build.sh
    git -C "$REPO" commit -q -m "$1"
    git -C "$REPO" rev-parse HEAD
}

A=$(commit_stub first)
B=$(commit_stub second)
cp "$ROOT_DIR/scripts/install-local-build.sh" "$REPO/scripts/install-local-build.sh"
cp "$ROOT_DIR/scripts/release-companions.json" "$REPO/scripts/release-companions.json"

run() { bash "$REPO/scripts/install-local-build.sh" "$@" 2>&1; }

# A first --from creates the deploy worktree, detached at the commit, and the
# commit's own script runs the install under the inherited lock without --from.
out=$(run --from "$A" --prefix "$FIXTURE_DIR/prefix") || fail "--from $A exited non-zero: $out"
grep -qF "stub repo=$DEPLOY head=$A held=1 args=--prefix $FIXTURE_DIR/prefix" <<<"$out" ||
    fail "the deploy worktree's script did not run commit $A: $out"
[ "$(git -C "$DEPLOY" rev-parse --abbrev-ref HEAD)" = HEAD ] || fail "the deploy worktree is on a branch"
# The lock taken is the deploy worktree's, the one its own install and
# dune-local.sh take, not the lock of the checkout --from was run from.
deploy_lock="$TMPDIR/masc-dune-${UID:-$(id -u)}-$(printf '%s' "$DEPLOY" | cksum | awk '{print $1}').lock"
[ -e "$deploy_lock" ] || fail "--from did not take the deploy worktree's lock $deploy_lock"

# A later --from moves the same worktree; the build output it holds stays.
mkdir -p "$DEPLOY/_build" && touch "$DEPLOY/_build/kept"
printf '_build/\n' >>"$REPO/.git/info/exclude"
out=$(run --from "$B") || fail "--from $B exited non-zero: $out"
grep -qF "stub repo=$DEPLOY head=$B held=1 args=" <<<"$out" || fail "the deploy worktree did not move to $B: $out"
[ -f "$DEPLOY/_build/kept" ] || fail "moving the deploy worktree removed its build output"

# The commit's script can be older than --verbose, so it is told in another way.
out=$(run --verbose --from "$B" --prefix "$FIXTURE_DIR/prefix") || fail "--verbose --from $B exited non-zero: $out"
grep -qF "args=--prefix $FIXTURE_DIR/prefix" <<<"$out" || fail "--verbose reached the script of commit $B: $out"
EXPECT_IMAGE_POLICY=false run --from "$B" --no-document-image >/dev/null ||
    fail "the caller did not preserve --no-document-image"
EXPECT_IMAGE_POLICY=true run --from "$B" >/dev/null ||
    fail "the caller did not pass the default document image policy"

# A deploy worktree with changes is refused and left where it was.
echo edit >>"$DEPLOY/marker"
if out=$(run --from "$A"); then fail "a changed deploy worktree was moved: $out"; fi
grep -qF "has changes" <<<"$out" || fail "a changed deploy worktree was refused for another reason: $out"
[ "$(git -C "$DEPLOY" rev-parse HEAD)" = "$B" ] || fail "a refused install moved the deploy worktree"
git -C "$DEPLOY" checkout -q -- marker

# --from builds the commit it names, so it does not take another build.
for other in --skip-build "--build-dir $FIXTURE_DIR/elsewhere"; do
    # shellcheck disable=SC2086
    if out=$(run --from "$A" $other); then fail "--from with $other installed: $out"; fi
    grep -qF "install another build" <<<"$out" || fail "--from with $other was refused for another reason: $out"
done

# A ref that names no commit installs nothing.
if out=$(run --from no-such-ref); then fail "an unknown ref installed: $out"; fi
grep -qF "names no commit" <<<"$out" || fail "an unknown ref was refused for another reason: $out"

# Run from another worktree, --from still uses the main checkout's deploy
# worktree rather than making one inside the worktree it was run from.
git -C "$REPO" worktree add -q --detach "$REPO/.worktrees/other" "$A"
cp "$ROOT_DIR/scripts/install-local-build.sh" "$REPO/.worktrees/other/scripts/install-local-build.sh"
out=$(bash "$REPO/.worktrees/other/scripts/install-local-build.sh" --from "$A" 2>&1) ||
    fail "--from from another worktree exited non-zero: $out"
grep -qF "stub repo=$DEPLOY head=$A held=1" <<<"$out" || fail "--from from another worktree did not use $DEPLOY: $out"
[ ! -e "$REPO/.worktrees/other/.worktrees/deploy" ] || fail "a deploy worktree was made inside another worktree"

# The build reads an interface, another session pulls main, then the build
# reads the implementation. Stop at Dune so the fixture installs nothing.
export SOURCE_REPO="$REPO" BUILD_RECORD="$FIXTURE_DIR/build"
cat >"$REPO/scripts/dune-local.sh" <<'BUILD'
#!/usr/bin/env bash
set -eu
pwd -P >"$BUILD_RECORD.root"
cat api.mli >"$BUILD_RECORD.interface"
if [ -n "${ADVANCE_TO:-}" ]; then
    git -C "$SOURCE_REPO" merge -q --ff-only "$ADVANCE_TO"
fi
cat api.ml >"$BUILD_RECORD.implementation"
exit 23
BUILD
git -C "$REPO" add --chmod=+x scripts/dune-local.sh
git -C "$REPO" checkout-index --force scripts/dune-local.sh
echo 'val old : int' >"$REPO/api.mli"
echo 'let old = 1' >"$REPO/api.ml"
git -C "$REPO" add scripts/install-local-build.sh scripts/release-companions.json api.ml api.mli
git -C "$REPO" commit -q -m 'build from the first interface'
initial=$(git -C "$REPO" rev-parse HEAD)
echo 'val current : int' >"$REPO/api.mli"
echo 'let current = 2' >"$REPO/api.ml"
git -C "$REPO" commit -qam 'change the interface and implementation together'
next=$(git -C "$REPO" rev-parse HEAD)
git -C "$REPO" checkout -q -b main "$initial"

build_until_dune() {
    local status=0
    out=$(run --prefix "$FIXTURE_DIR/prefix" "$@") || status=$?
    [ "$status" = 23 ] || fail "expected the build's exit status, got $status: $out"
}
ADVANCE_TO="$next" build_until_dune
[ "$(git -C "$REPO" rev-parse HEAD)" = "$next" ] || fail "main did not advance"
[ "$(git -C "$DEPLOY" rev-parse HEAD)" = "$initial" ] || fail "the build followed main"
[ "$(<"$BUILD_RECORD.root")" = "$DEPLOY" ] || fail "the build ran in the moving checkout"
git -C "$REPO" show "$initial:api.mli" | cmp - "$BUILD_RECORD.interface"
git -C "$REPO" show "$initial:api.ml" | cmp - "$BUILD_RECORD.implementation"
[ ! -e "$FIXTURE_DIR/prefix" ] || fail "a failed build installed files"

build_until_dune --build-dir "$FIXTURE_DIR/elsewhere"
[ "$(<"$BUILD_RECORD.root")" = "$REPO" ] || fail "--build-dir changed checkout"

# Local files still belong to a development build, even when the user's
# default git status hides untracked files.
git -C "$REPO" config status.showUntrackedFiles no
echo 'let extra = 3' >"$DEPLOY/extra.ml"
if out=$(run); then fail "a deploy worktree with an extra source was used"; else rc=$?; fi
[ "$rc" = 2 ] || fail "a changed deploy worktree reached the build: $out"
[ "$(git -C "$DEPLOY" rev-parse HEAD)" = "$initial" ] || fail "the deploy worktree moved"
mv "$DEPLOY/extra.ml" "$REPO/extra.ml"
build_until_dune
[ "$(<"$BUILD_RECORD.root")" = "$REPO" ] || fail "an untracked input was dropped"
git -C "$REPO" add extra.ml
echo 'let current = 4' >"$REPO/api.ml"
build_until_dune
cmp "$REPO/api.ml" "$BUILD_RECORD.implementation"

# A directory at the deploy path that is not a worktree of this repository is
# not overwritten.
git -C "$REPO" worktree remove --force "$DEPLOY"
mkdir -p "$DEPLOY"
if out=$(run --from "$A"); then fail "a plain directory at the deploy path was used: $out"; fi
grep -qF "is not a worktree" <<<"$out" || fail "a plain directory was refused for another reason: $out"

echo "install-local-build --from: all cases passed"
