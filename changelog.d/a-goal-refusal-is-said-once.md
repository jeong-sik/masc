### Changed

- A refused Goal proof no longer copies the verifier's reason into the Goal's transition note. Keepers, deliberations, walks and the terminal read it from the verification ledger, so a Keeper reads it once and not while a new review runs.
