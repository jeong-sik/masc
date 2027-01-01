### Fixed

- The daily cleanup of old tool results can finish when a request creates a
  folder while the server is listing stored requests. The server discards
  that list and reads the same directory once more. If it changes again,
  disappears or is identified as a different directory, the cleanup
  deletes nothing.
- After the listing, the cleanup can continue past a request folder that
  the running registry confirms it removed to make room for newer results.
  An unexplained missing folder still stops the cleanup.
