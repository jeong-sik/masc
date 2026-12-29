### Fixed

- Patchbay checks Slack member and channel IDs against MASC's 64-byte limit
  before saving. An invalid edit leaves the previous grant intact. Older
  patches remain readable so an operator can correct an entry or remove it.
  Picking and validating long channel lists no longer scans every earlier
  selection for each ID.
