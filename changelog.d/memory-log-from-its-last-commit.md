### Performance

- Writing to the shared memory log reads back to its last commit instead of
  reading the whole log four times per batch, so a save no longer costs more
  as the log grows.
- Preparing a Candle payout walks the Task backlog once instead of once for
  each linked Task while it holds the backlog lock.
- Commands on a Keeper's chat store no longer decode every execution that
  Keeper has already settled; they decode only the open ones. Settled records
  are still checked when the store opens.
