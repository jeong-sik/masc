### Fixed

- The failure categories of `Query.toolQuality` are kinds such as a timeout or an exit code. They were the error text of the failed calls, which everybody who may read the workspace could ask for. `masc_agent_timeline` and the shared row of a failed turn leave out the same kind of text. `Task.history` reads only the Task ledger.
- Older failures say less than they did. A failed call whose row holds neither how its process ended nor a failure class counts as `unclassified`, and the shared activity feed leaves out the row of a failed turn that was written with the error's message in it. The receipt of the turn still has the message.
