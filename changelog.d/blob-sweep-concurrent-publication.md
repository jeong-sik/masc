### Fixed

- The daily cleanup of old tool results can finish when a request creates a
  folder while the server is listing stored requests. The server discards
  that list and reads the same directory once more. If it changes again,
  disappears or is replaced, the cleanup deletes nothing.
