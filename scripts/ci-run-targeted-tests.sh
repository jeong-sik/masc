#!/usr/bin/env bash
# Run only explicitly named behavior suites, shared by local verification and CI.
set -euo pipefail
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "${repo_root}"
: "${TARGET_SUITES:=}"
# One suite's budget. A suite that needs more than ten minutes alone is the
# finding, not a run to wait out (#33200).
suite_timeout_sec=600
# TERM first, KILL after the grace, in case the suite handles TERM itself.
suite_kill_grace_sec=30
# Starting dune takes seconds in this repository and most suites run in under
# one, so this many aliases go to one `dune build`. Run 50956961141 took 81
# minutes for 359 suites, 13 of them inside the tests.
suite_group_size=25
if [ -z "${CI_TEST_LOG_FILE:-}" ]; then
  CI_TEST_LOG_FILE=$(mktemp "${TMPDIR:-/tmp}/masc-targeted-tests.XXXXXX")
fi
log() { printf '%s\n' "$*" | tee -a "${CI_TEST_LOG_FILE}"; }
DUNE_SOURCEROOT="${repo_root}"
export DUNE_SOURCEROOT
# Every test executable links the whole library closure and keeps its debug
# sections, so a selection of hundreds of suites fills a hosted runner's disk
# before the first one runs (runs 50943341668 and 50946428046, 2026-12-22).
# With TARGETED_BUILD_BATCH=N the suites are built and run N at a time, and a
# batch's executables are removed before the next batch builds. Unset is one
# batch that removes nothing: dune still counts a removed file as built, which
# would break a developer's own _build.
batch_size="${TARGETED_BUILD_BATCH:-}"
if [ -n "${batch_size}" ] && ! [[ "${batch_size}" =~ ^[1-9][0-9]*$ ]]; then
  log "[targeted] FAIL - TARGETED_BUILD_BATCH must be a positive integer, got '${batch_size}'"
  exit 2
