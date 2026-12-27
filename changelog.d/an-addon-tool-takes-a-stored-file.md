### Added

- A tool of an add-on can take a file that masc keeps: a long tool result, a finished download or an attachment. The package marks the argument in the tool's `inputSchema`, the Keeper sends the file's sha256 or its attachment id, and the server hands the bytes to the add-on. Before, the Keeper had to write the whole file into the call. A file that the Keeper may not read, or one over the limit of the package, is refused before anybody is asked to approve the call. `docs/guides/lane-addon-toml.md` describes the mark.

### Changed

- Whoever approves such a call reads the name and the size of the file, not its sha256.
- A package does not start when one of its exported tools carries a word of masc's own (`x-io.github.jeong-sik/masc.`) that this version does not know.
