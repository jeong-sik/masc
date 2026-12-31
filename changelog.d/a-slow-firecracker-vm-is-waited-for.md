### Fixed

- A Firecracker workspace that takes long to boot no longer fails its first
  command and shows its Keeper as blocked. The worker ended a VM whose
  Firecracker was not up after 10 seconds, or that had not answered after 25,
  which a Mac without a free CPU needs more than. It now waits until the VM
  ends or the server gives up. A worker that is already set up keeps its old
  limits until its next update (**워커 서비스와 게스트 업데이트** on the
  Sandboxes page).
- A plain SSH endpoint that is up and slow no longer fails after its connect
  timeout and 5 seconds.
- Stopping a Firecracker VM waits for its work disk to be saved as long as the
  caller waits. It gave up after 10 seconds and stopped the VM anyway.
- A microVM that MASC boots itself has as long as any other sandbox to come up
  and to say hello. The limits were 30 and 10 seconds, and a guest that missed
  the second was replaced.

### Added

- `[sandbox] answer_timeout_sec` sets how long the server waits for a sandbox
  that is up and does not answer: a VM's boot, an SSH login, the start of a
  command. The default is 120 seconds. It replaces fixed limits of 5, 30, 45
  and 60 seconds.
- `[sandbox] microvm_connect_timeout_sec` sets how long one request waits for a
  running microVM on this machine to take its connection. The default stays at
  10 seconds.
