### Upgrade notes

- GraphQL `Query.worldMemory` no longer says the same thing twice: `conflicts`, `proposals`, `indexCount` and four fields of `digest` are gone. Memories that contradict each other are the `edges` whose `kind` is `CONTRADICTS`, and `supportingKeepers` names who proposed one. The terminal client of 0.92 cannot read the shared memory of a 0.93 server: install both. `docs/guides/upgrade-0.92-to-0.93.ko.md` has the details.

### Fixed

- The terminal client names every Keeper behind each of two shared memories that contradict each other. It named one for each side. Where a memory has one line only, it names the first and counts the others.
- The dashboard no longer shows a zero for what the server does not have: a briefing that was never written, or a server that runs no Librarian.
