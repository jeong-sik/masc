### Changed

- A Keeper whose turns call only API models runs in an OS process of its own. A server that stops or dies leaves it running, and the next server goes on with the turn under way. Approvals, the turn preview and changed settings do not reach such a process yet; `docs/rfc/RFC-keeper-runs-in-its-own-process.md` lists what is missing.
