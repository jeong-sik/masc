# Keeper memory compaction threshold

Keeper memory growth is measured in rendered bytes.
`[memory_os] facts_max_bytes` in runtime.toml sets the threshold for requesting
a Librarian molt. The default, 524,288 bytes (512 KiB), is in the runtime.toml
the build carries. A value that is not a positive integer is refused when the
file loads, and the server does not start with it.

The budget counts rendered ordinary facts, every source-bound fact at its
unverified size, and pending source invalidations. Each pair of adjacent
lines costs one newline. Growing the total above the threshold requests a
Librarian molt. A molt needs a declared lane and may leave the total above
the threshold, especially when source facts alone exceed it.

- A direct Librarian write and a confirmed reading commit measure the same
  source snapshot on both sides of their ordinary edit. When that snapshot
  cannot be read, the writer logs the failure and uses ordinary bytes as a
  lower bound. A missing measurement cannot clear an outstanding request.
  Room-making and molt answers do not recursively request another growth
  molt. Size alone never rejects an ordinary commit.
- A source-bound write samples ordinary facts before saving. If the
  receiver is absent or stopped, growth above four times the threshold
  at that point is refused. For growth still within the soft threshold,
  the writer samples ordinary facts again after saving and releasing the
  source lock. This catches overlapping growth when each proposal first
  saw the other's old snapshot. A failed recheck is logged. It cannot
  undo the save or turn it into a refusal.

Each store publishes its own snapshot. With readable snapshots and a
stable threshold, the later publication in an overlapping pair of increases
can see the combined crossing. The two files have no shared transaction or
atomic combined size limit.

Archived originals and conversation history are outside the current memory and
do not count toward the threshold.

When search is available, recall supplies a discovery notice for on-demand
retrieval. Use `keeper_memory_search(source="dropped")` for facts that left
without a replacement or `source="absorbed"` for originals merged, revised
or superseded. `source="all"` includes both. Historical results remain
non-current. Revalidate the original evidence before writing again.

[Keeper_memory_left](../../lib/keeper/keeper_memory_left.mli) reads the
[compacted archive and live commit log](../../lib/librarian/librarian_archive.mli).
The last removal counts only while the fact remains absent. A later
addition supersedes that removal. History can be incomplete before the
cutover or where rows are unreadable. Absence does not establish that a
fact never existed. See [recovery guidance](KEEPER-MEMORY-RECOVERY.md).

## Turns in one Librarian question

`[memory_os] read_max_turns` in runtime.toml is the most unread turns one
Librarian question carries. The default, 20, is in the runtime.toml the build
carries. A value that is not a positive integer is refused when the file loads.

A Keeper with more unread turns is read in parts, oldest first. The next part
is asked right after the part before it is committed, so no turn is skipped.
Until the last part is committed, the working state covers only the turns read
so far.

A larger value reads a backlog in fewer calls. In the readings counted on
2026-12-23, those of more than 20 turns wrote fewer facts from each turn. The
counts are maintained by the single-writer Librarian store (`Librarian_writer` / `Librarian_store`).

## Facts a turn is given

`[memory_os] digest_max_bytes` is a positive integer in runtime.toml.
The default target is 32,768 bytes (32 KiB) for the ordinary digest.
It includes the header, whole facts with IDs and the omission count.
Very small values rise to fit the header and overflow reserve. The last
observation comes first. Search can find omitted facts. A patch walk with
`memory = "digest"` uses this target for XML-escaped claims without IDs.
The surrounding instructions, source notices, Librarian working context,
World discovery and tool definitions are separate.

A larger digest can include more candidates before search. The historical
[budget comparison](../rfc/RFC-keeper-memory-lifecycle-keeps-only-paths-that-do-work.md#52-턴마다-붙는-digest-목록)
measured coverage. It did not measure avoided searches or better decisions.
Resuming an existing client session may send only changed rows. Check the
actual request and model tokenizer before estimating cost. Report cache
reads separately. See [the recall contract](../spec/12-memory-systems.md#recall-contract).

## Explicit memory writes

Ordinary `keeper_memory_write` and `keeper_memory_retract` calls route directly to the
Keeper's single Memory writer (`Librarian_writer`), which commits a single line
to `<keeper>.memory-log.jsonl` and atomically rewrites
`<keeper>.memory-current.json`. The legacy admission queue, range-commit
receipts, publication receipts, and `.memory-journal.jsonl` sidecars were
removed in the single-writer Librarian cutover (RFC
`librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line`).
