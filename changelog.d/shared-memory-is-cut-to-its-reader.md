### Upgrade notes

- `masc://world-memory/log` omits changes the reader cannot see and no longer reports `withheld_change_count`.
- An access token of an Admin does not read what Operator Keepers put into shared memory unless its scope names `manage_operator_keeper`.
- What a Keeper that the account records do not know put into shared memory is shown to nobody. `masc auth register-operator-keepers` records the Keepers that were there before the accounts.

### Fixed

- Shared memory shows a reader what came from the Keepers they may read: the `masc://world-memory/*` resources, `Query.worldMemory`, `Query.workspaceMemoryLedger`, the World scope of the memory diff and `keeper_workspace_memory_read`. Everybody who was signed in used to get all of it. Counts and pages are those of the reader, and an id they may not read answers like one nobody has. The memory diff no longer lists digest commits, which count the whole store.
- The memories that a turn gets by itself, and the index that the Librarian of a person's Keeper reads, follow the same rule. A turn of a person's Keeper used to carry what Operator Keepers remember.
