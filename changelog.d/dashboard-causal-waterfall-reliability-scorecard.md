### Added

- Added the lazy-loaded Persistent Causal Waterfall inspector (`인과 흐름` tab) in the Keepers Debug Companion with `(keeper, turnRef)` deep-linking, fixed scope notice banner, explicit `GAP` (`MISSING`/`UNREADABLE`) and truncation indicators, cycle-safe causal layout, visible-Keeper-only jump links, and stale-response discarding across session/target switches.
- Added the lazy-loaded Reliability Scorecard disclosure panel in Pulse Overview consuming `Query.reliabilityScorecard`, keeping `officialExternal` and `internalSmoke` strictly separated, rendering `UNAVAILABLE` and `null` rates honestly (`—`), emphasizing `safetyViolations > 0`, and discarding stale responses across session/account switches.
