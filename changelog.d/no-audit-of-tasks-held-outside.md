### Removed

- The Keeper tool `keeper_tasks_audit` and the gauge `masc_orphan_tasks`. Both asked whether a Task's holder is an active member, which an outside session never is. A Keeper profile that names the tool in `tools.deny` no longer loads.

### Fixed

- The server always registers the stop of its Keepers for shutdown. Before, a background loop that failed to start left it out.
