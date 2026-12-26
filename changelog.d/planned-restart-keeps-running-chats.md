### Fixed

- A planned server restart (`masc restart`, SIGTERM) no longer ends the chat
  requests a Keeper was working on. A request on a runtime MASC calls itself
  keeps its input, and the next server goes on from its last saved step: a
  provider call that was cut is sent again, and a tool that was cut is not run
  again, so the Keeper is told its result is unknown. Before, such a request
  failed as interrupted and its text was erased, while the same request
  survived a crash. Requests on Codex, Claude Code and the other official
  clients still end as interrupted.
