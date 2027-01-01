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
- Stopping a Firecracker VM gives it as long to save its work disk as any
  sandbox has to answer. It gave up after 10 seconds and stopped the VM anyway.
  A VM that was just found silent is ended at once, without being asked.
- A warm workspace VM that stopped answering is replaced also when every
  request gives up on it early. What they waited counts together, and the one
  that reaches the worker's limit runs in the new VM.
- A GitHub MCP request with a long deadline waits for a VM that has to boot
  first. The command then gets the time that the boot left.
- An Apple container or a Firecracker VM that MASC boots itself has as long as
  any other sandbox to come up and to say hello. The limits were 30 and 10
  seconds, and a guest that missed the second was replaced.

### Changed

- A Linux host that runs Firecracker VMs without a worker needs
  `masc-firecracker` built from the same source as the server. The server now
  tells it how long a VM may take to save (`--save-within-sec`), which an older
  file refuses.

### Added

- `[sandbox] answer_timeout_sec` sets how long the server waits for a sandbox
  that is up and does not answer: a VM's boot, an SSH login, the start of a
  command. The default is 120 seconds. It replaces fixed limits of 5, 30, 45
  and 60 seconds.
- `[sandbox] microvm_connect_timeout_sec` sets how long one request waits for a
  running microVM on this machine to take its connection. The default stays at
  10 seconds.
