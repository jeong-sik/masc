### Fixed

- A channel message that arrives while its Keeper works on something else now opens the next turn
  once the running one completes. Before, it could wait for the Keeper's next regular turn, up to
  half an hour. A message that still waits when the server starts opens a turn too, without waiting
  for the next regular one.
- A Keeper group no longer counts as idle while a member still has such a message to read.
- A group's `out.all_idle` no longer gets lost when a member's turn ends while another member still
  has work, and that work then goes away without a turn, such as a queued row that is taken out. The
  event is held back and goes out at the first check that finds the group idle.
