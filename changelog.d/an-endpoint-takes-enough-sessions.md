### Changed

- `masc-exec-ssh-bootstrap` stops when an endpoint's sshd takes too few SSH sessions at once on one connection. It needs `max_concurrent_sessions` and two more, and the message says what to set `MaxSessions` to. It also stops when it cannot count them.
