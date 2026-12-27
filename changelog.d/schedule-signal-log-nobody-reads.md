### Removed

- The log of what came due in the schedules: the folder `.masc/schedules/`, with
  one row for each wake, and `signal_keys.json` with its copy. Only the check
  before a deployment read the rows, and one row it could not read stopped the
  deployment. When a write there failed, no schedule ran until one succeeded.
  Each schedule's own record still has its newest wakes. The folder an earlier
  version left is not pruned any more, and you can delete it. Keep
  `schedules.json` and `schedules-finished.json` beside it: they are the
  schedules.
- `emitted` and `rescheduled` in the `schedule_runner` counts of `GET /health`,
  and `signal_files` and `signal_rows` in the last line of
  `check-runtime-deployment-preflight.sh`.
