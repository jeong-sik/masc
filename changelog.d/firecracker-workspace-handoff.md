### Fixed

- Firecracker gives a waiting Keeper its newly available VM before deciding
  whether the queue is full. If SSH exits while waiting for a command slot,
  the Keeper sees that no input was sent and the slot is released.
