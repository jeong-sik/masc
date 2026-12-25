### Upgrade notes

- `GET /api/v1/memory/diff` and GraphQL `Query.memoryDiff` are gone. Ask `Query.worldMemoryDiff` for what changed in the shared memory and `Query.keeperMemoryDiff` for one Keeper. `docs/guides/upgrade-0.92-to-0.93.ko.md` has the details. The terminal client of 0.92 cannot read these changes from a 0.93 server: install both.

### Changed

- The dashboard and the terminal client list what changed in memory in the order in which it happened. The terminal client shows the text of every change, and names the reason when a Keeper's history is not whole.

### Fixed

- The dashboard keeps the changes in memory on screen while they are read again, and when that fails. When the server cannot read the log, both clients give its reason.
