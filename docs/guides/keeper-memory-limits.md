# Keeper memory compaction threshold

Keeper memory growth is measured in rendered bytes.
`MASC_KEEPER_MEMORY_OS_FACTS_MAX_BYTES` sets the threshold for requesting a
Librarian molt. The default is
524,288 bytes (512 KiB, `facts_max_bytes_default`). An empty value uses the
default. Any other value that is not a positive integer is a configuration
error when a commit reads it: a source-bound commit is refused, and a Librarian
commit is stored first, then the caller receives an unavailable error and the
writer stops until it is resumed.

What a commit measures depends on what it writes:

- A Librarian commit, including an explicit `keeper_memory_write` without a
  source path, measures the ordinary current facts alone. When it grows them
  past the threshold, the write is committed and requests a molt. The molt
  needs a declared Librarian lane and may leave the memory the same size.
- A source-bound memory commit measures ordinary and source-bound facts
  together. When it grows that total past the threshold, it asks the Librarian for
  the same molt. While the Librarian's molt receiver is not installed or is
  stopped, a source-bound commit that grows the total past four times the threshold
  is refused.

Archived originals and conversation history are outside the current memory and
do not count toward the threshold.

The current memory recall path supplies a discovery notice and on-demand
retrieval, rather than injecting all stored facts.

Historical lookup uses `keeper_memory_search(source="dropped")` for journaled
removals, or `source="absorbed"` for originals merged into newer claims.
`source="all"` includes both. Dropped results carry their original basis,
removal time, source and reason and are explicitly non-current. Retrieval does
not promote them. Revalidate original evidence before an explicit memory write;
the normal write path retains identity deduplication and truth maintenance.

The dropped corpus is derived from the complete removal journal, with latest
mentions and current membership excluding re-added facts. A broken journal
produces a retrieval failure (or partial-read metadata alongside other `all`
results), not a clean miss. A removal with an explicit reason prepares a recovery
receipt before replacing the current snapshot. If journal finalization fails,
the receipt retains the reason and the snapshot retains the complete original.
Later writers must finish that journal entry before replacing this evidence.
Search reports the pending archive explicitly until a writer recovers it.
All journal appenders and interrupted-tail recovery share a stable lock, so
recovery cannot truncate another process's live append. If a snapshot cannot
be decoded and is quarantined, its pending removal receipt moves aside first;
both files retain their original bytes while subsequent writes can start fresh.
This also covers explicit retractions and supersessions. Older missing journal
entries are not reconstructed; absence is still not proof that a fact never
existed. Entries without reason-bearing removals remain best-effort observations.

## Explicit memory writes

`keeper_memory_write` and `keeper_memory_retract` route directly to the
Keeper's single Memory writer (`Librarian_writer`), which commits a single line
to `<keeper>.memory-log.jsonl` and atomically rewrites
`<keeper>.memory-current.json`. The legacy admission queue, range-commit
receipts, publication receipts, and `.memory-journal.jsonl` sidecars were
removed in the single-writer Librarian cutover (RFC
`librarian-call-only-proposes-and-one-writer-per-keeper-commits-in-one-line`).
