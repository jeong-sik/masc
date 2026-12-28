### Upgrade notes

- GraphQL `Query.verificationRuns` is gone. Each Task has its own `verificationRuns(first, after)`, newest first. `producer`, `authorityKind`, `startedAt`, `elapsedSeconds`, `tools` and the `stage` of a review that could not start are gone from a run; an administrator reads them from `laneRun(runId:)`. `docs/guides/upgrade-0.92-to-0.93.ko.md` has the details.

### Changed

- The verifier runs of a Task on the dashboard come from the server five at a time, with their count. The dashboard no longer reads the runs of every Task to show those of one.
