### Fixed

- The received prompt timeline no longer assigns a session increase to
  one turn unless the opening request reconciles with the saved counter.
  The panel keeps the session measurement and block delivery decisions
  available when the turn boundary is unknown.

### Upgrade notes

- The first resumed Codex turn after upgrade may show an unverified turn
  boundary until a counter and its settlement have been saved together.
  Back up Keeper state before upgrading. Older binaries reject the new
  `settlement_sha256` field in a usage cursor and cannot load that Keeper's
  saved metadata. Use a matching state backup if rolling back.
