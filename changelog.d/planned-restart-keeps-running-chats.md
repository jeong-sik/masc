### Fixed

- A planned server restart (`masc restart`, SIGTERM) no longer ends the chat
  requests a Keeper was working on. A request on a runtime MASC calls itself
  keeps its input, and the next server goes on from its last saved step: a
  provider call that was cut is sent again, and a tool that was cut is not run
  again, so the Keeper is told its result is unknown. Before, such a request
  failed as interrupted and its text was erased, while the same request
  survived a crash. Requests on Codex, Claude Code and the other official
  clients still end as interrupted.
- A chat request a restart cut before anything was sent for it goes back in the
  queue with its text, after a planned restart and after a crash. Before, it
  failed as interrupted.
- Messages that waited behind a chat request a restart cut are answered after
  it, in the order they came. Before, a crash lost the next waiting message and
  closed that Keeper's request store until the server was started again.
- An answer the model had finished when the server ended, and that was not
  saved yet, is read back from the call's journal and delivered without asking
  the model again. Before, the request failed as interrupted.
