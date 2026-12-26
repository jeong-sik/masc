### Fixed

- A Keeper whose Memory file cannot be read takes new memories again after a start with
  `--accept-store-quarantine`. It starts with no Memory. Before, if it had a journal, its Memory
  refused every write from then on, and restarting did not help. The server now says beforehand,
  for each such Keeper, whether its Memory reads on from where it was or a model reads its whole
  turn log again. The workspace's shared memory keeps what that Keeper had supported.
