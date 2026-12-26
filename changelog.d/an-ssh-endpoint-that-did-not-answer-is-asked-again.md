### Fixed

- A call to an SSH endpoint asks the endpoint again when its last readiness
  check got no answer. The connection failure used to be reused for up to a
  minute, so commands were refused on an endpoint that was already back. While
  the endpoint is down, each call now waits for the connection again, normally
  for the connect timeout.

### Changed

- An `Execute` that an SSH endpoint's readiness check stopped says in
  `preflight` whether the endpoint `refused` it or was `unanswered`. A shim
  without the Effect box is reported as `remote_ssh_effect_box_missing`.
