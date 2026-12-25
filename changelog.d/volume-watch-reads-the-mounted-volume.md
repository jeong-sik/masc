### Fixed

- Watch the Apple container volume a Keeper actually uses for ext4 damage. A Keeper on a volume whose name carries the workspace (`masc-keeper-ws-…`) got no Board notice when that volume was damaged, because the watch only read the older names. The watch, the Keeper sandbox status (`volume_filesystem`, `work_volume_discard_default`), the Sandboxes view and the mount error now name the volume by the rule boot uses.
- When the server cannot tell which volume a Keeper uses, `volume_filesystem` holds one entry with `volume: null` and the reason in `observation_failed`. Until the first read after a server start both are null, and the Sandboxes view shows no volume name for that Keeper. The watch now lists volumes once per maintenance pulse.
