# One Keeper's journal and Memory snapshot

The Writer owns the store lock while it opens the journal, reads its
snapshot and handles a mailbox event. The commit point is the durable
journal append. Updating the snapshot can still fail after that point.
The Writer stops on uncertainty. An operator can reopen it with
`resume`. The resulting state tells whether recovery succeeded.

## Decisions used in the product

| Decision in `WriterRecoveryLaws.v` | Product path | Condition |
| --- | --- | --- |
| `Opening.boot` | `Librarian_store.boot` | Only the absence of a complete journal row permits first boot. Start at the turn log's initial mark even when turns have already closed. |
| `recover`, `matches` | `Librarian_store.recover` | Reuse requires the named revision and bytes. Replay requires the exact basis and next revision. Rebuilt bytes must identify the named snapshot. |
| `Sampling.miss`, `Sampling.poll` | `Keeper_memory_snapshot_file` | Only a confirmed missing leaf under a usable directory ancestry permits empty data. A new regular entry calls for another read. Exhaustion leaves the read unresolved. |
| `Snapshot.read`, `Snapshot.confirm` | `Librarian_store.read_snapshot_bytes` and `confirm_snapshot` | A dangling link cannot create an empty snapshot. Before importing, reusing or adopting a snapshot, sync its file and parent and recheck its original digest. |
| `Row.check` and `Row.position` | `Librarian_log_store.decode` | Check the sequence, cursor, cause, permitted effects and digests. Reopen the proposed encoding before writing. Full and bounded history and formation capture use this decoder too. |
| `Tail.accepts` | `Librarian_log_store.append` and `rewrite_compacted` | The expected end and the digest of the last complete row must still match. Validate the raw bytes before cutting a torn suffix. |
| `Receipt.check` | `Librarian_store.reconcile` | To acknowledge an ambiguous append, confirm its slot, decoded row and the preceding raw row under a single data lock. The slot and candidate checks use `TurnDeliveryLaws.reconcile`. |
| `Receipt.baseline` | `Librarian_log_store.confirm_checkpoint` | After an uncertain rename, require the exact intended checkpoint at byte zero. On failure, the machine can continue only after confirming the old snapshot and journal. |
| `Opening.permitted`, `inspect`, `adopt` | `Librarian_machine.adopt` and `Librarian_store.adopt` | Only log divergence and an unreadable log permit adoption. Require the operator's exact digest and a decodable snapshot. The newly confirmed row determines the position. Boot's accepted quarantine (`Librarian_store.quarantine`) places the row for an empty snapshot the same way, and then puts that snapshot where the rejected file was. It does not ask `Opening.permitted`: the operator gave up a file that does not decode. No Writer holds the store then. Boot runs it under the workspace lease, before the first Writer starts. |

The ordinary reader can sample a moving file optimistically before it
falls back to a locked read. A lock error is an I/O error. Source-bound
reads and boot preflight also use the extracted retry decision. Boot
requires its enumerated directory to remain present. On-demand reads
allow a fresh directory tree if the closest existing ancestor resolves
to a directory. A broken directory link stops both paths.

`Sampling.first_observation` covers an arbitrary trace of samples in
descending order of the remaining retries. Only changes may precede a
returned result. `Sampling.exhausted` characterizes the all-changed trace.
The host supplies the descriptor kind, errno and parent checks. These
checks do not freeze the path against later external edits.

A repaired position is carried forward, including its working state.
A missing or undecodable position starts over. The damaged row stays in
the journal. A failure to read or sync stops the operation. See the
[operator guide](../../docs/guides/KEEPER-MEMORY-RECOVERY.md).

## What the trace proof covers

`Ledger` starts with an initialized or imported image and no rows.
A state records logical history, the observed snapshot, the owner phase
and whether the image is still trusted. Entries are newest first.
A change is computed from a held store. The trace proof must establish
that the store is attached to the latest line. Checkpoint replacement
retains logical history. Journal deletion starts a new sequence.
An adoption after damage can start a new sequence inside the same file.
The model distinguishes the logical history from an unreadable suffix.
The suffix can be removed before adoption. Losing the file clears
history and leaves the current owner's phase alone. A previously live
handle can still hold a position, but its next append cannot advance it.

- `chain_all` binds adjacent commits by digest and consecutive sequence.
  A fresh start after damage has no basis and has the initial position.
- `running_has_line` ties a ready Writer to its row while history exists.
  A trusted ready Writer has a line and the exact snapshot. `snapshot_lag` proves a trusted snapshot is either
  current or precisely one replayable revision behind.
- `lost_receipt_needs_boot` and `lost_publication_needs_boot` cover every
  step before the next boot after a stop for unconfirmed I/O. Even
  journal damage or deletion during this interval cannot permit a write.
  An observed conflict can instead give a stop that permits adoption.
- `adoption_rollback` exhibits adoption of the next revision followed
  by external restoration of the old basis. The bytes pass the basis
  check. Adoption has no rewrite to replay, so opening stops. A successful
  replay requires recomputation of the exact named revision and digest.
