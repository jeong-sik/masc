### Fixed

- `GET /health` no longer calls the fleet degraded because the files of a Keeper named `backlog` cannot be read. When the backlog itself cannot be read, `active_task_owner_scan_errors` now also says that the authorization log could not be read, if so.
