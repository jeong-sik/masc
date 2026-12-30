### Fixed

- Received Prompts reads the verdict attached to settled usage. The last
  client response can no longer approve or suppress a different reading.
- Keeper usage over 24 hours checks cache reads and writes against the same
  input as Received Prompts. Contradictory and overflowing counts cannot
  turn into a 100% hit. A turn with unreadable latency keeps its separate
  usage and price and is excluded from latency percentiles.
