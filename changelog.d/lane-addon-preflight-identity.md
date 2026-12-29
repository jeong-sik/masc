### Fixed

- Upgrade checks require each retained Add-on record to name one instance
  matching its filename. Declared workers also need a unique run and
  installation ID, even after detach. Operators can locate a misfiled
  binding in Inspect even during recovery of the named worker.
- Deployment checks now ask operators to preserve refused bindings and
  verify ownership before any reset. The check and running server report
  dangling bindings and pipes without waiting for a writer.
