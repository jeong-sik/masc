### Fixed

- If the official-client bridge detects a failed connection before a queued tool call starts,
  it leaves the call unstarted. When delivery of an executed call fails, its result stays
  available for the next turn. Clients that finish sending their request can still receive
  the response.
- A turn can end while a tool call still runs: the server restarts, or a person stops the turn. A
  Keeper on an official client now reads in its next turn which call that was. If the tool had
  started, its effect is unknown; if not, the call did not run. Before, that turn got the results
  of the other calls and nothing about this one.
