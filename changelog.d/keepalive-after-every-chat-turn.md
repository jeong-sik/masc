### Fixed

- A Keeper whose keepalive had stopped starts it again after every chat turn
  that asked a runtime, also after one that waits for another runtime, starts
  over, or could not save what it goes on from. It starts from the state the
  turn just saved.
