### Fixed

- A Goal now counts the linked Tasks that were moved to the archive after they
  ended. Before, its total, its finished count and its Keepers shrank once a
  Task was older than `task_archive_retention_days`. The Goal screen says how
  many of them are archived.
- The terminal shows the same counts. It used to count the Tasks in its own
  list, which leaves out those that ended more than a day ago. When the server
  cannot count them, the Goal card says why and the Task list stays.
- What a Keeper does now is activity of the Goals it owes work to. A Goal whose
  Tasks have all ended no longer looks active because of the Keepers that
  finished them.
