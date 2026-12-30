### Fixed

- Keeper prompt details, monthly efficiency, model metrics and the terminal
  now check cache reads against the same observation's input and any
  reported writes. Unusable splits and overflowing totals cannot create
  a cache hit. A reported zero still counts as a measurement.
- Model metrics preserve missing manual counters and explicit zeros
  separately. Valid counts alone no longer produce a "trusted" label.
  Existing ledger rows stay intact. Monthly summaries rebuild on first use.
