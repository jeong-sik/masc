### Fixed

- A refused patch file that is still TOML stops only the connector paths that its cables name,
  also when its file name is no patch id or its `[patch]` header cannot be read. One that says
  `enabled = false` stops none.
- A hidden file in the patch folder, such as the lock an editor keeps beside an open file, is
  no longer read as a patch. With one there, every approval rule counted as unread.
