### Removed

- The records the server kept of what the subagents of a Claude Code Keeper said
  and what state they were in (`native-task-journals/` and
  `child-content-journals/` in `.masc/keepers/<name>/`), the routes that read them
  (`GET /api/v1/keepers/<name>/native-tasks/…` and `…/child-content/…`), and the
  events `keeper_native_tasks_appended` and `keeper_child_content_appended`. No
  screen read them. The tools a subagent uses still show in the Keeper's turn. The
  folders an earlier version left are not read any more, and you can delete them.
