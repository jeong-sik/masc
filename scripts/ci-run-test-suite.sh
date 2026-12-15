#!/usr/bin/env bash
# Run the complete Dune alias once. Dune owns the test verdict; this wrapper
# preserves the full log and captures running processes before a hang is stopped.
set -uo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root" || exit 2
alias_target="@runtest"

# task-2499: the full regression links ~1000 test executables whose debug
# symbols exhaust the ubuntu-24.04 runner disk. Build under the ci profile
# (declared in dune) which links test executables with -ccopt -s so the C
# linker strips symbols and DWARF; local dev and release builds keep them
# for backtraces.
if [ -z "${DUNE_PROFILE:-}" ] && [ -z "${TARGET_SUITES:-}" ]; then
  export DUNE_PROFILE=ci
fi

full_log_evidence() {
  local source_log="$1"
  if [ -n "${MASC_TEST_SUITE_LOG_ARTIFACT:-}" ]; then
    echo "[test-suite] the full dune log is uploaded as the ${MASC_TEST_SUITE_LOG_ARTIFACT} artifact."
  else
    echo "[test-suite] the full dune log is at ${source_log} on the runner;" \
         "the workflow does not upload that file."
  fi
}

# The process columns this script reads: pid, parent, group, elapsed, argv.
process_table() {
  ps -axo pid=,ppid=,pgid=,etime=,args=
}

# Every process on the runner, longest-lived first, with the elapsed time as
# seconds so rows can be compared. The tree under dune follows parent links,
# so a process whose parent between it and dune has already exited is not in
# it, and the trace counts only processes that finished: in runs 49397562027
# and 49402938740 (2026-12-14) neither named what outlived the shard. `--sort`
# is procps; the deadline path runs on the Linux runner.
full_process_table() {
  ps -eo pid=,ppid=,etimes=,args= --sort=-etimes
}

# The rows of process $1 and its descendants, from process_table lines on
# stdin, followed through parent links. Not through the process group: dune
# 3.24.1 (masc.opam.locked) starts every action in a group of its own --
# src/dune_engine/process.ml, run_internal, setpgid = Some
# Spawn.Pgid.new_process_group -- so a suite's group holds only the suite,
# and dune's group holds no suite at all.
process_tree_of() {
  awk -v root="$1" '
    { pid[NR] = $1; parent[$1] = $2; row[NR] = $0 }
    END {
      for (i = 1; i <= NR; i++) {
        p = pid[i]
        for (depth = 0; depth < 64 && p != "" && p != root; depth++) p = parent[p]
        if (p == root) print row[i]
      }
    }'
}

