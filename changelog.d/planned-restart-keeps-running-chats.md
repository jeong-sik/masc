### Upgrade notes

- Going back to an older build: a build before this one refuses to open the
  store of a Keeper that has a cut request waiting in its queue, or a request
  whose answer went out to Slack, Discord, Telegram or iMessage under this
  build, or a request that is between two model calls after a restart. Let the waiting requests finish before going back; the record of a
  sent answer stays in the store.

### Fixed

- A planned server restart (`masc restart`, SIGTERM) no longer ends the chat
  requests a Keeper was working on. A request on a runtime MASC calls itself
  keeps its input, and the next server goes on from its last saved step: a
  provider call that was cut is sent again, and a tool that was cut is not run
  again, so the Keeper is told its result is unknown. Before, such a request
  failed as interrupted and its text was erased, while the same request
  survived a crash. Restarts that follow each other within a second or two do
  not lose it either. Requests on Codex, Claude Code and the other official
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
- An answer to Slack, Discord, Telegram or iMessage is not sent twice around a
  restart. The Keeper's store records that the send begins before it begins,
  and that the channel took the answer. A request cut in between ends as a
  failed delivery whose arrival is unknown, and the answer stays in the
  Keeper's conversation. A Slack message that was still streaming when the
  server was killed stays in the channel beside the answer.
