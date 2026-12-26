### Fixed

- When an autonomous Keeper's native turn stops midway through a batch of
  tools, its next turn recovers the finished results from the execution
  journal without a server restart. Calls whose outcomes are still unknown
  stay marked as unknown.
