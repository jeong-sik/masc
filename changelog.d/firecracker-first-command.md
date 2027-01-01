### Fixed

- Under pressure, Firecracker can keep a newly checked guest for the
  command that opened its SSH connection. A later arrival can no longer
  take a waiting Keeper's queue place during a handoff.
