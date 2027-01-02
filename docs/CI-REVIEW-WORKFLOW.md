# Source review and CI

The operator's policy in `docs/constitution.xml` owns this workflow. Work proceeds
in stacked PRs: each later PR targets the preceding branch. Native Stack metadata
names the trunk and the included parents.
Review function, logic and code cleanliness independently; approve the current
head when no P0/P1/P2 issue remains and collect P3 findings for later. A reviewer
may submit GitHub APPROVE directly for the reviewed head. Record the completed
successful full run separately for Release.
Before integration check the current independent review, head, base, complete
diff and unresolved findings. A non-native branch chain lands parent first; a
native stack lands whole through its top PR.

Current-head GitHub approvals do not depend on a reviewer association or body
format. Other accounts' change requests remain visible. A later formal approval replaces an earlier
change request on the same account, but does not prove the original finding was
resolved. Before merging, the integrator reads the review and comment text and
checks the change or explanation that addresses each outstanding concern.

Every pull request runs `pr-type-check.yml`, and main requires its `changes`,
`type-check` and `rocq-proofs` checks. A push to a same-repository pull request
stops the unfinished runs of its older heads; two runs of one head both finish.
For a lower stack layer, `changes` first lists PR runs on the branch with
read-only access. If the listing includes this run, fits on one page and
only this head is active, there is nothing to stop. Otherwise a separate
macOS job repeats the lookup before cancelling older runs. The job with
write access never reads code or run identifiers supplied by the PR. On
ordinary PRs and stack tops, cleanup starts immediately so a slow selection
cannot delay it.

`changes` classifies the changed paths,
checks the changelog fragments the pull request changes, rejects merge commits
and unpinned committed secrets, and when `radio_web` is true runs the radio
add-on's receiver, installer and CLI web tests. Every other job waits for
them. They compile nothing, and an OCaml change does not run them.
Register radio tests in [radio-pr.json](../scripts/ci/radio-pr.json).
Use `web` for the tests run in `changes`, `programs` for tests that need
the built executables, `inputs` for files those tests read and `executables`
for the programs they ask.
`scripts/ci/run_radio_tests.py` runs a group. It builds `executables` for
`programs`.
The selector and both jobs use the manifest from the merge commit.
A change to the manifest runs both radio groups. It does not by itself
select Rocq. The `test_radio_*_in_ocaml.py` files run automatically.
Only the radio's own files run its tests. `radio_programs` selects the second
group for all of them, `lib/radio_*` and `bin/masc_radio_*` included. A change
to another library that those programs link does not run it: the compiler still
checks the radio against it, and the next radio pull request runs the tests.

