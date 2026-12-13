# Balances along a memory timeline

Given a count at the end of a window, the TUI needs a count after every
change in display order. Removing a supporting fact can invalidate
another one. The Keeper API includes both in `removed`. The `invalidated`
field describes part of that count.

`Memory_flow.build` sorts changes by time and revision. It passes the
reverse of that order to `Memory_balance_laws.reconstruct`. Each row
carries a revision, a date eligibility flag, additions and removals.
The input counts and revisions must be nonnegative OCaml integers.

- `reconstruct_iff` characterizes exactly the histories that can be
  reconstructed. In forward order removals debit existing stock before
  additions, and both stock values fit the caller's bound.
- `no_wrap` checks the capacity before adding back withdrawals. No
  intermediate signed net delta is needed. `all_bounded` applies to
  every reconstructed count.
- `one_count_per_row`, `endpoint` and `conservation` relate the entire
  returned list to the supplied rows and final count. `deterministic`
  rules out another opening count or another list for those inputs.
- `rollback_denied` covers clock reversals in revision order. Equal
  timestamps can still use revision order. An undated change invalidates
  the reconstructed series. Individually dated changes remain visible.

The OCaml adapter places the last count in each bucket, carrying
the previous count through empty buckets. For revision ranges it assigns
the buckets by revision number even if the dates tie. Other windows use
timestamps. A row outside an explicit revision range prevents a total.
The proof assumes the caller
supplies a complete window and a count for that window's end. Checking
the origin of that count, source coverage, sorting timestamps and
rendering the result are separate from the arithmetic proof. A locally
consistent series alone cannot certify those inputs.

## Selecting the count at the end of a past window

The server supplies a snapshot head and two lists in reverse journal
order. The first list spans the changes after the requested range, the
second the changes in it. Sequence numbers advance once per commit.
Several commits may leave the same snapshot revision in place.

`Window.end_total` runs the same bounded inverse step on both lists.
`Window.cut_iff` characterizes success in terms of two adjacent chains,
a matching anchor and complete coverage. `Window.contiguous` and
`Window.no_gap` check every sequence position across their join.
`Window.projected` gives the same history relation that the TUI uses.
`Window.exact_endpoint` relates the reported total to both the opening
balance and the later snapshot count.

The proof takes the source checks as inputs. For Keeper reads,
`Server_memory_balance.keeper` compares the ordinary snapshot's exact
bytes and revision with the terminal journal row. It compares all
retained coordinates with the live log and the ordinary formation
segments named by the live checkpoint. A folded prefix must be entirely
before the request. Each preceding recorded change must also have
occurred before it. From the first selected change onward the reader
checks predecessor digests, revision steps, timestamps and the ordinary
IDs added or removed. A snapshot adoption in that suffix breaks the
calculation. A personal-only write can change the digest while leaving
the ordinary count unchanged. The latest actual rewrite must agree with
the snapshot's net change in ordinary IDs. A reobservation can change a
payload on both sides without changing the count. When the original
start names the canonical empty snapshot, the reversed IDs must return
to that empty set. Imported or compacted starts cannot certify emptiness
by revision alone. A live direct write must name the IDs it affects.
The cold summary must match the last observed cold sequence even when
the live head has advanced.

An unverified initial set with remaining IDs and several rewrites needs
a matching first rewrite digest. After two or more later rewrites, the
reader also reconstructs the last rewrite in the selected window and
checks its digest. It replays ordinary additions, touches and withdrawals
in store order. Only those boundary candidates are serialized. If private
content or missing earlier bodies prevent an exact match, the total
stays unknown. This does not authenticate each intermediate payload
against a coordinated alteration of multiple journal entries.

The response exposes a nullable `range.end_total`. Lost detail, missing
proof, output truncation or no selected changes leaves it null. The
timeline and the separately named current count still describe what
was observed. Formation reads use an additional bounded byte budget
equal to the existing history byte limit and a row budget equal to the
retained detail limit plus one predecessor. A deployment can therefore
have a readable timeline without enough evidence for a total. Trust
still rests on the local writer, the retention summary and content
digests. A coordinated rewrite of every store is outside this model.

