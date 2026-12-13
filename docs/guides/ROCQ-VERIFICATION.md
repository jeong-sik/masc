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

## Read the report from a workflow run

The [Rocq workflow](../../.github/workflows/rocq-proofs.yml) runs on
matching pull requests and manual dispatch. It runs the verifier tests
and publishes a single `verified.json` after verification succeeds. Open
the successful job's run and select `rocq-verification-<sha>-<attempt>`.
Check the repository, workflow revision, run, attempt and checkout commit
before trusting the artifact. For a pull request, the SHA can identify
the test merge commit. Record the reviewed branch head separately.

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
the matching checkout explicitly when starting it. Upgrade the server
before using the new TUI query. Older clients can retain their current
GraphQL selections.

In Work, open a verification request from a goal or task. Press `v`
to cycle to Rocq. The screen shows the observation time and, for
`VERIFIED`, the time of the recorded run. With live events connected,
the open tab requests a new comparison when the server detects changes.
Return to the tab or press `r` to request another comparison manually.
The client does not run the proof compiler.

### Check automatic refresh

Once the server has a workspace, authenticated readers with `CanReadState`
can check `rocq_source_observation` and `tla_source_observation` in
`/health`. Public probes omit both fields. Administrators with `CanAdmin`
can use `/health?full=1` for the cached snapshot and operator summary.
Check `full_health_snapshot` for freshness. An `ok` watcher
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
External TLC files have separate coverage in `tla_source_observation`.

The TUI uses the same path, uniqueness and count checks as the server.
It rejects a run dated after its observation. The server emits `verifiedAt`
as a whole UTC second ending in `Z`. The observation time can include a
fraction or an offset. The client compares whole seconds without rounding
the observation up.

A legacy response that omits `rocq` can still supply external entries.
Upgrade servers that reject the new GraphQL selection. If the external list cannot
be decoded, the TUI can still show a complete Rocq observation with a
separate warning. Duplicate fields, GraphQL errors and malformed proof
evidence invalidate the response. Refresh after correcting the source.

Without a pending request, use the same GraphQL field with read-state access.

```graphql
query RocqEvidence {
  verificationSpecs {
    generatedAt
    rocq {
      status problem verifiedAt coqc ocaml inputsSha256
      suites { name namespace proof extraction listed closed }
    }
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
uses the same time within a request. The external directory is scanned
only if the client requests `specsDir` or `entries`. A query that only
selects `rocq` is independent of that scan.

After hashing, the reader rechecks the report, the input roster and
file identities, then the report once more. A change to the observed
report bytes, a missing report or a failed report read at either recheck
yields `STALE` with `INVALID_REPORT`. Refresh to read the new report.
Identical report bytes are safe to republish. Replacing an input file
can require another read even when its bytes are identical.

The checks cannot detect every change between observations. A checkout
can change during or after a read. Use an immutable checkout
when comparing a release candidate. External TLA+ and TLC inputs, when
configured, have separate entries and never supply Rocq results.