`type-check` runs `dune build @check` for changes to build inputs.
Changes confined to the folders in `NOT_BUILD_INPUTS`
([pr_source_changes.py](../scripts/ci/pr_source_changes.py)) and edits to
the files in `NOT_BUILD_INPUT_FILES` skip compilation: no rule reads those
files, or a rule only copies or hashes them. That covers workflows, scripts and
add-ons, except what the `type-check` job runs itself (`TYPE_CHECK_STEPS`).
`NAMED_BUILD_INPUTS` lists the files in those folders that a Dune rule names,
such as the dashboard's artifact styles and `scripts/embed-setup.py`, and a
change to one still compiles. `type-check` compares that list with the Dune
files before it compiles. A `dune` file compiles wherever it is.
Python changes keep their Python suites either way. Both paths
of a move count, including the old name of an embedded file.
When `radio_programs` is true, the job also builds the radio's `executables`
and runs the tests that ask them.
A change to the radio's Python alone builds those programs and skips the tree.
A native stack is type-checked once, at its
top pull request. `type-check` compiles a pull request into main on the main
commit of the newest saved Dune cache, as `git merge` would join the two, and the
job summary names that commit. A branch that holds newer main commits keeps
them. The main build catches a disagreement with a main commit newer than the
cache. When the two conflict, or main has changed what the job runs since, it
compiles GitHub's merge commit, as it always does for a stack and a release
(`scripts/ci/pr_on_built_main.py`). `rocq-proofs` checks proofs and extracted OCaml parity
of the suites a PR can affect
when it changes proof inputs or extracted `lib/**/*_laws.ml(i)`. A change to
`scripts/ci/tests/test_rocq_*.py`, the workflow or its selector runs the
verifier's tests and the suites the PR affects. A change to the verifier under
`proofs/` checks every suite.
A native stack runs this check at the top. If the only proof inputs edited
are existing Markdown documents under `proofs/`, an ordinary PR skips the
prover after checking that both trees have regular files with mode 100644.
A PR from or into a `release/` branch proves every suite, whatever it changes.
Additions, deletions, moves, links and release branches keep the check.
The top PR also checks the target branch of the whole stack. A missing
stack target name keeps the proof check for documentation edits.
When a file under `dashboard/`, `schema.graphql`, another file its tests read or a patch its install applies
(`DASHBOARD_DIRS` and `DASHBOARD_FILES` in `scripts/ci/pr_source_changes.py`) changed, the
non-required `dashboard` job validates Relay compiler artifacts (`relay:check`),
type-checks the dashboard, checks module reachability (`check:unreached`),
checks text-size tokens (`check:text-sizes`) and phone media rules
(`check:phone-media`), lints with oxlint, and runs the tests that import a
changed `dashboard/` file or read a changed file outside it. A native stack runs
it once, at its top. Changes to `schema.graphql` or under `tools/alphatex/` do
not select the dashboard tests that read them. Three tests read `lib/`,
`addons/` or `scripts/` as a folder. A change there selects them only when the
job already runs. For a file outside the dashboard, keep its whole relative
path in one literal on the line where it is resolved. For example,
`dashboard-bundle-preload.test.ts` names `../../lib/build_commit/probe-commit.sh`
relative to the test directory. The selector cannot follow a path assembled
from a repository root and a second string. Directory entries match their
contents. File entries match only that file.
When a file under `tools/design/`, `addons/design-studio/`,
`.github/actions/check-design-engine/` or `scripts/build-design-studio.sh`
changed, the `design-engine` job runs `pnpm --dir tools/design typecheck`,
bundles the engine via `scripts/build-design-studio.sh`, installs system CJK
fonts, verifies sandboxed Chromium startup and runs `pnpm --dir tools/design test`;
a native stack runs it once, at its top. The manual `design_engine` input on
`pr-check.yml` runs the same action without OCaml or Rocq jobs.
The `changes` job passes every changed path to the Dune suite selector,
including deletions and both names of a move. It reads the diff once, keeps
paths in a NUL-delimited file and shares one checkout with the radio tests.
Only the optional `targeted-ocaml` job needs a second runner for these suites.
When a change into main reaches more than 60 suites (`WIDEST_SELECTION` in
`scripts/ci/pr_targeted_suites.py`), the job runs the ones the PR edits, the ones
whose Dune stanza names a file it changes, and the ones declared for its modules.
The job summary gives both numbers and the log of `changes` lists every selected
suite. Main runs all of them at set times. To run the rest on the branch first,
name them in a `test.yml` dispatch.
At the top of a native stack targeting `main`, the diff starts at the commit
GitHub merged the lowest remaining layer into. The selector follows first
parents through the two-parent layer merges to the first single-parent
commit on squash-only main. The stack size includes merged layers and bounds
this walk. The top merge must contain the event's PR head. A PR targeting
a feature branch must also have a lower layer merge. A mismatch or an
incomplete walk fails `changes`. When both layers move together, the event's
`base.sha` can still name the previous lower head. The checkout supplies the
lower layers. The payload's `stack.base.sha` can also predate this merge and
remains the comparison point for other or unnamed targets. Lower layers
skip selection and execution. A layer split out for independent delivery
needs a fresh selection against its own base to obtain a standalone result.

GitHub can open several PRs before it registers their stack. On the first
attempt of a same-repository opening against a feature branch, the selector
can look up the PR once. If the head and base still match and the PR is now
the top of a stack targeting main, it checks the complete merge history
above. A plain two-parent PR merge directly onto its base keeps its own diff.

An opening without stack metadata still selects its own checks. A lower
layer only shares the top's type, proof, dashboard, engine, OCaml test and
AlphaTex jobs when the top's `changes` job has succeeded for the same ordered
list of layer heads. The job summary links to that run. The top can still
fail its checks. Review its final result before merging the stack. Missing
evidence, an API error, a changed layer or a retry leaves the local selection
in place. A new bottom PR against main still uses ordinary PR selection.

