### Fixed

- An edit that waited for an approval is no longer written over a file that changed while it
  waited. The file is read once more before the write. The Keeper is told whether it changed, is
  gone or cannot be read.
