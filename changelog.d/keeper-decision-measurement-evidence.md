### Fixed

- Keeper decision telemetry preserves checkpoints and input pauses. When a
  matching ledger row exists, its measurement and the decision count once.
  Measurements without a decision keep their token and cost evidence, with
  no successful or rested turn invented.
- Coverage reads the reported flags. Latency, a cache count or a cost on
  another row cannot mark a report as delivered. Cache ratios exclude
  explicitly missing reports and inconsistent read and write counts.

### Upgrade notes

- A recent inference entry's outcome is nullable. The JSON summary exposes
  `rested_count` and `unobserved_outcome_count` separately. Older ledger
  rows may have no telemetry flag and count as neither reported nor denied.
  Older binaries can display those rows as successful again. No stored
  records are rewritten.
