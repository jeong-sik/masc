### Fixed

- A client that closes its connection during a tool call has taken that call back. Vibe does so
  after 60 seconds and says nothing. A call that still waited in line no longer starts, and the
  Keeper is told so in its next turn, unless this turn was already ending. The result of one that
  ran reaches the Keeper in its next turn too. Before, that result was lost.