fi
suite_tool="${repo_root}/scripts/ci/targeted_suites.py"
# Every suite runs as a Dune alias. aliases[i] is what `dune build` runs;
# alias_dirs[i] and alias_names[i] name the dune file and the suite the
# prebuild reader looks up for it.
aliases=()
alias_dirs=()
alias_names=()
# The OCaml executable of aliases[i], empty for a script suite.
alias_exes=()
unresolved=()
undeclared_suites=()
undeclared_paths=()
candidate_ocaml_suites=()
candidate_ocaml_paths=()
prebuild_reader="${repo_root}/scripts/ci/alias_prebuild_deps.py"
runtest_aliases="$(python3 "${suite_tool}" list-runtest-aliases --repo-root "${repo_root}")"
# A suite named twice, or by two spellings, runs once: a second run in a later
# batch would look for an executable its first batch removed.
add_alias() {
  local known
  for known in ${aliases[@]+"${aliases[@]}"}; do
    if [ "${known}" = "$1" ]; then
      log "[targeted] $1 is named more than once; it runs once"
      return 0
    fi
  done
  aliases+=("$1")
  alias_dirs+=("$2")
  alias_names+=("$3")
  alias_exes+=("$4")
}
IFS=',' read -r -a requested <<< "${TARGET_SUITES}"
requested_count=0
for suite in ${requested[@]+"${requested[@]}"}; do
  suite="${suite// /}"
  # One spelling per path, so add_alias sees ./test/x and test//x as test/x.
  while [[ "${suite}" == ./* ]]; do suite="${suite#./}"; done
  while [[ "${suite}" == */./* ]]; do suite="${suite/\/.\///}"; done
  while [[ "${suite}" == *//* ]]; do suite="${suite/\/\///}"; done
  [ -n "${suite}" ] || continue
  requested_count=$((requested_count + 1))
  # A suite that is a script under a dune alias rather than an
  # executable. Three spellings reach the same place: test/<suite>.py
  # for a script named after its file, the same written as a path
  # from the root, and any name a test/ dune file declares as
  # (alias runtest-<suite>) — the PTY suite's per-family lanes are
  # named that way and have no file of their own. Dune runs the
  # script as the alias's action, so building the alias is the run.
  #
  # The path spelling is accepted because the .ml branch below takes
  # it and an OCaml suite in its own directory needs it, so the two
  # halves of one input read differently otherwise. Measured
  # 2026-09-14: three dispatches in forty minutes named a Python
  # suite as test/<name> and each burned a full build to say the
  # name resolved to nothing. The alias itself is the stem, never
  # the path.
  #
  # A name with no directory in it is the only one matched against
  # the declared aliases: those are bare names, and taking the last
  # segment of a path to match one would let an OCaml suite under
  # packages/ be answered by a same-named alias under test/.
  if [ -f "test/${suite}.py" ] || [ -f "${suite}.py" ]; then
    add_alias "@runtest-${suite##*/}" "test" "${suite##*/}" ""
  elif [ "${suite}" = "${suite##*/}" ] \
    && [[ $'\n'"${runtest_aliases}"$'\n' == *$'\n'"${suite}"$'\n'* ]]; then
    add_alias "@runtest-${suite}" "test" "${suite}" ""
  else
    # The name used to be a path fragment under test/, so a suite
    # outside it was unreachable: every one of the 43 under
    # packages/agent_core/test and tools/ could only run in the
    # nightly root @runtest, and a fix to one waited a night to be
    # seen. Resolve the name instead -- under test/ first, so
    # test_string_util and toml_line_editor/test_toml_line_editor
    # keep meaning what they meant, then from the repo root, which
    # is how packages/agent_core/test/test_provider is written.
    if [ -f "test/${suite}.ml" ]; then
      suite_path="test/${suite}"
    elif [ -f "${suite}.ml" ]; then
      suite_path="${suite}"
    else
      unresolved+=("${suite}")
      continue
    fi
    candidate_ocaml_suites+=("${suite}")
    candidate_ocaml_paths+=("${suite_path}")
  fi
done
# A reader of the job log has to be able to tell a targeted dispatch from a
# full regression and to see how much of the input survived resolution: the
# workflow passes the list as an environment variable, and a step's env is not
# printed. Without this line the log named the suites that ran but never the
# input they came from, so a run whose names were all dropped looked the same
# as a full run to anything reading the log (measured 2026-11-21: run
# 44883968729 could not be classified as targeted or full from its log).
log "[targeted] suite input names ${requested_count} name(s)"
# Batch-verify every OCaml .ml candidate against its directory's Dune
# `(test)`/`(tests)` stanzas so helper modules (which have `.ml` files on disk
# but no executable stanza) are reported cleanly as unresolved instead of
# failing the whole batch's `dune build` with "Don't know how to build".
if [ "${#candidate_ocaml_paths[@]}" -gt 0 ]; then
  verified_output="$(printf '%s\n' "${candidate_ocaml_paths[@]}" | python3 "${suite_tool}" verify-ocaml-suites --repo-root "${repo_root}")"
  idx=0
  while IFS=$'\t' read -r checked_path checked_status; do
    [ -n "${checked_path}" ] || continue
    if [ "${idx}" -ge "${#candidate_ocaml_paths[@]}" ] \
      || [ "${checked_path}" != "${candidate_ocaml_paths[$idx]}" ]; then
      log "[targeted] FAIL - verify-ocaml-suites alignment mismatch at index ${idx}: got '${checked_path}'"
      exit 2
    fi
    orig_suite="${candidate_ocaml_suites[$idx]}"
    suite_path="${candidate_ocaml_paths[$idx]}"
    idx=$((idx + 1))
    case "${checked_status}" in
      OK)
        # Dune runs the suite through the per-test alias it generates for every
        # named test (Dune 3.20+, below this repository's 3.22 minimum). The
        # stanza's (setenv ...), the directory's (env ...), its deps and the
        # working directory are then the ones the root @runtest uses. Running
        # the executable from the shell instead meant re-reading each of those
        # here, and every one that was missed produced a verdict the nightly
        # lane did not agree with. The double @ keeps the alias to this
        # directory.
        add_alias "@@$(dirname "${suite_path}")/runtest-$(basename "${suite_path}")" \
          "$(dirname "${suite_path}")" "$(basename "${suite_path}")" "${suite_path}.exe"
        ;;
      UNDECLARED)
        undeclared_suites+=("${orig_suite}")
        undeclared_paths+=("${suite_path}")
        ;;
      *)
        log "[targeted] FAIL - verify-ocaml-suites returned unexpected status '${checked_status}' for '${checked_path}'"
        exit 2
        ;;
    esac
  done <<< "${verified_output}"
  if [ "${idx}" -ne "${#candidate_ocaml_paths[@]}" ]; then
    log "[targeted] FAIL - verify-ocaml-suites returned ${idx}/${#candidate_ocaml_paths[@]} entries"
    exit 2
  fi
