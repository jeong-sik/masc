### Fixed

- A Lane Add-on worker's stderr is kept in the system log: each line becomes
  one `LaneAddon` entry whose details carry `installation_id`, `instance_id`,
  `worker` and `dropped_bytes` (lines are kept up to 4096 bytes). Container
  workers no longer have their stderr read and discarded, and host_process
  workers no longer write into the server's own log file, which the next
  server start empties. The entries survive a restart through the daily
  system-log file (#PRNUM).
- An Attach now leaves a `LaneAddon` system-log line: `attached` with its
  instance (and installation, for a declared one), or, for a manual Attach,
  `rejected` or `failed` with the manifest path, run and reason. Before, a
  refused manual Attach left no trace in any log (#PRNUM).
