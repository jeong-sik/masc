### Upgrade notes

- The server now keeps one file per Apple container Keeper, `.masc/microvm/volumes/apple_container/<name>.json`, that says which work volume the Keeper last used. When the file cannot be read, the Keeper's next boot is refused with `microvm_volume_record_unreadable` and the file's path.
- Removing a Keeper writes this file too, on every sandbox, so that a later Keeper of that name does not start on volumes the removed one may have left.
- A new Apple container Keeper is refused with `microvm_volume_owner_unknown` when a workspace's own volume of its name is on disk after an earlier Keeper of that name was removed, and the file does not say that the removed Keeper used it, or names a Keeper created at another time. Masc neither uses nor deletes that volume. Delete the volume to start empty, or delete the file to keep the volume's files.

### Fixed

- A new Apple container Keeper no longer starts with the files of a removed Keeper of the same name. Removing a Keeper keeps its work volume when that volume has the older name (`masc-keeper-work-<name>`), and the next Keeper of that name used to start on it. It now starts on an empty volume of its own; the older volume and its files stay on disk.
- When the volumes of a removed Keeper could not be deleted, a new Keeper of that name finishes the deletion before it starts, and does not take over a guest that is still running with the old files. If the volume still cannot be deleted, the boot is refused with `microvm_volume_removal_unfinished` and the volume's name.
