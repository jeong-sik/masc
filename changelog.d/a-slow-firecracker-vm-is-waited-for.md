### Fixed

- A Firecracker workspace that takes long to boot no longer fails its first
  command and shows its Keeper as blocked. The worker ended a VM that had not
  answered after 25 seconds, or whose Firecracker was not up after 10, which a
  Mac without a free CPU needs more than. It now waits until the VM ends or the
  server gives up. A command that wakes an idle workspace on an open connection
  gets the same time. A worker that is already set up keeps its old limits
  until its next update (**워커 서비스와 게스트 업데이트** on the Sandboxes page).

### Added

- `guest_start_timeout_sec` in a `[exec.ssh.endpoints.<name>]` table with
  `workspace_pool = "firecracker"` sets how long the server waits for a VM that
  is up and does not answer. The default is 120 seconds. It was a fixed 45.
