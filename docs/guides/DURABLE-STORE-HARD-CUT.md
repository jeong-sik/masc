# Resolve stored-state deployment refusals

`install-local-build.sh` checks `runtime.toml` and replaces local binaries; it
does not scan stored history or restart the server. Its cost should not grow
with every retained conversation, provider input or original request. Local
installation is not a stored-state compatibility verdict.

Before deploying a storage-format change onto existing state, stop the writers
and run the candidate build's explicit audit:

```sh
_build/default/bin/deployment_preflight_helper.exe validate-stores \
  --base-path /path/to/workspace
```

`scripts/check-runtime-deployment-preflight.sh` still runs this audit as part of
the full deployment gate under the workspace writer lease. The container
entrypoint uses that gate. Before asking a running server to stop, `masc restart`
uses the replacement build to read the stores whose policy can refuse boot.
On refusal it reports the files and leaves the server running. It also judges
the Keeper settings of the `runtime.toml` the replacement would load, as that
boot judges them, and a setting boot would refuse leaves the server running. The scan observes
the state at that moment while writers are active. Boot checks again under the
workspace lease. The full audit remains an explicit command and also covers
`Preflight_only` stores. A refusal that offers `--accept-store-quarantine`
names the stores the flag moves. It also names the stores the flag leaves in
place for this audit: the `Preflight_only` stores and the Lane Add-on records.
These checks leave stored data where it is.

`masc restart --accept-store-quarantine` accepts such a refusal in one command.
It asks the running server to stop, lists the refused files and starts the
replacement with the flag. The replacement's boot reads the stores again under
the workspace lease and moves aside what it cannot decode then, so its log
names the files it moved. A store that cannot be read at all still leaves the
server running. A file that cannot be moved aside is found only by that boot:
it refuses, no server is left running, and restart exits 1 with the end of the
log. Repair what the log names and run the command again; with no server
running it starts one.

An incompatible `Preflight_only` queue or journal can block Memory writes or
Librarian progress after the server is already running. The installer does not
detect whether a build changes a stored format. When stored-data readers change,
run the explicit audit; a successful local install does not rule out these failures.

`rows` is the number examined by a store;
`refused` is the number that its current reader rejected. The final error sums
refusals across stores, not just the last lines printed. A store with
`refused=0` needs nothing because another store failed.

Each store prints `scan_started` before reading and `scan_elapsed_s` when the
read returns, followed by its row/refusal report. Large histories can take time
between those lines. Original-request body decoding is reused within one scope
scan only after freshly read bytes exactly match a previously verified body;
records, scope listings and body bytes are still read on every request. Changed,
missing or unreadable bodies receive the current decoder's refusal. This reuse
does not persist between scope scans or installations.

The helper reads one store after another in its own process. `--jobs N` reads
up to N stores at once, each in its own process. A store's `scan_started` line
prints when its read begins. Its `scan_elapsed_s` line and report print in
store order, after the reports of the stores before it, whatever N is.

`scan_failed` means the scan could not complete; it is not an empty store.
`first refusal` is one example, not an inventory of every affected file.
`on refusal` describes what the running server does with such a row.

## Undecodable stores at boot

The executable enforces its own durable-store policy during owner initialization,
even when started directly without running the deployment preflight first.
`Keeper_durable_store.reader` owns the policy; `Keeper_store_boot_reconcile.examine`
and `admit` run before Keeper loops start and before `/health/ready` turns ready
(`/health` liveness alone does not certify completed startup).

| Store | Executable startup behavior | Recovery boundary |
| --- | --- | --- |
| Keeper metadata | `Refuse_boot` | Preserve identity and task bindings. |
| Current Memory OS snapshot | `Refuse_boot` | Preserve the Keeper's current memory. |
| Official-client session binding | `Refuse_boot` | Preserve the original vendor session binding. |
| Event queue snapshot and transition WAL | `Refuse_boot` | Read the pair with the queue's production decoder; retain both on refusal. |
| Goal store | `Degrade_typed` | Report unreadable state once at boot; goal readers and writers retain typed unavailability. |
| Gate pending snapshot and log | `Preflight_only` | Deployment validates snapshot and log replay; runtime Gate installation reports an unavailable queue rather than an empty queue. |
| Board attention partitions | `Preflight_only` | Deployment validates the production partition ledger; process-start recovery refuses unreadable evidence and preserves it. |

The `Preflight_only` rows above are representative examples; `Keeper_durable_store.reader` defines the full `Preflight_only` store inventory validated by `validate-stores`.

When any `Refuse_boot` file fails to decode with the current build, startup
exits `1` without touching the file and logs one line per refused file. Two
recovery paths exist:

