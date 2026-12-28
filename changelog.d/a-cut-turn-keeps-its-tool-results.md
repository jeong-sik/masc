### Fixed

- When the server is killed while a Keeper answers a message, the Keeper goes on with the
  results of the tools it had already run. Before, its first request after the restart could hold
  only the last of them, without the message itself, and the Keeper ran the earlier tools again.
