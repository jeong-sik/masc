### Upgrade notes

- A shim from 0.92 or before does not name the source it was built from. After the upgrade such an SSH endpoint logs `remote_shim_outdated` once and reads 「빌드 표시 없음」 on the Sandboxes screen until it runs the new shim. Its commands keep running. Have a machine whose folder is under `<base>/.masc/ssh/` run the `masc-exec-shim` in that folder instead of a copy, and later upgrades need no step there. See section 5 of `docs/operations/ssh-endpoints-runbook.md`.

### Added

- When the server starts, it puts the `masc-exec-shim` that was installed with it into every SSH machine folder under `<base>/.masc/ssh/`. It first checks that the new shim accepts the machine's config and is built for the same CPU. A folder that fails a check keeps its shim, and the log and the Sandboxes screen say why.
- The Sandboxes screen shows for each SSH server whether its shim was built from this server's source.

### Changed

- `remote_shim_outdated` and `keeper_lane_status` compare the source an SSH endpoint's shim was built from with the server's own, where they compared release numbers. Builds between two releases have the same number, so a different shim could pass as this server's. `keeper_lane_status` reports `shim_source` and `server_source` beside the releases.

### Removed

- `masc-exec-ssh-bootstrap` no longer writes `exec-shim.version` on the endpoint. Nothing read it.
