### Fixed

- A stop that could not finish no longer pauses its Keeper after a later
  operation replaced it. The later operation's record now stays until the
  unfinished stop is closed, so neither the recovery order at server start nor
  the cleanup of old records can bring the stop back.
