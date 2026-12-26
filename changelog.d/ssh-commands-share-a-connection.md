### Upgrade notes

- Check `MaxSessions` on every `remote_ssh` endpoint before upgrading. Its sshd has to take `max_concurrent_sessions` and two more SSH sessions at once on one connection. sshd's default of 10 fits the default of 8. With fewer, commands fail with `the request was not sent` while the endpoint is busy.

### Changed

- Commands on an SSH endpoint share one SSH connection, so only the first one waits for a login. The server opens a new connection after 30 minutes. A key or pinned host key replaced on the server still applies to the next command. A key removed from the endpoint's `authorized_keys` now stops new commands within 30 minutes, and the SSH endpoints runbook says how to stop them at once.
