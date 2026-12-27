### Added

- The dashboard's shared memory tab says in one line what the job that sorts
  the shared memory is doing, when it last finished and, when that pass failed,
  why. `GET /api/v1/dashboard/workspace-memory-curator` already answered this
  and no screen showed it. Its `not_asked` answer gains a `reason`, so a job
  that is turned off is told apart from one that could not ask a model.
