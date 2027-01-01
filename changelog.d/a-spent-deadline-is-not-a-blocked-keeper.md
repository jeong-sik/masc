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
  This and the other fixes in the worker reach one that is already set up with
  its next update (**워커 서비스와 게스트 업데이트** on the Sandboxes page).