## World claims in a SQLite read transaction

`World.contribution_iff` classifies the possible changes in active
public claims. A new active claim adds one. Editing an active claim
does not change the count. A withdrawal of an active claim removes
one. A change that stays private can advance the sequence without
exposing a tick. `World.public_stock` and `World.lifted_transition`
connect a single claim's contribution to the shared stock calculation.
An unobserved predecessor or a crossing between public and private
versions does not authorize counting the change as zero.

`Server_world_balance.counts` takes both the retained event tail and the
snapshot from `read_balance_snapshot`. It checks versions in descending
sequence order against the fact's current claim, visibility, lifecycle
and revision. Every in-scope or later fact write needs evidence.
The ordinary history response can still show an event when this check
cannot establish the balance. For a time window a pruned prefix could
contain later dates, so the server withholds the total. For a revision
window starting inside the retained suffix it can use the contiguous
suffix alone.

The same read transaction checks the allocation cursor against the
tail of the feed. It compares public writes with `world_fact_history`,
including dates, actor, lifecycle, claim, scope and previous scope.
A retained predecessor can also witness a private version. A prior
public record can only substitute for a pruned entry at that exact
revision. A contradictory version or scope withholds the affected
claim changes. Legacy data without corroboration cannot certify a
total. A backfill from the feed cannot independently check what
happened before migration. The database itself remains trusted.

## Keeper health by clock hour

`Keeper_memory_journal_outcome.read` projects the count of ordinary
facts at the last commit of each clock hour. It walks the journal in
commit order. A row with an unusable clock still changes the balance.
Only dated rows enter the time buckets. Separate observations report
unreadable rows and the latest dated Librarian success.

`Keeper_memory_journal_trend.append` calls `Hour.attach` on each commit.
The next sequence must name the preceding image. An unchanged image
keeps its revision. A rewrite takes exactly the next revision. A gap,
adoption or checkpoint cuts the prefix. A `Started` header can certify
an empty opening through the digest of the initial image. For legacy
logs without a header the opening convention is a first rewrite at
sequence and revision one.

`Hour.choose` separates five ways to handle the scanned tail.

- Use the ordinary count of an exact match on revision and file digest.
- Apply one pending line to the image it was written against.
- When the file is one revision newer and the opening is unknown,
  read the tail again. Undo a matching, linked successor, leaving
  that later commit out of the series.
- Count forward through a segment that begins empty if there is no
  readable image or an unrelated image at the same or a later revision.
- Omit the trend when the evidence is insufficient. In particular, a
  conflicting replay base blocks applying the pending line.

`Composition.v` ties the two ways to use an image directly to
`writer_recovery`. `replay_consistent` requires the same resulting
image that the writer could open on successful publication. The
writer and health reader call `Librarian_snapshot_replay.verified`
on the full image, including personal facts, after the same basis
check. The reader checks the resulting ordinary count against
`Pending.confirm` and writes nothing. `Projection.inverse` checks
the two directions of the bounded stock calculation. The adapter
supplies decoded commits,
compares the exact stored bytes through their SHA-256 digest and
projects effects onto ordinary facts. It assumes the journal owner
writes truthful effects and the digest identifies the bytes. Reading
the two files is not an atomic operation.

`Stock.update` checks the ordinary IDs in each journal entry. It
removes only held IDs, requires all reobserved IDs to be present
among the survivors and adds only absent IDs. `update_iff` relates
these three checks to the bounded count transition. With the usual
cardinality laws for insertion and removal, `inventory_count` proves
that each accepted step preserves agreement with the set size.
`quantity_inverse` relates the reverse calculation to the forward
transition. The OCaml adapter supplies `Set.Make(String)`.

The newest rewritten snapshot records differences in payload. A
reobservation can place one ID in both change lists. The adapter
compares net ID changes and checks that the journal accounts for
each changed payload. A touch leaves all fields intact except
`last_seen`, which is the maximum of its old value and the observation
time. An equal or older observation may leave the payload unchanged.
Skips and checkpoints make no rewrite. The reader keeps only ordinary
IDs and coordinates from earlier rows. It retains the full tail for
possible replay.

