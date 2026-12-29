### Upgrade notes

- On a Mac, register each shared folder once more with `masc storage set`, with its Keepers. A registration made by an earlier version is still read, but a restart can disconnect it. To go back to an earlier version, first remove the new registrations with `masc storage remove`: it cannot read them.

### Fixed

- A shared folder on a Mac stays connected after the computer restarts or its drive is attached again. The registration held a device number, which macOS assigns on attaching and can give to another disk. It now holds the UUID of the volume.
