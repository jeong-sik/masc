### Fixed

- Keeper records measured zero tokens separately from missing counters and
  keeps the amount reported before a host stop in the ledger. The terminal
  response now has its own reporting flag. A missing cache write no longer
  turns all input outside the read prefix into confirmed cache misses.
