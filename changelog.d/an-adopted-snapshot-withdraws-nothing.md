### Fixed

- The workspace's shared memory keeps what a Keeper had supported when an operator adopts a Memory
  snapshot that lacks it. Before, every fact missing from the adopted snapshot counted as
  withdrawn.