- `recover_without_append` constructs a successful recovery in one or
  two model steps once the required operations succeed. It gives no
  deadline for I/O. `lost_receipts` exhibits an append with a lost
  acknowledgement, a crash and a second interruption after rename.

A trace branches on whether a complete row survives a failed append.
A fragment or rollback leaves the old logical history. An unknown
receipt with a surviving row leaves the owner stopped. No further
commit can run until recovery. A failed sync after a rename may leave
the new bytes visible. The model separates this case from failure
before the rename.

## Confirmation and the caller

`Composition.v` uses the verified append resolution in
[Turn delivery](../turn_delivery/README.md), the Writer's mailbox in
[Writer registry](../writer_registry/WriterRegistryLaws.v) and this ledger.

- `receipt_iff` requires a complete synced candidate at the expected slot,
  the previously held raw hash immediately before it, and a positive row
  length. `same_size_swap` treats a journal with an unchanged end
  separately. The original append cannot even cut a fragment. Decoding a
  different row gives a conflict. Seeing a re-encoding of the same row
  requires a fresh boot.
- `adopt_uses_new_position` uses the external replacement's sequence,
  basis and cursor after conflict. It requires a fresh inspection of
  the bytes bound to the operator's digest, successful decoding, sync
  and matching readback. `denied_adoption` covers the rejected request.
  `Ledger.issue` alone describes possible writes with suitable inputs.
  At the first observation of a readable replacement the model begins a
  new logical segment containing the observed line. It draws no conclusion
  about the older, externally supplied prefix.
- `simultaneous` and `sync_to_caller` construct matching paths in
  the mailbox and journal. `Call.joint` tracks a single invocation from
  the held bytes and their end through interrupted I/O, re-confirmation
  and the first reply. `first_reply` and `journaled_exactly_after_settle`
  show that an exception before settlement can still give an unknown
  result even for a durable row. A later notification failure cannot
  change the answer. `out` is the state immediately after snapshot
  publication. `handler_exit` also follows the handler to completion.
  An ordinary exception leaves the Writer stopped with a raised error.
  For a reserved exception it finishes shutdown. The caller might
  already have seen its reply by the time these operations finish.
  `boot_after_effect` shows how to recover without
  reissuing the write. `unknown_has_two_histories` keeps both outcomes of
  an unconfirmed I/O failure possible.

## Times on new rows

`Clock.boot` asks for a valid clock only for a new `Started` row.
A readable tail still selects recovery when the clock is unusable.
`Inheritance.check` uses `Clock.check` on the row and both coordinates
of every addition, including personal facts. The row always needs a fresh
clock, even if no facts change. `accept_exactly` and `check_exactly`
characterize acceptance. `new_suffix` applies to any sequence of attempts
that either leaves the journal unchanged or appends the checked row. This
argument applies separately to the new baseline of a checkpoint and to
the segment appended after it.

`Librarian_commit_time` tests new times for nonnegative finite Unix
seconds accepted by the UTC formatter. An existing observation can predate
this rule. A correction names the original claim, while a merge or
revision identifies its predecessors by the exact scoped successor ID.
The store checks the removed facts against its held snapshot. Only those
sources enter `Inheritance.expected`, with OCaml `Float.min` and
`Float.max` to select the earliest insertion and latest observation,
capped at the row time. A direct correction or new evidence resets the
last observation to the time of the row. `only_from_origin` proves that
each selected coordinate comes from that coordinate of a source or from
the row. `inherited_only` requires an exact match when a coordinate
fails the current clock policy. Without a predecessor and supplied facts,
a raw append has no such evidence.

The store applies the rule before creating a snapshot, stamping a
promotion, or publishing a cold archive. Both raw journal writers check
again before I/O. Current snapshot identity, the projection of causes,
removals and evidence, numeric comparison and formatting are host inputs.
This rule does not establish clock accuracy or reinterpret a durable
prefix. Replay and the recording of an old removal retain the old bytes.
The separate turn log has its own lifecycle.

## Boundaries

The trace uses arbitrary positions and byte identities. It assumes one
Writer, stable codec and replay semantics, collision-free digest comparison,
and the process-restart contract of the filesystem. Rebuilding a different
image or failing a codec check withholds recovery. External changes to either file
remove the trust guarantee. The model permits a return to a trusted state
when the files are revalidated. Concurrent external modification
during a transaction, hardware power loss and corruption of a historical
prefix with an unchanged tail are outside this argument. The predecessor
hash is held in memory and is not persisted in legacy journal rows.

The extraction covers the decisions above. File operations, JSON codecs,
fact support, locking, scheduling and the projection from concrete records
to proof inputs remain OCaml responsibilities. The journal, envelope,
machine, history, startup sweep and durable file tests exercise those
boundaries. A new snapshot incurs a validation decode before publication.
An ordinary append reads its predecessor, and an uncertain receipt may
also read the preceding row. Whole history is unnecessary for either.
