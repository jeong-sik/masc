### Fixed

- Under pressure, Firecracker can keep the same guest from a Keeper's
  readiness checks through its first command, including when it refreshes
  an existing SSH connection. A later arrival can no longer take a
  waiting Keeper's queue place during a handoff.
