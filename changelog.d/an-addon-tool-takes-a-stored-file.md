### Added

- A tool of an add-on can take a file that masc keeps: a long tool result, a finished download or an attachment. The package marks the argument in the tool's `inputSchema`, the Keeper sends the file's sha256 or its attachment id, and the server hands the bytes to the add-on. Before, the Keeper had to write the whole file into the call. A file that the Keeper may not read, or one over the limit of the package, is refused before anybody is asked to approve the call. `docs/guides/lane-addon-toml.md` describes the mark.

### Changed

- Whoever approves such a call reads the name and the size of an attachment instead of its id. A tool result and a download have no name, so the first twelve letters of the sha256 stand in its place.
- A package does not start when one of its exported tools carries a word of masc's own (`x-io.github.jeong-sik/masc.`) that this version does not know.
- A package does not start when an exported tool has an input schema that no turn can offer to a model, such as `"page": "string"` for an argument. Before, it started, and every turn of a Keeper with that tool failed.
