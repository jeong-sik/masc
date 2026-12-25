### Fixed

- A client that closes its connection during a tool call has taken that call back. Vibe does so
  after 60 seconds and says nothing. A call that still waited for its turn no longer starts, and
  the result of one that ran reaches the Keeper in its next turn. Before, that result was lost.
