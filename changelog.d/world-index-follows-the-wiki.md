### Upgrade notes

- World Memory no longer indexes files placed directly in `.masc/artifacts`,
  and it does not read a store that still lists one. masc itself writes only
  folders there, so this needs a file somebody put there by hand. With the
  server stopped, remove such rows from both tables of
  `.masc/world_memory.db`: `DELETE FROM world_index WHERE kind = 'artifact'`
  and `DELETE FROM world_memory_fts WHERE entry_type = 'artifact'`. Both
  change nothing when there are none. Published artifacts are unaffected;
  `keeper_artifact_draft` finds them.

### Fixed

- A Wiki page is searchable in shared memory as soon as it is saved. It used
  to be indexed only when the server started.
- The World Memory digest no longer says there are no published artifacts. It
  counted a folder they are not in.
