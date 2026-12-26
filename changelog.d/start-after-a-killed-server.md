### Fixed

- A server that was killed in the middle of a write no longer keeps the next one from starting. Its lock on the workspace stayed behind for up to two minutes, and a start in that time ended with `Failed to acquire distributed lock`. A lock now names the server that took it, and the next server of the workspace takes over what a server that has ended left behind. The first start after this upgrade, and a start after a reboot, can still meet a lock that has to run out first.
- `masc-stdio` holds its workspace until the process has ended. It let go of it a moment earlier, while its workers could still write.
