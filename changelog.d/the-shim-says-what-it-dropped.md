### Upgrade notes

- Reinstall `masc-exec-shim` on every SSH endpoint. An older shim still
  answers exit 0 for output that did not arrive.

### Fixed

- A remote command whose last output could not be delivered is now reported
  with an unknown effect (`output_incomplete`) instead of exit 0, and the
  message says how the command ended. Reinstall `masc-exec-shim` on SSH
  endpoints to get this.
- An observation run now shows how many socket calls its sandbox refused
  (`refused_socket_calls`), so an empty answer caused by a blocked network
  call no longer looks like a real result.
- On Linux, `masc stop`, `masc login` and the other owner commands no longer
  take a workspace held by a server in another PID namespace for one that
  nobody holds. They now say that the holder could not be identified.
