# Test executables a runner can drop between slices of a test run. Sourced by
# scripts/ci-run-test-suite.sh (one slice per shard) and
# scripts/ci-run-targeted-tests.sh (one slice per batch of selected suites).
# Linux only: GNU find and df.
#
# The caller defines repo_root and tmp, and before calling
# remove_shard_executables sets kept_executables_file and keep_list_listed (the
# result of dune_named_executables) and shard_tag, the slice named in the log.
#
# Only executables are removed, and only those no dune file names. Dune 3.23 and
# later decide a rule is up to date from the target digests in `_build/.db`
# without looking at the disk (dune PR 13875), so a file removed behind dune's
# back stays "built" for every later dune process. Removing the whole
# `_build/default/test` made the next shards compile against a missing
# `Dune__exe` alias module and missing `test/deps` libraries (#57524). An
# executable is removed once the shard holding its own `runtest-<name>` alias
# has run, and no target of a later shard reaches that alias
# (shard_target_list). One that a dune file names (`%{exe:x.exe}`,
# `%{dep:x.exe}`, `(deps x.exe)`) can be run by a later shard, so it stays.
dune_named_executables() {
  # The name may carry dots (`x.bc.exe`); find compares the whole basename.
  # grep's stderr stays visible: an unreadable path exits 2 and turns removal
  # off for the run, and the log should say which path.
  grep -rhoE '[A-Za-z0-9_.-]+\.exe' --include=dune --include='*.inc' \
    --exclude-dir=_build --exclude-dir=node_modules --exclude-dir=.git \
    "$repo_root" | sort -u
}

remove_shard_executables() {
  local test_build="$repo_root/_build/default/test"
  local doomed="$tmp/test-suite-executables-to-remove.txt"
  local used_before used_after
  [ -d "$test_build" ] || return 0
  if [ "$keep_list_listed" != yes ]; then
    echo "[test-suite] WARN - ${shard_tag}: the executables dune files name were not listed, so no test executable is removed"
    return 0
  fi
  used_before=$(df -BM --output=used / | tail -1 | tr -dc '0-9')
  # awk reads the whole listing, so a closed pipe cannot hide behind pipefail.
  if ! find "$test_build" -type f -name '*.exe' -printf '%f\t%s\t%p\n' \
    | awk -F '\t' -v kept_file="$kept_executables_file" -v out="$doomed" -v tag="$shard_tag" '
        BEGIN {
          printf "" > out
          # getline answers -1 when the keep list cannot be read; an empty
          # list would remove the executables a dune file names.
          while ((got = (getline name < kept_file)) > 0) kept[name] = 1
          if (got < 0) { unreadable = 1; exit 2 }
        }
        ($1 in kept) { kept_count++; next }
        { print $3 > out; removed_count++; bytes += $2 }
        END {
          if (unreadable) exit 2
          printf "[test-suite] %s: removing %d test executable(s) with %d MiB of file size; keeping %d that a dune file names\n",
            tag, removed_count, bytes / 1048576, kept_count
        }'; then
    echo "[test-suite] WARN - ${shard_tag}: listing the test executables or reading the keep list failed; the ones listed are removed, the rest stay on disk"
  fi
  if ! xargs -r -d '\n' rm -f -- < "$doomed"; then
    echo "[test-suite] WARN - ${shard_tag}: removing the test executables failed; they stay on disk"
  fi
  rm -f "$doomed"
  # File size is not freed space: a file with another hard link keeps its blocks.
  used_after=$(df -BM --output=used / | tail -1 | tr -dc '0-9')
  echo "[test-suite] ${shard_tag}: disk used ${used_before} MiB before the removal, ${used_after} MiB after"
}

# Dune keeps a hard link after a batch removes its executables. Trim only
# the disposable copy restored by test.yml. The developer's cache, including
# the default when DUNE_CACHE_ROOT is unset, can be shared across projects.
trim_targeted_cache() {
  [[ ${DUNE_CACHE:-} == enabled && ${GITHUB_ACTIONS:-} == true &&
     ${RUNNER_ENVIRONMENT:-} == github-hosted && -n ${RUNNER_TEMP:-} &&
     ${DUNE_CACHE_ROOT:-} == "$RUNNER_TEMP/masc-dune-cache" &&
     ! -L "$DUNE_CACHE_ROOT" ]] || return 0
  opam exec -- dune cache trim --size=0B || return 1
  echo "[targeted] ${shard_tag}: $(df -BM --output=avail / | tail -1 | tr -dc '0-9') MiB free after the trim"
}