# "<name> <elapsed>" for each process_table row on stdin that is a built
# executable or a python suite file. Dune runs a suite as ./test_x.exe inside
# its sandbox, so argv[0] names it; the (rule) suites driven by python show
# their test file; a server binary a suite spawned is listed under its own
# name.
name_suite_processes() {
  awk '
    { name = "" }
    $5 ~ /\.exe$/ { name = $5; sub(/.*\//, "", name); sub(/\.exe$/, "", name) }
    name == "" && match($0, /test_[a-z0-9_]+\.py/) { name = substr($0, RSTART, RLENGTH - 3) }
    name != "" { print name " " $4 }'
}

# TERM every pid in the rows of file $1, give them $2 seconds, then KILL what
# is still there. The rows were taken before the first signal, so a child
# reparented when its parent dies is still on the list.
terminate_rows() {
  local pids
  local grace="$2"
  pids="$(awk '{ print $1 }' "$1" | tr '\n' ' ')"
  [ -n "${pids// /}" ] || return 0
  # shellcheck disable=SC2086
  kill -TERM $pids 2>/dev/null
  # shellcheck disable=SC2086
  while [ "$grace" -gt 0 ] && kill -0 $pids 2>/dev/null; do
    sleep 1
    grace=$((grace - 1))
  done
  # shellcheck disable=SC2086
  kill -KILL $pids 2>/dev/null
}

# What a suite still running at the deadline was doing. Alcotest 1.9.1
# (alcotest-engine/log_trap.ml, core.ml perform_test) opens
# _build/_tests/<run id>/<group>.<index>.output under the suite's working
# directory when a case starts and redirects the case's output there, so
# under a running suite the newest file names the case in progress, by its
# group and its index in that group, and holds whatever it printed; the
# files before it hold the assertions of the cases that finished. The run
# id directory has two sibling symlinks, the suite name and `latest`. Dune
# runs each suite in a sandbox under _build/.sandbox and removes the sandbox
# when the action ends, so at the deadline only the suites still running
# have files there, and the listing has to be taken before the tree is
# killed. The nightly of 2026-09-05 named its two hung suites and nothing
# else (#33200); this names the case.
alcotest_output_tail_lines=40

# "<mtime epoch> <path>" for, in every run id directory under sandbox root
# $1, the case in flight (the newest .output) and the case that finished
# last (the one before it, holding the assertions that preceded the hang);
# oldest first. Grouped by run directory, not taken as the newest few
# overall: the nightly of 2026-09-05 (run 33952796815) had two suites still
# running, the hitl suite had written six files after the heartbeat suite's
# last one, and a newest-six listing named hitl's cases and none of
# heartbeat's. GNU find: the deadline path runs on the Linux runner.
# Symlinks are not followed, so each file is listed once, under its run id.
# Tab-separated through awk because alcotest names its files after the
# group, which may hold spaces ("production exact flow.013.output").
newest_alcotest_outputs() {
  [ -d "$1" ] || return 0
  find "$1" -path '*/_build/_tests/*.output' -type f -printf '%T@\t%h\t%p\n' 2>/dev/null \
    | sort -n \
    | awk -F'\t' '{ before[$2] = newest[$2]; newest[$2] = $1 " " $3 }
                  END { for (dir in newest) {
                          if (before[dir] != "") print before[dir]
                          print newest[dir] } }' \
    | sort -n
}

# The suite name of alcotest run directory $1: the sibling symlink to it
# that is not `latest`, or the run id when there is none.
alcotest_suite_of() {
  local run_dir="$1"
  local link
  for link in "$(dirname "$run_dir")"/*; do
    [ -L "$link" ] || continue
    [ "$(basename "$link")" != latest ] || continue
    if [ "$(basename "$(readlink "$link")")" = "$(basename "$run_dir")" ]; then
      basename "$link"
      return 0
    fi
  done
  basename "$run_dir"
}

# For each newest_alcotest_outputs line on stdin: the suite and the file
# name alcotest chose, how long before epoch $1 the file was last written,
# and its last alcotest_output_tail_lines lines.
print_alcotest_outputs() {
  local now="$1"
  local mtime path suite file
  while read -r mtime path; do
    suite="$(alcotest_suite_of "$(dirname "$path")")"
    file="$(basename "$path")"
    echo "[test-suite] alcotest output in flight: ${suite}/${file}," \
         "last written $(( now - ${mtime%.*} ))s before the deadline"
    echo "[test-suite]   ${path}"
    tail -n "$alcotest_output_tail_lines" "$path" | sed 's/^/    /'
  done
}

# One budget for the whole suite. The job timeout above this is the last
# boundary; this one exists so a hang prints its diagnostics first.
deadline="${MASC_TEST_SUITE_DEADLINE:-5400}"
# Run-wide budget for a sharded run: each shard may take up to the per-suite
# deadline, but the shards together must not exceed this. The default equals
# the per-suite deadline, so an unsharded run is unchanged.
suite_total_deadline="${MASC_TEST_SUITE_TOTAL_DEADLINE:-$deadline}"
tmp="${RUNNER_TEMP:-/tmp}"
log="$tmp/test-suite.log"
# Dune's own timing of every process (compile, link, test run). The log says
# what failed; this says where the step's time went. The trace records dune's
# whole environment, so only its summary is kept: the workflow uploads
# $timing and the trace is removed as soon as it has been read.
trace="$tmp/test-suite-trace.csexp"
timing="$tmp/test-suite-timing.json"

summarise_trace() {
  if [ -s "$trace" ]; then
    python3 "$repo_root/scripts/ci/dune-trace-summary.py" "$trace" --out "$timing" \
      || echo "[test-suite] the dune trace could not be summarised; no timing is uploaded"
  fi
  rm -f "$trace"
}
tree_at_deadline="$tmp/test-suite-tree-at-deadline.txt"
table_at_deadline="$tmp/test-suite-process-table-at-deadline.txt"
running_at_deadline="$tmp/test-suite-running-at-deadline.txt"
alcotest_outputs_at_deadline_file="$tmp/test-suite-alcotest-outputs-at-deadline.txt"
sandbox_root="_build/.sandbox"

# Run 39771196509 (2026-10-22) filled the runner root during the full suite:
# 86G free after the pre-step cleanup, "No space left on device" at the
# deadline, and nothing in the surviving log named the consumer. When free
# space falls past a band edge, record what holds the bytes once per band, so
# the next full run names its eater instead of guessing.
# 50G is the early-warning rung: a long run can die of "the hosted runner lost
# communication" before it ever reaches 30G, and then only this band's line has
# been recorded. Each band costs two du passes, and only when it is crossed.
disk_bands="50 30 20 10 5"
disk_bands_seen=" "
# Which slice the band lines belong to. A sharded run resets disk_bands_seen per
# shard and names the shard in every band line: a band crossed in one shard is a
# different observation from the same band crossed later, and without the reset
# the first crossing hid every later one.
shard_tag="single"
disk_evidence_log="$tmp/test-suite-disk-evidence.log"
disk_usage() {
  local budget="$1" depth="$2" rows="$3" result
  # Walk from _build itself so hidden children (notably .sandbox) are included.
  # awk consumes the entire sorted input; head could hide a SIGPIPE in pipefail.
  timeout "$budget" du -xh --max-depth="$depth" "$repo_root/_build" \
    | sort -rh | awk -v rows="$rows" 'NR <= rows'
  result=$?
  if [ "$result" -ne 0 ]; then
    echo "[test-suite] disk usage depth ${depth} is incomplete (exit ${result}); the listing may be partial"
  fi
}
disk_evidence() {
  # An annotation line is collected by the runner as it streams, so it survives
  # even when the job dies before the evidence file can be uploaded.
  echo "::warning::disk band ${1}G crossed (${shard_tag}): $(df -BG --output=avail / | tail -1) available"
  echo "[test-suite] free space fell below ${1}G in ${shard_tag}; what holds the bytes:"
  df -h /
  echo "[test-suite] largest _build entries (two levels: subtree then its biggest children):"
  disk_usage 90 1 8
  disk_usage 120 2 15
  echo "[test-suite] largest files under _build/default/test (bytes, path), then the file count and byte total:"
  # awk reads the whole sorted listing, so a closed pipe cannot hide behind pipefail.
  timeout 120 find "$repo_root/_build/default/test" -type f -printf '%s %p\n' 2>/dev/null \
    | sort -rn \
    | awk 'NR <= 20 { print } { count++; total += $1 } END { print "[test-suite] files: " count + 0 ", bytes: " total + 0 }'
  echo "[test-suite] runner temp:"
  du -sh "$tmp" || echo "[test-suite] runner temp disk usage is incomplete"
  ls -lh "$log" "$trace" 2>/dev/null || true
  echo "[test-suite] /tmp:"
  du -xsh /tmp || echo "[test-suite] /tmp disk usage is incomplete"
  if command -v docker >/dev/null 2>&1; then
    docker system df || echo "[test-suite] docker disk usage is incomplete"
  fi
}
watch_disk() {
  local avail_gb band
  avail_gb=$(df -BG --output=avail / | tail -1 | tr -dc '0-9')
  for band in $disk_bands; do
    case " $disk_bands_seen " in
      *" $band "*) ;;
      *)
        if [ "$avail_gb" -le "$band" ]; then
          disk_bands_seen="$disk_bands_seen$band "
          disk_evidence "$band"
        fi
        ;;
    esac
  done
}


# Dune is supervised here rather than under timeout(1) so that the deadline
# can list the suites still alive before anything is killed. The log cannot
# supply that: dune holds a suite's output until the suite exits, so the log
# tail names the last suite that finished, not the one that hung. In run
# 33916791821 (2026-09-04) the tail ended with output stamped 20:49 and the
# deadline fell at 22:04, with nothing in between. At the deadline the
# process tree under dune is recorded, the executables in it are named, the
# alcotest case output still in the running suites' sandboxes is rendered
# while the sandboxes exist, and the whole tree gets TERM, then KILL after a
# grace period; rc is 124 as before.
run_suite_under_deadline() {
  # Empty until this call starts dune: a shard the run-wide budget skips never
  # sets it, and run_targets must not time that shard from the previous one.
  started=""
  # Same-runner baseline for the "after the suite" lines below: read before dune
  # starts, held until the seam check has run so it is not mistaken for a
  # previous invocation's bytes in the evidence log.
  local before_suite
  before_suite="$(
    df -h / | sed 's/^/[test-suite] disk before the suite: /'
    timeout 90 du -xsh "$repo_root/_build" 2>&1 | sed 's/^/[test-suite] _build before the suite: /' || true
  )"
  # A sharded run calls this once per shard and each call would restart the
  # clock; cap this call at what is left of the run-wide budget so the run's
  # total stays bounded and the deadline diagnostics below describe the run,
  # not one slice.
  if [ -n "${run_started:-}" ]; then
    local now0 total_left
    now0=$(date +%s)
    total_left=$(( suite_total_deadline - (now0 - run_started) ))
    if [ "$total_left" -le 0 ]; then
      echo "[test-suite] FAIL - the run-wide test budget ${suite_total_deadline}s is spent before ${shard_tag} started"
      rc=124
      return
    fi
    if [ "$total_left" -lt "$deadline" ]; then
      echo "[test-suite] ${shard_tag}: deadline capped at the run-wide remainder ${total_left}s"
      deadline="$total_left"
    fi
  fi
  # The deadline below and the "finished in" line after the call measure the
  # suite, not this baseline: take the start time after the baseline read.
  started=$(date +%s)
  # $alias_target holds one target, or a shard's targets separated by spaces.
  # Dune parses the whole workspace before it builds anything, so one process per
  # shard keeps that cost to one per shard; a process per suite multiplied it by
  # 1843 (a sharded run measured about three minutes per invocation here).
  opam exec -- dune build --root . --trace-file "$trace" $alias_target >> "$log" 2>&1 &
  local dune_pid=$!
  local exited disk_watcher_pid disk_watcher_exited
  local disk_watcher_stopped=false
  local disk_watcher_tree="$tmp/test-suite-disk-watcher-tree.txt"
  local now
  rc=""
  : > "$running_at_deadline"
  : > "$alcotest_outputs_at_deadline_file"
  # Disk traversal can take minutes. Keep its band state and all diagnostics
  # in one child so it cannot delay the deadline supervisor or suite verdict.
  # Band evidence streams to the job log while it is collected, and a copy
  # stays in the file for the upload step. Run 44801868642 ended as "the
  # hosted runner lost communication" and run 44814053702 as "No space left
  # on device", both after the Test step had started: neither reached the
  # read that used to happen after the wait, so a file-only copy loses
  # exactly the observation the next run needs to name its eater.
  # The watcher appends, so a job that runs this wrapper twice would pair two
  # runs' bands without a seam. Mark the seam so a reader cannot mistake the
  # second run's first band for the first run's later observation.
  if [ -s "$disk_evidence_log" ]; then
    echo "[test-suite] --- another invocation of this wrapper appends below ($(date -u +%FT%TZ)); the lines above came from the run before it ---" >> "$disk_evidence_log"
  fi
  printf '%s\n' "$before_suite" | tee -a "$disk_evidence_log"
  (
    exec > >(tee -a "$disk_evidence_log") 2>&1
    while kill -0 "$dune_pid" 2>/dev/null; do
      watch_disk
      sleep 5
    done
  ) &
  disk_watcher_pid=$!
  while kill -0 "$dune_pid" 2>/dev/null; do
    now=$(date +%s)
    if [ $(( now - started )) -ge "$deadline" ]; then
      full_process_table > "$table_at_deadline"
      process_table | process_tree_of "$dune_pid" > "$tree_at_deadline"
      name_suite_processes < "$tree_at_deadline" > "$running_at_deadline"
      newest_alcotest_outputs "$sandbox_root" \
        | print_alcotest_outputs "$now" > "$alcotest_outputs_at_deadline_file"
      terminate_rows "$tree_at_deadline" 30
      rc=124
      deadline_seen=true
      break
    fi
    sleep 5
  done
  wait "$dune_pid"
  exited=$?
  if kill -0 "$disk_watcher_pid" 2>/dev/null; then
    process_table | process_tree_of "$disk_watcher_pid" > "$disk_watcher_tree"
    echo "[test-suite] disk watcher stopped with the suite; unfinished observations may be partial" >> "$disk_evidence_log"
    terminate_rows "$disk_watcher_tree" 0
    disk_watcher_stopped=true
  fi
  wait "$disk_watcher_pid" 2>/dev/null
  disk_watcher_exited=$?
  # The watcher already streamed these lines through tee; re-reading the file
  # would print them twice.
  if [ "$disk_watcher_stopped" = false ] && [ "$disk_watcher_exited" -ne 0 ]; then
    echo "[test-suite] disk watcher failed (exit ${disk_watcher_exited}); disk observations may be incomplete"
  fi
  [ -n "$rc" ] || rc="$exited"
}

# A shard is a slice of the suites a bare `@runtest` would run. Building the
# whole `@runtest` at once leaves every test executable on disk together: the
# full run measured 97GB under `_build/default/test` (task-3865, run
# 44883154772), because each suite links the whole library closure and the
# binary keeps its debug sections (about 110MiB each). A sharded run builds and
# runs one slice at a time and removes the slice's executables before the next
# one builds, so the peak holds one slice of executables, not all of them.
# `SUITE_SHARD_COUNT=1` (the default) keeps the single `@runtest` build exactly
# as before.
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
# Every target the bare `@runtest` would run, one per line, so a sharded run
# covers the same set. `dune build @runtest` is recursive, so the list has two
# shapes:
#   - `test/`, where the peak lives: one `@@test/runtest-<name>` per suite. The
#     `(rule (alias runtest-<name>))`, `(test (name <name>))`, and
#     `(tests (names ...))` spellings are all collected, because dune gives a
#     test stanza that per-test alias too and the bare `@runtest` reaches it
#     without any `runtest-*` text in the file. `@@` builds the alias in
#     `test/` only: a subdirectory that defines the same name is covered by
#     its own directory target.
#   - every other directory that declares a runtest alias or a test stanza:
#     its own recursive `@<dir>/runtest`, which is small today. A directory
#     under another listed one is left out, because the recursive target above
#     already reaches it.
# No two targets reach the same test, so a test runs in one shard only. That
# matters after a removal: a test that failed has no recorded result, and a
# second target in a later shard would run it again with its executable gone.
# The test stanza names in the given dune files, singular or plural. Paren depth
# ends the stanza, so a following stanza's `(name ...)` is not collected. A name that
# no stanza defines would make dune refuse the alias target ("Alias ... is
# empty"), so this has to stay exact rather than approximate.
extract_test_names() {
  # Both stanza spellings are collected: `(test (name X))` and the plural
  # `(tests (names X Y ...))`, whose name list may span lines. A sharded run
  # must cover every suite the bare `@runtest` runs, and dune gives each
  # member of a `tests` stanza the same `runtest-<name>` alias it gives a
  # single `test` stanza.
  awk '
    { line = $0 }
    line ~ /^[[:space:]]*\(tests([[:space:]]|\(|$)/ { intest = 1; mode = "tests"; depth = 0; inames = 0 }
    line ~ /^[[:space:]]*\(test([[:space:]]|$)/ { intest = 1; mode = "test"; depth = 0; inames = 0 }
    intest {
      l = line
      sub(/;.*/, "", l)
      pre = depth
      depth += gsub(/\(/, "(", l) - gsub(/\)/, ")", l)
      if (mode == "tests" && !inames && l ~ /\(names([[:space:]]|\)|$)/) {
        inames = 1
        names_close = pre + 1
      }
      if (inames) {
        sub(/.*\(names/, "", l)
        sub(/\).*/, "", l)
        n = split(l, toks, /[[:space:]]+/)
        for (i = 1; i <= n; i++) {
          t = toks[i]
          gsub(/^[^A-Za-z0-9_-]+/, "", t)
          gsub(/[^A-Za-z0-9_-]+$/, "", t)
          if (t != "") print t
        }
        if (depth < names_close) inames = 0
      }
      if (mode == "test" && match(line, /\(name[[:space:]]+[A-Za-z0-9_]+\)/)) {
        s = substr(line, RSTART, RLENGTH)
        sub(/\(name[[:space:]]+/, "", s)
        sub(/\)$/, "", s)
        print s
      }
      if (depth <= 0) { intest = 0; inames = 0 }
    }
  ' "$@"
}

