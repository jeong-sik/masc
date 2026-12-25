### Changed

- Removing an Apple container Keeper now also writes on its older work volume (`masc-keeper-work-<name>`) that this workspace left it, when the workspace was named there.

### Fixed

- Removing a Keeper that was the only one recorded on its older Apple work volume no longer ends with `microvm_volume_ownership_unprovable`. The volume and its files are kept as before.
