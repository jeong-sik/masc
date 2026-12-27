### Fixed

- When a write of the Board's comments fails in a way that may still have
  reached the file, every later comment is refused until the server restarts.
  The refusal now says so and names the first failure. It used to repeat only
  that failure.