`Series.closing_series`
relates the complete output and the fallback to their respective
prefixes in reverse traversal order. On a contradiction, the fallback
contains only the points witnessed through available images. An
observed rewrite witnesses the immediately preceding stock after its
change passes validation. An unchanged row keeps the same evidence.
A pending replay supplies two images. A dated rewrite that disagrees
with its image's update time loses its placement in both outputs.
The separate latest success time still reports the journal observation.
An internally consistent false history without independent evidence
is outside this guarantee.

## Cross-checking direct writes and historical windows

`Librarian_history_effects.inspect` translates a direct write and
its unfiltered effects to `Direct.consistent`. A remember names one
added or reobserved ID. Supersession also requires a different old
ID and the matching replacement. Retraction requires the requested
ID, actor and reason. Both withdrawals allow only losses of support
after the primary removal. This is checked while the live commit
still has the original command. Older formation rows retain only
the ordinary projection.

`Server_memory_balance` uses `Hour.follows` and `Stock.update` in
the reverse walk over selected and later rows. A reported touch
requires that ordinary ID to exist between removal and insertion.
`Librarian_snapshot_change.agrees` checks the newest rewrite against
the snapshot in both readers. The period endpoint also requires the
time of the rewrite to agree. An unsupported endpoint leaves
`range.end_total` null. Reading the underlying changes remains possible.

A support withdrawal is checked while the original derivations
are still available. `Support.justified` requires the fact and at
least one complete derivation before the write. The fact and every
complete derivation must be absent afterwards. The same code that
validates snapshots computes the sorted union of missing ordinary
premises. `justified_iff` requires a nonempty report equal to that
list. `loses_premise` proves that at least one previously present
premise disappeared. Some missing premises can have been absent
before this write. Direct observations have no derivations.

The hourly walk checks the inventories on both sides of each change.
The window reader and the compactor validate the live entries before
reducing them to formation rows. An inconsistent command or support
loss cannot produce a new replay segment. Compaction can still record
a checkpoint without a link to the rejected segment. No new metadata
is written into the ordinary archive.

A change of inventory by adoption prevents replay across that row.
The earlier coordinates still locate the cut. An empty opening can
be checked forward. For an unknown opening, [the support checker](../memory_support/README.md)
tests a candidate without publishing its counts. Adoption of identical
bytes preserves evidence of the most recent actual rewrite.

## Comparing a checkpoint with retained detail

Each retained cold detail is observed before out-of-range bodies are
released. The reader joins the captured changes by sequence with the
content-addressed formation records selected by the live checkpoint.
The folded boundary supplies coordinates only. The reader checks the
combined history going back from the current image, including edits
before the first selected change. It uses no additional log reads.

Formation preserves the action family, full ordinary additions,
reobservations and replacement IDs. The detailed record supplies
withdrawn facts, reasons and the recorded source. `Detail.possible_iff`
requires a compatible direct request of the recorded kind or an empty
ordinary edit, which is possible for personal memory. `Detail.unique`
covers the inferred request's IDs and variant. The original actor and
reason of the command cannot be recovered independently. The latest
live or archived rewrite must agree with the source kind and trace
of the current image. Snapshot hashing uses the exact source, including
spaces. Both live and newly archived details retain the original trace
in the existing source field. Only event presentation trims it. An
older archive can have lost these bytes. A conflicting trace or a
failed digest leaves the endpoint unknown, including after compaction.

The writer appends new ordinary facts after survivors. `Detail.appended_iff`
characterizes that suffix, including the order of multiple additions.
It applies only at a witnessed rewrite. Later changes can remove or add
IDs. `change.added` may also contain reobservations, so the comparison
uses the resulting facts. Hash comparisons assume stable encoding and
collision resistance. These checks do not authenticate a coordinated
rewrite of all the evidence.
