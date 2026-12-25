### Upgrade notes

- The older Apple container build volumes (`masc-keeper-build-<name>`) are no longer used and are not deleted, so they stay on disk. `masc_sandbox_volume_gc` still lists one as kept while a Keeper of that name is registered. To get the space back, remove one by hand after checking that no other workspace on the machine runs a Keeper of the same name on an older masc; `docs/guides/DUNE-CACHE-MAINTENANCE.md` says what to check.
- An Apple container guest that was started with the older work and build volumes keeps both after the upgrade. Until its next boot, the volume check looks for the new build volume: the status can say that it could not be read, and an error in the older build volume is not reported.
- After going back to 0.91.0, a Keeper on an older work volume boots a new guest, and that boot deletes and recreates `masc-keeper-build-<name>` again. Removing such a Keeper on 0.91.0 also leaves its workspace on the work volume's list of users.

### Fixed

- Booting an Apple container Keeper no longer deletes a build volume that may belong to another workspace. A Keeper on a work volume with the older name (`masc-keeper-work-<name>`) also used the older build volume (`masc-keeper-build-<name>`), which every boot deletes and recreates. It now gets a build volume whose name carries the workspace (`masc-keeper-ws-<hash>-build-<name>`); its work volume stays the same. A guest that is already running keeps its volumes until its next boot.
- Removing a Keeper on an older work volume still takes its workspace off that volume's list of users when the Keeper also has a build volume that carries the workspace.