fi
# A name that resolves to nothing used to end the dispatch right
# here, before a single suite was built, and it named only the first
# one it reached: a ten-suite batch with one misspelling returned no
# verdict for the other nine and did not say whether a second name
# was wrong too, so the next attempt could lose the batch again.
# Name every one of them, keep the run non-zero so nobody reads it
# as ten green suites, and let the ones that did resolve report.
resolution_status=0
if [ "${#unresolved[@]}" -ne 0 ]; then
  for suite in ${unresolved[@]+"${unresolved[@]}"}; do
    log "[targeted] FAIL - ${suite} names no suite: no test/${suite}.ml, ${suite}.ml, test/${suite}.py or ${suite}.py, and no (alias runtest-${suite##*/})"
  done
  resolution_status=1
fi
if [ "${#undeclared_suites[@]}" -ne 0 ]; then
  for i in "${!undeclared_suites[@]}"; do
    suite="${undeclared_suites[$i]}"
    suite_path="${undeclared_paths[$i]}"
    log "[targeted] FAIL - ${suite} has ${suite_path}.ml but no (test)/(tests) stanza declares $(basename "${suite_path}") in $(dirname "${suite_path}")/dune"
  done
  resolution_status=1
fi
# Say how many names survived and how many were dropped, so a partly filtered
# list cannot read as a clean one. The per-name reasons are above; this line is
# the count a reader can compare against the input line.
log "[targeted] resolved ${#aliases[@]} suite(s) and dropped $(( ${#unresolved[@]} + ${#undeclared_suites[@]} )) of ${requested_count} name(s)"
# dune build with no target builds everything; a suite input of
# separators only must not turn into the full build.
if [ "${#aliases[@]}" -eq 0 ]; then
  log "[targeted] FAIL - the suite input names no suite: '${TARGET_SUITES}'"
  exit 2
fi
if command -v timeout >/dev/null 2>&1; then
  timeout_command=timeout
elif command -v gtimeout >/dev/null 2>&1; then
  timeout_command=gtimeout
else
  log "[targeted] FAIL - GNU timeout is required (timeout or gtimeout)"
  exit 2