shard_target_list() {
  local dune_file dir
  # `test/`: one target per suite, because that is where the peak lives.
  {
    # The name may hold `-`: this repo has runtest-browser-native-screenshot and
    # runtest-ego-takeover-js, and a pattern that stopped at the first dash left
    # the prefixes runtest-browser and runtest-ego in the list as aliases dune
    # does not define.
    grep -rhoE 'alias runtest-[A-Za-z0-9_-]+' \
      "$repo_root/test/dune" "$repo_root"/test/stanzas/*.inc 2>/dev/null \
      | sed 's/^alias //'
    # A test stanza's alias is `runtest-<name>`, spelled nowhere in the file.
    extract_test_names "$repo_root/test/dune" "$repo_root"/test/stanzas/*.inc \
      | sed 's/^/runtest-/'
  } | sort -u | sed 's|^|@@test/|'
  # Every other directory with a runtest alias or a test stanza: one recursive
  # target. These trees are small enough that splitting them further buys
  # nothing, and `@dir/runtest` reaches the same suites `@runtest` did.
  while IFS= read -r dune_file; do
    dir="${dune_file#"$repo_root"/}"
    dir="$(dirname "$dir")"
    if [ "$dir" = "test" ]; then
      continue
    fi
    printf '%s\n' "$dir"
  done < <(
    grep -rlE 'alias runtest-|^[[:space:]]*\((test|tests|inline_tests)([[:space:]()]|$)|alias runtest\)' \
      --include=dune "$repo_root" 2>/dev/null \
      | grep -v '/_build/' | grep -v '/vendor/'
  ) | LC_ALL=C sort -u | awk '
    # Byte order puts a directory before every directory under it, and the
    # order no longer depends on how the filesystem lists directories.
    { for (i = 1; i <= listed; i++) if (index($0, kept[i] "/") == 1) next
      kept[++listed] = $0
      print "@" $0 "/runtest" }'
}

# Keep only the targets dune actually defines. The scan above is a candidate
# list, and a candidate can have no alias: a `(test (name x))` carrying
# `(enabled_if (= %{system} macosx))` has none on Linux, and dune refuses a
# target no rule defines ("Alias ...
# specified on the command line is empty"). Which condition is on is dune's
# answer, not a text prediction, so this asks dune: `dune rules TARGET...`
# validates targets without building anything, and names the alias it rejects.
# Each round drops the reported name and asks again; a clean round ends it.
drop_undefined_targets() {
  local candidates="$1" max_rounds="${2:-32}" round=1 rejected name kept
  dropped_names=""
  while [ "$round" -le "$max_rounds" ]; do
    rejected="$(opam exec -- dune rules --root "$repo_root" $candidates 2>&1 >/dev/null \
      | grep -oE 'Alias "[^"]+"' | sed -n '1p' | sed 's/^Alias "//; s/"$//' || true)"
    if [ -z "$rejected" ]; then
      for candidate in $candidates; do
        printf '%s\n' "$candidate"
      done
      return 0
    fi
    echo "[test-suite] dune does not define the alias ${rejected}; dropping that target" >&2
    dropped_names="$dropped_names $rejected"
    kept=""
    for candidate in $candidates; do
      case "$candidate" in
        "@@test/$rejected") continue ;;
      esac
      kept="$kept $candidate"
    done
    candidates="$kept"
    round=$(( round + 1 ))
  done
  echo "[test-suite] WARN - dune still rejected a target after ${max_rounds} rounds; keeping the list as it stands" >&2
  for candidate in $candidates; do
    printf '%s\n' "$candidate"
  done
}
# One line that says what the filter did, whether or not it rejected anything.
# Per-name lines alone cannot tell "the filter ran and dropped nothing" from
# "the filter never ran", which is the difference a reviewer has to see.
report_target_filter() {
  local total="$1" kept_count="$2" dropped="$3"
  if [ "$dropped" -eq 0 ]; then
    echo "[test-suite] target list: ${total} candidate(s), ${kept_count} kept, 0 dropped (dune accepted every candidate)"
  else
    echo "[test-suite] target list: ${total} candidate(s), ${kept_count} kept, ${dropped} dropped:${dropped_names:-}"
  fi
}

# One shard's targets: the round-robin slice `index` of `count` over the sorted
# target list, so every target belongs to exactly one shard.
shard_aliases() {
  local count="$1" index="$2"
  printf '%s\n' "$all_aliases" \
    | awk -v c="$count" -v i="$index" 'NR % c == i'
}

# What was alive when a shard hit its deadline. The files hold one
# observation, the last deadline's, so this reads correctly only right after
# the shard it describes; run_targets calls it there.
print_deadline_evidence() {
  echo "[test-suite] FAIL - ${shard_tag} did not finish inside ${deadline}s"
  if [ -s "$running_at_deadline" ]; then
    echo "[test-suite] running at deadline (name, elapsed):"
    sed 's/^/  - /' "$running_at_deadline"
  else
    echo "[test-suite] running at deadline: no executable under dune;" \
         "dune was still building or linking, or the hang is not a suite process"
  fi
  echo "[test-suite] process tree under dune at deadline:"
  sed 's/^/  /' "$tree_at_deadline"
  echo "[test-suite] every process at the deadline (pid, ppid, elapsed seconds, args; longest-lived first):"
  sed 's/^/  /' "$table_at_deadline"
  if [ -s "$alcotest_outputs_at_deadline_file" ]; then
    echo "[test-suite] alcotest case output in the running suites' sandboxes at deadline, newest last:"
    cat "$alcotest_outputs_at_deadline_file"
  else
    echo "[test-suite] alcotest case output at deadline: no .output file under $sandbox_root;" \
         "no suite had started a case, or the suites run outside a sandbox"
  fi
}

run_targets() {
  # $1 is one target, or a shard's targets separated by spaces; dune takes them
  # all in one process. Building one suite per process cost about three minutes
  # of workspace parsing per suite, which no shard count survives.
  alias_target="$1"
  label="$2"
  echo "[test-suite] dune build ${label} (deadline ${deadline}s)"
  printf '\n[test-suite] ===== %s =====\n' "$label" >> "$log"
  run_suite_under_deadline
  if [ -n "$started" ]; then
    shard_elapsed="$(( $(date +%s) - started ))s"
  else
    shard_elapsed="not started"
  fi
  shard_results="${shard_results}${label}: exit ${rc} (${shard_elapsed})
"
  echo "[test-suite] ${label}: exit ${rc} (${shard_elapsed})"
  # Printed here, where the observation was taken. Waiting for the run's exit
  # code to be 124 lost it whenever an earlier shard had already set that code
  # to 1: runs 49397562027 and 49402938740 (2026-12-14), shard 0/8 failed,
  # shard 2/8 hit the deadline, the run exited 1 and printed neither.
  if [ "$rc" = 124 ] && [ "$deadline_seen" = true ]; then
    print_deadline_evidence
  fi
  if [ "$rc" != 0 ] && [ "$overall_rc" = 0 ]; then
    overall_rc="$rc"
  fi
  rc=""
}

shard_count="${SUITE_SHARD_COUNT:-1}"
shard_index="${SUITE_SHARD_INDEX:-}"
shard_traces=""
all_aliases=""
overall_rc=0
# One line per shard this invocation ran, printed again at the end: in run
# 49402938740 (2026-12-14) only the timing artifact said that shard 2/8 took
# 4669s of the 5400s run-wide budget and shards 3-7 never started.
shard_results=""
# True once a shard of this invocation hit its deadline. A later shard that
# the run-wide budget skips also returns 124, but has no observation to print.
deadline_seen=false
# run_suite_under_deadline restarts `started` for each build, so the total below
# needs its own clock: a sharded run is several builds.
run_started=$(date +%s)

if [ "$shard_count" -gt 1 ]; then
  candidate_words="$(shard_target_list | tr '\n' ' ')"
  candidate_total=0
  for candidate_word in $candidate_words; do
    candidate_total=$(( candidate_total + 1 ))
  done
  all_aliases="$(drop_undefined_targets "$candidate_words")"
  kept_total="$(printf '%s\n' "$all_aliases" | grep -c . || true)"
  report_target_filter "$candidate_total" "$kept_total" "$(printf '%s\n' "${dropped_names:-}" | wc -w | tr -d ' ')"
  if [ -z "$all_aliases" ]; then
    echo "[test-suite] FAIL - no suite target found to shard"
    exit 2
  fi
  alias_total="$(printf '%s\n' "$all_aliases" | wc -l | tr -d ' ')"
  if [ -n "$shard_index" ]; then
    shard_indexes="$shard_index"
  else
    # With no index this invocation runs every shard in order, so the sharded
    # path is reachable from the workflow by setting only SUITE_SHARD_COUNT.
    shard_indexes="$(seq 0 $(( shard_count - 1 )))"
  fi
  if [ "$alias_total" -lt "$shard_count" ]; then
    echo "[test-suite] WARN - ${alias_total} target(s) over ${shard_count} shards; empty shards are skipped"
  fi
  # Each shard writes its own trace. Its dune output goes into the uploaded log
  # right after its `===== shard K/N (S target(s)) =====` line (run_targets),
  # so the log reads in shard order and a failure in shard 2 is still readable
  # after shard 7 ran.
  : > "$log"
  kept_executables_file="$tmp/test-suite-kept-executables.txt"
  # grep finding no name or failing leaves the list empty; removing against an
  # empty list would delete executables a later shard runs.
  if dune_named_executables > "$kept_executables_file"; then
    keep_list_listed=yes
  else
    keep_list_listed=no
  fi
  for idx in $shard_indexes; do
    targets="$(shard_aliases "$shard_count" "$idx")"
    shard_size="$(printf '%s\n' "$targets" | grep -c . || true)"
    echo "[test-suite] shard ${idx}/${shard_count}: ${shard_size} target(s)"
    shard_tag="shard ${idx}/${shard_count}"
    # Each shard starts its band state over: the previous shard's crossings were
    # observed before that shard's executables were removed.
    disk_bands_seen=" "
    trace="$tmp/test-suite-trace.shard-${idx}.csexp"
    shard_traces="$shard_traces $trace"
    if [ "$shard_size" -eq 0 ]; then
      continue
    fi
    # One dune process for the whole shard: it parses the workspace once and
    # links this slice's executables only, so the executables at the peak are
    # this slice's, and the parse cost is per shard rather than per suite.
    shard_target_words="$(printf '%s\n' "$targets" | tr '\n' ' ' | sed 's/ *$//')"
    run_targets "$shard_target_words" "shard ${idx}/${shard_count} (${shard_size} target(s))"
    # Drop this slice's executables before the next slice links its own: the
    # disk evidence of the band is already streamed, and the run's log and
    # trace stay in place. Libraries, module objects and the executables a dune
    # file names stay, because a later shard's dune still counts them as built.
    remove_shard_executables
  done
  # One timing summary for the whole sharded run: the summary parser reads a
  # stream of records, so the shard traces are concatenated in shard order.
  # The combined file has its own name: the last shard's trace path is still in
  # `$trace` here, and reading a file into itself would truncate it.
  combined_trace="$tmp/test-suite-trace.combined.csexp"
  : > "$combined_trace"
  for shard_trace in $shard_traces; do
    if [ -s "$shard_trace" ]; then
      cat "$shard_trace" >> "$combined_trace"
    fi
  done
  rm -f "$tmp"/test-suite-trace.shard-*.csexp
  trace="$combined_trace"
else
  : > "$log"
  run_targets "$alias_target" "$alias_target"
fi
rc="$overall_rc"
echo "[test-suite] finished in $(( $(date +%s) - run_started ))s with exit ${rc}"
if [ -n "$shard_results" ]; then
  echo "[test-suite] shards this invocation ran (exit, time from dune start):"
  printf '%s' "$shard_results" | sed 's/^/  - /'
fi
df -h / | sed 's/^/[test-suite] disk after the suite: /' | tee -a "$disk_evidence_log"
timeout 120 du -xsh "$repo_root/_build" 2>&1 | sed 's/^/[test-suite] _build after the suite: /' | tee -a "$disk_evidence_log" ||
  echo "[test-suite] _build after the suite: du did not finish inside 120s; the size is unknown, not zero" | tee -a "$disk_evidence_log"
summarise_trace

if [ "$rc" = 124 ]; then
  # A shard that hit its deadline printed its evidence where it ended
  # (print_deadline_evidence, from run_targets). 124 with no deadline seen is
  # a shard the run-wide budget skipped: it has no observation, and the files
  # would show the deadline before it, if any.
  if [ "$deadline_seen" != true ]; then
    echo "[test-suite] FAIL - ${shard_tag} did not start: the run-wide test budget ${suite_total_deadline}s was spent"
  fi
  full_log_evidence "$log"
  echo
  tail -60 "$log"
  exit 2
fi

if [ "$rc" != 0 ]; then
  echo "[test-suite] FAIL - dune exited ${rc}"
  full_log_evidence "$log"
  tail -120 "$log"
else
  if [ "$shard_count" -gt 1 ]; then
    echo "[test-suite] OK - dune completed all ${alias_total} shard target(s) across ${shard_count} shard(s)"
  else
    echo "[test-suite] OK - dune completed the full @runtest alias"
  fi
fi
exit "$rc"
