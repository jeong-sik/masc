### Fixed

- A client that closes its connection during a tool call has taken that call back. Vibe does so
  after 60 seconds and says nothing. A call that still waited in line no longer starts, and the
  Keeper is told so in its next turn, unless this turn was already ending. The result of one that
  ran reaches the Keeper in its next turn too. Before, that result was lost.
- A turn can end while a tool call still runs: the server restarts, or a person stops the turn. A
  Keeper on an official client now reads in its next turn which call that was. If the tool had
  started, its effect is unknown; if not, the call did not run. Before, that turn got the results
  of the other calls and nothing about this one.
