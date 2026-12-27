### Removed

- `GET` and `POST /api/v1/keepers/:name/paused-work`, which listed the queue of a
  paused Keeper and resumed it, cancelled or moved one event, or settled the
  event of a decided approval. No screen, TUI path or tool called them. Resume a
  Keeper with `POST /api/v1/keepers/:name/directive`, and cancel or move one
  event with `POST /api/v1/keepers/:name/events/operator`. Both already worked
  for a paused Keeper. Nothing settles the event of a decided approval without a
  turn any more: resume the Keeper or cancel the event. A transfer that an
  earlier version committed through the removed address is still delivered, and
  `.masc/paused-work-dispositions-v9/` still holds the resume receipts, so keep
  that folder.
