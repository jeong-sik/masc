### Fixed

- The first command a Keeper sends to a Firecracker workspace waits for its VM
  to boot. The server gave up after 15 seconds at the default connect timeout,
  and a busy Mac can take longer. It now allows 45 seconds more.
- A command that ran in a Firecracker workspace reports `network_mode: none`.
  It reported the Keeper's own setting, although the VM has no network.
- A Keeper is no longer shown as blocked when only a machine it named for one
  call did not answer.

### Changed

- A Firecracker workspace on a Mac has every coreutils program, such as
  `uname`, `cksum` and `base64`. A worker that is already set up gets them with
  its next update, which now builds a new guest image when the files that make
  it changed. If the new guest does not answer, the worker goes back to the
  image it had.
