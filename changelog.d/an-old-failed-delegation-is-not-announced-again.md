### Fixed

- A server start no longer tells a Keeper again about a delegation that failed before the first day its reaction ledger still has. The proof that the Keeper was told goes with the days that `maintenance.jsonl_retention_days` removes, so each start after that announced the old failure as a new one.
