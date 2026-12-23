### Fixed

- A patch walk, an answer review and a fork now run on Codex. Until now a lane
  passed every Codex candidate over for them, so a Keeper whose lane reached
  Codex alone could not have the answer to a Slack guest reviewed, and the
  answer was held. Such a run starts a Codex thread that holds MASC's tools
  only and that Codex does not save. It needs codex-cli 0.179.0 or later: the
  lane goes on to its next candidate when the installed Codex does not confirm
  such a thread (#PENDING).
- The readiness check of a Codex account no longer names the MCP servers of a
  `.codex/config.toml` in a folder above its private home. Codex does not load
  that file, and it exits on a server it has only the name of (#PENDING).
- The temporary folders MASC makes for ACP clients and for the check of an
  account or a model are removed at the next start when a server is killed
  before it could remove them. The sweep did not know their names. A folder
  that an earlier version left stays (#PENDING).

### Removed

- The pre-tool hook client for Codex, the check of which client may run a
  walk, and their proofs. No run used the hook, and the check could answer
  only yes (#PENDING).
