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
- Model and bucket success counts now exclude readings without a decision.
  The same history may show fewer successes and a higher error rate. GraphQL
  exposes unobservedOutcomeCount and the stream exposes unobserved_outcome_count.
  Upgrade the server before the dashboard and terminal so both can read these counts.
- A missing price on a ledger-only entry marks the cost as incomplete.
  Fleet cache rates use only paired counts. Invalid pairs and overflowing sums
  leave the rate unknown. The coverage denominator includes intervals with
  no cache report.
