# Check a Rocq run from MASC

MASC compares a recorded verification run with the proof and extraction
inputs in the server's source checkout. The comparison answers whether
those files match. A task's review decision, the deployed binary and the
behavior of the surrounding OCaml code each require their own evidence.

## Record a run

Use a checkout containing the [suite registry](../../proofs/suites.tsv)
and its verifier. Run the following from that checkout. The report belongs
under the ignored `artifacts/` directory. Keep the directory writable only
by trusted operators. The report is unsigned.

```sh
(
  set -e
  mkdir -p artifacts/rocq
  receipt=$(mktemp artifacts/rocq/run.XXXXXXXX)
  trap 'rm -f "$receipt"' EXIT
  bash proofs/verify.sh --json >"$receipt"
  mv "$receipt" artifacts/rocq/verified.json
)
```

The command leaves the last successful report in place if it fails.
After a failed run, check the completion time before using an earlier
result. See the [verifier guide](../../proofs/README.md) for the toolchain,
what is checked, and how to regenerate changed OCaml files.

## Check which suites meet in one theorem

Run this from the checkout. It uses the same extraction checks and
disposable snapshot as the verification report.

```sh
mkdir -p artifacts/rocq
bash proofs/verify.sh --with-tests --composition >artifacts/rocq/composition.json
```

The separate `masc.rocq.composition.v2` file embeds the usual report
under `verification`. Keep `verified.json` for the server's ordinary
`--json` report. Both modes bind the bytes of `composition_report.py`.
Changing that file invalidates an older receipt.

The verifier starts from the named theorems of each `Composition.v`
selected by `Assumptions.v`. It asks Rocq for dependencies of the
statement and proof together. It resolves local module aliases and
intersects the result with the definitions explicitly named for OCaml
extraction. The verifier replays the validated imports of `Extract.v`
and asks the compiler to resolve each requested name in isolation. Each
must resolve to a distinct definition in that suite's decision module.

- `listed_composition_proofs` counts the selected theorems.
- Each `cross_suite_proofs` entry gives a fully qualified theorem,
  decision constants it depends on and their owning suites. Two or
  more distinct owners in the same theorem are required. Imports,
  inductive type references alone, separate proofs and a pair of unrelated lemmas about
  `True` do not count. An explicitly extracted type alias is a definition.
- `participating` lists suites in such entries. `components` groups
  these suites by undirected paths of shared entries. A path alone
  establishes neither causality nor a shared runtime value.
- `uncovered` lists all remaining registered suites. A nonempty list
  gives a failing exit status and a report for diagnosis. A failed
  proof or extraction check leaves no JSON to consume.

The report includes indirect uses and counterexamples. A conjunction of
two independent decisions can reference both. Check the theorem statement
for the premises and the value it connects. Check the OCaml adapter and
its tests to see where the result is used. A suite can participate
while some of its operations are outside these theorems.

## Read the report from a workflow run

A run that proves every suite publishes `verified.json`. On main this is the
`proofs` job of the [main build](../../.github/workflows/main-minimal-build.yml).
It proves all of them unless an earlier run proved the same inputs. A newer
run replaces one that still waits and proves main as it is by then, so a state
of the proofs that lasted only a few merges can go without a report.
Open the successful job's run and select `rocq-verification-<sha>-<attempt>`.
Check the repository, workflow revision, run, attempt and checkout commit
before trusting the artifact. A failed run is reported on the open
`main-health` issue, once for the same inputs.

The `rocq-proofs` job of the [PR type-check workflow](../../.github/workflows/pr-type-check.yml)
runs on matching pull requests. It runs the verifier tests and checks the
suites that the change can affect, compared with the commit the pull request
merges into (`verify.sh --since`). Its log names them. It publishes no report,
because a report speaks for every suite. Two pull requests can each pass
and not hold together; the run on main finds that. A native stack is verified
once, at its top pull request.

A pull request from or into a `release/` branch always runs this job, whatever
it changes, proves every suite and publishes the report. So does a pull
request with proof changes whose target is not main, since nothing vouches for
the proofs of its target, and one that changes the verifier tests, the workflow
or the scripts that select this job. For a pull request, the SHA in the
artifact name can identify the test merge commit. Record the reviewed branch
head separately.

A manual type-check on an unprotected topic branch compares the selected
commit to its common ancestor with main. It skips Rocq only for a nonempty
diff that leaves the verifier inputs and selection code unchanged. It reads
both trees, so a proof moved out of the inventory still counts. The server
and radio checks run as usual. A skipped job supplies no verification report.

Main, release branches, tags, protected refs and composition runs always
request Rocq. A missing comparison, a checkout mismatch or a Git failure
also keeps the proof job. To request a report even for unchanged proofs, run

```sh
gh workflow run pr-type-check.yml --ref "$branch" -f force_rocq=true
```

To include the dependency report, request it on a manual run of the
same workflow. Use main or a separate branch without an open pull
request. The [merge check](../../scripts/review/type-check-state.py)
looks at the newest type-check on the commit. A failed manual run
on a pull request head can keep automatic merging on hold even if the
ordinary checks passed. For a distinct result, use a commit that is
not the head of an open pull request.

```sh
gh workflow run pr-type-check.yml --ref main -f rocq_composition=true
```

