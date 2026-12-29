### Fixed

- Saving a group from the settings editor no longer replaces a group file that is a symbolic link.
  Its members already could not read such a file. The save is now refused as well, and the link stays.
- The settings API refuses to change a group file that does not parse, such as one with a blank name.
  The settings editor already could not open such a file. Correct the file by hand first.
