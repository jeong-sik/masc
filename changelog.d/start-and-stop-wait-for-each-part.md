### Fixed

- Candle's state at server start is logged once its appraiser Add-on has come
  up or failed, instead of always being reported as disabled before Add-ons
  attach.
- The shutdown cleanup limit now starts after the Keeper owners have stopped,
  so the registered shutdown hooks run instead of being skipped at most stops.
  After a slow stop the cleanup gets less time, and the Board is still saved.
- The hourly chat audit no longer reports an error for tool results that a
  server stop kept out of the journal while the conversation has them. Lost or
  doubled tool rows are still errors.
