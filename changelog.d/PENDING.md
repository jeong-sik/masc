### Fixed

- A patch walk, an answer review and a fork now run on Codex. Until now a lane
  passed every Codex candidate over for them, so a Keeper whose lane reached
  Codex alone could not have the answer to a Slack guest reviewed, and the
  answer was held. Such a run starts Codex in a private home with its own tools
  turned off, on a thread Codex does not save, and the home is removed when the
  attempt ends (#PENDING).
- A private Codex home no longer names the MCP servers of a
  `.codex/config.toml` in a folder above it. Codex does not load that file, and
  it exits on a server it has only the name of, so a private home under such a
  folder could not start (#PENDING).
- The temporary folders MASC makes for ACP clients are removed at the next
  start when a server is killed before it could remove them. The sweep did not
  read the process id in their names (#PENDING).

### Changed

- A private Codex home also turns off the image and sleep tools, for the
  readiness check too (#PENDING).