fi
log "[targeted] timeout=${suite_timeout_sec}s per dune build of up to ${suite_group_size} suite(s); a group that does not pass runs again one by one"
status="${resolution_status}"
# One `dune build` of the given aliases under one suite's budget. Stream fixture
# records directly to tee: buffered Dune output can truncate a successful suite
# mid-JSON. Keep actions serial so their evidence records cannot interleave.
build_aliases() {
  "${timeout_command}" -s TERM -k "${suite_kill_grace_sec}" "${suite_timeout_sec}" \
    env ALCOTEST_VERBOSE=1 opam exec -- dune build --root . --force --no-buffer --verbose -j 1 "$@" \
    2>&1 | tee -a "${CI_TEST_LOG_FILE}"
}
# Runs one alias and names its verdict. Returns 1 and sets status on a failure.
run_alone() {
  local suite="$1" started elapsed rc=0
  log "[targeted] ${suite}: start $(date -u +%Y-%m-%dT%H:%M:%SZ) (dune alias)"
  started=$(date +%s)
  build_aliases "${suite}" || rc=$?
  elapsed=$(( $(date +%s) - started ))
  # timeout(1) exits 124 when TERM ended the command and 137
  # when it took the KILL after the grace.
  case "${rc}" in
    0)   log "[targeted] ${suite}: OK in ${elapsed}s"
         return 0 ;;
    124|137)
         log "[targeted] ${suite}: TIMEOUT exit ${rc} after ${elapsed}s;" \
             "the hung case is the one after the last [OK] line above" ;;
    *)   log "[targeted] ${suite}: FAIL exit ${rc} in ${elapsed}s" ;;
  esac
  status=1
  return 1
}
# A group passes as a whole: Dune exits 0 only when every alias in it did.
# Otherwise each alias runs again alone, which names the one that failed or hung.
run_group() {
  local suite started elapsed rc=0 failed_alone=0
  if [ "$#" -eq 1 ]; then
    run_alone "$1" || true
    return 0
  fi
  log "[targeted] group of $#: start $(date -u +%Y-%m-%dT%H:%M:%SZ): $*"
  started=$(date +%s)
  build_aliases "$@" || rc=$?
  elapsed=$(( $(date +%s) - started ))
  if [ "${rc}" -eq 0 ]; then
    for suite in "$@"; do log "[targeted] ${suite}: OK (group of $#)"; done
    log "[targeted] group of $#: OK in ${elapsed}s"
    return 0
  fi
  log "[targeted] group of $#: exit ${rc} after ${elapsed}s; running each alone"
  for suite in "$@"; do
    run_alone "${suite}" || failed_alone=1
  done
  # The budget running out on a group says only that its suites add up to more
  # than one suite's budget. Any other failure stays a failure even when every
  # suite then passes alone.
  case "${rc}" in
    124|137) return 0 ;;
  esac
  if [ "${failed_alone}" -eq 0 ]; then
    log "[targeted] FAIL - the group of $# exited ${rc} but each suite passed alone; its failure is above"
    status=1
  fi
}
# Build and run aliases[$1..$2). Sets status on a failure.
run_batch() {
  local first="$1" past="$2" i
  local exes=() alias_deps=() selected=()
  # Compile selected OCaml executables before starting their alias budgets.
  for (( i = first; i < past; i++ )); do
    [ -z "${alias_exes[$i]}" ] || exes+=("${alias_exes[$i]}")
  done
  if [ "${#exes[@]}" -gt 0 ]; then
    log "[targeted] dune build ${exes[*]} (prepare alias executables)"
    opam exec -- dune build --root . -j "${DUNE_JOBS:-2}" "${exes[@]}" \
      2>&1 | tee -a "${CI_TEST_LOG_FILE}"
  fi
  # The loop below runs each suite by building its alias, and building the
  # alias compiles whatever its action needs inside the suite budget: a sibling
  # binary such as ../bin/main_eio.exe, or a Python rule's Cargo and OCaml
  # binaries. Measured: run 41730441832 spent 601s of a 600s budget compiling
  # and printed no "Ran N tests" line at all. Build those here, outside the
  # budget. The alias itself is not built: building it is running the suite.
  for (( i = first; i < past; i++ )); do
    alias_name="${alias_names[$i]}"
    # The reader failing is not this dispatch's failure: the alias is still
    # built under its own budget below, which is the behaviour before this
    # preparation existed. Say so instead of falling back silently -- a run
    # that quietly lost the preparation looks exactly like the 601s TIMEOUT it
    # was meant to prevent, and nobody re-reads a log that never complained.
    # Only the reader's stdout names build targets. What it writes to stderr
    # is kept apart and logged, so a warning from a reader that exits 0 is not
    # handed to dune as a target.
    alias_dep_stderr=$(mktemp "${TMPDIR:-/tmp}/masc-targeted-alias-deps.XXXXXX")
    if alias_dep_lines=$(python3 "${prebuild_reader}" "${alias_dirs[$i]}" "${alias_name}" 2>"${alias_dep_stderr}"); then
      if [ -s "${alias_dep_stderr}" ]; then
        log "[targeted] ${alias_name}: the deps reader wrote to stderr: $(cat "${alias_dep_stderr}")"
      fi
    else
      log "[targeted] ${alias_name}: could not read the alias deps; building the alias under its own budget instead: $(cat "${alias_dep_stderr}")"
      alias_dep_lines=""
    fi
    rm -f "${alias_dep_stderr}"
    while IFS= read -r alias_dep; do
      [ -n "${alias_dep}" ] || continue
      alias_deps+=("${alias_dep}")
    done <<< "${alias_dep_lines}"
  done
  # This build has no timeout of its own: it is the compile the suite budget
  # must not pay for, and the job's own limit bounds it. When it fails, the run
  # is marked failed and every alias still runs under its budget, where dune
  # builds whatever is missing. Stopping here, as `set -e` would, left the other
  # suites of the dispatch without a verdict.
  if [ "${#alias_deps[@]}" -gt 0 ]; then
    log "[targeted] dune build ${alias_deps[*]} (prepare alias dependencies)"
    prepare_rc=0
    opam exec -- dune build --root . -j "${DUNE_JOBS:-2}" "${alias_deps[@]}" \
      2>&1 | tee -a "${CI_TEST_LOG_FILE}" || prepare_rc=$?
    if [ "${prepare_rc}" -ne 0 ]; then
      log "[targeted] FAIL - prepare alias dependencies: exit ${prepare_rc}; each alias still runs under its own budget"
      status=1
    fi
  fi
  selected=("${aliases[@]:first:past-first}")
  for (( i = 0; i < ${#selected[@]}; i += suite_group_size )); do
    run_group "${selected[@]:i:suite_group_size}"
  done
}
# remove_shard_executables clears _build/default/test. A selected suite outside
# it (packages/, tools/) has its executable elsewhere: drop this batch's own.
remove_outside_test_dir() {
  local i exe
  [ "${keep_list_listed}" = yes ] || return 0
  for (( i = $1; i < $2; i++ )); do
    exe="${alias_exes[$i]}"
    case "${exe}" in ''|test/*) continue ;; esac
    grep -qxF "${exe##*/}" "${kept_executables_file}" || rm -f -- "_build/default/${exe}"
  done
}
if [ -z "${batch_size}" ]; then
  run_batch 0 "${#aliases[@]}"
else
  tmp="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
  # shellcheck source=scripts/ci/test_executables.sh
  . "${repo_root}/scripts/ci/test_executables.sh"
  kept_executables_file="$(mktemp "${tmp}/masc-targeted-kept.XXXXXX")"
  # An unlisted keep list turns removal off; see remove_shard_executables.
  if dune_named_executables > "${kept_executables_file}"; then
    keep_list_listed=yes
  else
    keep_list_listed=no
  fi
  total="${#aliases[@]}"
  batches=$(( (total + batch_size - 1) / batch_size ))
  for (( batch = 0; batch < batches; batch++ )); do
    first=$(( batch * batch_size ))
    past=$(( first + batch_size < total ? first + batch_size : total ))
    shard_tag="batch $(( batch + 1 ))/${batches}"
    log "[targeted] ${shard_tag}: suites $(( first + 1 ))-${past} of ${total}"
    run_batch "${first}" "${past}"
    # Nothing builds after the last batch, so its executables can stay.
    if [ "$(( batch + 1 ))" -lt "${batches}" ]; then
      # A failed removal costs disk, not verdicts: the next batch still runs.
      { remove_shard_executables && remove_outside_test_dir "${first}" "${past}"; } 2>&1 \
        | tee -a "${CI_TEST_LOG_FILE}" \
        || log "[targeted] WARN - ${shard_tag}: removing executables failed"
      # With its cache on, Dune holds a second hard link to every executable
      # it linked, and the blocks stay until that link goes too. Size zero
      # drops only the entries _build no longer uses.
      if [ "${DUNE_CACHE:-}" = enabled ]; then
        opam exec -- dune cache trim --size=0B 2>&1 | tee -a "${CI_TEST_LOG_FILE}" \
          || log "[targeted] WARN - ${shard_tag}: trimming the Dune cache failed"
        log "[targeted] ${shard_tag}: $(df -BM --output=avail / | tail -1 | tr -dc '0-9') MiB free after the trim"
      fi
    fi
  done
  rm -f "${kept_executables_file}"
fi
exit "${status}"