The Python checks in `pr-python-bin-free.yml` run for installer, script, test
fixture, configuration, add-on, proof, sandbox compiler, TUI protocol or
workflow inputs selected by `pr_source_changes.py`. They also support manual
dispatch. A skipped job provides no test result.
`changelog-fragments.yml`, `pele-install.yml` and
`review-script-tests.yml` run only when their own paths change. No workflow runs on a push to a branch
other than main, or on a tag push.

PR type-check calls `alphatex-native.yml` for changes under `tools/alphatex/`,
to that workflow or to `scripts/build-alphatex-linux.sh`. On a registered
stack, only the top PR runs it. The diff includes the lower layers even when
the top layer only edits documentation. The selected macOS job now belongs
to the PR workflow that automatic merge waits for. For a full manual run,
dispatch `alphatex-native.yml` directly.

Each of these PRs runs the JavaScript suite on macOS. The Swift probes there and
the Linux job run when the diff touches the native programs, what compiles them
or `test/helpers/` (`ALPHATEX_NATIVE_DIRS` in `scripts/ci/pr_source_changes.py`),
and on a PR from or into a release branch. The probes also import modules from
the package root. A change to those alone is tried on main once a day.

The native step holds one CoreMIDI client while Bash runs the Swift probes.
It creates no ports or endpoints. This keeps MIDIServer alive while the next
probe compiles, even when the previous probe closed the last client on the
runner. Each probe still creates and closes its own resources. A client
startup error or a failed test fails the step.

The operator-authorized `main-minimal-build.yml` runs on main at minutes 7 and
37: it builds the server, TUI and deployment preflight
executables in one Dune invocation, type-checks the whole tree with
`dune build @check`, and verifies and builds the dashboard (`relay:check`,
`typecheck`, `check:unreached`, and `vite build`).
Successful non-documentation input fingerprints skip toolchain setup and build;
the summary names the actual previously built SHA, and a skip is not compilation
evidence for a newer SHA. Existing opam caching and a shared Dune cache reduce
repeated work. Each main build saves the Dune cache that a pull request's
type-check and selected suites start from.
Its `proofs` job proves every Rocq suite unless an earlier run proved the same
inputs, since a pull request proves only the suites it can affect.
Builds are serialized without cancelling the active build. Merges between two
ticks share one run, so a commit can go without a run of its own.
Scheduling may be delayed; this does not guarantee a build within 30 minutes.
This observation does not approve a PR or replace full Release/Tag checks.
A `workflow_dispatch` run targeting a branch other than main executes as a
proof run without reading or saving a main build receipt or filing a
main-health issue.

PR type-check calls `firecracker.yml` when a change touches the Firecracker
launcher, or the server modules, shim or proxy that work with it
(`FIRECRACKER_PREFIXES` in `scripts/ci/pr_source_changes.py`). It boots a guest
on KVM and runs a Keeper in it. main tries it once a day as well. For another
ref, dispatch `firecracker.yml` directly.

The operator-authorized `main-scheduled-checks.yml` tries on main what a pull
request leaves out: every OCaml suite four times a day, unless the last run
passed on the same commit, and once a day every dashboard screen in Chromium and
WebKit, every dashboard test, the Swift and ALSA probes of the music terminal
and a Firecracker guest. Failures and cancellations go to the open
`main-health` issue. The report for OCaml includes
a comparison against its last passing commit when available.

Ordinary behavior verification dispatches `test.yml` with explicit suites.
Prefer short, lightweight checks; about
two minutes is an example of their size, not a fixed cap, job timeout or pass/fail
boundary. Existing stalled-job and runner hang guards are separate resource
safeguards. Incomplete or skipped coverage is never a successful build or test
result.

Choose the failure a test must catch before choosing a suite. For example,
reject a submission, submit a revision and read back both decisions in
the task history after accepting the revision.
Keep a separate test for a write failure or a race that this sequence cannot
reproduce. Remove a lower-level check once the same fault breaks the feature
test. A refactor that preserves the outcome should leave the test intact.

Continue independent source review while checks run. Before adding a PR
check, look for distinct P0/P1 failures it would catch before merge. Trace
the failing head to the diagnosis, fix and passing case. Count repeated
stack failures with the same cause once. Compare recovery work with runner
time, time from approval until required checks finish, and actual conflict
repairs separately. Parallel job time can overlap review and a shared file
path alone does not establish a conflict.