1. **Repair or restore the files**, confirm with
   `masc-deployment-preflight-helper validate-stores --base-path=<base>`, and
   start again to preserve existing state.
2. **Quarantine refused boot stores once** with `--accept-store-quarantine` (or
   `masc restart --accept-store-quarantine` while a server is running). Each
   refused `Refuse_boot` file moves to `<path>.rejected-<timestamp>` (kept as
   bytes) and that Keeper starts with an empty store. For a Memory snapshot the
   refusal also says whether that Keeper's Memory reads on from where it was,
   has a model read its whole turn log again, or stays stopped (see
   [Keeper Memory recovery](KEEPER-MEMORY-RECOVERY.md)). This flag is strictly
   one-shot — do not put it in a launcher. It never moves `Preflight_only`
   stores or Lane Add-on records (run `validate-stores` first to find those),
   and it is refused if a store is left in an unrecoverable publication state.

For an event queue, snapshot and transition WAL move together: quarantine first
writes `event-queue-quarantine-v1.json` in the Keeper's runtime directory with
both original identities and rejected destinations. If interrupted mid-move,
boot, preflight, and queue access continue refusing at that record; keep the
record and both files, resolve the filesystem obstacle, and rerun with
`--accept-store-quarantine` to finish the recorded moves.

Deploy preflight reads `Refuse_boot` and `Preflight_only` stores (plus Lane
Add-on records under `.masc/lane-addons`); executable boot checks `Refuse_boot`
and `Degrade_typed`. For Gate, a successful process start does not guarantee
approval authority is usable: if `install_persistence` fails, `/health?full=1`
reports `keeper_hitl_gate` unavailable — preserve snapshot and log together and
never clear the approval queue merely to get a healthy status. Checkpoint
loading stays outside the startup inventory: a parse error, newer version, or
read error fails only that Keeper's context preparation with a typed error
instead of replacing unreadable state with an empty checkpoint.

## Fresh state

A build reads only the stored format it writes. State in an earlier format is
not read, converted or migrated. The change that alters a format says what is
no longer read and what to delete in its **Fresh state required** entry in
`CHANGELOG.md` or `changelog.d/`.

