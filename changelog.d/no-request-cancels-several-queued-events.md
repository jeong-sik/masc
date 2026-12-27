### Removed

- `POST /api/v1/keepers_bulk/event-queue`, which previewed and cancelled the
  queued events of several Keepers in one request. No screen, TUI path or tool
  called it. `POST /api/v1/keepers/:name/events/operator` still takes one event
  out of a queue. MASC no longer reads or writes
  `.masc/event-queue-bulk-backups/`, so that folder can be deleted.
