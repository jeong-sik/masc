### Changed

- A fresh installation starts an idle Keeper's own wakes 30 minutes apart, then 1 hour, then every 2 hours. `[heartbeat] interval_sec` ships as 1800 seconds instead of 300. With 300 those waits were 5, 10 and 20 minutes, and every wake calls the model. Messages, mentions and schedules do not wait for it. By default, an idle Keeper sees new Tasks, unaddressed Board posts, reactions, votes and Task approvals at its next wake. A matching Patchbay `task_created` cable with `wake = "now"` can wake it immediately.
- The dashboard's form for a new Keeper asks when it works: only when started by hand, when something comes, or also on its own. The last one stays the answer you start from. The text form of the terminal and of `masc keeper-create --edit` shows the same setting.

### Upgrade notes

- An existing `runtime.toml` keeps its `[heartbeat] interval_sec`. Change 300 to 1800 by hand if idle Keepers should wake less often. A file without that line follows the shipped value, so its idle Keepers now wait 30 minutes first instead of 5. Write `interval_sec = 300` to keep the old waits.