Choose suites that exercise the change. For edits under `config/tools/`,
include `test_tool_definition_toml`. It loads the same immutable
`Tool_definition_embedded.tree` used at startup. Building that tree through
`Tool_definition_toml.load_tree` checks every shipped tool, including its
required `domain` from `Tool_domain.all`. The domain is inventory metadata.
It grants no permissions and adds no parameters to a model's schema. The
2026-10-19 regression (#44011, a bad `[[tool.items]]` key that killed
`main_eio`/`masc_tui` at boot while syntax checks stayed green) is the reason:
the guard existed, but no review path ran it.

Native GitHub Stacks use REST `stack` metadata and the [stack workflow](guides/NATIVE-GITHUB-STACKS.md). Merge a native stack whole, once, through its top PR; never merge it layer by layer from the bottom. The asynchronous merge endpoint on the top PR includes every open PR below it. Inspect and approve every included head; do not treat a non-main direct base as a blocker or manually retarget a native stack. A leaf source-review PASS does not certify its downstack.

For a remote-SSH shim compatibility failure, `linux-x64-probe.yml` also accepts
the explicit manual targets `exec-shim-linux-arm64` and `exec-shim-linux-amd64`.
Pass a full `candidate_sha` and dispatch from a ref containing those targets.
Only the chosen architecture builds, using the release's static-musl builder
on a matching native Linux runner. Only the probe driver file is checked out
from the workflow ref, so its nested checkout adds no second Dune package;
the shim and compiler recipe come from the candidate checkout. The artifact
includes binary checksums, both source identities, and an actual framed payload
that loads `env_file`, alongside the version probe. This establishes candidate
shim/config execution; SSH transport, bootstrap installation, Keeper behavior,
release verification and production deployment remain separate evidence.
With `exec_shim_notices` set, the probe also writes the shim's license notice
archive (`masc-exec-shim-licenses-linux-<arch>.tar.gz`) the way the release build
does; the candidate's `build-shim.sh` must accept `--notices`.

To run standalone radio Python tests, give the manual workflow a full
commit SHA and filenames in `addons/tests`. The workflow ref supplies the
job definition. The selected commit supplies the packages, runner and tests.

```sh
gh workflow run pr-check.yml --ref main \
  -f radio-source-sha="$(git rev-parse HEAD)" \
  -f radio-python-test=test_radio_shift_log.py
```

Push the selected commit first. The job logs its checked-out SHA. It installs
the pinned radio wheels on Ubuntu and fails on a skip, an empty suite or a
test failure. For a standalone file that also uses the station host, add
`-F radio-programs=true`. The job builds the `executables` listed in that
commit's `scripts/ci/radio-pr.json` and puts them first on PATH during the
selected tests. The toolchain setup action comes from the workflow run's
commit in `.toolchain-ci`. The selected source stays at the workspace root,
so the action can disable toolchain cache writes for a different checkout.
The Dune cache is read-only. Without the flag the job skips the extra
checkout, toolchain setup and compilation.
Use the PR workflow for `*_in_ocaml.py` and tests listed under `programs`
in the same manifest.
For tests that exercise audio, add `-F radio-audio-tools=true`. This installs
ffmpeg and ffprobe for this run and keeps the rule that every test must run.
Select several files with a comma between names. The job checks every name
before starting any test. It installs the wheels once, starts a fresh
interpreter per file and reports failures after running the full selection.

```sh
gh workflow run pr-check.yml --ref main \
  -f radio-source-sha="$(git rev-parse HEAD)" \
  -f radio-python-test=test_radio_listening.py,test_radio_web.py \
  -F radio-audio-tools=true
```

The other job is the workflow ref's credential scan. Neither job supplies a PR
check or a proof report for the selected SHA.

To check dashboard work on a branch without starting Rocq, the server build
or the radio tests, use the manual workflow on a ref that includes the action.
Pass the full lowercase SHA of the commit to compare against.

```sh
gh workflow run pr-check.yml --ref "$branch" -f dashboard_since="$base_sha"
```

This runs the credential scan and the same [dashboard action](../.github/actions/check-dashboard/action.yml)
as a PR. It checks Relay, types, module reachability, layout and lint, then
runs tests related to added or modified files and to changed files outside
`dashboard/` that a test reads. An invalid or unavailable base
fails the dashboard job. Omitting the input skips it. The manual result does
not count as the PR's `dashboard` job. Dispatching `pr-type-check.yml` still
requests the server and radio checks even with `dashboard_since` set.
On a topic branch the proof check compares the selected commit with its
common ancestor with main. Use `-f force_rocq=true` to verify unchanged proofs.

