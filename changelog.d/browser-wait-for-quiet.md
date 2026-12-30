### Changed

- `waitForQuiet` in a browser workflow needs no `milliseconds` any more. Without
  them it waits up to 5 seconds. A wait below 500 ms is no longer refused: the
  page then has to be still for only that long.
