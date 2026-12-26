### Changed

- A Task's history in the dashboard and `masc_task_history` now show the same thing: its claims, transitions, links and completion verdicts from the Task ledger. The dashboard no longer mixes in the tool calls made while the Task was open.
- `masc_task_history` answers with `changes`, `older_changes` (how many the limit left out) and `unreadable_rows`, and with an error when the ledger does not read.
