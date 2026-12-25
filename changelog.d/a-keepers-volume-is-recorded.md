### Upgrade notes

- The server now keeps one file per Apple container Keeper, `.masc/microvm/volumes/apple_container/<name>.json`, that says which work volume the Keeper last used. When the file cannot be read, the Keeper's next boot is refused with `microvm_volume_record_unreadable` and the file's path.
- Removing a Keeper writes this file too, on every sandbox, so that a later Keeper of that name does not start on volumes the removed one may have left.
- A new Apple container Keeper is refused with `microvm_volume_owner_unknown` when the workspace's own work volume of its name is still on disk after an earlier Keeper of that name was removed. Masc neither uses nor deletes that volume, and the error names the volume and the file. Delete the volume to start empty, or delete the file to keep the volume's files.
- Version 0.91.0 and older do not read this file. If you go back to one, create a Keeper there with the name of a removed one, and upgrade again, that Keeper may have worked on a volume the file marks as the removed Keeper's. On the workspace's own volume it is refused as above. On the volume with the older name (`masc-keeper-work-<name>`) it starts on an empty volume, and its files stay on the older one.

### Fixed

- A new Apple container Keeper no longer starts with the files of a removed Keeper of the same name. Removing a Keeper keeps its work volume when that volume has the older name (`masc-keeper-work-<name>`), and the next Keeper of that name used to start on it. It now starts on an empty volume of its own; the older volume and its files stay on disk.
- When the volume of a removed Keeper could not be deleted, a new Keeper of that name no longer starts on it or takes over a guest that is still running with it. The guest is stopped and the boot is refused as described above.