With `native-tui-source-sha`, `pr-check.yml` also offers an
exact-source macOS TUI artifact and focused behavior checks. The default native
scenario is `detail-ownership`; `workspace-files` packages its matching server
and checks Git file discovery, workspace ownership and file confidentiality.
It has no PR, push or scheduled trigger. Request it deliberately
when that coverage is needed; it does not grant merge permission.

`test.yml` runs on explicit dispatch and as the optional `targeted-ocaml` job of
`pr-type-check.yml`, which passes the suites a pull request's changes select.
Run full stack regression manually when the combined changes warrant it.
Select the top branch in `test.yml` and leave `suite` empty. Record the SHA and
run URL. Stack size does not trigger a full run; the scheduled ones test main. Release
candidates still need every stage of `release-candidate.yml` at the candidate SHA.
After a restack, two runs can check the same PR merge ref and merge commit.
At the top of the stack, the first attempts of these `synchronize` runs queue
their `changes` jobs together. Either run can select its tests first.
Each run keeps its own required checks.

For same-repository stacks targeting main, `type-check` jobs for one
merge ref, commit and diff base also run in sequence. The second job installs
its own dependencies. It compares the checkout, diff base, runner image,
architecture, opam packages and compiler configuration with those of the
job that finished first. GitHub reports the digest of the single
uncompressed input file. The job reads only artifact metadata.

Both the earlier job and its actual `dune build @check` step must have
succeeded. The second job links that run in its summary. When the PR
selects the radio program tests, each job first installs the pinned wheels.
The jobs also compare Python and pip versions and the sorted hashes of the
wheels that pip installed. Only the same completed build with one successful
radio program test step can supply both results. A missing, skipped or
unfinished step means the second job compiles and runs the tests itself.
The radio web tests in `changes` still run separately.

An incomplete lookup, a missing or different input file, a retry, or a
third run means compiling again. A reused check cannot supply another
result. A failed build or a runner with another image version can
therefore lengthen the time to the final verdict. Manual runs, ordinary
PRs and release branches compile independently.

Once one `changes` job succeeds, the other can use an OCaml suite, dashboard
job, Design Studio engine job or full Alphatex stack job queued, running or
successful for the same comparison base. A browser-only Alphatex run cannot cover a stack. A job reporting
a failed suite selection cannot stand in for a test. The `changes` summary
links the run doing the work. A skipped copy has a separate name so the merge
sweep still sees the selected job's result if it fails later.

For a same-repository stack targeting main, the top PR can also share
the Python tests that run without a compiled binary. This applies only
to first attempts of stack updates outside release branches. The merge
ref, merge commit and comparison base must match. The other run must
show one queued, running or successful job from the called workflow.
The skipped caller named `binary-free` cannot cover another run.

The lookup uses `actions: read`. Missing, skipped, failed or ambiguous jobs
are checked again. If GitHub has yet to list a test, both runs can start it.
If a reused job is cancelled or fails after the lookup, rerun all jobs of
the run that skipped it to run its tests independently. Manual dispatch
and reruns always run the selected checks themselves.

For changes outside the build and radio inputs, `changes` first checks out
the Dune declarations, their `.inc` files and the selection scripts. It checks
the tracked Dune paths and uses the same dependency rules as the full selector.
It can omit the full checkout only if no module changed and no rule names a
changed path. This includes deleted paths. A named file, a missing declaration
or an unreadable include sends the decision to a full checkout. A dashboard
change still gets its own dashboard checks.

A PR run refuses an empty `suite`, which means the full suite. On a PR, an empty
selection starts no test job. If selection fails, the optional
`targeted-ocaml` job fails before setup. Check the checkout and selection
steps in `changes`, then rerun all jobs. A checkout failure also fails
`changes` when the required radio tests need that checkout. The full checkout
and selection each have a two-minute limit. The declaration checkout and its
probe each have a one-minute limit within the existing job timeout.

