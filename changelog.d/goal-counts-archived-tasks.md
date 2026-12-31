### Fixed

- A Goal now counts the linked Tasks that were moved to the archive after they
  ended. Before, its total, its finished count and its Keepers shrank once a
  Task was older than `task_archive_retention_days`. The Goal screen says how
  many of them are archived.
- The terminal shows the same counts. It used to count the Tasks in its own
  list, which leaves out those that ended more than a day ago.
- When a linked Task cannot be read, only its Goals have no count. The web and
  the terminal say so and give the reason, and the other Goals keep their
  counts. `Goal.linkedTaskSummary` in GraphQL is now a union of
  `GoalLinkedTasksCounted` and `GoalLinkedTasksUncounted`.
- What a Keeper does now is activity of the Goals it owes work to. A Goal whose
  Tasks have all ended no longer looks active because of the Keepers that
  finished them.

### Upgrade notes

- Update the server together with the terminal: the new terminal cannot read the
  Tasks of an older server.
- `Goal.linkedTaskSummary` in GraphQL is a union of `GoalLinkedTasksCounted` and
  `GoalLinkedTasksUncounted`, so an app that reads it needs a new query. Reload a
  dashboard tab that was open before the update: its Goals and Pulse ask for the
  old shape.
