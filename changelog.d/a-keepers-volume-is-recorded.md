### Upgrade notes

- The server now keeps one file per Apple container Keeper, `.masc/microvm/volumes/apple_container/<name>.json`, that says which work volume the Keeper last used. When the file cannot be read, the Keeper's next boot is refused with `microvm_volume_record_unreadable` and the file's path.
- Removing a Keeper writes this file too, on every sandbox, so that a later Keeper of that name does not start on volumes the removed one may have left.
- When the workspace's own work volume of a removed Keeper is still on disk, a new Apple container Keeper of that name starts empty on a volume with a number in its name, `masc-keeper-ws-<workspace hash>-new-<number>-<name>`. The older volume is kept and the server log names it. `masc_sandbox_volume_gc` lists a numbered volume under `foreign_volumes` and does not delete it; removing the Keeper does.
- A new Apple container Keeper is refused with `microvm_volume_owner_unknown` when that volume is on disk and the file names a Keeper created at another time, which is what a removal by an older version leaves. Masc neither uses nor deletes the volume, and the error names the volume and the file. Delete the volume to start empty, or delete the file to keep the volume's files.
- Version 0.91.0 and older do not read this file and do not find a numbered volume: a Keeper that has one starts there on the older volume, or on an empty one. If you create a Keeper there with the name of a removed one and upgrade again, that Keeper may have worked on a volume the file marks as the removed Keeper's. It then starts on an empty volume, and its files stay on the older one. To go back to them on the workspace's own volume, stop the Keeper and delete the file.

### Fixed

- A new Apple container Keeper no longer starts with the files of a removed Keeper of the same name. Removing a Keeper keeps its work volume when that volume has the older name (`masc-keeper-work-<name>`), and the next Keeper of that name used to start on it. It now starts on an empty volume of its own; the older volume and its files stay on disk.
- When the volume of a removed Keeper could not be deleted, a new Keeper of that name no longer starts on it or takes over a guest that is still running with it. The guest is stopped and the new Keeper starts empty on a volume of its own, as described above.
