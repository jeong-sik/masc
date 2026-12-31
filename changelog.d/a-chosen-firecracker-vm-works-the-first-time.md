### Fixed

- The first command a Keeper sends to a Firecracker workspace waits for its VM
  to boot. The server gave up after 15 seconds at the default connect timeout,
  and a busy Mac can take longer. It now allows 45 seconds more.
- A command that ran in a Firecracker workspace reports `network_mode: none`.
  It reported the Keeper's own setting, although the VM has no network.
- A Keeper is no longer shown as blocked when only a machine it named for one
  call did not answer.

### Changed

- A Firecracker workspace on a newly set up Mac worker has every coreutils
  program, such as `uname`, `cksum` and `base64`. A worker that is already set
  up keeps the guest image it has, also after a worker update.