This runs the ordinary manual checks and uses `--composition` for the
Rocq job. One compilation supplies both reports. Download
`rocq-composition-<sha>-<attempt>` for `composition.json`. Its
`verification` field is the same report as that run's `verified.json`.
Pull requests and manual runs with the option off keep their usual checks.

While any suite lacks a cross-suite witness, expect the job to fail and
keep the composition report for diagnosis. Inspect `uncovered` and the
dependencies in `cross_suite_proofs`. For example, the connector's
`SlackDestination.owner_dm_exact` relates the app and workspace checks
to Slack's description of the recipient in a direct message. It cannot
verify the response from Slack or the host's execution of those checks.
The job withholds the verification artifact for an incomplete composition.
A failed proof or extraction produces neither artifact.

A report from an untrusted change can be fabricated. For an independent
result, run the verifier in a trusted checkout. To inspect a trusted CI
report, download it into a private temporary directory. Use the same
temporary-file and rename sequence above with the contents of the downloaded
`verified.json` in place of the local command's output. The workflow never
writes a report into the running server. Check `inputs_sha256` and
`verified_at` (Unix seconds) in the downloaded file. Only `VERIFIED`
observations expose `inputsSha256` and `verifiedAt` (UTC) for comparison.
When the report is `STALE`, use the file for those values. `generatedAt`
always describes when the server made the observation.

## Inspect a checkout

The server uses `MASC_LAUNCH_SOURCE_ROOT` or its working directory.
The server account needs read access to the checkout and the report.
If the server runs from an installed bundle without those sources, select
the matching checkout explicitly when starting it. Use matching server and TUI builds.

In Work, open a verification request from a goal or task. Press `v`
to cycle to Rocq. The screen shows the observation time and, for
`VERIFIED`, the time of the recorded run. With live events connected,
the open tab requests a new comparison when the server detects changes.
Return to the tab or press `r` to request another comparison manually.
The client does not run the proof compiler.

### Check automatic refresh

Once the server has a workspace, authenticated readers with `CanReadState`
can check `rocq_source_observation` in
`/health`. Public probes omit this field. Administrators with `CanAdmin`
can use `/health?full=1`, which measures every section when it is asked and
adds the operator summary. An `ok` watcher
can observe a missing registry or a stale report. Use the query below
for the actual verification state. A lost watch must be registered and
its bindings confirmed again. Failed observation retries with backoff
and refreshes connected clients on recovery. When observation is
unavailable, check the health reasons and refresh manually.

The server watches the registry and the report path even before the
files exist. While both are regular files it also observes the verifier
programs, proof files, extracted OCaml pairs and their directory rosters.
The server uses native events on Linux and macOS. On macOS each watched
inode requires a descriptor and replacement can temporarily hold two
watch sets. If registration fails, check file access and descriptor
limits. Filesystem events may coalesce. There is no periodic scan while
coverage is active. Changes to a launch environment require a restart.

The TUI uses the same path, uniqueness and count checks as the server.
It rejects a run dated after its observation. The server emits `verifiedAt`
as a whole UTC second ending in `Z`. The observation time can include a
fraction or an offset. The client compares whole seconds without rounding
the observation up.

The TUI requires a complete `verificationRocq` result. Missing fields,
duplicate fields, GraphQL errors and malformed proof evidence invalidate
the response. Refresh after correcting the source.

Without a pending request, use the same GraphQL field with read-state access.

```graphql
query RocqEvidence {
  verificationRocq {
    generatedAt status problem verifiedAt prover ocaml inputsSha256
    suites { name namespace proof extraction listed closed }
  }
}
```

| Status | Interpretation | Next step |
| --- | --- | --- |
| `UNAVAILABLE` | The server cannot load a usable registry. | Check the source root, file permissions and registry format. |
| `NOT_RUN` | The registry is present and the server found no report. | Publish a successful run in that checkout. |
| `STALE` | The report is invalid, the inventory differs, or source reads failed or changed. | Inspect `problem`, correct the files or permissions, run verification again and refresh. |
| `VERIFIED` | The registry and the current bytes of all recorded inputs match a completed report. | Check the verification time, compiler versions and digest before citing the result. |

`listed` counts the explicit checks in each suite. `closed` counts the
compiler-indexed proofs, definitions and instances checked for assumptions.
Those counts overlap. Only a matching report provides `closed`, run time,
toolchain and digest. A malformed file cannot supply partial success.

The reader compares every report row with the corresponding registry
entry in order. The name, namespace, proof, extraction and listed count
must match. Each closed count must be at least the listed count and fit
a GraphQL integer. A report with a future timestamp or an unusable
observation clock is stale. Both timestamps must fit RFC 3339. A server
that cannot timestamp the request returns a GraphQL error. Every alias
shares the observation time and report within a request. Reading only
`generatedAt` does not access the checkout.

After hashing, the reader rechecks the report, the input roster and
file identities, then the report once more. A change to the observed
report bytes, a missing report or a failed report read at either recheck
yields `STALE` with `INVALID_REPORT`. Refresh to read the new report.
Identical report bytes are safe to republish. Replacing an input file
can require another read even when its bytes are identical.

The checks cannot detect every change between observations. A checkout
can change during or after a read. Use an immutable checkout
when comparing a release candidate.
