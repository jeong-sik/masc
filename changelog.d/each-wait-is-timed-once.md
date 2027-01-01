### Fixed

- How long a Firecracker VM may take to answer no longer depends on how long a
  job may run. A job with a limit of 1 second gave its VM 1 second to boot and
  to answer, and one with 600 seconds kept a hanging VM for 20 minutes.
- A check that reads one file on an SSH server had its connect timeout and
  `answer_timeout_sec` as its own limit, and `answer_timeout_sec` again for the
  answer. It now has `answer_timeout_sec`. So do the first question to a microVM
  on this machine or to a container, and the checks that follow it. They had
  the connect timeout and 5 seconds, so one that hangs is noticed later.
- A GitHub MCP request over SSH no longer sets aside its connect timeout and
  5 seconds of its deadline for the login and the start. They take what they
  take, and the request gets the rest.
- A Firecracker VM that hangs while it saves its first command ends as soon as
  nobody waits for it. This and the other fixes in the worker reach one that is
  already set up with its next update (**워커 서비스와 게스트 업데이트** on the
  Sandboxes page).

### Changed

- The worker's `compute.toml` needs `answer_timeout_sec`, in whole seconds: how
  long a VM may take to come up or to answer. Setup and **워커 서비스와 게스트
  업데이트** write it from `[sandbox] answer_timeout_sec`. Add it by hand to a
  file you keep yourself. Without it the worker does not start, and says what
  is missing. A profile's `timeout_sec` only limits a job. Remove
  `answer_timeout_sec` right before going back to an earlier worker, which
  refuses the key and does not start.
