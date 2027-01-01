### Fixed

- A request whose own deadline ends before its machine is ready no longer shows
  the Keeper as blocked. The machine had not yet used the time it has to answer
  (`answer_timeout_sec`).
- A Firecracker VM that hangs on its first command while it starts ends as soon
  as nobody waits for it. It stayed for up to twice `answer_timeout_sec`.
- A Firecracker job with a time limit of 1 second that ignores the limit is
  reported as timed out, not as unknown.
- Updating the Firecracker worker goes back to the previous version at once when
  the new service exits without an error. It waited for the whole time limit.