A suite is selected when its own source changed or when it uses a changed module.
Its sources are its driver and the modules of the same Dune stanza that the driver
reaches, so a suite split into modules is selected as one file would be.
A suite a rule of `test/dune` runs without an OCaml driver, in Python, Node or a
shell, is selected when a file the rule names in `(deps ...)` changed. OCaml
suites also run when a declared script, HTML page or stylesheet changes.
For `source_tree` and `glob_files`, Git's changed paths determine the file type
even when the file was removed. Shared prompt data alone selects no suite.
A constructor with the module's name is no use of it, and a change under
`test/deps`, the fixtures suites share, selects no suite by itself: `type-check`
compiles every suite that uses them.
An empty `suite` runs the full root `@runtest`. Named suites run on the targeted
path. On PRs, `workflow_setup` in `scripts/ci/targeted_suites.py` combines the
host requirements of the selected suites. Declare a new dependency there
using the name printed by the selector, including the directory for nested
suites. Presentation tests also need native media tools and the managed
parser tests. The real Codex boundary skips cases without its pinned CLI.
Manual runs accept paths and aliases, so they always prepare native media,
presentation inputs and pnpm. Manual targeted runs also install Codex. The
full run keeps Codex off PATH because a failed run left `/tmp/.git` for
unrelated suites (run 50627606397).
The full path always builds the Keeper sandbox image. A targeted run builds it
only when one of a selected suite's sources names `live_sandbox_image_tag` or
`MASC_TEST_ALLOW_REAL_DOCKER`.

Full type checking, release
profile, dashboard, behavioral suites and distribution/installation
verification belong to `release-candidate.yml` at Release/Tag. Release publication
uses `release.yml` with an existing version tag, `rc_run_id`, and explicit
`publish=true`. The tagged commit must match the latest successful complete candidate run.
Here complete candidate verification means full type/compile, installation on the supported platforms and every suite in the versioned essential behavior manifest. It
does not mean repository-wide regression. Artifact publication and production
readiness are separate claims: production-ready also requires every quantitative
fleet, continuity, performance and Agent Core verification gate.
The publication job verifies its receipt and artifact checksums and uploads the
existing distribution; it does not rebuild or rerun tests. A publication run is
not full verification evidence for approval or merge. Development and release-profile OCaml type checks share
one toolchain job. The small `release-behavior.yml` workflow runs the explicit
[`release-essential-v2` selection](../config/release-behavior.json), not root `@runtest`.
The receipt records the profile, exact suite list and manifest SHA-256; publication
rejects a missing or different selection even when the behavior job is green.
There is no known-failure exemption list. Every selected suite must pass.
The behavior lane runs product suites. CI/review, build-checker and evidence-validator self-tests are not part of the test suite. The optional credential check runs the scanner directly against the tracked tree.
The release behavior lane prepares neither presentation tools nor the broad
sandbox image; `test.yml` prepares them as described above. The dashboard is
built once with the production configuration and shared by all native targets;
type checks and dashboard payload-consumer tests stay in their own job. That
job exercises Goal, schedule, turn-record, verification, portrait, lifecycle and
memory behavior directly; test selection does not scan backend source strings.
Installer script tests run once on Linux in the distribution
job and once on macOS with stock Bash and BSD utilities;
each supported native target still builds and verifies its shipped binaries
and installation. Native files are uploaded after installation validation;
early unverified duplicates and the separate fixture-preview bundle are omitted.
The release behavior selection uses isolated fixtures; full regression builds its own sandbox image where required.
The behavior lane prepares its sandbox image directly from the checked-in recipe
before testing; it does not build the server just to print that recipe. BuildKit
reuses the sandbox's document/media package layers through an architecture-scoped
GitHub Actions cache. Recipe or resolved base-image changes rebuild affected
layers; `pull` checks the base tag on every run. The full path reuses its shim
Buildx builder, while a targeted run that builds the sandbox image sets one up
without preparing the shim.
Native PDF, presentation and video suites still need host tools. Those packages
are installed separately with `--no-install-recommends`; this omits optional
packages, not required dependencies. All real media checks remain enabled. The installation lane still tests the embedded recipe through the release CLI.
The dashboard build helper owns dependency installation, so its caller does not
install the same dependencies a second time.
Behavior and Linux installation share the static shim builder recipe and its
architecture-scoped GitHub Actions image cache. The image contains the compiler
and dependencies, not a previously built shim: each consumer still builds the
current source. Full behavior prepares it before the suite so a Docker transport
test does not occupy a Dune worker while bootstrapping OCaml. Cache misses build
the same recipe; cache export failure does not change the verification verdict.
Cold jobs can still prepare concurrently, and cache visibility follows GitHub's
branch rules. This is reuse of preparation, not measured RC speedup or reuse of
another commit's release artifact.

