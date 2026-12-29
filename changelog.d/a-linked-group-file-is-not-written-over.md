### Fixed

- Saving a group from the settings editor no longer replaces a group file that is a symbolic link.
  Its members already could not read such a file. The save is now refused as well, and the link stays.
