### Fixed

- A channel message that arrives while its Keeper works on something else now opens the next turn
  once the running one completes. Before, it could wait for the Keeper's next regular turn, up to
  half an hour. A message that still waits when the server starts is read at once.
- A Keeper group no longer counts as idle while a member still has such a message to read.