1. Stop every server and other writer for the workspace.
   `masc stop --base-path /path/to/workspace` asks the workspace's server to
   stop and returns 0 once no process holds the workspace lease
   ([stopping the running server](server-startup-ownership.md#stopping-the-running-server)).
2. Resolve any [Lane Add-on binding refusals](#lane-add-on-bindings) first.
   A `recovery` line asks you to preserve and check the original. For a
   confirmed reset, remove only the paths the entry names from the active
   store. A Lane Add-on `fresh state` line groups paths in the required
   order. Keep a copy outside the store before making changes.
3. Run the candidate's `validate-stores` again. Every store passes.
4. Install and start the server.

Run the helper from the build being installed, against the workspace the
installer prints:

```sh
_build/default/bin/deployment_preflight_helper.exe validate-stores \
  --base-path /path/to/workspace
```

## What goes with each store

### Schedule ledgers

The FileSystem Schedule store holds `.masc/schedules.json`, its
`.masc/schedules.json.last-good` recovery mirror, the finished schedules in
`.masc/schedules-finished.json`, and the append-only
`.masc/schedule_notes.jsonl` note history.

Every step of an occurrence rewrites `schedules.json`, so it holds only the
schedules that can still run. A schedule that finishes moves with its wakes to
`schedules-finished.json`, in the same format and without a mirror. A ledger of
an earlier build holds both kinds; its first write in this build moves the
finished ones. An earlier build started on such a workspace runs the schedules
in `schedules.json` and does not show the finished ones that moved. When
`schedules-finished.json` cannot be read, Schedule reads the mirror and refuses
mutations, as it does for the primary. Move the file aside to go on without the
finished schedules it holds.

Readers after #55996 reject an inline
`notes` key, even when its list is empty. A readable mirror supports observation
when the primary is refused. If both ledgers carry `notes`, Schedule reads
and mutations report corruption and the files stay intact.

If either ledger still has `notes`, finish the existing #55230 cutover before
upgrading. If you already installed the new build and Schedule reports this
refusal, use the same procedure to recover:

1. Stop the workspace writers. Back up the primary, mirror and note log if
   present. Keep the current primary as the source of authority. If it is
   missing or unreadable even by the transitional build, recover the
   authoritative primary before proceeding.
2. Run a released build containing the #55230 inline import, such as `v0.83.19`,
   on that workspace. Commit a Schedule write. For example, add a note to an
   existing schedule with `masc_schedule_note_add`. A read or a no-op does not
   rewrite the ledgers.
3. Stop the writers again. Run the candidate's `validate-schedule-ledger`
   against both files:

   ```sh
   _build/default/bin/deployment_preflight_helper.exe validate-schedule-ledger \
     /path/to/workspace/.masc/schedules.json
   _build/default/bin/deployment_preflight_helper.exe validate-schedule-ledger \
     /path/to/workspace/.masc/schedules.json.last-good
   ```

   Verify that the note IDs and contents from the backed-up primary appear in
   `schedule_notes.jsonl` before starting the candidate. If the mirror still
   has `notes`, check the mirror write error and finish the rewrite in the
   transitional build before upgrading.

Older split ledgers may still have a `note_last_written_at` key. The current
reader ignores that derived value and the next schedule ledger write drops it.
The Schedule runner uses the current instance's last finished wake and the
schedule's latest committed note for its retention pass. The window is
`maintenance.terminal_schedule_retention_days`, which defaults to seven days. The runner
skips deletion on a tick when it cannot read the note log and still marks due
work. A local log must be a uniquely linked regular file.

Server maintenance attempts a separate prune every 24 hours. That prune
removes terminal schedule rows and wakes for schedule IDs that no longer
have a row, regardless of note log readability or the runner's retention
window. Both passes leave notes in `schedule_notes.jsonl`. Appending a note
writes only to that log.

### Keeper chat operation journals

The journal is
`<base-path>/.masc/keepers/<keeper>/chat-operations.sqlite3`
(`Common.chat_operation_store_basename`). Its SQLite sidecars, when present,
are `chat-operations.sqlite3-wal`, `chat-operations.sqlite3-shm` and
`chat-operations.sqlite3-journal` in the same directory. Treat these as one
store, with every writer stopped before any fresh-state removal.

The current semantic record format is
`masc.keeper_semantic_execution.v4`. Every field is written: the
`native_calls`, `gate_obligations` and `receipt_obligations` lists even when
empty, and `native_call`, `input_response_intent` and `input_branch` as `null`
when there is none. A record that leaves a field out is refused. One key is
there only when it has something to say: a request that was cancelled or failed
while its stop for an approval was only half saved has `unbound_approvals` in
its settled phase, a list that is never empty. A build from before #62682
refuses such a record. A request that left its approved work to the Keeper's
next turn has the terminal kind `handed_over`. A build from before #62858
refuses such a record. One of them is enough for that build to refuse the
Keeper's whole `chat-operations.sqlite3`. Earlier records are refused without
conversion or inferred empty history.
Both ordinary open paths check every semantic row, including settled records,
and its indexed scope, revision and phase before configuring the existing
database. Deployment preflight also reads every durable record. Refusal names
the affected scope and codec or index error; no Owner handle is returned to
perform startup settlement or accept new work.

Choosing fresh state for this journal discards the Keeper's queued, running
and settled operations, original inputs and batch-member input history,
semantic continuations, native-call history associations and trace input and
checkpoint ownership references. It does not remove the actual Core journals
under `.masc/traces/<trace>/native-executions/` or retained checkpoint payloads
under `.masc/traces/<trace>/accepted-checkpoints/<sha256>.json`. Once the
fresh journal no longer names those accepted checkpoints, a later startup
sweep may collect payloads no other journal names. Preserve the old journal,
sidecars and dependent session/checkpoint evidence together before choosing
fresh state; payloads left on disk do not restore the removed ownership or
authorize continuation. A separate fresh base path keeps the old workspace
and its ownership records intact. The #53680 **Fresh state required** entry
in `CHANGELOG.md` or `changelog.d/` describes this format change.

### Keeper turn records

Files live under `.masc/keepers/<keeper>/turn-records/YYYY-MM/DD.jsonl`. The
first refusal names the file and line. Raw-trace retention keeps only the raw
traces its most recent turn records name, so the next sweep after a Keeper's
turn records are deleted removes that Keeper's raw traces. Carried-front
recovery and request observation start from the turn records that remain.

### Official-client turn fragments

The files are `.masc/traces/<trace>/history.jsonl` and
`history.internal.jsonl`. The first refusal names the file and the byte its
line starts at. The pair is the trace's conversation history and the
Librarian's named-turn input.

### Keeper queue operations

Run `validate-stores` with writers stopped before upgrading. The snapshot
and transition journal retain their wire formats. The reader now checks
the issuer of each operation and the original event more strictly.
No conversion runs. Records that still satisfy the checks stay in place.

Two operation IDs belong to the queue. The digest is 64 lowercase hex
digits and the revision is a canonical nonnegative decimal int64.

- `turn-attempt-terminal:<revision>:<source digest>` records a completed turn.
- `schedule-cancel:<keeper>:<source digest>:<revision>` withdraws a scheduled wake for that Keeper.

Use a distinct operation ID for a new operator action. A historical
operator ID that occupies an automatic address can be refused. If the
old request and the automatic action have identical evidence, the
reader cannot recover who chose the ID. It treats the address as
automatic and rejects an external retry.

| Audit result | Files under `.masc/` | Consequence |
| --- | --- | --- |
| `keeper event queue` | `keepers/<keeper>/event-queue-v19.json` and `event-queue-transitions-v13.jsonl` in the same directory | A refusal blocks boot under the queue policy. A running Keeper cannot select from an unreadable queue. |
| `paused-work disposition receipts` | `paused-work-dispositions-v9/keeper-<digest>/operation-<digest>.json` | Preflight checks the Keeper and operation against the path. An unreadable or mismatched file blocks that operation. |
| `keeper reaction ledger` | The ledger below and `keepers/<keeper>/consumed-schedule-occurrences-v1/occurrence-<digest>.json` | The full audit counts the separate receipts too. An invalid receipt prevents confirmation of that scheduled occurrence. |

The last two checks run in the full preflight. A successful boot alone
does not cover them. The audit can validate only the rows it finds. It
cannot recover missing receipts or check a compact cancellation's original
reason. The HTTP retry supplies that reason and must match the recorded
fingerprints. An incompatible request receives a conflict.

Keep the refused files and the writer logs together for diagnosis. Recover
a consistent backup or choose a fresh base path if abandoning that work is
acceptable. Removing just a snapshot or journal can change what replays.
Resetting an owner's queue loses its pending work, transfers and local
replay history. Resetting paused receipts loses the accepted requests
needed to confirm unfinished transitions. Losing the separate occurrence
receipts can allow a consumed wake to be delivered again. Confirm both
sides of outstanding transfers before retiring a workspace.

A receiving Keeper saves a `schedule-receive-<digest>.stamp` beside its
queue before committing a transferred schedule insertion or attaching a
transfer to a matching pending entry. The stamp binds the action, operation
and source to the receiver's local revision and arrival number. Only an
insertion with its corresponding queue projection can establish a return.
A retry of an interrupted attachment must find the same pending arrival. A priority edit may advance the revision without changing
the arrival number.

When an occurrence returns to an owner that forwarded it, each visible
change of generation needs a receiving revision strictly after the
previous generation and no later than the next one. A missing or
mismatched stamp can hold a return for inspection, including a return
that predates this recording. If a stamp cannot be read, the reason for the
hold names its file. Other occurrences can still run. Keep
the queue, ledger, stamps and retired receipts together when restoring
a Keeper. Stop writers, compare the operation at both owners and restore
matching evidence from the same history. Replaying an earlier operation
cannot reconstruct the receiving revision. A file left by an interrupted
insertion cannot authorize an attachment to another pending row. A fresh
insertion retry checks that the saved stamp follows every local disposition
of this occurrence, including an archived departure. Preserve the receiver's
queue and stamps together. If both are lost, the local files cannot establish
whether a past operation was already consumed.

#### Before upgrading past tool composition

The replacement has no `keeper_composition_completed` event and refuses a
queue that still names one. The name can be in a pending event, in the source
or the compact witness of a transition in the snapshot, or in the transition
journal's recovery state. A count from another workspace does not establish
that this workspace is ready to upgrade.

1. Keep the current binary and take a consistent backup of the workspace
   with writers stopped. Keep each Keeper's snapshot, transition journal and
   reaction ledger together with its turn log and Memory files.
2. Run the existing binary, which still reads the full event. Let the affected
   Keeper process its pending work and project its outstanding transitions
   through the normal runtime. The latest projected transition still keeps its
   full source. If that source is a composition event, let a later ordinary
   turn complete and project its transition so it takes the latest slot. The
   runtime checkpoints those transitions before retiring their journal. Keep
   unrelated pending events in the queue for normal processing.
   A turn that consumes a pending event can record it in the turn log.
3. Stop the writers again and run the **replacement** build's
   `validate-stores --base-path /path/to/workspace` against the same workspace.
   Upgrade only after it passes. If it still refuses a file, keep the old
   runtime and the backup available and investigate the named store. Do not
   clear the queue, truncate its journal, or accept quarantine to pass the
   check. Those operations can discard unrelated pending work and replay
   evidence.

Check the `keeper turn log` result even when the queue passes. The audit reads
every complete line in `.masc/keepers/<keeper>/turns.jsonl` and reports the
Keeper and byte offset of the first refusal. An opening with a `composition`
stimulus fails this check. If the tail read reaches that opening, the recorder
leaves the file intact and cannot append the next event. A later closing line
can bound the tail read, so a successful append alone cannot clear the file
for deployment.

If the audit refuses the log, keep the workspace on its existing build.
The turn log is `Preflight_only`. Restart and `--accept-store-quarantine`
leave it in place. Keep the original bytes and offsets that Memory refers to.
To start fresh, use a separate base path and retain the original workspace.

### Keeper reaction ledgers

Files live under
`.masc/keepers/<keeper>/reaction-ledger/<generation>/YYYY-MM/DD.jsonl`
(`Keeper_reaction_ledger.store_dir`). A directory of another generation beside
it is not read. The check scans existing directories and names found in
persisted Keeper metadata. A file blocking a known Keeper's directory
fails discovery. Other regular files beside these directories are left
alone. Without metadata or a directory the audit cannot infer a Keeper
from an arbitrary filename.

The check reads each whole ledger with the reader the once-only wakes
use. It also reads the separate schedule receipts described above.
`rows` counts ledger lines, receipt files and each schedule history
represented in a durable queue. The audit checks the receiving stamps
needed to resolve those histories. It does not count stray stamp files.
`refused` counts malformed or incompatible entries. Follow the first refusal's path.

- A path ending in `occurrence-<digest>.json` points to a consumed wake.
  Check the file against that Keeper and occurrence. Preserve the ledger.
  Queue reads and writes resolve the workspace path and its `.masc` alias
  to one owner. An older writer could place a receipt under a second or
  third `.masc` directory. Preflight reports those files even if there is
  no canonical receipt. The queue holds that occurrence for repair.
  With writers stopped, preserve both trees and compare the occurrence,
  owner, source generation, transfer bindings and disposition with the
  queue and ledger. Reconcile the evidence at the canonical path and
  archive the misplaced copies outside the store before repeating the
  check. A newer timestamp does not establish which disposition is valid.
- A ledger directory is followed by the counts and first reason logged
  by the server. For example, an ACK row whose transition receipt holds
  a Board stimulus without `audience` (#47996) reports
  `first_reason=invalid_transition_receipt`.

The same owner path governs regular reaction rows. If a nested
`reaction-ledger/<generation>` directory exists, reads for that Keeper
cannot establish delivery or absence. The reader reports the misplaced
directory. Keep the old ledger and compare it with the canonical ledger
and the owner's queue before recovery. A nested file that blocks lookup
of a known Keeper also fails preflight. The resolver rejects inputs
whose owner changes on a second resolution. A queue or WAL left under
such an input needs separate inspection before restarting its writer.

The ledger records which once-only wakes were delivered. While a refused
ledger row is on disk, a wake the ledger does not show delivered is not
queued. Connector attention reads the whole ledger. Ask answers read
it from the UTC day of the answer on. Choosing fresh state for a Keeper's ledger
loses that record. The next ask answer pass can queue every answered ask
the Keeper's ask store holds.

Keep the original files. After restoring a consistent backup, run the full
audit again to check for additional refusals. A separate fresh base path
keeps the old workspace and its ledgers intact.

### Lane Add-on bindings

The name of each file under `.masc/lane-addons/bindings/` must match the
digest of its one `instance_id`. A declared worker also needs one `run_id`
and one `configuration.id`. These identify its subscription history even
after detach. A detached record with a known owner can still be kept
without the old execution authority fields.

On a binding refusal, stop all writers and preserve the original and
related state outside the active store. The binding may be the last
record of a worker or the owner of persistent state. See the
[consequences of losing a binding](#lane-add-on-action-receipts).
Verify ownership and restore the correct record from a known good copy.
Move a confirmed extra copy outside the bindings directory. If you cannot
establish ownership, keep the preserved files and leave the upgrade on hold.
Renaming a file to match an unverified ID could assign it to another worker.
For an older format, check the release's **Fresh state required** entry
before deciding to reset that instance.

Run `validate-stores` again before acting on another refusal that references
the same file. A repair can change which files belong together. The scan
itself never moves or deletes a file.

### Lane Add-on tool request owners

Completion review, Goal proof review, Candle appraisal and media reading
originals are owner records under
`.masc/lane-addons/tool-request-owners/<scope digest>/` with request bodies
under `.masc/lane-addons/tool-request-bodies/<scope digest>/`. The check
decodes each record with its body and the consumer's payload decoder. It does
not run a provider. Discovery reads a scope as a whole and fails it on one
record it cannot read, so the `fresh state` line names the scope's owner
records and request bodies that exist. A completion review reads its own
attempts by name instead, so a record it cannot read stops that review and no
other. The server start removes a completion review whose verdict reached its
Task more than `maintenance.completion_review_retention_days` ago, 14 by
default. It writes what it removes to
`.masc/lane-addons/tool-request-removals/<scope digest>.json` first, and the
next start finishes a removal that was cut short. A scope that no consumer of
the build reads
(`Server_tool_request_consumer`) is refused the same way.

### Lane Add-on exact requests

Exact request records are
`.masc/lane-addons/exact-requests/<declaration digest>/<request ID digest>.json`.
The original execution proofs of a request are one file under
`.masc/lane-addons/host-results/`, named from the record's declaration ID,
request ID and request digest. Its slot observations are files in the
declaration's observation directory under `host-results`. The check reads a
record, its proof file and the record again, with the decoder the exact lane
uses when it runs the request. A refused record's `fresh state` line names the
record, its proof file and the slot observations of its request. A record
stored at a path its own IDs do not name, a proof file that no record names and
a slot observation the startup sweep cannot read are each refused alone.

For a granted consumer schema, the same partial shape guard checks
provider answers, retained delivery and version 2 execution proofs.
An older answer that exceeded a rounded integer maximum, matched multiple
known `oneOf` alternatives or violated a condition next to `anyOf` can now
fail the store check. Check those records against their original schema
before deciding how to handle a refusal. This check neither repairs a
proof nor repeats a provider call.

Proof files and slot observations name the store root they were written
under. When one names another root than the check reads, the scan fails
(`scan_failed`) with both roots and prints no `fresh state` line: the
workspace was moved or restored, or the check reads another path than the
server serves.
`--base-path` resolves like the server's workspace path, through symlinks, so
the workspace, its `.masc` directory and a symlink to the workspace read the
same store.

### Lane Add-on action receipts

An action receipt is
`.masc/lane-addons/actions/<instance digest>/<request ID digest>.json`, and
the binding record of its instance is
`.masc/lane-addons/bindings/<instance digest>.json`. A refused receipt's
`fresh state` line names that binding first, when it exists, and then the
receipt. A receipt that is missing under a binding reads as a request the
instance never took, and a Patchbay ledger that was still preparing that
request's dispatch would then record that the worker was not reached,
although the worker may have run it. With the binding gone the ledger records
an unknown outcome instead. Delete the binding before the receipt: a deletion
that stops halfway leaves the receipt, which the next check refuses again.
When several receipts of one instance are refused, each line names the same
binding.

Deleting the binding forgets that instance:

- A server that stops normally and whose cleanup succeeds leaves no worker of
  it behind. A cleanup that failed is in the server log
  (`Lane Add-on worker cleanup failed`, `[Shutdown] LANE: ... did not detach`),
  and the binding is then the only record that names the worker. That worker,
  and one a server that died left, is cleaned up without the record only where
  something still looks. A container is found by its labels, in a runtime that
  a declaration or another binding uses. A host process slot is taken over
  when the same installation starts again.
- The binding also says which visibility and runtime own the persistent state
  of its installation. Until that installation attaches again and saves a new
  binding, a declaration of the same installation ID under a visibility that
  does not cover that state, or under another runtime, is not refused. Another
  binding of that installation keeps the refusal.
- The instance's other receipts stay until the first configuration pass of
  the new build removes the folders no binding claims. That pass removes none
  while the instance ID of a binding cannot be read. A ledger read after the
  removal records an unknown outcome.

### Run registries

The exact-lane, verification and Goal verification run registries drop
unreadable rows only through compaction, and replay refuses to compact while
one is on disk. The group check run record (`.masc/keeper-check-runs.jsonl`)
is never compacted, and while it holds an unreadable row the server removes no
folder that an interrupted check left on its box. With the server stopped, this
cuts those rows:

```sh
_build/default/bin/deployment_preflight_helper.exe cut-run-registries \
  --base-path /path/to/workspace --execute
```

A check run whose end row is cut is read as interrupted from then on.

Without `--execute` it only reports. A registry whose last line is
unterminated is left alone and reported.

### Goal store paths

A Goal store path that cannot be read, including a dangling link, reports
`inspect_path`; the path, its link target and its mount are where to look. Observed nonregular Goal paths report `nonregular` and
`mirror_nonregular`. These values appear in `.masc/goal-verification-runs.jsonl`.
The Dashboard reads them, so it is updated with the server. An
older build does not read them; installing one is its own fresh state.

`reset_goal_store` is reported when `goals.json` is not JSON, or when it is
missing while `goals.json.last-good` remains. If the mirror itself cannot be
read or is not a regular file, the step is `inspect_path` instead. To reset:

1. Stop the server.
2. Move `goals.json` and `goals.json.last-good` to other names. Do not delete
   them. When the report says the mirror decodes, that file is the only
   readable copy of the Goals.
3. Start the server.

With neither file present the Goal store reads as empty. The first Goal write
creates `goals.json` again. Moving only `goals.json` leaves the store
unavailable, now as a missing file beside its mirror.

### Execution journals

Before upgrading, stop admitting new calls and let active prompted calls
finish on the old build. Then stop the writers and preserve each execution
locator, journal and checkpoint together. Upgrade readers and writers
together.

A version 1 locator has no input binding. Even with the original prompt
and checkpoint, the new build refuses to reopen that same prompted call.
For a Keeper `New_input` call that needs this replay, the running Owner
can close the active call with an unknown effect and fail the operation.
The turn can report `provider_attempt_effect_fenced` with a nested
`execution_store.resume` error. Inspect the journal and the tool's
durable effects before deciding whether to issue a separate request.

A turn interrupted before the provider response was collected can take
a different path. At the next attempt after restart, the Keeper can close
the old call once it confirms that the previous writer exited, the
checkpoint matches the single open turn and the open provider attempt
has no tool invocations. A new call can continue from the checkpoint
when the journal permits retirement and the saved history retains the
root call's settled tool results.

If any tool invocation in the execution tree still has an attempt with
no recorded result at retirement, the Keeper requires operator
reconciliation. A recorded `Writer_exited_tool_error` counts as a result
for this check. The external effect can still be unknown. Verify it
before running the tool again.

A prompted Agent Core run publishes a version 2 locator. The `prompt`
object records the user message index and a SHA-256 digest covering the
run ID, index and message. A scope-only locator still identifies a journal
for projection or a turn without a caller prompt. A build that only
understands scope-only locators cannot read the new records.

If `execution_store.resume` refuses an input with a version 2 locator,
restore the exact locator and checkpoint for that call. A Keeper request
records `locator.json` alongside its journal directory. A native call
carries the locator in its operation record. If the input evidence is
missing, preserve the journal and inspect its terminal and tool effects
before deciding whether to start a separate call. Reissuing a prompt can
repeat an effect. Never edit the index or rebuild a binding from the first
or last user message.

An execution journal is an `events.v1.wal` file. A Keeper request keeps one at
`.masc/keepers/<keeper>/request-executions/<call ID>/journal/`, and a native
call keeps one at `native-executions/<call ID>/` under its session directory,
for example `.masc/traces/<trace>/`. `validate-stores` does not scan them. The
reader accepts a stored event only when its bytes equal what the current
encoder writes, so a journal that spells `reasoning_prefix` as an explicit
`null` is refused with `Corrupt_store` and `event bytes are not canonical`
when its execution is read. A finished execution's history then fails to load,
and an operation whose native call was still running when the server stopped
is settled with an unknown effect at startup. Nothing has to be deleted. This
lists the affected journals:

```sh
rg -a -l -F --hidden --no-ignore --glob events.v1.wal \
  '"reasoning_prefix":null,' /path/to/workspace/.masc
```

Delete the `<call ID>` directory that holds a listed journal only when that
execution's history is no longer needed.

### Late approval journal

An answer to a tool approval that comes after its wait has ended is kept in
`.masc/gate/late-approval.log.jsonl`. The row's operation determines its format.
`validate-stores` does not read this file.

| Operation | Schema | After restart |
|---|---|---|
| `note_timed_out`, `remember_late` | `masc.late_approval.v4` | Recheck the time bounds and original authority before using an answer. |
| `consume`, `deliver`, `ack_uncertain` | `masc.late_approval.v3` | Keep the same execution ID, uncertainty warning and acknowledgement. These rows cannot grant permission. |

On upgrade, v3 questions and answers stay in the file and count as skipped.
They grant no retries. Ask again after checking the original operation.
An unmatched v3 `consume` still appears as an uncertain attempt, even without
its question. Check the operation before acknowledging it. Other unsupported
schemas, including v2, are counted and logged without exposing their contents.

Each v4 `remember_late` must answer the open v4
`note_timed_out` for its workspace, Keeper, tool call ID and approval ID.
The tool, scope and input fingerprint must also match. Slack answers
require a recorded reviewer. A `consume` without a closing row remains
an uncertain attempt. Acknowledging it only closes its warning.

The question's lifetime starts at timeout. The server takes
`approval.late_window_sec` at that instant. Zero disables new late answers.
A positive, finite duration is recorded in `note_timed_out.window_sec`.
Every v4 question must have this field, including one already answered.
A missing or invalid duration stops recovery with `journal_corrupt`.
Neither the installed default nor an operator setting can establish the
lifetime of an existing question. A retry uses the recorded duration
starting at the answer. Both endpoints count.

Before downgrading, reconcile pending approvals and uncertain executions.
Version 0.92.0 skips v4 permissions and may still act on an unexpired v3
answer. Check the original operation before requesting a retry. Preserve
the journal and its backup. Never retag a row or supply a guessed duration.

Only the journal survives restart. The coordinates needed to accept a
Slack button click belong to the original process. If a v4 answer
falls outside the question's interval, recovery logs
`discarded answer outside question lifetime`. Open the journal that
produced the warning at the one-based `late_approval_journal_line` in
the log details, counting blank and earlier-version lines too. The row
identifies the Keeper, call and question. Keep those IDs in the private
journal. The question stays closed and no older answer for that retry
takes its place. Other questions and uncertain attempts survive.

If a v4 answer has no matching open v4 question, recovery reports
`journal_corrupt` and suspends late answers. Recovery skips a v3 answer
even if it is the only row. It cannot close a v4 question or grant a retry.
Inspect `keeper_hitl_gate`
in `/health?full=1`. Incomplete counts cannot rule out uncertain attempts.

1. If storage is unavailable, restore access to the original journal.
   A CanAdmin operator can then send
   `POST /api/v1/keepers/hitl/late-approval-restore` to reload the file.
2. If the file is corrupt, preserve it. Check the execution history of
   each tool with an unresolved attempt before repeating any work.
   Moving the file aside removes **all** pending questions, remembered
   answers and uncertain-attempt warnings in it from the next recovery.
   It does not undo a tool call.
3. If you accept that loss, move the entire file to a restricted backup
   while the journal is still refusing writes. Send the same POST again.
   A successful response contains `"ok":true`. A 503 means the journal
   still cannot be used. Keep the backup for reconciliation.

For upgrades from 0.89, check any v2 `consume` with no `deliver` or
`ack_uncertain` after it. The answer was used and the outcome is unknown.
Only the older server that wrote v2 includes those attempts in
`keeper_hitl_gate.late_uncertain`. With the server stopped, list the v2 attempts.

```sh
jq -rs 'map(select(.schema == "masc.late_approval.v2"))
  | (map(select(.op == "deliver" or .op == "ack_uncertain") | .consume_id)) as $closed
  | .[] | select(.op == "consume")
  | select(.consume_id as $id | $closed | index($id) | not)
  | [(.at | floor | todate), .base_path, .keeper, .tool] | @tsv' \
  /path/to/workspace/.masc/gate/late-approval.log.jsonl
```

Check in the tool's own records whether each listed call ran. Keep a
restricted backup. Only move the file aside during this upgrade if it
contains **only v2** rows. Leave a mixed file in place to preserve execution
receipts and current approvals. Answers held only in v2 are asked for again.

### Artifact drafts

Shared Markdown artifact drafts are stored at
`.masc/artifact_drafts/<artifact_id>.json` and switched from Yjs binary state
(`masc.artifact_draft.v2`) to the typed block JSONL journal (`masc.artifact_draft.v3`).
`validate-stores` scans every `*.json` file in `.masc/artifact_drafts/` and
refuses legacy v2 files or unreadable rows with their file path; an absent
directory passes.

Before deleting legacy v2 files, publish or export any unpublished v2 draft
edits—legacy v2 files are not migrated automatically. With the server stopped,
list legacy v2 draft files and remove only those `<artifact_id>.json` files
(avoid deleting the entire `.masc/artifact_drafts/` directory after upgrading so
new v3 drafts are preserved):

```sh
rg -l -F '"masc.artifact_draft.v2"' /path/to/workspace/.masc/artifact_drafts
```

### World Memory

World Memory keeps its facts and edges in `.masc/world_memory.db`.
`validate-stores` decodes every fact and edge row and names the first one this
build refuses, such as a `cross_keeper_synthesized` provenance or a
`synthesizes_from` edge written before #57566. An absent file passes. The store
is not migrated: with the server stopped, delete `world_memory.db` with its
`-wal` and `-shm` files. Each Keeper's own memory and the shared ledger stay,
and World facts fill again as Librarians promote.

### Lane webhook inbox

The signed webhook arrivals every inbound binding retained are in
`.masc/lane-webhook-inbound.sqlite3`. `validate-stores` refuses a file in
another stored format as a whole, names the file, and decodes every arrival of
a file in the current format. An absent file passes. While a file in another
format stays, every webhook arrival is answered 503 and is not retained.

The store is not migrated. Before stopping the server, let Patchbay take the
arrivals that are still waiting. With the server stopped, delete
`lane-webhook-inbound.sqlite3` with its `-journal` file. Deleting it removes the
past receipts and bodies the Dashboard activity view and Keepers read, and the
record of which sender delivery IDs already arrived, so a sender that retries a
delivery from before the upgrade is a new event once.

Update the installed Radio and Camera workers with the host. Both check the
event ID returned for a named delivery. Radio keeps pending deliveries and
their retry schedule. Previously retained events cannot open a script through
the deleted inbox. For an outstanding review, the author or operator reads
the current delivery ID from `radio_scripts` and explicitly reissues it with
`radio_script_redispatch`. Authors can still read their own revisions and
queued work by script ID. Completed decisions and recordings stay in Radio.