The `rocq-proofs` job of `pr-type-check.yml` checks proof inputs and OCaml
extraction parity. See [Rocq verification](guides/ROCQ-VERIFICATION.md) for
manual selection and the reports each run produces.
Specialized host and packaging proofs remain manual.

### Run behavior locally before submitting a repair

```bash
opam exec -- bash scripts/run-release-behavior.sh
```

Use the candidate checkout and its pinned dependencies. The command uses the same
selected runner as RC and preserves each suite's declared environment/dependencies.
GNU `timeout` (or `gtimeout` on macOS), Python,
ripgrep and the OCaml test dependencies must be available. A local result records
its platform and candidate; it does not substitute for a different platform's RC.

The targeted runner runs every suite through a Dune alias, 25 aliases to one
`dune build`, because starting Dune takes longer than most suites run. A group
that exits 0 is done. Otherwise each of its aliases runs again alone, which
names the one that failed or hung; the run still fails when a group failed and
every alias then passed alone. The 600 s budget applies to each `dune build`, so
a group whose suites add up to more than that also runs one by one, without
failing for it. An OCaml suite runs
as the nonrecursive `@@DIRECTORY/runtest-NAME` alias that Dune generates for each
named test since 3.20, below this repository's 3.22 minimum (see the
[Dune test reference](https://dune.readthedocs.io/en/latest/reference/dune/test.html)).
A script suite declared as `(rule (alias runtest-NAME) (deps ...) (action ...))`
runs as `@runtest-NAME`. Dune owns the stanza's `setenv`, the directory's `env`,
every dependency expression and the working directory, so a targeted run reads
the same environment as the root `@runtest`.
Before the per-suite timeout starts, the runner builds the selected OCaml
executables and the targets `scripts/ci/alias_prebuild_deps.py` names: the
literal paths in the stanza's `(deps ...)` and any `%{exe:...}` or `%{dep:...}`
its fields name. The alias itself still runs inside the timeout.
A suite whose body really hangs therefore still ends as `TIMEOUT`, and one whose
body only needed compiling reaches `Ran N tests` instead of spending the whole
budget on the build. If the reader fails, the run names the alias, prints the
reason and falls back to building the alias inside its budget. A name that no
rule or test stanza carries is such a failure; it is not read as a stanza without
deps. If the preparation build itself fails, the run ends non-zero and every
alias still runs inside its own budget. A misread can only move compile time
into or out of the budget, because Dune still evaluates the action.

Reading a run's own log needs a writable cache directory. `gh run view RUN --log`
writes under `$HOME/.cache/gh`, so on a lane whose home is read-only it fails with
`mkdir /home/opam/.cache/gh: read-only file system` before fetching anything — an
error that looks like "the log is unreadable" but is only the cache path. Set
`XDG_CACHE_HOME` to a writable directory for the read, for example
`XDG_CACHE_HOME=/tmp/ghcache gh run view RUN --log`. A review that says a log line
could not be read should name which of the two failed: the fetch or the cache.

`test.yml` sets `TARGETED_BUILD_BATCH`, so a selection larger than one batch is
built and run a batch at a time: after each batch the runner removes the test
executables no dune file names, as the sharded full run does. Without it a
selection of several hundred suites fills the runner's disk while linking. A
local run leaves the variable unset and removes nothing.

The release selection covers Keeper turn interrupt, chat HTTP/delivery identity,
MCP Task lifecycle and verification submission,
durable chat storage, Goal verification,
Memory continuity and the Schedule store's upgrade-sensitive format. Native
installation, server boot and dashboard payload consumers retain their existing
release jobs. Review changes to this list against the release's public claims.
TUI screen text, layout and row order are not release behavior, so the selection
contains no PTY scenario.

DOS/Play, voice, presentation generation and the remaining broad feature/visual
regressions run on main in `main-scheduled-checks.yml`, and on another ref through
explicit `workflow_dispatch` on the full Test path (`suite` empty in `test.yml`). They are not silently skipped inside a run that
claims full coverage. Reproduce a behavior failure locally, fix it and pass the
same scenario before submitting another candidate; RC is the integration check,
not the first debugging loop. Historical receipts retain their original scope.

Prefer short, focused checks.
Only an actual successful completion is build evidence.

A source review does not establish a CI result; Release admission still
requires its current-head full verification evidence.

CI catches concrete functional, compilation, schema, credential or resource
failures. Bulk source-style lints, prose rules, byte inventories, historical counts
and recursive checks about other checks are not release gates. Feature work
continues while verification runs; agents do not watch, wait or repeatedly poll.

To publish a verified candidate after creating its version tag, use the same
commit's completed full RC run:

```bash
gh workflow run release.yml --ref vX.Y.Z -f rc_run_id=RUN_ID -f publish=true
```

The current-attempt receipt and the run's assembled distribution must remain
available. A failed-job rerun can reuse installation artifacts from an earlier
successful job in the same run. The exact RC-checked release body travels with
the receipt and is not regenerated at publication. Missing or expired artifacts require another RC; rebuilding inside the
publication job would no longer publish the bytes that were verified.

## Generate dashboard Relay files on GitHub

Commit your query and push its branch. Use a trusted source commit in
this repository. The manual job runs its dashboard dependencies and
generator on a hosted Ubuntu runner with read-only repository access.
It runs only when you supply `dashboard-relay-source-sha`.

```bash
source_sha=$(git rev-parse HEAD)
gh workflow run pr-check.yml --ref main -f dashboard-relay-source-sha="$source_sha"
```

Use the run URL returned by the command. After the job passes, run
the following from the same clean worktree. Set `run` to that run ID.
The artifact name includes the attempt so a retry selects its own patch.

```bash
(
  set -eu
  attempt=$(gh run view "$run" --json attempt --jq .attempt)
  mkdir -p .tmp
  out=$(mktemp -d .tmp/relay.XXXXXXXX)
  gh run download "$run" -n "dashboard-relay-$source_sha-$attempt" -D "$out"
  test "$(cat "$out/workflow.sha")" = "$(gh run view "$run" --json headSha --jq .headSha)"
  test "$(cat "$out/source.sha")" = "$source_sha"
  test "$(git rev-parse HEAD)" = "$source_sha"
  test -z "$(git status --porcelain)"
  git apply --stat --allow-empty "$out/relay.patch"
  git apply --check --allow-empty "$out/relay.patch"
  git apply --allow-empty "$out/relay.patch"
  git status --short
)
```

`workflow.sha` identifies the workflow revision. `source.sha` identifies
the dashboard input. The patch includes new, changed and removed Relay
operations and the persisted document list. It is empty when the files
are current. Review the resulting files before committing them. The PR
checks still validate the committed files.

## Generate TUI GraphQL modules on GitHub

Commit the changed ATD schema and push it to a branch in this repository.
On a hosted Ubuntu runner the manual job verifies that the generator matches
the workflow revision, regenerates the client, runs its `--check` and
reapplies the patch to the input tree. It refuses a different generator or
a symbolic link in the selected paths. Choose a trusted workflow revision
containing the same generator if the generator itself changed.

```bash
source_sha=$(git rev-parse HEAD)
gh workflow run pr-check.yml --ref main -f tui-graphql-source-sha="$source_sha"
```

After the job succeeds, set `run` to its run ID. Use the same clean worktree.

```bash
(
  set -eu
  attempt=$(gh run view "$run" --json attempt --jq .attempt)
  mkdir -p .tmp
  out=$(mktemp -d .tmp/tui-graphql.XXXXXXXX)
  gh run download "$run" -n "tui-graphql-$source_sha-$attempt" -D "$out"
  test "$(cat "$out/workflow.sha")" = "$(gh run view "$run" --json headSha --jq .headSha)"
  test "$(cat "$out/source.sha")" = "$source_sha"
  test "$(git rev-parse HEAD)" = "$source_sha"
  test -z "$(git status --porcelain)"
  git apply --stat --allow-empty "$out/tui-graphql.patch"
  git apply --check --allow-empty "$out/tui-graphql.patch"
  git apply --allow-empty "$out/tui-graphql.patch"
  git status --short
)
```

Review the generated query and mutation modules under `lib/masc_tui/protocol`
before committing. An empty patch means the generated modules already match.
This job runs only with `tui-graphql-source-sha`. The existing PR checks still
validate the committed client.
