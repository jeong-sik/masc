### Added

- When a restart cuts a run and its request starts again from the message, the Keeper is told which
  MASC tool calls had started and have no recorded result, each with its main argument, such as the
  command. It can check whether a call took effect before it does the same again.
