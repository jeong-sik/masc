### Changed

- When a Keeper tries to correct a claim that has just been replaced,
  the refusal can name the new ordinary memory ID and revision for
  comparison. The Keeper must check current Memory before deciding
  whether to retry. An unrelated or uncertain change offers no ID.
