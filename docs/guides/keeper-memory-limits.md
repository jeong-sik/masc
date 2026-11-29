# Keeper memory category and item limits

Configure the ordinary current working set in
`<resolved-config-root>/runtime.toml`:

```toml
[memory]
category_cap = 30
facts_per_category_cap = 30
```

Both values are positive integers. Built-in and custom categories share the
category limit. Only occupied categories count; each current fact is one item,
regardless of its sentence or token count. Source-bound facts have no category
and are outside these two counts. Archived originals and conversation history
are also outside the current working set.

These two settings are reported, not enforced.
`keeper_context_status.memory_limits` shows the limits, each occupied category's
count and how far each is over. `enforcement=advisory` means the store accepts
an excess; the settings do not reject writes. No code compares a count with its
limit to start a cleanup. Apart from the settings registry, which displays them,
nothing else reads the two settings, so the Librarian does not receive them. An
excess stays until facts are removed. The existing aggregate rendered-byte
commit boundary is separate. There is no new token injection budget.

The settings registry seeds these keys at process startup. Restart after editing
this TOML; saving the file alone does not reload these values.
The process environment is not read for `memory.category_cap` and
`memory.facts_per_category_cap`; only the TOML values apply.

The current memory recall path already supplies a discovery notice and on-demand
retrieval, rather than injecting all stored facts. Changing these two settings
changes the report only.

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
