### Fixed

- A Keeper that writes the Task list, the schedules or a Goal waits as long as the line for that file moves. It used to be refused after about 12 seconds, also when it was next. A request is still refused at once when it already holds the file or when the wait would be circular.

### Changed

- `masc_distributed_lock_acquire_failed_total` carries the label `refusal` (why the lock was not given) in place of `attempts`, which was always 50.
