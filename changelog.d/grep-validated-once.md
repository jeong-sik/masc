### Changed

- The Keeper `Grep` tool checks its arguments against the public schema once, before translation, as `Read`, `Edit` and `Write` do. The second check against the translated shape is gone, along with the descriptor variant that selected it.
